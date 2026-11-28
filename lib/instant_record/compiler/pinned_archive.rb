require "digest"
require "fileutils"
require "net/http"
require "open3"
require "openssl"
require "tmpdir"
require "uri"
require_relative "runner"

module InstantRecord
  class Compiler
    # A folder for what is fetched or built per user, not per app.
    def self.cache_home
      base = ENV["XDG_CACHE_HOME"]
      base = File.join(Dir.home, ".cache") if base.nil? || base.empty?
      File.join(base, "instant_record")
    end

    # An archive named by URL and SHA-256, fetched once and unpacked into a
    # cache. A file that does not have that digest is never unpacked.
    #
    # INSTANT_RECORD_TOOLCHAIN_MIRROR names a folder or URL that holds archives
    # by file name, and INSTANT_RECORD_TOOLCHAIN_OFFLINE=1 forbids the network.
    class PinnedArchive
      class Error < BuildError; end

      MIRROR = "INSTANT_RECORD_TOOLCHAIN_MIRROR".freeze
      OFFLINE = "INSTANT_RECORD_TOOLCHAIN_OFFLINE".freeze
      REDIRECTS = 5
      LOOPBACK = %w[127.0.0.1 localhost ::1 [::1]].freeze
      NETWORK_ERRORS = [SocketError, SystemCallError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, Net::ProtocolError, Net::HTTPBadResponse].freeze
      private_constant :LOOPBACK, :NETWORK_ERRORS, :REDIRECTS

      attr_reader :name, :sha256

      # unpack: given the archive and an empty folder. By default tar, which
      # drops the archive's own top folder and takes only members, if any.
      def initialize(name:, url:, sha256:, root:, members: nil, command: "bin/rails instant_record:setup", out: $stderr, &unpack)
        raise ArgumentError, "#{name} has no valid SHA-256" unless sha256.to_s.match?(/\A[0-9a-f]{64}\z/)

        @name = name
        @url = url
        @sha256 = sha256
        @root = root
        @members = members
        @command = command
        @out = out
        @unpack = unpack || method(:untar)
      end

      def path
        File.join(@root, "#{@name}-#{@sha256[0, 16]}")
      end

      def present?
        File.file?(marker) && File.read(marker).strip == @sha256
      end

      # The unpacked folder.
      def ensure!
        return path if present?

        FileUtils.mkdir_p(@root)
        File.open(File.join(@root, ".#{File.basename(path)}.lock"), "a") do |lock|
          lock.flock(File::LOCK_EX)
          install unless present?
        end
        path
      end

      private

      def marker
        File.join(path, ".instant-record-archive")
      end

      def install
        Dir.mktmpdir(".#{@name}-", @root) do |temp|
          archive = File.join(temp, filename)
          digest = obtain(archive)
          unless digest == @sha256
            raise Error, "#{source} is not the pinned #{@name}: its SHA-256 is #{digest}, not #{@sha256}. Nothing was kept. " \
              "Run #{@command} again. If it is the same then, the file at its source changed: do not use it."
          end

          tree = File.join(temp, "tree")
          FileUtils.mkdir_p(tree)
          @unpack.call(archive, tree)
          File.write(File.join(tree, File.basename(marker)), "#{@sha256}\n")
          FileUtils.rm_rf(path)
          File.rename(tree, path)
        end
      end

      def filename
        File.basename(URI(@url).path)
      end

      # What is read: a local path, or a URL.
      def source
        mirror = ENV[MIRROR]
        return @url if mirror.nil? || mirror.empty?
        return "#{mirror.chomp('/')}/#{filename}" if mirror.match?(%r{\A\w+://})

        File.join(File.expand_path(mirror), filename)
      end

      # Copies the source to path and returns its digest.
      def obtain(path)
        from = source
        local = from.start_with?("file://") ? URI.decode_uri_component(URI(from).path) : from
        return copy(local, path) unless local.match?(%r{\A\w+://})

        raise Error, offline("#{OFFLINE} is set") if ENV[OFFLINE] == "1"

        @out.puts "Fetching #{@name} from #{from} (once, into #{@root})"
        begin
          download(URI(from), path)
        rescue *NETWORK_ERRORS => e
          raise Error, offline(e.message)
        end
      end

      def offline(reason)
        "#{@name} is not in #{@root} and could not be fetched from #{source}: #{reason}. " \
          "Connect and run #{@command}, or name a folder that holds #{filename} with #{MIRROR}."
      end

      def copy(local, path)
        raise Error, "No #{filename} at #{local}. Run #{@command} with #{MIRROR} unset, or put the file there." unless File.file?(local)

        FileUtils.cp(local, path)
        Digest::SHA256.file(path).hexdigest
      end

      def download(uri, path, redirects = REDIRECTS)
        unless uri.is_a?(URI::HTTPS) || (uri.is_a?(URI::HTTP) && LOOPBACK.include?(uri.host))
          raise Error, "#{@name} is fetched over https only, not from #{uri}."
        end

        onward = nil
        digest = Digest::SHA256.new
        Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 15, read_timeout: 60) do |http|
          http.request(Net::HTTP::Get.new(uri, "Accept-Encoding" => "identity")) do |response|
            case response
            when Net::HTTPRedirection
              onward = URI.join(uri, response["location"].to_s)
            when Net::HTTPOK
              File.open(path, "wb") do |file|
                response.read_body do |piece|
                  digest.update(piece)
                  file.write(piece)
                end
              end
            else
              raise Error, offline("the server answered #{response.code}")
            end
          end
        end
        return digest.hexdigest unless onward
        raise Error, offline("too many redirects") if redirects.zero?

        download(onward, path, redirects - 1)
      end

      def untar(archive, tree)
        top = File.basename(filename).sub(/\.(tar\.gz|tgz)\z/, "")
        output, status = Open3.capture2e("tar", "-xzf", archive, "-C", tree, "--strip-components=1", *Array(@members).map { |member| "#{top}/#{member}" })
        raise Error, "#{@name} could not be unpacked: #{output.strip}" unless status.success?
      rescue Errno::ENOENT
        raise Error, "tar is needed to unpack #{@name}."
      end
    end
  end
end
