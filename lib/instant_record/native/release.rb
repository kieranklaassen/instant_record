require "base64"
require "digest"
require "fileutils"
require "json"
require "openssl"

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

      def initialize(site:, out:, key:, number: Time.now.utc.strftime("%Y%m%d%H%M%S").to_i, requires: 1)
        @site = File.expand_path(site)
        @out = File.expand_path(out)
        @key = OpenSSL::PKey.read(key)
        @number = number
        @requires = requires
      end

      def write
        raise ArgumentError, "No compiled site at #{@site}" unless File.file?(File.join(@site, "index.html"))

        files = site_files
        list = JSON.generate({ "number" => @number, "requires" => @requires, "routes" => routes, "files" => files, "database" => database }.compact)
        FileUtils.mkdir_p(@out)
        files.each { |path, digest| copy(path, digest) }
        # The list and its signature in one file, so that neither is ever
        # read beside another's. It goes last, when every file it names is there.
        replace(LIST, JSON.generate("list" => list, "signature" => Base64.strict_encode64(@key.sign(nil, list))))
        { number: @number, files: files.size, bytes: files.keys.sum { |path| File.size(File.join(@site, path)) } }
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

      def replace(name, text)
        target = File.join(@out, name)
        File.write("#{target}.tmp", text)
        File.rename("#{target}.tmp", target)
      end
    end
  end
end
