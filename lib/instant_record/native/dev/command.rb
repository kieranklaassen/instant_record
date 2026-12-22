require "json"
require "net/http"
require "rbconfig"
require "uri"
require "instant_record/native/dev"

module InstantRecord
  module Native
    module Dev
      # bin/rails instant_record:dev: the Rails server, unless one already
      # answers, and the development engine beside it. Both end with it.
      class Command
        ENGINE = 'require "./config/application"; require "instant_record/native/dev/boot"; InstantRecord::Native::Dev::Boot.run'.freeze
        SIGNALS = %w[INT TERM HUP].freeze

        # Ask the running engine to simulate no network, or to stop doing so.
        def self.switch(root, offline:)
          state = Dev.running(root)
          return nil unless state.is_a?(Hash)

          url = state.fetch("url")
          key = state.fetch("key")
          return nil unless url.is_a?(String) && !url.empty? && key.is_a?(String) && !key.empty?
          return nil unless key.valid_encoding? && !key.match?(/[\r\n\0]/)

          uri = URI.parse(url)
          return nil unless uri.is_a?(URI::HTTP) && uri.scheme == "http" && uri.hostname && !uri.hostname.empty? && uri.port&.between?(1, 65_535)

          path = "#{uri.path.to_s.sub(%r{/+\z}, "")}/switch"
          reply = Net::HTTP.start(uri.hostname, uri.port, open_timeout: 2, read_timeout: 5) do |http|
            http.post(path, JSON.generate("offline" => offline), "Content-Type" => "application/json", HEADER => "1", KEY_HEADER => key)
          end
          return nil unless reply.is_a?(Net::HTTPSuccess) && reply.body.is_a?(String)

          parsed = JSON.parse(reply.body)
          parsed if parsed.is_a?(Hash)
        rescue SystemCallError, IOError, SocketError, Timeout::Error,
               Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Net::ProtocolError,
               JSON::ParserError, URI::InvalidURIError, KeyError
          nil
        end

        def self.reset(root)
          raise ArgumentError, "Stop bin/rails instant_record:dev first." if Dev.running(root)

          files = Dir[File.join(Dev.replicas(root), "*.sqlite3")]
          FileUtils.rm_rf(Dev.replicas(root))
          files.size
        end

        def initialize(root:, port:, out: $stdout, input: $stdin, server: nil, engine: nil)
          @root = root.to_s
          @port = port
          @out = out
          @input = input
          @server = server || [File.join(@root, "bin/rails"), "server", "-p", port.to_s]
          @engine = engine || [RbConfig.ruby, "-e", ENGINE]
          @children = {}
          @offline = false
          @previous_traps = nil
          @keys_thread = nil
          @stopping = false
        end

        def run
          raise ArgumentError, "The development engine already runs for this app." if Dev.running(@root)

          @stopping = false
          @out.sync = true if @out.respond_to?(:sync=)
          @previous_traps = {}
          SIGNALS.each { |name| @previous_traps[name] = trap(name) { raise Interrupt } }
          if answers?
            @out.puts "[native] Using the Rails server on port #{@port}."
          else
            @out.puts "[native] Starting the Rails server on port #{@port}."
            # A server that is told to detach from the terminal reads no keys.
            # Each app that follows the server's events holds one of its threads,
            # as one that was closed does until its stream ends.
            start("The Rails server", [{ "RAILS_MAX_THREADS" => ENV.fetch("RAILS_MAX_THREADS", "16") }, *@server])
          end
          start("The development engine", [{ "INSTANT_RECORD_DEV_PARENT" => Process.pid.to_s, "INSTANT_RECORD_DEV_SERVER" => @children.keys.first.to_s }, *@engine])
          @out.puts "[native] Type o and Return to simulate being offline, and again to be online. Control-C stops."
          keys
          watch
        rescue Interrupt
          0
        ensure
          stop
        end

        private

        def start(name, command)
          @children[spawn(*command, chdir: @root, in: File::NULL, pgroup: true)] = name
        end

        # The first child to end ends the others.
        def watch
          return 0 if @children.empty?

          pid, status = Process.wait2(-1)
          until @children.key?(pid)
            pid, status = Process.wait2(-1)
          end
          @out.puts "[native] #{@children.delete(pid)} stopped."
          status.success? ? 0 : 1
        rescue Errno::ECHILD
          @children.clear
          1
        end

        def stop
          @stopping = true
          saved_traps = @previous_traps
          @previous_traps = nil
          stop_traps = {}
          return if @children.empty?

          deadline = monotonic + 5
          # Asked again, it does not wait.
          SIGNALS.each { |name| stop_traps[name] = trap(name) { deadline = monotonic - 1 } }
          @children.each_key { |pid| signal("TERM", pid) }
          until @children.empty?
            @children.delete_if { |pid, _| ended?(pid) }
            break if @children.empty?

            @children.each_key { |pid| signal("KILL", pid) } if monotonic > deadline
            sleep 0.05
          end
        ensure
          begin
            stop_keys
          ensure
            stop_traps.merge(saved_traps || {}).each { |name, handler| trap(name, handler) }
          end
        end

        def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        def ended?(pid)
          !Process.wait(pid, Process::WNOHANG).nil?
        rescue Errno::ECHILD
          true
        end

        # The whole group: a server may have workers.
        def signal(name, pid)
          Process.kill("-#{name}", pid)
        rescue SystemCallError
          nil
        end

        def keys
          @keys_thread = Thread.new do
            while (line = next_key_line)
              next unless line.strip == "o"

              reply = self.class.switch(@root, offline: !@offline)
              @offline = reply["offline"] if reply
              @out.puts "[native] #{reply ? (@offline ? "Offline: the app has no network." : "Online.") : "The engine is not ready."}"
            end
          rescue IOError, SystemCallError
            nil
          end
        end

        def next_key_line
          return nil if @stopping

          if @input.is_a?(IO)
            until @stopping
              return nil if @input.closed?
              begin
                break if IO.select([@input], nil, nil, 0.1)
              rescue Errno::EINTR
                next
              end
            end
            return nil if @stopping
          end
          @input.gets
        end

        def stop_keys
          thread = @keys_thread
          @keys_thread = nil
          return unless thread
          return if thread.equal?(Thread.current)

          unless thread.join(0.25)
            thread.kill
            thread.join(0.5)
          end
        end

        # Anything that speaks HTTP on that port is taken for the app's server.
        def answers?
          Net::HTTP.start("localhost", @port, open_timeout: 1, read_timeout: 10) { |http| http.head("/") }
          true
        rescue SystemCallError, Net::OpenTimeout, EOFError
          false
        rescue StandardError
          true
        end
      end
    end
  end
end
