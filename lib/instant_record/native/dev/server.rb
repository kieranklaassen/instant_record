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
        # A phone that does not answer is one with no network.
        PATIENCE = 15
        BEAT = 5
        REASONS = { 200 => "OK", 400 => "Bad Request", 403 => "Forbidden", 404 => "Not Found", 413 => "Content Too Large", 415 => "Unsupported Media Type" }.freeze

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
          @lock = Mutex.new
          @listeners = []
          @calls = {}
          @socket = TCPServer.new("127.0.0.1", 0)
        end

        def url = "http://127.0.0.1:#{@socket.addr[1]}"

        def start
          @thread = Thread.new do
            loop { Thread.new(@socket.accept) { |peer| serve(peer) } }
          rescue IOError
            nil
          end
        end

        def stop
          @socket.close
          @lock.synchronize { @listeners.dup }.each { |queue| queue << nil }
        rescue IOError
          nil
        end

        # Tell every app that listens.
        def tell(news)
          @lock.synchronize { @listeners.each { |queue| queue << JSON.generate(news) } }
        end

        def listening = @lock.synchronize { @listeners.size }

        def offline=(on)
          @offline = on ? true : false
          tell("type" => "offline", "on" => @offline)
        end

        private

        def serve(peer)
          peer.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1)
          while (request = read(peer))
            break unless respond(peer, *request)
          end
        rescue SystemCallError, IOError
          nil
        ensure
          peer.close unless peer.closed?
        end

        def read(peer)
          line = peer.gets("\n", 8192) or return
          method, path, = line.split(" ")
          headers = {}
          taken = 0
          while (header = peer.gets("\n", 8192)) && header.strip != ""
            taken += header.bytesize
            return if taken > HEADERS_LIMIT

            name, value = header.split(":", 2)
            headers[name.to_s.strip.downcase] = value.to_s.strip
          end
          # Two ways to say how long a body is are one too many.
          return if headers.key?("transfer-encoding")

          size = headers["content-length"].to_i
          return [method, path, headers, nil] if size > LIMIT || size.negative?

          # A stranger's body is not read.
          [method, path, headers, refused(headers) || size.zero? ? "" : peer.read(size)]
        end

        def refused(headers)
          return Doors.refusal(headers) if Doors.refusal(headers)
          return "This needs the key." unless OpenSSL.secure_compare(headers[KEY_HEADER.downcase].to_s, @key)

          nil
        end

        # False when the connection ends with this answer.
        def respond(peer, method, path, headers, body)
          if (why = refused(headers))
            write(peer, 403, "error" => why)
            return false
          end
          return write(peer, 413, {}) && false if body.nil?
          return listen(peer) && false if method == "GET" && path == "/events"
          return write(peer, 404, {}) unless method == "POST"
          return write(peer, 415, {}) unless headers["content-type"].to_s.split(";").first.to_s.strip == "application/json"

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
          @lock.synchronize { @calls[call.id] = call }
          network = ->(request) { ask(call, request) }
          @call.call(input, network) do |answer|
            @lock.synchronize { @calls.delete(call.id) }
            call.said << answer
          end
          call.said.pop
        end

        def continue(input)
          call = @lock.synchronize { @calls[input["call"].to_s] }
          return { "ok" => false, "error" => "That call has ended." } unless call

          call.heard << [input["number"].to_i, input["answer"].to_s]
          call.said.pop
        end

        # An answer that comes too late is not the next question's, and a
        # phone that missed one is not waited for again.
        def ask(call, request)
          return "0\n" if call.gone

          call.number += 1
          call.said << { "call" => call.id, "number" => call.number, "wants" => request }
          until_then = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @patience
          while (left = until_then - Process.clock_gettime(Process::CLOCK_MONOTONIC)).positive?
            number, answer = call.heard.pop(timeout: left)
            return answer if number == call.number
          end
          call.gone = true
          "0\n"
        end

        def listen(peer)
          queue = Queue.new
          @lock.synchronize { @listeners << queue }
          peer.write("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n")
          peer.write("data: #{JSON.generate("type" => "hello", "offline" => @offline)}\n\n")
          loop do
            news = queue.pop(timeout: BEAT)
            break if news.nil? && @socket.closed?

            # A comment now and then, to learn of a phone that went away.
            peer.write(news ? "data: #{news}\n\n" : ":\n\n")
          end
          true
        ensure
          @lock.synchronize { @listeners.delete(queue) }
        end

        def write(peer, status, body)
          text =
            begin
              JSON.generate(body)
            rescue JSON::GeneratorError => error
              JSON.generate("ok" => false, "error" => "What came of it is not text: #{error.message.scrub}")
            end
          peer.write("HTTP/1.1 #{status} #{REASONS[status]}\r\nContent-Type: application/json\r\nContent-Length: #{text.bytesize}\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n\r\n#{text}")
          true
        end
      end
    end
  end
end
