module InstantRecord
  class Compiler
    class StaticLinter
      # Operations that can produce an overflowing Integer from non-overflowing
      # 32-bit signed operands. Other ops (+@, ~, %, &, |, ^, >>) are still
      # evaluated inside eval_const_int when nested inside an outer expression.
      OVERFLOW_OPS = {
        :-@ => true, :+ => true, :- => true, :* => true,
        :/ => true, :** => true, :<< => true
      }.merge(BYTE_MULTIPLIERS.transform_values { true }).freeze

      HASH_MUTATION_OPS = %i[[]= store merge! update].freeze
      SCREEN_SUPERCLASSES = %w[InstantRecord::Native::Screen Native::Screen Screen].freeze

      private_constant :OVERFLOW_OPS, :HASH_MUTATION_OPS, :SCREEN_SUPERCLASSES

      # Allocation-minimized Prism::Visitor that checks only the rules active for each file.
      class LintVisitor < FastVisitor
        def initialize(diagnostics, server_only, server_only_leaf_syms)
          @diagnostics = diagnostics
          @server_only = server_only
          @server_only_leaf_syms = server_only_leaf_syms
        end

        def lint_file(rel, root, in_screen_path:, need_int:, need_screen:, need_so:)
          @rel = rel
          @namespace = []
          @namespace_so_hit = nil
          @in_screen = in_screen_path && need_screen
          @need_int = need_int
          @need_screen = need_screen
          @need_so = need_so
          @track_namespace = need_int || need_so
          @const_ints = {}
          @empty_hash_helpers = nil
          @empty_hash_locals = nil
          @reported_int_nodes = nil
          root.accept(self)
        end

        def visit_defined_node(_); end

        # Semantic rule visitors
        def visit_call_node(node)
          return if server_only_call?(node)

          if @need_int && OVERFLOW_OPS[node.name] && node.block.nil? && int_receiver_candidate?(node.receiver)
            check_int_call(node)
          end
          check_screen_call(node) if @in_screen

          # Not super: a frame less per call, so a longer chain can be read.
          node.receiver&.accept(self)
          node.arguments&.accept(self)
          node.block&.accept(self)
        end

        def visit_integer_node(node)
          return unless @need_int

          val = node.value
          return if int32?(val)
          return if @reported_int_nodes&.include?(node)

          (@reported_int_nodes ||= Set.new.compare_by_identity).add(node)
          report_int_overflow(node, val)
        end

        def visit_if_node(node)
          case browser_predicate(node.predicate)
          when true then node.statements&.accept(self)
          when false then node.subsequent&.accept(self)
          else
            node.predicate.accept(self)
            node.statements&.accept(self)
            node.subsequent&.accept(self)
          end
        end

        def visit_unless_node(node)
          case browser_predicate(node.predicate)
          when true then node.else_clause&.accept(self)
          when false then node.statements&.accept(self)
          else super
          end
        end

        def visit_class_node(node)
          node.superclass&.accept(self)

          if @need_screen
            outer_screen = @in_screen
            outer_helpers = @empty_hash_helpers
            @in_screen ||= screen_superclass?(node.superclass)
            @empty_hash_helpers = @in_screen ? collect_empty_hash_helpers(node) : nil
            walk_namespace(node)
            @in_screen = outer_screen
            @empty_hash_helpers = outer_helpers
          else
            walk_namespace(node)
          end
        end

        def visit_module_node(node)
          walk_namespace(node)
        end

        def visit_def_node(node)
          if @in_screen
            outer_locals = @empty_hash_locals
            @empty_hash_locals = nil
            check_screen_def_params(node.parameters) if node.parameters
            node.parameters&.accept(self)
            node.body&.accept(self)
            @empty_hash_locals = outer_locals
          else
            node.parameters&.accept(self)
            node.body&.accept(self)
          end
        end

        def visit_local_variable_write_node(node)
          track_empty_hash_local(node) if @in_screen
          node.value.accept(self)
        end

        def visit_instance_variable_write_node(node)
          if @in_screen && SCREEN_HASH_IVARS.include?(node.name) && empty_hash_literal?(node.value)
            report_untyped_hash(node, "#{node.name} = {}")
          end
          node.value.accept(self)
        end

        def visit_constant_write_node(node)
          if @need_int
            value = eval_const_int(node.value)
            if int32?(value)
              name = defined_name(node, @namespace)
              @const_ints[name] = value if name
            end
          end
          node.value.accept(self)
        end

        def visit_constant_path_write_node(node)
          node.target.parent&.accept(self)
          node.value.accept(self)
        end
        alias visit_constant_path_or_write_node visit_constant_path_write_node
        alias visit_constant_path_and_write_node visit_constant_path_write_node
        alias visit_constant_path_operator_write_node visit_constant_path_write_node

        def visit_constant_path_node(node)
          if @need_so
            hit = false
            curr = node
            while curr.is_a?(Prism::ConstantPathNode)
              hit ||= @server_only_leaf_syms[curr.name]
              curr = curr.parent
            end
            if curr.is_a?(Prism::ConstantReadNode)
              hit ||= @server_only_leaf_syms[curr.name]
              check_server_only_const_ref(node) if hit || @namespace_so_hit
            elsif curr.nil?
              check_server_only_const_ref(node) if hit || @namespace_so_hit
            else
              node.parent.accept(self)
            end
          else
            node.parent.accept(self) unless static_constant_path?(node)
          end
        end

        def visit_constant_read_node(node)
          return unless @need_so
          return unless @namespace_so_hit || @server_only_leaf_syms[node.name]

          check_server_only_const_ref(node)
        end

        private

        def static_constant_path?(node)
          curr = node.parent
          while curr
            return true if curr.is_a?(Prism::ConstantReadNode)
            return false unless curr.is_a?(Prism::ConstantPathNode)

            curr = curr.parent
          end
          true
        end

        def walk_namespace(node)
          unless @track_namespace
            node.body&.accept(self)
            return
          end

          outer = @namespace
          outer_so_hit = @namespace_so_hit
          name = defined_name(node, outer)
          if name
            @namespace = name.split("::")
            @namespace_so_hit = @need_so ? (outer_so_hit || matching_server_only_constant(name)) : nil
          end
          node.body&.accept(self)
          @namespace = outer
          @namespace_so_hit = outer_so_hit
        end

        # true or false when the condition is `InstantRecord.browser?` or its
        # negation, nil for any other condition.
        def browser_predicate(node)
          case node
          when Prism::ParenthesesNode
            browser_predicate(only_statement(node))
          when Prism::CallNode
            return unless node.arguments.nil? && node.block.nil?

            case node.name
            when :browser?
              recv = AstLowerer.constant_name(node.receiver)
              true if recv == "InstantRecord" || recv == "::InstantRecord"
            when :!
              inner = browser_predicate(node.receiver)
              inner.nil? ? nil : !inner
            end
          end
        end

        def only_statement(node)
          statements = body_statements(node)
          statements.first if statements.length == 1
        end

        def body_statements(node)
          body = node.body
          body = body.statements if body.is_a?(Prism::BeginNode)
          body.is_a?(Prism::StatementsNode) ? body.body : []
        end

        # What the block gives for the innermost full name that a constant
        # written as `name` can have here.
        def lookup(name)
          return yield(name.delete_prefix("::")) if name.start_with?("::")

          @namespace.length.downto(1) do |depth|
            found = yield("#{@namespace.first(depth).join('::')}::#{name}")
            return found if found
          end
          yield(name)
        end

        def add_diagnostic(rule:, node:, message:)
          loc = node.location
          @diagnostics << Diagnostic.new(
            rule: rule,
            file: @rel,
            line: loc.start_line,
            column: loc.start_column + 1,
            message: message
          )
        end
      end
      private_constant :LintVisitor
    end
  end
end
