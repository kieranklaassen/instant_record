module InstantRecord
  class Compiler
    class StaticLinter
      # Shared helper methods mixed into AST visitors.
      module AstHelpers
        def server_only_call?(node)
          node.name == :server_only &&
            (node.receiver.nil? || node.receiver.is_a?(Prism::SelfNode)) &&
            node.arguments.nil? &&
            node.block.is_a?(Prism::BlockNode)
        end

        # The innermost full constant name for a definition node.
        def defined_name(node, namespace)
          case node
          when Prism::ClassNode, Prism::ModuleNode
            name = AstLowerer.constant_name(node.constant_path)
          when Prism::ConstantWriteNode, Prism::ConstantOrWriteNode, Prism::ConstantAndWriteNode, Prism::ConstantOperatorWriteNode
            name = node.name.to_s
          when Prism::ConstantPathWriteNode, Prism::ConstantPathOrWriteNode, Prism::ConstantPathAndWriteNode, Prism::ConstantPathOperatorWriteNode
            name = AstLowerer.constant_name(node.target)
          end
          return unless name

          if name.start_with?("::")
            name.delete_prefix("::")
          elsif namespace.empty?
            name
          else
            "#{namespace.join('::')}::#{name}"
          end
        end
      end
      private_constant :AstHelpers

      class FastVisitor < Compiler::FastVisitor
        include AstHelpers
      end
      private_constant :FastVisitor

      # Shared constant-definition scanner. Subclasses set @namespace and record.
      class DefVisitor < FastVisitor
        def visit_class_node(node)
          name = defined_name(node, @namespace)
          record(name, node) if name
          outer = @namespace
          @namespace = name.split("::") if name
          node.body&.accept(self)
          @namespace = outer
        end
        alias visit_module_node visit_class_node

        def visit_constant_write_node(node)
          name = defined_name(node, @namespace)
          record(name, node) if name
          visit_child_nodes(node)
        end
        alias visit_constant_or_write_node visit_constant_write_node
        alias visit_constant_and_write_node visit_constant_write_node
        alias visit_constant_operator_write_node visit_constant_write_node
        alias visit_constant_path_write_node visit_constant_write_node
        alias visit_constant_path_or_write_node visit_constant_write_node
        alias visit_constant_path_and_write_node visit_constant_write_node
        alias visit_constant_path_operator_write_node visit_constant_write_node
      end
      private_constant :DefVisitor

      # Collects constant definitions inside `server_only` blocks.
      class ServerOnlyDefVisitor < DefVisitor
        def initialize(defs)
          @defs = defs
        end

        def scan(rel, root)
          @rel = rel
          @namespace = []
          @in_server_only = false
          root.accept(self)
        end

        def visit_call_node(node)
          if server_only_call?(node)
            outer = @in_server_only
            @in_server_only = true
            node.block.body&.accept(self)
            @in_server_only = outer
            return
          end

          node.receiver&.accept(self)
          node.arguments&.accept(self)
          node.block&.accept(self)
        end

        private

        def record(name, node)
          @defs[name] ||= "#{@rel}:#{node.location.start_line}" if @in_server_only
        end
      end
      private_constant :ServerOnlyDefVisitor

      # Collects client-side definitions of the target constants.
      class ClientDefVisitor < DefVisitor
        def initialize(defs, target_set)
          @defs = defs
          @target_set = target_set
        end

        def scan(root)
          @namespace = []
          root.accept(self)
        end

        def visit_call_node(node)
          return if server_only_call?(node)

          node.receiver&.accept(self)
          node.arguments&.accept(self)
          node.block&.accept(self)
        end

        private

        def record(name, _node)
          @defs.add(name) if @target_set.include?(name)
        end
      end
      private_constant :ClientDefVisitor

      private

      def collect_server_only_defs(entries)
        defs = {}
        visitor = ServerOnlyDefVisitor.new(defs)

        entries.each do |entry|
          next unless may_define_server_only_const?(entry)

          parsed = entry.parsed
          next unless parsed.success?

          visitor.scan(entry.rel, parsed.value)
        end

        defs
      end

      def collect_client_defs(entries, names)
        defs = Set.new
        return defs if names.empty?

        remaining = Set.new(names)
        visitor = ClientDefVisitor.new(defs, remaining)
        filter = NameFilter.new(remaining)

        entries.each do |entry|
          next unless may_define_any_const?(entry, filter)

          parsed = entry.parsed
          next unless parsed.success?

          visitor.scan(parsed.value)
          next unless remaining.intersect?(defs)

          remaining.subtract(defs)
          break if remaining.empty?

          filter = NameFilter.new(remaining)
        end

        defs
      end
    end
  end
end
