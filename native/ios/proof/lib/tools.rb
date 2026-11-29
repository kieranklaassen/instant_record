require "json"
require "net/http"
require "open3"
require "socket"

module Proof
  class Trouble < StandardError; end

  # Commands, with what they said kept in a log.
  module Sh
    module_function

    def run(*command, log:, env: {}, chdir: nil, seconds: 3600)
      options = { [:out, :err] => [log, "a"], pgroup: true }
      options[:chdir] = chdir if chdir
      # Not the runner's bundle: the app has its own.
      pid = clean { Process.spawn(env, *command, options) }
      limit = now + seconds
      until (done = Process.wait2(pid, Process::WNOHANG))
        yield if block_given?
        if now > limit
          stop(pid)
          raise Trouble, "#{command.first(3).join(" ")} took longer than #{seconds} seconds"
        end
        sleep 0.2
      end
      done.last.success?
    rescue Exception
      stop(pid) if pid && done.nil?
      raise
    end

    def run!(*command, log:, **rest)
      from = File.size?(log) || 0
      run(*command, log: log, **rest) or raise Trouble, "#{command.map(&:to_s).first(4).join(" ")} failed: #{last(log, from)} (#{log.delete_prefix("#{Workspace::REPO}/")})"
    end

    # What a command says. One that does not end is given up on.
    def say(*command, seconds: 120)
      Open3.popen2e(*command, pgroup: true) do |input, output, process|
        input.close
        reading = Thread.new { output.read }
        next reading.value.strip if reading.join(seconds)

        stop(process.pid)
        raise Trouble, "#{command.first(3).join(" ")} did not answer in #{seconds} seconds"
      end
    end

    # The last line that says what is wrong, of those written since `from`.
    def last(log, from = 0)
      lines = File.binread(log, nil, from).to_s.force_encoding("UTF-8").scrub.lines.map(&:strip).reject(&:empty?).last(400)
      lines.grep(/error:|Error\b|failed/i).last || lines.last || "it said nothing"
    end

    def stop(pid)
      signal("TERM", pid)
      20.times { return if Process.wait(pid, Process::WNOHANG); sleep 0.25 }
      signal("KILL", pid)
      Process.wait(pid)
    rescue Errno::ECHILD
      nil
    end

    # macOS says EPERM of a group whose processes have ended and not been waited for.
    def signal(name, pid)
      Process.kill(name, -pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end

    def clean(&block) = defined?(Bundler) ? Bundler.with_unbundled_env(&block) : yield
    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  # The small Rails server of a scenario. One of its own, on a free port.
  class Server
    attr_reader :port, :log

    def initialize(app:, log:, env:, host: "localhost")
      @app, @log, @env, @host = app, log, env, host
      @port = TCPServer.open("127.0.0.1", 0) { |taken| taken.addr[1] }
    end

    def url = "http://#{@host}:#{@port}"

    def up
      return if @pid && Process.wait(@pid, Process::WNOHANG).nil? && answers?

      down
      bind = @host == "localhost" ? "127.0.0.1" : "0.0.0.0"
      binds = ["-b", "tcp://#{bind}:#{@port}"]
      # localhost may be either of these, and a phone asks ::1 first.
      binds += ["-b", "tcp://[::1]:#{@port}"] if @host == "localhost"
      @pid = Sh.clean { Process.spawn(@env, "bundle", "exec", "puma", "-t", "1:12", *binds, "config.ru", chdir: @app, [:out, :err] => [@log, "a"], pgroup: true) }
      limit = Sh.now + 60
      until answers?
        raise Trouble, "The server stopped while starting: #{Sh.last(@log)}" if Process.wait(@pid, Process::WNOHANG).tap { |gone| @pid = nil if gone }
        raise Trouble, "The server did not start: #{Sh.last(@log)}" if Sh.now > limit

        sleep 0.2
      end
    end

    def down
      return unless @pid

      Sh.stop(@pid)
      @pid = nil
    end

    def get(path) = Net::HTTP.get(URI("http://127.0.0.1:#{@port}#{path}"))

    private

    def answers?
      Net::HTTP.get_response(URI("http://127.0.0.1:#{@port}/up")).is_a?(Net::HTTPSuccess)
    rescue SystemCallError, EOFError, Net::OpenTimeout, Net::ReadTimeout
      false
    end
  end

  # A simulator made for this run, and deleted after it.
  class Simulator
    PREFIX = ENV.fetch("PROOF_SIMULATOR", "instant-record-proof")
    attr_reader :udid, :os

    def self.make(kind, log:)
      wanted = DEVICES.fetch(kind)
      known = JSON.parse(Sh.say("xcrun", "simctl", "list", "-j", "runtimes", "devicetypes"))
      raise Trouble, "Not run: this Xcode has no #{kind} simulator" unless known["devicetypes"].any? { |type| type["identifier"] == wanted[:type] }

      runtime = known["runtimes"].select { |one| one["isAvailable"] && one["identifier"].match?(wanted[:runtime]) }.max_by { |one| Gem::Version.new(one["version"]) }
      raise Trouble, "Not run: this Xcode has no iOS that a #{kind} runs" unless runtime

      new(kind, wanted[:type], runtime, log)
    end

    def initialize(kind, type, runtime, log)
      @os = "iOS #{runtime["version"]} (#{runtime["buildversion"]})"
      @log = log
      @udid = Sh.say("xcrun", "simctl", "create", "#{PREFIX}-#{kind.delete(" ")}-#{Process.pid}", type, runtime["identifier"]).lines.last.to_s.strip
      raise Trouble, "No simulator: #{@udid}" unless @udid.match?(/\A[0-9A-F-]{36}\z/)

      begin
        Sh.run("xcrun", "simctl", "boot", @udid, log: log)
        Sh.run!("xcrun", "simctl", "bootstatus", @udid, "-b", log: log, seconds: 600)
      rescue Trouble => e
        delete
        # A busy Mac's doing, and nothing the app did.
        raise Trouble, "Not run: the simulator did not start: #{e.message}"
      rescue Exception
        delete
        raise
      end
    end

    def destination = "platform=iOS Simulator,id=#{@udid}"
    def forget(bundle) = Sh.run("xcrun", "simctl", "uninstall", @udid, bundle, log: @log)

    # A folder of the app's, on this Mac. `what` is "data", or an App Group.
    def folder(bundle, what = "data")
      said = Sh.say("xcrun", "simctl", "get_app_container", @udid, bundle, what == "data" ? "data" : "groups").lines.map(&:strip)
      found = what == "data" ? said.last.to_s : said.filter_map { |line| line.split("\t", 2)[1] if line.start_with?("#{what}\t") }.first.to_s
      raise Trouble, "The app has no #{what} folder: #{found}" unless File.directory?(found)

      found
    end

    def delete
      begin
        Sh.run("xcrun", "simctl", "shutdown", @udid, log: @log, seconds: 120)
      rescue StandardError
        nil
      end
      Sh.run("xcrun", "simctl", "delete", @udid, log: @log, seconds: 120)
    end
  end
end
