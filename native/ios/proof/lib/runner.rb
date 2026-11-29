require "securerandom"
require "fileutils"
require_relative "scenarios"
require_relative "results"
require_relative "workspace"
require_relative "errands"

module Proof
  # Runs scenarios, one after another, and records how each check went.
  class Runner
    RESULTS = File.join(ROOT, "results.json")
    TABLE = File.join(Workspace::REPO, "docs/ios/proof.md")

    # `team` and `device` run on an attached iPhone.
    def initialize(scenarios, out: $stdout, team: ENV["TEAM"], device: ENV["DEVICE"], results: Results.new(RESULTS), table: TABLE, toolchain: Workspace.toolchain, commit: nil, lock: File.join(Workspace::REPO, "tmp/proof/.lock"))
      @scenarios, @out, @team, @device, @results, @table, @toolchain = scenarios, out, team, device, results, table, toolchain
      @lock = lock
      @given = commit
      @workspaces, @simulators, @servers = {}, {}, []
      raise Refused, "Give DEVICE and TEAM together: a phone takes only an app that is signed" if @team.to_s.empty? != @device.to_s.empty?
    end

    # True when nothing failed. What did not run is not a failure, and is said.
    def run
      FileUtils.mkdir_p(File.dirname(@lock))
      # A second run would pull the working copies from under the first.
      alone = File.open(@lock, "w")
      raise Refused, "Another native:prove is running in this checkout" unless alone.flock(File::LOCK_EX | File::LOCK_NB)

      prove_all
    ensure
      alone&.close
    end

    private

    def prove_all
      previous = %w[TERM HUP].to_h { |name| [name, trap(name) { raise Interrupt }] }
      @scenarios.each do |scenario|
        places(scenario).each do |place|
          begun = current
          prove(scenario, place)
          # What was proven is neither when the tree moved under it.
          moved(scenario, place, begun) if current != begun
          write
        end
      end
      failed = @seen.to_a.count { |row| row["state"] == "fail" }
      missed = @seen.to_a.count { |row| row["state"] == "not_run" }
      @out.puts "#{@seen.to_a.size} checks: #{failed} failed, #{missed} did not run. See docs/ios/proof.md."
      failed.zero?
    ensure
      # Nothing cuts this short, and one step's fault stops no other.
      stops = %w[INT TERM HUP].to_h { |name| [name, trap(name, "IGNORE")] }
      [-> { write }, *@servers.map { |one| -> { one.down } }, *@simulators.values.map { |one| -> { one.delete } }].each do |step|
        step.call
      rescue StandardError => e
        @out.puts "  While cleaning up: #{e.message}"
      end
      stops.merge(previous || {}).each { |name, handler| trap(name, handler || "DEFAULT") }
    end

    def write
      @results.save
      File.write(@table, @results.markdown)
    end

    def current = @given || Proof.commit

    def moved(scenario, place, begun)
      @out.puts "  The tree changed while this ran"
      @results.rows.each { |row| row["commit"] = "#{begun.delete_suffix("+")}+" if row["scenario"] == scenario.key && row["device"] == place && @seen.to_a.include?(row) }
    end

    def phone? = !@device.to_s.empty?
    def places(scenario) = phone? ? ["iPhone (attached)"] : scenario.devices

    def prove(scenario, place)
      @out.puts "#{scenario.key} on #{place}"
      why = reason_not_to(scenario)
      return each_check(scenario) { |check| note(scenario, check, place, nil, "not_run", why) } if why

      place == "Mac" ? mac(scenario, place) : phone(scenario, place)
    rescue StandardError => e
      # Also a fault of the runner's: a check is never left as it was.
      # No such device is not the app's failure. All else is.
      state = e.message.start_with?("Not run: ") ? "not_run" : "fail"
      each_check(scenario) { |check| note(scenario, check, place, nil, state, e.message.delete_prefix("Not run: ")) unless said?(scenario, check, place) }
    end

    def reason_not_to(scenario)
      return "needs the simulator's disk, or a server on this Mac" if phone? && !scenario.device_ready
      return "no compiler toolchain (INSTANT_RECORD_TOOLCHAIN or compiled/toolchain.env)" if scenario.compiled? && @toolchain.nil?
      "needs a Mac with Xcode" unless RUBY_PLATFORM.include?("darwin")
    end

    def each_check(scenario, &block) = scenario.checks.each(&block)

    def note(scenario, check, place, os, state, words = nil)
      @out.puts "  #{{ "pass" => "pass", "fail" => "FAIL", "not_run" => "not run" }[state]}: #{Results.words(check)}#{": #{words}" if words}"
      (@seen ||= []) << @results.record(scenario: scenario.key, check: check, device: place, os: os, state: state, commit: current, note: words)
    end

    def said?(scenario, check, place) = @seen.to_a.any? { |row| row.values_at("scenario", "check", "device") == [scenario.key, check, place] }

    def workspace(name, edition = nil) = @workspaces[[name, edition]] ||= Workspace.new(name, out: @out, edition: edition)

    def simulator(place, log) = @simulators[place] ||= Simulator.make(place, log: log)

    def mac(scenario, place)
      work = workspace(scenario.rails)
      work.generate(scenario.generate)
      os = "macOS #{Sh.say("sw_vers", "-productVersion")}"
      Sh.run!("xcodebuild", "build", "-project", work.project(scenario.app), "-scheme", scenario.app, "-destination", "platform=macOS", "-derivedDataPath", work.derived, log: work.log)
      built, launched = MAC_CHECKS
      note(scenario, built, place, os, "pass")
      with_server(work, scenario) do |server|
        binary = File.join(work.derived, "Build/Products/Debug/#{scenario.app}.app/Contents/MacOS/#{scenario.app}")
        pid = Process.spawn(binary, "-server", server.url, "-ApplePersistenceIgnoreState", "YES", [:out, :err] => [work.log, "a"], pgroup: true)
        begin
          # The page was answered, and then asked for its script: it was drawn.
          wanted = %r{ANSWERED 200 / BY [^\n]*InstantRecordNative/1 macOS/.*ANSWERED 200 /assets/application-\h+\.js BY}m
          limit = Sh.now + 45
          sleep 0.5 until (asked = File.read(server.log).match?(wanted)) || Sh.now > limit
          sleep 3
          alive = Process.wait(pid, Process::WNOHANG).nil?
          pid = nil unless alive
          words = alive ? ("its first page was not answered and drawn" unless asked) : "it stopped"
          note(scenario, launched, place, os, words ? "fail" : "pass", words || "its first page and script were asked for; nothing was tapped")
        ensure
          Sh.stop(pid) if pid
        end
      end
    end

    def phone(scenario, place)
      work = workspace(scenario.rails)
      work.generate(scenario.generate)
      work.compile(phone? ? "iphoneos" : "iphonesimulator") if scenario.needs.include?(:native)
      second = nil
      if scenario.needs.include?(:wasm)
        second = workspace(scenario.rails, "two")
        second.compile("wasm")
      end
      simulator = phone? ? nil : simulator(place, work.log)
      bundle = work.bundle(scenario.app)
      simulator ? simulator.forget(bundle) : Sh.run("xcrun", "devicectl", "device", "uninstall", "app", "--device", @device, bundle, log: work.log, seconds: 120)
      with_server(work, scenario) do |server|
        key = OpenSSL::PKey.generate_key("ED25519").private_to_pem
        errands = simulator && Errands.new(server: server, simulator: simulator, bundle: bundle, app: work.path, release: second, key: key)
        test(scenario, place, work, server, simulator, errands, key)
      end
    end

    # The server of one scenario, from the data it begins with. An app that
    # speaks to none has none.
    def with_server(work, scenario)
      return yield(nil) unless File.exist?(File.join(work.path, "app/controllers/probe_controller.rb"))

      work.seed
      log = File.join(File.dirname(work.log), "server-#{scenario.key}.log")
      File.write(log, "")
      server = Server.new(app: work.path, log: log, env: work.env)
      @servers << server
      server.up
      yield server
    ensure
      server&.down
    end

    def test(scenario, place, work, server, simulator, errands, key)
      folder = File.join(File.dirname(work.log), "..", "runs", "#{scenario.key}-#{place.gsub(/\W+/, "")}")
      FileUtils.rm_rf(folder)
      FileUtils.mkdir_p(folder)
      log, bundle, signal = %w[xcodebuild.log result.xcresult signal].map { |name| File.expand_path(name, folder) }
      FileUtils.mkdir_p(signal)
      env = { "TEST_RUNNER_SERVER" => server&.url.to_s, "TEST_RUNNER_RELEASE_KEY" => InstantRecordKey.public(key) }
      env["TEST_RUNNER_SIGNAL"] = signal if errands
      signing = phone? ? ["DEVELOPMENT_TEAM=#{@team}", "-allowProvisioningUpdates"] : []
      destination = simulator ? simulator.destination : "platform=iOS,id=#{@device}"
      Sh.run("xcodebuild", "test", "-project", work.project(scenario.app), "-scheme", scenario.app, "-destination", destination, "-derivedDataPath", work.derived,
        "-resultBundlePath", bundle, "-only-testing:#{scenario.app}UITests/#{scenario.tests}", "-parallel-testing-enabled", "NO", *signing, log: log, env: env, seconds: 5400) do
        answer(signal, errands) if errands
      end
      said = Outcomes.read(bundle)
      os = simulator ? simulator.os : "iOS #{Outcomes.version(bundle)}".strip
      scenario.checks.each do |check|
        state, words = said[check]
        next note(scenario, check, place, os, "fail", "it never ran: #{Sh.last(log)}") unless state

        note(scenario, check, place, os, state, words || errands&.fact(check))
      end
    end

    # A request has a file of its own, so that one that was given up on is
    # never taken for the next.
    def answer(folder, errands)
      Dir[File.join(folder, "*.ask")].sort_by { |file| File.mtime(file) }.each do |file|
        said = "done"
        begin
          errands.do(File.read(file).strip)
        rescue StandardError => e
          said = e.message
        end
        FileUtils.rm_f(file)
        File.write("#{file}.part", said)
        File.rename("#{file}.part", file.sub(/\.ask\z/, ".said"))
      end
    end
  end

  # How each test method went, from Xcode's own result.
  module Outcomes
    module_function

    def read(bundle)
      return {} unless File.exist?(bundle)

      parse(Sh.say("xcrun", "xcresulttool", "get", "test-results", "tests", "--path", bundle))
    end

    def parse(json)
      found = {}
      walk(JSON.parse(json)["testNodes"] || []) do |node|
        next unless node["nodeType"] == "Test Case"

        state = { "Passed" => "pass", "Skipped" => "not_run" }.fetch(node["result"], "fail")
        found[node["name"].delete_suffix("()")] = [state, message(node)]
      end
      found
    rescue JSON::ParserError
      {}
    end

    # The phone's iOS, as Xcode names it.
    def version(bundle)
      found = JSON.parse(Sh.say("xcrun", "xcresulttool", "get", "test-results", "tests", "--path", bundle))
      found["devices"].to_a.filter_map { |device| device["osVersion"] }.first
    rescue JSON::ParserError
      nil
    end

    def message(node)
      words = nil
      walk(node["children"] || []) { |child| words ||= child["name"] if child["nodeType"] == "Failure Message" }
      words
    end

    def walk(nodes, &block)
      nodes.each do |node|
        yield node
        walk(node["children"] || [], &block)
      end
    end
  end

  module InstantRecordKey
    def self.public(pem) = Base64.strict_encode64(OpenSSL::PKey.read(pem).public_to_der[-32..])
  end

  # The commit that is proven, and a + when the tree has more than it. What
  # this writes itself does not count.
  def self.commit(repo = Workspace::REPO)
    sha = Sh.say("git", "-C", repo, "rev-parse", "--short=7", "HEAD")
    dirty = Sh.say("git", "-C", repo, "status", "--porcelain", "--", ".", ":!docs/ios/proof.md", ":!native/ios/proof/results.json")
    dirty.empty? ? sha : "#{sha}+"
  end
end
