module InstantRecord
  class Compiler
    class ReachabilityTracer
      # Extracts constant references, associations, renders, sync macros, and
      # dynamic patterns from a single Ruby AST while ignoring `server_only`.
      class FileVisitor < FastVisitor
        DYNAMIC = Object.new.freeze

        attr_reader :constants, :associations, :renders, :layouts, :helper_decls,
                    :bare_calls, :includes, :superclass, :table_name, :abstract_class,
                    :syncable, :sync_window, :unread_sync_window, :sync_scope_column, :sync_scope_policy,
                    :sync_file, :dynamic_warnings

        # +helper_method_names+ are the bare calls worth noting; without it none are.
        def initialize(rel_path:, is_view: false, is_helper: false, collect_edges: true,
                       helper_method_names: nil, collect_model_info: true, known_const_leaves: nil)
          super()
          @rel_path = rel_path
          @in_template = is_view || is_helper
          @collect_edges = collect_edges
          @helper_method_names = helper_method_names
          @collect_model_info = collect_model_info
          @known_const_leaves = known_const_leaves
          @namespace = []
          @constants = []
          @associations = []
          @renders = []
          @layouts = []
          @helper_decls = []
          @bare_calls = Set.new
          @includes = []
          @superclass = nil
          @table_name = nil
          @abstract_class = false
          @syncable = false
          @sync_window = nil
          @unread_sync_window = nil
          @constant_values = {}
          @in_method = false
          @sync_scope_column = nil
          @sync_scope_policy = false
          @sync_file = false
          @dynamic_warnings = []
        end

        def visit_module_node(node)
          outer = enter_namespace(node.constant_path)
          node.constant_path.accept(self)
          node.body&.accept(self)
          @namespace = outer
        end

        def visit_class_node(node)
          if (superclass = constant_segments(node.superclass))
            @superclass ||= superclass.join("::")
            record_constant(superclass, node.superclass)
          end
          outer = enter_namespace(node.constant_path)
          node.body&.accept(self)
          @namespace = outer
        end

        def visit_def_node(node)
          outer, @in_method = @in_method, true
          super
          @in_method = outer
        end

        def visit_constant_write_node(node)
          record_constant_value(node) if @collect_model_info
          super
        end

        def visit_constant_path_node(node)
          if (segments = constant_segments(node))
            record_constant(segments, node)
          else
            node = node.parent while node.is_a?(Prism::ConstantPathNode)
            node.accept(self)
          end
        end

        def visit_constant_read_node(node)
          return if @known_const_leaves && !@known_const_leaves.key?(node.name)

          record_constant([node.name.to_s], node)
        end

        def visit_call_node(node)
          receiver = node.receiver
          name = node.name

          if receiver.nil?
            # Strictly skip server_only blocks (only note syncable_to / writable_by policy presence).
            if name == :server_only && node.block
              @sync_scope_policy = true if @collect_model_info && block_calls_policy?(node.block)
              return
            end

            @bare_calls << name if @helper_method_names&.key?(name)
            inspect_bare_call(node, name)
          else
            inspect_model_setting(node, name) if @collect_model_info && receiver.is_a?(Prism::SelfNode)

            case name
            when :constantize, :safe_constantize, :const_get then record_dynamic_constant(name, node)
            end
          end

          receiver&.accept(self)
          node.arguments&.accept(self)
          node.block&.accept(self)
        end

        private

        # Returns the namespace to go back to.
        def enter_namespace(constant_path)
          outer = @namespace
          if (@collect_edges || @collect_model_info) && (names = constant_segments(constant_path))
            @namespace = outer + names
          end
          outer
        end

        def record_constant(segments, node)
          return unless @collect_edges

          root = node
          root = root.parent while root.is_a?(Prism::ConstantPathNode)
          @constants << { segments: segments, top_level: root.nil?, namespace: @namespace, line: node.location.start_line }
        end

        def block_calls_policy?(block_node)
          visitor = PolicyCallVisitor.new
          block_node.accept(visitor)
          visitor.found
        end

        def inspect_model_setting(node, name)
          case name
          when :table_name=
            first = first_argument(node)
            @table_name = first.unescaped if first.is_a?(Prism::StringNode)
          when :abstract_class=
            @abstract_class = true if first_argument(node).is_a?(Prism::TrueNode)
          end
        end

        def inspect_bare_call(node, name)
          case name
          when :include, :extend, :prepend, :sync_window, :sync_scope, :syncable_to, :writable_by, :sync_file
            inspect_model_macro(node, name) if @collect_model_info
          when :belongs_to, :has_many, :has_one, :has_and_belongs_to_many
            extract_association(node) if @collect_edges
          when :render
            extract_render(node)
          when :layout
            target = literal_name(first_argument(node))
            @layouts << { target: target, line: node.location.start_line } if target
          when :helper
            extract_helper(node) if @collect_edges
          when :const_get
            record_dynamic_constant(name, node)
          end
        end

        def inspect_model_macro(node, name)
          case name
          when :include, :extend, :prepend
            node.arguments&.arguments&.each do |arg|
              full = constant_segments(arg)&.join("::")
              next unless full

              @includes << full
              @syncable = true if full == "InstantRecord::Syncable" || full == "Syncable"
            end
          when :sync_window
            extract_sync_window(node)
          when :sync_scope
            @sync_scope_column = literal_name(first_argument(node)) || @sync_scope_column
          when :syncable_to, :writable_by
            @sync_scope_policy = true
          when :sync_file
            @sync_file = true
          end
        end

        # A limit or a column that is no literal, and no constant this file sets to
        # one, is only known to the loaded app. The call is kept as it is written,
        # for whoever builds without asking that app (AppStage.stage).
        def extract_sync_window(node)
          return if @in_method || node.arguments.nil?

          opts = extract_keyword_hash(node) { |value| constant_value(value) }
          limit, partition_by = opts.values_at(:limit, :partition_by)
          if limit.is_a?(Integer) && limit.positive? && partition_by != DYNAMIC
            column = partition_by.to_s if partition_by
            @sync_window = { "limit" => limit, "partition_by" => (column unless column.to_s.empty?) }
            @unread_sync_window = nil
          else
            @sync_window = nil
            @unread_sync_window = { "file" => @rel_path, "line" => node.location.start_line, "source" => node.slice.split.join(" ") }
          end
        end

        # A constant set twice in one file may be either.
        def record_constant_value(node)
          name = [*@namespace, node.name].join("::")
          @constant_values[name] = @constant_values.key?(name) ? DYNAMIC : constant_value(node.value)
        end

        # A literal, or the literal that this file sets the constant written there to.
        def constant_value(node)
          return literal(node) unless (segments = constant_segments(node))

          root = node
          root = root.parent while root.is_a?(Prism::ConstantPathNode)
          (root ? @namespace.length : 0).downto(0) do |depth|
            name = [*@namespace.first(depth), *segments].join("::")
            return @constant_values[name] if @constant_values.key?(name)
          end
          DYNAMIC
        end

        def extract_association(node)
          name = literal_name(first_argument(node))
          return unless name

          opts = extract_keyword_hash(node)
          return if opts[:polymorphic] == true

          through = opts.key?(:through)
          source = through && opts[:source]
          target =
            if opts[:class_name].is_a?(String) && !opts[:class_name].empty?
              opts[:class_name]
            else
              ActiveSupport::Inflector.classify(source.is_a?(String) || source.is_a?(Symbol) ? source.to_s : name)
            end

          @associations << {
            name: name,
            class_name: target.delete_prefix("::"),
            namespace: @namespace,
            through: through,
            line: node.location.start_line
          }
        end

        def extract_render(node)
          first = first_argument(node)
          return unless first

          # Read every option before anything is recorded: this raises on a key that is not valid text.
          opts = extract_keyword_hash(node)
          return if !opts.empty? && NON_TEMPLATE_RENDER_KEYS.any? { |key| opts.key?(key) }

          line = node.location.start_line
          if opts.key?(:partial)
            record_render(:partial, opts[:partial], line) ||
              record_dynamic_warning("render", line, "Dynamic partial render; declare targets in include: { partials: [...] }.")
          elsif opts.key?(:template)
            record_render(:template, opts[:template], line) ||
              record_dynamic_warning("render", line, "Dynamic template render; declare targets in include: { views: [...] }.")
          elsif opts.key?(:action)
            record_render(:template, opts[:action], line)
          elsif !hash_node?(first)
            record_render(@in_template ? :partial : :template, literal_name(first), line) ||
              record_dynamic_warning("render", line,
                "Dynamic render expression; declare targets in include: { partials: [...] } or include: { views: [...] }.")
          end

          # Independently handle `layout:` option (e.g. `render partial: "row", layout: "card"`).
          layout = opts[:layout]
          if @in_template || opts.key?(:partial)
            record_render(:partial, layout, line)
          elsif layout.is_a?(String) || layout.is_a?(Symbol)
            @layouts << { target: layout.to_s, line: line }
          end
        end

        def record_render(kind, target, line)
          return false unless target.is_a?(String) || target.is_a?(Symbol)

          @renders << { kind: kind, target: target.to_s, line: line }
          true
        end

        def hash_node?(node)
          node.is_a?(Prism::KeywordHashNode) || node.is_a?(Prism::HashNode)
        end

        def extract_helper(node)
          line = node.location.start_line
          node.arguments&.arguments&.each do |arg|
            if (name = literal_name(arg))
              @helper_decls << { kind: :name, value: name, line: line }
            elsif (segments = constant_segments(arg))
              @helper_decls << { kind: :const, value: segments.join("::"), line: line }
            end
          end
        end

        def record_dynamic_constant(name, node)
          record_dynamic_warning(name.to_s, node.location.start_line,
            "Dynamic constant lookup via #{name}; declare referenced classes in include: { models: [...] } if needed.")
        end

        def record_dynamic_warning(kind, line, message)
          @dynamic_warnings << {
            "level" => "warning",
            "kind" => kind,
            "file" => @rel_path,
            "line" => line,
            "message" => message
          }
        end

        def extract_keyword_hash(call)
          opts = {}
          call.arguments&.arguments&.each do |arg|
            next unless hash_node?(arg)

            arg.elements.each do |assoc|
              next unless assoc.is_a?(Prism::AssocNode)

              key = literal(assoc.key)
              next unless key.is_a?(Symbol) || key.is_a?(String)

              opts[key.to_sym] = block_given? ? yield(assoc.value) : literal(assoc.value)
            end
          end
          opts
        end

        def literal(node)
          case node
          when Prism::SymbolNode then node.unescaped.to_sym
          when Prism::StringNode then node.unescaped
          when Prism::IntegerNode, Prism::FloatNode then node.value
          when Prism::TrueNode then true
          when Prism::FalseNode, Prism::NilNode then false
          else DYNAMIC
          end
        end
      end
    end
  end
end
