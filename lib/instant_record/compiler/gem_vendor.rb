require "fileutils"
require "prism"
require_relative "ast_lowerer"
require_relative "host_adapters"
require_relative "runner"
require_relative "static_linter"

module InstantRecord
  class Compiler
    # Vendors the instant_record gem's Ruby into the staged app's lib/, installs
    # the target's swappable host-adapter module, and runs the Prism AST lowering
    # pass (stripping `server_only`, unwrapping `browser_only`/`client_only`,
    # folding `InstantRecord.browser?`, and unnesting `Syncable`).
    class GemVendor
      COPY = %w[
        lib/instant_record.rb
        lib/instant_record/version.rb
        lib/instant_record/host.rb
        lib/instant_record/configuration.rb
        lib/instant_record/runtime_scoped.rb
        lib/instant_record/inertia.rb
        lib/instant_record/read_tracker.rb
        lib/instant_record/sync_actions.rb
        lib/instant_record/syncable.rb
        lib/instant_record/outbox_mutation.rb
        lib/instant_record/sync_metadata.rb
        lib/instant_record/sync_partition.rb
        lib/instant_record/hlc.rb
        lib/instant_record/sync_notice.rb
        lib/instant_record/write_status.rb
        lib/instant_record/write_status_part.rb
        lib/instant_record/sync_window.rb
        lib/instant_record/client.rb
        lib/instant_record/client/rebaser.rb
        lib/instant_record/client/transport.rb
        lib/instant_record/client/notifier.rb
        lib/instant_record/branch.rb
        lib/instant_record/native/node.rb
        lib/instant_record/native/node/writer.rb
        lib/instant_record/native/screen.rb
        lib/instant_record/native/screen/components.rb
        lib/instant_record/native/screen/bars_and_navigation.rb
        lib/instant_record/native/screen/controls.rb
        lib/instant_record/native/screen/media_and_data.rb
        lib/instant_record/native/screen/containers_and_presentations.rb
        lib/instant_record/native/screen/graphics.rb
        lib/instant_record/native/screen/motion_and_local_state.rb
        lib/instant_record/native/widget_kit.rb
        lib/instant_record/native/widget_kit/metric_tiles.rb
        lib/instant_record/native/widget_kit/list_tiles.rb
        lib/instant_record/native/widget_kit/time_and_info_tiles.rb
        lib/instant_record/native/widget_kit/parts.rb
      ].freeze

      CHANGE_MODEL = "app/models/instant_record/change.rb".freeze
      OPTIONAL_HELPERS = %w[
        app/helpers/instant_record/sync_notices_helper.rb
        app/helpers/instant_record/native_helper.rb
      ].freeze
      OPTIONAL_VIEWS = %w[
        app/views/instant_record/sync_notices/_notices.html.erb
        app/views/instant_record/write_statuses/_write_status.html.erb
      ].freeze
      LOWERED_DIRS = %w[app/models/ app/controllers/ app/helpers/ app/screens/ lib/instant_record/].freeze
      private_constant :CHANGE_MODEL, :OPTIONAL_HELPERS, :OPTIONAL_VIEWS, :LOWERED_DIRS

      COPY_DIRS = COPY.map { |rel| File.dirname(rel) }.uniq.freeze

      SQLITE_DATABASE_YML = <<~YAML
        default: &default
          adapter: sqlite3
          database: storage/development.sqlite3

        development:
          <<: *default

        production:
          <<: *default
      YAML

      attr_reader :adapter, :server_only_constants

      def self.excluded_dirs_by_prefix(prefixes = StaticLinter::NON_COMPILED_PREFIXES)
        prefixes.each_with_object({}) do |prefix, map|
          trimmed = prefix.gsub(%r{\A/+|/+\z}, "")
          next if trimmed.empty?

          parent, slash, child = trimmed.rpartition("/")
          (map[parent + slash] ||= {})[child] = true
        end.transform_values(&:freeze).freeze
      end
      private_class_method :excluded_dirs_by_prefix

      EXCLUDED_DIRS_BY_PREFIX = excluded_dirs_by_prefix
      TOP_LEVEL_EXCLUDED_DIRS = (EXCLUDED_DIRS_BY_PREFIX[""] || {}.freeze)
      LIB_EXCLUDED_DIRS = (EXCLUDED_DIRS_BY_PREFIX["lib/"] || {}.freeze)
      CONTRACT_MARKER = "contract".freeze
      NUL_BYTE = "\0".freeze
      private_constant :EXCLUDED_DIRS_BY_PREFIX, :TOP_LEVEL_EXCLUDED_DIRS, :LIB_EXCLUDED_DIRS, :CONTRACT_MARKER, :NUL_BYTE

      def self.vendor(gem_src:, app_dir:, demo: false, target: :wasm, adapter: nil)
        new(gem_src: gem_src, app_dir: app_dir, demo: demo, target: target, adapter: adapter).run
      end

      def initialize(gem_src:, app_dir:, demo: false, target: :wasm, adapter: nil)
        @gem = gem_src.to_s
        @app = app_dir.to_s
        @demo = demo
        @adapter = HostAdapters.for(adapter || target)
        @server_only_constants = {}
      end

      def run
        if standard_base_adapter?
          run_standard_pipeline
        else
          run_custom_adapter_pipeline
        end
        COPY.length + 1
      end

      private

      def standard_base_adapter?
        @adapter.is_a?(HostAdapters::Base) &&
          %i[install adapt_compiled_mutate_signatures adapt_sync_actions].all? do |name|
            @adapter.method(name).owner == HostAdapters::Base
          end
      rescue NameError
        false
      end

      # Loads, adapts and unnests the gem's Ruby in memory, so each file is read
      # from `@gem`, inspected by StaticLinter, lowered and written to `@app` once.
      def run_standard_pipeline
        prepare_staged_lib
        prepare_staged_concerns
        write_sqlite_database_yml

        gem_sources = load_adapted_gem_sources
        install_signatures
        OPTIONAL_VIEWS.each { |rel| copy_optional_gem_file(rel) }

        demo_ruby, view_ruby = HostAdapters::Demo.apply_staged(app_dir: @app, defer_ruby_writes: true) if @demo
        demo_ruby ||= {}

        # The demo's own walk of app/views has already read its Ruby.
        skip = view_ruby ? { **gem_sources, "app/views" => true } : gem_sources
        app_sources = scan_app_ruby_sources(skip).merge(view_ruby || {}, demo_ruby)

        collect_server_only_constants({ **gem_sources, **app_sources })

        lower_and_write_gem_sources(gem_sources)
        lower_and_write_app_sources(app_sources, dirty_rels: demo_ruby)
      end

      # For an adapter with an `install` of its own, which edits files on disk.
      def run_custom_adapter_pipeline
        copy_gem_files
        @adapter.install(gem_src: @gem, app_dir: @app)
        unnest_syncable_concern
        write_sqlite_database_yml
        HostAdapters::Demo.apply(app_dir: @app) if @demo

        sources = scan_app_ruby_sources
        collect_server_only_constants(sources)
        lower_and_write_app_sources(sources)
      end

      def ensure_dir(path)
        FileUtils.mkdir_p(path) unless File.directory?(path)
      end

      def read_gem_file(rel) = File.binread("#{@gem}/#{rel}")

      def read_gem_ruby(rel) = read_gem_file(rel).force_encoding(Encoding::UTF_8)

      # Writes into a directory that already stands.
      def write_app_file(rel, bytes) = File.binwrite("#{@app}/#{rel}", bytes)

      def prepare_staged_lib
        FileUtils.rm_rf("#{@app}/lib/instant_record")
        [*COPY_DIRS, File.dirname(CHANGE_MODEL)].each { |dir| ensure_dir("#{@app}/#{dir}") }
      end

      def prepare_staged_concerns
        ensure_dir("#{@app}/app/models/concerns")
        FileUtils.rm_rf("#{@app}/app/models/concerns/instant_record")
      end

      def load_adapted_gem_sources
        sources = COPY.to_h do |rel|
          case rel
          when "lib/instant_record/host.rb"
            File.stat("#{@gem}/#{rel}")
            [rel, @adapter.host_source]
          when "lib/instant_record/runtime_scoped.rb"
            File.stat("#{@gem}/#{rel}")
            [rel, HostAdapters::RUNTIME_SCOPED_SEAM]
          when "lib/instant_record/syncable.rb"
            ["app/models/concerns/syncable.rb", AstLowerer.unnest_syncable(read_gem_ruby(rel))]
          when "lib/instant_record.rb"
            [rel, @adapter.adapt_compiled_mutate_source(read_gem_ruby(rel))]
          when "lib/instant_record/sync_actions.rb"
            [rel, @adapter.adapt_sync_actions_source(read_gem_ruby(rel), rel: rel)]
          else
            [rel, read_gem_file(rel)]
          end
        end

        sources["lib/instant_record/native.rb"] = HostAdapters::NATIVE_SEAM
        sources[CHANGE_MODEL] = read_gem_file(CHANGE_MODEL)
        OPTIONAL_HELPERS.each do |rel|
          next unless File.file?("#{@gem}/#{rel}")

          ensure_dir("#{@app}/#{File.dirname(rel)}")
          sources[rel] = read_gem_file(rel)
        end
        sources
      end

      def install_signatures
        ensure_dir("#{@app}/sig/instant_record")
        @adapter.signatures.each do |rbs|
          rel = "sig/instant_record/#{rbs}"
          write_app_file(rel, read_gem_file(rel))
        end
      end

      def copy_gem_files
        prepare_staged_lib
        [*COPY, CHANGE_MODEL].each { |rel| write_app_file(rel, read_gem_file(rel)) }
        [*OPTIONAL_HELPERS, *OPTIONAL_VIEWS].each { |rel| copy_optional_gem_file(rel) }
      end

      def copy_optional_gem_file(rel)
        return unless File.file?("#{@gem}/#{rel}")

        ensure_dir("#{@app}/#{File.dirname(rel)}")
        write_app_file(rel, read_gem_file(rel))
      end

      def unnest_syncable_concern
        path = "#{@app}/lib/instant_record/syncable.rb"
        unnested = AstLowerer.unnest_syncable(File.read(path, encoding: Encoding::UTF_8))

        prepare_staged_concerns
        write_app_file("app/models/concerns/syncable.rb", unnested)
        File.delete(path)
      end

      def write_sqlite_database_yml
        ensure_dir("#{@app}/config")
        write_app_file("config/database.yml", SQLITE_DATABASE_YML)
      end

      # The app's Ruby files by relative path, without the files and directories
      # that are keys of `skip`.
      def scan_app_ruby_sources(skip = {})
        sources = {}
        walk_staged_ruby(@app, "", skip, sources) if File.directory?(@app)
        sources
      end

      def walk_staged_ruby(dir, prefix, skip, sources)
        excluded_dirs = EXCLUDED_DIRS_BY_PREFIX[prefix]

        Dir.each_child(dir) do |entry|
          next if entry.start_with?(".") || excluded_dirs&.key?(entry)

          rel = "#{prefix}#{entry}"
          next if skip.key?(rel)

          full = "#{dir}/#{entry}"
          if entry.end_with?(".rb") && File.file?(full)
            sources[rel] = File.binread(full)
          elsif File.lstat(full).directory?
            walk_staged_ruby(full, "#{rel}/", skip, sources)
          end
        end
      end

      def collect_server_only_constants(sources)
        @server_only_constants = StaticLinter.collect_server_only_constants_from_sources(sources.sort_by(&:first))
      end

      def lower_and_write_gem_sources(gem_sources)
        gem_sources.each do |rel, raw|
          output = rel == "lib/instant_record.rb" ? raw : lower_source(rel, normalize_source_encoding(raw))
          write_app_file(rel, output)
        end
      end

      def lower_and_write_app_sources(app_sources, dirty_rels: {})
        app_sources.each do |rel, raw|
          lowered = rel.start_with?(*LOWERED_DIRS)
          dirty = dirty_rels.key?(rel)
          next unless lowered || dirty

          source = normalize_source_encoding(raw)
          output = lowered ? lower_source(rel, source) : source
          write_app_file(rel, output) if dirty || output != source
        end
      end

      def lower_source(rel, source)
        output = AstLowerer.lower(source, runtime: :client, rewrite_syncable_include: rel.start_with?("app/models/"))
        rel.start_with?("app/screens/") ? strip_native_contracts(output) : output
      end

      def normalize_source_encoding(raw)
        return raw if raw.encoding == Encoding::UTF_8 && raw.valid_encoding?

        utf8 = raw.frozen? ? raw.dup : raw
        utf8.force_encoding(Encoding::UTF_8)
        return utf8 if utf8.valid_encoding?

        utf8.force_encoding(Encoding::BINARY)
      end

      # Remove class-level `contract ... do ... end` declarations from staged
      # app/screens files before Roundhouse/Spinel compile them, preserving line
      # counts so `#line` diagnostics in generated C remain exact.
      def strip_native_contracts(source)
        if source.encoding.ascii_compatible? && !source.include?(NUL_BYTE) && !source.include?(CONTRACT_MARKER)
          return source
        end

        parsed = Prism.parse(source)
        return source unless parsed.success?

        calls = contract_calls(parsed.value)
        return source if calls.empty?

        edits = calls.map do |call|
          location = call.location
          AstLowerer::Edit.new(
            start_offset: location.start_offset,
            end_offset: location.end_offset,
            replacement: "\n" * location.slice.b.count("\n")
          )
        end
        AstLowerer.apply_edits(source, edits)
      end

      # The `contract` calls standing directly in a class body, in source order.
      # A call anywhere else (top level, module body, method) is not one.
      def contract_calls(node)
        case node
        when Prism::ProgramNode
          contract_calls(node.statements)
        when Prism::StatementsNode
          node.body.flat_map { |stmt| contract_calls(stmt) }
        when Prism::ModuleNode
          contract_calls(node.body)
        when Prism::ClassNode
          return [] unless node.body.is_a?(Prism::StatementsNode)

          node.body.body.flat_map { |stmt| contract_call?(stmt) ? [stmt] : contract_calls(stmt) }
        else
          []
        end
      end

      def contract_call?(node)
        node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name == :contract
      end
    end
  end
end
