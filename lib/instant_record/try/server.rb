require "socket"
require "timeout"
require "uri"

module InstantRecord
  module Try
    # A static site on this machine only, with nothing but the standard library.
    # A page the app draws has no file: a browser's navigation gets index.html.
    class Server
      PORT = 4180
      HOST = "127.0.0.1".freeze
      SYNC = "/instant_record".freeze
      HEADER_LIMIT = 16_384
      SECONDS = 10
      DRAIN_SECONDS = 0.5
      DRAIN_LIMIT = 1_048_576
      CONNECTIONS = 64
      PIECE = 65_536
      TYPES = {
        ".html" => "text/html; charset=utf-8", ".js" => "text/javascript", ".mjs" => "text/javascript", ".css" => "text/css",
        ".wasm" => "application/wasm", ".json" => "application/json", ".svg" => "image/svg+xml", ".png" => "image/png",
        ".jpg" => "image/jpeg", ".webp" => "image/webp", ".ico" => "image/x-icon", ".woff2" => "font/woff2", ".txt" => "text/plain"
      }.freeze
      REASONS = { 200 => "OK", 400 => "Bad Request", 403 => "Forbidden", 404 => "Not Found", 405 => "Method Not Allowed" }.freeze

      attr_reader :port

      # A port in use gives way to a free one.
      def initialize(root:, port: PORT)
        @root = File.realpath(root)
        @socket = begin
          TCPServer.new(HOST, port)
        rescue Errno::EADDRINUSE
          TCPServer.new(HOST, 0)
        end
        @port = @socket.addr[1]
      end

      def url = "http://#{HOST}:#{@port}/"

      def run
        open = ThreadGroup.new
        loop do
          client = accept or next
          next client.close if open.list.size >= CONNECTIONS

          client.timeout = SECONDS
          thread = Thread.new(client) { |connection| serve(connection) }
          thread.report_on_exception = false
          open.add(thread)
        end
      rescue IOError, Errno::EBADF
        nil # closed
      end

      def close
        @socket.close unless @socket.closed?
      end

      private

      def accept
        @socket.accept
      rescue Errno::EMFILE, Errno::ENFILE, Errno::ECONNABORTED
        sleep 0.1
        nil
      end

      def serve(client)
        method, target, headers = Timeout.timeout(SECONDS) { read_request(client) }
        status, type, body, path = answer(method, target, headers)
        return unless status

        write_response(client, method, status, type, body, path)
        finish(client)
      rescue Timeout::Error, SystemCallError, IOError
        nil # the browser left
      ensure
        client.close
      end

      def write_response(client, method, status, type, body, path)
        size = path ? File.size(path) : body.bytesize
        client.write("HTTP/1.1 #{status} #{REASONS.fetch(status)}\r\nContent-Type: #{type}\r\nContent-Length: #{size}\r\n" \
          "Cache-Control: no-cache\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n")
        return if method == "HEAD"
        return client.write(body) unless path

        File.open(path, "rb") do |file|
          while (piece = file.read(PIECE))
            client.write(piece)
          end
        end
      end

      # Half-close first and drain any unread request body (RFC 9112 §9.6) so
      # closing the socket does not emit TCP RST over an unread response.
      def finish(client)
        client.shutdown(Socket::SHUT_WR)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + DRAIN_SECONDS
        drained = 0
        while drained < DRAIN_LIMIT
          left = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          break if left <= 0

          case (chunk = client.read_nonblock([PIECE, DRAIN_LIMIT - drained].min, exception: false))
          when nil then break
          when :wait_readable
            break unless client.wait_readable(left)
          else
            drained += chunk.bytesize
          end
        end
      rescue IOError, SystemCallError
        nil
      end

      def read_request(client)
        line = client.gets("\n", HEADER_LIMIT).to_s
        method, target, = line.split(" ")
        headers = {}
        left = HEADER_LIMIT
        while (header = client.gets("\n", left)) && header != "\r\n" && header != "\n"
          left -= header.bytesize
          break if left <= 0

          name, value = header.split(":", 2)
          headers[name.downcase] = value.to_s.strip
        end
        [method, target, headers]
      end

      def answer(method, target, headers)
        return plain(400, "Bad request") unless method && target&.start_with?("/")
        # A page elsewhere that resolves its name to this machine is not ours.
        return plain(403, "This server is for 127.0.0.1") unless headers["host"].to_s.match?(/\A(127\.0\.0\.1|localhost)(:\d+)?\z/)

        path = URI.decode_uri_component(target.split("?", 2).first)
        # Closed with no answer, as where no server is.
        return if path == SYNC || path.start_with?("#{SYNC}/")

        return plain(405, "GET and HEAD only") unless %w[GET HEAD].include?(method)

        # A page's address has no extension. The service worker asks for it without naming a type.
        page = File.extname(path).empty? && !path.start_with?("/assets/", "/harness/")
        file = site_file(path) || (site_file("/index.html") if page)
        file ? [200, TYPES.fetch(File.extname(file), "application/octet-stream"), nil, file] : plain(404, "Not found")
      rescue ArgumentError
        plain(400, "Bad request")
      end

      def site_file(path)
        full = File.realpath(File.join(@root, path))
        full if full.start_with?("#{@root}/") && File.file?(full)
      rescue SystemCallError
        nil
      end

      def plain(status, text)
        [status, "text/plain", "#{text}\n", nil]
      end
    end
  end
end
