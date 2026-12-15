# frozen_string_literal: true

require "active_support/inflector"
require "prism"
require_relative "manifest"
require_relative "runner"

module InstantRecord
  class Compiler
    # Static Prism parser for config/routes.rb (and draw'n config/routes/*.rb).
    # Extracts local_first route subtrees, server routes, inline include overrides,
    # and emits a rewritten local-only config/routes.rb without executing app Ruby.
    class RouteAnalyzer
      RESOURCE_ROUTES = [
        ["index", "GET", :collection, ""],
        ["new", "GET", :collection, "/new"],
        ["create", "POST", :collection, ""],
        ["show", "GET", :member, ""],
        ["edit", "GET", :member, "/edit"],
        ["update", "PATCH", :member, ""],
        ["update", "PUT", :member, ""],
        ["destroy", "DELETE", :member, ""]
      ].freeze
      PLURAL_ACTIONS = RESOURCE_ROUTES.map(&:first).uniq.freeze
      SINGULAR_ACTIONS = (PLURAL_ACTIONS - ["index"]).freeze
      ROUTE_OPTION_KEYS = %i[to controller action via as on only except path module param constraints defaults format].freeze

      EMPTY_ARRAY = [].freeze
      EMPTY_HASH = {}.freeze
      ROUTE_OPTION_KEYS_SET = ROUTE_OPTION_KEYS.to_h { |k| [k, true] }.freeze
      SINGULAR_RESOURCE_ROUTES = RESOURCE_ROUTES.reject { |action, *| action == "index" }.freeze
      ALL_HTTP_VERBS = %w[GET POST PATCH PUT DELETE OPTIONS].freeze
      DEFAULT_MATCH_VERBS = %w[GET POST].freeze
      INDENTS = Array.new(32) { |i| ("  " * i).freeze }.freeze
      NL_INDENTS = Array.new(32) { |i| ("\n" + "  " * i).freeze }.freeze
      NL_SPACES = Array.new(32) { |i| ("\n" + " " * i).freeze }.freeze
      LESS_INDENT_RES = Array.new(32) { |k| k == 0 ? nil : /\n {0,#{k - 1}}[^ ]/ }.freeze
      BLANK_LINE_RE = /\n[ \t\v\f\0]*(?:\n|\z)/
      private_constant :EMPTY_ARRAY, :EMPTY_HASH, :ROUTE_OPTION_KEYS_SET, :SINGULAR_RESOURCE_ROUTES,
                       :ALL_HTTP_VERBS, :DEFAULT_MATCH_VERBS, :INDENTS, :NL_INDENTS, :NL_SPACES,
                       :LESS_INDENT_RES, :BLANK_LINE_RE

      Result = Struct.new(
        :has_local_first,
        :island,
        :declared_islands,
        :local_routes,
        :server_routes,
        :overrides,
        :local_routes_source,
        keyword_init: true
      )

      Context = Struct.new(
        :path_prefix,
        :module_prefix,
        :controller,
        :in_local_first,
        :island_name,
        :resource_member_prefix,
        :resource_collection_prefix,
        :resource_controller,
        :active_draws,
        keyword_init: true
      ) do
        def with(**changes)
          copy = dup
          changes.each { |key, value| copy[key] = value }
          copy
        end
      end

      def self.analyze(source_root:, island: nil, config_routes: nil, config_islands: nil)
        new(source_root: source_root, island: island, config_routes: config_routes, config_islands: config_islands).analyze
      end

      def initialize(source_root:, island: nil, config_routes: nil, config_islands: nil)
        @source_root = File.expand_path(source_root.to_s)
        @routes_dir = File.expand_path(File.join(@source_root, "config/routes"))
        @routes_dir_prefix = "#{@routes_dir}#{File::SEPARATOR}"
        @island = island.nil? || island.to_s.empty? ? nil : island.to_s
        @config_routes = Array(config_routes).map(&:to_s).reject(&:empty?)
        @has_local_first = !@config_routes.empty?
        @declared_islands = Array(config_islands).map(&:to_s).reject(&:empty?)
        @local_routes = []
        @server_routes = []
        @overrides = Manifest.normalize_overrides(nil)
        @drawn_files = {}
        @resolved_draw_paths = {}
        @singularize_cache = {}
        @pluralize_cache = {}
        @special_calls_cache = {}.compare_by_identity
        @special_offsets_cache = {}.compare_by_identity
      end

      def analyze
        body, root_source = routes_body
        config_source = @config_routes.empty? ? nil : "#{@config_routes.join("\n")}\n"
        config_body = config_source ? parse_ruby!(config_source, Manifest::CONFIG_FILE) : nil

        @path_prefix = ""
        @nested_base = nil
        @nested_name = nil
        @nested_param = nil
        @module_prefix = nil
        @controller = nil
        @in_local_first = false
        @island_name = nil
        @resource_member_prefix = nil
        @resource_collection_prefix = nil
        @resource_controller = nil
        @active_draws = {}

        walk_statements(body)
        if config_body
          prev_in_local_first = @in_local_first
          prev_island_name = @island_name
          @in_local_first = true
          @island_name = @island
          begin
            walk_statements(config_body)
          ensure
            @in_local_first = prev_in_local_first
            @island_name = prev_island_name
          end
        end
        check_island_declared!

        if @has_local_first
          local = @local_routes
          override_server_routes = @overrides[:server_routes]
          server = override_server_routes.empty? ? @server_routes : (@server_routes + override_server_routes)
          out = +"Rails.application.routes.draw do\n"
          emit_statements(body, root_source, false, out, 1)
          emit_statements(config_body, config_source, true, out, 1) if config_body
          out << "end\n"
          local_source = out
        else
          # Whole-app fallback mode: all non-internal routes are local routes.
          local = @server_routes
          server = @overrides[:server_routes]
        end

        Result.new(
          has_local_first: @has_local_first,
          island: @island,
          declared_islands: @declared_islands.uniq.sort,
          local_routes: Manifest.deduplicate_routes(local),
          server_routes: Manifest.deduplicate_routes(server),
          overrides: @overrides,
          local_routes_source: local_source
        )
      end

      private

      def routes_body
        routes_path = File.join(@source_root, "config/routes.rb")
        unless File.file?(routes_path)
          raise BuildError, "Missing config/routes.rb in #{@source_root}" if @island && @config_routes.empty?

          return [[], ""]
        end

        source = File.read(routes_path)
        statements = parse_ruby!(source, routes_path)
        draw_call = statements.find { |stmt| stmt.is_a?(Prism::CallNode) && stmt.name == :draw && literal_block?(stmt) }
        [draw_call ? statements_of(draw_call.block.body) : statements, source]
      end

      def check_island_declared!
        return if @island.nil? || @declared_islands.include?(@island)

        available = @declared_islands.empty? ? "none declared" : @declared_islands.uniq.sort.join(", ")
        raise BuildError, "Unknown local_first island #{@island.inspect} in config/routes.rb (declared islands: #{available})."
      end

      def parse_ruby!(source, path)
        parsed = Prism.parse(source)
        unless parsed.success?
          errors = parsed.errors.map { |e| "line #{e.location.start_line}: #{e.message}" }.join("; ")
          raise BuildError, "Syntax error parsing #{path}: #{errors}"
        end
        statements_of(parsed.value.statements)
      end

      def statements_of(node)
        return [] unless node

        node.is_a?(Prism::StatementsNode) ? node.body : [node]
      end

      # A block passed as an argument (`&blk`) is only known at runtime.
      def literal_block?(node)
        node.block.is_a?(Prism::BlockNode)
      end
    end
  end
end

require_relative "route_analyzer/walker"
require_relative "route_analyzer/recording"
require_relative "route_analyzer/emitter"
require_relative "route_analyzer/paths_and_literals"
