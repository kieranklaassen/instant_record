# frozen_string_literal: true

module InstantRecord
  class Compiler
    class RouteAnalyzer
      private

      def current_path_prefix
        @path_prefix ||= "#{@nested_base}/:#{singularize_cached(@nested_name)}_#{@nested_param}"
      end

      def singularize_cached(name)
        @singularize_cache[name] ||= ActiveSupport::Inflector.singularize(name)
      end

      def pluralize_cached(name)
        @pluralize_cache[name] ||= ActiveSupport::Inflector.pluralize(name)
      end

      def split_target(target)
        if target.include?("#")
          ctrl, action = target.split("#", 2)
          [qualify_controller(ctrl, @module_prefix), action]
        else
          [@controller, target]
        end
      end

      def qualify_controller(controller, module_prefix)
        return controller.delete_prefix("/") if controller.getbyte(0) == 47
        return controller if module_prefix.nil? || module_prefix.empty?
        if controller.start_with?(module_prefix) && controller.getbyte(module_prefix.bytesize) == 47
          return controller
        end

        "#{module_prefix}/#{controller}"
      end

      def join_path(prefix, segment)
        return prefix if segment.nil?

        seg = segment.is_a?(String) ? segment : segment.to_s
        seg = seg.delete_prefix("/") if seg.getbyte(0) == 47
        return prefix if seg.empty?

        if prefix.nil? || prefix.empty?
          "/#{seg}"
        elsif prefix.getbyte(-1) == 47
          "#{prefix.delete_suffix("/")}/#{seg}"
        else
          "#{prefix}/#{seg}"
        end
      end

      def join_module(prefix, segment)
        return prefix if segment.nil?

        seg = segment.is_a?(String) ? segment : segment.to_s
        seg = seg.delete_prefix("/") if seg.getbyte(0) == 47
        seg = seg.delete_suffix("/") if seg.getbyte(-1) == 47
        return prefix if seg.empty?

        prefix.nil? || prefix.empty? ? seg : "#{prefix}/#{seg}"
      end

      def filter_actions(defaults, only:, except:)
        list = defaults
        if only
          if only.is_a?(Array)
            return EMPTY_ARRAY if only.empty?

            allowed = only.map(&:to_s)
            list = list & allowed
          else
            name = only.to_s
            list = list.include?(name) ? [name] : EMPTY_ARRAY
          end
        end
        if except && !list.empty?
          denied = except.is_a?(Array) ? except.map(&:to_s) : [except.to_s]
          list = list - denied
        end
        list
      end

      def first_name(call)
        args = call.arguments&.arguments
        return nil unless args

        args.each do |arg|
          next if arg.is_a?(Prism::KeywordHashNode) || arg.is_a?(Prism::HashNode)

          return literal_optional_string(arg)
        end
        nil
      end

      def extract_first_and_opts(call)
        args = call.arguments&.arguments
        return [nil, EMPTY_HASH] unless args && !args.empty?

        first_pos = nil
        has_pos = false
        opts = nil
        args.each do |arg|
          if arg.is_a?(Prism::KeywordHashNode) || arg.is_a?(Prism::HashNode)
            opts = extract_hash_options(arg, opts)
          elsif !has_pos
            first_pos = literal_value(arg)
            has_pos = true
          end
        end
        [first_pos, opts || EMPTY_HASH]
      end

      def extract_hash_options(hash_node, opts)
        hash_node.elements.each do |elem|
          next unless elem.is_a?(Prism::AssocNode)

          key_node = elem.key
          if key_node.is_a?(Prism::SymbolNode) || key_node.is_a?(Prism::StringNode)
            (opts ||= {})[key_node.unescaped.to_sym] = literal_value(elem.value)
          end
        end
        opts
      end

      def literal_string(node)
        case node
        when Prism::SymbolNode, Prism::StringNode then node.unescaped
        else literal_value(node).to_s
        end
      end

      def literal_optional_string(node)
        case node
        when Prism::SymbolNode, Prism::StringNode then node.unescaped
        else
          val = literal_value(node)
          val.nil? ? nil : val.to_s
        end
      end

      def literal_value(node)
        case node
        when Prism::SymbolNode then node.unescaped.to_sym
        when Prism::StringNode then node.unescaped
        when Prism::IntegerNode, Prism::FloatNode then node.value
        when Prism::TrueNode then true
        when Prism::FalseNode then false
        when Prism::NilNode then nil
        when Prism::ArrayNode then node.elements.map { |el| literal_value(el) }
        when Prism::HashNode, Prism::KeywordHashNode
          # A value is read only under a literal key.
          hash = {}
          node.elements.each do |assoc|
            next unless assoc.is_a?(Prism::AssocNode)

            key = literal_value(assoc.key)
            hash[key] = literal_value(assoc.value) unless key.nil?
          end
          hash
        end
      end
    end
  end
end
