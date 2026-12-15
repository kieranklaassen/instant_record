# frozen_string_literal: true

require "instant_record/read_tracker"

module InstantRecord
  # ReadTracker's SQL scanning with regular expressions and byte-offset scans
  # instead of one character at a time. The same answers, quirks included;
  # read_tracker_scan_test.rb holds the two together. Server only, so it is kept
  # out of read_tracker.rb, which the browser build compiles.
  #
  # Each method takes a plain String of valid UTF-8 and passes anything else to
  # the original, which decides how other encodings and broken bytes read (or
  # raise).
  module ReadTrackerScan
    KEYWORDS = %w[WHERE GROUP ORDER LIMIT HAVING UNION INTERSECT EXCEPT OR].to_h { |kw| [kw, /\b#{kw}\b/i] }.freeze

    WHERE_RE = KEYWORDS.fetch("WHERE")
    OR_RE = KEYWORDS.fetch("OR")
    AND_RE = /\bAND\b/i
    STOP_RE = /\b(?:GROUP|ORDER|LIMIT|HAVING|UNION|INTERSECT|EXCEPT)\b|;/i
    STOP_NO_COMPOUND_RE = /\b(?:GROUP|ORDER|LIMIT|HAVING)\b|;/i
    COMPOUND_RE = /\b(?:UNION|INTERSECT|EXCEPT)\b/i
    SELECT_OR_WITH_RE = /\A(?:SELECT|WITH)\b/i
    FROM_QUOTE_RE = /\b(?:FROM|JOIN)\s*'/i
    TABLE_RE = /\b(?:FROM|JOIN)\s+(?:[`"\[]?[A-Za-z_][A-Za-z0-9_]*[`"\]]?\.)?[`"\[]?([A-Za-z_][A-Za-z0-9_]*)[`"\]]?/i
    ALIAS_RE = /\b(?:FROM|JOIN)\s+(?:[`"\[]?[A-Za-z_]\w*[`"\]]?\.)?[`"\[]?([A-Za-z_]\w*)[`"\]]?(?:\s+(?:AS\s+)?[`"\[]?([A-Za-z_]\w*)[`"\]]?)?/i
    PREDICATE_RE = /\A(?:[`"\[]?([A-Za-z_]\w*)[`"\]]?\.)?[`"\[]?([A-Za-z_]\w*)[`"\]]?(?:\s*=\s*(.+)|\s+IN\s*\((.+)\))\z/i
    ALL_QMARK_IN_RE = /\A\s*\?(?:\s*,\s*\?)*\s*\z/
    DOLLAR_BIND_RE = /\A\$(\d+)\z/
    NUMBER_RE = /\A-?\d+(?:\.\d+)?\z/

    INTERNAL_TABLE_SET = ReadTracker::INTERNAL_TABLES.to_h { |t| [t, true] }.freeze
    SQL_KEYWORD_SET = ReadTracker::SQL_KEYWORDS.to_h { |k| [k, true] }.freeze
    SPACES = Array.new(256) { |n| (" " * n).freeze }.freeze

    # Pure SQL structure cached per Fiber/Thread after a query is seen twice.
    # Dynamic partition columns (InstantRecord.syncable_models) and bind values
    # are always resolved fresh on every call.
    SqlPlan = Struct.new(:tables, :predicates)
    EMPTY_PREDICATES = [].freeze
    CACHE_KEY = :__instant_record_read_tracker_sql_cache__
    SEEN_KEY = :__instant_record_read_tracker_sql_seen__
    CACHE_MAX = 512
    CACHE_MAX_BYTES = 4096
    SEEN_MASK = 1023
    private_constant :SqlPlan, :EMPTY_PREDICATES, :CACHE_KEY, :SEEN_KEY, :CACHE_MAX, :CACHE_MAX_BYTES, :SEEN_MASK

    # The partition columns of one query, read when the first is looked for.
    class PartitionColumns
      def initialize(&read)
        @read = read
      end

      def key?(column) = (@columns ||= @read.call).key?(column)
    end
    private_constant :PartitionColumns

    def record_sql(sql, binds = nil)
      return unless @tracking && @frame

      str = sql.instance_of?(String) ? sql : sql.to_s
      return super unless scannable?(str)

      if str.bytesize <= CACHE_MAX_BYTES
        cache = (Thread.current[CACHE_KEY] ||= {})
        if (plan = cache[str])
          return apply_sql_plan(plan, binds)
        end

        seen = (Thread.current[SEEN_KEY] ||= Array.new(SEEN_MASK + 1))
        h = str.hash
        slot = h & SEEN_MASK
        if seen[slot] == h
          plan = compile_sql_plan(str)
          cache.shift if cache.size >= CACHE_MAX
          cache[str.dup.freeze] = plan
          return apply_sql_plan(plan, binds)
        else
          seen[slot] = h
        end
      end

      record_sql_uncached(str, binds)
    end

    private

    def scannable?(sql)
      sql.instance_of?(String) && sql.encoding == Encoding::UTF_8 && sql.valid_encoding?
    end

    def spaces(n)
      SPACES[n] || (" " * n)
    end

    def internal_table?(name)
      INTERNAL_TABLE_SET.key?(name) || name.start_with?("sqlite_")
    end

    # The original leaves a column's list unique and sorted after every query, so
    # a page that reads one table row by row sorts a growing list each time. Here
    # values are appended, and finalize, which sorts anyway, makes them unique.
    def merge_table_read(frame, table, new_partitions)
      existing = frame[table]
      return super if existing.nil? || existing.empty? || new_partitions.empty?

      frame[table] = existing.select { |col, vals| (more = new_partitions[col]) && vals.concat(more) }
    end

    def finalize(frame)
      # Copies: another thread may add to the frame meanwhile.
      frame.values.each { |columns| columns.values.each(&:uniq!) }
      super
    end

    def record_sql_uncached(str, binds)
      b0 = str.getbyte(0)
      return unless b0

      query = (b0 > 32 && b0 != 45 && b0 != 47) ? str : strip_leading_comments(str)
      return unless query.match?(SELECT_OR_WITH_RE)

      tables, single_from = extract_tables_with_count(query)
      return if tables.empty?

      where_partitions = extract_outer_partitions_fast(query, tables, binds, single_from)
      frame = @frame
      tables.each do |table|
        part = where_partitions[table]
        if part && !part.empty?
          merge_table_read(frame, table, part)
        elsif !frame.key?(table) || !frame[table].empty?
          frame[table] = {}
        end
      end
    end
  end
end

require_relative "read_tracker_scan/sql_plan"
require_relative "read_tracker_scan/masking"
require_relative "read_tracker_scan/clause_splitting"
require_relative "read_tracker_scan/tables_and_partitions"

InstantRecord::ReadTracker.singleton_class.prepend(InstantRecord::ReadTrackerScan)
