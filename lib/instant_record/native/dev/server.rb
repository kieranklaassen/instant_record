require "json"
require "openssl"
require "securerandom"
require "socket"
require "instant_record/native/dev"

module InstantRecord
  module Native
    module Dev
      # The engine's door: HTTP on 127.0.0.1, on a free port, for those that
      # have the key and are no web page (Doors).
      #
      #   POST /call    {"session", "entry", "input"}   one entry point
      #   POST /answer  {"call", "number", "answer"}    what the network said
      #   GET  /events                                  kept open: redraws, offline
      #   POST /drawn   {"redraw"}                      a redraw is on the screen
      #   POST /switch  {"offline"}                     simulate no network
      #
      # A call is answered {"ok", "out", "notice", "reads"}, or {"ok": false,
      # "error"}, or, when the app asks for the network within it,
      # {"call", "number", "wants"}: the same is then waited for at /answer. The app
      # makes every request itself, so what it fetched is what it is given.
      class Server
        LIMIT = 64 * 1024 * 1024
        HEADERS_LIMIT = 64 * 1024
        LINE_LIMIT = 8192
        REQUEST_LINE = /\A([A-Z]+) (\S+) HTTP\/1\.[01]\z/
        HEADER_NAME = /\A[!#$%&'*+\-.^_`|~0-9A-Za-z]+\z/
        CONTENT_LENGTH = /\A[0-9]+\z/
        # A phone that does not answer is one with no network.
        PATIENCE = 15
        BEAT = 5
        STOP_GRACE = 0.5
        STOP_JOIN = 2.0
        STOPPED = { "ok" => false, "error" => "The server stopped." }.freeze
        REASONS = {
          200 => "OK",
          400 => "Bad Request",
          403 => "Forbidden",
          404 => "Not Found",
          413 => "Content Too Large",
          415 => "Unsupported Media Type",
          431 => "Request Header Fields Too Large"
        }.freeze

        # What was asked for, and the queues its two sides meet at.
        Call = Struct.new(:id, :said, :heard, :number, :gone)

        attr_reader :key, :offline

        # `call` runs an entry and yields each request for the network.
        # `drawn` is told of a redraw by its number.
        def initialize(call:, drawn: ->(*) {}, patience: PATIENCE)
          @call = call
          @drawn = drawn
          @patience = patience
          @key = SecureRandom.hex(32)
          @offline = false
          @stopped = false
          @lock = Mutex.new
          @listeners = []
          @calls = {}
          @peers = {}
          @peer_threads = {}
          @thread = nil
          @socket = TCPServer.new("127.0.0.1", 0)
        end

        def url = "http://127.0.0.1:#{@socket.addr[1]}"

        def start
          @lock.synchronize do
            return nil if @stopped
            return @thread if @thread&.alive?

            @thread = Thread.new { accept_loop }
          end
        end

        def stop
          accept_thread, listeners, calls, peers, peer_threads = @lock.synchronize do
            @stopped = true
            snapshot = [@thread, @listeners.dup, @calls.values, @peers.dup, @peer_threads.keys]
            @thread = nil
            @listeners.clear
            @calls.clear
            @peers.clear
            @peer_threads.clear
            snapshot
          end
          close_socket(@socket)
          listeners.each { |queue| deliver(queue, nil) }
          calls.each { |call| close_call(call) }
          idle_peers, busy_peers = peers.partition { |_peer, thread| thread.nil? }
          idle_peers.each { |peer, _| close_socket(peer) }
          if busy_peers.any?
            join_threads(busy_peers.map(&:last), STOP_GRACE)
            busy_peers.each { |peer, _| close_socket(peer) }
          end
          join_threads([accept_thread, *peer_threads], STOP_JOIN)
          nil
        end

        # Tell every app that listens.
        def tell(news)
          message = JSON.generate(news)
          @lock.synchronize { @listeners.dup }.each { |queue| deliver(queue, message) }
        end

        def listening = @lock.synchronize { @listeners.size }

        def offline=(on)
          @offline = on ? true : false
          tell("type" => "offline", "on" => @offline)
        end

        private

        def accept_loop
          loop do
            peer = @socket.accept
            spawn_peer(peer)
          end
        rescue IOError, Errno::EBADF
          nil
        end

        def spawn_peer(peer)
          registered = false
          @lock.synchronize do
            unless @stopped
              @peers[peer] = nil
              thread = Thread.new(peer) { |socket| serve(socket) }
              @peer_threads[thread] = true
              registered = true
            end
          end
        ensure
          unless registered
            @lock.synchronize { @peers.delete(peer) }
            close_socket(peer)
          end
        end

        def serve(peer)
          peer.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1)
          while (request = read(peer))
            mark_peer(peer, Thread.current)
            keep_open =
              begin
                respond(peer, *request)
              ensure
                mark_peer(peer, nil)
              end
            break unless keep_open
            break if stopped?
          end
        rescue SystemCallError, IOError
          nil
        ensure
          @lock.synchronize do
            @peers.delete(peer)
            @peer_threads.delete(Thread.current)
          end
          close_socket(peer)
        end

        def stopped? = @lock.synchronize { @stopped }

        def mark_peer(peer, thread)
          @lock.synchronize { @peers[peer] = thread if @peers.key?(peer) }
        end

        def close_socket(socket)
          socket.close unless socket.closed?
        rescue IOError, SystemCallError
          nil
        end

        def join_threads(threads, timeout)
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
          threads.each do |thread|
            next unless thread
            next if thread.equal?(Thread.current)

            remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
            thread.join(remaining.positive? ? remaining : 0)
          end
        end

        def read(peer)
          line = read_line(peer, too_long: 400) or return
          match = REQUEST_LINE.match(line.chomp("\n").chomp("\r")) or return reject(peer, 400)
          method, path = match[1], match[2]

          headers = {}
          taken = 0
          loop do
            header = read_line(peer, too_long: 431) or return
            break if header == "\r\n" || header == "\n"

            taken += header.bytesize
            return reject(peer, 431) if taken > HEADERS_LIMIT

            name, value = header.chomp("\n").chomp("\r").split(":", 2)
            return reject(peer, 400) if value.nil? || !HEADER_NAME.match?(name) || value.match?(/[\r\0]/)

            key = name.downcase
            cleaned = value.strip
            if key == "content-length" || key == "host"
              return reject(peer, 400) if headers.key?(key)

              headers[key] = cleaned
            elsif headers.key?(key)
              headers[key] = headers[key].empty? ? cleaned : "#{headers[key]}, #{cleaned}" unless cleaned.empty?
            else
              headers[key] = cleaned
            end
          end

          # Two ways to say how long a body is are one too many.
          return reject(peer, 400) if headers.key?("transfer-encoding")

          size =
            if headers.key?("content-length")
              return reject(peer, 400) unless CONTENT_LENGTH.match?(headers["content-length"])

              headers["content-length"].to_i
            else
              0
            end

          # A stranger's body is not read.
          if (why = refused(headers))
            return reject(peer, 403, "error" => why)
          end

          return reject(peer, 413) if size > LIMIT

          body = size.zero? ? "" : peer.read(size)
          return if body.nil? || body.bytesize < size

          [method, path, headers, body]
        end

        def read_line(peer, too_long:)
          line = peer.gets("\n", LINE_LIMIT) or return
          return line if line.end_with?("\n")

          reject(peer, too_long) if line.bytesize >= LINE_LIMIT
          nil
        end

        def refused(headers)
          if (why = Doors.refusal(headers))
            why
          elsif !OpenSSL.secure_compare(headers[KEY_HEADER.downcase].to_s, @key)
            "This needs the key."
          end
        end

        def reject(peer, status, body = {})
          write(peer, status, body, close: true)
          peer.shutdown(Socket::SHUT_WR)
          # Drain already-buffered framing bytes so close does not reset the
          # connection before the client reads the 400/431 response. A refused
          # or oversized request's body is never read.
          if status == 400 || status == 431
            16.times { peer.read_nonblock(4096) }
          end
          nil
        rescue IO::WaitReadable, EOFError, SystemCallError, IOError
          nil
        end

        # False when the connection ends with this answer.
        def respond(peer, method, path, headers, body)
          return listen(peer) && false if method == "GET" && path == "/events"
          return write(peer, 404, {}) unless method == "POST"
          return write(peer, 415, {}) unless headers["content-type"].to_s.split(";").first.to_s.strip.downcase == "application/json"

          input = JSON.parse(body)
          return write(peer, 400, {}) unless input.is_a?(Hash)

          case path
          when "/call" then write(peer, 200, begin_call(input))
          when "/answer" then write(peer, 200, continue(input))
          when "/drawn"
            @drawn.call(input["redraw"].to_i)
            write(peer, 200, {})
          when "/switch"
            self.offline = input["offline"] == true
            write(peer, 200, "offline" => offline, "listening" => listening)
          else write(peer, 404, {})
          end
        rescue JSON::ParserError
          write(peer, 400, {})
        end

        def begin_call(input)
          call = Call.new(SecureRandom.hex(16), Queue.new, Queue.new, 0, false)
          return STOPPED unless register_call(call)

          network = ->(request) { ask(call, request) }
          dispatched = false
          begin
            @call.call(input, network) do |answer|
              finish_call(call, answer)
            end
            dispatched = true
          rescue StandardError => error
            return { "ok" => false, "error" => "#{error.class}: #{error.message}" }
          ensure
            abort_call(call) unless dispatched
          end
          call.said.pop || STOPPED
        end

        def continue(input)
          call = @lock.synchronize { @calls[input["call"].to_s] }
          return { "ok" => false, "error" => "That call has ended." } unless call && deliver(call.heard, [input["number"].to_i, input["answer"].to_s])

          call.said.pop || STOPPED
        end

        # An answer that comes too late is not the next question's, and a
        # phone that missed one is not waited for again.
        def ask(call, request)
          return "0\n" if call.gone

          call.number += 1
          return "0\n" unless deliver(call.said, { "call" => call.id, "number" => call.number, "wants" => request })

          until_then = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @patience
          while (left = until_then - Process.clock_gettime(Process::CLOCK_MONOTONIC)).positive?
            reply = call.heard.pop(timeout: left)
            break if call.gone || (reply.nil? && call.heard.closed?)
            next unless reply

            number, answer = reply
            return answer if number == call.number
          end
          call.gone = true
          "0\n"
        end

        def register_call(call)
          @lock.synchronize do
            return false if @stopped

            @calls[call.id] = call
            true
          end
        end

        def finish_call(call, answer)
          @lock.synchronize { @calls.delete(call.id) }
          deliver(call.said, answer)
          close_call(call)
        end

        def abort_call(call)
          @lock.synchronize { @calls.delete(call.id) }
          close_call(call)
        end

        def close_call(call)
          call.gone = true
          call.heard.close
          call.said.close
        end

        def deliver(queue, value)
          queue << value
          true
        rescue ClosedQueueError
          false
        end

        def listen(peer)
          queue = Queue.new
          stopped = @lock.synchronize do
            @listeners << queue unless @stopped
            @stopped
          end
          return true if stopped

          peer.write("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n")
          peer.write("data: #{JSON.generate("type" => "hello", "offline" => @offline)}\n\n")
          loop do
            news = queue.pop(timeout: BEAT)
            break if news.nil? && (stopped? || @socket.closed?)

            # A comment now and then, to learn of a phone that went away.
            peer.write(news ? "data: #{news}\n\n" : ":\n\n")
          end
          true
        ensure
          @lock.synchronize { @listeners.delete(queue) }
        end

        def write(peer, status, body, close: false)
          text =
            begin
              JSON.generate(body)
            rescue JSON::GeneratorError => error
              JSON.generate("ok" => false, "error" => "What came of it is not text: #{error.message.scrub}")
            end
          closing = close || stopped?
          connection = closing ? "Connection: close\r\n" : ""
          peer.write("HTTP/1.1 #{status} #{REASONS[status]}\r\nContent-Type: application/json\r\nContent-Length: #{text.bytesize}\r\n#{connection}Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n\r\n#{text}")
          !closing
        end
      end
    end
  end
end
