require "prism"

module InstantRecord
  class Compiler
    # Prism::Visitor with leaf no-ops and direct container dispatch, which avoid
    # the per-node cost of `each_child_node`. It visits every child except
    # parameters that are neither optional nor keywords.
    class FastVisitor < Prism::Visitor
      def visit_string_node(_); end

      %i[
        symbol integer float rational true false nil self regular_expression
        local_variable_read instance_variable_read class_variable_read global_variable_read constant_read
        back_reference_read numbered_reference_read source_file source_line source_encoding
        local_variable_target instance_variable_target constant_target
        required_parameter required_keyword_parameter
      ].each { |leaf| alias_method :"visit_#{leaf}_node", :visit_string_node }

      def visit_statements_node(node)
        node.body.each { |child| child.accept(self) }
      end

      def visit_arguments_node(node)
        node.arguments.each { |child| child.accept(self) }
      end

      def visit_array_node(node)
        node.elements.each { |child| child.accept(self) }
      end
      alias visit_hash_node visit_array_node
      alias visit_keyword_hash_node visit_array_node

      def visit_assoc_node(node)
        node.key.accept(self)
        node.value.accept(self)
      end

      def visit_local_variable_write_node(node)
        node.value.accept(self)
      end
      alias visit_instance_variable_write_node visit_local_variable_write_node
      alias visit_constant_write_node visit_local_variable_write_node
      alias visit_optional_parameter_node visit_local_variable_write_node
      alias visit_optional_keyword_parameter_node visit_local_variable_write_node

      def visit_constant_path_node(node)
        node.parent&.accept(self)
      end

      def visit_interpolated_string_node(node)
        node.parts.each { |child| child.accept(self) }
      end

      def visit_else_node(node)
        node.statements&.accept(self)
      end
      alias visit_ensure_node visit_else_node
      alias visit_embedded_statements_node visit_else_node
      alias visit_program_node visit_else_node

      def visit_parentheses_node(node)
        node.body&.accept(self)
      end

      def visit_return_node(node)
        node.arguments&.accept(self)
      end

      def visit_and_node(node)
        node.left.accept(self)
        node.right.accept(self)
      end
      alias visit_or_node visit_and_node

      def visit_begin_node(node)
        node.statements&.accept(self)
        node.rescue_clause&.accept(self)
        node.else_clause&.accept(self)
        node.ensure_clause&.accept(self)
      end

      def visit_rescue_node(node)
        node.exceptions.each { |child| child.accept(self) }
        node.reference&.accept(self)
        node.statements&.accept(self)
        node.subsequent&.accept(self)
      end

      def visit_block_node(node)
        node.parameters&.accept(self)
        node.body&.accept(self)
      end

      def visit_block_parameters_node(node)
        node.parameters&.accept(self)
      end

      def visit_parameters_node(node)
        node.optionals.each { |child| child.accept(self) }
        node.keywords.each { |child| child.accept(self) }
      end

      def visit_def_node(node)
        node.receiver&.accept(self)
        node.parameters&.accept(self)
        node.body&.accept(self)
      end

      def visit_class_node(node)
        node.constant_path.accept(self)
        node.superclass&.accept(self)
        node.body&.accept(self)
      end

      def visit_module_node(node)
        node.constant_path.accept(self)
        node.body&.accept(self)
      end

      def visit_call_node(node)
        node.receiver&.accept(self)
        node.arguments&.accept(self)
        node.block&.accept(self)
      end

      def visit_if_node(node)
        node.predicate.accept(self)
        node.statements&.accept(self)
        node.subsequent&.accept(self)
      end

      def visit_unless_node(node)
        node.predicate.accept(self)
        node.statements&.accept(self)
        node.else_clause&.accept(self)
      end
    end
  end
end
