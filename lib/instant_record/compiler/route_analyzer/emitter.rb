# frozen_string_literal: true

module InstantRecord
  class Compiler
    class RouteAnalyzer
      private

      # --- AST-preserving local config/routes.rb emitter ---

      def emit_statements(stmts, source, local, out, depth)
        stmts.each { |stmt| emit_node(stmt, source, local, out, depth) }
      end

      def emit_node(node, source, local, out, depth)
        case node
        when Prism::IfNode
          return emit_call(node, source, local, out, depth) if local && !subtree_has_special_calls?(node, source)

          emit_statements(statements_of(node.statements), source, local, out, depth)
          emit_node(node.subsequent, source, local, out, depth) if node.subsequent
          return
        when Prism::UnlessNode
          return emit_call(node, source, local, out, depth) if local && !subtree_has_special_calls?(node, source)

          emit_statements(statements_of(node.statements), source, local, out, depth)
          emit_node(node.else_clause, source, local, out, depth) if node.else_clause
          return
        when Prism::ElseNode
          emit_statements(statements_of(node.statements), source, local, out, depth)
          return
        end
        return unless node.is_a?(Prism::CallNode) && node.receiver.nil?

        case node.name
        when :local_first
          return unless active_island?(declared_island(node)) && literal_block?(node)

          emit_statements(statements_of(node.block.body), source, true, out, depth)
        when :draw
          with_drawn_file(node) do |statements, drawn_source|
            emit_statements(statements, drawn_source, local, out, depth)
          end
        when :namespace, :scope, :resources, :resource, :member, :collection, :constraints, :defaults
          emit_container(node, source, local, out, depth)
        when :root, :get, :post, :put, :patch, :delete, :match
          emit_call(node, source, local, out, depth)
        end
      end

      def emit_call(node, source, local, out, depth)
        return unless local

        emit_reindented_loc(node.location, source, out, depth)
      end

      def emit_container(node, source, local, out, depth)
        unless literal_block?(node) && subtree_has_special_calls?(node.block.body, source)
          return emit_call(node, source, local, out, depth)
        end

        start = out.bytesize
        indent = indent_for(depth)
        out << indent << container_header(node, source) << "\n"
        header_end = out.bytesize
        emit_statements(statements_of(node.block.body), source, local, out, depth + 1)
        if !local && out.bytesize == header_end
          out.bytesplice(start, header_end - start, "")
        else
          out << indent << node.block.closing_loc.slice << "\n"
        end
      end

      def subtree_has_special_calls?(node, source)
        return false unless node

        cached = @special_calls_cache[node]
        return cached unless cached.nil?

        offsets = special_text_offsets(source)
        return (@special_calls_cache[node] = false) if offsets.empty?

        loc = node.location
        start_off = loc.start_offset
        next_off = offsets.bsearch { |off| off >= start_off }
        return (@special_calls_cache[node] = false) unless next_off && next_off < loc.end_offset

        @special_calls_cache[node] = ast_has_special_calls?(node, source)
      end

      def special_text_offsets(source)
        @special_offsets_cache[source] ||= begin
          offsets = []
          pos = 0
          while (idx = source.byteindex("local_first", pos))
            offsets << idx
            pos = idx + 11
          end
          pos = 0
          while (idx = source.byteindex("draw", pos))
            offsets << idx
            pos = idx + 4
          end
          offsets.sort! if offsets.length > 1
          offsets
        end
      end

      def ast_has_special_calls?(node, source)
        if node.is_a?(Prism::CallNode) && node.receiver.nil?
          name = node.name
          return true if name == :local_first || name == :draw
        end

        node.child_nodes.any? { |child| subtree_has_special_calls?(child, source) }
      end

      def container_header(node, source)
        # The parameters of a block that uses _1 or it span the whole block.
        parameters = node.block.parameters
        header = parameters.is_a?(Prism::BlockParametersNode) ? parameters.location : node.block.opening_loc
        start_off = node.location.start_offset
        source.byteslice(start_off, header.end_offset - start_off).strip
      end

      def indent_for(depth)
        INDENTS[depth] || ("  " * depth)
      end

      def emit_reindented_loc(loc, source, out, depth)
        start_off = loc.start_offset
        end_off = loc.end_offset
        return if start_off >= end_off

        indent = indent_for(depth)
        nl = source.byteindex("\n", start_off)
        if nl.nil? || nl >= end_off
          line_end = (end_off > start_off && source.getbyte(end_off - 1) == 13) ? end_off - 1 : end_off
          fs = skip_leading_ascii_whitespace(source, start_off, line_end)
          if fs == line_end
            out << (depth == 1 ? "\n" : "#{indent}\n")
          else
            out << indent << source.byteslice(fs, line_end - fs) << "\n"
          end
          return
        end

        slice = source.byteslice(start_off, end_off - start_off)
        if slice.valid_encoding? && slice.getbyte(0) > 32 && !slice.include?("\r") && !BLANK_LINE_RE.match?(slice)
          last_nl = slice.byterindex("\n")
          k = 0
          pos = last_nl + 1
          len = slice.bytesize
          k += 1 while pos + k < len && slice.getbyte(pos + k) == 32
          if k < 32 && pos + k < len && slice.getbyte(pos + k) > 32 &&
             (k == 0 || !LESS_INDENT_RES[k].match?(slice))
            if k == indent.bytesize
              out << indent << slice << "\n"
            else
              nl_indent = NL_INDENTS[depth] || "\n#{indent}"
              out << indent << slice.gsub(NL_SPACES[k], nl_indent) << "\n"
            end
            return
          end
        end

        emit_reindented_loc_slow(source, start_off, end_off, nl, out, indent, depth)
      end

      def emit_reindented_loc_slow(source, start_off, end_off, nl, out, indent, depth)
        line0_end = (nl > start_off && source.getbyte(nl - 1) == 13) ? nl - 1 : nl
        fs = skip_leading_ascii_whitespace(source, start_off, line0_end)

        # Pass 1: find common leading space indent across non-blank subsequent lines.
        min_indent = nil
        pos = nl + 1
        while pos < end_off
          next_nl = source.byteindex("\n", pos)
          has_nl = next_nl && next_nl < end_off
          raw_end = has_nl ? next_nl : end_off
          line_end = (raw_end > pos && source.getbyte(raw_end - 1) == 13) ? raw_end - 1 : raw_end

          spaces = leading_spaces_in_range(source, pos, line_end)
          if spaces && (min_indent.nil? || spaces < min_indent)
            min_indent = spaces
            break if min_indent == 0
          end
          break unless has_nl

          pos = next_nl + 1
        end
        min_indent ||= 0

        if fs == line0_end
          out << (depth == 1 ? "\n" : "#{indent}\n")
        else
          out << indent << source.byteslice(fs, line0_end - fs) << "\n"
        end

        # Pass 2: emit subsequent lines directly from source without intermediate line arrays.
        pos = nl + 1
        while pos < end_off
          next_nl = source.byteindex("\n", pos)
          has_nl = next_nl && next_nl < end_off
          raw_end = has_nl ? next_nl : end_off
          line_end = (raw_end > pos && source.getbyte(raw_end - 1) == 13) ? raw_end - 1 : raw_end

          if range_blank?(source, pos, line_end)
            out << (depth == 1 ? "\n" : "#{indent}\n")
          else
            content_start = pos + min_indent
            out << indent << source.byteslice(content_start, line_end - content_start) << "\n"
          end
          break unless has_nl

          pos = next_nl + 1
        end
      end

      def skip_leading_ascii_whitespace(source, pos, line_end)
        while pos < line_end
          b = source.getbyte(pos)
          break unless b == 32 || (b >= 9 && b <= 13)

          pos += 1
        end
        pos
      end

      def leading_spaces_in_range(source, pos, line_end)
        return nil if pos >= line_end

        i = pos
        i += 1 while i < line_end && source.getbyte(i) == 32
        return nil if i == line_end
        return i - pos if source.getbyte(i) > 32

        range_blank?(source, i, line_end) ? nil : (i - pos)
      end

      def range_blank?(source, pos, line_end)
        i = pos
        while i < line_end
          b = source.getbyte(i)
          return false unless b == 32 || (b >= 9 && b <= 13) || b == 0

          i += 1
        end
        true
      end
    end
  end
end
