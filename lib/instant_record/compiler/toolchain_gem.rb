require "digest"
require "json"
require "rubygems"
require_relative "pinned_archive"
require_relative "toolchain"
require_relative "../version"

module InstantRecord
  class Compiler
    # The toolchain in the instant_record-toolchain gem. Its files are used
    # where RubyGems put them; what is too large for a gem is fetched once.
    # toolchain_lock.json names the one version and digest that is used here.
    class ToolchainGem < Toolchain
      NAME = "instant_record-toolchain".freeze
      FILE = "toolchain.json".freeze
      FORMAT = 1
      LOCK = File.expand_path("toolchain_lock.json", __dir__)
      DIGEST_OVERRIDE = "INSTANT_RECORD_TOOLCHAIN_DIGEST".freeze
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

        # The installed gem, checked against the lock, or nil where there is none.
        def find(dirs: installed_dirs, lock: self.lock, platform: self.platform)
          return if dirs.empty?

          exact = "#{NAME}-#{lock.fetch('version')}"
          dir = dirs.find { |path| File.basename(path) == "#{exact}-#{platform}" } ||
            dirs.find { |path| File.basename(path).start_with?(exact) } || dirs.first
          open(dir, lock: lock, platform: platform)
        end

        def open(dir, lock: self.lock, platform: self.platform)
          file = File.join(dir, FILE)
          unless File.file?(file)
            raise Refused, "#{File.basename(dir)} holds no tools for #{platform}. #{own_tools}"
          end

          data = JSON.parse(File.read(file))
          check!(data, lock: lock, platform: platform)
          new(dir: dir, data: data)
        rescue JSON::ParserError => e
          raise Refused, "#{file} cannot be read (#{e.message}). #{again}"
        end

        # A bundle that has the gem, else any folder RubyGems installs into: only
        # files are read from it, so it need not be in the bundle.
        def installed_dirs
          bundled = Gem.loaded_specs[NAME]&.full_gem_path
          ([bundled] + Gem.path.flat_map { |path| Dir.glob(File.join(path, "gems", "#{NAME}-[0-9]*")) }).compact.select { |dir| File.directory?(dir) }.uniq
        end

        # By file: the name is not to be asked of rubygems.org before it is published.
        def again
          "Install it again: #{Toolchain.setup_command} GEM=<the gem's file>"
        end

        private

        def check!(data, lock:, platform:)
          raise Refused, "#{NAME} has format #{data['format'].inspect}, which this version of instant_record does not read." unless data["format"] == FORMAT
          raise Refused, "#{NAME} #{data['version']} is for #{data['platform']}, and this machine is #{platform}. #{own_tools}" unless data["platform"] == platform

          digest = digest_of(data)
          unless data["digest"] == digest
            raise Refused, "#{NAME} #{data['version']} was changed: its list of files has the digest #{digest} and says #{data['digest']}. #{again}"
          end

          accepted = ENV[DIGEST_OVERRIDE]
          if accepted && !accepted.empty?
            return if accepted == digest

            raise Refused, "#{NAME} #{data['version']} has the digest #{digest}, and #{DIGEST_OVERRIDE} accepts only #{accepted}."
          end

          version = lock.fetch("version")
          unless data["version"] == version
            raise Refused, "instant_record #{InstantRecord::VERSION} is pinned to #{NAME} #{version}, and #{data['version']} is installed. Run #{Toolchain.setup_command}."
          end

          pinned = lock.dig("platforms", platform)
          return if pinned == digest

          raise Refused, "No digest of #{NAME} #{version} is pinned for #{platform}. #{own_tools}" unless pinned

          raise Refused, "#{NAME} #{version} has the digest #{digest}, and instant_record is pinned to #{pinned}. " \
            "Install the pinned gem, or set #{DIGEST_OVERRIDE}=#{digest} for one you built yourself."
        end

        def own_tools
          "Build the tools as compiled/README.md describes and name them in a toolchain.env."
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
        { "source" => "gem", "version" => version, "digest" => data.fetch("digest") }
      end

      def describe
        "#{NAME} #{version} (#{data.fetch('platform')})"
      end

      # What a build asks before it starts.
      def check!
        wrong = altered(hashed: BINARIES)
        return if wrong.empty?

        raise Refused, "#{NAME} #{version} is not as it was built: #{wrong.first(3).join('; ')}. #{self.class.again}"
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
        super << Check.new(name: "gem files", status: wrong.empty? ? :ok : :fail, detail: detail)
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
