require "digest"
require "fileutils"
require "find"
require "json"
require "open3"
require "rubygems/package"
require "zlib"
require_relative "path_scrubber"
require_relative "runner"
require_relative "toolchain"
require_relative "packed_toolchain"

module InstantRecord
  class Compiler
    # Makes the toolchain's archive from a toolchain.env: the tools it names are
    # copied, freed of the build machine's paths and listed by digest.
    class ToolchainPackage
      VERSION = "0.1.0".freeze
      SOURCE = File.expand_path("../../../toolchain", __dir__)
      WEB = File.expand_path("../../../compiled/web", __dir__)

      SPINEL_TOOLS = %w[bin/spinel bin/spin bin/spinel_rbs_extract Makefile].freeze
      SPINEL_FOLDERS = %w[lib packages builtins].freeze
      # Not used by a build, or made on the build machine.
      SPINEL_LEFT_OUT = %r{\A(lib/win32/|lib/libspinel_cext_rt|packages/[^/]+/build/)}

      # What the SDK's release archive holds of use to a build. On macOS its
      # programs share libraries; elsewhere the whole archive is unpacked.
      WASI_VERSION = "34.0".freeze
      WASI_MEMBERS = (
        %w[VERSION lib/clang share/wasi-sysroot/include/wasm32-wasip1 share/wasi-sysroot/lib/wasm32-wasip1] +
        %w[clang clang-23 clang.cfg lld wasm-ld llvm-ar llvm-objcopy llvm-strip].map { |name| "bin/#{name}" } +
        %w[libLLVM.23.1-wasi-sdk.dylib libclang-cpp.23.1-wasi-sdk.dylib libedit.0.dylib].map { |name| "lib/#{name}" }
      ).freeze
      # Digests as GitHub's release API gives them for wasi-sdk-34.
      WASI_ARCHIVES = {
        "arm64-darwin" => ["arm64-macos", "9c59398106b417f8f14913380fdf0097a8cc0ff4af9eb3ce0065a859e88d49e9"],
        "x86_64-darwin" => ["x86_64-macos", "87d27fa8adc68dee59bfbf2e22a6d34ef717c34d6bf1d8af2a56fc929d9ce0eb"],
        "aarch64-linux" => ["arm64-linux", "f7e243dff54d60bcc576e94d6166b69f410f2500ae4a9ceef34315be10e77971"],
        "x86_64-linux" => ["x86_64-linux", "b761e3a0721dbae9c09a0059e5fdb2bf917d1b4a8a7b430fb3b5aafb0984b2c4"]
      }.freeze

      # vite is started by npx, which looks for it here. The archive has no links.
      VITE_BIN = %(#!/usr/bin/env node\nimport("../vite/bin/vite.js");\n).freeze

      def self.wasi_download(platform)
        name, sha256 = WASI_ARCHIVES.fetch(platform) { raise BuildError, "No WASI SDK archive is pinned for #{platform}." }
        entry = {
          "key" => "WASI_SDK",
          "name" => "wasi-sdk",
          "url" => "https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-34/wasi-sdk-#{WASI_VERSION}-#{name}.tar.gz",
          "sha256" => sha256
        }
        platform.end_with?("darwin") ? entry.merge("members" => WASI_MEMBERS) : entry
      end

      attr_reader :digest

      def initialize(toolchain:, out_dir:, platform: PackedToolchain.platform, home: Dir.home, out: $stdout)
        @toolchain = toolchain
        @platform = platform
        @out_dir = File.expand_path(out_dir)
        @stage = File.join(@out_dir, "stage-#{@platform}")
        @home = home
        @out = out
        @runner = Runner.new(build_dir: @out_dir)
      end

      # The archive's path.
      def build
        FileUtils.rm_rf(@stage)
        FileUtils.mkdir_p(@stage)
        %w[README.md LICENSES.md].each { |name| copy(File.join(SOURCE, name), name) }
        FileUtils.cp_r(File.join(SOURCE, "licenses"), @stage)
        pack_tools

        pack.tap do |path|
          File.write("#{path}.json", JSON.pretty_generate(platform: @platform, version: VERSION, archive: Digest::SHA256.file(path).hexdigest, digest: @digest))
          @out.puts "#{path} (#{File.size(path)} bytes, SHA-256 #{Digest::SHA256.file(path).hexdigest}), digest #{@digest}"
        end
      end

      private

      # The same files give the same bytes.
      def pack
        # The time the tar writer gives each file, which is now otherwise.
        ENV["SOURCE_DATE_EPOCH"] ||= "315619200"
        path = File.join(@out_dir, PackedToolchain.archive_name(VERSION, @platform))
        File.open(path, "wb") do |file|
          gzip = Zlib::GzipWriter.new(file, Zlib::BEST_COMPRESSION)
          gzip.mtime = 1
          Gem::Package::TarWriter.new(gzip) do |tar|
            each_file(@stage) do |rel, from|
              body = File.binread(from)
              tar.add_file_simple("toolchain/#{rel}", File.executable?(from) ? 0o755 : 0o644, body.bytesize) { |entry| entry.write(body) }
            end
          end
          gzip.finish
        end
        path
      end

      def pack_tools
        unless @platform == PackedToolchain.platform
          raise BuildError, "The tools named in #{@toolchain.path} are this machine's (#{PackedToolchain.platform}), not #{@platform}'s."
        end

        pack_spinel
        pack_roundhouse
        pack_sqlite
        pack_web
        check_wasi
        free_of_paths
        write_list
      end

      def pack_spinel
        home = @toolchain.fetch("SPINEL_HOME")
        SPINEL_TOOLS.each { |name| copy(File.join(home, name), "spinel/#{name}") }
        SPINEL_FOLDERS.each do |folder|
          each_file(File.join(home, folder)) do |rel, path|
            name = "#{folder}/#{rel}"
            copy(path, "spinel/#{name}") unless SPINEL_LEFT_OUT.match?(name)
          end
        end
        %w[lib/libspinel_rt.a lib/wasm32-wasi/libspinel_rt.a builtins].each { |name| need("spinel/#{name}", "#{home} (run `make` and `make wasm-rt`)") }
        copy(File.join(home, "LICENSE"), "licenses/spinel/LICENSE")
        copy(File.join(home, "vendor/prism/LICENSE.md"), "licenses/spinel/prism-LICENSE.md")
        %w[BSDL COPYING].each { |name| copy(File.join(home, "vendor/rbs", name), "licenses/spinel/rbs-#{name}") }
      end

      def pack_roundhouse
        binary = @toolchain.fetch("ROUNDHOUSE_BIN")
        copy(binary, "bin/roundhouse")
        # Its symbols are a fifth of it.
        @runner.run(["strip", staged("bin/roundhouse")])
        source = git_root(binary) or raise BuildError, "#{binary} is not in a Roundhouse checkout, whose licences go with it."
        %w[LICENSE-APACHE LICENSE-MIT].each { |name| copy(File.join(source, name), "licenses/roundhouse/#{name}") }
      end

      def pack_sqlite
        %w[sqlite3.c sqlite3.h sqlite3ext.h].each { |name| copy(File.join(@toolchain.fetch("SQLITE_SRC"), name), "sqlite/#{name}") }
      end

      def pack_web
        modules = @toolchain.fetch("WEB_NODE_MODULES")
        same_as_lock(modules)
        each_file(modules) do |rel, path|
          copy(path, "web/node_modules/#{rel}") unless rel.start_with?(".bin/", ".vite")
        end
        need("web/node_modules/vite/bin/vite.js", modules)
        write("web/node_modules/.bin/vite", VITE_BIN)
        File.chmod(0o755, staged("web/node_modules/.bin/vite"))
      end

      # The packages npm installed are those of compiled/web/package-lock.json.
      def same_as_lock(modules)
        installed = read_packages(File.join(modules, ".package-lock.json"))
        wanted = read_packages(File.join(WEB, "package-lock.json"))
        other = installed.reject { |name, entry| wanted[name] && wanted[name]["integrity"] == entry["integrity"] }
        raise BuildError, "#{modules} is not what compiled/web/package-lock.json pins: #{other.keys.first(3).join(', ')}. Run npm ci." if other.any?
      end

      def read_packages(path)
        JSON.parse(File.read(path)).fetch("packages").reject { |name, _| name.empty? }
      rescue Errno::ENOENT
        raise BuildError, "No #{path}. Install the web dependencies with npm ci."
      end

      # The SDK is not packed. What Spinel's runtime was built with is the pinned one.
      def check_wasi
        version = first_line(File.join(@toolchain.fetch("WASI_SDK"), "VERSION"))
        raise BuildError, "The WASI SDK is #{version}, and #{WASI_VERSION} is pinned." unless version == WASI_VERSION
      end

      # A path of the machine that built the tools is taken out, at the same
      # length, and a Mac's binary is signed again as it then has other bytes.
      def free_of_paths
        private_paths = machine_paths
        each_file(@stage) do |rel, path|
          bytes = File.binread(path)
          found = private_paths.select { |prefix| bytes.include?(prefix.b) }
          next if found.empty?

          found.each { |prefix| PathScrubber.scrub(path, prefix) }
          sign(path) if macho?(bytes)
          scrubbed = File.binread(path)
          left = private_paths.find { |prefix| scrubbed.include?(prefix.b) }
          raise BuildError, "#{rel} still holds #{left}" if left
        end
      end

      # Paths, the longest first. One as short as /root is found in other text too.
      def machine_paths
        named = %w[SPINEL_HOME WASI_SDK SQLITE_SRC WEB_NODE_MODULES].map { |key| @toolchain.fetch(key) }
        paths = [@home, File.dirname(File.expand_path(@toolchain.path)), git_root(@toolchain.fetch("ROUNDHOUSE_BIN")), ENV["CARGO_HOME"], *named].compact
        paths = paths.flat_map { |path| [path, File.exist?(path) ? File.realpath(path) : path] }.uniq
        short = paths.find { |path| path.delete_prefix("/").split("/").size < 2 }
        raise BuildError, "#{short.inspect} is too short a path to take out of the tools. Use a folder inside another." if short

        paths.sort_by { |path| -path.size }
      end

      def macho?(bytes)
        [0xfeedfacf, 0xfeedface].include?(bytes[0, 4].unpack1("V"))
      end

      def sign(path)
        # The name the signature carries is the file's, not the temporary path.
        @runner.run(["codesign", "--force", "--sign", "-", "--identifier", File.basename(path), path]) if File.executable?(path)
      end

      def write_list
        files = []
        each_file(@stage) do |rel, path|
          files << [rel, Digest::SHA256.file(path).hexdigest, File.size(path), File.executable?(path)]
        end
        data = {
          "format" => PackedToolchain::FORMAT,
          "version" => VERSION,
          "platform" => @platform,
          "parts" => parts,
          "downloads" => [self.class.wasi_download(@platform)],
          "files" => files
        }
        @digest = PackedToolchain.digest_of(data)
        write(PackedToolchain::FILE, JSON.generate({ "digest" => @digest, **data }))
      end

      def parts
        {
          "spinel" => commit(@toolchain.fetch("SPINEL_HOME")),
          "roundhouse" => commit(File.dirname(@toolchain.fetch("ROUNDHOUSE_BIN"))),
          "sqlite" => File.read(staged("sqlite/sqlite3.h"))[/#define SQLITE_VERSION\s+"([^"]+)"/, 1],
          "wasi-sdk" => WASI_VERSION,
          "vite" => JSON.parse(File.read(staged("web/node_modules/vite/package.json"))).fetch("version")
        }
      end

      def commit(dir)
        sha = git(dir, "rev-parse", "HEAD") or return nil

        git(dir, "status", "--porcelain").to_s.empty? ? sha : "#{sha} with changes"
      end

      def git_root(path)
        git(File.dirname(path), "rev-parse", "--show-toplevel")
      end

      def git(dir, *arguments)
        output, _error, status = Open3.capture3("git", "-C", dir, *arguments)
        output.strip if status.success?
      rescue Errno::ENOENT
        nil
      end

      # What a link inside it points to is not taken. The folder may be one.
      def each_file(root)
        root = File.realpath(root)
        Find.find(root).sort.each do |path|
          yield path.delete_prefix("#{root}/"), path if File.file?(path) && !File.symlink?(path)
        end
      end

      # Modes are only what a build needs of them.
      def copy(from, rel)
        raise BuildError, "#{from} is missing: the toolchain cannot be packed." unless File.file?(from)

        to = staged(rel)
        FileUtils.mkdir_p(File.dirname(to))
        FileUtils.cp(from, to)
        File.chmod(File.executable?(from) ? 0o755 : 0o644, to)
      end

      def write(rel, text)
        FileUtils.mkdir_p(File.dirname(staged(rel)))
        File.write(staged(rel), text)
        File.chmod(0o644, staged(rel))
      end

      def need(rel, where)
        raise BuildError, "#{rel} is missing in #{where}" unless File.exist?(staged(rel))
      end

      def staged(rel) = File.join(@stage, rel)

      def first_line(path)
        File.foreach(path).first.to_s.strip
      rescue Errno::ENOENT
        raise BuildError, "No #{path}"
      end
    end
  end
end
