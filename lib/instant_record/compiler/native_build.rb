require "fileutils"
require "pathname"
require "rbconfig"
require_relative "entry_builder"
require_relative "kotlin_codegen"
require_relative "native_contracts"
require_relative "runner"
require_relative "swift_codegen"
require_relative "toolchain"
require_relative "wasm_build"

module InstantRecord
  class Compiler
    # Build the compiled app as a native static library (plus screenless host
    # binary and Fiddle-loadable shared library for this machine, or
    # cross-compiled libraries for iOS).
    class NativeBuild
      CACHE_SCHEMA_VERSION = 1
      TARGETS = %w[iphonesimulator iphoneos].freeze
      ENTRIES = (WasmBuild::REACTOR_EXPORTS.split(",").map { |name| name.split(".")[1] } + %w[render action open routes]).freeze
      CFLAGS = %w[-O2 -Wno-all -ffp-contract=off -DSP_INT_OVERFLOW_MODE_RAISE].freeze
      SQLITE_CFLAGS = %w[-O2 -DSQLITE_THREADSAFE=0 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_DBPAGE_VTAB].freeze
      RUNTIME_CFLAGS = %w[-O2 -Wno-all -ffunction-sections -fdata-sections -ffp-contract=off].freeze
      PACKAGES = WasmBuild::SPINEL_PACKAGES
      IOS_MINIMUM = "17.0"

      def self.shared_library_name
        darwin? ? "libinstant_record_app.dylib" : "libinstant_record_app.so"
      end

      def self.darwin?
        RbConfig::CONFIG["host_os"].to_s.match?(/darwin/i)
      end

      # Fields of a screen's node that Spinel did not type as a hash of strings.
      # One loose hash anywhere in the app loosens the struct field for every screen.
      def self.loose_node_fields(generated)
        struct = generated[/^struct sp_InstantRecord__Native__Node_s \{(.*?)^\}/m, 1]
        return [] unless struct

        struct.scan(/(\w+) \* ?iv_(link_params|args|props);/).filter_map do |kind, name|
          name unless kind == "sp_StrStrHash"
        end
      end

      # Lines of app/screens where Spinel already knows a hash has the wrong type.
      def self.certain_type_errors(generated)
        found = []
        place = ""
        generated.each_line(chomp: true) do |line|
          if line.start_with?("#line ")
            place = line
          elsif line.include?("(expected Hash)") && line.include?('sp_raise_cls("TypeError"')
            match = place.match(/\A#line (\d+) "(?:app-src\/)?(app\/screens\/[^"]+)"/)
            next unless match

            location = "#{match[2]}:#{match[1]}"
            found << location unless found.include?(location)
          end
        end
        found
      end

      def self.makefile_list(spinel_home, name)
        makefile = File.read(File.join(spinel_home, "Makefile"))
        match = makefile.match(/^#{Regexp.escape(name)} = (.+)$/)
        raise BuildError, "Spinel's Makefile has no #{name}" unless match

        match[1].split
      end

      def initialize(
        workspace:,
        gem_root:,
        toolchain:,
        app_source: nil,
        models: [],
        sync_windows: nil,
        endpoint: nil,
        mount_path: nil,
        target: nil,
        baseline: nil,
        migration_paths: nil,
        island: nil,
        overrides: nil,
        swift_out: nil,
        kotlin: false,
        kotlin_out: nil,
        kotlin_package: "dev.instantrecord.contracts",
        out: $stdout
      )
        @workspace = File.expand_path(workspace.to_s)
        @gem_root = File.expand_path(gem_root.to_s)
        @pipeline_dir = File.join(@gem_root, "compiled/pipeline")
        @toolchain = Toolchain.load(toolchain)
        @app_source = app_source ? File.expand_path(app_source.to_s) : nil
        @demo = @app_source.nil?
        @source_root = @app_source || File.join(@gem_root, "demo")
        @models = models
        @sync_windows = sync_windows
        @endpoint = strip_trailing_slashes(endpoint)
        @mount_path = strip_trailing_slashes(mount_path)
        @target = normalize_target(target)
        @build_dir = File.join(@workspace, *[".build-native", @target].compact)
        @baseline = baseline
        @migration_paths = migration_paths
        @island = island
        @overrides = overrides
        @swift_out = swift_out ? File.expand_path(swift_out.to_s) : nil
        @kotlin = !!kotlin || !kotlin_out.nil?
        @kotlin_out = kotlin_out ? File.expand_path(kotlin_out.to_s) : nil
        @kotlin_package = kotlin_package.to_s
        @runner = Runner.new(build_dir: @build_dir)
        @out = out
      end

      def run
        @file_digests = {}
        @dir_header_digests = {}
        FileUtils.mkdir_p(@build_dir)
        FileUtils.mkdir_p(object_cache_dir)

        generate_contracts

        spinel_home
        @cc, @toolchain_identity = resolve_compiler

        tree = emit_native_tree
        out_dir = File.join(tree, "build")

        app_c = compile_to_c(tree, out_dir)
        check_generated_c!(app_c)

        includes = compiler_includes(out_dir)
        objects = compile_objects(includes, app_c, out_dir)

        if @target
          runtime = File.join(@build_dir, "libspinel_rt.a")
          objects.concat(cross_runtime(runtime))
        else
          objects.concat(host_package_objects)
        end

        library = archive_library(objects)

        if @target
          @out.puts "built #{library} and #{runtime} for #{@target}"
          return Pathname(@build_dir)
        end

        host = link_host_binary(includes, library)
        shared = link_shared_library(library)

        @out.puts "built #{library}, #{shared} and #{host} (#{File.size(host)} bytes)"
        Pathname(@build_dir)
      end

      def generate_contracts
        screens_dir = File.join(@source_root, "app/screens")
        contracts = NativeContracts.extract_dir(screens_dir)
        return [] if contracts.empty?

        generated_dir = File.join(@build_dir, "generated")
        FileUtils.mkdir_p(generated_dir)

        write_contract_output(
          generated_dir: generated_dir,
          filename: "InstantRecordContracts.swift",
          source: SwiftCodegen.generate(contracts),
          extra_out: @swift_out,
          count: contracts.size
        )

        if @kotlin
          write_contract_output(
            generated_dir: generated_dir,
            filename: "InstantRecordContracts.kt",
            source: KotlinCodegen.generate(contracts, package: @kotlin_package),
            extra_out: @kotlin_out,
            count: contracts.size
          )
        end

        contracts
      end

      private

      def write_contract_output(generated_dir:, filename:, source:, extra_out:, count:)
        path = File.join(generated_dir, filename)
        File.write(path, source)
        if extra_out && extra_out != path
          FileUtils.mkdir_p(File.dirname(extra_out))
          File.write(extra_out, source)
        end
        @out.puts "wrote #{path} (#{count} contracts)"
      end

      def spinel_home
        @toolchain.fetch("SPINEL_HOME")
      end

      def sqlite_src
        @toolchain.fetch("SQLITE_SRC")
      end

      def host_runtime_archive
        File.join(spinel_home, "lib/libspinel_rt.a")
      end

      def strip_trailing_slashes(value)
        return nil unless value

        str = value.to_s
        str.empty? ? nil : str.sub(%r{/+\z}, "")
      end

      def normalize_target(target)
        return nil if target.nil? || target.to_s.empty?

        value = target.to_s
        return value if TARGETS.include?(value)

        raise ArgumentError, "Unknown target #{value}. Leave it out for this machine, or use #{TARGETS.join(' or ')}."
      end
    end
  end
end

require_relative "native_build/compilation"
require_relative "native_build/object_cache"
require_relative "native_build/cross_runtime"
