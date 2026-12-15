module InstantRecord
  class Compiler
    class AstLowerer
      # Applies non-overlapping byte-offset edits to a UTF-8 Ruby source string.
      def self.apply_edits(source, edits, source_bytes: nil)
        return source if edits.empty?

        sorted = edits.length > 1 ? edits.sort_by { |e| [e.start_offset, e.end_offset] } : edits
        prev_end = 0
        sorted.each do |edit|
          if edit.start_offset < prev_end
            raise BuildError, "Overlapping AST edits at byte offset #{edit.start_offset} < #{prev_end}"
          end
          prev_end = edit.end_offset
        end

        bytes = source_bytes || binary_view(source)
        out = String.new(capacity: bytes.bytesize, encoding: Encoding::BINARY)
        cursor = 0
        sorted.each do |edit|
          out << bytes.byteslice(cursor, edit.start_offset - cursor) if edit.start_offset > cursor
          repl = edit.replacement
          out << binary_view(repl) unless repl.empty?
          cursor = edit.end_offset
        end
        out << bytes.byteslice(cursor, bytes.bytesize - cursor) if cursor < bytes.bytesize
        out.force_encoding(source.encoding)
      end

      def self.constant_name(node)
        case node
        when Prism::ConstantReadNode
          node.name.to_s
        when Prism::ConstantPathNode
          parent = node.parent ? constant_name(node.parent) : ""
          return nil if parent.nil?

          parent.empty? ? "::#{node.name}" : "#{parent}::#{node.name}"
        end
      end

      def self.byteslice(str, start_offset, length)
        return "" if length <= 0

        str.byteslice(start_offset, length)
      end

      def self.binary_view(str)
        str.encoding == Encoding::BINARY ? str : str.b
      end

      def self.line_start_of(source, offset)
        return 0 if offset <= 0

        bytes = binary_view(source)
        idx = bytes.rindex(NEWLINE_B, offset - 1)
        idx ? idx + 1 : 0
      end

      def self.line_end_after(source, offset)
        bytes = binary_view(source)
        idx = bytes.index(NEWLINE_B, offset)
        idx ? idx + 1 : bytes.bytesize
      end

      def self.leading_indent(source, offset)
        line_start = line_start_of(source, offset)
        prefix = byteslice(source, line_start, offset - line_start)
        prefix[LEADING_INDENT_RE]
      end

      def self.only_whitespace_before_on_line?(source, offset)
        bytes = binary_view(source)
        line_start = line_start_of(bytes, offset)
        len = offset - line_start
        return true if len <= 0

        bytes.byteslice(line_start, len).match?(ONLY_WHITESPACE_RE)
      end

      def self.only_whitespace_or_comment_after_on_line?(source, offset)
        bytes = binary_view(source)
        line_end = line_end_after(bytes, offset)
        len = line_end - offset
        return true if len <= 0

        bytes.byteslice(offset, len).match?(TAIL_WHITESPACE_OR_COMMENT_RE)
      end

      def self.reindent_block(raw, target_indent:)
        return "" if raw.nil? || raw.empty?

        # Fast path for clean LF space-indented blocks without whitespace-only blank lines.
        # Uses literal String#gsub in C rather than splitting/rejoining every line.
        if raw.encoding.ascii_compatible? && raw.valid_encoding? &&
           !target_indent.include?("\\") &&
           !raw.include?("\r") && !raw.include?("\t") && !raw.include?("\f") &&
           !raw.include?("\v") && !raw.include?("\0") &&
           !raw.include?(" \n") && !raw.end_with?(" ")
          first_non_nl = raw.byteindex(FIRST_NON_NL_RE)
          return "" unless first_non_nl

          first_non_sp = raw.byteindex(FIRST_NON_SP_RE, first_non_nl)
          return "" unless first_non_sp

          indent = first_non_sp - first_non_nl
          if indent > 0
            shallow_re = indent <= MAX_CACHED_INDENT ? SHALLOW_LINE_RES[indent] : /\n {0,#{indent - 1}}[^ \n]/
            unless raw.match?(shallow_re)
              prefix = indent <= MAX_CACHED_INDENT ? SPACE_PREFIXES[indent] : (" " * indent)
              out = raw.gsub("\n#{prefix}", "\n#{target_indent}")
              if out.start_with?(prefix)
                rest = out.byteslice(indent, out.bytesize - indent)
                out = target_indent.empty? ? rest : "#{target_indent}#{rest}"
              end
              return out
            end
          end
        end

        reindent_block_general(raw, target_indent: target_indent)
      end

      def self.reindent_block_general(raw, target_indent:)
        lines = raw.split("\n", -1)
        trailing_empty = lines.last.empty?
        lines.pop if trailing_empty

        min_indent = nil
        valid_enc = raw.encoding.ascii_compatible? && raw.valid_encoding?
        n = lines.length
        i = 0
        while i < n
          line = lines[i]
          if line.empty?
            # already blank
          elsif (valid_enc ? BLANK_LINE_UTF8_RE.match?(line) : line.strip.empty?)
            lines[i] = ""
          else
            j = 0
            while (b = line.getbyte(j)) == 32 || b == 9
              j += 1
            end
            min_indent = j if min_indent.nil? || j < min_indent
          end
          i += 1
        end
        return "" if min_indent.nil?

        empty_target = target_indent.empty?
        if min_indent > 0 || !empty_target
          i = 0
          while i < n
            line = lines[i]
            unless line.empty?
              if empty_target
                line.slice!(0, min_indent)
              elsif min_indent == 0
                lines[i] = "#{target_indent}#{line}"
              else
                lines[i] = "#{target_indent}#{line.byteslice(min_indent, line.bytesize - min_indent)}"
              end
            end
            i += 1
          end
        end

        result = lines.join("\n")
        trailing_empty ? "#{result}\n" : result
      end
      private_class_method :reindent_block_general
    end
  end
end
