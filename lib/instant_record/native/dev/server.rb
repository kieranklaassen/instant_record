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
        REQUEST_LINE = /\A([A-Z]+) (\S+) HTTP\/(1\.[01])\z/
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
        Call = Struct.new(:id, :said, :heard, :number, :waiting, :gone)

        attr_reader :key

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
          @lock.synchronize { @listeners.each { |queue| deliver(queue, message) } }
          nil
        end

        def listening = @lock.synchronize { @listeners.size }

        def offline = @lock.synchronize { @offline }

        def offline=(on)
          value = on ? true : false
          message = JSON.generate("type" => "offline", "on" => value)
          @lock.synchronize do
            @offline = value
            @listeners.each { |queue| deliver(queue, message) }
          end
          value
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
      end
    end
  end
end

require_relative "server/http"
require_relative "server/calls"
