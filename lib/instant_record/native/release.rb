require "base64"
require "digest"
require "fileutils"
require "json"
require "openssl"
require_relative "release_patch"

module InstantRecord
  module Native
    # A compiled site as a release an installed app can take over the air: its
    # files, a list of them with their digests, and a signature of the list.
    # The app holds the public key and takes nothing else.
    #
    #   Release.write_key("config/native_release.key")      # once, and not in git
    #   Release.new(site: "…/dist", out: "public/native_release", key: File.read(…)).write
    #
    # A release's number only rises: an app takes a higher one than it has.
    # ReleaseStages offers one to some phones first.
    class Release
      LIST = "release.json"
      # How a release keeps records in the phone's database (Releases.database
      # in the Swift package). One more for a change an app's library would
      # not understand.
      DATABASE = 1
      # Not the device's: a site's copies for browsers, and its tools.
      LEFT_OUT = %w[.br .gz .map].freeze

      def self.write_key(path)
        raise ArgumentError, "#{path} is there already" if File.exist?(path)

        key = OpenSSL::PKey.generate_key("ED25519")
        FileUtils.mkdir_p(File.dirname(path))
        File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600) { |file| file.write(key.private_to_pem) }
        public_key(key)
      end

      # As the app is given it.
      def self.public_key(key)
        key = OpenSSL::PKey.read(key) if key.is_a?(String)
        Base64.strict_encode64(key.public_to_der[-32..])
      end

      # A patch that saves less than this much of the file is not kept.
      PATCH_WORTH = 0.8
      PATCH_LEAST = 4096

      # What a list is, from a file that holds it and its signature. Nothing
      # for one the key did not sign.
      def self.read(path, key)
        return unless File.file?(path)

        key = OpenSSL::PKey.read(key) if key.is_a?(String)
        signed = JSON.parse(File.read(path))
        JSON.parse(signed["list"]) if key.verify(nil, Base64.strict_decode64(signed["signature"]), signed["list"])
      rescue JSON::ParserError, ArgumentError, TypeError, NoMethodError
        nil
      end

      # The list and its signature in one file, so that neither is ever
      # read beside another's.
      def self.sign(list, key)
        JSON.generate("list" => list, "signature" => Base64.strict_encode64(key.sign(nil, list)))
      end

      def self.replace(target, text)
        FileUtils.mkdir_p(File.dirname(target))
        File.binwrite("#{target}.tmp", text)
        File.rename("#{target}.tmp", target)
      end

      def self.next_number = Time.now.utc.strftime("%Y%m%d%H%M%S").to_i

      # `everyone` also writes the list apps that name no channel read.
      # `before` is the list of the release patches are made against.
      def initialize(site:, out:, key:, number: self.class.next_number, requires: 1, everyone: true, before: nil)
        @site = File.expand_path(site)
        @out = File.expand_path(out)
        @key = OpenSSL::PKey.read(key)
        @number = number
        @requires = requires
        @everyone = everyone
        @before = before
      end

      def write
        raise ArgumentError, "No compiled site at #{@site}" unless File.file?(File.join(@site, "index.html"))

        files = site_files
        FileUtils.mkdir_p(@out)
        files.each { |path, digest| copy(path, digest) }
        patches = patches(files)
        list = { "number" => @number, "requires" => @requires, "routes" => routes, "files" => files }
        # An app that does not know of patches fetches whole files.
        list["patches"] = patches if patches.any?
        list["database"] = database if database
        # The lists go last, when every file they name is there.
        signed = self.class.sign(JSON.generate(list), @key)
        replace("lists/#{@number}.json", signed)
        replace(LIST, signed) if @everyone
        { number: @number, files: files.size, bytes: files.keys.sum { |path| File.size(File.join(@site, path)) }, patches: patches.size }
      end

      private

      def site_files
        Dir.glob("**/*", base: @site).select { |path| File.file?(File.join(@site, path)) }
          .reject { |path| LEFT_OUT.include?(File.extname(path)) || path == "service-worker.js" || path.start_with?("source/") }
          .sort.to_h { |path| [path, Digest::SHA256.file(File.join(@site, path)).hexdigest] }
      end

      def routes
        manifest = File.join(@site, "instant_record.manifest.json")
        return [] unless File.file?(manifest)

        (JSON.parse(File.read(manifest))["local_routes"] || []).map { |route| "#{(route["method"] || "GET").upcase} #{route["path"].to_s.sub(/\(.*\)\z/, "")}" }.uniq
      end

      # None for a site built before it could use the phone's database.
      def database
        built = File.join(@site, "instant-record-release.json")
        schema = File.file?(built) ? JSON.parse(File.read(built))["schema"].to_s : ""
        schema.empty? ? nil : "#{DATABASE}-#{schema}"
      end

      # By digest, so that a file two releases share is fetched once, and one
      # being replaced is never read half-written.
      def copy(path, digest)
        target = File.join(@out, "files", digest)
        return if File.file?(target)

        FileUtils.mkdir_p(File.dirname(target))
        FileUtils.cp(File.join(@site, path), "#{target}.tmp")
        File.rename("#{target}.tmp", target)
      end

      # For each file that is not in the release before: what to make it from
      # there, by digest.
      def patches(files)
        old = @before ? @before["files"] : {}
        had = old.values.uniq
        undigested = ->(path) { path.sub(/-[0-9A-Za-z_-]{6,}(?=\.[a-z]+\z)/, "-*") }
        alike = old.group_by { |path, _| undigested.(path) }
        files.each_with_object({}) do |(path, digest), found|
          next if had.include?(digest) || found.key?(digest)

          base = old[path] || alike[undigested.(path)]&.then { |pairs| pairs.first.last if pairs.one? }
          patch = patch(base, digest) if base
          found[digest] = { "from" => base, "patch" => patch } if patch
        end
      end

      def patch(base, digest)
        from, to = [base, digest].map { |name| File.join(@out, "files", name) }
        return unless File.file?(from) && File.size(to) >= PATCH_LEAST

        whole = File.binread(to)
        patch = ReleasePatch.make(File.binread(from), whole)
        return if patch.bytesize > Zlib::Deflate.deflate(whole).bytesize * PATCH_WORTH

        name = Digest::SHA256.hexdigest(patch)
        self.class.replace(File.join(@out, "files", name), patch)
        name
      end

      def replace(name, text) = self.class.replace(File.join(@out, name), text)
    end
  end
end
