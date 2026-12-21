require "digest"
require "fileutils"
require "sqlite3"
require "active_record"
require "instant_record/compiler/browser_migrations"

module InstantRecord
  module Native
    module Dev
      # One SQLite file that stands for one database of one app on one
      # simulator. Its tables are those of db/schema.rb.
      #
      # A schema that has changed is given a new file, every row of every
      # table copied across on the columns both have, so that writes still
      # queued or held, notices, and rows no server has are there afterwards.
      # The file before is kept beside it.
      class Replica
        class Unreadable < StandardError; end

        NAME = /\A[A-Za-z0-9-]{1,120}\z/
        STAMP = "dev_schema".freeze
        # Counted up when what is made of a schema changes.
        FORMAT = 2
        KEPT = 5
        BUSY_TIMEOUT_MS = 5000
        KEPT_BY_RAILS = %w[schema_migrations ar_internal_metadata].freeze

        attr_reader :path

        def initialize(folder:, name:, schema:, synced_tables:, say: ->(line) { warn line })
          # It becomes a file's name.
          raise ArgumentError, "Not a replica's name: #{name.inspect}" unless NAME.match?(name.to_s)

          @path = File.join(folder, "#{name}.sqlite3")
          @schema = schema
          @synced_tables = synced_tables
          @say = say
        end

        # Make the file as the schema now has it. Active Record is connected
        # to another file while that happens, so the caller connects after.
        def prepare
          text = self.class.sqlite_schema(File.read(@schema), synced_tables: @synced_tables)
          wanted = Digest::SHA256.hexdigest("#{FORMAT}\n#{text}")
          # Stopped between the two renames of a changed schema.
          restore_before
          fresh = !File.exist?(@path) || File.zero?(@path)
          return false if !fresh && stamp == wanted

          FileUtils.mkdir_p(File.dirname(@path))
          building = "#{@path}.building"
          remove(building)
          build(building, text, wanted)
          if fresh
            checkpoint!(building)
            remove_companions(@path)
            File.rename(building, @path)
          else
            replace(building, wanted)
          end
          true
        ensure
          remove("#{@path}.building")
        end

        private

        def stamp
          raw(@path) { |db| db.get_first_value("SELECT value FROM instant_record_sync_metadata WHERE key = ?", [STAMP]) }
        rescue SQLite3::SQLException
          nil
        end

        def build(file, text, wanted)
          Boot::OnlyReplicas.building(file) do
            connection = ActiveRecord::Base.connection
            # It is read into nothing but this new file.
            unless connection.adapter_name == "SQLite" && File.expand_path(connection.pool.db_config.database) == File.expand_path(file)
              raise Unreadable, "Active Record is not connected to #{file}"
            end
            statements(text).each { |line, statement| run_statement(line, statement) }
          end
          version = InstantRecord::Compiler::BrowserMigrations.schema_version_from_source(text).to_s
          raw(file) do |db|
            raise Unreadable, "db/schema.rb has no table instant_record_sync_metadata. Run bin/rails db:migrate." unless tables(db).include?("instant_record_sync_metadata")

            put(db, STAMP, wanted)
            # As the compiled app writes it, so that a library given this file
            # does not run old migrations on it (EntryBuilder::DATABASE).
            put(db, "schema_version", version.rjust(20, "0"))
          end
        end

        def replace(building, wanted)
          checkpoint!(@path)
          raw(building) do |db|
            mine = %w[schema_version] << STAMP
            stamps = mine.to_h { |key| [key, db.get_first_value("SELECT value FROM instant_record_sync_metadata WHERE key = ?", [key])] }
            db.execute("ATTACH DATABASE ? AS before", [@path])
            db.transaction do
              db.execute("DELETE FROM instant_record_sync_metadata")
              filled = (tables(db) & tables(db, "before") - KEPT_BY_RAILS).map { |table| copy(db, table) }
              # What a column or a table that is new would hold, the server has.
              filled << true if (@synced_tables - tables(db, "before")).any?
              db.execute("DELETE FROM instant_record_sync_metadata WHERE key = 'cursor'") if filled.any?
              stamps.each { |key, value| put(db, key, value) }
            end
          end
          checkpoint!(building)
          keep_before
          swap(building)
        rescue SQLite3::Exception => error
          raise Unreadable, "The replica could not take the new schema, and was left as it was: #{error.message}. Run bin/rails instant_record:dev:reset to begin with an empty one."
        end

        def checkpoint!(file)
          row = raw(file) { |db| db.execute("PRAGMA wal_checkpoint(TRUNCATE)").first }
          return unless row

          busy = row[0]
          raise Unreadable, "The replica is busy and could not be checkpointed (busy=#{busy})." unless busy == 0
        end

        def swap(building)
          before = "#{@path}.before"
          File.rename(@path, before)
          remove_companions(@path)
          File.rename(building, @path)
        rescue SystemCallError => error
          begin
            restore_before
          rescue SystemCallError
            nil
          end
          raise Unreadable, "The replica could not be replaced with the new schema, and was left as it was: #{error.message}."
        end

        def restore_before
          before = "#{@path}.before"
          return unless !File.exist?(@path) && File.exist?(before)

          remove_companions(@path)
          File.rename(before, @path)
        end

        # The ones before that one too: going back a schema, they may hold what
        # no server has.
        def keep_before
          before = "#{@path}.before"
          return unless File.exist?(before)

          dir = File.dirname(@path)
          prefix = "#{File.basename(@path)}.before-"
          stem = "#{prefix}#{Time.now.utc.strftime("%Y%m%d%H%M%S%6N")}"
          same_tick = Dir.children(dir).select { |entry| entry == stem || entry.start_with?("#{stem}-") }
          target_name =
            if same_tick.empty?
              stem
            else
              highest = same_tick.map { |entry| entry == stem ? 0 : entry.delete_prefix("#{stem}-").to_i }.max
              format("%s-%04d", stem, highest + 1)
            end
          File.rename(before, File.join(dir, target_name))

          backups = Dir.children(dir)
            .select { |entry| entry.start_with?(prefix) }
            .sort_by { |entry| stamp, seq = entry.delete_prefix(prefix).split("-", 2); [stamp, seq.to_i] }
            .map { |entry| File.join(dir, entry) }
          FileUtils.rm_f(backups[0...-KEPT])
        end

        # True when a synced table's rows are there without all they hold.
        def copy(db, table)
          now, before = %w[main before].map { |schema| db.execute("PRAGMA #{schema}.table_info(#{quote(table)})") }
          had = before.map { |column| column[1] }
          shared, added = now.partition { |column| had.include?(column[1]) }
          return false if shared.empty?

          bare = added.select { |column| column[3] == 1 && column[4].nil? && column[5] == 0 }
          names = (shared + bare).map { |column| quote(column[1]) }.join(", ")
          values = (shared.map { |column| quote(column[1]) } + bare.map { |column| nothing(column[2]) }).join(", ")
          db.execute("INSERT INTO main.#{quote(table)} (#{names}) SELECT #{values} FROM before.#{quote(table)}")
          db.changes > 0 && added.any? && @synced_tables.include?(table)
        end

        def nothing(type)
          case type.to_s.downcase
          when /int|bool|dec|num|float|real|double/ then "0"
          when /time|date/ then "'1970-01-01 00:00:00'"
          when /json/ then "'{}'"
          else "''"
          end
        end

        def put(db, key, value)
          now = Time.now.utc.strftime("%Y-%m-%d %H:%M:%S.%6N")
          db.execute("INSERT OR REPLACE INTO instant_record_sync_metadata (key, value, created_at, updated_at) VALUES (?, ?, ?, ?)", [key, value, now, now])
        end

        def tables(db, schema = "main")
          # A search index's own tables are no one's to copy.
          db.execute("SELECT name FROM pragma_table_list WHERE schema = ? AND type = 'table' AND name NOT LIKE 'sqlite_%'", [schema]).flatten
        end

        def quote(name) = %("#{name.gsub('"', '""')}")

        def raw(file)
          db = SQLite3::Database.new(file)
          db.busy_timeout = BUSY_TIMEOUT_MS
          yield db
        ensure
          db&.close
        end

        def remove(file)
          FileUtils.rm_f(file)
          remove_companions(file)
        end

        def remove_companions(file) = FileUtils.rm_f(%w[-wal -shm -journal].map { |suffix| file + suffix })
      end
    end
  end
end

require_relative "replica/sqlite_ddl"
