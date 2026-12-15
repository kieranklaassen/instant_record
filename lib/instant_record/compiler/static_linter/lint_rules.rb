module InstantRecord
  class Compiler
    class StaticLinter
      class LintVisitor
        private

        # --- Rule 1: >31-bit integer literals & constant expressions ---

        def int_receiver_candidate?(node)
          case node
          when Prism::IntegerNode, Prism::CallNode, Prism::ParenthesesNode
            true
          when Prism::ConstantReadNode, Prism::ConstantPathNode
            !@const_ints.empty?
          else
            false
          end
        end

        def check_int_call(node)
          return if @reported_int_nodes&.include?(node)

          args = node.arguments&.arguments
          return if args && args.length != 1

          lhs = eval_const_int(node.receiver)
          return unless int32?(lhs)

          if args
            rhs = eval_const_int(args[0])
            return unless int32?(rhs)

            value = eval_binary(node.name, lhs, rhs)
          else
            value = eval_unary(node.name, lhs)
          end

          return unless overflow?(value)

          mark_subtree_reported(node)
          report_int_overflow(node, value)
        end

        def report_int_overflow(node, value)
          detail = value == :overflow ? "exceeds 32-bit signed integer range" : "evaluates to #{value}, outside 32-bit signed integer range (#{INT32_MIN}..#{INT32_MAX})"
          add_diagnostic(
            rule: :integer_overflow,
            node: node,
            message: "Integer #{node.slice.inspect} #{detail}; compiled wasm32/Spinel builds raise RangeError on >31-bit values."
          )
        end

        def mark_subtree_reported(node)
          (@reported_int_nodes ||= Set.new.compare_by_identity).add(node)
          node.compact_child_nodes.each { |child| mark_subtree_reported(child) }
        end

        def int32?(value)
          value.is_a?(Integer) && INT32_RANGE.cover?(value)
        end

        def overflow?(value)
          !value.nil? && !int32?(value)
        end

        def eval_const_int(node)
          case node
          when Prism::IntegerNode
            node.value
          when Prism::ParenthesesNode
            eval_const_int(only_statement(node))
          when Prism::ConstantReadNode, Prism::ConstantPathNode
            return if @const_ints.empty?

            find_const_int(node)
          when Prism::CallNode
            return if node.block

            args_node = node.arguments
            if args_node.nil?
              lhs = eval_const_int(node.receiver)
              return :overflow if lhs == :overflow
              return unless lhs.is_a?(Integer)

              eval_unary(node.name, lhs)
            else
              args = args_node.arguments
              return if args.length != 1

              lhs = eval_const_int(node.receiver)
              rhs = eval_const_int(args[0])
              return :overflow if lhs == :overflow || rhs == :overflow
              return unless lhs.is_a?(Integer) && rhs.is_a?(Integer)

              eval_binary(node.name, lhs, rhs)
            end
          end
        end

        def find_const_int(node)
          name = AstLowerer.constant_name(node)
          lookup(name) { |full_name| @const_ints[full_name] } if name
        end

        def eval_unary(name, value)
          case name
          when :-@ then -value
          when :+@ then value
          when :~ then ~value
          else
            multiplier = BYTE_MULTIPLIERS[name]
            value * multiplier if multiplier
          end
        end

        def eval_binary(name, lhs, rhs)
          case name
          when :+ then lhs + rhs
          when :- then lhs - rhs
          when :* then lhs * rhs
          when :/ then lhs / rhs unless rhs == 0
          when :% then lhs % rhs unless rhs == 0
          when :& then lhs & rhs
          when :| then lhs | rhs
          when :^ then lhs ^ rhs
          when :**
            return if rhs < 0

            lhs.abs >= 2 && rhs >= 32 ? :overflow : lhs**rhs
          when :<<
            return if rhs < 0

            lhs != 0 && rhs >= 32 ? :overflow : lhs << rhs
          when :>> then lhs >> rhs unless rhs < 0
          end
        end

        # --- Rule 2: Untyped `{}` hashes in Native::Screen params:/args:/props: ---

        def screen_superclass?(superclass)
          return false unless superclass

          name = AstLowerer.constant_name(superclass)
          return false unless name

          SCREEN_SUPERCLASSES.include?(name.delete_prefix("::"))
        end

        def collect_empty_hash_helpers(class_node)
          helpers = nil
          body_statements(class_node).each do |stmt|
            next unless stmt.is_a?(Prism::DefNode) && stmt.receiver.nil? && stmt.parameters.nil?

            if empty_hash_literal?(only_statement(stmt))
              (helpers ||= Set.new).add(stmt.name)
            end
          end
          helpers
        end

        def track_empty_hash_local(write_node)
          if empty_hash_literal?(write_node.value)
            (@empty_hash_locals ||= Set.new).add(write_node.name)
          else
            @empty_hash_locals&.delete(write_node.name)
          end
        end

        def check_screen_def_params(params)
          params.optionals.each { |param| check_screen_default(param, "#{param.name} = {}") }
          params.keywords.each do |param|
            check_screen_default(param, "#{param.name}: {}") if param.is_a?(Prism::OptionalKeywordParameterNode)
          end
        end

        def check_screen_default(param, snippet)
          return unless SCREEN_HASH_KEYS.include?(param.name) && empty_hash_literal?(param.value)

          report_untyped_hash(param, snippet)
        end

        def check_screen_call(call_node)
          if @empty_hash_locals && HASH_MUTATION_OPS.include?(call_node.name) && call_node.receiver.is_a?(Prism::LocalVariableReadNode)
            @empty_hash_locals.delete(call_node.receiver.name)
          end

          args_node = call_node.arguments
          return unless args_node

          args = args_node.arguments
          if SCREEN_HASH_SETTERS.include?(call_node.name)
            report_untyped_hash(args[0], "#{call_node.name} {}") if untyped_hash_expr?(args[0])
            return
          end

          args.each do |arg|
            next unless arg.is_a?(Prism::KeywordHashNode)

            arg.elements.each do |assoc|
              next unless assoc.is_a?(Prism::AssocNode) && assoc.key.is_a?(Prism::SymbolNode)

              key = assoc.key.unescaped.to_sym
              if SCREEN_HASH_KEYS.include?(key) && untyped_hash_expr?(assoc.value)
                report_untyped_hash(assoc.value, "#{key}: #{assoc.value.slice}")
              end
            end
          end
        end

        def empty_hash_literal?(node)
          case node
          when Prism::HashNode
            node.elements.empty?
          when Prism::CallNode
            node.name == :new &&
              node.arguments.nil? &&
              node.block.nil? &&
              ((recv = AstLowerer.constant_name(node.receiver)) == "Hash" || recv == "::Hash")
          when Prism::ParenthesesNode
            empty_hash_literal?(only_statement(node))
          else
            false
          end
        end

        def untyped_hash_expr?(node)
          return true if empty_hash_literal?(node)

          case node
          when Prism::LocalVariableReadNode
            @empty_hash_locals&.include?(node.name)
          when Prism::CallNode
            node.receiver.nil? && node.arguments.nil? && node.block.nil? &&
              @empty_hash_helpers&.include?(node.name)
          when Prism::IfNode
            untyped_hash_expr?(node.statements) || untyped_hash_expr?(node.subsequent)
          when Prism::UnlessNode
            untyped_hash_expr?(node.statements) || untyped_hash_expr?(node.else_clause)
          when Prism::ElseNode
            untyped_hash_expr?(node.statements)
          when Prism::StatementsNode
            untyped_hash_expr?(node.body.last)
          when Prism::ParenthesesNode
            untyped_hash_expr?(only_statement(node))
          else
            false
          end
        end

        def report_untyped_hash(node, snippet)
          add_diagnostic(
            rule: :untyped_screen_hash,
            node: node,
            message: "Untyped empty hash in Native::Screen (#{snippet}); use InstantRecord::Native::Node.strings so Spinel types it as Hash[String, String]."
          )
        end

        # --- Rule 3: server_only constant references from shared code ---

        def check_server_only_const_ref(node)
          name = AstLowerer.constant_name(node)
          return unless name

          matched = lookup(name) { |full_name| matching_server_only_constant(full_name) }
          return unless matched

          defined_at = @server_only[matched]
          origin = defined_at ? " (defined inside server_only at #{defined_at})" : " (server-only gem constant)"
          add_diagnostic(
            rule: :server_only_constant,
            node: node,
            message: "Shared/client code references server_only constant `#{matched}`#{origin}; wrap in `server_only` or define a client counterpart."
          )
        end

        # The name itself or the closest namespace around it that is server_only:
        # `ServerOnlyClass::SUB` matches `ServerOnlyClass`.
        def matching_server_only_constant(full_name)
          until @server_only.key?(full_name)
            idx = full_name.rindex("::")
            return unless idx

            full_name = full_name.byteslice(0, idx)
          end
          full_name
        end
      end
    end
  end
end
