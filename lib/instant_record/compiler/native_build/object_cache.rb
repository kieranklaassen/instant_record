require "digest"
require "etc"
require "json"
require "open3"
require "securerandom"

module InstantRecord
  class Compiler
    class NativeBuild
      private

      def resolve_compiler
        @target ? resolve_cross_compiler(@target) : resolve_host_compiler
      end

      def resolve_cross_compiler(target)
        sdk = @runner.run(["xcrun", "--sdk", target, "--show-sdk-path"]).strip
        arch = Etc.uname[:machine]
        triple = target == "iphoneos" ? "arm64-apple-ios#{IOS_MINIMUM}" : "#{arch}-apple-ios#{IOS_MINIMUM}-simulator"
        cc = ["xcrun", "--sdk", target, "clang", "-target", triple, "-isysroot", sdk]
        identity = {
          "target" => target,
          "triple" => triple,
          "sdk_path" => sdk,
          "sdk_version" => probe_output(["xcrun", "--sdk", target, "--show-sdk-version"], required: true),
          "sdk_build_version" => probe_output(["xcrun", "--sdk", target, "--show-sdk-build-version"], required: true),
          "compiler_version" => probe_output(["xcrun", "--sdk", target, "clang", "--version"], required: true)
        }
        [cc, identity]
      end

      def resolve_host_compiler
        cc_bin = ENV.fetch("CC", "cc")
        identity = {
          "target" => "host",
          "platform" => "#{Etc.uname[:sysname]}-#{Etc.uname[:machine]}",
          "cc" => Toolchain.which(cc_bin) || cc_bin,
          "sdkroot" => ENV["SDKROOT"].to_s,
          "deployment_target" => ENV["MACOSX_DEPLOYMENT_TARGET"].to_s,
          "compiler_version" => probe_output([cc_bin, "--version"])
        }
        [[cc_bin], identity]
      end

      def probe_output(cmd, required: false)
        argv = cmd.map(&:to_s)
        stdout, stderr, status = Open3.capture3([argv.first, argv.first], *argv[1..])
        unless status.success?
          raise BuildError, "build step failed: #{argv.join(' ')}\n#{stderr.strip}" if required

          return ""
        end

        out = stdout.strip
        out.empty? ? stderr.strip : out
      rescue Errno::ENOENT => e
        raise BuildError, "build step failed: executable #{argv.first.inspect} not found (#{e.message})" if required

        ""
      end

      def object_cache_dir
        File.join(@toolchain.fetch("CACHE"), "native-objects")
      end

      def file_digest(path)
        @file_digests[path] ||= Digest::SHA256.file(path).hexdigest
      end

      def header_entries(paths)
        paths.filter_map do |path|
          next unless File.file?(path)

          [File.basename(path), file_digest(path)]
        end
      end

      def spinel_lib_headers
        [["spinel_lib_headers", directory_headers_digest(File.join(spinel_home, "lib"))]]
      end

      def directory_headers_digest(dir, pattern: "**/*.{h,hh,hpp,inc,def}", exclude: [])
        excluded = exclude.map { |path| File.expand_path(path) }.sort
        @dir_header_digests[[dir, pattern, excluded]] ||= begin
          digest = Digest::SHA256.new
          if File.directory?(dir)
            Dir.glob(pattern, base: dir).sort.each do |rel|
              full = File.expand_path(rel, dir)
              next if excluded.include?(full) || !File.file?(full)

              digest.update(JSON.generate([rel, file_digest(full)]))
            end
          end
          digest.hexdigest
        end
      end

      def cache_key(kind, name:, cflags:, **inputs)
        payload = {
          "schema" => CACHE_SCHEMA_VERSION,
          "kind" => kind,
          "name" => name,
          "toolchain" => @toolchain_identity,
          "cflags" => cflags,
          **inputs
        }
        Digest::SHA256.hexdigest(JSON.generate(payload))
      end

      def cached_object(**inputs)
        compile_keyed_object(**keyed_object(**inputs))
      end

      def keyed_object(name:, source:, cflags:, includes:, extra_inputs:)
        key = cache_key("object", name: name, cflags: cflags, source: file_digest(source), extra_inputs: extra_inputs)
        { name: name, source: source, cflags: cflags, includes: includes, key: key }
      end

      def compile_keyed_object(name:, source:, cflags:, includes:, key:)
        cached_path = File.join(object_cache_dir, "#{name}-#{key}.o")
        fetch_cached_file(cached_path) do |tmp_path|
          @runner.run([*@cc, *cflags, *includes, "-c", source, "-o", tmp_path], log: "cc.log")
        end
      end

      def fetch_cached_file(cached_path, &block)
        return cached_path if File.file?(cached_path) && !File.zero?(cached_path)

        with_atomic_write(cached_path, &block)
      end

      def copy_atomically(src, dst)
        with_atomic_write(dst) { |tmp_path| FileUtils.cp(src, tmp_path) }
      end

      def with_atomic_write(dest_path)
        dir = File.dirname(dest_path)
        FileUtils.mkdir_p(dir)
        base = File.basename(dest_path)
        ext = File.extname(base)
        stem = File.basename(base, ext)
        tmp_path = File.join(dir, ".#{stem}.#{Process.pid}.#{Thread.current.object_id}.#{SecureRandom.hex(6)}.tmp#{ext}")

        begin
          yield tmp_path
          unless File.file?(tmp_path) && !File.zero?(tmp_path)
            raise BuildError, "Expected build step to produce non-empty #{tmp_path}"
          end
          File.rename(tmp_path, dest_path)
        ensure
          FileUtils.rm_f(tmp_path) if File.exist?(tmp_path)
        end

        dest_path
      end

      def sanitize_cache_name(value)
        value.to_s.gsub(/[^A-Za-z0-9_.-]+/, "_")
      end
    end
  end
end
