module InstantRecord
  module Native
    class Ship
      module SwiftScanner
        # Where Swift makes a Releases, and the number it gives as built.
        RELEASES = /\bReleases\b(?:\.init|[?!]?\s*=\s*\.init)?\s*\(/
        BUILT = /(?:\A|,)\s*built:\s*(\d[\d_]*)\s*[,)]/
        # A Releases got some other way is still one.
        NAMED = /\bReleases\b(?![?!]?\s*=\s*nil\b)/

        class << self
          def named?(text)
            return false unless text.include?("Releases")

            NAMED.match?(uncommented(text))
          end

          def fill(text, number)
            # A comment is kept as it is, and its length too.
            numbers(text).compact.sort_by(&:begin).reverse_each.with_object(text.dup) { |range, out| out[range] = number.to_s }
          end

          # For each Releases that is made: where its built number is, or nil when
          # it has none that is written out.
          def numbers(text)
            return [] unless text.include?("Releases")

            blank = uncommented(text)
            found = []
            at = 0
            while (match = RELEASES.match(blank, at))
              at = match.end(0)
              built = BUILT.match(top_level_arguments(match.post_match))
              found << (built && ((at + built.begin(1))...(at + built.end(1))))
            end
            found
          end

          # With each comment and string blanked, so that places in it are places
          # in the text. A URL in a string has slashes too.
          def uncommented(text)
            chars = text.chars
            len = chars.length
            i = 0
            interpolations = []
            string = nil

            while i < len
              if string
                i, string = scan_string_char(chars, i, string, interpolations)
                next
              end

              ch = chars[i]
              if ch == "/" && chars[i + 1] == "/"
                while i < len && chars[i] != "\n"
                  chars[i] = " "
                  i += 1
                end
              elsif ch == "/" && chars[i + 1] == "*"
                i = scan_block_comment(chars, i)
              elsif ch == "#" || ch == '"'
                hashes, multiline, open_len = opening_string(chars, i)
                if open_len
                  blank_range(chars, i, i + open_len)
                  string = [hashes, multiline]
                  i += open_len
                else
                  i += hashes.positive? ? hashes : 1
                end
              elsif !interpolations.empty? && ch == "("
                interpolations[-1][2] += 1
                i += 1
              elsif !interpolations.empty? && ch == ")"
                interpolations[-1][2] -= 1
                if interpolations[-1][2].zero?
                  hashes, multiline, = interpolations.pop
                  string = [hashes, multiline]
                end
                i += 1
              else
                i += 1
              end
            end

            chars.join
          end

          private

          # Mask nested `(...)`, `[...]`, and `{...}` in place so `BUILT` only
          # matches top-level labels at their original character indices.
          def top_level_arguments(rest)
            paren = 1
            bracket = 0
            brace = 0
            out = +""
            rest.each_char do |ch|
              case ch
              when "("
                paren += 1
                out << "!"
              when ")"
                paren -= 1
                out << (paren.zero? && bracket.zero? && brace.zero? ? ")" : "!")
                break if paren.zero?
              when "["
                bracket += 1
                out << "!"
              when "]"
                bracket -= 1 if bracket.positive?
                out << "!"
              when "{"
                brace += 1
                out << "!"
              when "}"
                brace -= 1 if brace.positive?
                out << "!"
              else
                out << (paren == 1 && bracket.zero? && brace.zero? ? ch : "!")
              end
            end
            out
          end

          def scan_string_char(chars, i, string, interpolations)
            hashes, multiline = string
            ch = chars[i]
            return [i + 1, nil] if !multiline && ch == "\n"

            if ch == "\\" && hashes_at?(chars, i + 1, hashes)
              esc_end = i + 1 + hashes
              if chars[esc_end] == "("
                blank_range(chars, i, esc_end)
                interpolations << [hashes, multiline, 1]
                return [esc_end + 1, nil]
              elsif !multiline && chars[esc_end] == "\n"
                blank_range(chars, i, esc_end)
                return [esc_end + 1, nil]
              else
                stop = [esc_end + 1, chars.length].min
                blank_range(chars, i, stop)
                return [stop, string]
              end
            end

            if closing_quote_at?(chars, i, hashes, multiline)
              close_len = (multiline ? 3 : 1) + hashes
              blank_range(chars, i, i + close_len)
              return [i + close_len, nil]
            end

            chars[i] = " " if ch != "\n"
            [i + 1, string]
          end

          def scan_block_comment(chars, i)
            len = chars.length
            depth = 1
            blank_range(chars, i, i + 2)
            i += 2
            while i < len && depth.positive?
              if chars[i] == "/" && chars[i + 1] == "*"
                depth += 1
                blank_range(chars, i, i + 2)
                i += 2
              elsif chars[i] == "*" && chars[i + 1] == "/"
                depth -= 1
                blank_range(chars, i, i + 2)
                i += 2
              else
                chars[i] = " " if chars[i] != "\n"
                i += 1
              end
            end
            i
          end

          def opening_string(chars, i)
            hashes = 0
            hashes += 1 while chars[i + hashes] == "#"
            return [hashes, false, nil] unless chars[i + hashes] == '"'

            quote = i + hashes
            multiline = chars[quote + 1] == '"' && chars[quote + 2] == '"' && (chars[quote + 3] == "\n" || chars[quote + 3] == "\r")
            [hashes, multiline, hashes + (multiline ? 3 : 1)]
          end

          def blank_range(chars, from, to)
            k = from
            while k < to
              chars[k] = " " if chars[k] != "\n"
              k += 1
            end
          end

          def hashes_at?(chars, index, count)
            k = 0
            while k < count
              return false unless chars[index + k] == "#"

              k += 1
            end
            true
          end

          def closing_quote_at?(chars, index, hashes, multiline)
            if multiline
              chars[index] == '"' && chars[index + 1] == '"' && chars[index + 2] == '"' && hashes_at?(chars, index + 3, hashes)
            else
              chars[index] == '"' && hashes_at?(chars, index + 1, hashes)
            end
          end
        end
      end
    end
  end
end
