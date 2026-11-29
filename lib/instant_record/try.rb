require "digest"
require "fileutils"
require "rbconfig"
require "rubygems/package"
require "zlib"
require_relative "compiler/pinned_archive"
require_relative "try/server"

module InstantRecord
  # A prebuilt demo, opened in a browser with no toolchain, no Rails server and
  # no network. The site is a compiled one, as instant_record:compile writes it.
  module Try
    class Error < StandardError; end

    ARCHIVE_NAME = "instant_record-try.tar.gz".freeze
    # The demo as a pinned download. Nothing is published there yet: until it
    # is, there is no digest, and a folder or a local archive is needed.
    ARCHIVE_URL = "https://github.com/kieranklaassen/instant_record/releases/download/try-1/#{ARCHIVE_NAME}".freeze
    ARCHIVE_SHA256 = nil
    COPIES = %w[.br .gz].freeze

    module_function

    # site: a folder. archive: a local file, held to sha256 where one is given.
    # With neither, the pinned download.
    def run(site: ENV["SITE"], archive: ENV["ARCHIVE"], sha256: ENV["SHA256"], port: ENV.fetch("PORT", Server::PORT).to_i, open: ENV["OPEN"] != "0", out: $stdout)
      raise Error, "PORT is from 0 to 65535, not #{port}" unless (0..65_535).cover?(port)

      root = folder(site: site, archive: archive, sha256: sha256)
      server = begin
        Server.new(root: root, port: port)
      rescue SystemCallError => e
        raise Error, "Port #{port} could not be opened: #{e.message}. Name another with PORT="
      end
      out.puts "The demo is at #{server.url} (no server behind it: what you write stays in this browser). Ctrl-C stops it."
      out.flush
      browse(server.url) if open
      server.run
    rescue Interrupt
      out.puts
    ensure
      server&.close
    end

    def folder(site: nil, archive: nil, sha256: nil)
      return site_folder(File.expand_path(site)) if given?(site)
      return unpacked(local(archive, sha256)) if given?(archive)

      unless ARCHIVE_SHA256
        raise Error, "The demo's archive is not published yet. Name one: ARCHIVE=path/to/#{ARCHIVE_NAME}, or SITE=path/to/a/compiled/site. " \
          "In a checkout, bundle exec rake compile makes a site and rake try:archive packs it."
      end
      unpacked(pinned(ARCHIVE_SHA256, url: ARCHIVE_URL))
    end

    # The same site gives the same bytes.
    def pack(site:, out:)
      # The time the tar writer gives each file, which is now otherwise.
      ENV["SOURCE_DATE_EPOCH"] ||= "315619200"
      site = site_folder(File.expand_path(site))
      FileUtils.mkdir_p(File.dirname(out))
      names = Dir.glob("**/*", base: site).select { |name| File.file?(File.join(site, name)) }.sort
      File.open(out, "wb") do |file|
        gzip = Zlib::GzipWriter.new(file, Zlib::BEST_COMPRESSION)
        gzip.mtime = 1
        Gem::Package::TarWriter.new(gzip) do |tar|
          names.each do |name|
            next if COPIES.include?(File.extname(name))

            body = File.binread(File.join(site, name))
            tar.add_file_simple(name, 0o644, body.bytesize) { |entry| entry.write(body) }
          end
        end
        gzip.finish
      end
      out
    rescue Gem::Package::TooLongFileName => e
      FileUtils.rm_f(out)
      raise Error, "#{site} holds a name too long for an archive: #{e.message}"
    end

    # Regular files inside the folder, and nothing else.
    def unpack(archive, folder)
      Zlib::GzipReader.open(archive) do |gzip|
        Gem::Package::TarReader.new(gzip).each do |entry|
          next if entry.directory?

          target = File.expand_path("./#{entry.full_name}", folder)
          unless entry.file? && target.start_with?("#{File.expand_path(folder)}/")
            raise Error, "#{archive} holds #{entry.full_name.inspect}, which is not a file of a site. Nothing was kept."
          end

          FileUtils.mkdir_p(File.dirname(target))
          File.open(target, "wb") { |file| IO.copy_stream(entry, file) }
        end
      end
      site_folder(folder)
    rescue Zlib::Error, Gem::Package::Error, EOFError, ArgumentError => e
      raise Error, "#{archive} is not a whole archive: #{e.message}"
    end

    def local(archive, sha256)
      path = File.expand_path(archive)
      raise Error, "No archive at #{path}" unless File.file?(path)

      wanted = given?(sha256) ? sha256.strip.downcase : Digest::SHA256.file(path).hexdigest
      raise Error, "SHA256 is 64 hexadecimal digits, not #{sha256.inspect}" unless wanted.match?(/\A\h{64}\z/)

      pinned(wanted, file: path)
    end

    def pinned(sha256, **source)
      Compiler::PinnedArchive.new(
        **source, name: "try", sha256: sha256, root: File.join(Compiler.cache_home, "try"),
        command: "instant_record_try", &method(:unpack)
      )
    end

    def unpacked(archive)
      site_folder(archive.ensure!)
    end

    def site_folder(path)
      return path if File.file?(File.join(path, "index.html"))

      raise Error, "#{path} holds no compiled site (no index.html)"
    end

    def browse(url)
      command = RbConfig::CONFIG["host_os"].match?(/darwin/) ? "open" : "xdg-open"
      pid = Process.spawn(command, url, out: File::NULL, err: File::NULL)
      Process.detach(pid)
    rescue SystemCallError
      nil
    end

    def given?(value)
      !value.to_s.empty?
    end
  end
end
