require "prism"
require "active_record"
require "active_record/connection_adapters/sqlite3_adapter"

module InstantRecord
  module Native
    module Dev
      class Replica
        TYPES = (ActiveRecord::ConnectionAdapters::SQLite3Adapter::NATIVE_DATABASE_TYPES.keys.map(&:to_s) + %w[bigint timestamp numeric virtual]).freeze
        FOREIGN_KEY = /^\s*add_foreign_key\s+["'](\w+)["'],\s*["'](\w+)["'].*\n?/
        CAST = /::[a-z_]+(?:\s+varying)?(?:\[\])?/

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
            type = "datetime" if type == "timestamptz"
            type = "string" unless TYPES.include?(type)
            rest = rest.gsub(/,\s*(?:array: true|unsigned: true|auto_increment: true|size: :\w+|enum_type: "[^"]*"|collation: "[^"]*"|comment: "(?:[^"\\]|\\.)*")/, "")
            rest = rest.sub(/,\s*default: -> \{\s*"(?!CURRENT_TIMESTAMP)[^}]*\}/, "")
            rest = rest.gsub(CAST, "") if type == "virtual"
            "#{lead}#{type}#{rest}"
          else
            line
          end
        end

        def self.sqlite_index(line)
          return if line.match?(/using: :(?:gin|gist|brin|spgist|hash)\b|type: :(?:fulltext|spatial)\b/) && !line.include?("unique: true")

          line.gsub(/,\s*(?:using: :\w+|opclass: (?::\w+|\{[^}]*\})|length: (?:\d+|\{[^}]*\})|include: \[[^\]]*\]|nulls_not_distinct: \w+|comment: "[^"]*")/, "")
            .gsub(CAST, "")
        end

        private

        # The schema's statements, each with the line it begins at, an index
        # within a table as one of its own.
        def statements(text)
          parsed = Prism.parse(text)
          raise Unreadable, "db/schema.rb does not parse: #{parsed.errors.first.message}" unless parsed.success?

          define = parsed.value.statements.body.find { |node| node.is_a?(Prism::CallNode) && node.name == :define }
          raise Unreadable, "db/schema.rb defines no schema." unless define&.block.is_a?(Prism::BlockNode)

          Array(define.block.body&.body).flat_map do |node|
            source = node.slice
            table = source[/\Acreate_table "([^"]+)"/, 1]
            indexes = []
            source = source.gsub(/^\s*t\.index (.*)\n/) { indexes << %(add_index "#{table}", #{$1}) and "" } if table
            [source, *indexes].map { |statement| [node.location.start_line, statement] }
          end
        end

        # What this app syncs, and the gem's own tables, must be there. The
        # rest is the server's, and may be what SQLite has no word for.
        def run_statement(line, statement)
          ActiveRecord::Migration.suppress_messages { ActiveRecord::Schema.define { eval(statement, binding, "db/schema.rb", line) } } # rubocop:disable Security/Eval
        rescue ActiveRecord::StatementInvalid, NoMethodError, ArgumentError, NotImplementedError => error
          table = statement[/\Acreate_table "([^"]+)"/, 1]
          why = "db/schema.rb:#{line} is not for SQLite: #{error.message.lines.first&.strip}"
          raise Unreadable, why if table && (@synced_tables.include?(table) || table.start_with?("instant_record_"))

          @say.call("#{why}. It is left out.")
        end
      end
    end
  end
end
