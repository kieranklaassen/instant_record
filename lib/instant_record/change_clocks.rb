module InstantRecord
  # A logged change's two clocks in one statement on PostgreSQL, change first,
  # as the two calls of HLC write them; nil leaves them to those. Only for clocks
  # kept in the app's own database, and only while SyncMetadata has no `set`,
  # callback or validation of an app's own. Server only: no compiled client has
  # this file.
  module ChangeClocks
    # The callbacks every model has. Neither does anything for a new text value.
    RAILS_HOOKS = %i[cant_modify_encrypted_attributes_when_frozen normalize_changed_in_place_attributes].freeze
    # As this file was loaded, so that a linked gem folder names both alike.
    METADATA_FILE = File.join(File.dirname(__FILE__), "sync_metadata.rb")

    class << self
      # Takes no savepoint: what it raises must leave a transaction of the
      # caller's own, which undoes the write that is logged too.
      def upsert(change, record, hlc)
        write(change, record, hlc) if available?(hlc)
      end

      # In a savepoint, for a write inside a transaction of the app's own, which
      # may rescue what is raised and go on. The change's clock then stands, as
      # the first of two writes did, unless it is the one that cannot be written.
      def store(change, record, hlc)
        return unless available?(hlc)

        SyncMetadata.transaction(requires_new: true) { write(change, record, hlc) }
      rescue ActiveRecord::ConnectionFailed
        raise
      rescue ActiveRecord::StatementInvalid
        HLC.set_change_hlc(change.id, hlc)
        raise
      end

      private

      def write(change, record, hlc)
        binds = {
          "key" => ["#{HLC::CHANGE_PREFIX}#{change.id}", "#{HLC::RECORD_PREFIX}#{record.class.name}:#{record.id}"],
          "value" => [hlc], "updated_at" => [Time.now.utc]
        }.flat_map do |column, values|
          type = SyncMetadata.type_for_attribute(column)
          values.map { |value| ActiveRecord::Relation::QueryAttribute.new(column, value, type) }
        end
        table = SyncMetadata.quoted_table_name
        SyncMetadata.connection_pool.with_connection do |db|
          db.update(
            "INSERT INTO #{table} (\"key\", \"value\", \"created_at\", \"updated_at\") VALUES ($1, $3, $4, $4), ($2, $3, $4, $4) " \
            "ON CONFLICT (\"key\") DO UPDATE SET \"value\" = excluded.\"value\", \"updated_at\" = excluded.\"updated_at\" " \
            "WHERE #{table}.\"value\" IS DISTINCT FROM excluded.\"value\"", "#{SyncMetadata.name} Upsert", binds
          )
        end
        true
      end

      def available?(hlc)
        pool = SyncMetadata.connection_pool
        pool.db_config.adapter == "postgresql" && pool == ActiveRecord::Base.connection_pool && HLC.valid?(hlc) &&
          SyncMetadata.method(:set).source_location&.first == METADATA_FILE &&
          SyncMetadata.__callbacks.each_value.all? { |chain| chain.all? { |hook| RAILS_HOOKS.include?(hook.filter) } }
      end
    end
  end
end
