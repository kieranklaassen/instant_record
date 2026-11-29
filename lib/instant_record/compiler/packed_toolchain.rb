require "digest"
require "json"
require "rubygems"
require_relative "pinned_archive"
require_relative "toolchain"
require_relative "../version"

module InstantRecord
  class Compiler
    # The toolchain as one archive for each platform, fetched by the first
    # compile into a cache that every app of this person uses. toolchain_lock.json
    # names the one version, and for each platform the archive's SHA-256 and the
    # digest of the list in it. A server that compiles nothing fetches nothing.
    class PackedToolchain < Toolchain
      NAME = "instant_record-toolchain".freeze
      FILE = "toolchain.json".freeze
      FORMAT = 1
      LOCK = File.expand_path("toolchain_lock.json", __dir__)
      RELEASES = "https://github.com/kieranklaassen/instant_record/releases/download".freeze
      # Hashed on every build. The doctor hashes every file.
      BINARIES = %w[spinel/bin/spinel spinel/bin/spin bin/roundhouse].freeze

      class Refused < BuildError; end

      class << self
        def lock
          JSON.parse(File.read(LOCK))
        end

        # RubyGems' name for this machine, without the version of its system.
        def platform(local = Gem::Platform.local)
          [local.cpu, local.os, ("musl" if local.version.to_s.start_with?("musl"))].compact.join("-")
        end

        def digest_of(data)
          Digest::SHA256.hexdigest(JSON.generate(data.except("digest")))
        end

        def archive_name(version, platform)
          "#{NAME}-#{version}-#{platform}.tar.gz"
        end

        # What was fetched before, or nil. It asks no network.
        def find(lock: self.lock, platform: self.platform)
          archive = archive(lock: lock, platform: platform) or return

          open(archive.ensure!, lock: lock, platform: platform) if archive.present?
        end

        # The same, fetched when it is not there yet. file: a copy of the archive.
        def fetch(lock: self.lock, platform: self.platform, file: nil)
          archive = archive(lock: lock, platform: platform, file: file)
          reason = archive && file || archive&.present? ? nil : unavailable(lock: lock, platform: platform)
          raise Toolchain::Missing, reason if reason || archive.nil?

          open(file ? archive.replace! : archive.ensure!, lock: lock, platform: platform)
        end

        # Why a compile could not fetch it, or nil.
        def unavailable(lock: self.lock, platform: self.platform)
          pinned = lock.dig("platforms", platform)
          return "No tools are packed for #{platform}. #{own_tools}" unless pinned
          return if pinned["published"] || !ENV[PinnedArchive::MIRROR].to_s.empty?

          "The toolchain is not published yet. Give a copy of it: #{Toolchain.setup_command} FILE=#{archive_name(lock.fetch('version'), platform)}. #{own_tools}"
        end

        def open(dir, lock: self.lock, platform: self.platform)
          file = File.join(dir, FILE)
          data = JSON.parse(File.read(file))
          check!(data, lock: lock, platform: platform)
          new(dir: dir, data: data)
        rescue JSON::ParserError, SystemCallError => e
          raise Refused, "#{file} cannot be read (#{e.message}). #{again(dir)}"
        end

        def again(dir)
          "Remove #{dir} and run #{Toolchain.setup_command}."
        end

        private

        def archive(lock:, platform:, file: nil)
          pinned = lock.dig("platforms", platform) or return

          version = lock.fetch("version")
          PinnedArchive.new(
            name: "toolchain", sha256: pinned.fetch("archive"), grows: true, root: File.join(Compiler.cache_home, "archives"), command: Toolchain.setup_command,
            url: "#{RELEASES}/toolchain-#{version}/#{archive_name(version, platform)}", file: file
          )
        end

        def check!(data, lock:, platform:)
          raise Refused, "The toolchain has format #{data['format'].inspect}, which this version of instant_record does not read." unless data["format"] == FORMAT
          raise Refused, "The toolchain is for #{data['platform']}, and this machine is #{platform}. #{own_tools}" unless data["platform"] == platform

          digest = digest_of(data)
          raise Refused, "The toolchain was changed: its list of files has the digest #{digest} and says #{data['digest']}." unless data["digest"] == digest

          pinned = lock.dig("platforms", platform, "digest")
          return if pinned == digest && data["version"] == lock.fetch("version")

          raise Refused, "The toolchain #{data['version']} has the digest #{digest}, and instant_record #{InstantRecord::VERSION} is pinned to #{lock.fetch('version')}, #{pinned}."
        end

        def own_tools
          "Or build the tools as compiled/README.md describes and name them in a toolchain.env."
        end
      end

      attr_reader :data, :dir

      def initialize(dir:, data:)
        @dir = dir
        @data = data
        home = Compiler.cache_home
        @archives = Array(data["downloads"]).to_h do |entry|
          archive = PinnedArchive.new(
            name: entry.fetch("name"), url: entry.fetch("url"), sha256: entry.fetch("sha256"),
            members: entry["members"], root: File.join(home, "archives"), command: Toolchain.setup_command
          )
          [entry.fetch("key"), archive]
        end
        super(path: File.join(dir, FILE), values: {
          "SPINEL_HOME" => File.join(dir, "spinel"),
          "ROUNDHOUSE_BIN" => File.join(dir, "bin/roundhouse"),
          "SQLITE_SRC" => File.join(dir, "sqlite"),
          "WEB_NODE_MODULES" => File.join(dir, "web/node_modules"),
          # A folder of its own, so an object of one toolchain is never linked by another.
          "CACHE" => File.join(home, "build", data.fetch("digest")[0, 16]),
          **@archives.transform_values(&:path)
        })
      end

      # What is fetched is fetched when a build first asks for it.
      def fetch(key)
        @archives[key.to_s]&.ensure!
        super
      end

      def fetch_downloads
        @archives.each_value(&:ensure!)
      end

      def own_web_modules? = true

      def version = data.fetch("version")

      def identity
        { "source" => "fetched", "version" => version, "digest" => data.fetch("digest") }
      end

      def describe
        "#{NAME} #{version} (#{data.fetch('platform')})"
      end

      # What a build asks before it starts.
      def check!
        wrong = altered(hashed: BINARIES)
        return if wrong.empty?

        raise Refused, "#{NAME} #{version} is not as it was built: #{wrong.first(3).join('; ')}. #{self.class.again(dir)}"
      end

      # What differs from the packed list. hashed: nil hashes every file.
      def altered(hashed: nil)
        data.fetch("files").filter_map do |rel, sha256, size, executable|
          path = File.join(dir, rel)
          if !File.file?(path)
            "#{rel} is missing"
          elsif File.size(path) != size
            "#{rel} has another size"
          elsif executable && !File.executable?(path)
            "#{rel} is not executable"
          elsif (hashed.nil? || hashed.include?(rel)) && Digest::SHA256.file(path).hexdigest != sha256
            "#{rel} has other bytes"
          end
        end
      end

      private

      def identity_checks
        wrong = altered
        detail = wrong.empty? ? "#{data.fetch('files').size} files as packed" : wrong.first(5).join("; ")
        super << Check.new(name: "packed files", status: wrong.empty? ? :ok : :fail, detail: detail)
      end

      # A missing download is not an error of the tools: it says what to run.
      def check_exec(name, path, hint)
        waiting = @archives.values.find { |archive| path&.start_with?("#{archive.path}/") && !archive.present? }
        return super unless waiting

        Check.new(name: name, status: :missing, detail: "not fetched yet: run #{Toolchain.setup_command}")
      end
    end
  end
end
