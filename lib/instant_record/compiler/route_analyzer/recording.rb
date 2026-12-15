# frozen_string_literal: true

module InstantRecord
  class Compiler
    class RouteAnalyzer
      private

      def walk_resources(node, singular:)
        args = node.arguments&.arguments
        return unless args && !args.empty?

        first_pos = nil
        has_pos = false
        extra_pos = nil
        opts = nil

        args.each do |arg|
          if arg.is_a?(Prism::KeywordHashNode) || arg.is_a?(Prism::HashNode)
            opts = extract_hash_options(arg, opts)
          elsif !has_pos
            first_pos = arg
            has_pos = true
          else
            (extra_pos ||= []) << arg
          end
        end
        return unless has_pos

        opts ||= EMPTY_HASH
        only = opts[:only]
        except = opts[:except]
        if only.nil? && except.nil?
          routes_table = singular ? SINGULAR_RESOURCE_ROUTES : RESOURCE_ROUTES
          actions = nil
        else
          actions = filter_actions(singular ? SINGULAR_ACTIONS : PLURAL_ACTIONS, only: only, except: except)
          routes_table = RESOURCE_ROUTES
        end

        opt_module = opts[:module]
        module_prefix = opt_module ? join_module(@module_prefix, opt_module) : @module_prefix
        has_block = literal_block?(node)

        process_resource(first_pos, opts, routes_table, actions, module_prefix, singular, has_block, node)
        return unless extra_pos

        extra_pos.each do |pos_node|
          process_resource(pos_node, opts, routes_table, actions, module_prefix, singular, has_block, node)
        end
      end

      def process_resource(pos_node, opts, routes_table, actions, module_prefix, singular, has_block, node)
        name = literal_string(pos_node)
        path_opt = opts.key?(:path) ? opts[:path] : name
        base = join_path(current_path_prefix, path_opt)
        opt_ctrl = opts[:controller]
        controller = opt_ctrl ? opt_ctrl.to_s : (singular ? pluralize_cached(name) : name)
        controller = qualify_controller(controller, module_prefix)

        param = opts[:param] || "id"
        member = singular ? base : "#{base}/:#{param}"

        unless (actions && actions.empty?) || controller.start_with?("rails/")
          record_resource_routes(base, member, controller, routes_table, actions, singular)
        end

        return unless has_block

        prev_member = @resource_member_prefix
        prev_collection = @resource_collection_prefix
        prev_res_ctrl = @resource_controller
        @resource_member_prefix = member
        @resource_collection_prefix = base
        @resource_controller = controller
        begin
          if singular
            walk_block_within(node, base, module_prefix, controller)
          else
            # Defer singularize(name) until a nested statement actually reads current_path_prefix.
            walk_block_within(node, nil, module_prefix, controller, base, name, param)
          end
        ensure
          @resource_member_prefix = prev_member
          @resource_collection_prefix = prev_collection
          @resource_controller = prev_res_ctrl
        end
      end

      def record_resource_routes(base, member, controller, routes_table, actions, singular)
        norm_base = Manifest.normalize_route_path(base).freeze
        norm_member = singular ? norm_base : Manifest.normalize_route_path(member).freeze
        target_list = @in_local_first ? @local_routes : @server_routes
        island = @in_local_first ? @island_name : nil

        routes_table.each do |action, verb, on, suffix|
          next if actions && !actions.include?(action)

          prefix_path = on == :member ? norm_member : norm_base
          route_path =
            if suffix.empty?
              prefix_path
            elsif prefix_path == "/"
              suffix
            else
              "#{prefix_path}#{suffix}".freeze
            end

          if island
            target_list << {
              "method" => verb,
              "path" => route_path,
              "controller" => controller,
              "action" => action,
              "island" => island
            }
          else
            target_list << {
              "method" => verb,
              "path" => route_path,
              "controller" => controller,
              "action" => action
            }
          end
        end
      end

      def record_root(node)
        first_pos, opts = extract_first_and_opts(node)
        target = (opts[:to] || first_pos)&.to_s
        return unless target

        controller, action = split_target(target)
        prefix = current_path_prefix
        path = prefix.empty? ? "/" : prefix
        record_route("GET", path, controller, action)
      end

      def record_http_verb(node, verbs)
        args = node.arguments&.arguments
        return unless args && !args.empty?

        first_pos = nil
        has_pos = false
        opts = nil
        map_path = nil
        map_target = nil

        args.each do |arg|
          if arg.is_a?(Prism::KeywordHashNode) || arg.is_a?(Prism::HashNode)
            arg.elements.each do |elem|
              next unless elem.is_a?(Prism::AssocNode)

              key_node = elem.key
              if key_node.is_a?(Prism::SymbolNode)
                key = key_node.unescaped.to_sym
                val = literal_value(elem.value)
                if map_path.nil? && !ROUTE_OPTION_KEYS_SET[key] && val.is_a?(String) && val.include?("#")
                  map_path = key.to_s
                  map_target = val
                else
                  (opts ||= {})[key] = val
                end
              elsif key_node.is_a?(Prism::StringNode)
                key = key_node.unescaped
                val = literal_value(elem.value)
                if map_path.nil? && val.is_a?(String) && val.include?("#")
                  map_path = key
                  map_target = val
                else
                  (opts ||= {})[key.to_sym] = val
                end
              end
            end
          elsif !has_pos
            first_pos = arg
            has_pos = true
          end
        end

        opts ||= EMPTY_HASH
        if map_path
          raw_path = map_path
          raw_target = map_target
        else
          raw_path = has_pos ? literal_optional_string(first_pos) : nil
          return unless raw_path

          to_opt = opts[:to]
          raw_target = to_opt&.to_s
        end

        if verbs.nil?
          via = opts[:via]
          verbs =
            case via
            when Array then via.map { |v| v.to_s.upcase }
            when Symbol, String
              via.to_s == "all" ? ALL_HTTP_VERBS : [via.to_s.upcase]
            else
              DEFAULT_MATCH_VERBS
            end
        end

        on = opts[:on]
        if on == :member || on == "member"
          on_path_prefix = @resource_member_prefix || current_path_prefix
          on_controller = @resource_controller || @controller
        elsif on == :collection || on == "collection"
          on_path_prefix = @resource_collection_prefix || current_path_prefix
          on_controller = @resource_controller || @controller
        else
          on_path_prefix = current_path_prefix
          on_controller = @controller
        end

        path = join_path(on_path_prefix, raw_path)
        controller, action =
          raw_target ? split_target(raw_target) : infer_endpoint(raw_path, opts, on_controller)

        if verbs.is_a?(String)
          record_route(verbs, path, controller, action)
        else
          verbs.each { |verb| record_route(verb, path, controller, action) }
        end
      end

      def infer_endpoint(raw_path, opts, on_controller)
        # Dynamic `to:` (e.g. redirect("/new") or Rack app): keep the route path without guessing a controller.
        return [nil, nil] if opts.key?(:to)

        opt_ctrl = opts[:controller]
        opt_act = opts[:action]
        if opt_ctrl || opt_act
          controller = opt_ctrl ? qualify_controller(opt_ctrl.to_s, @module_prefix) : on_controller
          [controller, (opt_act || raw_path.split("/").last).to_s]
        elsif on_controller
          act = raw_path.getbyte(0) == 47 ? raw_path.delete_prefix("/") : raw_path
          act = act.tr("-", "_") if act.include?("-")
          [on_controller, act]
        elsif raw_path.include?("/")
          trimmed = raw_path.getbyte(0) == 47 ? raw_path.delete_prefix("/") : raw_path
          *parts, action = trimmed.split("/")
          [qualify_controller(parts.join("/"), @module_prefix), action]
        else
          [nil, nil]
        end
      end

      def record_route(method_name, path, controller, action)
        # Skip Rails internal framework endpoints (e.g. rails/health, rails/pwa).
        return if controller&.start_with?("rails/")

        norm_path = Manifest.normalize_route_path(path).freeze
        if @in_local_first
          entry =
            if @island_name
              {
                "method" => method_name,
                "path" => norm_path,
                "controller" => controller,
                "action" => action,
                "island" => @island_name
              }
            else
              {
                "method" => method_name,
                "path" => norm_path,
                "controller" => controller,
                "action" => action
              }
            end
          @local_routes << entry
        else
          @server_routes << {
            "method" => method_name,
            "path" => norm_path,
            "controller" => controller,
            "action" => action
          }
        end
      end
    end
  end
end
