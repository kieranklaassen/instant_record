module InstantRecord
  class Compiler
    class WasmBuild
      def outside_stylesheets(app_root)
        layouts = File.join(app_root, "app/views/layouts")
        return [] unless File.directory?(layouts)

        links = []
        Dir.children(layouts).sort.each do |name|
          full = File.join(layouts, name)
          next unless File.file?(full)

          File.read(full).scan(/<link\b[^>]*>/).each do |tag|
            href = tag[/href="(https:\/\/[^"<]+)"/, 1]
            next unless href

            if tag.include?('rel="preconnect"') && !links.include?("    #{tag}")
              links << "    #{tag}"
            end
            if tag.include?('rel="stylesheet"') && !tag.include?("crossorigin")
              links << %(    <link rel="preload" as="style" href="#{href}">)
            end
          end
        end
        links
      end

      def warm_scripts(assets_dir, deferred_css: [])
        urls = []
        seen = Digest::SHA256.new
        deferred_css.each do |name|
          path = File.join(assets_dir, name)
          next unless File.file?(path)

          seen.update(name + short_file_digest(path))
          urls << "/assets/#{name}"
        end
        [
          [assets_dir, "/assets/"],
          [File.join(assets_dir, "controllers"), "/assets/controllers/"]
        ].each do |folder, prefix|
          each_js_file(folder) do |name, path|
            digest = short_file_digest(path)
            seen.update(name + digest)
            versioned = prefix.end_with?("controllers/") || (name == "inbox.js" && @demo)
            urls << prefix + name + (versioned ? "?v=#{digest}" : "")
          end
        end
        return [] if urls.empty?

        tag = seen.hexdigest[0, 12]
        [
          %(    <script>try { if (localStorage.getItem("instant_record.warmed") !== "#{tag}") {) +
            %( localStorage.setItem("instant_record.warmed", "#{tag}");) +
            %( for (const url of #{JSON.generate(urls)}) fetch(url, { priority: "low" }).catch(function () {}); } } catch (error) {}</script>)
        ]
      end

      def inject_preloads(dist, app_root)
        links = app_root ? outside_stylesheets(app_root) : []
        links.concat(worker_starts(File.join(dist, "harness")))

        assets_dir = File.join(dist, "assets")
        preloaded_css, deferred_css = split_stylesheets(assets_dir)
        links.concat(preloaded_css.map { |name| %(    <link rel="preload" as="style" fetchpriority="low" href="/assets/#{name}">) })
        links.concat(warm_scripts(assets_dir, deferred_css: deferred_css))
        return if links.empty?

        index_path = File.join(dist, "index.html")
        html = File.read(index_path)
        File.write(index_path, html.sub("  </head>") { "#{links.join("\n")}\n  </head>" })
      end

      # What pages link beside themselves, for a host that serves no site.
      def write_assets(dir, emitted)
        stage_site_assets(dir, emitted[:app], emitted[:emit])
        public_dir = File.join(@source_root, "public")
        Dir.glob(File.join(public_dir, "*.{png,svg,ico,jpg,webp}")).each { |file| FileUtils.cp(file, dir) }
      end

      private

      def each_js_file(dir)
        return unless File.directory?(dir)

        Dir.children(dir).sort.each do |name|
          path = File.join(dir, name)
          yield name, path if name.end_with?(".js") && File.file?(path)
        end
      end

      # Started here, not preloaded: a modulepreload is a module load in the page, after
      # which Firefox refuses the import map of the app's own page (compiled/web/vite.config.js).
      def worker_starts(harness_dir)
        return [] unless File.directory?(harness_dir)

        workers = Dir.children(harness_dir).sort.select { |name| name.start_with?("worker-") && name.end_with?(".js") }
        workers.map do |name|
          %(    <script>try { window.__worker = new Worker("/harness/#{name}", { type: "module" }); } catch (error) {}</script>)
        end
      end

      def split_stylesheets(assets_dir)
        return [[], []] unless File.directory?(assets_dir)

        css_files = Dir.children(assets_dir).sort.select { |name| name.end_with?(".css") }
        css_files.partition do |name|
          stem = File.basename(name, ".css").sub(/-[0-9a-f]{8,}\z/, "")
          css_files.length <= 3 || CORE_PRELOAD_STYLES.include?(stem)
        end
      end

      def ensure_web_node_modules(web)
        modules = File.join(web, "node_modules")
        configured = @toolchain["WEB_NODE_MODULES"]
        if File.symlink?(modules)
          repoint_node_modules_symlink(modules, configured)
        elsif !File.exist?(modules)
          if configured.nil? || configured.empty? || !File.directory?(configured)
            raise BuildError, "WEB_NODE_MODULES is missing (#{configured || 'unset'}). Install the web dependencies from compiled/web/package.json with `npm ci` and set WEB_NODE_MODULES in #{@toolchain.path}."
          end
          File.symlink(configured, modules)
        end
        refuse_other_web_modules
      end

      # Before the minutes a compile takes, and again when they are used.
      def refuse_other_web_modules
        modules = File.join(@workspace, "web/node_modules")
        return if !@toolchain.own_web_modules? || File.symlink?(modules) || !File.exist?(modules)

        raise BuildError, "#{modules} would be used in place of the toolchain's packages, which the build is named by. Remove it."
      end

      def repoint_node_modules_symlink(modules, configured)
        if configured && !configured.empty? && File.readlink(modules) != configured
          unless File.directory?(configured)
            raise BuildError, "WEB_NODE_MODULES does not exist at #{configured}. Install the web dependencies with `npm ci` and run `bin/rails instant_record:doctor`."
          end
          File.delete(modules)
          File.symlink(configured, modules)
        end
        return if File.directory?(modules)

        raise BuildError, "WEB_NODE_MODULES symlink target does not exist (#{File.readlink(modules)}). Install the web dependencies with `npm ci` and run `bin/rails instant_record:doctor`."
      end

      def build_web_site(emitted, final_wasm, wanted)
        web = File.join(@workspace, "web")
        ensure_web_node_modules(web)

        digest = short_file_digest(final_wasm)
        dist = File.join(@build_dir, "site")

        @runner.run(
          ["npx", "vite", "build", "--outDir", dist, "--emptyOutDir"],
          cwd: web,
          env: vite_build_env(emitted, wasm_digest: digest, wanted: wanted),
          log: "vite.log"
        )

        write_release_artifacts(dist: dist, manifest: emitted[:manifest], final_wasm: final_wasm, wasm_digest: digest, wanted: wanted, schema: emitted[:shell_fingerprint])
        stage_site_assets(dist, emitted[:app], emitted[:emit])
        copy_site_extras(dist, emitted[:app], wanted)
        inject_preloads(dist, emitted[:app])
        precompress(dist)
        [dist, digest]
      end

      def vite_build_env(emitted, wasm_digest:, wanted:)
        plan = emitted[:plan]
        manifest = emitted[:manifest]
        schema_source = File.read(File.join(emitted[:app], "db/schema.rb"))
        trace_schema = InstantRecord::Trace::SchemaExtractor.from_schema_rb(schema_source)
        schema_digest = Digest::SHA256.file(File.join(emitted[:emit], "config/schema.rb")).hexdigest

        {
          "VITE_WASM_URL" => "/app-#{wasm_digest}.wasm",
          "VITE_SHELL_FINGERPRINT" => emitted[:shell_fingerprint],
          "VITE_SHELL_SNAPSHOT" => @shell_snapshot,
          "VITE_SYNC_PARTITIONS" => @demo ? JSON.generate(DEMO_SYNC_PARTITIONS) : "[]",
          "VITE_SYNC_ENDPOINT" => @endpoint,
          "VITE_MOUNT_PATH" => @mount_path,
          "VITE_SOURCE_VERSION" => wanted[0, 12],
          "VITE_SCHEMA_VERSION" => plan["version"].to_s,
          "VITE_SCHEMA_BASELINE" => plan["baseline"].nil? ? "" : plan["baseline"].to_s,
          "VITE_MIGRATION_HISTORY" => JSON.generate(plan["history"] || {}),
          "VITE_SCHEMA_DIGEST" => schema_digest,
          "VITE_MANIFEST" => manifest ? manifest.to_compact_json : "{}",
          "VITE_TRACE_SCHEMA" => JSON.generate(trace_schema)
        }
      end

      # `schema` is what a native library of the same app says of itself too, so
      # that a phone knows whether a release may use its database.
      def write_release_artifacts(dist:, manifest:, final_wasm:, wasm_digest:, wanted:, schema: nil)
        File.write(File.join(dist, "instant-record-release.json"), JSON.generate({ "version" => wanted, "schema" => schema }.compact))
        File.write(File.join(dist, Manifest::FILENAME), manifest.to_json) if manifest
        FileUtils.cp(final_wasm, File.join(dist, "app-#{wasm_digest}.wasm"))
      end

      def stage_site_assets(dist, app, emit)
        assets = File.join(dist, "assets")
        FileUtils.mkdir_p(File.join(assets, "controllers"))
        [
          File.join(app, "app/assets/stylesheets"),
          File.join(app, "app/assets/images"),
          File.join(app, "app/assets/builds"),
          File.join(emit, "static/assets"),
          File.join(app, "app/javascript")
        ].each do |asset_dir|
          FileCopy.copy_tree(asset_dir, assets) if File.directory?(asset_dir)
        end

        copy_hotwire_assets(assets)
      end

      def copy_site_extras(dist, app, wanted)
        if @demo
          SourcePages.write(
            app_dir: app,
            dist_dir: dist,
            version: wanted[0, 12],
            demo_dir: @source_root,
            pipeline_dir: @pipeline_dir
          )
        end

        shell_worker = File.join(@source_root, "app/views/pwa/service-worker.js")
        FileUtils.cp(shell_worker, File.join(dist, "service-worker.js")) if File.file?(shell_worker)
      end

      # Copies for CompiledSite to serve. Node is already needed by the web build.
      def precompress(dist)
        @runner.run(["node", "-e", PRECOMPRESS_JS, dist], log: "precompress.log")
      end

      def copy_hotwire_assets(assets)
        found = {}
        hotwire_asset_roots.each do |root|
          missing = HOTWIRE_ASSETS - found.keys
          break if missing.empty?

          collect_matching_assets(root, missing, found)
        end

        HOTWIRE_ASSETS.each do |name|
          FileUtils.cp(found[name], assets) if found[name]
        end
        absent = HOTWIRE_ASSETS.reject { |name| File.file?(File.join(assets, name)) }.find { |name| importmap.match?(/^\s*pin\b.*["']#{Regexp.escape(name)}["']/) }
        return unless absent

        raise BuildError, "config/importmap.rb pins #{absent}, and it was not found. Install #{HOTWIRE_GEMS.map { |name| [name, locked_version(name)].compact.join(' ') }.join(' and ')}, or set RAILS_GEMS in a toolchain.env."
      end

      def hotwire_asset_roots
        # This repository's bundle has neither gem, and the demo's lockfile has both.
        gems = HOTWIRE_GEMS.map { |name| Gem.loaded_specs[name]&.full_gem_path || Toolchain.installed_gem(name, locked_version(name)) }
        [@toolchain["RAILS_GEMS"], *gems].compact
      end

      def importmap
        file = File.join(@source_root, "config/importmap.rb")
        File.file?(file) ? File.read(file) : ""
      end

      def locked_version(name)
        lockfile = File.join(@source_root, "Gemfile.lock")
        File.read(lockfile)[/^    #{Regexp.escape(name)} \(([^)]+)\)$/, 1] if File.file?(lockfile)
      end

      def collect_matching_assets(root, names, found)
        return unless File.directory?(root)

        pattern = "**/{#{names.join(',')}}"
        Dir.glob(pattern, base: root).sort.each do |rel|
          name = File.basename(rel)
          found[name] ||= File.join(root, rel)
        end
      end

      def swap_dist(dist, output)
        previous = File.join(@build_dir, "previous-site")
        clean(previous)
        File.rename(output, previous) if File.directory?(output)
        begin
          File.rename(dist, output)
        rescue SystemCallError
          File.rename(previous, output) if File.directory?(previous) && !File.exist?(output)
          raise
        end
        clean(previous)
      end
    end
  end
end
