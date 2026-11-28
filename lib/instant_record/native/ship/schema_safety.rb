require "instant_record/compiler"

module InstantRecord
  module Native
    class Ship
      # Whether a release's schema can meet phones that still have an older
      # one. SchemaLock replays every schema there was, with rows and queued
      # writes, up to this one, through the app's upcasters. What it cannot
      # see is the other way: rows the server now sends to an older build, and
      # what its writes now lack. That is compared here, column by column.
      class SchemaSafety
        # - phones: what phones may have, as Marker#schemas: a schema version,
        #   and the migrations that were in it.
        def initialize(root:, phones:, models: nil, baseline: nil, migration_paths: nil)
          @root = root.to_s
          @phones = phones.map { |phone| phone.is_a?(Hash) ? phone : { "schema" => phone } }
          @models = models
          @options = { root: @root, baseline: baseline, migration_paths: migration_paths }
        end

        # The schema version now, or nil for an app with none.
        def self.version(root)
          file = File.join(root.to_s, "db/schema.rb")
          File.file?(file) ? File.read(file)[/\.define\s*\(\s*version:\s*([\d_]+)/, 1]&.delete("_")&.to_i : nil
        end

        # The migrations the lock has, to be recorded with what is shipped.
        def self.versions(root)
          lock = InstantRecord::Compiler::SchemaLock.path(root)
          File.file?(lock) ? JSON.parse(File.read(lock))["versions"].map { |entry| entry["version"].to_i } : nil
        end

        # Why a release would not be safe. None when it is.
        def problems
          now = self.class.version(@root)
          lock = InstantRecord::Compiler::SchemaLock.path(@root)
          unless File.file?(lock)
            return [] if now.nil? || @phones.all? { |phone| phone["schema"].to_i == now }

            return ["There is no #{InstantRecord::Compiler::SchemaLock::FILENAME}, so what older builds have is not known. Run bin/rails instant_record:schema:lock"]
          end

          report = InstantRecord::Compiler::SchemaLock.verify(**@options, models: @models)
          return report.errors unless report.ok?

          compare(JSON.parse(File.read(lock)), now)
        end

        private

        def compare(lock, now)
          versions = lock["versions"].sort_by { |entry| entry["version"].to_i }
          head = schema_at(lock, versions, versions.last&.fetch("version").to_i)
          late = @phones.flat_map do |phone|
            # A phone runs no migration with a number below its own.
            missing = phone["versions"] ? versions.map { |entry| entry["version"].to_i }.select { |version| version <= phone["schema"].to_i } - phone["versions"] : []
            missing.map { |version| "Migration #{version} was not in a build with schema #{phone["schema"]}, which will never run it: give it a newer number" }
          end
          return late.uniq if late.any?

          @phones.map { |phone| phone["schema"].to_i }.uniq.reject { |phone| phone == now }.flat_map do |phone|
            # A version none of whose tables are compiled is not in the lock.
            known = versions.map { |entry| entry["version"].to_i } << lock["baseline"].to_i
            if known.none? { |version| version <= phone && version.positive? }
              next ["A build with schema #{phone} is older than any in #{InstantRecord::Compiler::SchemaLock::FILENAME}"]
            end
            next ["A build has schema #{phone}, and this one is older (#{now})"] if phone > now.to_i

            differences(phone, schema_at(lock, versions, phone), head)
          end
        end

        # Tables with their columns, [type, required, default], and what else
        # a row must keep to.
        Table = Struct.new(:columns, :rules)

        def schema_at(lock, versions, version)
          entry = versions.reverse.find { |candidate| candidate["version"].to_i <= version }
          statements = entry ? entry["schema_sql"] : lock["baseline_schema_sql"]
          db = ::SQLite3::Database.new(":memory:")
          Array(statements).each { |sql| db.execute_batch(sql) }
          tables = db.execute("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'").flatten
          (tables - InstantRecord::Compiler::SchemaLock::INTERNAL_TABLES).to_h do |table|
            quoted = %("#{table.gsub('"', '""')}")
            columns = db.execute("PRAGMA table_info(#{quoted})").to_h { |_, name, type, required, default, _| [name, [type.to_s.downcase, required == 1, !default.nil?]] }
            [table, Table.new(columns, rules(db, table, quoted))]
          end
        ensure
          db&.close
        end

        def rules(db, table, quoted)
          unique = db.execute("PRAGMA index_list(#{quoted})").filter_map do |_, index, unique, _, partial|
            next if unique != 1

            columns = db.execute("PRAGMA index_info(\"#{index.gsub('"', '""')}\")").map { |_, _, name| name || "an expression" }
            "one row for each #{columns.join(", ")}#{" of some" if partial == 1}"
          end
          foreign = db.execute("PRAGMA foreign_key_list(#{quoted})").map { |_, _, to, from| "a #{to} for #{from}" }
          sql = db.get_first_value("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?", [table]).to_s
          unique + foreign + sql.scan(/\bCHECK\s*\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)/i)
        end

        def differences(phone, olds, news)
          olds.flat_map do |table, had|
            next ["Schema #{phone} has the table #{table}, which is gone"] unless news[table]

            columns = had.columns
            new = { table => news[table].columns }
            # A phone may have rows, or queued writes, that break a new rule.
            # An old one's rule may refuse rows that are now allowed.
            rules = (news[table].rules - had.rules).map { |rule| "#{table} now asks for #{rule}, which rows and queued writes of schema #{phone} may not keep" } +
              (had.rules - news[table].rules).map { |rule| "#{table} no longer asks for #{rule}, which a build with schema #{phone} still does of what it is sent" }

            gone = columns.filter_map do |name, (type, required, default)|
              if !new[table].key?(name)
                # An upcaster answers for what an old build sends. It cannot
                # answer for a column the old build must be given.
                "#{table}.#{name} is gone, and a build with schema #{phone} cannot store a row without it" if required && !default
              elsif required && !new[table][name][1]
                "#{table}.#{name} may now be empty, and a build with schema #{phone} cannot store such a row"
              elsif new[table][name][1] && !required
                "#{table}.#{name} is now required: a write a build with schema #{phone} has queued may have none"
              elsif new[table][name].first != type
                "#{table}.#{name} was #{type} in schema #{phone} and is #{new[table][name].first}"
              end
            end
            added = new[table].filter_map do |name, (_, required, default)|
              "#{table}.#{name} is new and required, with no default: a write a build with schema #{phone} has queued lacks it" if !columns.key?(name) && required && !default
            end
            gone + added + rules
          end
        end
      end
    end
  end
end
