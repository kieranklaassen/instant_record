# frozen_string_literal: true

require "json"
require "rack/files"
require "rack/mime"
require "rack/request"
require "rack/sendfile"

module InstantRecord
  # Serve the published browser artifact on the host chosen by the application.
  # The sync engine, health checks and non-navigation requests still reach Rails.
  class CompiledSite
    # A tab can receive the old HTML just before a deploy and request its
    # content-addressed worker or Wasm just after the release link switches.
    FINGERPRINTED = %r{\A/(?:app-[0-9a-f]+\.wasm|harness/[\w.-]+-[\w-]{8}\.js)\z}

    # Best first.
    ENCODINGS = { "br" => ".br", "gzip" => ".gz" }.freeze

    # A manifest changed more recently than this is read again on each request: a
    # second write within one timestamp tick would leave its stat the same.
    SETTLE_SECONDS = 2

    WASM_ASSET = %r{\A/app-[a-f0-9]+\.wasm\z}
    SLASH_RUN = %r{/+}
    PARAM_TOKEN = /:[a-zA-Z_]\w*/
    Q_ZERO = /\Aq=0(?:\.0*)?\z/
    # Rack::Files looks these up as they are written: nothing to unescape or clean.
    SIMPLE_PATH = %r{\A(?:/[^/.%\\\0][^/%\\\0]*)+\z}
    ASCII_DIGITS = /\A[0-9]+\z/
    # What browsers send. ACCEPT_PATTERNS takes the same headers and every other form.
    PLAIN_ACCEPT_PATTERNS = ENCODINGS.to_h { |encoding, _extension| [encoding, /(?:\A|, ?)#{Regexp.escape(encoding)}(?:,|\z)/] }.freeze
    ACCEPT_PATTERNS = ENCODINGS.to_h do |encoding, _extension|
      [encoding, /(?:\A|,)[ \t\r\n\f\v\0]*+#{Regexp.escape(encoding)}[ \t\r\n\f\v\0]*+(?:;[ \t\r\n\f\v\0]*+(?!q=0(?:\.0*)?[ \t\r\n\f\v\0]*+(?:;|,|\z))[^;,]*+)*(?:,|\z)/i]
    end.freeze
    CACHE_IMMUTABLE = "public, max-age=31536000, immutable"
    CACHE_NO_CACHE = "no-cache"
    INDEX_PATH = "/index.html"
    ManifestCache = Data.define(:stat, :routes, :index)
    RouteIndex = Data.define(:static, :by_segment, :fallback, :non_ascii_encoding)

    private_constant :SETTLE_SECONDS, :WASM_ASSET, :SLASH_RUN, :PARAM_TOKEN, :Q_ZERO, :SIMPLE_PATH,
      :ASCII_DIGITS, :PLAIN_ACCEPT_PATTERNS, :ACCEPT_PATTERNS, :CACHE_IMMUTABLE, :CACHE_NO_CACHE, :INDEX_PATH,
      :ManifestCache, :RouteIndex

    def initialize(app, host:, root:, sync_path:)
      @app = app
      @host = host
      @host_exact_authority = host.is_a?(String) && Rack::Request.new("HTTP_HOST" => host).host == host
      @host_colon = @host_exact_authority ? "#{host}:".freeze : nil
      @root = root
      @files = Rack::Files.new(root)
      @files_root = @files.root.chomp("/").freeze
      @releases = File.dirname(root)
      @sync_path = sync_path
      @sync_prefix = "#{sync_path}/".freeze
      @service_worker_path = File.join(root, "service-worker.js").freeze
      @manifest = File.join(root, "instant_record.manifest.json").freeze
      @index_disk_path = "#{@files_root}#{INDEX_PATH}".freeze
      # Written in one step and outside the instance, which may be frozen.
      @kept = [nil]
      @httpdate = [nil]
    end

    def call(env)
      method = env["REQUEST_METHOD"]
      return @app.call(env) unless method == "GET" || method == "HEAD"
      return @app.call(env) unless host_matches?(env)

      path = env["PATH_INFO"].to_s
      return @app.call(env) if path == "/up" || path == @sync_path || path.start_with?(@sync_prefix)

      if published_file?(path)
        serve_asset(env, path)
      elsif env["HTTP_ACCEPT"].to_s.include?("text/html") && local_island_path?(path)
        serve_index(env)
      else
        @app.call(env)
      end
    end

    private

    def published_file?(path)
      path.start_with?("/assets/", "/harness/") ||
        WASM_ASSET.match?(path) ||
        path == "/instant-record-release.json" ||
        path == "/instant_record.manifest.json" ||
        (path == "/service-worker.js" && File.file?(@service_worker_path))
    end

    # Rack::Request#host == @host, without its cost for the usual headers.
    def host_matches?(env)
      if @host_exact_authority && env["HTTP_FORWARDED"].nil? && env["HTTP_X_FORWARDED_HOST"].nil?
        http_host = env["HTTP_HOST"]
        return authority_matches?(http_host) if http_host.instance_of?(String)

        server_name = env["SERVER_NAME"]
        if http_host.nil? && server_name.instance_of?(String)
          port = env["SERVER_PORT"]
          return authority_matches?(server_name) if port.nil?
          return false unless server_name == @host
          return ASCII_DIGITS.match?(port) if port.instance_of?(String)
        end
      end

      Rack::Request.new(env).host == @host
    end

    def authority_matches?(authority)
      return true if authority == @host

      # As bytes, so a port that is not valid text is no match rather than an error.
      authority.start_with?(@host_colon) && ASCII_DIGITS.match?(authority.byteslice(@host_colon.bytesize..).b)
    end

    def serve_index(env)
      response = serve_file(env, @index_disk_path, ".html", CACHE_NO_CACHE)
      return response if response

      status, headers, body = @files.call(env.merge("PATH_INFO" => INDEX_PATH))
      headers["vary"] = "accept-encoding"
      headers["cache-control"] = CACHE_NO_CACHE
      [status, headers, body]
    end

    def serve_asset(env, path)
      immutable = FINGERPRINTED.match?(path)
      if path.valid_encoding? && SIMPLE_PATH.match?(path)
        response = serve_file(env, "#{@files_root}#{path}", File.extname(path), immutable ? CACHE_IMMUTABLE : CACHE_NO_CACHE)
        return response if response
      end

      status, headers, body = precompressed(env) || @files.call(env)
      if status == 404 && immutable
        Dir.glob(File.join(@releases, "[a-f0-9]" * 64)).each do |release|
          next unless File.file?(File.join(release, path.delete_prefix("/")))
          body.close if body.respond_to?(:close)
          status, headers, body = Rack::Files.new(release).call(env)
          break
        end
      end
      headers["vary"] = "accept-encoding"
      headers["cache-control"] = immutable && (status == 200 || status == 206 || status == 304) ? CACHE_IMMUTABLE : CACHE_NO_CACHE
      [status, headers, body]
    end

    # What Rack::Files answers for a file it can serve, in fewer steps. Nil leaves it to Rack::Files.
    # The build writes .br and .gz copies next to what compresses (WasmBuild#precompress).
    # A build without them, or a ranged request, is served as it is.
    def serve_file(env, disk_path, extension, cache_control)
      return unless env["HTTP_RANGE"].nil?

      if (accept_encoding = env["HTTP_ACCEPT_ENCODING"])
        ENCODINGS.each do |encoding, suffix|
          next unless accepts?(accept_encoding, encoding)

          candidate = "#{disk_path}#{suffix}"
          if (stat = stat_readable_file(candidate))
            return file_response(env, candidate, stat, mime_type(extension, "application/octet-stream"), encoding, cache_control)
          end
        end
      end

      stat = stat_readable_file(disk_path)
      file_response(env, disk_path, stat, mime_type(extension, "text/plain"), nil, cache_control) if stat
    end

    def precompressed(env)
      return if env["HTTP_RANGE"]

      path = env["PATH_INFO"]
      accept_encoding = env["HTTP_ACCEPT_ENCODING"]
      return unless accept_encoding

      ENCODINGS.each do |encoding, extension|
        next unless accepts?(accept_encoding, encoding)

        status, headers, body = @files.call(env.merge("PATH_INFO" => "#{path}#{extension}"))
        unless status == 200 || status == 304
          body.close if body.respond_to?(:close)
          next
        end
        headers["content-type"] = Rack::Mime.mime_type(File.extname(path), "application/octet-stream") if status == 200
        headers["content-encoding"] = encoding if status == 200
        return [status, headers, body]
      end
      nil
    end

    def stat_readable_file(disk_path)
      # First, because it does not raise for the copies a build leaves out.
      return unless File.readable?(disk_path)

      stat = File.stat(disk_path)
      stat if stat.file?
    rescue SystemCallError
      nil
    end

    def mime_type(extension, fallback)
      Rack::Mime::MIME_TYPES[extension] || Rack::Mime.mime_type(extension, fallback)
    end

    def file_response(env, disk_path, stat, mime_type, encoding, cache_control)
      last_modified = httpdate_for(stat.mtime)
      if env["HTTP_IF_MODIFIED_SINCE"] == last_modified
        return [304, { "vary" => "accept-encoding", "cache-control" => cache_control }, []]
      end

      size = stat.size
      size = File.read(disk_path).bytesize if size == 0
      headers = {
        "last-modified" => last_modified,
        "content-type" => mime_type,
        "content-length" => size.to_s,
        "content-encoding" => encoding,
        "vary" => "accept-encoding",
        "cache-control" => cache_control
      }
      headers.delete("content-encoding") unless encoding
      head = env["REQUEST_METHOD"] == "HEAD"
      [200, headers, head ? [] : Rack::Files::Iterator.new(disk_path, [0..size - 1], mime_type: mime_type, size: size)]
    end

    def httpdate_for(mtime)
      sec = mtime.to_i
      cached = @httpdate[0]
      return cached[1] if cached && cached[0] == sec

      formatted = mtime.httpdate.freeze
      @httpdate[0] = [sec, formatted].freeze
      formatted
    end

    def accepts?(header, encoding)
      str = header.to_s
      return false if str.empty?

      if str.valid_encoding?
        return PLAIN_ACCEPT_PATTERNS[encoding].match?(str) || ACCEPT_PATTERNS[encoding].match?(str)
      end

      str.downcase.split(",").any? do |item|
        name, *params = item.split(";").map(&:strip)
        name == encoding && params.none? { |param| param.match?(Q_ZERO) }
      end
    end

    def local_island_path?(path)
      stat = File.stat(@manifest)
      return true unless stat.file?

      cached = @kept[0]
      cached = nil unless cached && same_manifest?(cached.stat, stat)
      routes = cached ? cached.routes : read_local_routes
      return true if routes.empty?

      normalized = normalize_request_path(path)
      index = cached&.index
      return match_indexed_routes?(index, normalized) if index && index_encoding_safe?(index, normalized)

      routes.any? { |route| (route.is_a?(Regexp) ? route : route_pattern_to_regex(route)).match?(normalized) }
    rescue JSON::ParserError, SystemCallError
      true
    end

    def normalize_request_path(path)
      path = path.gsub(SLASH_RUN, "/") if !path.valid_encoding? || path.include?("//")
      path.length > 1 ? path.delete_suffix("/") : path
    end

    def same_manifest?(kept, stat)
      kept.ino == stat.ino &&
        kept.size == stat.size &&
        kept.dev == stat.dev &&
        (kept <=> stat) == 0 && # modification time, to the nanosecond
        kept.ctime == stat.ctime
    end

    def index_encoding_safe?(index, normalized)
      return false unless normalized.encoding.ascii_compatible?

      index.non_ascii_encoding.nil? || normalized.encoding == index.non_ascii_encoding || normalized.ascii_only?
    end

    def match_indexed_routes?(index, normalized)
      return true if index.static.key?(normalized)

      if normalized.start_with?("/")
        slash = normalized.byteindex("/", 1) || normalized.bytesize
        return true if index.by_segment[normalized.byteslice(1, slash - 1)]&.match?(normalized)
      end
      index.fallback.match?(normalized)
    end

    # Empty when the manifest leaves every path to the browser.
    def read_local_routes
      File.open(@manifest) do |file|
        # Taken before the read, so a write during it changes the identity.
        read_at = now
        stat = file.stat
        raw_routes = parse_routes(file.read)
        return raw_routes unless [stat.mtime, stat.ctime].max < read_at - SETTLE_SECONDS

        routes = raw_routes.map { |pattern| kept_pattern(pattern) }.freeze
        @kept[0] = ManifestCache.new(stat, routes, build_route_index(raw_routes, routes))
        routes
      end
    end

    # Nil when only matching the routes one by one gives the same answers.
    def build_route_index(raw_routes, routes)
      return unless routes.all?(Regexp)

      encodings = routes.select(&:fixed_encoding?).map(&:encoding).uniq
      return if encodings.length > 1

      static = {}
      by_segment = {}
      fallback = []
      raw_routes.zip(routes) do |pattern, regex|
        norm = normalize_route_pattern(pattern)
        segments = norm.delete_prefix("/").split("/")
        if segments.none? { |segment| dynamic_segment?(segment) }
          static[norm] = true
        elsif dynamic_segment?(segments[0])
          fallback << regex
        else
          (by_segment[segments[0]] ||= []) << regex
        end
      end

      by_segment.transform_values! { |list| Regexp.union(list) }
      RouteIndex.new(static.freeze, by_segment.freeze, Regexp.union(fallback), encodings.first)
    end

    def dynamic_segment?(segment)
      segment.start_with?("*", ":") || PARAM_TOKEN.match?(segment)
    end

    def normalize_route_pattern(pattern)
      norm = pattern.to_s.gsub(SLASH_RUN, "/")
      norm = "/#{norm}" unless norm.start_with?("/")
      norm = norm.delete_suffix("/") if norm.length > 1
      norm
    end

    def now
      Time.now
    end

    def parse_routes(json)
      data = JSON.parse(json)
      return [] unless data["mode"] == "island"

      Array(data["local_routes"]).select { |r| r["method"].to_s.upcase == "GET" && r["path"] }.map { |r| r["path"] }
    end

    # A pattern that cannot be built raises when a path reaches it, not before.
    def kept_pattern(pattern)
      route_pattern_to_regex(pattern)
    rescue StandardError
      pattern
    end

    def route_pattern_to_regex(pattern)
      norm = normalize_route_pattern(pattern)
      return /\A\/\z/ if norm == "/"

      segments = norm.delete_prefix("/").split("/").map do |segment|
        if segment.start_with?("*")
          ".+"
        elsif segment.start_with?(":")
          "[^/]+"
        else
          Regexp.escape(segment).gsub(PARAM_TOKEN, "[^/]+")
        end
      end
      /\A\/#{segments.join("/")}\/?\z/
    end
  end
end
