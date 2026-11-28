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
        # - phones: the schema versions phones may have.
        def initialize(root:, phones:, models: nil, baseline: nil, migration_paths: nil)
          @root = root.to_s
          @phones = phones.map(&:to_i).uniq
          @models = models
          @options = { root: @root, baseline: baseline, migration_paths: migration_paths }
        end

        # The schema version now, or nil for an app with none.
        def self.version(root)
          file = File.join(root.to_s, "db/schema.rb")
          File.file?(file) ? File.read(file)[/\.define\s*\(\s*version:\s*([\d_]+)/, 1]&.delete("_")&.to_i : nil
        end

        # Why a release would not be safe. None when it is.
        def problems
          now = self.class.version(@root)
          lock = InstantRecord::Compiler::SchemaLock.path(@root)
          unless File.file?(lock)
            return [] if now.nil? || @phones == [now]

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
          @phones.reject { |phone| phone == now }.flat_map do |phone|
            # A version none of whose tables are compiled is not in the lock.
            known = versions.map { |entry| entry["version"].to_i } << lock["baseline"].to_i
            if known.none? { |version| version <= phone && version.positive? }
              next ["A build with schema #{phone} is older than any in #{InstantRecord::Compiler::SchemaLock::FILENAME}"]
            end
            next ["A build has schema #{phone}, and this one is older (#{now})"] if phone > now.to_i

            differences(phone, schema_at(lock, versions, phone), head)
          end
        end

        # Tables with their columns: [type, required, default].
        def schema_at(lock, versions, version)
          entry = versions.reverse.find { |candidate| candidate["version"].to_i <= version }
          statements = entry ? entry["schema_sql"] : lock["baseline_schema_sql"]
          db = ::SQLite3::Database.new(":memory:")
          Array(statements).each { |sql| db.execute_batch(sql) }
          tables = db.execute("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'").flatten
          (tables - InstantRecord::Compiler::SchemaLock::INTERNAL_TABLES).to_h do |table|
            [table, db.execute("PRAGMA table_info(\"#{table.gsub('"', '""')}\")").to_h { |_, name, type, required, default, _| [name, [type.to_s.downcase, required == 1, !default.nil?]] }]
          end
        ensure
          db&.close
        end

        def differences(phone, old, new)
          old.flat_map do |table, columns|
            next ["Schema #{phone} has the table #{table}, which is gone"] unless new[table]

            gone = columns.filter_map do |name, (type, required, default)|
              if !new[table].key?(name)
                # An upcaster answers for what an old build sends. It cannot
                # answer for a column the old build must be given.
                "#{table}.#{name} is gone, and a build with schema #{phone} cannot store a row without it" if required && !default
              elsif new[table][name][1] && !required
                "#{table}.#{name} is now required: a write a build with schema #{phone} has queued may have none"
              elsif new[table][name].first != type
                "#{table}.#{name} was #{type} in schema #{phone} and is #{new[table][name].first}"
              end
            end
            added = new[table].filter_map do |name, (_, required, default)|
              "#{table}.#{name} is new and required, with no default: a write a build with schema #{phone} has queued lacks it" if !columns.key?(name) && required && !default
            end
            gone + added
          end
        end
      end
    end
  end
end
