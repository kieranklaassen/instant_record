# frozen_string_literal: true

module InstantRecord
  class << self
    # record_payload for many records, with their clocks read together. The
    # same hashes, key for key. Server only, so it is kept out of
    # instant_record.rb, which the browser build compiles.
    # Plain unloaded relations are read directly from Active Record's result
    # without loading the relation, and returned attribute strings may be frozen.
    def record_payloads(records)
      if PayloadBatch.direct_relation?(records)
        result = records.send(:exec_main_query)
        return [] if result.empty?

        if (payloads = PayloadBatch.direct_payloads(records, result))
          return payloads
        end

        rows = records.send(:instantiate_records, result)
        return PayloadBatch.record_payloads_from_rows(rows, PayloadBatch::RowReader.new)
      end

      # Asked first: to_a loads the relation.
      reader = PayloadBatch::RowReader.new if PayloadBatch.alike?(records)
      PayloadBatch.record_payloads_from_rows(records.to_a, reader)
    end
  end

  # The clocks of a batch of rows, read a slice at a time rather than one by one.
  module PayloadBatch
    # Keys per query, under every supported database's bind limit.
    SLICE = 500

    SYNC_STATE = "sync_state"
    SERVER_VERSION = "server_version"
    CREATED_AT = "created_at"
    UTC_DATETIME_RE = /\A\d{4}-(?:(?:0[13578]|1[02])-(?:0[1-9]|[12]\d|3[01])|(?:0[469]|11)-(?:0[1-9]|[12]\d|30)|02-(?:0[1-9]|1\d|2[0-8])) (?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d\.\d{6}\z/
    SYNCABLE_FILE = InstantRecord::Syncable.instance_method(:assign_instant_record_uuid).source_location&.first
    DEFAULT_RECORD_PAYLOADS = InstantRecord.singleton_class.instance_method(:record_payloads)
    private_constant :SYNCABLE_FILE, :SYNC_STATE, :SERVER_VERSION, :CREATED_AT, :UTC_DATETIME_RE, :DEFAULT_RECORD_PAYLOADS

    # `record.attributes` for rows of one query. That call makes an object per
    # column to learn which columns a row has. Rows of one query and class have
    # the same, so it is asked of the first and the rest are read by name.
    class RowReader
      def initialize
        @names = {}.compare_by_identity
        @wire_names = {}.compare_by_identity
      end

      def attributes(record)
        names = @names.fetch(record.class) { return learn(record, @names) }
        return record.attributes unless names

        found = {}
        names.each { |name| found[name] = record._read_attribute(name) }
        found
      end

      # The same in wire form, as wire_hash makes it, in one hash per row.
      def wire_attributes(record)
        names = @wire_names.fetch(record.class) do
          return PayloadBatch.wire_hash(learn(record, @wire_names, except: SYNC_STATE))
        end
        return PayloadBatch.wire_hash(record.attributes) unless names

        found = {}
        names.each do |name|
          value = record._read_attribute(name)
          found[name] = value.respond_to?(:usec) ? value.iso8601(InstantRecord::TIME_PRECISION) : value
        end
        found
      end

      private

      # A model that answers for its attributes itself is asked, row by row. So
      # is one whose callbacks see each row as it loads: they can leave a row
      # with other columns, or the same in another order. Syncable's own
      # after_find does neither. A model that overrides how Active Record makes
      # its rows is not looked for.
      def learn(record, names, except: nil)
        given = record.attributes
        names[record.class] = PayloadBatch.plain_model?(record.class) ? (given.keys - [except]).map!(&:-@) : nil
        given
      end
    end

    class << self
      # Whether `rows` are the rows of one query, untouched. A loaded relation,
      # one with methods of its own and an association's collection can hold
      # rows that came another way.
      def alike?(rows)
        rows.is_a?(ActiveRecord::Relation) && !rows.is_a?(ActiveRecord::Associations::CollectionProxy) &&
          !rows.loaded? && !rows.eager_loading? &&
          rows.singleton_methods.empty? && rows.singleton_class.ancestors.second == rows.class
      end

      # Stamps by metadata key, as stored: the single reads send a stamp
      # whatever its form, so these do not filter (HLC.change_hlcs does).
      # Checked out and uncached like Change.poll, for the same reasons: a
      # streaming loop reads these once per poll.
      def stamps(keys)
        stored_stamps(keys.uniq).to_h
      end

      # Change#as_event with the change's clock already read. Change is compiled
      # for the browser, so its own method is left as it is.
      def event(change, stamp)
        event = {
          type: change.record_type,
          id: change.record_id,
          operation: change.operation,
          version: change.version,
          attributes: change.attributes_payload
        }
        event[:hlc] = stamp if stamp
        event
      end

      # The stamps of many changes, by change id. A change that has none is left out.
      def change_stamps(changes)
        change_stamps_for_ids(changes.to_a.map(&:id))
      end

      def change_stamps_for_ids(ids)
        result = {}
        if ids.all? { |id| id.is_a?(Integer) && id >= 0 }
          stored_stamps(ids.uniq, HLC::CHANGE_PREFIX).each do |key, stamp|
            result[key.delete_prefix(HLC::CHANGE_PREFIX).to_i] = stamp if stamp
          end
        else
          keys = ids.map { |id| "#{HLC::CHANGE_PREFIX}#{id}" }
          found = stamps(keys)
          ids.zip(keys) do |id, key|
            stamp = found[key]
            result[id] = stamp if stamp
          end
        end
        result
      end

      # Single-pass wire hash construction (omits sync_state, formats timestamps).
      # Always builds a fresh hash so frozen or shared custom attribute hashes
      # are never mutated.
      def wire_hash(attributes)
        out = {}
        attributes.each do |key, value|
          next if key == SYNC_STATE

          out[key] = value.respond_to?(:usec) ? value.iso8601(InstantRecord::TIME_PRECISION) : value
        end
        out
      end

      def plain_model?(model)
        model.instance_method(:attributes).owner == ActiveRecord::AttributeMethods &&
          model.instance_method(:_read_attribute).owner == ActiveRecord::AttributeMethods::Read &&
          model._initialize_callbacks.none? &&
          only_syncable_find_callbacks?(model)
      end

      def default_record_payloads?
        InstantRecord.singleton_class.instance_method(:record_payloads) == DEFAULT_RECORD_PAYLOADS
      end

      def direct_relation?(records)
        alike?(records) &&
          records.preload_values.empty? && records.includes_values.empty? &&
          records.lock_value.nil? && !records.scheduled? &&
          !InstantRecord::SyncActions.enforcing_server_mutator? &&
          direct_plain_model?(records.model)
      end

      # Execute a `limit + 1` keyset page on `relation`, bypassing Active Record
      # instantiation for rows 1..N when `direct_payloads` succeeds. Always
      # returns `{ records:, has_more:, next_before: }`, falling back cleanly
      # before or after `exec_main_query` without re-querying.
      def page_payloads(relation, limit:, allow_nil_cursor: false)
        unless limit.is_a?(Integer) && limit.positive?
          raise ArgumentError, "limit must be a positive integer (got #{limit.inspect})"
        end

        query = relation.limit(limit + 1)
        if default_record_payloads? && direct_relation?(query) && plain_created_at_reader?(query.model)
          result = query.send(:exec_main_query)
          return { records: [], has_more: false, next_before: nil } if result.empty?

          model = query.model
          overflow = result.rows.size > limit
          page_size = overflow ? limit : result.rows.size
          created_at_index = result.columns.index(CREATED_AT)
          created_at_type = model.attribute_types[CREATED_AT] || result.column_types[CREATED_AT]

          if created_at_index && created_at_type && (payloads = direct_payloads(query, result, limit: page_size))
            last_raw = result.rows[page_size - 1][created_at_index]
            cursor_at =
              if fast_kind(created_at_type) == :utc_datetime && last_raw.is_a?(String) && UTC_DATETIME_RE.match?(last_raw)
                value = "#{last_raw}Z"
                value.setbyte(10, 84) # "T"
                value
              else
                deserialized = created_at_type.deserialize(last_raw)
                deserialized&.getutc&.iso8601(InstantRecord::TIME_PRECISION)
              end

            if cursor_at
              return {
                records: payloads,
                has_more: overflow,
                next_before: { created_at: cursor_at, id: payloads.last[:id] }
              }
            elsif allow_nil_cursor
              return { records: payloads, has_more: false, next_before: nil }
            end
          end

          page_result = overflow ? ActiveRecord::Result.new(result.columns, result.rows.first(page_size), result.column_types) : result
          rows = query.send(:instantiate_records, page_result)
          return page_from_rows(rows, record_payloads_from_rows(rows, RowReader.new), overflow: overflow, allow_nil_cursor: allow_nil_cursor)
        end

        fetched = query.to_a
        rows = fetched.first(limit)
        page_from_rows(rows, InstantRecord.record_payloads(rows), overflow: fetched.size > limit, allow_nil_cursor: allow_nil_cursor)
      end

      # The payloads of a direct_relation?'s rows, made from the raw values of
      # `result`, which has one row or more. Nil when its columns are not each
      # an attribute of their own.
      def direct_payloads(relation, result, limit: nil)
        model = relation.model
        sti_col = model.inheritance_column
        return if sti_col && !sti_col.empty? && result.includes_column?(sti_col)

        columns = result.columns
        col_index = {}
        columns.each_with_index { |name, i| col_index[name] = i }
        pk = -model.primary_key
        return unless col_index.size == columns.size && col_index.key?(pk)

        model_types = model.attribute_types
        column_types = result.column_types.reject { |name, _| model_types.key?(name) }

        # Row 0 is made by Active Record, for the attributes' names and order
        # and for what no column holds.
        rows = result.rows
        count = limit && limit < rows.size ? limit : rows.size
        return [] if count <= 0

        first_record = model.send(:instantiate_instance_of, model, columns.zip(rows[0]).to_h, column_types)
        first_attrs = first_record.attributes
        return unless first_attrs.keys.all? { |name| col_index.key?(name) }

        first_version = first_record[:server_version]
        return unless first_version.nil? || col_index.key?(SERVER_VERSION)

        type_of = ->(name) { column_types[name] || model_types[name] }
        names = (first_attrs.keys - [SYNC_STATE]).map!(&:-@)
        indexes = names.map { |name| col_index[name] }
        types = names.map(&type_of)
        kinds = types.map { |type| fast_kind(type) }
        # A row's id and version are the ones in its attributes, unless those
        # may be in wire form: then the type they are read with.
        raw_type = lambda do |name|
          type = type_of.(name)
          type unless names.include?(name) && %i[string integer].include?(fast_kind(type))
        end
        id_index = col_index[pk]
        id_type = raw_type.(pk)
        version_index = col_index[SERVER_VERSION]
        version_type = raw_type.(SERVER_VERSION) if version_index
        copy_strings = model.connection_pool.with_connection(&:query_cache_enabled)
        type_name = model.name
        key_prefix = "#{HLC::RECORD_PREFIX}#{type_name}:"
        first_id = first_record.id
        keys = ["#{key_prefix}#{first_id}"]
        payloads = [{ type: type_name, id: first_id, version: first_version, attributes: wire_hash(first_attrs) }]
        width = names.size
        r = 1
        while r < count
          raw = rows[r]
          attrs = {}
          i = 0
          while i < width
            value = raw[indexes[i]]
            case kinds[i]
            when :string
              if value.nil? || value.is_a?(String)
                value = String.new(value) if copy_strings && !value.frozen?
              else
                value = types[i].deserialize(value)
              end
            when :integer
              value = types[i].deserialize(value) unless value.nil? || value.is_a?(Integer)
            when :utc_datetime
              if value.is_a?(String) && UTC_DATETIME_RE.match?(value)
                value = "#{value}Z"
                value.setbyte(10, 84) # "T"
              elsif !value.nil?
                value = wire_value(types[i].deserialize(value))
              end
            else
              value = wire_value(types[i].deserialize(value))
            end
            attrs[names[i]] = value
            i += 1
          end

          id = id_type ? id_type.deserialize(raw[id_index]) : attrs[pk]
          version = version_type ? version_type.deserialize(raw[version_index]) : attrs[SERVER_VERSION]
          keys << "#{key_prefix}#{id}"
          payloads << { type: type_name, id: id, version: version, attributes: attrs }
          r += 1
        end
        attach_stamps!(payloads, keys)
      end

      def record_payloads_from_rows(rows, reader)
        payloads = rows.map do |record|
          {
            type: record.class.name,
            id: record.id,
            version: record[:server_version],
            attributes: reader ? reader.wire_attributes(record) : wire_hash(record.attributes)
          }
        end
        keys = payloads.map { |payload| "#{HLC::RECORD_PREFIX}#{payload[:type]}:#{payload[:id]}" }
        attach_stamps!(payloads, keys)
      end

      private

      # [key, stamp] pairs, as stored, of distinct `names`: whole keys, or the
      # integers that follow `prefix`.
      def stored_stamps(names, prefix = nil)
        rows = []
        return rows if names.empty?

        SyncMetadata.connection_pool.with_connection do |conn|
          SyncMetadata.uncached do
            key = conn.quote_column_name("key")
            select = "SELECT #{key}, #{conn.quote_column_name("value")} " \
                     "FROM #{conn.quote_table_name(SyncMetadata.table_name)} WHERE #{key}"

            start = 0
            while start < names.size
              slice = names[start, SLICE]
              if prefix || slice.all? { |name| plain_sql_string?(name) }
                sql = slice.size == 1 ? "#{select} = '#{prefix}#{slice[0]}'" : "#{select} IN ('#{prefix}#{slice.join("','#{prefix}")}')"
                rows.concat(conn.select_rows(sql, "InstantRecord::SyncMetadata Pluck"))
              else
                rows.concat(SyncMetadata.where(key: slice).pluck(:key, :value))
              end
              start += SLICE
            end
          end
        end
        rows
      end

      def attach_stamps!(payloads, keys)
        found = stamps(keys)
        return payloads if found.empty?

        payloads.each_index do |i|
          stamp = found[keys[i]]
          payloads[i][:hlc] = stamp if stamp
        end
      end

      def only_syncable_find_callbacks?(model)
        cbs = model._find_callbacks
        return true if cbs.empty?
        return false unless model.respond_to?(:instant_record_syncable?) && model.instant_record_syncable?

        cbs.all? do |cb|
          cb.kind == :after && cb.filter.is_a?(Proc) && cb.filter.source_location&.first == SYNCABLE_FILE
        end
      end

      def plain_sql_string?(k)
        k.is_a?(String) &&
          (k.encoding == Encoding::UTF_8 || k.encoding == Encoding::US_ASCII) &&
          k.valid_encoding? &&
          !k.include?("'") && !k.include?("\\") && !k.include?("\0")
      end

      def direct_plain_model?(model)
        plain_model?(model) &&
          model.instance_method(:read_attribute).owner == ActiveRecord::AttributeMethods::Read &&
          model.instance_method(:[]).owner == ActiveRecord::AttributeMethods &&
          model.instance_method(:id).owner == ActiveRecord::AttributeMethods::PrimaryKey &&
          model.instance_method(:init_with_attributes).owner == ActiveRecord::Core &&
          model.method(:attributes_builder).owner == ActiveRecord::ModelSchema::ClassMethods &&
          model.method(:instantiate_instance_of).owner == ActiveRecord::Persistence::ClassMethods &&
          model.method(:_load_from_sql).owner == ActiveRecord::Querying &&
          model.method(:_query_by_sql).owner == ActiveRecord::Querying &&
          model.primary_key.is_a?(String) &&
          !model.attribute_aliases.key?(SERVER_VERSION) &&
          !model.attribute_aliases.key?(model.primary_key)
      end

      def page_from_rows(rows, payloads, overflow:, allow_nil_cursor:)
        last = rows.last
        next_before =
          if last && (!allow_nil_cursor || last.created_at)
            {
              created_at: last.created_at.getutc.iso8601(InstantRecord::TIME_PRECISION),
              id: last.id
            }
          end
        {
          records: payloads,
          has_more: allow_nil_cursor ? (overflow && !next_before.nil?) : overflow,
          next_before: next_before
        }
      end

      def plain_created_at_reader?(model)
        model.define_attribute_methods unless model.attribute_methods_generated?
        model.method_defined?(CREATED_AT) &&
          !model.attribute_aliases.key?(CREATED_AT) &&
          model.instance_method(CREATED_AT).owner.instance_of?(ActiveRecord::AttributeMethods::GeneratedAttributeMethods)
      end

      def wire_value(value)
        value.respond_to?(:usec) ? value.iso8601(InstantRecord::TIME_PRECISION) : value
      end

      # The kind of stored value that is sent without asking its type. Nil when
      # the type is always asked.
      def fast_kind(type)
        if type.instance_of?(ActiveModel::Type::String) || type.instance_of?(ActiveRecord::Type::Text)
          :string
        elsif type.instance_of?(ActiveModel::Type::Integer) ||
              type.instance_of?(ActiveModel::Type::BigInteger) ||
              (defined?(ActiveRecord::ConnectionAdapters::SQLite3Adapter::SQLite3Integer) &&
               type.instance_of?(ActiveRecord::ConnectionAdapters::SQLite3Adapter::SQLite3Integer))
          :integer
        elsif utc_datetime_type?(type)
          :utc_datetime
        end
      end

      def utc_datetime_type?(type)
        if type.instance_of?(ActiveRecord::AttributeMethods::TimeZoneConversion::TimeZoneConverter)
          zone = Time.zone
          return false unless zone.nil? || zone.tzinfo&.canonical_identifier == "Etc/UTC"

          type = type.__getobj__
        end
        (type.instance_of?(ActiveModel::Type::DateTime) ||
          (type.instance_of?(ActiveRecord::Type::DateTime) && type.is_utc?)) &&
          (type.precision.nil? || type.precision >= InstantRecord::TIME_PRECISION)
      end
    end
  end
end
