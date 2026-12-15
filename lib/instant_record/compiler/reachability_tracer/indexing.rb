module InstantRecord
  class Compiler
    class ReachabilityTracer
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
    end
  end
end
