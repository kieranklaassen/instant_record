module InstantRecord
  class Compiler
    class AstLowerer
      class Collector < FastVisitor
        def initialize(lowerer, source, edits, is_client:, has_browser:, has_scoped:, has_syncable:, source_bytes:, candidate_offsets:)
          @lowerer = lowerer
          @source = source
          @edits = edits
          @is_client = is_client
          @has_browser = has_browser
          @has_scoped = has_scoped
          @has_syncable = has_syncable
          @source_bytes = source_bytes
          @candidate_offsets = candidate_offsets
          if candidate_offsets && !candidate_offsets.empty?
            @cand_min = candidate_offsets[0]
            @cand_max = candidate_offsets[-1]
            @cand_single = candidate_offsets.length == 1
          else
            @candidate_offsets = nil
          end
        end

        def visit_statements_node(node)
          return unless candidate_in?(node)

          node.body.each { |stmt| visit_removable(stmt) }
        end

        def visit_def_node(node)
          return unless candidate_in?(node)

          node.receiver&.accept(self)
          node.parameters&.accept(self)
          visit_value_returning_body(node.body)
        end

        def visit_block_node(node)
          return unless candidate_in?(node)

          node.parameters&.accept(self)
          visit_value_returning_body(node.body)
        end

        def visit_lambda_node(node)
          return unless candidate_in?(node)

          node.parameters&.accept(self)
          visit_value_returning_body(node.body)
        end

        def visit_parentheses_node(node)
          return unless candidate_in?(node)

          visit_value_returning_body(node.body)
        end

        def visit_class_node(node)
          return unless candidate_in?(node)

          super
        end

        def visit_module_node(node)
          return unless candidate_in?(node)

          super
        end

        def visit_begin_node(node)
          return unless candidate_in?(node)

          super
        end

        # Target nodes that may produce edits (the walk does not descend below an edit).
        def visit_call_node(node, removable = false)
          return unless candidate_in?(node)

          case node.name
          when :server_only, :browser_only, :client_only
            if @has_scoped &&
               (node.receiver.nil? || node.receiver.is_a?(Prism::SelfNode)) &&
               node.arguments.nil? &&
               node.block.is_a?(Prism::BlockNode)
              keep = @is_client ? (node.name != :server_only) : (node.name == :server_only)
              @edits << (keep ? unwrap_block_edit(node, removable) : remove_node_edit(node, removable))
              return
            end
          when :include
            if @has_syncable && node.receiver.nil? && node.block.nil?
              args = node.arguments&.arguments
              if args && args.length == 1
                name = AstLowerer.constant_name(args[0])
                if name == "InstantRecord::Syncable" || name == "::InstantRecord::Syncable"
                  @edits << replace_node_edit(args[0], "Syncable")
                  return
                end
              end
            end
          when :browser?, :!
            if @has_browser
              value = browser_predicate_value(node)
              unless value.nil?
                @edits << replace_node_edit(node, value.to_s)
                return
              end
            end
          end

          # Not `super`: calls are most of the walk, and the extra dispatch shows.
          node.receiver&.accept(self)
          node.arguments&.accept(self)
          node.block&.accept(self)
        end

        def visit_if_node(node, removable = false)
          return unless candidate_in?(node)

          if @has_browser
            value = browser_predicate_value(node.predicate)
            unless value.nil?
              kw = node.if_keyword_loc
              if kw.nil?
                chosen = value ? node.statements : node.subsequent&.statements
                @edits << replace_node_edit(node, chosen ? lower_node(chosen) : "nil")
              elsif kw.length == 5 # "elsif"
                @edits << elsif_edit_for(node, value)
              else
                @edits << branch_edit(node, taken: value, otherwise: node.subsequent, removable: removable)
              end
              return
            end
          end

          super(node)
        end

        def visit_unless_node(node, removable = false)
          return unless candidate_in?(node)

          if @has_browser
            value = browser_predicate_value(node.predicate)
            unless value.nil?
              @edits << branch_edit(node, taken: !value, otherwise: node.else_clause, removable: removable)
              return
            end
          end

          super(node)
        end

        def visit_and_node(node)
          if @has_browser
            left = browser_predicate_value(node.left)
            unless left.nil?
              @edits << replace_node_edit(node, left ? lower_node(node.right) : "false")
              return
            end
          end

          super
        end

        def visit_or_node(node)
          if @has_browser
            left = browser_predicate_value(node.left)
            unless left.nil?
              @edits << replace_node_edit(node, left ? "true" : lower_node(node.right))
              return
            end
          end

          super
        end

        private

        def candidate_in?(node)
          return true unless @candidate_offsets

          loc = node.location
          start_off = loc.start_offset
          end_off = loc.end_offset
          return false if end_off <= @cand_min || start_off > @cand_max
          return true if @cand_single

          offsets = @candidate_offsets
          lo = 0
          hi = offsets.length - 1
          while lo <= hi
            mid = (lo + hi) >> 1
            off = offsets[mid]
            if off < start_off
              lo = mid + 1
            elsif off >= end_off
              hi = mid - 1
            else
              return true
            end
          end
          false
        end

        # The last of several statements is the value of the body, so it is not removable.
        def visit_value_returning_body(body)
          return unless body

          if body.is_a?(Prism::StatementsNode)
            stmts = body.body
            last = stmts.length - 1
            return visit_removable(stmts[0]) if last == 0

            i = 0
            while i < last
              visit_removable(stmts[i])
              i += 1
            end
            stmts[last].accept(self)
          else
            body.accept(self)
          end
        end

        def visit_removable(stmt)
          case stmt
          when Prism::CallNode
            visit_call_node(stmt, true)
          when Prism::IfNode
            visit_if_node(stmt, true)
          when Prism::UnlessNode
            visit_unless_node(stmt, true)
          else
            stmt.accept(self)
          end
        end

        # true or false when the runtime decides `node`, nil when it does not.
        def browser_predicate_value(node)
          case node
          when Prism::ParenthesesNode
            stmts = node.body&.body
            stmts && stmts.length == 1 ? browser_predicate_value(stmts[0]) : nil
          when Prism::CallNode
            return unless node.arguments.nil? && node.block.nil?

            if node.name == :browser?
              recv = AstLowerer.constant_name(node.receiver)
              @is_client if recv == "InstantRecord" || recv == "::InstantRecord"
            elsif node.name == :!
              inner = browser_predicate_value(node.receiver)
              inner.nil? ? nil : !inner
            end
          when Prism::AndNode
            left = browser_predicate_value(node.left)
            left ? browser_predicate_value(node.right) : left
          when Prism::OrNode
            left = browser_predicate_value(node.left)
            left == false ? browser_predicate_value(node.right) : left
          end
        end

        # Lowers an `if` or `unless` whose body is known to run (`taken`) or not.
        # `otherwise` is its `else` or `elsif` clause.
        def branch_edit(node, taken:, otherwise:, removable:)
          # Modifier `stmt if cond` or `stmt unless cond`
          if node.end_keyword_loc.nil?
            return remove_node_edit(node, removable) unless taken

            return replace_node_edit(node, lower_node(node.statements))
          end

          if taken
            keep_branch_edit(
              node, node.statements,
              open_end: predicate_end(node),
              close_start: (otherwise&.location || node.end_keyword_loc).start_offset,
              removable: removable
            )
          elsif otherwise.is_a?(Prism::ElseNode)
            keep_branch_edit(
              node, otherwise.statements,
              open_end: otherwise.else_keyword_loc.end_offset,
              close_start: node.end_keyword_loc.start_offset,
              removable: removable
            )
          elsif otherwise
            # `if false ... elsif cond2 ... end` -> lower `if cond2 ... end`
            replace_node_edit(node, @lowerer.lower("if" + slice(otherwise.if_keyword_loc.end_offset, node.location.end_offset)))
          else
            remove_node_edit(node, removable)
          end
        end

        # An `elsif` sits inside an outer `if` whose predicate was not folded, so its
        # edit reaches to the `end` that closes the whole chain.
        def elsif_edit_for(node, value)
          start = node.location.start_offset
          chain_end = find_elsif_chain_end(node)
          if value
            close_start = node.subsequent&.location&.start_offset || chain_end
            replacement = "else#{lower_slice(predicate_end(node), close_start)}"
            Edit.new(start_offset: start, end_offset: chain_end, replacement: replacement)
          elsif node.subsequent
            replacement = lower_subsequent_clause(slice(node.subsequent.location.start_offset, chain_end))
            Edit.new(start_offset: start, end_offset: chain_end, replacement: replacement)
          else
            # Drop trailing dead `elsif` cleanly up to the closing `end` line
            start = AstLowerer.line_start_of(@source_bytes, start) if AstLowerer.only_whitespace_before_on_line?(@source_bytes, start)
            Edit.new(start_offset: start, end_offset: AstLowerer.line_start_of(@source_bytes, chain_end), replacement: "")
          end
        end

        def predicate_end(node)
          (node.then_keyword_loc || node.predicate.location).end_offset
        end

        def find_elsif_chain_end(node)
          curr = node
          while curr
            return curr.end_keyword_loc.start_offset if curr.respond_to?(:end_keyword_loc) && curr.end_keyword_loc

            curr = curr.respond_to?(:subsequent) ? curr.subsequent : nil
          end
          node.location.end_offset
        end

        # An `elsif` or `else` does not parse on its own.
        def lower_subsequent_clause(sub_raw)
          wrapper = "if __ir_keep__\n#{sub_raw}end\n"
          lowered = @lowerer.lower(wrapper)
          lowered.delete_prefix("if __ir_keep__\n").delete_suffix("end\n")
        end

        def unwrap_block_edit(call_node, removable)
          block = call_node.block
          return remove_node_edit(call_node, removable) if block.body.nil?

          opening = block.opening_loc
          closing = block.closing_loc
          if opening.start_line != closing.start_line && full_line_node?(call_node)
            body_start = AstLowerer.line_end_after(@source_bytes, opening.end_offset)
            body_end = AstLowerer.line_start_of(@source_bytes, closing.start_offset)
            keep_lines_edit(call_node, body_start, body_end, removable)
          else
            replace_node_edit(call_node, lower_node(block.body))
          end
        end

        def keep_branch_edit(node, statements, open_end:, close_start:, removable:)
          return remove_node_edit(node, removable) if statements.nil?

          if full_line_node?(node)
            body_start = AstLowerer.line_end_after(@source_bytes, open_end)
            body_end = AstLowerer.line_start_of(@source_bytes, close_start)
            return keep_lines_edit(node, body_start, body_end, removable) if body_end > body_start
          end

          replace_node_edit(node, lower_node(statements))
        end

        def keep_lines_edit(node, body_start, body_end, removable)
          line_start = AstLowerer.line_start_of(@source_bytes, node.location.start_offset)
          indent = slice(line_start, node.location.start_offset)[LEADING_INDENT_RE]
          body = AstLowerer.reindent_block(lower_slice(body_start, body_end), target_indent: indent)
          return remove_node_edit(node, removable) if body.empty?

          replace_lines_edit(node, body)
        end

        def remove_node_edit(node, removable)
          if removable && full_line_node?(node)
            replace_lines_edit(node, "")
          else
            replace_node_edit(node, "nil")
          end
        end

        def replace_node_edit(node, replacement)
          Edit.new(start_offset: node.location.start_offset, end_offset: node.location.end_offset, replacement: replacement)
        end

        def replace_lines_edit(node, replacement)
          Edit.new(
            start_offset: AstLowerer.line_start_of(@source_bytes, node.location.start_offset),
            end_offset: AstLowerer.line_end_after(@source_bytes, node.location.end_offset),
            replacement: replacement
          )
        end

        def full_line_node?(node)
          AstLowerer.only_whitespace_before_on_line?(@source_bytes, node.location.start_offset) &&
            AstLowerer.only_whitespace_or_comment_after_on_line?(@source_bytes, node.location.end_offset)
        end

        def lower_node(node)
          lower_slice(node.location.start_offset, node.location.end_offset)
        end

        def lower_slice(start_offset, end_offset)
          @lowerer.lower(slice(start_offset, end_offset))
        end

        def slice(start_offset, end_offset)
          AstLowerer.byteslice(@source, start_offset, end_offset - start_offset)
        end
      end
      private_constant :Collector
    end
  end
end
