module InstantRecord
  class Compiler
    class NativeBuild
      private

      def emit_native_tree
        wasm_build = WasmBuild.new(
          workspace: @workspace,
          gem_root: @gem_root,
          toolchain: @toolchain,
          app_source: @app_source,
          models: @models,
          sync_windows: @sync_windows,
          endpoint: @endpoint,
          mount_path: @mount_path,
          baseline: @baseline,
          migration_paths: @migration_paths,
          island: @island,
          overrides: @overrides,
          build_dir: @build_dir,
          out: @out
        )
        emitted = wasm_build.emit_tree(native: true)
        if !@demo && @models.empty? && emitted[:manifest]&.synced_model_names.to_a.empty?
          @out.puts "No model includes InstantRecord::Syncable: this app's records are the phone's alone."
        end

        screens = EntryBuilder.write_native_entry(
          tree_dir: emitted[:tree],
          app_dir: emitted[:app],
          demo: @demo,
          manifest: emitted[:manifest],
          models: @models,
          sync_windows: @sync_windows,
          endpoint: @endpoint,
          mount_path: @mount_path,
          migration_plan: emitted[:plan],
          shell_fingerprint: emitted[:shell_fingerprint]
        )
        pages = File.join(@workspace, ".build-native/Pages")
        FileUtils.rm_rf(pages)
        FileUtils.mkdir_p(pages)
        wasm_build.write_assets(pages, emitted)
        @out.puts "wrote main_native.rb with screens: #{screens.empty? ? 'none' : screens.join(', ')}"
        emitted[:tree]
      end

      def compile_to_c(tree, out_dir)
        FileUtils.mkdir_p(out_dir)
        app_c = File.join(out_dir, "app.c")
        cpath = sqlite_src
        path_env = { "PATH" => [File.join(spinel_home, "bin"), ENV.fetch("PATH", "")].join(File::PATH_SEPARATOR) }

        flags = @runner.run(["spin", "flags"], cwd: tree, env: path_env).split
        @runner.run(
          [
            "spinel", "-c", "--force",
            "--ext-init", "app_boot",
            "--ext-entry", ENTRIES.map { |entry| "NativeBridge.#{entry}" }.join(","),
            *flags, "main_native.rb", "-o", app_c
          ],
          cwd: tree,
          env: path_env.merge("CPATH" => cpath),
          log: "spinel.log"
        )
        app_c
      end

      def check_generated_c!(app_c)
        generated = File.binread(app_c).force_encoding(Encoding::UTF_8).scrub
        loose = self.class.loose_node_fields(generated)
        unless loose.empty?
          raise BuildError,
            "Some screen gives params: or args: a hash that does not hold only strings (the compiler typed a node's " \
            "#{loose.join(', ')} loosely). Call to_s on a value that comes from a record, and write Node.strings for an empty hash."
        end

        wrong = self.class.certain_type_errors(generated)
        unless wrong.empty?
          raise BuildError,
            "A hash given to params: or args: must hold strings. Call to_s on a value that comes from a record:\n  " \
            "#{wrong.join("\n  ")}"
        end
      end

      def compiler_includes(out_dir)
        [
          "-I#{File.join(spinel_home, 'lib')}",
          "-I#{File.join(spinel_home, 'lib/regexp')}",
          "-I#{sqlite_src}",
          "-I#{out_dir}",
          "-I#{File.join(@pipeline_dir, 'native')}"
        ]
      end

      def compile_objects(includes, app_c, out_dir)
        pic = @target ? [] : ["-fPIC"]
        app_obj = File.join(out_dir, "app.o")
        @runner.run([*@cc, *self.class::CFLAGS, *pic, *includes, "-c", app_c, "-o", app_obj], log: "cc.log")

        sqlite_headers = header_entries([File.join(sqlite_src, "sqlite3.h")])
        native_shim_headers = header_entries([
          File.join(@pipeline_dir, "native/instant_record_native.h"),
          File.join(out_dir, "app.h")
        ]) + spinel_lib_headers

        [
          app_obj,
          cached_object(
            name: "native_shim",
            source: File.join(@pipeline_dir, "native_shim.c"),
            cflags: self.class::CFLAGS + pic,
            includes: includes,
            extra_inputs: native_shim_headers
          ),
          cached_object(
            name: "native_pages",
            source: File.join(@pipeline_dir, "native_pages.c"),
            cflags: self.class::CFLAGS + pic,
            includes: ["-I#{File.join(@pipeline_dir, 'native')}", "-I#{sqlite_src}"],
            extra_inputs: sqlite_headers + header_entries([File.join(@pipeline_dir, "native/instant_record_native.h")])
          ),
          cached_object(
            name: "rh_shim",
            source: File.join(@pipeline_dir, "sqlite/rh_shim.c"),
            cflags: self.class::CFLAGS + pic,
            includes: ["-I#{sqlite_src}"],
            extra_inputs: sqlite_headers
          ),
          cached_object(
            name: "sqlite3",
            source: File.join(sqlite_src, "sqlite3.c"),
            cflags: self.class::SQLITE_CFLAGS + pic,
            includes: ["-I#{sqlite_src}"],
            extra_inputs: sqlite_headers
          )
        ]
      end

      def host_package_objects
        PACKAGES.map { |name| File.join(spinel_home, "packages", name, "sp_#{name}.o") }
      end

      def archive_library(objects)
        library = File.join(@build_dir, "libinstant_record_app.a")
        FileUtils.rm_f(library)
        @runner.run(["ar", "rcs", library, *objects])
        library
      end

      def link_host_binary(includes, library)
        host = File.join(@build_dir, "host")
        @runner.run(
          [
            *@cc, "-O2", *includes,
            File.join(@pipeline_dir, "native/host.c"),
            library,
            host_runtime_archive,
            "-lm", "-o", host
          ],
          log: "link.log"
        )
        host
      end

      def link_shared_library(library)
        shared = File.join(@build_dir, self.class.shared_library_name)
        @runner.run([*@cc, *shared_library_linker_args(library), "-lm", "-o", shared], log: "link-shared.log")
        shared
      end

      def shared_library_linker_args(library)
        if self.class.darwin?
          ["-dynamiclib", "-O2", "-Wl,-force_load,#{library}", host_runtime_archive]
        else
          ["-shared", "-O2", "-Wl,--whole-archive", library, "-Wl,--no-whole-archive", host_runtime_archive]
        end
      end
    end
  end
end
