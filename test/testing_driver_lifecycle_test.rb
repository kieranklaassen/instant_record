require "test_helper"
require "instant_record/testing"
require "stringio"

class TestingDriverLifecycleTest < Minitest::Test
  FakeDriver = Struct.new(:name, :closed, :raise_on_close, keyword_init: true) do
    def close
      self.closed = true
      raise raise_on_close if raise_on_close
    end
  end

  FakeServer = Struct.new(:closed, keyword_init: true) do
    def close
      self.closed = true
    end
  end

  STUB_RUNTIMES = { cruby: :CRubyRuntime, wasm: :WasmRuntime, native: :NativeRuntime }.freeze
  SERVER_TITLE = "the server's title".freeze

  def self.stub_tables(title)
    { "Issue" => [{ "id" => "row", "title" => title, "state" => "open" }], "AuthNote" => [{ "id" => "note", "title" => title }] }
  end

  class StubServer < FakeServer
    def backend_label = "stub"
    def reset_data! = nil
    def server_write(**) = nil
    def seed_boundary_record(**) = nil
    def exchange(*, **) = { status: 200, body: "id: 1\n\n" }
    def visible_state(**) = TestingDriverLifecycleTest.stub_tables(SERVER_TITLE)
  end

  class StubClient
    attr_reader :id, :runtime_name

    def initialize(id:, runtime_name:, title: SERVER_TITLE, pending: 0, cursor: 0, failed_syncs: 0)
      @id = id
      @runtime_name = runtime_name
      @title = title
      @pending = pending
      @cursor = cursor
      @failed_syncs = failed_syncs
      @syncs = 0
      @writes = 0
    end

    def sync(_endpoint)
      @syncs += 1
      { exit: 0, pending: 0, cursor: 0, changed: false, fault_fired: false }
    end

    def sync_state = { bootstrapped: @syncs > @failed_syncs, pending: @pending, cursor: @cursor, identity: "" }
    def sync_plan = { "bootstrap" => true, "push" => "" }
    def consume_stream(_piece) = { applied: 1 }
    def local_write(**) = "#{id}-write-#{@writes += 1}"
    def snapshot_state(**) = { bootstrapped: true, pending: 0, sync_states: {}, tables: TestingDriverLifecycleTest.stub_tables(@title) }
  end

  def with_stub_runtimes(client_options, stubs: [])
    drivers = STUB_RUNTIMES.map do |name, constant|
      driver = FakeDriver.new(name: name)
      driver.define_singleton_method(:create_client) do |id|
        StubClient.new(id: id, runtime_name: name, **client_options.call(id))
      end
      [InstantRecord::Testing::Runtimes.const_get(constant), :new, ->(**) { driver }]
    end
    with_stubs([[InstantRecord::Testing::AuthoritativeServer, :build, ->(**) { StubServer.new }], *drivers, *stubs]) { yield }
  end

  def run_stub_chaos(steps:, seed: 7)
    InstantRecord::Testing::ChaosSimulator.new(
      seed: seed, steps: steps, client_count: 3, runtimes: STUB_RUNTIMES.keys, artifacts: fake_artifacts, out: StringIO.new
    ).run
  end

  # A random source that records what it draws from the seed.
  def random_source(draws)
    random = Random.method(:new)
    [Random, :new, ->(*seed) {
      source = random.call(*seed)
      source.define_singleton_method(:rand) { |limit| super(limit).tap { |number| draws << number } }
      source
    }]
  end

  def chaos_draws_and_trace(seed)
    draws = []
    with_stub_runtimes(->(_id) { { failed_syncs: 1 } }, stubs: [random_source(draws)]) do
      [draws, run_stub_chaos(seed: seed, steps: 200).trace]
    end
  end

  def fake_artifacts(native_lib_path: nil)
    InstantRecord::Testing::Artifacts.new(
      wasm_path: "/tmp/fake.wasm",
      native_lib_path: native_lib_path,
      toolchain_path: nil,
      web_node_modules: "/tmp/node_modules"
    )
  end

  def with_stubs(stubs)
    originals = stubs.map do |target, method_name, replacement|
      singleton = target.singleton_class
      original = singleton.instance_method(method_name)
      singleton.define_method(method_name, &replacement)
      [singleton, method_name, original]
    end
    yield
  ensure
    originals&.reverse_each do |singleton, method_name, original|
      if original.owner == singleton
        singleton.define_method(method_name, original)
      else
        singleton.remove_method(method_name)
      end
    end
  end

  def test_shared_models_and_endpoint_constants_match_testing_defaults
    assert_equal %w[Issue AuthNote], InstantRecord::Testing::DEFAULT_MODELS
    assert InstantRecord::Testing::DEFAULT_MODELS.frozen?
    assert_equal InstantRecord::Testing::DEFAULT_MODELS, InstantRecord::Testing::ParitySuite::MODELS
    assert_equal InstantRecord::Testing::DEFAULT_MODELS, InstantRecord::Testing::ChaosSimulator::MODELS

    assert_equal InstantRecord::DEFAULT_MOUNT_PATH, InstantRecord::Testing::DEFAULT_ENDPOINT
    assert_equal InstantRecord::Testing::DEFAULT_ENDPOINT, InstantRecord::Testing::ParitySuite::ENDPOINT
    assert_equal InstantRecord::Testing::DEFAULT_ENDPOINT, InstantRecord::Testing::ChaosSimulator::ENDPOINT
  end

  def test_build_drivers_constructs_each_requested_runtime_and_rejects_unknown
    artifacts = fake_artifacts(native_lib_path: "/tmp/libfake.dylib")
    server = FakeServer.new(closed: false)
    network = InstantRecord::Testing::FaultNetwork.new(server)
    recorded = {}
    cruby_creations = 0

    with_stubs([
      [InstantRecord::Testing::Runtimes::CRubyRuntime, :new, ->(**kwargs) {
        cruby_creations += 1
        recorded[:cruby] = kwargs
        FakeDriver.new(name: :cruby, closed: false)
      }],
      [InstantRecord::Testing::Runtimes::WasmRuntime, :new, ->(**kwargs) {
        recorded[:wasm] = kwargs
        FakeDriver.new(name: :wasm, closed: false)
      }],
      [InstantRecord::Testing::Runtimes::NativeRuntime, :new, ->(**kwargs) {
        recorded[:native] = kwargs
        FakeDriver.new(name: :native, closed: false)
      }]
    ]) do
      drivers = InstantRecord::Testing.build_drivers(
        runtime_names: [:cruby, "cruby", :wasm, :native],
        artifacts: artifacts,
        network: network,
        server: server
      )

      assert_equal %i[cruby wasm native], drivers.keys
      assert_equal 1, cruby_creations
      assert_equal({ network: network, server: server, model_names: %w[Issue AuthNote] }, recorded[:cruby])
      assert_equal({ wasm_path: "/tmp/fake.wasm", web_node_modules: "/tmp/node_modules", network: network }, recorded[:wasm])
      assert_equal({ lib_path: "/tmp/libfake.dylib", network: network }, recorded[:native])
    end

    err = assert_raises(ArgumentError) do
      InstantRecord::Testing.build_drivers(
        runtime_names: [:bogus],
        artifacts: artifacts,
        network: network,
        server: server
      )
    end
    assert_includes err.message, ":bogus"
  end

  def test_build_drivers_closes_earlier_drivers_when_a_later_runtime_raises
    server = FakeServer.new(closed: false)
    network = InstantRecord::Testing::FaultNetwork.new(server)
    cruby_driver = FakeDriver.new(name: :cruby, closed: false)

    with_stubs([
      [InstantRecord::Testing::Runtimes::CRubyRuntime, :new, ->(**) { cruby_driver }],
      [InstantRecord::Testing::Runtimes::WasmRuntime, :new, ->(**) { raise RuntimeError, "wasm boot boom" }]
    ]) do
      err = assert_raises(RuntimeError) do
        InstantRecord::Testing.build_drivers(
          runtime_names: %i[cruby wasm],
          artifacts: fake_artifacts,
          network: network,
          server: server
        )
      end
      assert_equal "wasm boot boom", err.message
    end

    assert cruby_driver.closed, "already-built driver must be closed when a later driver fails to initialize"
  end

  def test_close_drivers_rescues_driver_close_error_and_closes_remaining_drivers_and_server
    close_order = []
    first = FakeDriver.new(name: :cruby, closed: false, raise_on_close: RuntimeError.new("driver close boom"))
    first.define_singleton_method(:close) do
      close_order << :cruby
      super()
    end
    second = FakeDriver.new(name: :wasm, closed: false)
    second.define_singleton_method(:close) do
      close_order << :wasm
      super()
    end
    server = FakeServer.new(closed: false)
    server.define_singleton_method(:close) do
      close_order << :server
      super()
    end

    InstantRecord::Testing.close_drivers({ cruby: first, wasm: second }, server: server)

    assert first.closed
    assert second.closed
    assert server.closed
    assert_equal %i[cruby wasm server], close_order

    InstantRecord::Testing.close_drivers(nil, server: nil)
  end

  def test_with_runtime_harness_closes_drivers_and_server_on_error_and_when_driver_close_raises
    server = FakeServer.new(closed: false)
    first = FakeDriver.new(name: :cruby, closed: false, raise_on_close: RuntimeError.new("cruby close failed"))
    second = FakeDriver.new(name: :wasm, closed: false)

    with_stubs([
      [InstantRecord::Testing::AuthoritativeServer, :build, ->(**) { server }],
      [InstantRecord::Testing::Runtimes::CRubyRuntime, :new, ->(**) { first }],
      [InstantRecord::Testing::Runtimes::WasmRuntime, :new, ->(**) { second }]
    ]) do
      err = assert_raises(RuntimeError) do
        InstantRecord::Testing.with_runtime_harness(
          runtime_names: %i[cruby wasm],
          artifacts: fake_artifacts
        ) do |yielded_server, yielded_network, yielded_drivers|
          assert_same server, yielded_server
          assert_instance_of InstantRecord::Testing::FaultNetwork, yielded_network
          assert_equal({ cruby: first, wasm: second }, yielded_drivers)
          raise RuntimeError, "block failure"
        end
      end

      assert_equal "block failure", err.message
    end

    assert first.closed
    assert second.closed
    assert server.closed
  end

  def test_with_runtime_harness_closes_server_when_driver_construction_fails
    server = FakeServer.new(closed: false)
    close_calls = 0
    first = FakeDriver.new(name: :cruby, closed: false)
    first.define_singleton_method(:close) do
      close_calls += 1
      super()
    end

    with_stubs([
      [InstantRecord::Testing::AuthoritativeServer, :build, ->(**) { server }],
      [InstantRecord::Testing::Runtimes::CRubyRuntime, :new, ->(**) { first }],
      [InstantRecord::Testing::Runtimes::WasmRuntime, :new, ->(**) { raise RuntimeError, "wasm init failed" }]
    ]) do
      err = assert_raises(RuntimeError) do
        InstantRecord::Testing.with_runtime_harness(runtime_names: %i[cruby wasm], artifacts: fake_artifacts) do
          flunk "block must not execute when driver construction fails"
        end
      end

      assert_equal "wasm init failed", err.message
    end

    assert_equal 1, close_calls, "earlier driver should be closed once during failed initialization"
    assert server.closed, "server must still be closed when driver construction fails"
  end

  def test_parity_suite_and_chaos_simulator_teardown_survives_driver_close_error
    [
      [:parity, ->(io) {
        InstantRecord::Testing::ParitySuite.new(
          runtimes: %i[cruby wasm],
          artifacts: fake_artifacts,
          out: io
        ).run
      }],
      [:chaos, ->(io) {
        InstantRecord::Testing::ChaosSimulator.new(
          seed: 7,
          steps: 1,
          client_count: 2,
          runtimes: %i[cruby wasm],
          artifacts: fake_artifacts,
          out: io
        ).run
      }]
    ].each do |label, runner|
      server = FakeServer.new(closed: false)
      server.define_singleton_method(:backend_label) { "fake" }
      server.define_singleton_method(:reset_data!) { raise RuntimeError, "#{label} boom" }

      first = FakeDriver.new(name: :cruby, closed: false, raise_on_close: RuntimeError.new("cruby close failed"))
      second = FakeDriver.new(name: :wasm, closed: false)

      with_stubs([
        [InstantRecord::Testing::AuthoritativeServer, :build, ->(**) { server }],
        [InstantRecord::Testing::Runtimes::CRubyRuntime, :new, ->(**) { first }],
        [InstantRecord::Testing::Runtimes::WasmRuntime, :new, ->(**) { second }]
      ]) do
        err = assert_raises(RuntimeError) { runner.call(StringIO.new) }
        assert_includes err.message, "#{label} boom"
      end

      assert first.closed, "#{label}: first driver must be closed"
      assert second.closed, "#{label}: remaining driver must still close after first driver close error"
      assert server.closed, "#{label}: server must still close after driver close error"
    end
  end

  # Each in turn is the one that differs, so the first cannot stand in for the server.
  def test_parity_suite_compares_each_runtime_with_the_server
    STUB_RUNTIMES.each_key do |differing|
      titles = ->(id) { id.end_with?("_#{differing}") ? { title: "another" } : {} }

      with_stub_runtimes(titles) do
        error = assert_raises(InstantRecord::Testing::ConvergenceError, differing.to_s) do
          InstantRecord::Testing::ParitySuite.new(runtimes: STUB_RUNTIMES.keys, artifacts: fake_artifacts, out: StringIO.new).run
        end
        assert_includes error.message, "[#{differing}] diverged from authoritative server"
      end
    end
  end

  def test_chaos_simulator_compares_each_client_with_the_server
    STUB_RUNTIMES.keys.each_with_index do |runtime, index|
      differing = "c#{index}_#{runtime}"
      titles = ->(id) { id == differing ? { failed_syncs: 1, title: "another" } : { failed_syncs: 1 } }

      with_stub_runtimes(titles) do
        error = assert_raises(InstantRecord::Testing::ConvergenceError, differing) { run_stub_chaos(steps: 1) }
        assert_match(/\b#{differing} \(#{runtime}, identity=.*\) diverged from server/, error.message)
      end
    end
  end

  def test_chaos_simulator_stops_at_a_negative_pending_count_or_cursor
    %i[pending cursor].each do |count|
      with_stub_runtimes(->(_id) { { failed_syncs: 1, count => -1 } }) do
        error = assert_raises(InstantRecord::Testing::ConvergenceError, count.to_s) { run_stub_chaos(steps: 2) }
        assert_match(/\Astep=0 c\d_\w+ reported negative #{count}=-1$/, error.message)
      end
    end
  end

  def test_chaos_simulator_draws_the_same_numbers_and_trace_for_one_seed
    first, again, other = [11, 11, 12].map { |seed| chaos_draws_and_trace(seed) }

    assert_equal first, again
    refute_equal first.first, other.first
  end

  # A standby bridge is taken over by the seed after it, or closed when no seed takes it.
  def test_run_chaos_gives_each_later_seed_its_own_standby_bridge_and_closes_the_rest
    [nil, 2].each do |failing_seed|
      standbys = []
      used = {}
      standby_class = InstantRecord::Testing::Runtimes::CRubyRuntime::StandbyBridge
      simulator = ->(seed:, cruby_bridge:, **) {
        used[seed] = cruby_bridge
        Object.new.tap do |sim|
          sim.define_singleton_method(:run) do
            raise "seed failed" if seed == failing_seed

            seed
          end
        end
      }
      with_stubs([
        [standby_class, :new, -> { FakeDriver.new(name: :standby, closed: false).tap { |standby| standbys << standby } }],
        [InstantRecord::Testing::ChaosSimulator, :new, simulator]
      ]) do
        run = -> { InstantRecord::Testing.run_chaos(seeds: [1, 2, 3], runtimes: "cruby", out: StringIO.new) }
        if failing_seed
          assert_raises(RuntimeError) { run.call }
        else
          assert_equal [1, 2, 3], run.call
        end
      end

      assert_nil used[1]
      assert_same standbys[0], used[2]
      failing_seed ? assert_nil(used[3]) : assert_same(standbys[1], used[3])
      assert_equal 2, standbys.size
      assert standbys.last.closed, "a standby no runtime took must be closed"
    end
  end

  def test_run_chaos_runs_every_seed_when_a_standby_bridge_does_not_start
    used = {}
    simulator = ->(seed:, cruby_bridge:, **) {
      used[seed] = cruby_bridge
      Object.new.tap { |sim| sim.define_singleton_method(:run) { seed } }
    }
    with_stubs([
      [InstantRecord::Testing::Runtimes::CRubyRuntime::StandbyBridge, :new, -> { raise Errno::EAGAIN }],
      [InstantRecord::Testing::ChaosSimulator, :new, simulator]
    ]) do
      assert_equal [1, 2], InstantRecord::Testing.run_chaos(seeds: [1, 2], runtimes: "cruby", out: StringIO.new)
    end

    assert_equal({ 1 => nil, 2 => nil }, used)
  end

  def test_run_chaos_closes_every_standby_bridge_and_reports_the_seed_when_a_close_fails
    closes = 0
    simulator = ->(seed:, **) {
      Object.new.tap { |sim| sim.define_singleton_method(:run) { seed == 2 ? raise("seed failed") : seed } }
    }
    with_stubs([
      [InstantRecord::Testing::Runtimes::CRubyRuntime::StandbyBridge, :new, -> {
        Object.new.tap { |standby| standby.define_singleton_method(:close) { closes += 1; raise Errno::EACCES } }
      }],
      [InstantRecord::Testing::ChaosSimulator, :new, simulator]
    ]) do
      error = assert_raises(RuntimeError) { InstantRecord::Testing.run_chaos(seeds: [1, 2, 3], runtimes: "cruby", out: StringIO.new) }
      assert_equal "seed failed", error.message
    end

    assert_equal 2, closes
  end

  def test_a_standby_bridge_that_is_closed_leaves_no_process_or_directory
    standby = InstantRecord::Testing::Runtimes::CRubyRuntime::StandbyBridge.new
    pid, dir = standby.instance_variable_get(:@wait_thr).pid, standby.instance_variable_get(:@tmpdir)

    standby.close

    assert_raises(Errno::ESRCH) { Process.kill(0, pid) }
    refute Dir.exist?(dir)
  end

  def test_a_chaos_run_hands_its_bridge_to_the_cruby_runtime
    bridge = Object.new
    given = nil

    with_stubs([
      [InstantRecord::Testing::AuthoritativeServer, :build, ->(**) { StubServer.new }],
      [InstantRecord::Testing::Runtimes::CRubyRuntime, :new, ->(bridge: nil, **) {
        given = bridge
        raise "no further"
      }]
    ]) do
      assert_raises(RuntimeError) do
        InstantRecord::Testing::ChaosSimulator.new(
          seed: 7, runtimes: %i[cruby], artifacts: fake_artifacts, out: StringIO.new, cruby_bridge: bridge
        ).run
      end
    end

    assert_same bridge, given
  end

  def test_closing_a_standby_bridge_leaves_alone_what_a_runtime_took_over
    runtime = InstantRecord::Testing::Runtimes::CRubyRuntime
    with_stubs([[runtime, :bridge_command, ->(_tmpdir) { ["cat"] }]]) do
      standby = runtime::StandbyBridge.new
      *pipes, wait_thr, dir = standby.take_over

      standby.close

      assert Dir.exist?(dir), "the directory must stay"
      assert pipes.none?(&:closed?), "the pipes must stay open"
      assert wait_thr.alive?, "the process must keep running"
    ensure
      pipes&.each(&:close)
      wait_thr&.join
      FileUtils.remove_entry(dir) if dir && Dir.exist?(dir)
    end
  end
end
