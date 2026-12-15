module InstantRecord
  class Compiler
    class WasmBuild
      def input_digest
        digest = Digest::SHA256.new
        update_config_digest(digest)
        update_files_digest(digest, collect_input_files)
        digest.update(@endpoint)
        digest.hexdigest
      end

      private

      def update_config_digest(digest)
        digest.update(@baseline.to_s) unless @demo
        [
          @demo ? "" : JSON.generate(Array(@models)),
          JSON.generate(@sync_windows || {}),
          @mount_path,
          @island.to_s,
          JSON.generate(@overrides || {}),
          @shell_snapshot,
          JSON.generate(@toolchain.identity)
        ].each do |part|
          digest.update(part)
          digest.update(NULL_BYTE)
        end
      end

      def collect_input_files
        paths = []
        config_present = collect_explicit_input_files(paths)
        collect_override_input_files(paths, config_present: config_present)
        collect_directory_input_files(paths)
        paths.sort!
        paths.uniq!
        paths
      end

      def collect_explicit_input_files(paths)
        toolchain_path = File.expand_path(@toolchain.path)
        paths << toolchain_path if File.file?(toolchain_path)

        [
          File.join(@workspace, "web/index.html"),
          File.join(@workspace, "web/vite.config.js"),
          File.join(@workspace, "web/package.json"),
          File.join(@workspace, "web/package-lock.json"),
          File.join(@gem_root, "lib/instant_record.rb"),
          File.join(@gem_root, "sig/instant_record/native.rbs"),
          File.join(@gem_root, "sig/instant_record/native_host.rbs"),
          File.join(@gem_root, "sig/instant_record/inertia.rbs")
        ].each do |path|
          paths << path if File.file?(path)
        end

        unless @demo
          lock_path = SchemaLock.path(@source_root)
          paths << lock_path if File.file?(lock_path)
        end

        AppStage::FILES.each do |name|
          path = File.join(@source_root, name)
          paths << path if File.file?(path)
        end

        config_path = File.join(@source_root, Manifest::CONFIG_FILE)
        config_present = File.file?(config_path)
        paths << config_path if config_present
        config_present
      end

      def collect_override_input_files(paths, config_present:)
        return if !config_present && (@overrides.nil? || (@overrides.is_a?(Hash) && @overrides.empty?))

        config_overrides = Manifest.merge_overrides(
          config_present ? Manifest.load_config(@source_root, island: @island) : nil,
          @overrides
        )
        config_overrides[:include]["files"].each do |rel|
          candidate = File.expand_path(rel.delete_prefix(ROOT_SLASH), @source_root)
          paths << candidate if path_within?(candidate, @source_root) && File.file?(candidate)
        end
      end

      def input_directories
        dirs = [
          @pipeline_dir,
          File.join(@workspace, "web/src"),
          File.join(@gem_root, "lib/instant_record"),
          File.join(@gem_root, "app/models/instant_record"),
          File.join(@source_root, "app"),
          File.join(@source_root, "config/routes"),
          File.join(@source_root, "config/locales")
        ]
        unless @demo
          dirs << File.join(@source_root, "db/browser_migrate")
          dirs.concat(Array(@migration_paths || [File.join(@source_root, "db/migrate")]))
        end
        dirs
      end

      # Directories are walked as they are named, and only the kept paths are expanded:
      # a ".." after a symlink is not where it looks to be.
      def collect_directory_input_files(paths)
        visited_dirs = {}
        stack = input_directories.map(&:to_s).select { |dir| File.directory?(dir) }
        while (cur = stack.pop)
          next if visited_dirs[cur]

          visited_dirs[cur] = true
          prefix = cur.end_with?(ROOT_SLASH) ? cur : "#{cur}/"
          begin
            Dir.each_child(cur) do |name|
              path = "#{prefix}#{name}"
              begin
                stat = File.lstat(path)
              rescue SystemCallError
                next
              end

              if stat.directory?
                stack << path
              elsif stat.file? || (stat.symlink? && File.file?(path))
                paths << File.expand_path(path) unless name.end_with?(PYC_SUFFIX)
              end
            end
          rescue SystemCallError
            next
          end
        end
      end

      def update_files_digest(digest, paths)
        buf = String.new(capacity: DIGEST_READ_CHUNK, encoding: Encoding::BINARY)
        paths.each do |path|
          digest.update(path_from_gem_root(path))
          update_file_content_digest(digest, path, buf)
        end
      end

      # A file's Pathname#relative_path_from(@gem_root), without its allocations.
      def path_from_gem_root(path)
        base = @gem_root
        ups = 0
        until path == base || path.start_with?(prefix = base == ROOT_SLASH ? base : "#{base}/")
          base = File.dirname(base)
          ups += 1
        end
        return "../" * ups + path.byteslice(prefix.bytesize..) unless path == base

        ups.zero? ? "." : ("../" * ups).chomp("/")
      end

      def update_file_content_digest(digest, path, buf)
        File.open(path, DIGEST_READ_MODE) do |file|
          while file.read(DIGEST_READ_CHUNK, buf)
            digest.update(buf)
            break if buf.bytesize < DIGEST_READ_CHUNK
          end
        end
      end

      def short_file_digest(path)
        Digest::SHA256.file(path).hexdigest[0, 10]
      end

      def path_within?(path, root)
        path.start_with?("#{root}#{File::SEPARATOR}")
      end
    end
  end
end
