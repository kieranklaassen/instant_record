# frozen_string_literal: true

module InstantRecord
  module ReadTrackerScan
    private

    # Parse outer WHERE into [outer, parts, bind_index, has_qmark, has_doubled],
    # or nil when no narrowable outer WHERE exists.
    def extract_where_context(sql)
      return nil unless sql.match?(WHERE_RE)

      nq = sql.byteindex("'")
      nl = sql.byteindex("(")
      nr = sql.byteindex(")")
      outer = (nq || nl || nr) ? top_level_text(sql) : sql

      where_pos = outer.index(WHERE_RE)
      return nil unless where_pos

      # The other parts of a compound query read rows the first WHERE does not limit.
      return nil if outer.match?(COMPOUND_RE)

      start = where_pos + 5
      has_doubled = !!(nq && sql.byteindex("''", nq))

      if has_doubled
        rest = sql[start..]
        masked_rest = top_level_text(rest)
        stop = masked_rest.index(STOP_RE) || rest.length
        where_clause = rest[0...stop].strip
        return nil if contains_top_level_keyword?(where_clause, "OR")

        parts = split_top_level_and(where_clause)
      else
        stop_pos = outer.ascii_only? ? outer.byteindex(STOP_NO_COMPOUND_RE, start) : outer.index(STOP_NO_COMPOUND_RE, start)
        if outer.ascii_only?
          masked_where = stop_pos ? outer.byteslice(start, stop_pos - start) : outer.byteslice(start, outer.bytesize - start)
        else
          masked_where = stop_pos ? outer[start...stop_pos] : outer[start..]
        end
        return nil if masked_where.match?(OR_RE)

        if sql.ascii_only?
          where_raw = stop_pos ? sql.byteslice(start, stop_pos - start) : sql.byteslice(start, sql.bytesize - start)
        else
          where_raw = stop_pos ? sql[start...stop_pos] : sql[start..]
        end
        parts = masked_where.match?(AND_RE) ? split_by_masked_and(where_raw, masked_where) : [where_raw]
      end

      has_qmark = !sql.byteindex("?").nil?
      bind_index =
        if !has_qmark
          0
        elsif sql.ascii_only?
          count_placeholders_upto(sql, start)
        else
          count_placeholders(sql[0...start])
        end

      [outer, parts, bind_index, has_qmark, has_doubled]
    end

    # Yields each condition of an extract_where_context that compares one column
    # of a known table: the table, the column, the PREDICATE_RE match (3 is the
    # right side of an =, 4 the inside of an IN list), and the index of the first
    # bind the condition takes.
    def each_where_predicate(where_context, tables, single_from)
      outer, parts, bind_index, has_qmark, has_doubled = where_context
      primary_table = tables.length == 1 ? tables[0] : nil
      aliases = nil

      parts.each do |part|
        clause = part.strip
        current_bind = bind_index
        if has_qmark && clause.byteindex("?")
          bind_index += count_placeholders(clause)
        end

        unwrapped = false
        if clause.start_with?("(") && clause.end_with?(")")
          orig_len = clause.bytesize
          clause = unwrap_outer_parens(clause)
          unwrapped = clause.bytesize != orig_len
        end
        next if (unwrapped || has_doubled) && contains_top_level_keyword?(clause, "OR")

        next unless (m = PREDICATE_RE.match(clause))

        qual = m[1]
        if qual
          qual.downcase!
          if single_from && qual == primary_table
            table = primary_table
          else
            aliases ||= extract_outer_aliases_from(outer)
            table = aliases[qual] || (tables.include?(qual) ? qual : nil)
          end
        else
          table = primary_table
        end
        next unless table

        col = m[2]
        col.downcase!
        yield table, col, m, current_bind
      end
    end

    def extract_tables(sql)
      return super unless scannable?(sql)

      tables, = extract_tables_with_count(sql)
      tables
    end

    def extract_tables_with_count(sql)
      nq = sql.byteindex("'")
      cleaned =
        if !nq || (!sql.byteindex(TABLE_RE, nq) && !sql.match?(FROM_QUOTE_RE))
          sql
        else
          mask_string_literals(sql)
        end
      found = []
      matches = 0
      pos = 0
      while (m = TABLE_RE.match(cleaned, pos))
        matches += 1
        name = m[1]
        name.downcase!
        pos = m.end(0)
        next if INTERNAL_TABLE_SET.key?(name) || name.start_with?("sqlite_") || SQL_KEYWORD_SET.key?(name)

        found << name unless found.include?(name)
      end
      [found, matches == 1 && found.length == 1 && !sql.byteindex("(")]
    end

    def extract_outer_aliases(sql)
      return super unless scannable?(sql)

      outer = (sql.byteindex("'") || sql.byteindex("(") || sql.byteindex(")")) ? top_level_text(sql) : sql
      extract_outer_aliases_from(outer)
    end

    def extract_outer_aliases_from(outer)
      aliases = {}
      pos = 0
      while (m = ALIAS_RE.match(outer, pos))
        pos = m.end(0)
        table_name = m[1]
        table_name.downcase!
        next if INTERNAL_TABLE_SET.key?(table_name) || table_name.start_with?("sqlite_")

        aliases[table_name] = table_name
        if (als = m[2])
          als.downcase!
          aliases[als] = table_name unless SQL_KEYWORD_SET.key?(als)
        end
      end
      aliases
    end

    def extract_outer_partitions(sql, tables, binds)
      unless scannable?(sql)
        return super.each_value { |columns| columns.each_value(&:uniq!) }
      end

      extract_outer_partitions_fast(sql, tables, binds, false)
    end

    def extract_outer_partitions_fast(sql, tables, binds, single_from)
      result = {}
      ctx = extract_where_context(sql)
      return result unless ctx

      syncable_models = nil

      each_where_predicate(ctx, tables, single_from) do |table, col, m, bind_index|
        unless col == "id" || col.end_with?("_id")
          syncable_models ||= InstantRecord.syncable_models
          next unless model_partition_column?(syncable_models, col)
        end

        if (eq_rhs = m[3])
          val = resolve_value(eq_rhs, binds, bind_index)
          next if val.nil?

          ((result[table] ||= {})[col] ||= []) << val.to_s
        else
          values = resolve_in_values(m[4], binds, bind_index)
          next unless values && !values.empty?

          entry = (result[table] ||= {})
          list = (entry[col] ||= [])
          values.each { |v| list << v.to_s }
        end
      end

      result.each_value do |columns|
        columns.each_value { |vals| vals.uniq! if vals.length > 1 }
      end
      result
    end

    def model_partition_column?(models, col)
      models.each do |model|
        if model.respond_to?(:instant_record_sync_window)
          window = model.instant_record_sync_window
          if window && (pb = window.partition_by)
            name = pb.is_a?(Symbol) ? pb.name : pb.to_s
            return true if name.casecmp?(col)
          end
        end
        if model.respond_to?(:instant_record_sync_scope) && (scope_col = model.instant_record_sync_scope)
          name = scope_col.is_a?(Symbol) ? scope_col.name : scope_col.to_s
          return true if name.casecmp?(col)
        end
      end
      false
    end

    def resolve_value(expr, binds, bind_index)
      return super unless scannable?(expr)

      if expr == "?"
        return nil unless binds.is_a?(Array) && bind_index < binds.length

        val = binds[bind_index]
        val.nil? ? nil : val.to_s
      elsif expr.start_with?("'") && expr.end_with?("'") && expr.bytesize >= 2
        inner = expr.byteslice(1, expr.bytesize - 2)
        if inner.byteindex("'")
          return nil if inner.gsub("''", "").byteindex("'")

          inner.gsub("''", "'")
        else
          inner
        end
      elsif expr.start_with?("$") && (m = DOLLAR_BIND_RE.match(expr))
        idx = m[1].to_i - 1
        return nil unless binds.is_a?(Array) && idx >= 0 && idx < binds.length

        val = binds[idx]
        val.nil? ? nil : val.to_s
      elsif expr.match?(NUMBER_RE)
        expr
      end
    end

    def resolve_in_values(list_sql, binds, start_bind)
      return super unless scannable?(list_sql)

      if list_sql.match?(ALL_QMARK_IN_RE)
        count = list_sql.count("?")
        return nil unless binds.is_a?(Array) && start_bind + count <= binds.length

        values = Array.new(count)
        i = 0
        while i < count
          val = binds[start_bind + i]
          return nil if val.nil?

          values[i] = val.to_s
          i += 1
        end
        return values
      end

      items = split_top_level_commas(list_sql)
      return nil if items.empty?

      values = []
      idx = start_bind
      items.each do |item|
        token = item.strip
        val = resolve_value(token, binds, idx)
        return nil if val.nil?

        idx += 1 if token == "?"
        values << val
      end
      values
    end

    def add_partition_value(result, table, col, val)
      ((result[table] ||= {})[col] ||= []) << val.to_s
    end

    # Naming the partition columns asks every model. The original does so for each
    # query with a WHERE, yet looks only for a column that is not an id.
    def known_partition_columns
      PartitionColumns.new { super }
    end
  end
end
