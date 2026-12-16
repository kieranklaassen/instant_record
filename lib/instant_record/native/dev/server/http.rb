module InstantRecord
  module Native
    module Dev
      class Server
        private

        def read(peer)
          line = read_line(peer, too_long: 400) or return
          match = REQUEST_LINE.match(line.chomp("\n").chomp("\r")) or return reject(peer, 400)
          method, path, version = match[1], match[2], match[3]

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

          [method, path, version, headers, body]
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
        def respond(peer, method, path, version, headers, body)
          return listen(peer) && false if method == "GET" && path == "/events"

          status, payload = dispatch(method, path, headers, body)
          write(peer, status, payload, close: close_connection?(version, headers))
        end

        def dispatch(method, path, headers, body)
          return [404, {}] unless method == "POST"
          return [415, {}] unless headers["content-type"].to_s.split(";").first.to_s.strip.downcase == "application/json"

          input = JSON.parse(body)
          return [400, {}] unless input.is_a?(Hash)

          case path
          when "/call" then [200, begin_call(input)]
          when "/answer" then [200, continue(input)]
          when "/drawn" then [200, record_drawn(input)]
          when "/switch"
            self.offline = input["offline"] == true
            [200, { "offline" => offline, "listening" => listening }]
          else [404, {}]
          end
        rescue JSON::ParserError
          [400, {}]
        end

        def close_connection?(version, headers)
          connection = headers["connection"]
          return version == "1.0" if connection.nil? || connection.empty?

          tokens = connection.split(",").map { |token| token.strip.downcase }
          tokens.include?("close") || (version == "1.0" && !tokens.include?("keep-alive"))
        end

        def record_drawn(input)
          redraw = input["redraw"].to_i
          return {} unless redraw.positive?

          @drawn.call(redraw)
          {}
        rescue StandardError => error
          { "ok" => false, "error" => "#{error.class}: #{error.message}" }
        end

        def listen(peer)
          queue = Queue.new
          stopped, initial_offline = @lock.synchronize do
            if @stopped
              [true, false]
            else
              @listeners << queue
              [false, @offline]
            end
          end
          return true if stopped

          peer.write("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n")
          peer.write("data: #{JSON.generate("type" => "hello", "offline" => initial_offline)}\n\n")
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
