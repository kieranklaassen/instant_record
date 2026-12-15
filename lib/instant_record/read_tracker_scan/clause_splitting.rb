# frozen_string_literal: true

module InstantRecord
  module ReadTrackerScan
    private

    def extract_outer_where(sql)
      return super unless scannable?(sql)
      return [nil, 0] unless sql.match?(WHERE_RE)

      nq = sql.byteindex("'")
      nl = sql.byteindex("(")
      nr = sql.byteindex(")")
      first_special = nq
      first_special = nl if nl && (!first_special || nl < first_special)
      first_special = nr if nr && (!first_special || nr < first_special)

      unless first_special
        where_pos = sql.index(WHERE_RE)
        return [nil, 0] unless where_pos

        start = where_pos + 5
        if sql.ascii_only?
          stop_pos = sql.byteindex(STOP_RE, start)
          slice = stop_pos ? sql.byteslice(start, stop_pos - start) : sql.byteslice(start, sql.bytesize - start)
        else
          stop_pos = sql.index(STOP_RE, start)
          slice = stop_pos ? sql[start...stop_pos] : sql[start..]
        end
        return [slice.strip, start]
      end

      where_byte = sql.byteindex(WHERE_RE)
      return [nil, 0] unless where_byte

      # Fast path: WHERE appears before the first quote or paren, so we only
      # need to mask the tail after WHERE (or skip masking if no stop keyword).
      if where_byte < first_special
        start_byte = where_byte + 5
        start = sql.ascii_only? ? start_byte : sql.byteslice(0, start_byte).length
        rest = sql.byteslice(start_byte, sql.bytesize - start_byte)
        return [rest.strip, start] unless rest.match?(STOP_RE)

        masked = top_level_text(rest)
        stop = masked.index(STOP_RE)
        slice = stop ? (rest.ascii_only? ? rest.byteslice(0, stop) : rest[0...stop]) : rest
        return [slice.strip, start]
      end

      outer = top_level_text(sql)
      where_pos = outer.index(WHERE_RE)
      return [nil, 0] unless where_pos

      start = where_pos + 5
      unless nq && sql.byteindex("''", nq)
        stop_pos = outer.ascii_only? ? outer.byteindex(STOP_RE, start) : outer.index(STOP_RE, start)
        if sql.ascii_only?
          slice = stop_pos ? sql.byteslice(start, stop_pos - start) : sql.byteslice(start, sql.bytesize - start)
        else
          slice = stop_pos ? sql[start...stop_pos] : sql[start..]
        end
        return [slice.strip, start]
      end

      rest = sql[start..]
      return [rest.strip, start] unless rest.match?(STOP_RE)

      masked = top_level_text(rest)
      stop = masked.index(STOP_RE) || rest.length
      [rest[0...stop].strip, start]
    end

    def split_top_level_and(clause)
      return super unless scannable?(clause)
      return [clause.dup] unless clause.match?(AND_RE)

      unless clause.byteindex("'") || clause.byteindex("(") || clause.byteindex(")")
        return clause.split(AND_RE, -1)
      end

      split_by_masked_and(clause, top_level_text(clause))
    end

    def split_by_masked_and(clause, masked)
      return [clause.dup] unless masked.match?(AND_RE)

      parts = []
      cursor = 0
      if clause.ascii_only? && masked.ascii_only?
        while (m = AND_RE.match(masked, cursor))
          pos = m.begin(0)
          parts << clause.byteslice(cursor, pos - cursor)
          cursor = m.end(0)
        end
        parts << clause.byteslice(cursor, clause.bytesize - cursor)
      else
        masked.scan(AND_RE) do
          pos = Regexp.last_match.begin(0)
          parts << clause[cursor...pos]
          cursor = Regexp.last_match.end(0)
        end
        parts << clause[cursor..]
      end
      parts
    end

    # A place in the mask is used as a place in the text, as in the original, even
    # where the mask is shorter. Text that is not ASCII is cut in UTF-32, where a
    # place is found without reading what comes before it.
    def split_top_level_commas(text)
      return super unless scannable?(text)

      nc = text.byteindex(",")
      return [text.dup] unless nc

      nq = text.byteindex("'")
      nl = text.byteindex("(")
      nr = text.byteindex(")")
      return text.split(",", -1) unless nq || nl || nr

      # Without doubled quotes '', top-level commas sit at exact byte offsets
      # for both ASCII and non-ASCII valid UTF-8, avoiding a full mask pass.
      unless nq && text.byteindex("''", nq)
        parts = []
        len = text.bytesize
        cursor = 0
        depth = 0
        loop do
          idx = nc
          kind = 3
          if nq && (!idx || nq < idx)
            idx = nq
            kind = 0
          end
          if nl && (!idx || nl < idx)
            idx = nl
            kind = 1
          end
          if nr && (!idx || nr < idx)
            idx = nr
            kind = 2
          end
          break unless idx

          if kind == 3
            if depth == 0
              parts << text.byteslice(cursor, idx - cursor)
              cursor = idx + 1
            end
            nc = text.byteindex(",", idx + 1)
            break unless nc
          elsif kind == 0
            close = text.byteindex("'", idx + 1)
            break unless close

            end_pos = close + 1
            nq = text.byteindex("'", end_pos)
            nl = text.byteindex("(", end_pos) if nl && nl < end_pos
            nr = text.byteindex(")", end_pos) if nr && nr < end_pos
            nc = text.byteindex(",", end_pos) if nc && nc < end_pos
            break unless nc
          elsif kind == 1
            depth += 1
            nl = text.byteindex("(", idx + 1)
          else
            depth -= 1 if depth > 0
            nr = text.byteindex(")", idx + 1)
          end
        end
        parts << text.byteslice(cursor, len - cursor)
        return parts
      end

      masked = top_level_text(text)
      if text.ascii_only? && masked.ascii_only?
        parts = []
        cursor = 0
        while (pos = masked.byteindex(",", cursor))
          parts << text.byteslice(cursor, pos - cursor)
          cursor = pos + 1
        end
        parts << text.byteslice(cursor, text.bytesize - cursor)
        return parts
      end

      if text.bytesize <= 256
        parts = []
        cursor = 0
        while (pos = masked.index(",", cursor))
          parts << text[cursor...pos]
          cursor = pos + 1
        end
        parts << text[cursor..]
        return parts
      end

      wide = text.encode(Encoding::UTF_32LE)
      lengths = masked.split(",", -1).map(&:length)
      lengths.pop
      cursor = 0
      parts = lengths.map do |length|
        part = wide[cursor, length]
        cursor += length + 1
        part
      end
      parts << wide[cursor..]
      parts.map { |part| part.encode(Encoding::UTF_8) }
    end

    def unwrap_outer_parens(clause)
      return super unless scannable?(clause)

      text = clause.strip
      while text.start_with?("(") && text.end_with?(")")
        len = text.bytesize
        depth = 1
        nq = text.byteindex("'", 1)
        nl = text.byteindex("(", 1)
        nr = text.byteindex(")", 1)
        closes_early = false
        loop do
          idx = nq
          kind = 0
          if nl && (!idx || nl < idx)
            idx = nl
            kind = 1
          end
          if nr && (!idx || nr < idx)
            idx = nr
            kind = 2
          end
          break unless idx

          if kind == 0
            close = text.byteindex("'", idx + 1)
            while close && close + 1 < len && text.getbyte(close + 1) == 39
              close = text.byteindex("'", close + 2)
            end
            break unless close

            end_pos = close + 1
            nq = text.byteindex("'", end_pos)
            nl = text.byteindex("(", end_pos) if nl && nl < end_pos
            nr = text.byteindex(")", end_pos) if nr && nr < end_pos
          elsif kind == 1
            depth += 1
            nl = text.byteindex("(", idx + 1)
          else
            depth -= 1
            if depth == 0 && idx < len - 1
              closes_early = true
              break
            end
            nr = text.byteindex(")", idx + 1)
          end
        end
        break if closes_early

        text = text.byteslice(1, len - 2).strip
      end
      text
    end
  end
end
