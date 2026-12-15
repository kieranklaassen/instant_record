# frozen_string_literal: true

module InstantRecord
  module ReadTrackerScan
    private

    # Every character outside literals and parens, and a space for each one
    # inside. A doubled quote leaves nothing, as in the original, so a mask can
    # be shorter than its text.
    def top_level_text(sql)
      return super unless scannable?(sql)

      nq = sql.byteindex("'")
      nl = sql.byteindex("(")
      nr = sql.byteindex(")")
      return sql.dup unless nq || nl || nr

      ascii = sql.ascii_only?
      has_dd = nq && sql.byteindex("''", nq)
      out = sql.dup
      len = sql.bytesize

      if ascii && !has_dd
        unless nl || nr
          pos = nq
          while pos
            close = sql.byteindex("'", pos + 1)
            if close
              out[pos, close - pos + 1] = spaces(close - pos + 1)
              pos = sql.byteindex("'", close + 1)
            else
              out[pos, len - pos] = spaces(len - pos)
              break
            end
          end
          return out
        end

        depth = 0
        paren_start = 0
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
            close = sql.byteindex("'", idx + 1)
            end_pos = close ? close + 1 : len
            out[idx, end_pos - idx] = spaces(end_pos - idx) if depth == 0
            nq = close ? sql.byteindex("'", end_pos) : nil
            nl = sql.byteindex("(", end_pos) if nl && nl < end_pos
            nr = sql.byteindex(")", end_pos) if nr && nr < end_pos
          elsif kind == 1
            paren_start = idx if depth == 0
            depth += 1
            nl = sql.byteindex("(", idx + 1)
          else
            if depth > 0
              depth -= 1
              out[paren_start, idx - paren_start + 1] = spaces(idx - paren_start + 1) if depth == 0
            else
              out.setbyte(idx, 32)
            end
            nr = sql.byteindex(")", idx + 1)
          end
        end
        out[paren_start, len - paren_start] = spaces(len - paren_start) if depth > 0
        return out
      end

      # In-place bytesplice scanner for non-ASCII UTF-8 and/or doubled quotes ''
      shift = 0
      depth = 0
      paren_start = 0
      paren_doubled = 0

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
          close = sql.byteindex("'", idx + 1)
          doubled = 0
          while close && close + 1 < len && sql.getbyte(close + 1) == 39
            doubled += 1
            close = sql.byteindex("'", close + 2)
          end
          end_pos = close ? close + 1 : len
          if depth == 0
            blen = end_pos - idx
            slen = (ascii ? blen : sql.byteslice(idx, blen).length) - 2 * doubled
            out.bytesplice(idx - shift, blen, spaces(slen))
            shift += blen - slen
          else
            paren_doubled += doubled
          end
          nq = close ? sql.byteindex("'", end_pos) : nil
          nl = sql.byteindex("(", end_pos) if nl && nl < end_pos
          nr = sql.byteindex(")", end_pos) if nr && nr < end_pos
        elsif kind == 1
          if depth == 0
            paren_start = idx
            paren_doubled = 0
          end
          depth += 1
          nl = sql.byteindex("(", idx + 1)
        else
          if depth > 0
            depth -= 1
            if depth == 0
              blen = idx + 1 - paren_start
              slen = (ascii ? blen : sql.byteslice(paren_start, blen).length) - 2 * paren_doubled
              out.bytesplice(paren_start - shift, blen, spaces(slen))
              shift += blen - slen
            end
          else
            out.setbyte(idx - shift, 32)
          end
          nr = sql.byteindex(")", idx + 1)
        end
      end

      if depth > 0
        blen = len - paren_start
        slen = (ascii ? blen : sql.byteslice(paren_start, blen).length) - 2 * paren_doubled
        out.bytesplice(paren_start - shift, blen, spaces(slen))
      end
      out
    end

    def mask_string_literals(sql)
      return super unless scannable?(sql)

      nq = sql.byteindex("'")
      return sql.dup unless nq

      len = sql.bytesize
      out = sql.dup
      if sql.ascii_only?
        pos = nq
        while pos
          close = sql.byteindex("'", pos + 1)
          while close && close + 1 < len && sql.getbyte(close + 1) == 39
            close = sql.byteindex("'", close + 2)
          end
          if close
            out[pos, close - pos + 1] = spaces(close - pos + 1)
            pos = sql.byteindex("'", close + 1)
          else
            out[pos, len - pos] = spaces(len - pos)
            break
          end
        end
        return out
      end

      shift = 0
      pos = nq
      while pos
        close = sql.byteindex("'", pos + 1)
        while close && close + 1 < len && sql.getbyte(close + 1) == 39
          close = sql.byteindex("'", close + 2)
        end
        end_pos = close ? close + 1 : len
        blen = end_pos - pos
        slen = sql.byteslice(pos, blen).length
        out.bytesplice(pos - shift, blen, spaces(slen))
        shift += blen - slen
        pos = close ? sql.byteindex("'", end_pos) : nil
      end
      out
    end

    def count_placeholders(sql)
      return super unless scannable?(sql)

      nmark = sql.byteindex("?")
      return 0 unless nmark

      nq = sql.byteindex("'")
      return sql.count("?") unless nq

      count_placeholders_between(sql, nmark, nq, sql.bytesize)
    end

    def count_placeholders_upto(sql, limit_bytes)
      nmark = sql.byteindex("?")
      return 0 unless nmark && nmark < limit_bytes

      nq = sql.byteindex("'")
      if !nq || nq >= limit_bytes
        count = 1
        while (nmark = sql.byteindex("?", nmark + 1)) && nmark < limit_bytes
          count += 1
        end
        return count
      end

      count_placeholders_between(sql, nmark, nq, limit_bytes)
    end

    def count_placeholders_between(sql, nmark, nq, limit_bytes)
      count = 0
      while nmark && nmark < limit_bytes
        if nq && nq < nmark
          close = sql.byteindex("'", nq + 1)
          while close && close + 1 < limit_bytes && sql.getbyte(close + 1) == 39
            close = sql.byteindex("'", close + 2)
          end
          break unless close && close < limit_bytes

          pos = close + 1
          nq = sql.byteindex("'", pos)
          nmark = sql.byteindex("?", pos) if nmark < pos
        else
          count += 1
          nmark = sql.byteindex("?", nmark + 1)
        end
      end
      count
    end

    # What a mask leaves out becomes a space, so a keyword in the mask is also one
    # in the text: without one there, the mask is not needed.
    def find_top_level_keyword(sql, keyword)
      pattern = KEYWORDS[keyword]
      return super unless pattern && scannable?(sql)
      return nil unless sql.match?(pattern)

      nq = sql.byteindex("'")
      nl = sql.byteindex("(")
      nr = sql.byteindex(")")
      first_special = nq
      first_special = nl if nl && (!first_special || nl < first_special)
      first_special = nr if nr && (!first_special || nr < first_special)

      return sql.index(pattern) unless first_special

      pos_byte = sql.byteindex(pattern)
      if pos_byte < first_special
        return sql.ascii_only? ? pos_byte : sql.byteslice(0, pos_byte).length
      end

      top_level_text(sql).index(pattern)
    end
  end
end
