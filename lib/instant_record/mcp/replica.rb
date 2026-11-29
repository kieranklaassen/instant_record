require "json"
require "sqlite3"

module InstantRecord
  module Mcp
    # Sub-millisecond (<1ms) read-only query and search interface over the
    # native host's local SQLite replica.
    #
    # Never mutates SQLite directly — all writes go through the compiled native
    # host so validations and outbox mutation recording run atomically.
    class Replica
      INTERNAL_TABLE_PREFIXES = %w[sqlite_ instant_record_].freeze
      INTERNAL_TABLES = %w[ar_internal_metadata schema_migrations].freeze
      BOOKKEEPING_COLUMNS = %w[server_version sync_state].freeze
      DEFAULT_LIMIT = 50
      MAX_LIMIT = 500
      TEXT_TYPES = %w[CHAR TEXT CLOB STRING].freeze
      OPERATORS = %w[eq ne gt gte lt lte like in is_null not_null].freeze

      MAX_CACHED_STATEMENTS = 64
      MAX_JOINED_COUNTS = 100

      ModelInfo = Struct.new(
        :name,
        :table,
        :primary_key,
        :quoted_table,
        :columns,
        :column_names,
        :default_searchable_columns,
        :search_order_clause,
        :plain_search_sqls,
        :find_sql,
        :count_sql,
        keyword_init: true
      )

      CachedStatement = Struct.new(:stmt, :reprepares, :column_count, :positions)

      attr_reader :database_path

      def initialize(database_path:, models: nil)
        @database_path = File.expand_path(database_path.to_s)
        @explicit_models = normalize_model_list(models)
        @db = nil
        @model_index = nil
        @model_lookup = nil
        @model_count_sqls = nil
        @stmt_cache = {}
      end

      def reopen(new_path = @database_path)
        close
        @database_path = File.expand_path(new_path.to_s)
        self
      end

      def refresh_schema!
        clear_statement_cache!
        @model_index = nil
        @model_lookup = nil
        @model_count_sqls = nil
      end

      def close
        refresh_schema!
        @db&.close unless @db&.closed?
        @db = nil
      end

      def models
        started = monotonic_now
        infos = resolved_models.values
        list = []

        @model_count_sqls.each do |sql|
          with_statement(sql) do |entry|
            while (row = entry.stmt.step) && !entry.stmt.done?
              list << build_model_summary(infos[list.size], row[0].to_i, row[1].to_i)
            end
          end
        end

        { "models" => list, "elapsed_ms" => elapsed_ms(started) }
      end

      def query(model:, where: {}, order: nil, limit: DEFAULT_LIMIT, offset: 0, columns: nil)
        started = monotonic_now
        info = resolve_model!(model)

        selected = select_columns(columns, info.column_names)
        where_sql, binds = build_where(where, info.column_names)
        order_sql = build_order(order, info.column_names)
        clamped_limit = clamp_limit(limit)
        clamped_offset = offset.to_i
        clamped_offset = 0 if clamped_offset < 0

        table_sql = info.quoted_table
        sql = "SELECT #{selected} FROM #{table_sql}#{where_sql}#{order_sql} LIMIT ? OFFSET ?"
        rows = []
        each_record(sql, binds + [clamped_limit, clamped_offset]) { |record| rows << record }

        # Rows that do not fill their page are the last: they tell the total.
        if !rows.empty? && rows.size < clamped_limit
          total = clamped_offset + rows.size
        else
          count_sql = "SELECT COUNT(*) FROM #{table_sql}#{where_sql}"
          total = fetch_first_int(count_sql, binds)
        end

        {
          "model" => info.name,
          "table" => info.table,
          "count" => rows.size,
          "total" => total,
          "limit" => clamped_limit,
          "offset" => clamped_offset,
          "rows" => rows,
          "elapsed_ms" => elapsed_ms(started)
        }
      end

      def find(model:, id:)
        started = monotonic_now
        info = resolve_model!(model)
        row = each_record(info.find_sql, [bind_value(id)]) { |record| break record }

        {
          "model" => info.name,
          "table" => info.table,
          "id" => id,
          "record" => row,
          "elapsed_ms" => elapsed_ms(started)
        }
      end

      def search(query:, models: nil, columns: nil, limit: DEFAULT_LIMIT)
        started = monotonic_now
        text = query.to_s.strip
        clamped_limit = clamp_limit(limit)
        tokens = text.split

        if tokens.empty?
          return { "query" => text, "count" => 0, "matches" => [], "elapsed_ms" => elapsed_ms(started) }
        end

        model_names = Array(models || [])
        target_models = model_names.empty? ? resolved_models.values : model_names.map { |name| resolve_model!(name) }
        requested_cols = Array(columns || []).map(&:to_s)

        unique_tokens = tokens.map(&:downcase).uniq
        sql_tokens = unique_tokens.sort_by { |t| -t.bytesize }
        needs_escape = sql_tokens.map { |tok| tok.include?("%") || tok.include?("_") || tok.include?("\\") }
        patterns = sql_tokens.zip(needs_escape).map { |tok, escape| "%#{escape ? escape_like(tok) : tok}%" }

        ascii_matcher =
          if unique_tokens.all?(&:ascii_only?)
            Regexp.new(unique_tokens.map { |t| Regexp.escape(t) }.join("|"), Regexp::IGNORECASE)
          end

        matches = []
        target_models.each do |info|
          break if matches.size >= clamped_limit

          requested_cols.each { |col| validate_column!(col, info.column_names) }
          searchable = requested_cols.empty? ? info.default_searchable_columns : requested_cols
          next if searchable.empty?

          sql = info.plain_search_sqls[needs_escape.size] if requested_cols.empty? && needs_escape.none?
          sql ||= build_search_sql(info, searchable, needs_escape)

          each_record(sql, patterns + [clamped_limit - matches.size]) do |record|
            matches << {
              "model" => info.name,
              "table" => info.table,
              "id" => record[info.primary_key],
              "matched_columns" => searchable.select { |col| matches_token?(record[col], unique_tokens, ascii_matcher) },
              "record" => record
            }
          end
        end

        {
          "query" => text,
          "count" => matches.size,
          "matches" => matches,
          "elapsed_ms" => elapsed_ms(started)
        }
      end

      def outbox(limit: 100)
        started = monotonic_now
        clamped = clamp_limit(limit)
        unless table_exists?("instant_record_outbox")
          return { "count" => 0, "mutations" => [], "elapsed_ms" => elapsed_ms(started) }
        end

        total = connection.get_first_value("SELECT COUNT(*) FROM \"instant_record_outbox\"").to_i
        rows = connection.execute(
          "SELECT * FROM \"instant_record_outbox\" ORDER BY \"created_at\" ASC, \"id\" ASC LIMIT ?",
          [clamped]
        ).map do |row|
          if row["changes_payload"].is_a?(String) && !row["changes_payload"].empty?
            row["changes"] = JSON.parse(row["changes_payload"]) rescue row["changes_payload"]
          end
          row
        end

        { "count" => total, "mutations" => rows, "elapsed_ms" => elapsed_ms(started) }
      end

      def metadata
        return {} unless table_exists?("instant_record_sync_metadata")

        connection.execute("SELECT \"key\", \"value\" FROM \"instant_record_sync_metadata\"").each_with_object({}) do |row, acc|
          acc[row["key"].to_s] = row["value"]
        end
      end

      private

      def connection
        if @db.nil? || @db.closed?
          clear_statement_cache!
          raise Error, "Local SQLite replica does not exist yet: #{@database_path}" unless File.file?(@database_path)

          @db = SQLite3::Database.new(@database_path, readonly: true)
          @db.results_as_hash = true
          @db.busy_timeout = 5000
        end
        @db
      end

      def clear_statement_cache!
        return if @stmt_cache.nil? || @stmt_cache.empty?

        @stmt_cache.each_value do |entry|
          stmt = entry.stmt
          stmt.close unless stmt.closed?
        end
        @stmt_cache.clear
      end

      def with_statement(sql)
        entry = @stmt_cache[sql]
        if entry.nil? || entry.stmt.closed?
          if @stmt_cache.size >= MAX_CACHED_STATEMENTS
            _, evicted = @stmt_cache.shift
            evicted.stmt.close unless evicted.stmt.closed?
          end
          stmt = connection.prepare(sql)
          entry = CachedStatement.new(stmt)
          @stmt_cache[sql] = entry
        end

        yield entry
      rescue SQLite3::Exception
        if entry
          @stmt_cache.delete(sql)
          entry.stmt.close unless entry.stmt.closed?
        end
        raise
      ensure
        if entry && !entry.stmt.closed?
          entry.stmt.reset!
        end
      end

      def each_record(sql, binds)
        with_statement(sql) do |entry|
          stmt = entry.stmt
          bind_all(stmt, binds)

          positions = nil
          while (raw = stmt.step) && !stmt.done?
            positions ||= column_positions(entry, raw.size)
            yield positions.transform_values { |i| raw[i] }
          end
        end
      end

      # SQLite prepares a statement again when the schema changed underneath it.
      def column_positions(entry, row_size)
        stmt = entry.stmt
        reprepares = stmt.stat(:reprepares)
        if entry.positions.nil? || reprepares != entry.reprepares || row_size != entry.column_count
          entry.reprepares = reprepares
          entry.column_count = stmt.column_count
          entry.positions = Array.new(entry.column_count) { |i| [stmt.column_name(i).freeze, i] }.to_h.freeze
        end
        entry.positions
      end

      def bind_all(stmt, binds)
        if binds.any? { |value| value.is_a?(Hash) || value.is_a?(Array) }
          stmt.clear_bindings!
          stmt.bind_params(binds)
        else
          binds.each_with_index { |value, i| stmt.bind_param(i + 1, value) }
        end
      end

      def fetch_first_int(sql, binds)
        with_statement(sql) do |entry|
          bind_all(entry.stmt, binds)
          entry.stmt.step[0].to_i
        end
      end

      def build_search_sql(info, searchable, needs_escape)
        clauses = needs_escape.each_with_index.map do |escape, i|
          like = " LIKE ?#{i + 1}#{" ESCAPE '\\'" if escape}"
          "(#{searchable.map { |col| "#{quote_ident(col)}#{like}" }.join(' OR ')})"
        end

        "SELECT * FROM #{info.quoted_table} WHERE #{clauses.join(' AND ')}#{info.search_order_clause} LIMIT ?#{needs_escape.size + 1}"
      end

      def matches_token?(value, tokens, ascii_matcher)
        return false if value.nil?

        text = value.to_s
        return ascii_matcher.match?(text) if ascii_matcher && text.ascii_only?

        down = text.downcase
        tokens.any? { |tok| down.include?(tok) }
      end

      def table_exists?(name)
        !connection.get_first_value(
          "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
          [name.to_s]
        ).nil?
      end

      def all_user_tables
        connection.execute("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name").filter_map do |row|
          name = row["name"].to_s
          next if INTERNAL_TABLES.include?(name)
          next if INTERNAL_TABLE_PREFIXES.any? { |prefix| name.start_with?(prefix) }

          name
        end
      end

      def resolved_models
        return @model_index if @model_index

        tables = all_user_tables
        compiled = metadata["compiled_models"].to_s.split(",").map(&:strip).reject(&:empty?)
        declared = @explicit_models && !@explicit_models.empty? ? @explicit_models : compiled

        index = {}
        declared.each do |model_name|
          table = match_table_for_model(model_name, tables)
          index[model_name] = build_model_info(model_name, table) if table
        end

        if index.empty?
          tables.each do |table|
            model_name = classify_table(table)
            index[model_name] = build_model_info(model_name, table)
          end
        end

        lookup = {}
        index.each_value do |info|
          lookup[info.name.downcase] ||= info
          lookup[info.table.downcase] ||= info
          lookup[underscore(info.name)] ||= info
        end

        @model_lookup = lookup
        count_sqls = index.values.map(&:count_sql)
        count_sqls = [count_sqls.join(" UNION ALL ").freeze] if count_sqls.size.between?(1, MAX_JOINED_COUNTS)
        @model_count_sqls = count_sqls
        @model_index = index
      end

      def build_model_info(name, table)
        quoted_table = quote_ident(table).freeze
        columns = connection.execute("PRAGMA table_info(#{quoted_table})").map do |col|
          {
            "name" => col["name"].to_s.freeze,
            "type" => col["type"].to_s.freeze,
            "notnull" => col["notnull"].to_i == 1,
            "primary_key" => col["pk"].to_i > 0
          }.freeze
        end.freeze
        column_names = columns.map { |col| col["name"] }.freeze
        pk = columns.find { |col| col["primary_key"] }&.fetch("name") || "id"

        text_cols = columns.filter_map do |col|
          type = col["type"].upcase
          next if BOOKKEEPING_COLUMNS.include?(col["name"]) || type.include?("BLOB")

          col["name"] if type.empty? || TEXT_TYPES.any? { |text_type| type.include?(text_type) }
        end
        order_column = %w[updated_at created_at].find { |col| column_names.include?(col) }
        pending_sql = column_names.include?("sync_state") ? "COUNT(*) FILTER (WHERE \"sync_state\" = 'pending')" : "0"

        info = ModelInfo.new(
          name: name.freeze,
          table: table.freeze,
          primary_key: pk.freeze,
          quoted_table: quoted_table,
          columns: columns,
          column_names: column_names,
          default_searchable_columns: (text_cols.empty? ? column_names - BOOKKEEPING_COLUMNS : text_cols).freeze,
          search_order_clause: order_column ? %( ORDER BY "#{order_column}" DESC) : "",
          find_sql: "SELECT * FROM #{quoted_table} WHERE #{quote_ident(pk)} = ? LIMIT 1".freeze,
          count_sql: "SELECT COUNT(*), #{pending_sql} FROM #{quoted_table}".freeze
        )
        info.plain_search_sqls = [1, 2].to_h do |count|
          [count, build_search_sql(info, info.default_searchable_columns, [false] * count).freeze]
        end.freeze
        info
      end

      def resolve_model!(name)
        models_map = resolved_models
        exact = models_map[name]
        return exact if exact

        key = name.to_s.strip
        raise ArgumentError, "Model name is required" if key.empty?

        found = models_map[key] || @model_lookup[key.downcase]
        return found if found

        available = models_map.keys.join(", ")
        raise ArgumentError, "Unknown synced model #{key.inspect}. Available models: #{available}"
      end

      def select_columns(columns, valid_cols)
        list = Array(columns)
        return "*" if list.empty?

        list.map { |col| column_sql(col.to_s, valid_cols) }.join(", ")
      end

      def build_where(where, valid_cols)
        return ["", []] if where.nil?
        raise ArgumentError, "where must be an object/hash" unless where.is_a?(Hash)

        clauses = []
        binds = []

        where.each do |raw_col, condition|
          col = raw_col.to_s
          col_sql = column_sql(col, valid_cols)

          case condition
          when nil
            clauses << "#{col_sql} IS NULL"
          when Array
            clauses << in_clause(col_sql, condition, binds)
          when Hash
            condition.each { |op, value| clauses << operator_clause(col, col_sql, op.to_s, value, binds) }
          else
            clauses << bound("#{col_sql} = ?", condition, binds)
          end
        end

        return ["", []] if clauses.empty?

        [" WHERE #{clauses.join(' AND ')}", binds]
      end

      def operator_clause(col, col_sql, op, value, binds)
        case op
        when "eq" then value.nil? ? "#{col_sql} IS NULL" : bound("#{col_sql} = ?", value, binds)
        when "ne" then value.nil? ? "#{col_sql} IS NOT NULL" : bound("#{col_sql} != ?", value, binds)
        when "gt" then bound("#{col_sql} > ?", value, binds)
        when "gte" then bound("#{col_sql} >= ?", value, binds)
        when "lt" then bound("#{col_sql} < ?", value, binds)
        when "lte" then bound("#{col_sql} <= ?", value, binds)
        when "like"
          bound("CAST(#{col_sql} AS TEXT) LIKE ? ESCAPE '\\'", "%#{escape_like(value.to_s.downcase)}%", binds)
        when "in" then in_clause(col_sql, Array(value), binds)
        when "is_null" then value ? "#{col_sql} IS NULL" : "#{col_sql} IS NOT NULL"
        when "not_null" then value ? "#{col_sql} IS NOT NULL" : "#{col_sql} IS NULL"
        else
          raise ArgumentError, "Unsupported filter operator #{op.inspect} for column #{col}. Allowed: #{OPERATORS.join(', ')}"
        end
      end

      def in_clause(col_sql, list, binds)
        return "1 = 0" if list.empty?

        placeholders = list.map { |item| bound("?", item, binds) }.join(", ")
        "#{col_sql} IN (#{placeholders})"
      end

      def bound(sql, value, binds)
        binds << bind_value(value)
        sql
      end

      def build_order(order, valid_cols)
        return "" if order.nil?

        specs =
          case order
          when String
            (order.include?(",") ? order.split(",") : [order]).map(&:strip).reject(&:empty?)
          when Array
            order.map(&:to_s).map(&:strip).reject(&:empty?)
          when Hash
            order.map { |col, dir| "#{col} #{dir}" }
          else
            raise ArgumentError, "Invalid order specification: #{order.inspect}"
          end

        return "" if specs.empty?

        parts = specs.map do |spec|
          col, dir = spec.split(/\s+/, 2)
          col_sql = column_sql(col.to_s, valid_cols)
          direction = dir.nil? || dir.empty? ? "ASC" : dir.upcase
          unless direction == "ASC" || direction == "DESC"
            raise ArgumentError, "Invalid sort direction #{dir.inspect}; expected ASC or DESC"
          end

          "#{col_sql} #{direction}"
        end

        " ORDER BY #{parts.join(', ')}"
      end

      def column_sql(name, valid_cols)
        validate_column!(name, valid_cols)
        quote_ident(name)
      end

      def validate_column!(name, valid_cols)
        return if valid_cols.include?(name)

        raise ArgumentError, "Unknown column #{name.inspect}. Available columns: #{valid_cols.join(', ')}"
      end

      def quote_ident(ident)
        ident.include?('"') ? %("#{ident.gsub('"', '""')}") : %("#{ident}")
      end

      def escape_like(str)
        str.gsub(/[\\%_]/) { |ch| "\\#{ch}" }
      end

      def bind_value(value)
        case value
        when true then 1
        when false then 0
        else value
        end
      end

      def build_model_summary(info, count, pending)
        {
          "name" => info.name,
          "table" => info.table,
          "primary_key" => info.primary_key,
          "count" => count,
          "pending_count" => pending,
          "columns" => info.columns.map(&:dup)
        }
      end

      def clamp_limit(limit)
        value = limit.nil? ? DEFAULT_LIMIT : limit.to_i
        value = DEFAULT_LIMIT if value <= 0
        value > MAX_LIMIT ? MAX_LIMIT : value
      end

      def normalize_model_list(models)
        return nil if models.nil?

        Array(models).map(&:to_s).map(&:strip).reject(&:empty?)
      end

      def match_table_for_model(model_name, tables)
        candidate = tableize(model_name)
        return candidate if tables.include?(candidate)

        short = tableize(model_name.split("::").last)
        return short if tables.include?(short)

        tables.find { |t| t.downcase == candidate.downcase || t.downcase == short.downcase }
      end

      def tableize(model_name)
        if defined?(ActiveSupport::Inflector)
          ActiveSupport::Inflector.tableize(model_name)
        else
          pluralize(underscore(model_name.tr("::", "_")))
        end
      end

      def classify_table(table)
        if defined?(ActiveSupport::Inflector)
          ActiveSupport::Inflector.classify(table)
        else
          singular = table.sub(/ies\z/, "y").sub(/(?:es|s)\z/, "")
          singular.split("_").map(&:capitalize).join
        end
      end

      def underscore(name)
        name.to_s
          .gsub("::", "/")
          .gsub(/([A-Z]+)([A-Z][a-z])/, '\1_\2')
          .gsub(/([a-z\d])([A-Z])/, '\1_\2')
          .tr("-", "_")
          .downcase
      end

      def pluralize(word)
        return "#{word[0..-2]}ies" if word.end_with?("y") && !word.end_with?("ay", "ey", "iy", "oy", "uy")
        return "#{word}es" if word.end_with?("s", "x", "z", "ch", "sh")

        "#{word}s"
      end

      def monotonic_now
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      def elapsed_ms(started)
        ((monotonic_now - started) * 1000.0).round(3)
      end
    end
  end
end
