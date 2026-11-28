require "digest"
require "fileutils"
require "sqlite3"
require "active_record"
require "active_record/connection_adapters/sqlite3_adapter"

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
        FORMAT = 1
        KEPT_BY_RAILS = %w[schema_migrations ar_internal_metadata].freeze
        TYPES = (ActiveRecord::ConnectionAdapters::SQLite3Adapter::NATIVE_DATABASE_TYPES.keys.map(&:to_s) + %w[bigint timestamp numeric virtual]).freeze
        FOREIGN_KEY = /^\s*add_foreign_key\s+["'](\w+)["'],\s*["'](\w+)["'].*\n?/

        attr_reader :path

        def initialize(folder:, name:, schema:, synced_tables:)
          # It becomes a file's name.
          raise ArgumentError, "Not a replica's name: #{name.inspect}" unless NAME.match?(name.to_s)

          @path = File.join(folder, "#{name}.sqlite3")
          @schema = schema
          @synced_tables = synced_tables
        end

        # Make the file as the schema now has it. Active Record is connected
        # to another file while that happens, so the caller connects after.
        def prepare
          text = self.class.sqlite_schema(File.read(@schema), synced_tables: @synced_tables)
          wanted = Digest::SHA256.hexdigest("#{FORMAT}\n#{text}")
          # Stopped between the two renames of a changed schema.
          File.rename("#{@path}.before", @path) if !File.exist?(@path) && File.exist?("#{@path}.before")
          fresh = !File.exist?(@path) || File.zero?(@path)
          return false if !fresh && stamp == wanted

          FileUtils.mkdir_p(File.dirname(@path))
          building = "#{@path}.building"
          remove(building)
          build(building, text, wanted)
          fresh ? File.rename(building, @path) : replace(building, wanted)
          true
        ensure
          remove("#{@path}.building")
        end

        # db/schema.rb with what only PostgreSQL knows left out or mapped, and
        # without the foreign keys a compiled app does without.
        def self.sqlite_schema(text, synced_tables: [])
          kept = text.gsub(FOREIGN_KEY) { |line| synced_tables.include?($1) && !synced_tables.include?($2) ? "" : line }
          kept.each_line.filter_map { |line| sqlite_line(line) }.join
        end

        def self.sqlite_line(line)
          case line
          when /\A\s*(enable_extension|create_enum|create_schema|add_check_constraint|t\.check_constraint|t\.exclusion_constraint|t\.unique_constraint)\b/
            nil
          when /\A\s*create_table\b/
            line.sub(/,\s*force: :cascade/, "").sub(/id: :(?:uuid|serial)\b/) { $&.end_with?("uuid") ? "id: :string" : "id: :integer" }
              .sub(/,\s*default: -> \{[^}]*\}/, "").sub(/,\s*(?:options|charset|collation|comment): "[^"]*"/, "")
          when /\A\s*(?:t\.index|add_index)\b/
            sqlite_index(line)
          when /\A(\s*t\.)(\w+)(\s+".*)\z/m
            lead, type, rest = $1, $2, $3
            type = "json" if type == "jsonb" || type == "hstore" || rest.include?("array: true")
            type = "string" unless TYPES.include?(type)
            rest = rest.gsub(/,\s*(?:array: true|enum_type: "[^"]*"|comment: "(?:[^"\\]|\\.)*")/, "")
            rest = rest.sub(/,\s*default: -> \{\s*"(?!CURRENT_TIMESTAMP)[^}]*\}/, "")
            "#{lead}#{type}#{rest}"
          else
            line
          end
        end

        def self.sqlite_index(line)
          return if line.match?(/using: :(?:gin|gist|brin|spgist|hash)\b/) && !line.include?("unique: true")

          line.gsub(/,\s*(?:using: :\w+|opclass: (?::\w+|\{[^}]*\})|include: \[[^\]]*\]|nulls_not_distinct: \w+|comment: "[^"]*")/, "")
            .gsub(/::[a-z_]+(?:\s+varying)?(?:\[\])?/, "")
        end

        private

        def stamp
          raw(@path) { |db| db.get_first_value("SELECT value FROM instant_record_sync_metadata WHERE key = ?", [STAMP]) }
        rescue SQLite3::SQLException
          nil
        end

        def build(file, text, wanted)
          ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: file)
          connection = ActiveRecord::Base.connection
          # A schema says `force: :cascade`. It is read into nothing but this new file.
          unless connection.adapter_name == "SQLite" && File.expand_path(connection.pool.db_config.database) == File.expand_path(file)
            raise Unreadable, "Active Record is not connected to #{file}"
          end
          ActiveRecord::Migration.suppress_messages { eval(text, TOPLEVEL_BINDING.dup, @schema, 1) } # rubocop:disable Security/Eval
          version = text[/define\(version: ([\d_]+)/, 1].to_s.delete("_")
          raw(file) do |db|
            raise Unreadable, "db/schema.rb has no table instant_record_sync_metadata. Run bin/rails db:migrate." unless tables(db).include?("instant_record_sync_metadata")

            put(db, STAMP, wanted)
            # As the compiled app writes it, so that a library given this file
            # does not run old migrations on it (EntryBuilder::DATABASE).
            put(db, "schema_version", version.rjust(20, "0"))
          end
        rescue ActiveRecord::StatementInvalid, NoMethodError, ArgumentError, SyntaxError => error
          raise Unreadable, "db/schema.rb could not be read for SQLite: #{error.message.lines.first&.strip}"
        ensure
          ActiveRecord::Base.remove_connection
        end

        def replace(building, wanted)
          raw(@path) { |db| db.execute("PRAGMA wal_checkpoint(TRUNCATE)") }
          raw(building) do |db|
            mine = %w[schema_version] << STAMP
            stamps = mine.to_h { |key| [key, db.get_first_value("SELECT value FROM instant_record_sync_metadata WHERE key = ?", [key])] }
            db.execute("ATTACH DATABASE ? AS before", [@path])
            db.transaction do
              db.execute("DELETE FROM instant_record_sync_metadata")
              (tables(db) & tables(db, "before") - KEPT_BY_RAILS).each { |table| copy(db, table) }
              stamps.each { |key, value| put(db, key, value) }
            end
          end
          File.rename(@path, "#{@path}.before")
          remove_companions(@path)
          File.rename(building, @path)
        rescue SQLite3::Exception => error
          raise Unreadable, "The replica could not take the new schema, and was left as it was: #{error.message}. Run bin/rails instant_record:dev:reset to begin with an empty one."
        end

        def copy(db, table)
          names = %w[main before].map { |schema| db.execute("PRAGMA #{schema}.table_info(#{quote(table)})").map { |row| row[1] } }
          shared = (names[0] & names[1]).map { |name| quote(name) }.join(", ")
          return if shared.empty?

          db.execute("INSERT INTO main.#{quote(table)} (#{shared}) SELECT #{shared} FROM before.#{quote(table)}")
        end

        def put(db, key, value)
          now = Time.now.utc.strftime("%Y-%m-%d %H:%M:%S.%6N")
          db.execute("INSERT OR REPLACE INTO instant_record_sync_metadata (key, value, created_at, updated_at) VALUES (?, ?, ?, ?)", [key, value, now, now])
        end

        def tables(db, schema = "main")
          db.execute("SELECT name FROM #{schema}.sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND sql NOT LIKE 'CREATE VIRTUAL%'").flatten
        end

        def quote(name) = %("#{name.gsub('"', '""')}")

        def raw(file)
          db = SQLite3::Database.new(file)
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
