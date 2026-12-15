require "digest"
require "fileutils"
require "json"
require "pathname"
require_relative "app_stage"
require_relative "browser_migrations"
require_relative "entry_builder"
require_relative "gem_vendor"
require_relative "manifest"
require_relative "runner"
require_relative "schema_lock"
require_relative "source_pages"
require_relative "static_linter"
require_relative "toolchain"
require_relative "wasm_tree"
require_relative "../shell"
require_relative "../trace/schema_extractor"

module InstantRecord
  class Compiler
    # Build the compiled browser app: Rails source -> seams -> Roundhouse -> Spinel -> wasm -> web/dist.
    class WasmBuild
      WASM_OPT_LEVEL = "-Oz"
      # Two rounds in one process. One round alone compresses worse.
      WASM_OPT_PASSES = %w[-Os -Oz].freeze
      # A Ruby rescue is a setjmp, and every call inside a function that holds one is
      # wrapped. Inlining callees into it multiplies the wrapped calls: without this
      # flag the generated code is nearly twice the size.
      REACTOR_SIZE_CFLAGS = %w[-fno-inline].freeze
      SHELL_FORMAT = InstantRecord::Shell::FORMAT
      DEFAULT_SYNC_ENDPOINT = "http://127.0.0.1:3210/instant_record"
      SPINEL_PACKAGES = %w[json stringio zlib].freeze
      HOTWIRE_ASSETS = %w[turbo.min.js stimulus.min.js stimulus-loading.js].freeze
      CORE_PRELOAD_STYLES = %w[base ui mail].freeze

      REACTOR_EXPORTS = [
        "WasmBridge.handle_request",
        "WasmBridge.handle_sync",
        "WasmBridge.sync_plan",
        "WasmBridge.handle_stream",
        "WasmBridge.cursor",
        "WasmBridge.history",
        "WasmBridge.export_outbox",
        "WasmBridge.import_outbox",
        "WasmBridge.notices",
        "WasmBridge.branch_outbox",
        "WasmBridge.branch_replay"
      ].join(",").freeze

      PRECOMPRESS_JS = <<~'JS'
        const fs = require("fs"), path = require("path"), zlib = require("zlib");
        const params = { [zlib.constants.BROTLI_PARAM_QUALITY]: 11, [zlib.constants.BROTLI_PARAM_LGWIN]: 24 };
        for (const name of fs.readdirSync(process.argv[1], { recursive: true })) {
          const file = path.join(process.argv[1], String(name));
          if (!/\.(wasm|js|css|html|json|svg)$/.test(file) || !fs.statSync(file).isFile()) continue;
          const body = fs.readFileSync(file);
          if (body.length < 1024) continue;
          const size = { [zlib.constants.BROTLI_PARAM_SIZE_HINT]: body.length };
          fs.writeFileSync(file + ".br", zlib.brotliCompressSync(body, { params: { ...params, ...size } }));
          fs.writeFileSync(file + ".gz", zlib.gzipSync(body, { level: 9 }));
        }
      JS

      SQLITE_CFLAGS = %w[
        -Oz -DSQLITE_THREADSAFE=0 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_OMIT_SHARED_CACHE -DSQLITE_OMIT_WAL
        -DSQLITE_MAX_MMAP_SIZE=0 -DSQLITE_DEFAULT_SYNCHRONOUS=0 -DSQLITE_OMIT_DEPRECATED
        -DSQLITE_OMIT_PROGRESS_CALLBACK -DSQLITE_TEMP_STORE=2
        -DSQLITE_OMIT_UTF16 -DSQLITE_OMIT_AUTHORIZATION -DSQLITE_OMIT_COMPLETE
        -DSQLITE_OMIT_TRACE -DSQLITE_OMIT_TCL_VARIABLE -DSQLITE_OMIT_COMPILEOPTION_DIAGS
        -DSQLITE_OMIT_AUTOVACUUM -DSQLITE_OMIT_BLOB_LITERAL
        -DSQLITE_ENABLE_FTS5
      ].freeze

      WASI_CFLAGS = %w[
        --target=wasm32-wasip1
        -ffunction-sections
        -fdata-sections
        -D_WASI_EMULATED_MMAN
        -D_WASI_EMULATED_SIGNAL
        -D_WASI_EMULATED_PROCESS_CLOCKS
        -D_WASI_EMULATED_GETPID
      ].freeze

      WASM_OPT_FEATURES = %w[
        --enable-exception-handling
        --enable-bulk-memory
        --enable-nontrapping-float-to-int
        --enable-sign-ext
        --enable-mutable-globals
        --enable-reference-types
      ].freeze

      DEMO_MIGRATION_PLAN = {
        "version" => 1,
        "baseline" => 0,
        "migrations" => {},
        "history" => { "1" => "add-mail-tables" }
      }.freeze

      DEMO_SYNC_PARTITIONS = [
        {
          "path" => "/email",
          "partitionParam" => "inbox",
          "partitionDefault" => "support",
          "partitionKey" => "mailbox_id",
          "scopeParam" => "member",
          "scopeDefault" => "maya",
          "scopeHeader" => "X-Instant-Record-Member",
          "valid" => "^[a-z]{1,32}$",
          "lookupParams" => %w[before thread],
          "preloadBefore" => { "idParam" => "before", "atParam" => "at", "type" => "MailEntry", "limit" => 50 },
          "shellPath" => "/email/shell"
        }
      ].freeze

      HOTWIRE_GEMS = %w[turbo-rails stimulus-rails].freeze
      CONTROLLER_CONFIG_FILES = %w[config/importmap.rb config/application.rb].freeze
      DIGEST_READ_CHUNK = 65_536
      DIGEST_READ_MODE = "rb".freeze
      PYC_SUFFIX = ".pyc".freeze
      ROOT_SLASH = "/".freeze
      NULL_BYTE = "\0".freeze
      private_constant :HOTWIRE_GEMS, :CONTROLLER_CONFIG_FILES, :DIGEST_READ_CHUNK,
                       :DIGEST_READ_MODE, :PYC_SUFFIX, :ROOT_SLASH, :NULL_BYTE

      attr_reader :workspace, :gem_root, :pipeline_dir, :build_dir, :toolchain, :runner

      def initialize(
        workspace:,
        gem_root:,
        toolchain:,
        app_source: nil,
        models: [],
        sync_windows: nil,
        endpoint: nil,
        mount_path: nil,
        baseline: nil,
        migration_paths: nil,
        island: nil,
        overrides: nil,
        shell_snapshot: nil,
        build_dir: nil,
        out: $stdout
      )
        @workspace = File.expand_path(workspace.to_s)
        @gem_root = File.expand_path(gem_root.to_s)
        @pipeline_dir = File.join(@gem_root, "compiled/pipeline")
        @build_dir = File.expand_path((build_dir || File.join(@workspace, ".build")).to_s)
        @toolchain = Toolchain.load(toolchain)
        @app_source = app_source ? File.expand_path(app_source.to_s) : nil
        @demo = @app_source.nil?
        @source_root = @app_source || File.join(@gem_root, "demo")
        @models = models
        @sync_windows = sync_windows
        @endpoint = (endpoint || ENV.fetch("SYNC_ENDPOINT", DEFAULT_SYNC_ENDPOINT)).to_s.sub(%r{/+\z}, "")
        @mount_path = (mount_path && !mount_path.to_s.empty?) ? mount_path.to_s.sub(%r{/+\z}, "") : "/instant_record"
        @baseline = baseline
        @migration_paths = migration_paths
        @island = island
        @overrides = overrides
        @shell_snapshot = shell_snapshot.nil? ? ENV.fetch("INSTANT_RECORD_SHELL_SNAPSHOT", "") : shell_snapshot.to_s
        @runner = Runner.new(build_dir: @build_dir)
        @out = out
      end

      def run
        FileUtils.mkdir_p(@build_dir)
        FileUtils.mkdir_p(@toolchain.fetch("CACHE"))
        ensure_schema_lock

        stamp = File.join(@build_dir, "stamp")
        wanted = input_digest
        output = File.join(@workspace, "web/dist")
        if build_current?(stamp, wanted, output)
          @out.puts "build is current"
          return Pathname(output)
        end
        File.delete(stamp) if File.exist?(stamp)

        path_env = spinel_path_env

        emitted = emit_tree(native: false)
        sqlite = sqlite_library
        flags = @runner.run(["spin", "flags"], cwd: emitted[:tree], env: path_env).split
        wasm = compile_reactor(emitted[:tree], flags, sqlite, path_env)
        final = optimize_wasm(emitted[:tree], wasm)

        dist, digest = build_web_site(emitted, final, wanted)
        swap_dist(dist, output)

        @out.puts "built web/dist with app-#{digest}.wasm (#{File.size(final)} bytes)"
        File.write(stamp, wanted)
        Pathname(output)
      end

      # Steps 1 to 3, shared with NativeBuild: staged app, Roundhouse emit, and
      # single-threaded tree with its Wasm reactor entry.
      def emit_tree(native: false)
        @toolchain.check!
        refuse_other_web_modules unless native
        FileUtils.mkdir_p(@build_dir)
        app = File.join(@build_dir, "app-src")
        emit = File.join(@build_dir, "emit")
        tree = File.join(@build_dir, "wasm-tree")

        stage = stage_app(app, native: native)
        manifest = stage.manifest
        stamp_toolchain(manifest)
        plan = resolve_migration_plan(stage)
        vendor_and_lint(app, native: native)
        emit_roundhouse(app, emit)

        shell_fingerprint = InstantRecord::Shell.fingerprint(
          models: EntryBuilder.app_models(manifest: manifest, models: @models, none: native),
          schema_path: File.join(@source_root, "db/schema.rb")
        )
        build_wasm_tree(
          app: app,
          emit: emit,
          tree: tree,
          manifest: manifest,
          plan: plan,
          shell_fingerprint: shell_fingerprint,
          native: native
        )

        { app: app, emit: emit, tree: tree, plan: plan, manifest: manifest, shell_fingerprint: shell_fingerprint }
      end

      private

      def ensure_schema_lock
        return if @demo || File.file?(SchemaLock.path(@app_source))

        analysis = AppStage.analyze(
          source: @source_root,
          island: @island,
          overrides: @overrides,
          models: @models,
          migration_paths: @migration_paths
        )
        SchemaLock.write!(
          root: @app_source,
          baseline: @baseline,
          migration_paths: @migration_paths,
          only_files: analysis.manifest.island? ? analysis.trace.migrations : nil
        )
      end

      def build_current?(stamp, wanted, output)
        File.file?(stamp) && File.read(stamp) == wanted && File.file?(File.join(output, "index.html"))
      end

      def stage_app(app, native:)
        AppStage.stage(
          source: @source_root,
          target: app,
          native: native,
          island: @island,
          overrides: @overrides,
          models: @demo ? nil : @models,
          sync_windows: @sync_windows,
          migration_paths: @migration_paths,
          overlay_dir: @demo ? File.join(@pipeline_dir, "demo") : nil,
          manifest_path: File.join(@build_dir, Manifest::FILENAME)
        )
      end

      def stamp_toolchain(manifest)
        manifest.data["toolchain"] = @toolchain.identity
        File.write(File.join(@build_dir, Manifest::FILENAME), manifest.to_json)
      end

      def resolve_migration_plan(stage)
        return DEMO_MIGRATION_PLAN if @demo

        only_files = stage.manifest.island? ? stage.trace.migrations : nil
        verify_schema_lock!(only_files: only_files)
        plan = BrowserMigrations.plan(
          root: @app_source,
          baseline: @baseline,
          migration_paths: @migration_paths,
          only_files: only_files
        )
        File.write(File.join(@build_dir, "browser-migrations.json"), JSON.generate(plan))
        plan
      end

      def verify_schema_lock!(only_files: nil)
        return unless File.file?(SchemaLock.path(@app_source))

        lock_report = SchemaLock.verify(
          root: @app_source,
          baseline: @baseline,
          migration_paths: @migration_paths,
          models: @models,
          only_files: only_files
        )
        raise BuildError, "Schema lockfile verification failed:\n#{lock_report}" unless lock_report.ok?
      end

      def vendor_and_lint(app, native:)
        vendor = GemVendor.new(
          gem_src: @gem_root,
          app_dir: app,
          demo: @demo,
          target: native ? :native : :wasm
        )
        vendor.run
        StaticLinter.check!(app, staged: true, server_only_constants: vendor.server_only_constants)
      end

      def emit_roundhouse(app, emit)
        clean(emit)
        @runner.run([@toolchain.fetch("ROUNDHOUSE_BIN"), "--target", "spinel", "-o", emit, app], log: "emit.log")
        version_controller_urls(app, emit)
        disable_jemalloc(emit)
      end

      def build_wasm_tree(app:, emit:, tree:, manifest:, plan:, shell_fingerprint:, native: false)
        clean(tree)
        EntryBuilder.write_wasm_entry(
          none: native,
          emit_dir: emit,
          demo: @demo,
          manifest: manifest,
          models: @models,
          sync_windows: @sync_windows,
          endpoint: @endpoint,
          mount_path: @mount_path,
          migration_plan: plan,
          pipeline_dir: @pipeline_dir,
          app_dir: app,
          shell_fingerprint: shell_fingerprint
        )
        WasmTree.build(source: emit, target: tree, demo: @demo)
      end

      def clean(path)
        expanded = File.expand_path(path)
        raise BuildError, "Refusing to clean outside #{@build_dir}: #{expanded}" unless path_within?(expanded, @build_dir)

        FileUtils.rm_rf(expanded)
      end
    end
  end
end

require_relative "wasm_build/input_digest"
require_relative "wasm_build/compilation"
require_relative "wasm_build/site_assets"
