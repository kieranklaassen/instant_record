# Generate SQLite DDL with Rails' adapter. Read migration syntax without
# executing application Ruby or touching ActiveRecord::Base.connection.
require "active_record"
require "active_record/connection_adapters/sqlite3_adapter"
require "digest"
require "json"
require "pathname"
require "prism"
require_relative "runner"

module InstantRecord
  class Compiler
    class BrowserMigrations
      NATIVE_DATABASE_TYPES = ActiveRecord::ConnectionAdapters::SQLite3Adapter::NATIVE_DATABASE_TYPES
      PRIMARY_KEY_SQL = NATIVE_DATABASE_TYPES.fetch(:primary_key).freeze
      SQLITE_TYPE_NAMES = NATIVE_DATABASE_TYPES.transform_values { |spec| (spec.is_a?(Hash) ? spec[:name] : spec).freeze }.freeze
      ALLOWED_TABLE_DECLARATIONS = (NATIVE_DATABASE_TYPES.keys + %i[column timestamps index references belongs_to]).to_h { |name| [name, true] }.freeze
      FAST_CREATE_TABLE_OPTS = { id: true, primary_key: true }.freeze
      FAST_COLUMN_OPTS = { null: true, default: true, primary_key: true, precision: true, scale: true, limit: true, index: true }.freeze
      FAST_ADD_COLUMN_OPTS = { null: true, default: true, precision: true, scale: true, limit: true }.freeze
      FAST_TIMESTAMPS_OPTS = { null: true, precision: true }.freeze
      FAST_INDEX_OPTS = { unique: true, name: true, where: true }.freeze
      DESTRUCTIVE_DDL_OPTS = %i[force if_exists if_not_exists].freeze
      SIMPLE_IDENTIFIER = /\A\w+\z/
      MIGRATION_FILE_PATTERN = /\A[0-9][^\/]*_[^\/]*\.rb\z/
      SCHEMA_VERSION_PATTERN = /\.define\s*\(\s*version:\s*(\d[\d_]*)/
      SCHEMA_HEAD_BYTES = 4096
      MAX_INDEX_NAME_BYTES = 62
      MAX_CACHE_ENTRIES = 512
      EMPTY_ARGS = [].freeze
      EMPTY_OPTS = {}.freeze
      DEFAULT_TIMESTAMPS_OPTS = { null: false }.freeze
      CACHE_MUTEX = Mutex.new
      COMPILE_CACHE = {}

      def self.schema_ddl(root:, migration_paths: nil)
        planned = plan(root: root, baseline: nil, migration_paths: migration_paths)
        statements = planned.fetch("migrations").sort_by { |version, _| version.to_i }.flat_map(&:last)
        { version: planned["version"], statements: statements }
      end

      def self.schema_version(path)
        path_str = path.to_s
        return nil if path_str.empty?

        schema_path =
          if File.file?(path_str)
            path_str
          elsif File.file?(joined = File.join(path_str, "db/schema.rb"))
            joined
          else
            return nil
          end

        schema_head = File.read(schema_path, SCHEMA_HEAD_BYTES).to_s
        return schema_version_from_source(schema_head) if schema_head.bytesize < SCHEMA_HEAD_BYTES

        stripped_head = strip_ruby_comments(schema_head)
        version_match = stripped_head.match(SCHEMA_VERSION_PATTERN)
        if version_match && version_match.end(0) < stripped_head.length
          parse_version_digits(version_match[1])
        else
          schema_version_from_source(File.binread(schema_path))
        end
      end

      def self.schema_version_from_source(source)
        return nil if source.nil?

        version_match = strip_ruby_comments(source.to_s).match(SCHEMA_VERSION_PATTERN)
        version_match ? parse_version_digits(version_match[1]) : nil
      end

      def self.strip_ruby_comments(source)
        source.gsub(/#[^\r\n]*/, "")
      end
      private_class_method :strip_ruby_comments

      def self.parse_version_digits(digits)
        Integer(digits.delete("_"), 10)
      end
      private_class_method :parse_version_digits

      def self.plan(root:, baseline: nil, migration_paths: nil, only_files: nil)
        schema_path = File.join(root, "db/schema.rb")
        raise BuildError, "Missing #{schema_path}" unless File.file?(schema_path)

        version = schema_version(root)
        raise BuildError, "Missing db/schema.rb version" unless version
        baseline_int = Integer(baseline.to_s, 10) unless baseline.to_s.empty?
        raise BuildError, "Invalid browser migration baseline" if baseline_int && !(0..version).cover?(baseline_int)

        entries = collect_migration_entries(root, migration_paths, only_files)

        compiler = new
        migrations = {}
        history = {}
        browser_migrate_dir = File.join(root, "db/browser_migrate")
        companions = Dir.children(browser_migrate_dir).to_set if File.directory?(browser_migrate_dir)

        entries.each do |number, file, base|
          raise BuildError, "Run db:migrate and dump the schema before compiling #{file}" if number > version
          next if baseline_int && number <= baseline_int
          number_key = number.to_s
          raise BuildError, "Duplicate browser migration version #{number}" if migrations.key?(number_key)

          begin
            migrations[number_key], history[number_key] =
              if companions&.include?(companion = "#{base.delete_suffix('.rb')}.sql") &&
                  File.file?(path = File.join(browser_migrate_dir, companion))
                with_digest([File.read(path)])
              else
                compiler.compile_with_digest(file)
              end
          rescue StandardError => e
            companion_path = File.join(browser_migrate_dir, "#{base.delete_suffix('.rb')}.sql")
            raise BuildError, "#{file}: #{e.message}. Supply portable SQLite SQL in #{companion_path}."
          end
        end

        { "version" => version, "baseline" => baseline_int, "migrations" => migrations, "history" => history }
      ensure
        compiler&.disconnect!
      end

      def self.collect_migration_entries(root, migration_paths, only_files)
        entries =
          if only_files
            Array(only_files).filter_map do |f|
              file = File.absolute_path?(f.to_s) ? f.to_s : File.join(root, f.to_s)
              base = File.basename(file)
              [base.to_i, file, base] if File.file?(file)
            end
          else
            Array(migration_paths || [File.join(root, "db/migrate")]).flat_map do |dir|
              names = File.directory?(dir) ? Dir.children(dir) : []
              names.grep(MIGRATION_FILE_PATTERN) { |name| [name.to_i, File.join(dir, name), name] }
            end
          end
        entries.uniq! { |_, file, _| file }
        entries.sort_by!(&:first)
      end
      private_class_method :collect_migration_entries

      def self.with_digest(statements)
        [statements, Digest::SHA256.hexdigest(JSON.generate(statements))]
      end

      def initialize(connection = nil)
        @explicit_connection = !connection.nil?
        @connection = connection
        @visitor = connection&.schema_creation
      end

      def disconnect!
        return if @explicit_connection || @connection.nil?

        @connection.disconnect!
        @connection = nil
        @visitor = nil
      end

      def compile(path)
        compile_source(File.binread(path))
      end

      def compile_with_digest(path)
        source = File.binread(path)
        return self.class.with_digest(compile_source(source)) unless fast_sqlite?

        if (cached = CACHE_MUTEX.synchronize { COMPILE_CACHE[source] })
          return [cached[0].dup, cached[1]]
        end

        entry = self.class.with_digest(compile_source(source).map(&:freeze).freeze).each(&:freeze).freeze
        CACHE_MUTEX.synchronize do
          COMPILE_CACHE.shift if COMPILE_CACHE.size >= MAX_CACHE_ENTRIES && !COMPILE_CACHE.key?(source)
          COMPILE_CACHE[source.freeze] = entry
        end
        [entry[0].dup, entry[1]]
      end

      private

      def compile_source(source)
        parsed = Prism.parse(source)
        nodes = parsed.value.statements.body
        klass = nodes.first
        raise "expected one migration class" unless parsed.success? && nodes.one? && klass.is_a?(Prism::ClassNode)

        methods = klass.body&.body || []
        unless methods.all? { |m| m.is_a?(Prism::DefNode) && m.receiver.nil? && %i[change up down].include?(m.name) }
          raise "custom migration methods or class-level code"
        end

        up = methods.select { |m| %i[change up].include?(m.name) }
        raise "expected change or up" unless up.one?

        Array(up.first.body&.body).flat_map { |command| statements(command) }
      end

      def fallback_connection
        @connection ||= ActiveRecord::ConnectionAdapters::SQLite3Adapter.new({ adapter: "sqlite3", database: ":memory:" })
      end

      def fallback_visitor
        @visitor ||= fallback_connection.schema_creation
      end

      def fast_sqlite?
        !@explicit_connection && (ActiveRecord.autoload?(:Base) || ActiveRecord::Base.primary_key_prefix_type.nil?)
      end

      def allowed_table_declaration?(name)
        if @explicit_connection
          @connection.native_database_types.key?(name) ||
            name == :column || name == :timestamps || name == :index || name == :references || name == :belongs_to
        else
          ALLOWED_TABLE_DECLARATIONS.key?(name)
        end
      end

      def literal(node)
        case node
        when Prism::SymbolNode then node.unescaped.to_sym
        when Prism::StringNode then node.unescaped
        when Prism::IntegerNode, Prism::FloatNode then node.value
        when Prism::TrueNode then true
        when Prism::FalseNode then false
        when Prism::NilNode then nil
        when Prism::ArrayNode then node.elements.map { |item| literal(item) }
        when Prism::HashNode, Prism::KeywordHashNode
          node.elements.each_with_object({}) do |pair, map|
            raise "dynamic migration argument at line #{pair.location.start_line}" unless pair.is_a?(Prism::AssocNode)

            map[literal(pair.key)] = literal(pair.value)
          end
        else raise "dynamic migration argument at line #{node.location.start_line}"
        end
      end

      def arguments(call)
        raw_args = call.arguments&.arguments || EMPTY_ARGS
        options = EMPTY_OPTS
        if (last = raw_args.last).is_a?(Prism::KeywordHashNode)
          options = {}
          last.elements.each do |pair|
            raise "dynamic migration options" unless pair.is_a?(Prism::AssocNode)

            options[literal(pair.key)] = literal(pair.value)
          end
          raw_args = raw_args[0...-1]
        end
        [raw_args.map { |arg| literal(arg) }, options]
      end

      def statements(call)
        raise "expected a Rails migration operation" unless call.is_a?(Prism::CallNode) && call.receiver.nil?

        args, options = arguments(call)
        raise "conditional or destructive DDL" if options.any? { |key, _| DESTRUCTIVE_DDL_OPTS.include?(key) }
        raise "unexpected migration block" if call.block && call.name != :create_table

        case call.name
        when :add_column
          fast = fast_add_column(args, options) if fast_sqlite?
          fast || [fallback_visitor.accept(fallback_connection.build_add_column_definition(*args, **options))]
        when :add_index
          fast = fast_index_sql(*args, options) if fast_sqlite? && args.size == 2
          [fast || index_sql(*args, **options)]
        when :execute
          raise "expected one literal SQL string" unless args.one? && args.first.is_a?(String) && options.empty?

          args
        when :create_table
          decls = nil
          if (block = call.block)
            name = block.parameters&.parameters&.requireds&.first&.name
            decls = Array(block.body&.body).map do |column|
              unless column.is_a?(Prism::CallNode) && column.receiver.is_a?(Prism::LocalVariableReadNode) &&
                  column.receiver.name == name && !column.block && allowed_table_declaration?(column.name)
                raise "unsupported create_table declaration"
              end

              [column.name, *arguments(column)]
            end
          end

          fast = fast_create_table(args, options, decls) if fast_sqlite?
          return fast if fast

          definition = fallback_connection.build_create_table_definition(*args, **options)
          decls&.each do |method_name, values, keywords|
            keywords = keywords.except(:foreign_key) if method_name == :references || method_name == :belongs_to
            definition.public_send(method_name, *values, **keywords)
          end
          [fallback_visitor.accept(definition), *definition.indexes.map { |columns, opts| index_sql(args.first, columns, **opts) }]
        else
          raise "unsupported operation #{call.name}"
        end
      end

      def index_sql(*args, **options)
        fallback_visitor.accept(fallback_connection.build_create_index_definition(*args, **options))
      end

      def quote_column_name(name)
        s = name.to_s
        s.include?('"') ? %("#{s.gsub('"', '""')}") : %("#{s}")
      end

      def quote_table_name(name)
        s = name.to_s
        if s.include?('"') || s.include?(".")
          %("#{s.gsub('"', '""').gsub('.', '"."')}")
        else
          %("#{s}")
        end
      end

      def quote_sqlite_string(str)
        str.include?("'") ? "'#{str.gsub("'", "''")}'" : "'#{str}'"
      end

      def name?(value)
        value.is_a?(Symbol) || value.is_a?(String)
      end

      def flag?(value)
        value.nil? || value == true || value == false
      end

      def only_options?(options, allowed)
        options.all? { |key, _| allowed.key?(key) }
      end

      def sized_type(base, *sizes)
        "#{base}(#{sizes.join(',')})" if sizes.all?(Integer)
      end

      def fast_sql_type(type, options)
        return PRIMARY_KEY_SQL if type == :primary_key
        return nil if type == :virtual

        base = SQLITE_TYPE_NAMES[type]
        return type.to_s unless base

        case type
        when :decimal
          precision = options[:precision]
          scale = options[:scale]
          return (base unless scale) unless precision

          return scale ? sized_type(base, precision, scale) : sized_type(base, precision)
        when :datetime, :time
          precision = options.fetch(:precision) { 6 if type == :datetime }
          unless precision.nil?
            return (sized_type(base, precision) if precision.is_a?(Integer) && precision.between?(0, 6))
          end
        end

        options[:limit] ? sized_type(base, options[:limit]) : base
      end

      def fast_default_value(type, default, limit)
        return "NULL" if default.nil?

        case type
        when :string, :text
          quote_sqlite_string(default) if default.is_a?(String) && default.encoding != Encoding::ASCII_8BIT
        when :integer
          limit = 8 if limit.nil?
          return nil unless default.is_a?(Integer) && limit.is_a?(Integer) && limit.between?(1, 8)

          bound = 1 << (limit * 8 - 1)
          default.to_s if default >= -bound && default < bound
        when :float
          return nil unless default.is_a?(Integer) || default.is_a?(Float)

          float = default.to_f
          float.to_s if float.finite?
        when :boolean
          case default
          when true then "TRUE"
          when false then "FALSE"
          end
        end
      end

      def fast_column_def(name, type, options)
        primary_key = options[:primary_key]
        return nil unless flag?(primary_key)

        type = :datetime if type == :timestamp
        type = :primary_key if primary_key && (type == :integer || type == :bigint) && !options.key?(:default)
        sql_type = fast_sql_type(type, options)
        return nil unless sql_type

        sql = "#{quote_column_name(name)} #{sql_type}"
        return sql if type == :primary_key

        not_null = primary_key || options[:null] == false
        if options.key?(:default) && !(not_null && options[:default].nil?)
          default = fast_default_value(type, options[:default], options[:limit])
          return nil unless default

          sql << " DEFAULT " << default
        end
        sql << " NOT NULL" if not_null
        sql << " PRIMARY KEY" if primary_key
        sql
      end

      def fast_add_column(args, options)
        return nil unless args.size == 3 && args.all? { |arg| name?(arg) } && only_options?(options, FAST_ADD_COLUMN_OPTS)

        table, column, type = args
        column_sql = fast_column_def(column, type.to_sym, options)
        column_sql && ["ALTER TABLE #{quote_table_name(table)} ADD #{column_sql}"]
      end

      def fast_index_sql(table, columns, options)
        return nil unless name?(table) && only_options?(options, FAST_INDEX_OPTS)

        columns = Array(columns).map do |column|
          return nil unless column.is_a?(Symbol) || (column.is_a?(String) && SIMPLE_IDENTIFIER.match?(column))

          column.to_s
        end
        return nil if columns.empty? || columns.uniq.size != columns.size

        name = options[:name]
        where = options[:where]
        return nil unless (name.nil? || name?(name)) && (where.nil? || where.is_a?(String))

        name = name ? name.to_s : default_index_name(table, columns)
        return nil if name.nil? || name.bytesize > MAX_INDEX_NAME_BYTES

        column_list = columns.map { |column| quote_column_name(column) }.join(", ")
        create = options[:unique] ? "CREATE UNIQUE INDEX" : "CREATE INDEX"
        sql = "#{create} #{quote_column_name(name)} ON #{quote_table_name(table)} (#{column_list})"
        sql << " WHERE " << where if where
        sql
      end

      def default_index_name(table, columns)
        name = "index_#{table}_on_#{columns.join('_and_')}"
        return name if name.bytesize <= MAX_INDEX_NAME_BYTES

        short = "idx_on_#{columns.join('_')}"
        "#{short.byteslice(0, MAX_INDEX_NAME_BYTES - 11)}_#{Digest::SHA256.hexdigest(name)[0, 10]}" if short.ascii_only?
      end

      def fast_create_table(args, options, decls)
        table = args[0]
        return nil unless args.size == 1 && name?(table) && only_options?(options, FAST_CREATE_TABLE_OPTS)

        pk = options[:primary_key]
        return nil unless pk.nil? || name?(pk)

        columns = {}
        indexes = []
        if (id = options.fetch(:id, :primary_key))
          pk_type =
            case id
            when :primary_key, :integer, :bigint then PRIMARY_KEY_SQL
            when :string then "varchar NOT NULL PRIMARY KEY"
            else return nil
            end
          pk_name = (pk || "id").to_s
          columns[pk_name] = "#{quote_column_name(pk_name)} #{pk_type}"
        end

        decls&.each do |method_name, values, keywords|
          names = values
          type = method_name
          case method_name
          when :references, :belongs_to
            return nil
          when :index
            return nil unless values.size == 1

            indexes << [values[0], keywords]
            next
          when :timestamps
            return nil unless values.empty? && only_options?(keywords, FAST_TIMESTAMPS_OPTS)

            names = %w[created_at updated_at]
            type = :datetime
            keywords = keywords.merge(DEFAULT_TIMESTAMPS_OPTS) if keywords[:null].nil?
          when :column
            return nil unless values.size == 2 && name?(values[1])

            names = values.first(1)
            type = values[1].to_sym
          when :primary_key
            return nil unless values.size == 1 && keywords.empty?
          end

          return nil if names.empty? || !only_options?(keywords, FAST_COLUMN_OPTS)

          names.each { |name| return nil unless append_fast_column(columns, indexes, name, type, keywords) }
        end
        return nil if columns.empty?

        index_sqls = indexes.map { |index_columns, index_options| fast_index_sql(table, index_columns, index_options) }
        return nil unless index_sqls.all?

        ["CREATE TABLE #{quote_table_name(table)} (#{columns.values.join(', ')})", *index_sqls]
      end

      def append_fast_column(columns, indexes, name, type, options)
        return nil unless name?(name) && flag?(options[:index])

        name = name.to_s
        return nil if columns.key?(name)

        indexes << [name, EMPTY_OPTS] if options[:index]
        columns[name] = fast_column_def(name, type, options)
      end
    end
  end
end
