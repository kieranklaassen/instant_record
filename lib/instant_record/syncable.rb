require "securerandom"

module InstantRecord
  # Makes a model local-first syncable. The same file loads in both runtimes:
  # in the compiled browser app every write also records an outbox mutation in
  # the same local transaction; on the server the concern only provides the
  # shared column conventions (uuid ids, server_version, sync_state).
  module Syncable
    extend ActiveSupport::Concern

    included do
      extend InstantRecord::RuntimeScoped
      extend InstantRecord::SyncActions::ClassMethods

      before_create :assign_instant_record_uuid

      # Guarded at call time, not include time, so the same class works in
      # both runtimes and tests can stub the runtime without re-including.
      # Capture the server-confirmed row snapshot BEFORE the first unacked
      # local write mutates the row, inside the same transaction as the write
      # and outbox insert so rollbacks undo all three atomically.
      before_create  { capture_confirmed_snapshot(true) if instant_record_local_write? && !InstantRecord::SyncActions.recording_client_mutator? }
      before_update  { capture_confirmed_snapshot(false) if instant_record_local_write? && !InstantRecord::SyncActions.recording_client_mutator? }
      before_destroy { capture_confirmed_snapshot(false) if instant_record_local_write? && !InstantRecord::SyncActions.recording_client_mutator? }

      # after_create/update/destroy run INSIDE the wrapping transaction
      # (unlike after_commit), which is what gives us write+outbox atomicity.
      before_save do
        if instant_record_local_write?
          if persisted? && InstantRecord::SyncActions.recording_client_mutator?
            InstantRecord::SyncActions.client_frame.capture_before(self, "update")
          end
          self.sync_state = "pending"
        end
      end
      before_destroy do
        if instant_record_local_write? && InstantRecord::SyncActions.recording_client_mutator?
          InstantRecord::SyncActions.client_frame.capture_before(self, "destroy")
        end
      end
      after_create do
        if instant_record_local_write?
          if InstantRecord::SyncActions.recording_client_mutator?
            InstantRecord::SyncActions.client_frame.record_create(self)
          else
            record_outbox_mutation("create")
          end
        end
      end
      after_update     { record_outbox_mutation("update") if instant_record_local_write? && !InstantRecord::SyncActions.recording_client_mutator? }
      after_destroy    { record_outbox_mutation("destroy") if instant_record_local_write? && !InstantRecord::SyncActions.recording_client_mutator? }
      after_validation { @hold_for = nil if errors.any? } if respond_to?(:after_validation)
      after_save       { @hold_for = nil }
      after_destroy    { @hold_for = nil }
      # One of this device's own is forgotten once the server accepts it: it may yet be undone.
      after_destroy    { InstantRecord::WriteStatus.forget(self.class.name, id) if InstantRecord.browser? && InstantRecord::Client.applying_remote? }
      after_rollback   { @hold_for = nil } if respond_to?(:after_rollback)

      # Server-originated writes (jobs, console, seeds) are change-logged so
      # they stream to clients like any other change. Client row mutations are
      # excluded — MutationApplier versions and logs those itself. Server-replayed
      # sync_actions enforce SyncScope, bump versions, and log changes through
      # InstantRecord::SyncActions server hooks (no-ops in compiled builds).
      before_create do
        if instant_record_server_mutator_write?
          InstantRecord::SyncActions.server_authorize_create!(self)
          self.server_version = 1
          self.sync_state = "synced"
        elsif instant_record_server_write?
          self.server_version = 1
        end
      end
      before_update do
        if instant_record_server_mutator_write?
          InstantRecord::SyncActions.server_authorize_update_before!(self)
          self.server_version += 1
          self.sync_state = "synced"
        elsif instant_record_server_write?
          self.server_version += 1
        end
      end
      before_destroy do
        if instant_record_server_mutator_write?
          InstantRecord::SyncActions.server_authorize_destroy!(self)
        end
      end
      after_create do
        if instant_record_server_mutator_write?
          InstantRecord::SyncActions.server_finalize_create!(self)
        elsif instant_record_server_write?
          record_server_change("create")
        end
      end
      after_update do
        if instant_record_server_mutator_write?
          InstantRecord::SyncActions.server_finalize_update!(self)
        elsif instant_record_server_write?
          record_server_change("update")
        end
      end
      after_destroy do
        if instant_record_server_mutator_write?
          InstantRecord::SyncActions.server_finalize_destroy!(self)
        elsif instant_record_server_write?
          record_server_change("destroy")
        end
      end

      server_only do
        require "instant_record/change_clocks"

        after_find do
          InstantRecord::SyncActions.server_note_read(self) if instant_record_server_mutator_write?
        end
        # MutationApplier logs what its destroy takes along: these note each
        # destroy and create there in order, and which of them were undone.
        before_destroy do
          # Loaded without the columns that say who hears of it: read them while
          # the row is there. Without them it would be addressed to no one or everyone.
          if ActiveSupport::IsolatedExecutionState[:instant_record_cascaded_destroys] && !new_record?
            columns = [self.class.instant_record_sync_scope, self.class.instant_record_sync_partition&.column].compact
            whole = columns.all? { |column| has_attribute?(column) }
            @cascaded_row = whole ? self : self.class.unscoped.find_by(self.class.primary_key => id)
          end
        end
        after_destroy { note_cascaded(@cascaded_row, true) unless new_record? || instant_record_server_mutator_write? }
        after_create { note_cascaded(self, false) }

        define_method(:note_cascaded) do |row, gone|
          events = ActiveSupport::IsolatedExecutionState[:instant_record_cascaded_destroys]
          next unless events && row

          event = { row: row, gone: gone, undone: false }
          events << event
          self.class.current_transaction.after_rollback { event[:undone] = true }
        end
        private :note_cascaded

        # Active Record runs after_update even when the UPDATE matched no row, as
        # when a concurrent destroy removed it. Logging that would bring it back.
        # The flag is the one Active Record decides its commit callbacks by.
        define_method(:record_server_change) do |operation|
          super(operation) unless operation == "update" && !_trigger_update_callback
        end
        private :record_server_change
      end
    end

    # Plain methods, not attr_accessor inside `included`: the compiler that carries a model
    # into the browser reads these, and cannot read an accessor declared in that block.
    def hold_for
      @hold_for
    end

    def hold_for=(seconds)
      @hold_for = seconds
    end

    def last_outbox_mutation_id
      @last_outbox_mutation_id
    end

    # How this record's last local write stands: an InstantRecord::WriteStatus.
    # For a list use InstantRecord.write_statuses(records), which asks once.
    def write_status
      InstantRecord::WriteStatus.find(self.class.name, id)
    end

    # The next save changes this held write in place of queuing another. :nodoc:
    def amend_outbox_mutation(mutation)
      @amends_mutation = mutation
    end

    def destroy(hold_for: nil)
      return super() if hold_for.nil?

      @hold_for = nil
      previous = InstantRecord::Client.enter_hold(hold_for)
      begin
        super()
      ensure
        InstantRecord::Client.leave_hold(previous)
      end
    end

    def destroy!(hold_for: nil)
      return super() if hold_for.nil?

      @hold_for = nil
      previous = InstantRecord::Client.enter_hold(hold_for)
      begin
        super()
      ensure
        InstantRecord::Client.leave_hold(previous)
      end
    end

    class_methods do
      def instant_record_syncable? = true

      # Declare a bounded sync window: only the newest `limit` rows (per
      # `partition_by` value when given) sync to fresh clients; older rows
      # arrive on demand via InstantRecord.fetch_history and the browser
      # evicts beyond the window at boot. Models without a declaration keep
      # full sync.
      def sync_window(limit:, partition_by: nil)
        @instant_record_sync_window = InstantRecord::SyncWindow.new(self, limit: limit, partition_by: partition_by)
      end

      def instant_record_sync_window
        @instant_record_sync_window
      end

      # Keep a model's rows to the client they belong to. `column` holds the
      # owner's scope, the value InstantRecord.config.scope_from reads off each
      # sync request: a client is sent the rows whose column equals its scope
      # and the rows where it is NULL, which belong to everyone. A create is
      # stamped with the sender's scope, and a row of another scope cannot be
      # changed or removed. Models without a declaration sync to every client.
      def sync_scope(column)
        @instant_record_sync_scope = column.to_s
      end

      def instant_record_sync_scope
        @instant_record_sync_scope
      end

      # Partition a model's rows and change feed by a tenant/workspace column
      # (e.g. `sync_partition :mailbox_id`). Partitioned models never sync on
      # unpartitioned requests; a client selects a partition via
      # `X-Instant-Record-Partition` (or `config.partition_from`) and receives
      # only that partition's rows and events.
      def sync_partition(column, name: nil)
        @instant_record_sync_partition = InstantRecord::SyncPartition.new(self, column, name: name)
      end

      def instant_record_sync_partition
        @instant_record_sync_partition
      end

      # The rows of this model a client with `scope` may be sent.
      def instant_record_visible_to(scope)
        column = instant_record_sync_scope
        column ? where(column => [nil, scope.presence].uniq) : all
      end

      # This record carries a file: bytes too large for a column, kept beside
      # the record and never inside it. In the browser they are written first
      # to the origin's private file system (frontend/files.js), so they are
      # there with no connection. They reach the server in the background, and
      # another device fetches them when it asks. The record is what syncs,
      # and its sync rules are the file's: who may be sent the record may read
      # its bytes, who may write it may send them. A file never changes: new
      # bytes are a new record. `max_size` is the most bytes the server takes
      # for one.
      def sync_file(max_size: nil, chunk_size: nil)
        @instant_record_sync_file = true
        @instant_record_file_max_size = max_size
        @instant_record_file_chunk_size = chunk_size
      end

      def instant_record_sync_file
        @instant_record_sync_file
      end

      def instant_record_file_max_size
        @instant_record_file_max_size
      end

      def instant_record_file_chunk_size
        @instant_record_file_chunk_size
      end

      # Observe a value from the server that last-write-wins threw away. The
      # block runs with the losing attribute hash at the moment it is dropped,
      # which is the only moment it exists in this runtime — the gem assigns
      # nothing, fires no callback, and keeps no copy.
      def on_discarded_change(&block)
        @instant_record_discarded_change_handler = block
      end

      def instant_record_discarded_change_handler
        @instant_record_discarded_change_handler
      end

      # Hear of a write that came back: refused by the server, overwritten by a
      # newer change, or set aside after server errors. The block runs on the
      # client only, once for each, with the record's InstantRecord::WriteStatus,
      # and never on the server. The record itself may be gone, as a refused
      # create is. A write made in the block syncs like any other.
      def on_returned_write(&block)
        @instant_record_returned_write_handler = block
      end

      def instant_record_returned_write_handler
        @instant_record_returned_write_handler
      end

      # Transform queued client outbox payloads before MutationApplier writes
      # them on the server. Handles rolling-deploy schema skew (N-1 -> N
      # upcasts and N+1 -> N downcasts) without rejecting offline writes.
      def upcast_outbox(from: nil, to: nil, operation: nil, &block)
        return nil if InstantRecord.browser?
        raise ArgumentError, "upcast_outbox requires a block" unless block

        @instant_record_outbox_upcasters ||= []
        @instant_record_outbox_upcasters << { from: from, to: to, operation: operation, transform: block }
        nil
      end

      def instant_record_outbox_upcasters
        inherited = superclass.respond_to?(:instant_record_outbox_upcasters) ? superclass.instant_record_outbox_upcasters : []
        inherited + (@instant_record_outbox_upcasters || [])
      end

      # Deterministic replay hook for GGPO dirty-row rebasing. When incoming
      # server truth rewinds a dirty row to its confirmed snapshot, this block
      # receives `(record, mutation)` for each remaining unacked mutation so
      # custom domain mutators (e.g. counters, set merges, state transitions)
      # can replay deterministically on top of server truth. Return `:destroy`
      # to delete the row, truthy to keep the mutated record, or `nil`/`:default`
      # to fall back to standard attribute replay.
      def on_replay_mutation(&block)
        @instant_record_replay_mutation_handler = block
      end

      def instant_record_replay_mutation_handler
        @instant_record_replay_mutation_handler
      end

      # Declare how same-column concurrent collisions resolve on this column:
      #   :lww         - last-write-wins by server-anchored HLC (default)
      #   :union       - 3-way set/collection union (arrays, JSON arrays, CSV, hashes)
      #   :server_wins - server's already-committed value wins on collision
      def sync_merge(column, policy)
        policy = policy.to_sym
        unless %i[lww union server_wins].include?(policy)
          raise ArgumentError, "Unknown sync_merge policy #{policy.inspect}; expected :lww, :union, or :server_wins"
        end

        @instant_record_merge_policies ||= {}
        @instant_record_merge_policies[column.to_s] = policy
      end

      def instant_record_merge_policies
        parent = superclass.respond_to?(:instant_record_merge_policies) ? superclass.instant_record_merge_policies : {}
        @instant_record_merge_policies ? parent.merge(@instant_record_merge_policies) : parent
      end

      def instant_record_merge_policy(column)
        instant_record_merge_policies[column.to_s] || :lww
      end
    end

    private

    def instant_record_local_write?
      InstantRecord.browser? && !InstantRecord::Client.applying_remote?
    end

    def instant_record_server_write?
      !InstantRecord.browser? && !InstantRecord.applying_client_mutation?
    end

    def instant_record_server_mutator_write?
      !InstantRecord.browser? && InstantRecord::SyncActions.enforcing_server_mutator?
    end

    def assign_instant_record_uuid
      return unless InstantRecord::Host.blank_id?(id)

      frame = InstantRecord::SyncActions.active_frame
      self.id = frame ? frame.next_uuid : SecureRandom.uuid
    end

    def capture_confirmed_snapshot(creating)
      InstantRecord::Client::Rebaser.capture_before_local_write(self.class, id, creating)
    end

    def record_outbox_mutation(operation)
      changes_payload =
        case operation
        when "create"  then InstantRecord.wire_attributes(attributes)
        when "update"  then InstantRecord.wire_attributes(saved_changes.transform_values(&:last))
        when "destroy" then {}
        end

      hlc = InstantRecord::HLC.tick
      amended = @amends_mutation
      @amends_mutation = nil
      if amended && operation == "update"
        rewrite_outbox_mutation(amended, changes_payload, hlc)
        return
      end

      hold = consume_hold_for
      release_at = hold ? Time.now.utc + hold : nil
      rollback_payload = release_at ? capture_rollback_payload(operation) : nil

      mutation = InstantRecord::OutboxMutation.create!(
        record_type: self.class.name,
        record_id: id,
        operation: operation,
        changes_payload: changes_payload,
        base_version: self[:server_version] || 0,
        release_at: release_at,
        rollback_payload: rollback_payload
      )
      InstantRecord::HLC.set_mutation_hlc(mutation.id, hlc)
      if operation == "destroy"
        InstantRecord::HLC.delete_row_hlc(self.class.name, id)
      else
        InstantRecord::HLC.set_row_hlc(self.class.name, id, hlc, force: true)
      end
      @last_outbox_mutation_id = mutation.id

      if InstantRecord::Client.capturing_changes?
        changed_cols = operation == "update" ? saved_changes.keys : nil
        InstantRecord::Client.note_record_change(self, operation, changed_columns: changed_cols)
      end
    end

    # A held write takes the changes of this save into itself. It keeps its
    # place, its release and the snapshot that undoing it goes back to. A column
    # that a newer server change has since taken over is let go of: with its new
    # clock this write would win it back.
    def rewrite_outbox_mutation(mutation, changes, hlc)
      kept = mutation.changes_payload || {}
      if mutation.operation == "update"
        current = InstantRecord.wire_attributes(attributes)
        # A date or a decimal in the payload is text by now, and is not here.
        kept = kept.select { |name, value| current[name] == value || (!value.nil? && !current[name].nil? && current[name].to_s == value.to_s) }
      end
      mutation.update!(changes_payload: kept.merge(changes))
      InstantRecord::HLC.set_mutation_hlc(mutation.id, hlc)
      InstantRecord::HLC.set_row_hlc(self.class.name, id, hlc, force: true)
      @last_outbox_mutation_id = mutation.id
      return unless InstantRecord::Client.capturing_changes?

      InstantRecord::Client.note_record_change(self, "update", changed_columns: saved_changes.keys)
    end

    def consume_hold_for
      raw = @hold_for
      @hold_for = nil
      raw = InstantRecord::Client.current_hold_for if raw.nil?
      return nil if raw.nil?

      seconds = raw.to_f
      raise ArgumentError, "hold_for must be non-negative" if seconds < 0.0
      return nil if seconds == 0.0

      seconds
    end

    def capture_rollback_payload(operation)
      case operation
      when "create"
        nil
      when "update"
        previous = attributes.merge(saved_changes.transform_values(&:first))
        InstantRecord.snapshot_attributes(previous)
      when "destroy"
        InstantRecord.snapshot_attributes(attributes)
      end
    end

    # Mirrors MutationApplier's log_change/log_destroy payload shapes.
    def record_server_change(operation)
      hlc = InstantRecord::HLC.tick(node: InstantRecord::HLC::SERVER_NODE)
      change = InstantRecord::Change.create!(
        record_type: self.class.name,
        record_id: id,
        operation: operation,
        version: operation == "destroy" ? 0 : self[:server_version],
        attributes_payload: operation == "destroy" ? {} : InstantRecord.wire_attributes(attributes),
        scope: InstantRecord.scope_of(self),
        partition: InstantRecord.partition_of(self)
      )
      unless InstantRecord.browser?
        return if operation != "destroy" && InstantRecord::ChangeClocks.store(change, self, hlc)
      end
      InstantRecord::HLC.set_change_hlc(change.id, hlc)
      if operation == "destroy"
        InstantRecord::HLC.delete_record_hlc(self.class.name, id)
      else
        InstantRecord::HLC.set_record_hlc(self.class.name, id, hlc)
      end
    end
  end
end
