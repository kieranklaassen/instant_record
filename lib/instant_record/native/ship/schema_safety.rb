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
          InstantRecord::Compiler::BrowserMigrations.schema_version(root)
        end

        # The migrations the lock has, to be recorded with what is shipped.
        def self.versions(root)
          lock = InstantRecord::Compiler::SchemaLock.path(root)
          return unless File.file?(lock)

          data = JSON.parse(File.read(lock))
          versions = data.is_a?(Hash) ? data["versions"] : nil
          valid = versions.is_a?(Array) && versions.all? do |entry|
            entry.is_a?(Hash) && (entry["version"].is_a?(Integer) || (entry["version"].is_a?(String) && entry["version"].match?(/\A\d+\z/)))
          end
          raise ArgumentError, "#{InstantRecord::Compiler::SchemaLock::FILENAME} is not a valid schema lock" unless valid

          versions.map { |entry| entry["version"].to_i }
        rescue JSON::ParserError
          raise ArgumentError, "#{InstantRecord::Compiler::SchemaLock::FILENAME} is not JSON"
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
            raw_versions = phone["versions"]
            next [] if raw_versions.nil?

            unless raw_versions.is_a?(Array) && raw_versions.all? { |v| v.is_a?(Integer) || (v.is_a?(String) && v.match?(/\A\d+\z/)) }
              raise ArgumentError, "Invalid versions for build with schema #{phone["schema"]}"
            end

            # A phone runs no migration with a number below its own.
            known = raw_versions.map(&:to_i)
            missing = versions.map { |entry| entry["version"].to_i }.select { |version| version <= phone["schema"].to_i } - known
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

        # A table's columns by name, and what else a row must keep to.
        Table = Struct.new(:columns, :rules)
        Column = Struct.new(:type, :required, :has_default)

        def schema_at(lock, versions, version)
          entry = versions.reverse.find { |candidate| candidate["version"].to_i <= version }
          statements = entry ? entry["schema_sql"] : lock["baseline_schema_sql"]
          db = ::SQLite3::Database.new(":memory:")
          Array(statements).each { |sql| db.execute_batch(sql) }
          tables = db.execute("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'").flatten
          (tables - InstantRecord::Compiler::SchemaLock::INTERNAL_TABLES).to_h do |table|
            quoted = %("#{table.gsub('"', '""')}")
            columns = db.execute("PRAGMA table_info(#{quoted})").to_h { |_, name, type, required, default, _| [name, Column.new(type.to_s.downcase, required == 1, !default.nil?)] }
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
          unique + foreign + check_constraints(sql)
        end

        def check_constraints(sql)
          constraints = []
          i = 0
          len = sql.length

          while i < len
            if (next_i = skip_sql_token(sql, i))
              i = next_i
            elsif (close_paren = match_check_constraint(sql, i))
              constraints << sql[i..close_paren]
              i = close_paren + 1
            else
              i += 1
            end
          end

          constraints
        end

        def match_check_constraint(sql, i)
          return unless check_keyword_at?(sql, i)

          open_paren = skip_whitespace_and_comments(sql, i + 5)
          return unless sql[open_paren] == "("

          find_matching_paren(sql, open_paren)
        end

        def find_matching_paren(sql, open_paren)
          depth = 1
          i = open_paren + 1
          len = sql.length

          while i < len
            if (next_i = skip_sql_token(sql, i))
              i = next_i
            elsif sql[i] == "("
              depth += 1
              i += 1
            elsif sql[i] == ")"
              depth -= 1
              return i if depth.zero?

              i += 1
            else
              i += 1
            end
          end

          nil
        end

        def skip_sql_token(sql, i)
          ch = sql[i]
          case ch
          when "'", '"', "`"
            skip_quoted(sql, i, ch)
          when "["
            close = sql.index("]", i + 1)
            close ? close + 1 : sql.length
          when "-"
            return unless sql[i + 1] == "-"

            nl = sql.index("\n", i + 2)
            nl ? nl + 1 : sql.length
          when "/"
            return unless sql[i + 1] == "*"

            close = sql.index("*/", i + 2)
            close ? close + 2 : sql.length
          end
        end

        def skip_quoted(sql, start, quote)
          i = start + 1
          len = sql.length
          while i < len
            if sql[i] == quote
              return i + 1 unless sql[i + 1] == quote

              i += 2
            else
              i += 1
            end
          end
          len
        end

        def skip_whitespace_and_comments(sql, i)
          len = sql.length
          while i < len
            if sql[i].match?(/\s/)
              i += 1
            elsif (sql[i] == "-" || sql[i] == "/") && (next_i = skip_sql_token(sql, i))
              i = next_i
            else
              break
            end
          end
          i
        end

        def check_keyword_at?(sql, i)
          return false unless sql[i] == "C" || sql[i] == "c"
          return false if i.positive? && sql[i - 1].match?(/\w/)

          sql[i, 5].casecmp?("CHECK")
        end

        def differences(phone, olds, news)
          olds.flat_map do |table, old|
            new = news[table]
            next ["Schema #{phone} has the table #{table}, which is gone"] unless new

            column_differences(phone, table, old.columns, new.columns) + rule_differences(phone, table, old.rules, new.rules)
          end
        end

        def column_differences(phone, table, olds, news)
          changed = olds.filter_map do |name, old|
            new = news[name]
            if new.nil?
              # An upcaster answers for what an old build sends. It cannot
              # answer for a column the old build must be given.
              "#{table}.#{name} is gone, and a build with schema #{phone} cannot store a row without it" if old.required && !old.has_default
            elsif old.required && !new.required
              "#{table}.#{name} may now be empty, and a build with schema #{phone} cannot store such a row"
            elsif new.required && !old.required
              "#{table}.#{name} is now required: a write a build with schema #{phone} has queued may have none"
            elsif new.type != old.type
              "#{table}.#{name} was #{old.type} in schema #{phone} and is #{new.type}"
            end
          end
          added = news.except(*olds.keys).filter_map do |name, new|
            "#{table}.#{name} is new and required, with no default: a write a build with schema #{phone} has queued lacks it" if new.required && !new.has_default
          end
          changed + added
        end

        # A phone may have rows, or queued writes, that break a new rule. An
        # old one's rule may refuse rows that are now allowed.
        def rule_differences(phone, table, olds, news)
          (news - olds).map { |rule| "#{table} now asks for #{rule}, which rows and queued writes of schema #{phone} may not keep" } +
            (olds - news).map { |rule| "#{table} no longer asks for #{rule}, which a build with schema #{phone} still does of what it is sent" }
        end
      end
    end
  end
end
