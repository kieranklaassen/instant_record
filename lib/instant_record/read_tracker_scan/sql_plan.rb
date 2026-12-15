# frozen_string_literal: true

module InstantRecord
  module ReadTrackerScan
    private

    def compile_sql_plan(str)
      b0 = str.getbyte(0)
      return :ignore unless b0

      query = (b0 > 32 && b0 != 45 && b0 != 47) ? str : strip_leading_comments(str)
      return :ignore unless query.match?(SELECT_OR_WITH_RE)

      tables, single_from = extract_tables_with_count(query)
      return :ignore if tables.empty?

      tables.each(&:freeze).freeze
      predicates = compile_where_predicates(query, tables, single_from)
      SqlPlan.new(tables, predicates).freeze
    end

    def compile_where_predicates(sql, tables, single_from)
      ctx = extract_where_context(sql)
      return EMPTY_PREDICATES unless ctx

      compiled = []

      each_where_predicate(ctx, tables, single_from) do |table, col, m, bind_index|
        col.freeze
        is_id = col == "id" || col.end_with?("_id")
        table_frozen = (i = tables.index(table)) ? tables[i] : table.freeze
        kind, spec = (eq_rhs = m[3]) ? compile_value_spec(eq_rhs, bind_index) : compile_in_spec(m[4], bind_index)
        compiled << [table_frozen, col, is_id, kind, spec].freeze
      end

      compiled.empty? ? EMPTY_PREDICATES : compiled.freeze
    end

    def compile_value_spec(expr, bind_index)
      if expr == "?"
        [:eq_bind, bind_index]
      elsif expr.start_with?("'") && expr.end_with?("'") && expr.bytesize >= 2
        inner = expr.byteslice(1, expr.bytesize - 2)
        if inner.byteindex("'")
          return [:eq_nil, nil] if inner.gsub("''", "").byteindex("'")

          [:eq_lit, inner.gsub("''", "'").freeze]
        else
          [:eq_lit, inner.freeze]
        end
      elsif expr.start_with?("$") && (m = DOLLAR_BIND_RE.match(expr))
        idx = m[1].to_i - 1
        idx >= 0 ? [:eq_bind, idx] : [:eq_nil, nil]
      elsif expr.match?(NUMBER_RE)
        [:eq_lit, expr.dup.freeze]
      else
        [:eq_nil, nil]
      end
    end

    def compile_in_spec(list_sql, start_bind)
      if list_sql.match?(ALL_QMARK_IN_RE)
        return [:in_all_q, [start_bind, list_sql.count("?")].freeze]
      end

      items = split_top_level_commas(list_sql)
      return [:in_nil, nil] if items.empty?

      specs = []
      idx = start_bind
      items.each do |item|
        token = item.strip
        if token == "?"
          specs << idx
          idx += 1
        elsif token.start_with?("'") && token.end_with?("'") && token.bytesize >= 2
          inner = token.byteslice(1, token.bytesize - 2)
          if inner.byteindex("'")
            return [:in_nil, nil] if inner.gsub("''", "").byteindex("'")

            specs << inner.gsub("''", "'").freeze
          else
            specs << inner.freeze
          end
        elsif token.start_with?("$") && (m = DOLLAR_BIND_RE.match(token))
          b_idx = m[1].to_i - 1
          return [:in_nil, nil] if b_idx < 0

          specs << b_idx
        elsif token.match?(NUMBER_RE)
          specs << token.dup.freeze
        else
          return [:in_nil, nil]
        end
      end
      [:in_mixed, specs.freeze]
    end

    def eval_predicate_into(target_cols, col, kind, spec, binds, binds_is_array, binds_len)
      if kind == :eq_bind
        return unless binds_is_array && spec < binds_len

        val = binds[spec]
        return if val.nil?

        (target_cols[col] ||= []) << val.to_s
      elsif kind == :eq_lit
        (target_cols[col] ||= []) << spec.dup
      elsif kind == :in_all_q
        start_b = spec[0]
        count = spec[1]
        return unless binds_is_array && start_b + count <= binds_len

        vals = Array.new(count)
        i = 0
        while i < count
          v = binds[start_b + i]
          return if v.nil?

          vals[i] = v.to_s
          i += 1
        end
        list = target_cols[col]
        if list
          list.concat(vals)
        else
          target_cols[col] = vals
        end
      elsif kind == :in_mixed
        n = spec.length
        vals = Array.new(n)
        i = 0
        while i < n
          item = spec[i]
          if item.is_a?(Integer)
            return unless binds_is_array && item < binds_len

            v = binds[item]
            return if v.nil?

            vals[i] = v.to_s
          else
            vals[i] = item.dup
          end
          i += 1
        end
        list = target_cols[col]
        if list
          list.concat(vals)
        else
          target_cols[col] = vals
        end
      end
    end

    def apply_sql_plan(plan, binds)
      return if plan.equal?(:ignore)

      tables = plan.tables
      preds = plan.predicates
      frame = @frame

      if preds.empty?
        tables.each do |table|
          frame[table] = {} if !frame.key?(table) || !frame[table].empty?
        end
        return
      end

      syncable_models = nil
      binds_is_array = binds.is_a?(Array)
      binds_len = binds_is_array ? binds.length : 0

      if tables.length == 1
        table = tables[0]
        table_parts = {}
        preds.each do |pred|
          unless pred[2]
            syncable_models ||= InstantRecord.syncable_models
            next unless model_partition_column?(syncable_models, pred[1])
          end
          next unless pred[0] == table

          eval_predicate_into(table_parts, pred[1], pred[3], pred[4], binds, binds_is_array, binds_len)
        end

        if table_parts.empty?
          frame[table] = {} if !frame.key?(table) || !frame[table].empty?
        else
          table_parts.each_value { |vals| vals.uniq! if vals.length > 1 }
          merge_table_read(frame, table, table_parts)
        end
        return
      end

      where_partitions = nil
      preds.each do |pred|
        unless pred[2]
          syncable_models ||= InstantRecord.syncable_models
          next unless model_partition_column?(syncable_models, pred[1])
        end
        entry = ((where_partitions ||= {})[pred[0]] ||= {})
        eval_predicate_into(entry, pred[1], pred[3], pred[4], binds, binds_is_array, binds_len)
      end

      if where_partitions
        where_partitions.each_value { |cols| cols.each_value { |vals| vals.uniq! if vals.length > 1 } }
        tables.each do |table|
          part = where_partitions[table]
          if part && !part.empty?
            merge_table_read(frame, table, part)
          elsif !frame.key?(table) || !frame[table].empty?
            frame[table] = {}
          end
        end
      else
        tables.each do |table|
          frame[table] = {} if !frame.key?(table) || !frame[table].empty?
        end
      end
    end
  end
end
