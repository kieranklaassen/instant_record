module InstantRecord
  class Compiler
    class WasmBuild
      private

      def spinel_path_env
        {
          "PATH" => [@toolchain.join("SPINEL_HOME", "bin"), ENV.fetch("PATH", "")].join(File::PATH_SEPARATOR),
          "WASI_SDK" => @toolchain.fetch("WASI_SDK")
        }
      end

      def version_controller_urls(app, emit)
        controller_dir = File.join(app, "app/javascript/controllers")
        versions = {}
        each_js_file(controller_dir) { |name, file| versions[name] = short_file_digest(file) }
        return if versions.empty?

        CONTROLLER_CONFIG_FILES.each do |config|
          path = File.join(emit, config)
          next unless File.file?(path)

          source = File.read(path)
          updated = source
          versions.each do |name, version|
            asset = "/assets/controllers/#{name}"
            updated = updated.gsub(asset, "#{asset}?v=#{version}")
          end
          File.write(path, updated) if updated != source
        end
      end

      def disable_jemalloc(emit)
        toml = File.join(emit, "spin.toml")
        return unless File.file?(toml)

        config = File.read(toml)
        File.write(toml, config.gsub("\nallocator = \"jemalloc\"", "\n# allocator = \"jemalloc\"  (wasm build: no jemalloc)"))
      end

      def sqlite_library
        shim = File.join(@pipeline_dir, "sqlite/rh_shim.c")
        sqlite_src = @toolchain.fetch("SQLITE_SRC")
        inputs = [File.join(sqlite_src, "sqlite3.c"), @toolchain.join("WASI_SDK", "VERSION")].select { |path| File.file?(path) }
        key = Digest::SHA256.hexdigest(SQLITE_CFLAGS.join(" ") + File.read(shim) + inputs.map { |path| Digest::SHA256.file(path).hexdigest }.join)[0, 16]
        out = File.join(@toolchain.fetch("CACHE"), "sqlite-#{key}")
        archive = File.join(out, "libsqlite3.a")

        unless File.exist?(archive)
          FileUtils.mkdir_p(out)
          clang = @toolchain.join("WASI_SDK", "bin/clang")
          @runner.run([clang, *WASI_CFLAGS, *SQLITE_CFLAGS, "-c", File.join(sqlite_src, "sqlite3.c"), "-o", File.join(out, "sqlite3.o")])
          @runner.run([clang, *WASI_CFLAGS, WASM_OPT_LEVEL, "-I#{sqlite_src}", "-c", shim, "-o", File.join(out, "rh_shim.o")])
          partial = "#{archive}.#{Process.pid}"
          @runner.run([@toolchain.join("WASI_SDK", "bin/llvm-ar"), "rcs", partial, File.join(out, "sqlite3.o"), File.join(out, "rh_shim.o")])
          File.rename(partial, archive)
        end

        out
      end

      def compile_reactor(tree, flags, sqlite, path_env)
        build_subdir = File.join(tree, "build")
        FileUtils.mkdir_p(build_subdir)
        app_c = File.join(build_subdir, "app.c")
        wasm = File.join(build_subdir, "app.wasm")
        shim_c = File.join(@pipeline_dir, "reactor_shim.c")
        sqlite_src = @toolchain.fetch("SQLITE_SRC")

        @runner.run(
          [
            "spinel", "--target=wasm32-wasi", "-c",
            "--ext-init", "app_boot",
            "--ext-entry", REACTOR_EXPORTS,
            *flags,
            "main_wasm.rb", "-o", app_c
          ],
          cwd: tree,
          env: path_env.merge("CPATH" => sqlite_src),
          log: "spinel.log"
        )

        spinel_home = @toolchain.fetch("SPINEL_HOME")
        clang = @toolchain.join("WASI_SDK", "bin/clang")
        pkg_objs = SPINEL_PACKAGES.map { |pkg| File.join(spinel_home, "packages", pkg, "sp_#{pkg}_wasi.o") }

        @runner.run(
          [
            clang, *WASI_CFLAGS, "-mexec-model=reactor", WASM_OPT_LEVEL, *REACTOR_SIZE_CFLAGS,
            *driver_wasm_opt_flags,
            "-Wno-all", "-ffp-contract=off",
            "-DSP_INT_OVERFLOW_MODE_RAISE",
            "-I#{File.join(spinel_home, 'lib')}",
            "-I#{File.join(spinel_home, 'lib/regexp')}",
            "-I#{File.join(spinel_home, 'lib/wasi')}",
            "-I#{sqlite_src}",
            "-I#{build_subdir}",
            "-mllvm", "-wasm-enable-sjlj",
            "-mllvm", "-wasm-use-legacy-eh=false",
            app_c, shim_c,
            *pkg_objs,
            File.join(spinel_home, "lib/wasm32-wasi/libspinel_rt.a"),
            "-L#{sqlite}", "-lsqlite3",
            "-lm", "-lsetjmp",
            "-lwasi-emulated-signal", "-lwasi-emulated-process-clocks",
            "-lwasi-emulated-getpid", "-lwasi-emulated-mman",
            "-Wl,-z,stack-size=8388608", "-Wl,--gc-sections",
            "-o", wasm
          ],
          cwd: tree,
          env: path_env,
          log: "clang.log"
        )
        wasm
      end

      # clang runs a wasm-opt it finds on the PATH after linking; optimize_wasm does that.
      def driver_wasm_opt_flags
        Toolchain.which("wasm-opt") ? %w[--no-wasm-opt] : []
      end

      def optimize_wasm(tree, wasm)
        stripped = File.join(tree, "build/app.stripped.wasm")
        @runner.run([@toolchain.join("WASI_SDK", "bin/llvm-strip"), "-o", stripped, wasm])
        final = stripped

        wasm_opt = Toolchain.which("wasm-opt")
        if wasm_opt
          opted = File.join(tree, "build/app.opt.wasm")
          @runner.run([wasm_opt, *WASM_OPT_PASSES, *WASM_OPT_FEATURES, final, "-o", opted], cwd: tree, log: "wasm-opt.log")
          final = opted
        end
        final
      end
    end
  end
end
