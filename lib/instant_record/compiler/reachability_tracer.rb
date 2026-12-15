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

      def categorize(rel)
        STAGED_DIRS.each { |kind, dir| @staged[kind] << rel if rel.start_with?(dir) }
      end

      def enqueue(rel)
        @queue << rel unless @visited.include?(rel)
      end

      def enqueue_if_exists(rel)
        enqueue(rel) if safe_source_file?(rel)
      end

      def format_errors(errors)
        header = "Local-first island reachability check failed (#{errors.size} #{errors.size == 1 ? 'error' : 'errors'}):"
        ([header] + errors.map { |err| "  - #{err}" }).join("\n")
      end
    end
  end
end

require_relative "reachability_tracer/visitors"
require_relative "reachability_tracer/file_visitor"
require_relative "reachability_tracer/indexing"
require_relative "reachability_tracer/resolution"
require_relative "reachability_tracer/paths_and_migrations"
