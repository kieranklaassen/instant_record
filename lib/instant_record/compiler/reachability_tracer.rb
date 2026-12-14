require "active_support/inflector"
require "action_view"
require "prism"
require "set"
require_relative "fast_visitor"
require_relative "manifest"
require_relative "runner"

module InstantRecord
  class Compiler
    # Prism + ActionView::Erubi transitive reachability tracer for Local-First Islands.
    # Starting from local_first routes (plus explicit include overrides and, for
    # native builds, app/screens), stages only reachable controllers, models,
    # views, helpers, and migrations — skipping `server_only` blocks while
    # traversing `browser_only`/`client_only` blocks — and emits crisp
    # missing-symbol diagnostics and dynamic-pattern hints.
    class ReachabilityTracer
      FRAMEWORK_TABLES = %w[
        instant_record_outbox
        instant_record_sync_metadata
        instant_record_sync_notices
        instant_record_changes
        instant_record_applied_mutations
      ].freeze

      STAGED_DIRS = %i[controllers models views helpers screens].to_h { |kind| [kind, "app/#{kind}/"] }.freeze
      NON_TEMPLATE_RENDER_KEYS = %i[json plain html inline body xml js file head nothing].freeze
      DDL_TABLE_CALLS = %i[
        create_table change_table drop_table rename_table
        add_column remove_column change_column change_column_null change_column_default rename_column
        add_index remove_index
        add_reference remove_reference add_belongs_to remove_belongs_to
        add_timestamps remove_timestamps
        add_foreign_key remove_foreign_key
      ].freeze

      SQL_TABLE_RE = /\b(?:FROM|INTO|UPDATE|TABLE|ON)\s+["`]?([a-z_][a-z0-9_]*)["`]?/i
      ENCODING_PRAGMA_RE = /\A(?:\xEF\xBB\xBF)?(?:#![^\n]*\n)?[ \t\v\f\r]*#[^\n]*(?:en)?coding[ \t\v\f\r]*[:=]/i
      FULL_APP_INSPECT_RE = /render|const_get|constantize/
      FULL_APP_INSPECT_WITH_LAYOUT_RE = /render|const_get|constantize|layout/
      LOWERCASE_REL_RE = /\A[a-z0-9_\/]+\z/
      ASCII_IDENT_RE = /\A[A-Za-z0-9_]+\z/
      UNDERSCORE_PERCENT_LIT_RE = /%[A-Za-z]?_/
      HELPER_DEF_CANDIDATE_RE = /(?<![A-Za-z0-9_])def(?=[ \t\r\n\f\v]+([A-Za-z_\u0080-\u{10FFFF}][A-Za-z0-9_\u0080-\u{10FFFF}]*[?!]?))/
      HELPER_DEF_TRICKY_RE = /(?<![A-Za-z0-9_])def[ \t\r\n\f\v]*[#\\]/

      Result = Struct.new(
        :controllers,
        :models,
        :views,
        :helpers,
        :screens,
        :migrations,
        :manifest_migrations,
        :extra_files,
        :model_metadata,
        :diagnostics,
        keyword_init: true
      )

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

      def self.trace(**options)
        new(**options).trace
      end

      # +overlay_dir+ holds files that replace the app's own under app/ once it
      # is staged (AppStage copies it over last). The trace reads those in place
      # of the originals, so what is staged is what the staged code reaches: a
      # partial only the replaced controller rendered is left behind.
      def initialize(source_root:, route_analysis:, overrides: nil, native: false, migration_paths: nil, overlay_dir: nil)
        @source_root = File.expand_path(source_root.to_s)
        @source_root_prefix = "#{@source_root}#{File::SEPARATOR}"
        @source_root_realpath_prefix = nil
        @overlay_dir = overlay_dir && File.directory?(overlay_dir) ? File.expand_path(overlay_dir.to_s) : nil
        @route_analysis = route_analysis
        @island_mode = !!route_analysis.has_local_first
        @overrides = Manifest.merge_overrides(route_analysis.overrides, overrides)
        @native = native
        @migration_paths = migration_paths
        @acronyms_empty = ActiveSupport::Inflector.inflections.acronyms.empty?

        @staged = STAGED_DIRS.transform_values { Set.new }
        @staged_extra_files = Set.new

        @visited = Set.new
        @queue = []
        @model_metadata = {}
        @controller_superclasses = {}
        @concern_syncable = Set.new
        @concern_windows = {}
        @diagnostics = []
        @errors = []
        @safe_source_files = {}
        @parsed_cache = {}
      end

      def trace
        index_app_files!
        @island_mode ? seed_island! : seed_full_app!
        @screen_files.each { |rel| enqueue(rel) } if @native
        apply_explicit_includes!
        process_queue!

        if @island_mode
          seed_island_defaults!
          process_queue!
        end
        resolve_model_inheritance!
        check_sti_subclasses!
        migrations, manifest_migrations = filter_migrations

        raise BuildError, format_errors(@errors) unless @errors.empty?

        Result.new(
          **@staged.transform_values(&:sort),
          migrations: migrations,
          manifest_migrations: manifest_migrations,
          extra_files: @staged_extra_files.sort,
          model_metadata: @model_metadata,
          diagnostics: @diagnostics.uniq
        )
      end

      private

      def index_app_files!
        @controller_files = glob_dir_rb("app/controllers")
        @model_files = glob_dir_rb("app/models")
        @helper_files = glob_dir_rb("app/helpers")
        @view_files = glob_rel("app/views/**/*").select { |rel| File.file?("#{@source_root_prefix}#{rel}") }
        @screen_files = glob_dir_rb("app/screens")
        @non_ascii_view = @view_files.find { |rel| !rel.ascii_only? }

        return unless @island_mode

        index_unstaged_constants!
        index_helper_methods!
        @known_constants = @unstaged_constants.merge(stageable_constants)
        @known_const_leaves = @known_constants.to_h { |name, _| [name.rpartition("::").last.to_sym, true] }
      end

      def glob_dir_rb(rel_dir)
        glob_rel("#{rel_dir}/**/*.rb")
      end

      # Map constant names -> relative file paths for stageable categories.
      def stageable_constants
        @stageable_constants ||= {}.tap do |table|
          register_constants(table, @controller_files, "app/controllers/")
          register_constants(table, @model_files, "app/models/", "app/models/concerns/")
          register_constants(table, @helper_files, "app/helpers/")
          register_constants(table, @controller_files, "app/controllers/concerns/")
          register_constants(table, @screen_files, "app/screens/") if @native
        end
      end

      # Names each file after every one of +prefixes+ it lies under. The first file to take a name keeps it.
      def register_constants(table, files, *prefixes)
        files.each do |rel|
          prefixes.each do |prefix|
            table[const_from_rel(rel, prefix)] ||= rel if rel.start_with?(prefix)
          end
        end
      end

      # Index unstaged app directories (jobs, services, mailers, channels, non-native screens, lib)
      # for crisp missing-symbol diagnostics without re-traversing already-globbed app subtrees.
      def index_unstaged_constants!
        @unstaged_constants = {}
        app_dir = File.join(@source_root, "app")
        entries = File.directory?(app_dir) ? Dir.children(app_dir) : []
        entries.flat_map { |entry| unstaged_files(app_dir, entry) }.sort.each do |rel|
          @unstaged_constants[const_from_rel(rel, "app/#{rel.split("/", 3)[1]}/")] ||= rel
        end

        lib_files = glob_dir_rb("lib").reject { |rel| rel.start_with?("lib/tasks/") }
        register_constants(@unstaged_constants, lib_files, "lib/")
      end

      def unstaged_files(app_dir, entry)
        return [] if entry.start_with?(".")

        case entry
        when "controllers", "models", "helpers" then []
        when "views" then @view_files.select { |rel| rel.end_with?(".rb") }
        when "screens" then @native ? [] : @screen_files
        else
          full = File.join(app_dir, entry)
          if !File.symlink?(full) && File.directory?(full)
            Dir.glob("app/#{entry}/**/*.rb", base: @source_root)
          else
            entry.end_with?(".rb") && File.file?(full) ? ["app/#{entry}"] : []
          end
        end
      end

      # Index public helper methods -> helper rel path so views/helpers calling one automatically stage it.
      # For standard UTF-8 helpers without comments/continuations directly after `def`, defer Prism
      # parsing until a bare call actually matches one of the file's candidate `def` names.
      def index_helper_methods!
        @helper_methods = {}
        @unparsed_helpers = {}
        @helper_candidates = {}

        @helper_files.each do |rel|
          @unparsed_helpers[rel] = source = read_source("#{@source_root_prefix}#{rel}")

          if ascii_compatible_source?(source) && !source.include?("=begin") && !HELPER_DEF_TRICKY_RE.match?(source)
            source.scan(HELPER_DEF_CANDIDATE_RE) { |name,| (@helper_candidates[name.to_sym] ||= []) << rel }
          else
            parse_helper(rel)
          end
        end
      end

      def parse_helper(rel)
        return unless (source = @unparsed_helpers.delete(rel))

        parsed = @parsed_cache["#{@source_root_prefix}#{rel}"] = Prism.parse(source)
        return unless parsed.success?

        public_defs(parsed.value.statements).each do |name|
          (@helper_methods[name] ||= []).push(rel).sort!
          @helper_candidates[name] ||= []
        end
      end

      def helpers_defining(method_name)
        @helper_candidates.fetch(method_name).each { |rel| parse_helper(rel) }
        @helper_methods.fetch(method_name, [])
      end

      # Files each view under its path and under that path cut at each dot, so
      # both "index" and "index.html" find index.html.erb.
      def views_by_stem
        @views_by_stem ||= @view_files.each_with_object({}) do |rel, views|
          stem = rel
          loop do
            (views[stem] ||= []) << rel
            dot = stem.rindex(".")
            break unless dot && dot > 0

            stem = stem[0, dot]
          end
        end
      end

      def seed_island!
        enqueue_if_exists("app/models/application_record.rb")

        @route_analysis.local_routes.each do |route|
          controller = route["controller"]
          action = route["action"]
          next if controller.nil? || controller.empty?

          ctrl_rel = "app/controllers/#{controller}_controller.rb"
          if safe_source_file?(ctrl_rel)
            enqueue(ctrl_rel)
          else
            @errors << "Missing controller for local_first route #{route['method']} #{route['path']} " \
                       "-> #{controller}##{action} (expected #{ctrl_rel})."
            next
          end

          find_view_files(controller, action, partial: false).each { |rel| enqueue(rel) } if action && !action.empty?
          enqueue_if_exists("app/helpers/#{controller}_helper.rb")
          enqueue_if_exists("app/helpers/#{controller.split("/").first}_helper.rb") if controller.include?("/")
        end
      end

      # Stage monolith-wide Application* files only when the island actually depends on them.
      # Controllers inheriting directly from ActionController::Base/API without views keep
      # ApplicationController, ApplicationHelper, and layouts/application.* out of the island.
      def seed_island_defaults!
        staged_controllers = @staged[:controllers].reject { |rel| rel.start_with?("app/controllers/concerns/") }
        if staged_controllers.empty? || staged_controllers.any? { |rel| @controller_superclasses[rel].nil? }
          enqueue_if_exists("app/controllers/application_controller.rb")
        end

        app_ctrl = "app/controllers/application_controller.rb"
        if @staged[:views].any? || @staged[:controllers].include?(app_ctrl) || @queue.include?(app_ctrl)
          enqueue_if_exists("app/helpers/application_helper.rb")
          glob_rel("app/views/layouts/application.*").each { |rel| enqueue(rel) }
        end
      end

      def seed_full_app!
        [@controller_files, @model_files, @helper_files, @view_files].each { |files| files.each { |rel| enqueue(rel) } }
      end

      def apply_explicit_includes!
        include_each("models", "app/models/") { |entry| resolve_model_override(entry) }
        include_each("controllers", "app/controllers/") { |entry| resolve_controller_override(entry) }
        include_each("helpers", "app/helpers/") { |entry| resolve_helper_override(entry) }
        include_each("views", "app/views/") { |entry| resolve_view_override(entry, partial: false) }
        include_each("partials", "app/views/") { |entry| resolve_view_override(entry, partial: true) }

        @overrides[:include]["files"].each do |entry|
          rel = sanitize_relative_path(entry)
          if rel && safe_source_file?(rel)
            @staged_extra_files << rel
            enqueue(rel) if rel.end_with?(".rb", ".erb")
          else
            @errors << "Explicit include.files entry #{entry.inspect} does not exist inside #{@source_root}."
          end
        end
      end

      # Enqueues the file or files the block finds for each entry of an include list.
      def include_each(kind, dir)
        @overrides[:include][kind].each do |entry|
          found = Array(yield(entry))
          @errors << "Explicit include.#{kind} entry #{entry.inspect} was not found under #{dir}." if found.empty?
          found.each { |rel| enqueue(rel) }
        end
      end

      def process_queue!
        while (rel = @queue.shift)
          next if @visited.include?(rel)

          @visited << rel
          categorize(rel)

          full = overlaid(rel) || File.join(@source_root, rel)
          next unless File.file?(full)

          if rel.end_with?(".rb")
            visit_ruby_file(rel, full)
          elsif rel.end_with?(".erb")
            visit_erb_file(rel, full)
          end
        end
      end

      # The overlay's replacement for an app file, if it has one.
      def overlaid(rel)
        return unless @overlay_dir && rel.start_with?("app/")

        path = File.join(@overlay_dir, rel.delete_prefix("app/"))
        path if File.file?(path)
      end

      def visit_ruby_file(rel, full)
        is_concern = rel.start_with?("app/models/concerns/")
        is_model = !is_concern && rel.start_with?("app/models/")

        parsed = @parsed_cache.delete(full)
        unless parsed
          source = read_source(full)
          if !@island_mode && !is_model && ascii_compatible_source?(source) &&
              !worth_inspecting?(source) && !(is_concern && (source.include?("Syncable") || source.include?("sync_window")))
            return if Prism.parse_success?(source)
          end
          parsed = Prism.parse(source)
        end
        return unless parsed_cleanly?(parsed, "Syntax error in #{rel}")

        visitor = inspect_file(rel, parsed, collect_model_info: is_model || is_concern)
        if is_model
          record_model_metadata(rel, visitor)
        elsif is_concern
          names = [const_from_rel(rel, "app/models/concerns/"), const_from_rel(rel, "app/models/")]
          @concern_syncable.merge(names) if visitor.syncable
          window = { "sync_window" => visitor.sync_window, "unread_sync_window" => visitor.unread_sync_window }
          names.each { |name| @concern_windows[name] = window } if window.values.any?
        elsif rel.start_with?("app/controllers/") && !rel.start_with?("app/controllers/concerns/")
          @controller_superclasses[rel] = visitor.superclass
        end
      end

      def visit_erb_file(rel, full)
        source = read_source(full)
        valid = source.valid_encoding?
        return if valid && !source.include?("<%")

        if valid
          ruby = ErbSkeleton.ruby(source)
          return if !@island_mode && !worth_inspecting?(ruby) && Prism.parse_success?(ruby, line: 0)

          parsed = Prism.parse(ruby, line: 0)
        end
        unless parsed&.success?
          # Wrap in a method body so `yield` in layouts is valid Ruby, preserving 1-based line numbers via line: 0.
          ruby = ActionView::Template::Handlers::ERB::Erubi.new(source).src
          parsed = Prism.parse("def _instant_record_template\n#{ruby}\nend\n", line: 0)
          return unless parsed_cleanly?(parsed, "ERB syntax error in #{rel}")
        end

        inspect_file(rel, parsed, collect_model_info: false)
      end

      # Whether a whole-app trace has anything to learn from +source+ beyond that it parses.
      def worth_inspecting?(source)
        (@non_ascii_view ? FULL_APP_INSPECT_WITH_LAYOUT_RE : FULL_APP_INSPECT_RE).match?(source)
      end

      def parsed_cleanly?(parsed, problem)
        return true if parsed.success?

        errors = parsed.errors.map { |e| "line #{e.location.start_line}: #{e.message}" }.join("; ")
        @errors << "#{problem}: #{errors}"
        false
      end

      def inspect_file(rel, parsed, collect_model_info:)
        is_view = rel.end_with?(".erb")
        is_helper = rel.start_with?("app/helpers/")
        visitor = FileVisitor.new(
          rel_path: rel,
          is_view: is_view,
          is_helper: is_helper,
          collect_edges: @island_mode,
          helper_method_names: (@helper_candidates if is_view || is_helper || rel.start_with?("app/controllers/")),
          collect_model_info: collect_model_info,
          known_const_leaves: @known_const_leaves
        )
        parsed.value.accept(visitor)
        @diagnostics.concat(visitor.dynamic_warnings)

        if @island_mode
          resolve_visitor_edges!(rel, visitor)
        elsif @non_ascii_view
          # Raises when a name's encoding can't be compared with the views'.
          visitor.renders.each { |ref| find_rendered(rel, ref) }
          visitor.layouts.each { |ref| find_view_files("layouts", ref[:target], partial: false) }
        end
        visitor
      end

      def resolve_visitor_edges!(rel, visitor)
        # 1. Constant references: check exact/longer matches across BOTH tables before falling back to prefixes,
        # so a parent namespace like `Slack` never shadows `Slack::FakeReplyJob` in app/jobs/.
        visitor.constants.each do |ref|
          name = constant_name(ref, @known_constants)
          target_rel = @known_constants[name]
          next unless target_rel

          if stageable_constants.key?(name)
            enqueue(target_rel)
          elsif !@staged_extra_files.include?(target_rel)
            const_name = ref[:segments].join("::")
            @errors << "Missing symbol #{const_name} referenced at #{rel}:#{ref[:line]} — " \
                       "defined in #{target_rel} (outside local-first island). " \
                       "Wrap server-only code in `server_only do ... end` or add it to `include: { files: [#{target_rel.inspect}] }`."
          end
        end

        # 2. ActiveRecord associations -> stage target model or flag missing model.
        visitor.associations.each do |assoc|
          ref = { segments: assoc[:class_name].split("::"), top_level: false, namespace: assoc[:namespace] }
          model_rel = stageable_constants[constant_name(ref, stageable_constants)]
          if model_rel
            enqueue(model_rel)
          elsif !assoc[:through]
            expected = "app/models/#{ActiveSupport::Inflector.underscore(assoc[:class_name])}.rb"
            unless safe_source_file?(expected)
              @errors << "Missing model #{assoc[:class_name]} for association :#{assoc[:name]} at #{rel}:#{assoc[:line]} " \
                         "(expected #{expected})."
            end
          end
        end

        # 3. Render calls -> stage matching partials/templates or flag missing template.
        visitor.renders.each do |ref|
          matches = find_rendered(rel, ref)
          matches.each { |path| enqueue(path) }
          next if matches.any?

          label, hint_key = ref[:kind] == :partial ? %w[partial partials] : %w[template views]
          @errors << "Missing #{label} #{ref[:target].inspect} rendered at #{rel}:#{ref[:line]} " \
                     "(searched under app/views/#{view_dir_for(rel)}). Add the file or declare include: { #{hint_key}: [...] }."
        end

        # 4. Controller layout declarations.
        visitor.layouts.each do |ref|
          matches = find_view_files("layouts", ref[:target], partial: false)
          matches.each { |path| enqueue(path) }
          next if matches.any?

          @errors << "Missing layout #{ref[:target].inspect} declared at #{rel}:#{ref[:line]} " \
                     "(expected app/views/layouts/#{ref[:target]}.html.erb)."
        end

        # 5. Controller helper declarations.
        visitor.helper_decls.each do |decl|
          helper_rel =
            if decl[:kind] == :name
              resolve_helper_override(decl[:value])
            else
              candidate = stageable_constants[decl[:value]]
              candidate if candidate&.start_with?("app/helpers/")
            end
          if helper_rel
            enqueue(helper_rel)
          else
            @errors << "Missing helper #{decl[:value].inspect} declared at #{rel}:#{decl[:line]}."
          end
        end

        # 6. Helper method calls in views, controllers, and helpers -> stage helper that defines them.
        visitor.bare_calls.each do |method_name|
          helpers_defining(method_name).each { |helper_rel| enqueue(helper_rel) }
        end
      end

      def record_model_metadata(rel, visitor)
        model_name = const_from_rel(rel, "app/models/")
        if visitor.sync_scope_column || visitor.sync_scope_policy
          sync_scope = { "column" => visitor.sync_scope_column, "policy" => visitor.sync_scope_policy }
        end

        @model_metadata[model_name] = {
          "name" => model_name,
          "explicit_table_name" => visitor.table_name,
          "table" => nil,
          "file" => rel,
          "superclass" => visitor.superclass,
          "abstract_class" => visitor.abstract_class || model_name == "ApplicationRecord",
          "includes" => visitor.includes,
          "active_record" => false,
          "syncable" => visitor.syncable,
          "sync_window" => visitor.sync_window,
          "unread_sync_window" => visitor.unread_sync_window,
          "sync_scope" => sync_scope,
          "sync_file" => visitor.sync_file
        }
      end

      # Post-BFS inheritance resolution: handles multi-level STI, abstract base
      # models, and Syncable inherited via superclass or concern.
      def resolve_model_inheritance!
        @model_metadata.each do |name, meta|
          chain = superclass_chain(name)
          is_ar = meta["syncable"] ||
            chain.any? { |sup| sup == "ApplicationRecord" || sup == "ActiveRecord::Base" }
          meta["active_record"] = is_ar

          # Propagate Syncable from included concerns or concrete/abstract ancestors.
          meta["syncable"] ||= meta["includes"].any? { |inc| @concern_syncable.include?(inc) } ||
            chain.any? { |sup| @model_metadata.dig(sup, "syncable") }

          # A window is the model's that includes the concern, and no heir's.
          unless meta["sync_window"] || meta["unread_sync_window"]
            meta["includes"].each { |inc| meta.merge!(@concern_windows[inc]) if @concern_windows.key?(inc) }
          end

          # Resolve table name: abstract models own no table; STI children share
          # their highest concrete ActiveRecord ancestor's table.
          next unless is_ar && !meta["abstract_class"]

          owner = chain.reverse.find { |sup| @model_metadata[sup] && !@model_metadata[sup]["abstract_class"] } || name
          meta["table"] = meta["explicit_table_name"] || @model_metadata[owner]["explicit_table_name"] ||
            ActiveSupport::Inflector.tableize(owner)
        end
      end

      def superclass_chain(model_name)
        chain = []
        seen = Set.new([model_name])
        cur = @model_metadata.dig(model_name, "superclass")
        while cur && !seen.include?(cur)
          seen << cur
          chain << cur
          cur = @model_metadata.dig(cur, "superclass")
        end
        chain
      end

      # Warn if a staged concrete model has STI subclasses in app/models/ that weren't staged.
      def check_sti_subclasses!
        return unless @island_mode

        concrete_staged = @model_metadata.reject { |_, meta| meta["abstract_class"] }
        return if concrete_staged.empty?

        unstaged_models = @model_files.reject { |rel| @staged[:models].include?(rel) || rel.start_with?("app/models/concerns/") }
        return if unstaged_models.empty?

        leaf_pattern = word_bounded_union(concrete_staged.keys.map { |name| name.split("::").last }.uniq)
        subclasses_by_parent = Hash.new { |h, k| h[k] = [] }

        unstaged_models.each do |rel|
          source = read_source("#{@source_root_prefix}#{rel}")
          next if ascii_compatible_source?(source) && !(source.include?("<") && leaf_pattern.match?(source))

          superclass = find_in_source(source, SuperclassVisitor.new)
          subclasses_by_parent[superclass] << const_from_rel(rel, "app/models/") if concrete_staged.key?(superclass)
        end

        subclasses_by_parent.each do |parent, kids|
          kids.sort!
          @diagnostics << {
            "level" => "warning",
            "kind" => "sti_subclass",
            "file" => @model_metadata.dig(parent, "file"),
            "line" => 1,
            "message" => "Model #{parent} has unstaged subclass(es) #{kids.join(', ')}. " \
                         "If using STI, add include: { models: #{kids.inspect} }."
          }
        end
      end

      # What +visitor+ finds in +source+, if that parses.
      def find_in_source(source, visitor)
        parsed = Prism.parse(source)
        return unless parsed.success?

        parsed.value.accept(visitor)
        visitor.found
      end

      def filter_migrations
        dirs = Array(@migration_paths || [File.join(@source_root, "db/migrate")])
        all_files = dirs.flat_map do |dir|
          next [] unless File.directory?(dir)

          Dir.glob("[0-9]*_*.rb", base: dir).map { |name| File.join(dir, name) }
        end.uniq.sort_by { |file| File.basename(file).to_i }

        return [all_files, all_files.map { |f| manifest_migration_label(f) }] unless @island_mode

        reachable_tables = FRAMEWORK_TABLES.to_set.merge(@model_metadata.each_value.filter_map { |meta| meta["table"] })
        table_pattern = word_bounded_union(reachable_tables.to_a) if reachable_tables.none?(&:empty?)

        explicit = @overrides[:include]["migrations"]
        matched_explicit = []

        kept = all_files.select do |file|
          basename = File.basename(file)
          names = [basename.to_i.to_s, basename, manifest_migration_label(file)]
          hit = explicit.find { |item| names.include?(item) || basename.start_with?("#{item}_") }
          hit ? matched_explicit << hit : migration_touches_tables?(file, reachable_tables, table_pattern)
        end

        (explicit - matched_explicit).each do |missing|
          @errors << "Explicit include.migrations entry #{missing.inspect} did not match any migration file."
        end

        [kept, kept.map { |f| manifest_migration_label(f) }]
      end

      def migration_touches_tables?(file, reachable_tables, table_pattern)
        source = read_source(file)
        if table_pattern && ascii_compatible_source?(source) && !source.include?("\\") &&
            !UNDERSCORE_PERCENT_LIT_RE.match?(source) && !table_pattern.match?(source)
          return false
        end

        find_in_source(source, MigrationTableVisitor.new(reachable_tables))
      end

      # --- Constant & path resolution helpers ---

      # The first name +ref+ may go by that is in +known+: its own path from the innermost
      # namespace outwards, then the same for each shorter path.
      def constant_name(ref, known)
        segments = ref[:segments]
        namespace = ref[:top_level] ? [] : ref[:namespace]
        segments.length.downto(1) do |len|
          path = segments.first(len).join("::")
          namespace.length.downto(1) do |depth|
            name = "#{namespace.first(depth).join("::")}::#{path}"
            return name if known.key?(name)
          end
          return path if known.key?(path)
        end
        nil
      end

      def find_rendered(rel, ref)
        resolve_render_target(ref[:target], view_dir_for(rel), partial: ref[:kind] == :partial)
      end

      def resolve_render_target(target, current_dir, partial:)
        cleaned = target.delete_prefix("/")
        return find_view_files(current_dir, cleaned, partial: partial) unless cleaned.include?("/")

        *dirs, leaf = cleaned.split("/")
        find_view_files(dirs.join("/"), leaf, partial: partial)
      end

      def find_view_files(dir, name, partial:)
        prefix = dir.empty? ? "app/views" : "app/views/#{dir}"
        leaf = partial ? "_#{name.delete_prefix('_')}" : name
        # The dot makes a US-ASCII name UTF-8, as the file names are.
        dotted = "#{prefix}/#{leaf}."

        # Raises when the name's encoding can't be compared with the file names'.
        @non_ascii_view&.start_with?(dotted)
        views_by_stem.fetch(dotted.chop, [])
      end

      def view_dir_for(rel)
        if rel.end_with?(".erb")
          dir = File.dirname(rel).delete_prefix("app/views").delete_prefix("/")
          dir == "." ? "" : dir
        elsif rel.start_with?("app/controllers/")
          rel.delete_prefix("app/controllers/").delete_suffix("_controller.rb")
        else
          ""
        end
      end

      def resolve_model_override(entry)
        resolve_override(entry, "app/models/") { ActiveSupport::Inflector.underscore(entry) }
      end

      def resolve_controller_override(entry)
        resolve_override(entry, "app/controllers/") do
          entry.end_with?("_controller") ? entry : "#{ActiveSupport::Inflector.underscore(entry)}_controller"
        end
      end

      def resolve_helper_override(entry)
        resolve_override(entry, "app/helpers/") do
          "#{ActiveSupport::Inflector.underscore(entry).delete_suffix("_helper")}_helper"
        end
      end

      # The file under +dir+ that +entry+ names by path, by constant, or by the stem the block makes of it.
      def resolve_override(entry, dir)
        rel = sanitize_relative_path(entry)
        return rel if rel&.start_with?(dir) && safe_source_file?(rel)

        candidate = stageable_constants[entry]
        return candidate if candidate&.start_with?(dir)

        rel = sanitize_relative_path("#{dir}#{yield}.rb")
        rel if rel && safe_source_file?(rel)
      end

      def resolve_view_override(entry, partial:)
        rel = sanitize_relative_path(entry)
        return [rel] if rel&.start_with?("app/views/") && safe_source_file?(rel)

        entry.include?("..") ? [] : resolve_render_target(entry, "", partial: partial)
      end

      def sanitize_relative_path(entry)
        raw = entry.to_s.delete_prefix("/")
        return nil if raw.empty?

        expanded = File.expand_path(raw, @source_root)
        return nil unless expanded.start_with?(@source_root_prefix)

        expanded.delete_prefix(@source_root_prefix)
      end

      def safe_source_file?(rel)
        @safe_source_files.fetch(rel) { @safe_source_files[rel] = inside_source_root?(rel) }
      end

      def inside_source_root?(rel)
        expanded = File.expand_path(rel, @source_root)
        return false unless expanded.start_with?(@source_root_prefix)
        return false unless File.file?(expanded)

        @source_root_realpath_prefix ||= "#{File.realpath(@source_root)}#{File::SEPARATOR}"
        File.realpath(expanded).start_with?(@source_root_realpath_prefix)
      end

      # A file's bytes, taken as UTF-8.
      def read_source(path)
        File.binread(path).force_encoding(Encoding::UTF_8)
      end

      def ascii_compatible_source?(source)
        source.valid_encoding? && !ENCODING_PRAGMA_RE.match?(source)
      end

      def word_bounded_union(names)
        if names.all? { |name| ASCII_IDENT_RE.match?(name) }
          /(?<![A-Za-z0-9_])(?:#{Regexp.union(names)})(?![A-Za-z0-9_])/
        else
          Regexp.union(names)
        end
      end

      def categorize(rel)
        STAGED_DIRS.each { |kind, dir| @staged[kind] << rel if rel.start_with?(dir) }
      end

      def enqueue(rel)
        @queue << rel unless @visited.include?(rel)
      end

      def enqueue_if_exists(rel)
        enqueue(rel) if safe_source_file?(rel)
      end

      def glob_rel(pattern)
        Dir.glob(pattern, base: @source_root).sort
      end

      def const_from_rel(rel, prefix)
        stem = rel.delete_prefix(prefix).delete_suffix(".rb")
        if @acronyms_empty && LOWERCASE_REL_RE.match?(stem)
          parts = stem.split("/", -1)
          parts.map! { |part| part.split("_").each(&:capitalize!).join }
        else
          parts = stem.split("/")
          parts.map! { |part| ActiveSupport::Inflector.camelize(part) }
        end
        parts.join("::")
      end

      # Top-level public method definitions of a helper, skipping server_only
      # blocks and methods defined after `private` / `protected`.
      def public_defs(statements, names = [])
        return names unless statements.is_a?(Prism::StatementsNode)

        visible = true
        statements.body.each do |stmt|
          case stmt
          when Prism::ModuleNode
            public_defs(stmt.body, names)
          when Prism::DefNode
            names << stmt.name if visible && stmt.receiver.nil?
          when Prism::CallNode
            next if stmt.receiver

            case stmt.name
            when :private, :protected then visible = false if stmt.arguments.nil?
            when :public then visible = true if stmt.arguments.nil?
            when :browser_only, :client_only then public_defs(stmt.block.body, names) if stmt.block && visible
            end
          end
        end
        names
      end

      # Never leak host build-machine paths into public instant_record.manifest.json.
      def manifest_migration_label(file)
        if file.start_with?(@source_root_prefix)
          file.delete_prefix(@source_root_prefix)
        else
          "db/migrate/#{File.basename(file)}"
        end
      end

      def format_errors(errors)
        header = "Local-first island reachability check failed (#{errors.size} #{errors.size == 1 ? 'error' : 'errors'}):"
        ([header] + errors.map { |err| "  - #{err}" }).join("\n")
      end
    end
  end
end
