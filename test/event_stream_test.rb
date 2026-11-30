require "test_helper"
require "action_controller"
require "rack/mock"
require File.expand_path("../app/controllers/instant_record/events_controller", __dir__)

# The SSE stream's idle behaviour: heartbeats on a quiet stream, and a client
# hang-up as a normal end rather than an exception.
class EventStreamTest < Minitest::Test
  Stream = InstantRecord::EventsController::EventStream

  def test_quiet_stream_writes_heartbeat_comments
    stream = Stream.new(cursor: InstantRecord::Change.maximum(:id).to_i, deadline: Time.current + 0.1, heartbeat: 0.01)

    chunks = []
    stream.each { |chunk| chunks << chunk }

    assert_includes chunks, ": hb\n\n"
    assert(chunks.all? { |c| c.start_with?(":") }, "a quiet stream must write nothing but comments")
  end

  def test_zero_heartbeat_disables_comments
    stream = Stream.new(cursor: InstantRecord::Change.maximum(:id).to_i, deadline: Time.current + 0.1, heartbeat: 0)

    chunks = []
    stream.each { |chunk| chunks << chunk }

    assert_empty chunks
  end

  def test_client_hangup_ends_the_stream_quietly
    stream = Stream.new(cursor: InstantRecord::Change.maximum(:id).to_i, deadline: Time.current + 5, heartbeat: 0.01)

    # A dead peer surfaces as EPIPE on the write (the yield). That is the
    # stream's normal end, so nothing may escape.
    stream.each { raise Errno::EPIPE }
  end

  def test_parser_skips_comment_blocks
    events = []
    parser = InstantRecord::Client::Transport::SseParser.new { |event| events << event }

    parser.feed(": hb\n\n")
    parser.feed("id: 5\nevent: change\ndata: {\"type\":\"Item\"}\n\n: hb\n\n")

    assert_equal [{ "type" => "Item", "cursor" => 5 }], events
  end

  def test_event_stream_headers_forbid_public_or_shared_caching
    cache_control = InstantRecord::EventsController::EVENT_STREAM_HEADERS["cache-control"]
    assert_equal "no-store", cache_control
    refute_match(/public|s-maxage/i, cache_control)
    assert_equal "text/event-stream", InstantRecord::EventsController::EVENT_STREAM_HEADERS["content-type"]
    assert_equal "no", InstantRecord::EventsController::EVENT_STREAM_HEADERS["x-accel-buffering"]
  end

  def test_events_controller_preserves_base_superclass_cors_and_auth_error_responses
    assert_equal ActionController::Base, InstantRecord::EventsController.superclass

    status, headers, = InstantRecord::EventsController.action(:preflight).call(
      Rack::MockRequest.env_for("/instant_record/events", method: "OPTIONS")
    )
    assert_equal 204, status
    InstantRecord::CORS_HEADERS.each { |k, v| assert_equal v, headers[k] }

    previous_auth = InstantRecord.config.authenticate_request
    previous_synced = InstantRecord.synced_models.dup
    InstantRecord.sync(syncable_model("StreamItem"))
    { InstantRecord::Unauthorized => 401, InstantRecord::Forbidden => 403 }.each do |error_class, expected|
      InstantRecord.config.authenticate_request = ->(_req) { raise error_class }
      status, headers, = InstantRecord::EventsController.action(:index).call(
        Rack::MockRequest.env_for("/instant_record/events?window=0")
      )
      assert_equal expected, status
      InstantRecord::CORS_HEADERS.each { |k, v| assert_equal v, headers[k] }
      refute_equal "text/event-stream", headers["content-type"]
    end

    InstantRecord.config.authenticate_request = nil
    ir_config = Struct.new(:sse_window_seconds, :sse_heartbeat_seconds).new(0.0, 0.0)
    app = Struct.new(:config).new(Struct.new(:eager_load, :instant_record).new(true, ir_config))
    with_rails_application(app) do
      status, headers, = InstantRecord::EventsController.action(:index).call(
        Rack::MockRequest.env_for("/instant_record/events?window=0")
      )
      assert_equal 200, status
      InstantRecord::CORS_HEADERS.merge(InstantRecord::EventsController::EVENT_STREAM_HEADERS).each do |k, v|
        assert_equal v, headers[k]
      end
    end
  ensure
    InstantRecord.config.authenticate_request = previous_auth
    InstantRecord.sync(previous_synced) if previous_synced
  end

  def test_event_stream_isolates_per_user_scoped_changes
    reset_instant_record_tables!
    model = scoped_model("EventScopedItem")
    previous_synced = InstantRecord.synced_models.dup
    InstantRecord.sync(model)

    cursor_before = InstantRecord::Change.maximum(:id).to_i
    alice_note = model.create!(title: "Alice secret", state: "alice")
    bob_note = model.create!(title: "Bob secret", state: "bob")
    public_note = model.create!(title: "Shared note", state: "public")

    alice_chunks = []
    Stream.new(cursor: cursor_before, deadline: Time.current, heartbeat: 0, identity: Person.new("alice")).each { |chunk| alice_chunks << chunk }

    bob_chunks = []
    Stream.new(cursor: cursor_before, deadline: Time.current, heartbeat: 0, identity: Person.new("bob")).each { |chunk| bob_chunks << chunk }

    alice_events = []
    InstantRecord::Client::Transport::SseParser.new { |event| alice_events << event }.feed(alice_chunks.join)
    bob_events = []
    InstantRecord::Client::Transport::SseParser.new { |event| bob_events << event }.feed(bob_chunks.join)

    alice_visible = alice_events.reject { |e| e["operation"] == "destroy" }.map { |e| e["id"] }
    bob_visible = bob_events.reject { |e| e["operation"] == "destroy" }.map { |e| e["id"] }
    assert_equal [alice_note.id, public_note.id], alice_visible
    assert_equal [bob_note.id, public_note.id], bob_visible
    refute_includes alice_chunks.join, "Bob secret"
    refute_includes bob_chunks.join, "Alice secret"
  ensure
    InstantRecord.sync(previous_synced) if previous_synced
  end

  def test_every_event_is_its_payload_then_the_time_it_was_written
    reset_instant_record_tables!
    title = "<b>&\u2028\u2029 caf\u00e9 \u{1F331}"
    payload = { "title" => title, "ratio" => 1.5e-7, "big" => 2**70, "nested" => { "a" => [1, nil, true, { "b" => "" }] } }
    stamp = "2026-11-26T00:00:00.000000Z-0000-00000000"
    stamped = log("Item", "i-1", "update", 3, payload)
    InstantRecord::SyncMetadata.set("#{InstantRecord::HLC::CHANGE_PREFIX}#{stamped.id}", stamp)
    bare = log("Missing::Type", "i-2", "destroy", 4, nil)
    ticks = 0
    clock = -> { Time.utc(2026, 11, 26, 0, 0, ticks += 1) }

    chunks = []
    InstantRecord::HLC.with_clock(clock) do
      Stream.new(cursor: 0, deadline: Time.current, heartbeat: 0).each { |chunk| chunks << chunk }
    end

    first = { type: "Item", id: "i-1", operation: "update", version: 3, attributes: payload, hlc: stamp,
              server_time: "2026-11-26T00:00:01.000000Z" }
    second = { type: "Missing::Type", id: "i-2", operation: "destroy", version: 4, attributes: nil,
               server_time: "2026-11-26T00:00:02.000000Z" }
    assert_equal ["id: #{stamped.id}\nevent: change\ndata: #{first.to_json}\n\n",
                  "id: #{bare.id}\nevent: change\ndata: #{second.to_json}\n\n"], chunks
    assert_includes chunks.first, '\u003cb\u003e\u0026\u2028\u2029'
  end

  def test_the_cursor_moves_as_each_event_is_written
    reset_instant_record_tables!
    ids = Array.new(3) { |i| log("Item", "i-#{i}", "update", i, {}).id }
    stream = Stream.new(cursor: 0, deadline: Time.current, heartbeat: 0)
    cursors = []

    stream.each do
      cursors << stream.instance_variable_get(:@cursor)
      raise Errno::EPIPE if cursors.size == 2
    end

    assert_equal ids.first(2), cursors
  end

  def test_a_rule_that_appears_between_polls_decides_the_next_one
    reset_instant_record_tables!
    previous_synced = InstantRecord.synced_models.dup
    open_model = syncable_model("Shifting")
    ruled_model = scoped_model("Shifting")
    log("Shifting", "i-1", "update", 1, { "title" => "secret" })
    changes = InstantRecord::Change.order(:id).to_a

    InstantRecord.sync(open_model)
    open_event = InstantRecord::SyncScope.events_for(changes, nil).first.last
    InstantRecord.sync(ruled_model)
    ruled_event = InstantRecord::SyncScope.events_for(changes, nil).first.last

    assert_equal({ "title" => "secret" }, open_event[:attributes])
    assert_equal({ type: "Shifting", id: "i-1", operation: "destroy", version: 0, attributes: {} }, ruled_event)
  ensure
    InstantRecord.sync(previous_synced) if previous_synced
  end

  def test_later_polls_send_what_the_asker_and_the_partition_allow
    reset_instant_record_tables!
    asker = Struct.new(:to_s).new("alice")
    keep = ->(id) { log("Item", id, "update", 1, {}, scope: "alice", partition: "owner:a") }
    steps = [
      -> { keep.("a-1") },
      -> { log("Item", "x-1", "update", 1, {}, scope: "bob", partition: "owner:a") },
      -> { log("Item", "x-2", "update", 1, {}, scope: "alice", partition: "owner:b") },
      -> { log("Item", "x-3", "update", 1, {}, scope: "alice") },
      -> { keep.("a-2") },
      -> { log("Item", "a-3", "update", 1, {}, partition: "owner:a") },
      -> { asker.to_s = "bob"; keep.("x-4") },
      -> { log("Item", "b-1", "update", 1, {}, scope: "bob", partition: "owner:a") }
    ]
    stream = Stream.new(cursor: 0, deadline: Time.current + 60, heartbeat: 0, identity: asker, partition: ["owner:a"])
    stream.define_singleton_method(:sleep) { |_| steps.empty? ? raise(IOError) : steps.shift.call }

    chunks = []
    stream.each { |chunk| chunks << chunk }

    assert_equal %w[a-1 a-2 a-3 b-1], chunks.map { |chunk| JSON.parse(chunk[/^data: (.*)$/, 1])["id"] }
  end

  def test_an_identity_changed_in_place_is_the_one_asked_for
    reset_instant_record_tables!
    asker = +"alice"
    steps = [
      -> {},
      -> { asker.replace("bob"); log("Item", "x-1", "update", 1, {}, scope: "alice") },
      -> { log("Item", "b-1", "update", 1, {}, scope: "bob") }
    ]
    stream = Stream.new(cursor: 0, deadline: Time.current + 60, heartbeat: 0, identity: asker)
    stream.define_singleton_method(:sleep) { |_| steps.empty? ? raise(IOError) : steps.shift.call }

    chunks = []
    stream.each { |chunk| chunks << chunk }

    assert_equal %w[b-1], chunks.map { |chunk| JSON.parse(chunk[/^data: (.*)$/, 1])["id"] }
  end

  def test_a_partition_of_nothing_is_never_asked_for
    reset_instant_record_tables!
    log("Item", "i-1", "update", 1, {})
    ticks = 0
    stream = Stream.new(cursor: 0, deadline: Time.current + 60, heartbeat: 0, partition: [])
    stream.define_singleton_method(:sleep) { |_| raise IOError if (ticks += 1) == 3 }

    queries = []
    counter = ->(*, payload) { queries << payload[:sql] if payload[:name] == "InstantRecord::Change Load" }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { stream.each { flunk } }

    assert_equal 3, ticks
    assert_empty queries
  end

  def test_a_row_another_process_logs_is_sent_under_the_query_cache
    reset_instant_record_tables!
    steps = [
      -> {},
      # As another process writes it: this one's query cache is not cleared.
      -> { InstantRecord::Change.uncached(dirties: false) { log("Item", "i-1", "update", 1, {}) } }
    ]
    stream = Stream.new(cursor: 0, deadline: Time.current + 60, heartbeat: 0)
    stream.define_singleton_method(:sleep) { |_| steps.empty? ? raise(IOError) : steps.shift.call }

    chunks = []
    InstantRecord::Change.cache { stream.each { |chunk| chunks << chunk } }

    assert_equal %w[i-1], chunks.map { |chunk| JSON.parse(chunk[/^data: (.*)$/, 1])["id"] }
  end

  def test_a_later_poll_of_two_partitions_sends_in_log_order
    reset_instant_record_tables!
    rows = { "y-1" => "owner:y", "x-1" => "owner:x", "z-1" => "owner:y" }
    steps = [-> { rows.each { |id, partition| log("Item", id, "update", 1, {}, partition: partition) } }]
    stream = Stream.new(cursor: 0, deadline: Time.current + 60, heartbeat: 0, partition: rows.values.uniq)
    stream.define_singleton_method(:sleep) { |_| steps.empty? ? raise(IOError) : steps.shift.call }

    chunks = []
    stream.each { |chunk| chunks << chunk }

    assert_equal %w[y-1 x-1 z-1], chunks.map { |chunk| JSON.parse(chunk[/^data: (.*)$/, 1])["id"] }
  end

  def test_a_later_poll_answers_a_cursor_no_id_can_be
    reset_instant_record_tables!
    steps = [-> { log("Item", "i-1", "update", 1, {}) }]
    stream = Stream.new(cursor: -(2**70), deadline: Time.current + 60, heartbeat: 0)
    stream.define_singleton_method(:sleep) { |_| steps.empty? ? raise(IOError) : steps.shift.call }

    chunks = []
    stream.each { |chunk| chunks << chunk }

    assert_equal %w[i-1], chunks.map { |chunk| JSON.parse(chunk[/^data: (.*)$/, 1])["id"] }
  end

  private

  def log(type, id, operation, version, attributes, **columns)
    InstantRecord::Change.create!(record_type: type, record_id: id, operation: operation, version: version,
                                  attributes_payload: attributes, **columns)
  end
end
