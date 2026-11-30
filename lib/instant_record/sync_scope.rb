# frozen_string_literal: true

require "digest"
require "instant_record/syncable"
require "instant_record/sync_partition"
require "instant_record/sync_shape"
require "instant_record/payload_batch"
require "instant_record/read_tracker_scan"

module InstantRecord
  module Syncable
    class_methods do
      # Which records the asker may be sent, for rules a single column cannot
      # say (`sync_scope` is the short form for "its owner's, or everyone's").
      # The block runs on the model, on the server only, with whatever
      # `InstantRecord.config.scope_from` returned for the request, and returns
      # a relation. Declare it inside `server_only`.
      #
      #   server_only do
      #     syncable_to { |user| user ? where(team_id: user.team_ids) : none }
      #   end
      def syncable_to(&block)
        @instant_record_visibility = block
      end

      # Which records the asker may create, change and delete. Without it,
      # what may be seen may be written. Pass `only:` (e.g. `only: :create`) to
      # restrict allowed mutation operations.
      def writable_by(only: nil, &block)
        @instant_record_writability = block if block
        sync_operations(*Array(only)) if only
      end

      # Restrict which mutation operations clients may apply to this model
      # (e.g. `sync_operations :create` for append-only models).
      def sync_operations(*operations)
        @instant_record_writable_operations = operations.flatten.map(&:to_s).freeze
      end

      # Declare a server-side query shape for windowed bootstrap, keyset history
      # paging, related rows, search widening, single-record lookup, and
      # background history-fill. Declare inside `server_only`.
      def sync_shape(**options)
        @instant_record_sync_shape = InstantRecord::SyncShape.new(self, **options)
      end

      # Authorize (and optionally prepare) a client-selected partition for this
      # model on the server. Runs with `(partition_value, identity)` or
      # `(partition_value, identity, request)`. Return falsey to forbid (403)
      # or raise `InstantRecord::Unauthorized` / `InstantRecord::Forbidden`.
      def authorize_partition(&block)
        @instant_record_partition_authorizer = block
      end

      def instant_record_visibility = instant_record_rule(:@instant_record_visibility)
      def instant_record_writability = instant_record_rule(:@instant_record_writability) || instant_record_visibility
      def instant_record_writable_operations = instant_record_rule(:@instant_record_writable_operations)
      def instant_record_sync_shape = @instant_record_sync_shape
      def instant_record_partition_authorizer = instant_record_rule(:@instant_record_partition_authorizer)

      # A class's own, or that of the nearest class above it: a subclass keeps
      # its rows in the same table.
      def instant_record_rule(name)
        own = instance_variable_get(name)
        return own unless own.nil?

        superclass.instant_record_rule(name) if superclass.respond_to?(:instant_record_rule)
      end
    end

    # Those two are declared where the browser's compiler reads them, and are
    # inherited here alone.
    module InheritedRules
      def instant_record_sync_scope = instant_record_rule(:@instant_record_sync_scope)
      def instant_record_sync_partition = instant_record_rule(:@instant_record_sync_partition)
    end
    ClassMethods.prepend(InheritedRules)

    # Around all of a record's callbacks, so that what they write is told from
    # what the action itself does.
    module ServerWrites
      def destroy(...) = InstantRecord::SyncActions.writing(self) { super }

      private

      def create_or_update(...) = InstantRecord::SyncActions.writing(self) { super }
    end
    prepend ServerWrites
  end

  # Who may be sent what, and who may write what, on the four sync endpoints.
  # A model says so with `sync_scope :column`, `sync_partition :column`, or
  # `syncable_to` and `writable_by`; all are read through here. Server only:
  # none of this is in the browser build, which holds whatever the server chose
  # to send.
  module SyncScope
    RESET = "reset".freeze

    # Who asks, for rows that a shape's `include` brings of any model.
    class Asker
      # Ids in one query: SQLite takes a bounded number.
      BATCH = 500

      def initialize(identity, partition: nil, request: nil)
        @identity = identity
        @partition = partition
        @request = request
        @allowed = {}
      end

      # Those of them that may be sent, in their order: rows of synced models,
      # each by its own model's rules. They are what the block answered, and are
      # not read again.
      def permitted(rows)
        rows = Array(rows.respond_to?(:to_a) ? rows.to_a : rows)
        kept = rows.group_by(&:class).to_h { |model, some| [model, kept(model, some.map(&:id))] }
        rows.select { |row| kept[row.class].include?(row.id) }
      end

      private

      def kept(model, ids)
        return {} unless model.respond_to?(:instant_record_syncable?) && synced?(model)
        return ids.index_with(true) unless SyncScope.scoped?(model)

        rows = allowed(model)
        # A rule with a limit is not narrowed, which would be another limit.
        if rows.limit_value || rows.offset_value
          return rows.to_a.map(&:id).index_with(true).slice(*ids)
        end

        key = model.arel_table[model.primary_key]
        ids.each_slice(BATCH).flat_map { |slice| rows.reorder(nil).where(model.primary_key => slice).pluck(key) }.index_with(true)
      end

      # Itself, or the class whose table it has.
      def synced?(model)
        InstantRecord.synced_models.empty? || !InstantRecord.synced_model(model.name).nil? || !InstantRecord.synced_model(model.base_class.name).nil?
      end

      def allowed(model)
        @allowed[model] ||= begin
          SyncScope.authorize_model!(model, @partition, @identity, @request)
          SyncScope.visible(model, @identity, partition: @partition)
        rescue InstantRecord::Forbidden, InstantRecord::Unauthorized
          model.none
        end
      end
    end

    class << self
      # Run the host app's optional request authenticator (may raise
      # Unauthorized or Forbidden).
      def authenticate!(request)
        InstantRecord.config.authenticate_request&.call(request)
      end

      # Whoever `config.scope_from` says is asking. A string or nil suits
      # `sync_scope` columns; `syncable_to` blocks are handed it as it is.
      def identity(request)
        InstantRecord.config.scope_from.call(request)
      end

      # Which multi-tenant partition the request targets, or nil for an
      # unpartitioned sync session.
      def partition(request, identity = nil)
        resolver = InstantRecord.config.partition_from
        return nil unless resolver

        value = resolver.arity == 1 ? resolver.call(request) : resolver.call(request, identity)
        value.is_a?(String) ? value.presence : value
      end

      # The asker as a `sync_scope` column holds it.
      def token(identity)
        identity.to_s.presence
      end

      # A name for the asker that changes when the person behind a browser
      # does (sign in, sign out) or when the active partition changes.
      # Not a secret and not a credential: the server always scopes by the
      # request's own identity and partition.
      def key(identity, partition: nil)
        name =
          if identity.respond_to?(:sync_identity_key) then identity.sync_identity_key
          elsif identity.respond_to?(:id) then "#{identity.class.name}:#{identity.id}"
          else identity
          end
        base = name.to_s.presence || "anonymous"
        base = "#{base}|partition=#{partition}" if partition.present?
        Digest::SHA256.hexdigest(base)[0, 16]
      end

      # Whether the key a client bootstrapped under is no longer this request's
      # identity. A request that names no key is judged by who it is now: it is
      # a client that synced before keys existed, or no sync client at all.
      def stale?(sent_key, identity, partition: nil)
        sent_key.present? && sent_key != key(identity, partition: partition)
      end

      def partitioned?(model)
        !model.instant_record_sync_partition.nil?
      end

      def partition_value(model, partition_spec)
        model.instant_record_sync_partition&.extract(partition_spec)
      end

      def scoped?(model)
        column_rule?(model) || !model.instant_record_visibility.nil?
      end

      # Models participating in a sync pass for `partition_spec`:
      # - Unpartitioned session (nil): all models without `sync_partition`.
      # - Partitioned session: only `sync_partition` models matching `partition_spec`.
      def models_for(partition_spec)
        models = InstantRecord.syncable_models
        return models.reject { |model| partitioned?(model) } if partition_spec.nil?

        models.reject { |model| partition_value(model, partition_spec).nil? }
      end

      # Authorize a client's access to `partition_value` on `model`.
      # Raises `InstantRecord::Forbidden` when the model's `authorize_partition`
      # block returns falsey.
      def authorize_partition!(model, partition_value, identity, request = nil)
        authorizer = model.instant_record_partition_authorizer
        return true unless authorizer

        allowed =
          case authorizer.arity
          when 1 then model.instance_exec(partition_value, &authorizer)
          when 2 then model.instance_exec(partition_value, identity, &authorizer)
          else model.instance_exec(partition_value, identity, request, &authorizer)
          end
        raise InstantRecord::Forbidden, "partition not permitted" unless allowed

        true
      end

      # Authorize all partitioned models in `models` for `partition_spec`.
      def authorize_models!(models, partition_spec, identity, request = nil)
        return true if partition_spec.nil?

        models.each { |model| authorize_model!(model, partition_spec, identity, request) }
        true
      end

      # The same for one model: when partitioned, not permitted without a value.
      def authorize_model!(model, partition_spec, identity, request)
        return unless partitioned?(model)

        value = partition_value(model, partition_spec)
        raise InstantRecord::Forbidden, "partition not permitted" if value.nil?

        authorize_partition!(model, value, identity, request)
      end

      # Change-log partition keys for `models` under `partition_spec`.
      # Empty array (or nil) selects unpartitioned changes (`partition IS NULL`).
      def change_partitions_for(models, partition_spec)
        return nil if partition_spec.nil?

        models.filter_map do |model|
          part = model.instant_record_sync_partition
          next unless part

          value = part.extract(partition_spec)
          part.change_key(value) if value
        end
      end

      def visible(model, identity, partition: nil)
        visibility = model.instant_record_visibility
        return model.instance_exec(identity, &visibility) if visibility && !column_rule?(model)

        rows = model.instant_record_visible_to(token(identity))
        both(model, apply_partition(model, rows, partition), visibility, identity)
      end

      def writable(model, identity, partition: nil)
        column = model.instant_record_sync_scope
        rows = column ? model.where(column => token(identity)) : model.all
        both(model, apply_partition(model, rows, partition), model.instant_record_writability, identity)
      end

      def scoped_types
        InstantRecord.syncable_models.select { |model| scoped?(model) }.map(&:name)
      end

      # The models a change of this identity's key empties in a browser: every
      # scoped one, unless the identity names them. An identity whose key
      # leaves part of itself out (the demo's leaves out the browser's own
      # token) says which models the rest decides.
      def reset_types(identity, partition: nil)
        return models_for(partition).map(&:name) if partition.present?

        identity.respond_to?(:sync_reset_types) ? identity.sync_reset_types : scoped_types
      end

      # The one event a stale client is sent. It names the types because the
      # browser build cannot know them.
      def reset_event(identity, partition: nil)
        { operation: RESET, types: reset_types(identity, partition: partition), identity: key(identity, partition: partition) }
      end

      # Change-log rows as the events one asker may receive, as [id, event]
      # pairs. The log already keeps a `sync_scope` model's changes to their
      # owner (Change.visible_to) and `sync_partition` changes to their
      # partition (Change.in_partition). A `syncable_to` model's rule can
      # depend on anything, so it is asked now: a change is sent with the
      # record's state as it stands, never the logged payload, which may
      # predate the record being shared. A record the asker may not see is sent
      # as an empty destroy: nothing to a client that never held it, a
      # revocation to one that did. Each event is a hash of its own, the
      # caller's to add to.
      def events_for(changes, identity, partition: nil)
        # Each logged type is looked up once per batch, and never kept past it:
        # a reload, a new rule or InstantRecord.sync shows in the next one.
        models = {}
        ruled_ids = {}
        logged_ids = []
        unfilled = [] # ruled events, made once their payloads are read

        # Each attribute of a change is read once: those reads are most of the cost.
        events = changes.to_a.map do |change|
          pair = [change.id]
          type = change.record_type
          operation = change.operation
          record_id = change.record_id
          if operation != "destroy" && models.fetch(type) { models[type] = ruled_model(type) }
            (ruled_ids[type] ||= []) << record_id
            unfilled << [pair, type, record_id, operation]
          else
            logged_ids << pair[0]
            pair << { type: type, id: record_id, operation: operation, version: change.version, attributes: change.attributes_payload }
          end
          pair
        end

        payloads = visible_payloads(ruled_ids, models, identity, partition: partition)
        stamps = PayloadBatch.change_stamps_for_ids(logged_ids)
        events.each { |id, event| event[:hlc] = stamps[id] if stamps[id] } unless stamps.empty?
        unfilled.each do |pair, type, id, operation|
          pair << ruled_event(payloads.dig(type, id), type, id, operation)
        end
        events
      end

      private

      def column_rule?(model)
        !model.instant_record_sync_scope.nil? || partitioned?(model)
      end

      def apply_partition(model, rows, partition_spec)
        part = model.instant_record_sync_partition
        return rows unless part

        value = part.extract(partition_spec)
        return model.none if value.nil?

        part.scope_relation(rows, value)
      end

      # A column rule and a block rule both hold. As a subquery, since merging
      # two conditions on one column keeps only the second.
      def both(model, rows, block, identity)
        return rows unless block

        ruled = model.instance_exec(identity, &block)
        return ruled unless column_rule?(model)

        rows.where(model.primary_key => ruled.select(model.arel_table[model.primary_key]))
      end

      # The model behind a logged type, when it has a `syncable_to` rule. Asked
      # of the class itself too: a model left out of `InstantRecord.sync` still
      # logs its changes, and its rule still decides who reads them.
      def ruled_model(type)
        model = InstantRecord.synced_model(type) || type.to_s.safe_constantize
        model if model.respond_to?(:instant_record_visibility) && model.instant_record_visibility
      end

      # One query per `syncable_to` model in the batch, routed through
      # `InstantRecord.record_payloads(relation)` so plain relations use the
      # direct result-row path without instantiating Active Record objects.
      def visible_payloads(ruled_ids, models, identity, partition: nil)
        ruled_ids.to_h do |type, ids|
          model = models[type]
          payloads = model.connection_pool.with_connection do
            model.uncached do
              InstantRecord.record_payloads(visible(model, identity, partition: partition).where(model.primary_key => ids.uniq))
            end
          end
          [type, payloads.index_by { |payload| payload[:id] }]
        end
      end

      # What a ruled record is sent as: its payload, copied when it already made
      # an event, or an empty destroy when there is none to send.
      def ruled_event(payload, type, id, operation)
        return { type: type, id: id, operation: "destroy", version: 0, attributes: {} } unless payload

        payload = payload.dup if payload.frozen? || payload.key?(:operation)
        payload[:operation] = operation
        payload
      end
    end
  end
end
