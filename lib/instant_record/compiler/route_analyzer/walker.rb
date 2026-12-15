# frozen_string_literal: true

module InstantRecord
  class Compiler
    class RouteAnalyzer
      private

      def walk_statements(stmts)
        stmts.each { |stmt| walk_node(stmt) }
      end

      def walk_block(node)
        walk_statements(statements_of(node.block.body)) if literal_block?(node)
      end

      def walk_node(node)
        case node
        when Prism::IfNode
          return unless ast_has_local_first?(node)

          walk_statements(statements_of(node.statements))
          walk_node(node.subsequent) if node.subsequent
          return
        when Prism::UnlessNode
          return unless ast_has_local_first?(node)

          walk_statements(statements_of(node.statements))
          walk_node(node.else_clause) if node.else_clause
          return
        when Prism::ElseNode
          return unless ast_has_local_first?(node)

          walk_statements(statements_of(node.statements))
          return
        end
        return unless node.is_a?(Prism::CallNode) && node.receiver.nil?

        # mount is left out: a server-side engine (e.g. InstantRecord::Engine) is not a local controller.
        case node.name
        when :local_first then walk_local_first(node)
        when :draw then walk_draw(node)
        when :namespace then walk_namespace(node)
        when :scope then walk_scope(node)
        when :resources then walk_resources(node, singular: false)
        when :resource then walk_resources(node, singular: true)
        when :member then walk_resource_scope(node, @resource_member_prefix)
        when :collection then walk_resource_scope(node, @resource_collection_prefix)
        when :constraints, :defaults then walk_block(node)
        when :root then record_root(node)
        when :get then record_http_verb(node, "GET")
        when :post then record_http_verb(node, "POST")
        when :put then record_http_verb(node, "PUT")
        when :patch then record_http_verb(node, "PATCH")
        when :delete then record_http_verb(node, "DELETE")
        when :match then record_http_verb(node, nil)
        end
      end

      def ast_has_local_first?(node)
        return false unless node
        return true if node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name == :local_first

        node.child_nodes.any? { |child| ast_has_local_first?(child) }
      end

      def walk_local_first(node)
        @has_local_first = true
        first_pos, opts = extract_first_and_opts(node)
        declared_name = first_pos ? first_pos.to_s : nil
        @declared_islands << declared_name if declared_name

        active = active_island?(declared_name)
        if active && !opts.empty?
          @overrides = Manifest.merge_overrides(@overrides, Manifest.normalize_overrides(opts))
        end

        return unless literal_block?(node)

        prev_in_local_first = @in_local_first
        prev_island_name = @island_name
        @in_local_first = active
        @island_name = declared_name || prev_island_name
        begin
          walk_statements(statements_of(node.block.body))
        ensure
          @in_local_first = prev_in_local_first
          @island_name = prev_island_name
        end
      end

      def declared_island(node)
        args = node.arguments&.arguments
        return nil unless args

        args.each do |arg|
          next if arg.is_a?(Prism::KeywordHashNode) || arg.is_a?(Prism::HashNode)

          val = literal_value(arg)
          return val ? val.to_s : nil
        end
        nil
      end

      def active_island?(declared_name)
        @island.nil? || declared_name == @island
      end

      def walk_draw(node)
        with_drawn_file(node) { |statements, _source| walk_statements(statements) }
      end

      def with_drawn_file(node)
        name = first_name(node)
        return unless name

        sub_path = resolve_draw_path!(name)
        statements, source = drawn_file(sub_path)
        @active_draws[sub_path] = true
        begin
          yield statements, source
        ensure
          @active_draws.delete(sub_path)
        end
      end

      def resolve_draw_path!(name)
        sub_path = @resolved_draw_paths[name]
        unless sub_path
          sub_path = File.expand_path("#{name}.rb", @routes_dir)
          unless sub_path.start_with?(@routes_dir_prefix)
            raise BuildError, "Invalid route draw name #{name.inspect}: escapes config/routes/"
          end
          unless File.file?(sub_path)
            raise BuildError, "Route file config/routes/#{name}.rb referenced by draw(:#{name}) does not exist"
          end
          @resolved_draw_paths[name] = sub_path
        end

        raise BuildError, "Cyclic route draw detected for config/routes/#{name}.rb" if @active_draws[sub_path]

        sub_path
      end

      def drawn_file(sub_path)
        @drawn_files[sub_path] ||= begin
          source = File.read(sub_path)
          [parse_ruby!(source, sub_path), source]
        end
      end

      def walk_namespace(node)
        return unless literal_block?(node)

        first_pos, opts = extract_first_and_opts(node)
        name = first_pos&.to_s
        return unless name

        walk_scoped_block(node, opts, path: opts.fetch(:path, name), mod: opts.fetch(:module, name))
      end

      def walk_scope(node)
        return unless literal_block?(node)

        first_pos, opts = extract_first_and_opts(node)
        walk_scoped_block(node, opts, path: opts.fetch(:path, first_pos), mod: opts[:module])
      end

      def walk_scoped_block(node, opts, path:, mod:)
        base_path = current_path_prefix
        module_prefix = join_module(@module_prefix, mod)
        opt_ctrl = opts[:controller]
        path_prefix = join_path(base_path, path)
        controller = opt_ctrl ? qualify_controller(opt_ctrl.to_s, module_prefix) : @controller
        walk_block_within(node, path_prefix, module_prefix, controller)
      end

      def walk_resource_scope(node, prefix)
        return unless literal_block?(node)

        walk_block_within(node, prefix || current_path_prefix, @module_prefix, @resource_controller || @controller)
      end

      def walk_block_within(node, path_prefix, module_prefix, controller, nested_base = nil, nested_name = nil, nested_param = nil)
        prev_path = @path_prefix
        prev_nested_base = @nested_base
        prev_nested_name = @nested_name
        prev_nested_param = @nested_param
        prev_mod = @module_prefix
        prev_ctrl = @controller
        @path_prefix = path_prefix
        @nested_base = nested_base
        @nested_name = nested_name
        @nested_param = nested_param
        @module_prefix = module_prefix
        @controller = controller
        begin
          walk_statements(statements_of(node.block.body))
        ensure
          @path_prefix = prev_path
          @nested_base = prev_nested_base
          @nested_name = prev_nested_name
          @nested_param = prev_nested_param
          @module_prefix = prev_mod
          @controller = prev_ctrl
        end
      end
    end
  end
end
