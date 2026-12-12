require "minitest/autorun"
require "stringio"
require "tmpdir"
require File.expand_path("../native/ios/proof/lib/runner", __dir__)

# The runner of native/ios/proof, without a simulator.
class NativeProofTest < Minitest::Test
  def setup = @folder = Dir.mktmpdir("proof")
  def teardown = FileUtils.remove_entry(@folder)

  def results(rows = nil)
    file = File.join(@folder, "results.json")
    File.write(file, JSON.generate(rows)) if rows
    Proof::Results.new(file)
  end

  def test_a_simulator_that_does_not_start_is_no_failure_of_the_app
    sh = Proof::Sh.singleton_class
    kept = %i[say run run!].to_h { |name| [name, Proof::Sh.method(name)] }
    asked = []
    kept.each_key { |name| sh.remove_method(name) }
    sh.define_method(:say) { |*_command, **_rest| "0" * 8 + "-0000-0000-0000-" + "0" * 12 }
    sh.define_method(:run) { |*command, **_rest| asked << command[2] }
    sh.define_method(:run!) { |*_command, **_rest| raise Proof::Trouble, "bootstatus took longer than 600 seconds" }
    error = assert_raises(Proof::Trouble) { Proof::Simulator.new("iPhone", "type", { "version" => "27.2", "buildversion" => "x", "identifier" => "y" }, "log") }
    assert_match(/\ANot run: the simulator did not start/, error.message)
    assert_includes asked, "delete", "and is not left behind"
  ensure
    kept&.each do |name, method|
      sh.remove_method(name) if sh.method_defined?(name, false)
      sh.define_method(name, method)
    end
  end

  def runner(keys, **given)
    Proof::Runner.new(Proof.choose(keys), **{ out: StringIO.new, team: nil, device: nil, results: results, table: File.join(@folder, "proof.md"), commit: "abc1234", lock: File.join(@folder, "lock") }.merge(given))
  end

  def test_the_table_is_what_the_results_say
    assert_equal Proof::Results.new(Proof::Runner::RESULTS).markdown, File.read(Proof::Runner::TABLE), "docs/ios/proof.md was edited, or a check has another name now: run rake native:prove:table"
  end

  def test_an_unknown_scenario_is_named_with_those_there_are
    error = assert_raises(Proof::Refused) { Proof.choose(%w[hybrid nonsense]) }
    assert_match "nonsense", error.message
    assert_match "broken_release", error.message
    assert_equal Proof::SCENARIOS, Proof.choose([])
  end

  def test_every_scenario_has_checks_and_no_two_share_a_key
    Proof::SCENARIOS.each { |scenario| refute_empty scenario.checks, scenario.key }
    assert_equal Proof::SCENARIOS.map(&:key).uniq, Proof::SCENARIOS.map(&:key)
    # A class's checks are its own, where a file holds two.
    release = Proof::SCENARIOS.find { |scenario| scenario.key == "release" }
    assert_equal %w[testASignedReleaseIsTakenAndUsedOffline], release.checks
  end

  def test_a_result_takes_the_place_of_the_one_before_it_on_that_device_alone
    all = results
    all.record(scenario: "mac", check: "testX", device: "Mac", os: "macOS 1", state: "pass", commit: "one")
    all.record(scenario: "mac", check: "testX", device: "Other", os: "x", state: "pass", commit: "one")
    all.record(scenario: "mac", check: "testX", device: "Mac", os: "macOS 1", state: "fail", commit: "two", note: "it\nbroke")
    assert_equal [["Other", "pass", nil], ["Mac", "fail", "it broke"]], all.rows.map { |row| row.values_at("device", "state", "note") }
    all.save([])
    assert_equal 2, results.rows.size
    all.save
    assert_empty results.rows, "mac has no check testX"
    assert_raises(ArgumentError) { all.record(scenario: "mac", check: "testX", device: "Mac", os: nil, state: "ok", commit: "x") }
  end

  def test_a_check_that_never_ran_is_in_the_table_as_not_run
    text = results.markdown
    total = Proof::SCENARIOS.sum { |scenario| scenario.devices.size * scenario.checks.size }
    assert_includes text, "0 passed, 0 failed, #{total} did not run"
    assert_includes text, "| iPhone Duo |  |  |  | not run: never run |"
  end

  def test_a_failure_is_not_a_table_s_syntax
    text = results([{ "scenario" => "mac", "check" => "testTheMacAppBuilds", "device" => "Mac", "os" => "x", "date" => "d", "commit" => "c", "state" => "fail", "note" => "a | b <c>" }]).markdown
    assert_includes text, "**fail**: a \\| b &lt;c> |"
  end

  def test_with_no_toolchain_a_compiled_scenario_does_not_run_and_never_passes
    all = results([{ "scenario" => "compiled", "check" => "testAFormsWriteIsKeptThroughAKill", "device" => "iPhone", "os" => "x", "date" => "d", "commit" => "old", "state" => "pass" }])
    assert runner(%w[compiled], results: all, toolchain: nil).run
    row = all.rows.find { |one| one["check"] == "testAFormsWriteIsKeptThroughAKill" }
    assert_equal ["not_run", "abc1234"], row.values_at("state", "commit")
    assert_match "toolchain", row["note"]
  end

  def test_a_runner_s_own_fault_is_a_failure_of_every_check
    subject = runner(%w[mac])
    subject.define_singleton_method(:reason_not_to) { |_| nil }
    subject.define_singleton_method(:mac) { |*| raise Proof::Trouble, "xcodebuild failed" }
    all = subject.instance_variable_get(:@results)
    refute subject.run
    assert_equal %w[fail fail], all.rows.map { |row| row["state"] }
    assert_equal ["xcodebuild failed"], all.rows.map { |row| row["note"] }.uniq
  end

  def test_a_phone_is_given_a_team_and_not_what_reads_a_simulator_s_disk
    assert_raises(Proof::Refused) { runner(%w[compiled], device: "udid") }
    assert_raises(Proof::Refused) { runner(%w[compiled], team: "ABC") }
    all = results
    assert runner(%w[release], device: "udid", team: "ABC", results: all, toolchain: "x").run
    assert_equal [["iPhone (attached)", "not_run"]], all.rows.map { |row| row.values_at("device", "state") }
  end

  def test_outcomes_are_xcodes_and_what_it_does_not_call_passed_is_not
    json = JSON.generate("testNodes" => [{ "nodeType" => "Test Plan", "children" => [
      { "nodeType" => "Test Case", "name" => "testOne()", "result" => "Passed" },
      { "nodeType" => "Test Case", "name" => "testTwo()", "result" => "Failed", "children" => [{ "nodeType" => "Failure Message", "name" => "Did not see: x" }] },
      { "nodeType" => "Test Case", "name" => "testThree()", "result" => "Skipped" },
      { "nodeType" => "Test Case", "name" => "testFour()", "result" => "Expected Failure" }
    ] }])
    assert_equal({ "testOne" => ["pass", nil], "testTwo" => ["fail", "Did not see: x"], "testThree" => ["not_run", nil], "testFour" => ["fail", nil] }, Proof::Outcomes.parse(json))
    assert_equal({}, Proof::Outcomes.parse("Error: no such bundle"))
  end

  def test_a_tree_with_more_than_its_commit_says_so
    git = ->(*arguments) { system("git", "-C", @folder, "-c", "user.name=t", "-c", "user.email=t@example.com", *arguments, out: File::NULL, err: File::NULL) or flunk(arguments.inspect) }
    git.("init")
    File.write(File.join(@folder, "a"), "1")
    git.("add", "a")
    git.("commit", "-m", "one")
    assert_match(/\A\h{7}\z/, Proof.commit(@folder))
    FileUtils.mkdir_p(File.join(@folder, "docs/ios"))
    File.write(File.join(@folder, "a"), "2")
    assert_match(/\A\h{7}\+\z/, Proof.commit(@folder))
  end

  def test_a_command_that_fails_says_why
    log = File.join(@folder, "log")
    error = assert_raises(Proof::Trouble) { Proof::Sh.run!("sh", "-c", "echo error: no such thing; echo after; exit 3", log: log) }
    assert_match "error: no such thing", error.message
    error = assert_raises(Proof::Trouble) { Proof::Sh.run("sleep", "30", log: log, seconds: 0.3) }
    assert_match "longer than", error.message
  end

  def test_a_tree_that_changes_under_a_run_marks_what_it_proved
    all = results
    subject = runner(%w[mac], results: all)
    shas = %w[aaa1111 bbb2222 bbb2222]
    subject.define_singleton_method(:current) { shas.size > 1 ? shas.shift : shas.first }
    subject.define_singleton_method(:reason_not_to) { |_| nil }
    subject.define_singleton_method(:mac) { |scenario, place| scenario.checks.each { |check| note(scenario, check, place, "x", "pass") } }
    subject.run
    assert_equal ["aaa1111+"], all.rows.map { |row| row["commit"] }.uniq
  end

  def test_one_step_of_the_cleaning_up_stops_no_other
    all = results
    subject = runner(%w[mac], results: all)
    stopped = []
    good = Object.new.tap { |one| one.define_singleton_method(:delete) { stopped << :deleted } }
    bad = Object.new.tap { |one| one.define_singleton_method(:delete) { raise "stuck" } }
    subject.instance_variable_set(:@simulators, { "a" => bad, "b" => good })
    subject.define_singleton_method(:prove) { |*| raise Interrupt }
    assert_raises(Interrupt) { subject.run }
    assert_equal [:deleted], stopped
    assert File.file?(File.join(@folder, "proof.md"))
  end

  def test_two_runs_do_not_share_a_working_copy
    subject = runner(%w[mac])
    subject.define_singleton_method(:prove_all) { true }
    File.open(File.join(@folder, "lock"), "w") do |file|
      file.flock(File::LOCK_EX)
      assert_match "Another native:prove", assert_raises(Proof::Refused) { subject.run }.message
    end
    assert subject.run
  end

  def test_a_group_that_has_ended_and_one_that_will_not_are_both_stopped
    ended = Process.spawn("true", pgroup: true)
    sleep 0.3
    Proof::Sh.stop(ended)
    Proof::Sh.stop(ended)
    running = Process.spawn("sleep", "60", pgroup: true)
    Proof::Sh.stop(running)
    assert_raises(Errno::ESRCH) { Process.kill(0, running) }
  end

  def test_names_read_as_sentences
    assert_equal "A link opens a SwiftUI view", Proof::Results.words("testALinkOpensASwiftUIView")
    assert_equal "The Mac app builds", Proof::Results.words("testTheMacAppBuilds")
  end
end
