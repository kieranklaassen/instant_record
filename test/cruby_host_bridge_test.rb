require "test_helper"
require "instant_record/testing"
require "open3"
require "rbconfig"
require "tmpdir"

# Speaks the bridge's line protocol directly, without a runtime in between.
class CRubyHostBridgeTest < Minitest::Test
  BRIDGE = InstantRecord::Testing::Runtimes::CRubyRuntime::BRIDGE_SCRIPT
  LIB = File.expand_path("../lib", __dir__)

  def setup
    @tmpdir = Dir.mktmpdir("cruby-host-bridge-test")
    @stdin, @stdout, @stderr, @process = Open3.popen3(RbConfig.ruby, "-I#{LIB}", BRIDGE, @tmpdir)
    @stdin.sync = true
    assert_equal({ "type" => "ready" }, read)
    %w[a b].each { |id| assert_equal true, command("create_client", client: id)["ok"] }
  end

  def teardown
    [@stdin, @stdout, @stderr].each(&:close)
    Process.kill("KILL", @process.pid) unless @process.join(5)
    @process.join
    FileUtils.remove_entry(@tmpdir)
  end

  def test_a_reply_carries_only_its_own_commands_stderr
    offline = sync("a", status: 0)
    assert_equal "result", offline["type"]
    assert_match(/bootstrap failed \(offline\?\)/, offline["errors"].join)
    assert_equal ["GET /sync/bootstrap -> 0"], offline["exchanges"]

    assert_equal [], command("sync_state", client: "a")["errors"]
  end

  def test_a_failed_command_answers_an_error_and_leaves_the_bridge_working
    failed = command("local_write", client: "a", model: "Nope", operation: "create")
    assert_equal "error", failed["type"]
    assert_match(/\AArgumentError: Unknown model: Nope/, failed["message"])
    assert_equal "error", command("sync_state", client: "nobody")["type"]
    assert_equal "Unknown op: nope", command("nope")["message"]

    assert_equal [], command("sync_state", client: "a")["errors"]
    assert_match(/offline/, sync("a", status: 0)["errors"].join)
  end

  def test_a_sync_without_an_endpoint_uses_the_last_one
    sync("a", status: 0)
    ["", nil].each do |endpoint|
      assert_equal ["GET /sync/bootstrap -> 0"], sync("b", status: 0, endpoint: endpoint)["exchanges"]
    end
  end

  def test_notices_answers_and_reports_a_bad_request
    assert_equal({ "ok" => false }, command("notices", client: "a", input: { "action" => "nope" })["notices"].slice("ok"))
    answer = command("notices", client: "a", input: { "action" => "write_statuses", "type" => "Issue", "ids" => [] })
    assert_equal [], answer["notices"]["statuses"]
    assert_equal [], answer["errors"]
  end

  private

  def sync(client, status:, endpoint: "/sync")
    send_line(op: "sync", client: client, endpoint: endpoint)
    reply = read
    while reply["type"] == "exchange"
      assert_equal client, reply["client"]
      send_line(status: status, body: "")
      reply = read
    end
    reply
  end

  def command(op, **fields)
    send_line(op: op, **fields)
    read
  end

  def send_line(message) = @stdin.puts(JSON.generate(message))
  def read = JSON.parse(@stdout.gets)
end
