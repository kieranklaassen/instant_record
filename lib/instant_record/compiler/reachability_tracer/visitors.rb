module InstantRecord
  class Compiler
    class ReachabilityTracer
      class FastVisitor < Compiler::FastVisitor
        private

        def first_argument(call)
          call.arguments&.arguments&.first
        end

        # The text of a string or symbol node. Unlike FileVisitor#literal, keeps the source's
        # encoding: an ASCII Symbol drops it, and messages quote the name by it.
        def literal_name(node)
          node.unescaped if node.is_a?(Prism::StringNode) || node.is_a?(Prism::SymbolNode)
        end

        # The names in a constant path, or nil when it starts from something that is not a constant.
        def constant_segments(node)
          segments = []
          while node.is_a?(Prism::ConstantPathNode)
            segments << node.name.to_s
            return segments.reverse! unless (node = node.parent)
          end
          segments.push(node.name.to_s).reverse! if node.is_a?(Prism::ConstantReadNode)
        end
      end

      # A visitor that looks for one thing and goes no further once it is found.
      class FindingVisitor < FastVisitor
        attr_reader :found

        def visit_statements_node(node)
          node.body.each do |child|
            child.accept(self)
            break if @found
          end
        end
      end

      # Finds a bare `syncable_to` or `writable_by` policy call in a `server_only` block.
      class PolicyCallVisitor < FindingVisitor
        def visit_call_node(node)
          @found ||= node.receiver.nil? && (node.name == :syncable_to || node.name == :writable_by)
          super unless @found
        end
      end

      # Finds the first constant superclass outside `server_only` blocks, for
      # unstaged STI checks.
      class SuperclassVisitor < FindingVisitor
        alias superclass found

        def visit_class_node(node)
          @found ||= constant_segments(node.superclass)&.join("::")
          node.body&.accept(self) unless @found
        end

        def visit_call_node(node)
          return if @found || (node.receiver.nil? && node.name == :server_only && node.block)

          super
        end
      end

      # Finds a DDL call or `execute` SQL string that touches a reachable table.
      class MigrationTableVisitor < FindingVisitor
        alias matched found

        def initialize(target_tables)
          super()
          @target_tables = target_tables
        end

        def visit_call_node(node)
          @found ||= node.receiver.nil? && touches_table?(node)
          super unless @found
        end

        private

        def touches_table?(node)
          if DDL_TABLE_CALLS.include?(node.name)
            names = node.arguments&.arguments&.first(node.name == :rename_table ? 2 : 1)
            names&.any? { |name| @target_tables.include?(literal_name(name)) }
          elsif node.name == :execute
            sql = first_argument(node)
            sql.is_a?(Prism::StringNode) && sql.unescaped.scan(SQL_TABLE_RE).any? { |name,| @target_tables.include?(name) }
          end
        end
      end

      # Turns ERB into a method body with the code, line numbers and trimming the
      # template handler gives it, and only newlines for text. What does not parse
      # this way is left to the handler itself, for its exact error messages.
      class ErbSkeleton < ::Erubi::Engine
        # Offsets into a binary string cost nothing, whatever the text.
        def self.ruby(source)
          new(source.b).src.dup.force_encoding(Encoding::UTF_8)
        end

        def initialize(input)
          @pending_newlines = 0
          super(input, preamble: "def _instant_record_template\n", postamble: "\nend\n")
        end

        private

        def add_text(text)
          if text == "\n"
            @pending_newlines += 1
          elsif !text.empty?
            add_newlines(text.count("\n"))
          end
        end

        def add_code(code)
          flush_newlines
          super
        end

        def add_expression(_indicator, code)
          flush_newlines
          src << (ActionView::Template::Handlers::ERB::Erubi::BLOCK_EXPR.match?(code) ? " @_= #{code};" : " @_=(#{code});")
        end

        def add_postamble(postamble)
          flush_newlines
          super
        end

        def flush_newlines
          add_newlines(0) if @pending_newlines > 0
        end

        def add_newlines(count)
          count += @pending_newlines
          @pending_newlines = 0
          src << (count == 0 ? " '';" : " '#{"\n" * count}';")
        end
      end
    end
  end
end
