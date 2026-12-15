require "pathname"
require "prism"
require "set"
require_relative "ast_lowerer"
require_relative "fast_visitor"
require_relative "runner"

module InstantRecord
  class Compiler
    # Fast pre-Spinel Prism static AOT / 32-bit linter.
    #
    # Catches the three silent/slow AOT failure classes before Roundhouse or
    # Spinel run (and in `instant_record:doctor`):
    #
    # 1. `integer_overflow`: integer literals and constant expressions exceeding
    #    signed 32-bit / 31-bit-magnitude range (-2_147_483_648..2_147_483_647),
    #    which raise RangeError under `-DSP_INT_OVERFLOW_MODE_RAISE`.
    # 2. `untyped_screen_hash`: untyped empty `{}` (or `Hash.new`) passed to
    #    `params:`, `args:`, or `props:` (or defaulted/assigned there) inside
    #    `InstantRecord::Native::Screen` subclasses / `app/screens/`.
    # 3. `server_only_constant`: references from shared / `browser_only` /
    #    `client_only` code to constants defined only inside `server_only`
    #    blocks (or server-only gem constants).
    class StaticLinter
      INT32_MAX = (1 << 31) - 1 #  2_147_483_647 (31 magnitude bits)
      INT32_MIN = -(1 << 31)    # -2_147_483_648
      INT32_RANGE = (INT32_MIN..INT32_MAX)

      SCREEN_HASH_KEYS = %i[params args props].freeze
      SCREEN_HASH_SETTERS = %i[link_params= args= props=].freeze
      SCREEN_HASH_IVARS = %i[@link_params @args @props].freeze

      BYTE_MULTIPLIERS = {
        kilobyte: 1024, kilobytes: 1024, kb: 1024,
        megabyte: 1024**2, megabytes: 1024**2, mb: 1024**2,
        gigabyte: 1024**3, gigabytes: 1024**3, gb: 1024**3,
        terabyte: 1024**4, terabytes: 1024**4, tb: 1024**4,
        petabyte: 1024**5, petabytes: 1024**5, pb: 1024**5
      }.freeze

      SERVER_ONLY_GEM_CONSTANTS = Set.new(%w[
        InstantRecord::Engine
        InstantRecord::Files
        InstantRecord::FileStore
        InstantRecord::MutationApplier
        InstantRecord::AppliedMutation
        InstantRecord::SyncScope
        InstantRecord::Inertia::Renderer
        InstantRecord::CompiledSite
        InstantRecord::Compiler
      ]).freeze

      NON_COMPILED_PREFIXES = %w[
        db/
        test/
        spec/
        tmp/
        vendor/
        node_modules/
        lib/tasks/
        lib/generators/
      ].freeze

      NON_COMPILED_FILES = Set.new(%w[
        Gemfile
        Rakefile
      ]).freeze

      # Where compiled code lives in a Rails app.
      RAILS_FOLDERS = %w[app/models app/controllers app/helpers app/screens config/routes].freeze
      RAILS_FILES = %w[config/application.rb config/routes.rb config/importmap.rb].freeze
      private_constant :RAILS_FOLDERS, :RAILS_FILES

      Diagnostic = Struct.new(:rule, :file, :line, :column, :message, keyword_init: true) do
        def to_s
          "#{file}:#{line}:#{column} [#{rule}] #{message}"
        end
      end

      Result = Struct.new(:files_checked, :diagnostics, keyword_init: true) do
        def ok? = diagnostics.empty?

        def to_s
          return "Static AOT lint passed (#{files_checked} files checked)." if ok?

          lines = ["Static AOT lint failed with #{diagnostics.size} issue(s) across #{files_checked} files:"]
          diagnostics.each { |d| lines << "  #{d}" }
          lines.join("\n")
        end
      end

      # Per-run lazy source & parse cache for a single file.
      class SourceEntry
        attr_reader :path, :rel, :bytes, :ascii_compat

        def initialize(path, rel, bytes, ascii_compat)
          @path = path
          @rel = rel
          @bytes = bytes
          @ascii_compat = ascii_compat
          @parsed = nil
        end

        def parsed
          @parsed ||= Prism.parse(@bytes)
        end
      end
      private_constant :SourceEntry

      def self.lint(root, staged: false, server_only_constants: nil, exclude: [], only_files: nil)
        new(root: root, staged: staged, server_only_constants: server_only_constants, exclude: exclude, only_files: only_files).run
      end

      def self.check!(root, staged: true, server_only_constants: nil, exclude: [], only_files: nil)
        result = lint(root, staged: staged, server_only_constants: server_only_constants, exclude: exclude, only_files: only_files)
        raise BuildError, result.to_s unless result.ok?

        result
      end

      # Collects constants defined strictly inside `server_only` blocks across a
      # directory tree before AstLowerer strips those blocks.
      def self.collect_server_only_constants(root, staged: true, exclude: [], only_files: nil)
        linter = new(root: root, staged: staged, exclude: exclude, only_files: only_files)
        files = linter.discover_files
        linter.scan_constant_definitions(files)
      end

      # Collects server-only constants directly from pre-loaded `[rel, source]`
      # pairs (in sorted relative-path order) without re-walking or re-reading disk.
      def self.collect_server_only_constants_from_sources(sources)
        linter = new(root: ".", staged: true)
        linter.scan_constant_definitions_from_sources(sources)
      end

      def initialize(root:, staged: false, server_only_constants: nil, exclude: [], only_files: nil)
        @root = File.expand_path(root.to_s)
        @root_prefix = @root == "/" ? "/" : "#{@root}/"
        @staged = staged
        @precollected_server_only = server_only_constants
        @exclude = Array(exclude).map { |entry| entry.to_s.sub(%r{\A/+}, "").sub(%r{/+\z}, "") }
        @only_files = only_files ? Set.new(Array(only_files).map { |entry| entry.to_s.sub(%r{\A/+}, "") }) : nil
      end

      def run
        files = discover_files
        entries = load_entries(files)

        server_only_defs = @precollected_server_only || collect_server_only_defs(entries)
        client_defs = collect_client_defs(entries, server_only_defs.keys + SERVER_ONLY_GEM_CONSTANTS.to_a)

        # Constant name => where it is defined, nil for a gem constant.
        server_only = {}
        server_only_defs.each do |name, loc|
          server_only[name] = loc unless client_defs.include?(name)
        end
        SERVER_ONLY_GEM_CONSTANTS.each do |name|
          server_only[name] ||= nil unless client_defs.include?(name)
        end

        so_leaf_syms = server_only.to_h { |name, _| [name.split("::").last.to_sym, true] }
        so_names = NameFilter.new(server_only.keys)

        diagnostics = []
        visitor = LintVisitor.new(diagnostics, server_only, so_leaf_syms)

        entries.each do |entry|
          rel = entry.rel
          in_screen_path = rel.start_with?("app/screens/") ||
                           rel == "lib/instant_record/native/screen.rb" ||
                           rel.start_with?("lib/instant_record/native/screen/") ||
                           rel == "lib/instant_record/native/widget_kit.rb" ||
                           rel.start_with?("lib/instant_record/native/widget_kit/") ||
                           rel == "lib/instant_record/native/node.rb" ||
                           rel.start_with?("lib/instant_record/native/node/")

          need_int = may_overflow_int?(entry)
          need_screen = may_have_untyped_screen_hash?(entry, in_screen_path)
          need_so = may_ref_server_only?(entry, so_names)
          next unless need_int || need_screen || need_so

          parsed = entry.parsed
          next unless parsed.success?

          visitor.lint_file(
            rel,
            parsed.value,
            in_screen_path: in_screen_path,
            need_int: need_int,
            need_screen: need_screen,
            need_so: need_so
          )
        end

        diagnostics.sort_by! { |d| [d.file, d.line, d.column, d.rule.to_s] } if diagnostics.length > 1
        Result.new(files_checked: entries.size, diagnostics: diagnostics)
      end

      def discover_files
        return [] unless File.directory?(@root)

        candidates =
          if @only_files
            @only_files
          elsif !@staged && rails_layout?
            # Raw Rails app root (used by `instant_record:doctor`): scan only
            # what enters compilation.
            rails_files
          else
            # Staged tree or standalone fixture directory.
            Dir.glob("**/*.rb", base: @root).reject { |rel| excluded_staged?(rel) }
          end

        filtered = @exclude.empty? ? candidates.to_a : candidates.reject { |rel| excluded_custom?(rel) }
        filtered.sort!
        paths = filtered.map { |rel| "#{@root_prefix}#{rel}" }
        @only_files ? paths.select { |path| File.file?(path) } : paths
      end

      def scan_constant_definitions(files)
        scan_constant_definitions_entries(load_entries(files))
      end

      def scan_constant_definitions_from_sources(sources)
        entries = sources.map do |rel, raw|
          bytes = raw.encoding == Encoding::BINARY ? raw : raw.b
          SourceEntry.new(rel, rel, bytes, ascii_compatible_source?(bytes))
        end
        scan_constant_definitions_entries(entries)
      end

      private

      def scan_constant_definitions_entries(entries)
        server_only_defs = collect_server_only_defs(entries)
        return server_only_defs if server_only_defs.empty?

        client_defs = collect_client_defs(entries, server_only_defs.keys)
        server_only_defs.reject { |name, _| client_defs.include?(name) }
      end

      def load_entries(files)
        files.map do |path|
          bytes = File.binread(path)
          SourceEntry.new(path, relative_path(path), bytes, ascii_compatible_source?(bytes))
        end
      end

      def rails_layout?
        RAILS_FOLDERS.any? { |dir| File.directory?(File.join(@root, dir)) } ||
          RAILS_FILES.any? { |file| File.file?(File.join(@root, file)) }
      end

      def rails_files
        in_folders = RAILS_FOLDERS.flat_map do |folder|
          Dir.glob("**/*.rb", base: File.join(@root, folder)).map { |rel| "#{folder}/#{rel}" }
        end
        in_folders + RAILS_FILES.select { |file| File.file?(File.join(@root, file)) }
      end

      def relative_path(path)
        if path.start_with?(@root_prefix)
          rel = path.byteslice(@root_prefix.bytesize, path.bytesize - @root_prefix.bytesize)
          unless rel.start_with?("./", "../") || rel.include?("/./") || rel.include?("/../") || rel.include?("//") || rel == "." || rel == ".."
            return rel
          end
        end
        Pathname(path).relative_path_from(Pathname(@root)).to_s
      end

      def excluded_staged?(rel)
        return true if NON_COMPILED_FILES.include?(rel)

        NON_COMPILED_PREFIXES.any? { |prefix| rel.start_with?(prefix) }
      end

      def excluded_custom?(rel)
        @exclude.any? { |entry| rel == entry || rel.start_with?("#{entry}/") }
      end
    end
  end
end

require_relative "static_linter/prefilters"
require_relative "static_linter/def_visitors"
require_relative "static_linter/lint_visitor"
require_relative "static_linter/lint_rules"
