require "test_helper"

class FakeTransport
  attr_reader :posts, :gets
  attr_accessor :events_to_yield, :on_post, :bootstrap_body

  def initialize
    @posts = []
    @gets = []
    @events_to_yield = []
    @results_to_return = []
    @bootstrap_body = { "cursor" => 0, "records" => [] }
  end

  def respond_with(results)
    @results_to_return = results
  end

  def post_json(path, payload)
    @on_post&.call
    @posts << [path, payload]
    { "results" => @results_to_return }
  end

  def get_json(path)
    @gets << path
    @bootstrap_body
  end

  def each_event(_path, &block)
    @events_to_yield.each(&block)
  end
end

class FakeNotifier
  attr_reader :notifications

  attr_reader :notices

  def initialize
    @notifications = 0
    @notices = []
  end

  # What the worker's notifier would write for the page at this moment.
  def records_changed
    @notices << InstantRecord::Client.changes_notice
    @notifications += 1
  end
end

class ConfigurationTest < Minitest::Test
  def test_defaults
    config = InstantRecord::Configuration.new
    assert_equal "/instant_record", config.endpoint
    assert_equal 3, config.sync_interval
  end

  def test_configure_yields_the_memoized_config
    InstantRecord.configure do |c|
      c.endpoint = "http://localhost:3000/instant_record"
      c.sync_interval = 5
    end

    assert_equal "http://localhost:3000/instant_record", InstantRecord.config.endpoint
    assert_equal 5, InstantRecord.config.sync_interval
  ensure
    InstantRecord.instance_variable_set(:@config, nil)
  end
end

class SyncLoopTest < Minitest::Test
  def setup
    @model = syncable_model("Memo")
    InstantRecord.sync(@model)
    @transport = FakeTransport.new
    @notifier = FakeNotifier.new
    InstantRecord::Client.transport = @transport
    InstantRecord::Client.notifier = @notifier
    reset_instant_record_tables!
    InstantRecord.instance_variable_set(:@started, false)
  end

  def teardown
    InstantRecord.sync
    InstantRecord::Client.transport = nil
    InstantRecord::Client.notifier = nil
    InstantRecord.instance_variable_set(:@started, false)
  end

  def test_start_is_a_no_op_on_the_server_runtime
    on_server do
      refute InstantRecord.start
      assert_equal :not_started, InstantRecord.tick
    end
  end

  def test_tick_before_start_does_nothing
    in_browser do
      assert_equal :not_started, InstantRecord.tick
    end
    assert_empty @transport.posts
  end

  def test_drain_posts_pending_mutations_and_applies_results
    in_browser do
      memo = @model.create!(title: "hello")
      mutation_id = InstantRecord::OutboxMutation.sole.id
      @transport.respond_with([{ "mutation_id" => mutation_id, "status" => "applied", "version" => 1 }])

      InstantRecord.start
      assert_equal :ok, InstantRecord.tick

      path, payload = @transport.posts.sole
      assert_equal "/mutations", path
      assert_equal mutation_id, payload[:mutations].first[:id]

      assert_equal 0, InstantRecord.pending_count
      assert_equal "synced", memo.reload.sync_state
      assert_equal 1, @notifier.notifications
    end
  end

  def test_empty_outbox_posts_nothing
    in_browser do
      InstantRecord.start
      InstantRecord.tick
    end
    assert_empty @transport.posts
  end

  def test_poll_requests_a_zero_window_so_ticks_never_hold_a_stream
    InstantRecord::Client.cursor = 0 # already bootstrapped; exercise the poll branch
    in_browser do
      InstantRecord.start
      captured_path = nil
      @transport.define_singleton_method(:each_event) { |path, &blk| captured_path = path }
      InstantRecord.tick

      assert_includes captured_path, "window=0",
        "poll must ask the server to close after catch-up; a held stream starves the tick"
    end
  end

  def test_poll_applies_events_advances_cursor_once_and_notifies_once
    InstantRecord::Client.cursor = 0 # already bootstrapped; exercise the poll branch
    @transport.events_to_yield = [
      { "type" => "Memo", "id" => "m-1", "operation" => "create", "version" => 1, "cursor" => 7,
        "attributes" => { "id" => "m-1", "title" => "from server", "updated_at" => Time.current.iso8601 } },
      { "type" => "Memo", "id" => "m-2", "operation" => "create", "version" => 1, "cursor" => 8,
        "attributes" => { "id" => "m-2", "title" => "also from server", "updated_at" => Time.current.iso8601 } }
    ]

    in_browser do
      InstantRecord.start
      assert_equal :ok, InstantRecord.tick
    end

    assert_equal 2, @model.count
    assert_equal 8, InstantRecord.cursor
    assert_equal 1, @notifier.notifications, "one notification per pass, not per event"
  end

  def test_many_queued_writes_go_up_in_bounded_batches
    in_browser do
      InstantRecord.start
      500.times { |i| @model.create!(id: "burst-#{i}", title: "burst #{i}") }

      # Ack every mutation in whichever bounded batch arrives, as the real server would.
      @transport.define_singleton_method(:post_json) do |path, payload|
        @posts << [path, payload]
        {
          "results" => payload[:mutations].map do |m|
            { "mutation_id" => m[:id], "status" => "applied", "version" => 1 }
          end
        }
      end

      InstantRecord.tick
    end

    batch_size = InstantRecord.config.drain_batch_size
    assert_equal 500 / batch_size, @transport.posts.size,
      "500 writes must drain in bounded chunks of #{batch_size}, neither 500 single requests nor one unbounded POST"
    assert @transport.posts.all? { |(_path, payload)| payload[:mutations].size <= batch_size }
    assert_equal 500, @transport.posts.sum { |(_path, payload)| payload[:mutations].size }
    assert_equal 0, InstantRecord.pending_count, "acked mutations leave the outbox"
  end

  # A write of your own comes straight back down the stream. Re-applying it
  # changes nothing locally, so it must not be announced as a change — every
  # notification reloads pages that have no in-place refresh.

  def test_the_echo_of_your_own_write_is_not_announced_as_a_change
    in_browser do
      InstantRecord.start
      @model.create!(id: "mine", title: "my own write")

      @transport.respond_with(
        InstantRecord::OutboxMutation.pluck(:id).map do |id|
          { "mutation_id" => id, "status" => "applied", "version" => 1 }
        end
      )
      InstantRecord.tick

      notifications_before = @notifier.notifications
      row = @model.find("mine")

      # The server logs the change and streams it back to us.
      applied = InstantRecord::Client.apply_events([
        { "type" => "Memo", "id" => "mine", "operation" => "update", "version" => 1, "cursor" => 90,
          "attributes" => { "id" => "mine", "title" => "my own write", "state" => row.state,
                            "created_at" => row.created_at.iso8601(6), "updated_at" => row.updated_at.iso8601(6) } }
      ])

      assert_equal 0, applied, "re-applying our own row changes nothing"
      assert_equal notifications_before, @notifier.notifications,
        "announcing it would reload every tab for no reason"
    end
  end

  def test_a_genuine_remote_change_is_still_announced
    in_browser do
      InstantRecord.start
      @model.create!(id: "theirs", title: "original")

      before = @notifier.notifications
      applied = InstantRecord::Client.apply_events([
        { "type" => "Memo", "id" => "theirs", "operation" => "update", "version" => 2, "cursor" => 91,
          "attributes" => { "id" => "theirs", "title" => "edited elsewhere",
                            "updated_at" => (Time.current + 60).iso8601(6) } }
      ])

      assert_equal 1, applied
      assert_equal before + 1, @notifier.notifications
      assert_equal "edited elsewhere", @model.find("theirs").title
    end
  end

  # --- Consuming the change stream -------------------------------------------
  # The worker owns the socket because Ruby awaiting chunks would suspend the
  # sync guard. The wire format is parsed here, by the same SseParser the poll
  # path uses — one implementation, not two.

  def sse_frame(id, record_id)
    payload = JSON.generate(
      "type" => "Memo", "id" => record_id, "operation" => "create", "version" => 1,
      "attributes" => { "id" => record_id, "title" => record_id, "updated_at" => Time.current.iso8601 }
    )
    "id: #{id}\ndata: #{payload}\n\n"
  end

  def test_a_chunk_of_frames_is_parsed_and_applied
    in_browser do
      applied = InstantRecord::Client.consume_stream(sse_frame(31, "c-1") + sse_frame(32, "c-2"))

      assert_equal 2, applied
    end

    assert_equal %w[c-1 c-2], @model.order(:id).pluck(:id)
    assert_equal 32, InstantRecord.cursor
    assert_equal 1, @notifier.notifications, "one notification per chunk, not per event"
  end

  def test_a_frame_split_across_chunks_is_applied_once_whole
    frame = sse_frame(41, "split-1")
    head, tail = frame[0, 30], frame[30..]

    in_browser do
      assert_equal 0, InstantRecord::Client.consume_stream(head),
        "half a frame is not an event yet"
      assert_equal 0, @model.count

      assert_equal 1, InstantRecord::Client.consume_stream(tail)
    end

    assert_equal %w[split-1], @model.pluck(:id)
    assert_equal 41, InstantRecord.cursor
  end

  def parse_notice(notice)
    parse_notice_with_sync_notices(notice)[0, 2]
  end

  def parse_notice_with_sync_notices(notice)
    lines = notice.split("\n")
    deltas = []
    sync_notices = []
    lines[1..].each do |line|
      if line.start_with?("sync_notice:")
        sync_notices << JSON.parse(line.delete_prefix("sync_notice:"))
      else
        deltas << JSON.parse(line)
      end
    end
    [lines.first, deltas.empty? ? nil : deltas, sync_notices]
  end

  def test_a_stream_batch_tells_the_page_which_records_changed
    in_browser do
      InstantRecord::Client.consume_stream(sse_frame(71, "n-1") + sse_frame(72, "n-2"))
      InstantRecord::Client.consume_stream(sse_frame(73, "n-3"))
    end

    assert_equal 2, @notifier.notices.size
    header1, deltas1 = parse_notice(@notifier.notices[0])
    header2, deltas2 = parse_notice(@notifier.notices[1])
    assert_equal "records_changed", header1
    assert_equal "records_changed", header2
    assert_equal %w[n-1 n-2], deltas1.map { |d| d["id"] }
    assert_equal %w[Memo Memo], deltas1.map { |d| d["type"] }
    assert_equal %w[create create], deltas1.map { |d| d["op"] }
    assert_includes deltas1.first["changed_columns"], "title"
    assert_equal "n-1", deltas1.first.dig("attrs", "title")
    assert_equal ["n-3"], deltas2.map { |d| d["id"] }
    assert_equal "create", deltas2.first["op"]
  end

  def test_a_pure_self_ack_stays_quiet_while_still_marking_the_pass_changed_for_persistence
    InstantRecord::Client.cursor = 0
    in_browser do
      memo = @model.create!(id: "local-1", title: "mine")
      mutation_id = InstantRecord::OutboxMutation.sole.id
      @transport.respond_with([{ "mutation_id" => mutation_id, "status" => "applied", "version" => 1 }])

      changed = InstantRecord::Client.sync_pass

      assert changed, "draining the outbox mutates SQLite and must still tell the worker to persist the snapshot"
      assert_equal 0, InstantRecord.pending_count
      assert_equal "synced", memo.reload.sync_state
      assert_equal 1, memo.server_version
    end

    assert_empty @notifier.notices, "acknowledging our own local write must not trigger a records_changed reload"
  end

  def test_a_self_ack_with_a_concurrent_remote_delta_lists_only_the_remote_record
    InstantRecord::Client.cursor = 0
    in_browser do
      @model.create!(id: "local-1", title: "mine")
      mutation_id = InstantRecord::OutboxMutation.sole.id
      @transport.respond_with([{ "mutation_id" => mutation_id, "status" => "applied", "version" => 1 }])
      @transport.events_to_yield = [
        { "type" => "Memo", "id" => "remote-1", "operation" => "create", "version" => 2, "cursor" => 15,
          "attributes" => { "id" => "remote-1", "title" => "from peer", "updated_at" => Time.current.iso8601(6) } }
      ]

      InstantRecord.start
      InstantRecord.tick
    end

    assert_equal 1, @notifier.notices.size
    header, deltas = parse_notice(@notifier.notices.sole)
    assert_equal "records_changed", header
    assert_equal [{ "type" => "Memo", "id" => "remote-1", "op" => "create" }], deltas.map { |d| d.slice("type", "id", "op") },
      "a self-ack must not wipe the concurrent remote delta into an unlisted wildcard reload"
    assert_equal 15, InstantRecord.cursor
  end

  def test_a_rejected_write_during_sync_pass_notifies_the_rolled_back_record
    InstantRecord::Client.cursor = 0
    in_browser do
      memo = @model.create!(id: "local-1", title: "server value")
      server_stamp = memo.updated_at
      InstantRecord::OutboxMutation.delete_all
      memo.update!(title: "refused edit")
      mutation_id = InstantRecord::OutboxMutation.sole.id
      @transport.respond_with([{
        "mutation_id" => mutation_id, "status" => "rejected", "reason" => "not permitted",
        "server_attributes" => { "id" => memo.id, "title" => "server value", "updated_at" => server_stamp.iso8601(6) },
        "version" => 3
      }])

      InstantRecord.start
      InstantRecord.tick

      assert_equal "server value", memo.reload.title
    end

    header, deltas, sync_notices = parse_notice_with_sync_notices(@notifier.notices.sole)
    assert_equal "records_changed", header
    assert_equal [{ "type" => "Memo", "id" => "local-1", "op" => "update" }], deltas.map { |d| d.slice("type", "id", "op") }
    assert_equal "server value", deltas.sole.dig("attrs", "title")
    assert_equal 1, sync_notices.size
    assert_equal "rejected", sync_notices.sole["kind"]
    assert_equal "not permitted", sync_notices.sole["reason"]
  end

  def test_a_skipped_lww_write_during_sync_pass_notifies_the_winning_record
    InstantRecord::Client.cursor = 0
    in_browser do
      memo = @model.create!(id: "local-1", title: "my losing edit")
      mutation_id = InstantRecord::OutboxMutation.sole.id
      @transport.respond_with([{
        "mutation_id" => mutation_id, "status" => "applied", "version" => 4, "skipped" => true,
        "server_attributes" => { "id" => memo.id, "title" => "peer winner",
                                 "updated_at" => (memo.updated_at + 5).utc.iso8601(6) }
      }])

      InstantRecord.start
      InstantRecord.tick

      assert_equal "peer winner", memo.reload.title
    end

    header, deltas, sync_notices = parse_notice_with_sync_notices(@notifier.notices.sole)
    assert_equal "records_changed", header
    assert_equal [{ "type" => "Memo", "id" => "local-1", "op" => "update" }], deltas.map { |d| d.slice("type", "id", "op") }
    assert_equal "peer winner", deltas.sole.dig("attrs", "title")
    assert_equal 1, sync_notices.size
    assert_equal "conflict", sync_notices.sole["kind"]
    assert_equal "local-1", sync_notices.sole["record_id"]
  end

  def test_a_bootstrap_emits_an_unlisted_change_notice
    in_browser do
      InstantRecord.start
      InstantRecord.tick
    end

    assert_equal ["records_changed"], @notifier.notices
  end

  def test_a_failed_bootstrap_does_not_leak_unlisted_changes_into_later_notices
    @transport.define_singleton_method(:get_json) { |_path| raise InstantRecord::Client::Transport::Error, "offline" }

    in_browser do
      InstantRecord.start
      InstantRecord.tick
      assert_empty @notifier.notices

      InstantRecord::Client.consume_stream(sse_frame(81, "after-offline"))
    end

    header, deltas = parse_notice(@notifier.notices.sole)
    assert_equal "records_changed", header
    assert_equal [{ "type" => "Memo", "id" => "after-offline", "op" => "create" }], deltas.map { |d| d.slice("type", "id", "op") }
  end

  def test_an_eviction_emits_an_unlisted_change_notice
    windowed = syncable_model("Memo") { sync_window limit: 1, partition_by: :state }
    InstantRecord.sync(windowed)
    InstantRecord::Client.cursor = 0
    InstantRecord::Client.applying_remote do
      windowed.create!(id: "old", state: "a", created_at: 2.hours.ago, updated_at: 2.hours.ago)
      windowed.create!(id: "new", state: "a", created_at: 1.minute.ago, updated_at: 1.minute.ago)
    end

    in_browser do
      InstantRecord.start(cold_boot: true)
      InstantRecord.tick
    end

    assert_equal ["records_changed"], @notifier.notices
    assert_equal %w[new], windowed.pluck(:id)
  end

  def test_end_to_end_self_ack_echo_rejection_and_concurrent_remote_delta
    in_browser do
      # 1. Cold bootstrap emits wildcard notice.
      @transport.bootstrap_body = {
        "cursor" => 10,
        "records" => [
          { "type" => "Memo", "id" => "m-1", "version" => 1,
            "attributes" => { "id" => "m-1", "title" => "initial", "updated_at" => 1.minute.ago.utc.iso8601(6) } }
        ]
      }
      InstantRecord.start
      InstantRecord.tick
      assert_equal ["records_changed"], @notifier.notices

      # 2. Local edit acknowledged + echoed back in the same pass stays quiet.
      memo = @model.find("m-1")
      memo.update!(title: "my edit")
      mutation_id = InstantRecord::OutboxMutation.sole.id
      @transport.respond_with([{ "mutation_id" => mutation_id, "status" => "applied", "version" => 2 }])
      @transport.events_to_yield = [
        { "type" => "Memo", "id" => "m-1", "operation" => "update", "version" => 2, "cursor" => 11,
          "attributes" => InstantRecord.wire_attributes(memo.reload.attributes) }
      ]
      InstantRecord.tick
      assert_equal ["records_changed"], @notifier.notices, "self-ack plus own echo must stay completely quiet"
      assert_equal 11, InstantRecord.cursor
      assert_equal "synced", memo.reload.sync_state

      # 3. Local edit acked alongside a concurrent remote delta notifies only the remote record.
      memo.update!(title: "my second edit")
      mutation_id = InstantRecord::OutboxMutation.sole.id
      @transport.respond_with([{ "mutation_id" => mutation_id, "status" => "applied", "version" => 3 }])
      @transport.events_to_yield = [
        { "type" => "Memo", "id" => "m-1", "operation" => "update", "version" => 3, "cursor" => 12,
          "attributes" => InstantRecord.wire_attributes(memo.reload.attributes) },
        { "type" => "Memo", "id" => "m-2", "operation" => "create", "version" => 1, "cursor" => 13,
          "attributes" => { "id" => "m-2", "title" => "from another user", "updated_at" => Time.current.utc.iso8601(6) } }
      ]
      InstantRecord.tick
      assert_equal 2, @notifier.notices.size
      _h, d2 = parse_notice(@notifier.notices[1])
      assert_equal [{ "type" => "Memo", "id" => "m-2", "op" => "create" }], d2.map { |d| d.slice("type", "id", "op") }
      assert_equal 13, InstantRecord.cursor

      # 4. Rejected local edit + concurrent remote delta lists both records without wildcard fallback.
      accepted_attrs = InstantRecord.wire_attributes(memo.reload.attributes)
      memo.update!(title: "forbidden edit")
      mutation_id = InstantRecord::OutboxMutation.sole.id
      @transport.respond_with([{
        "mutation_id" => mutation_id, "status" => "rejected", "reason" => "forbidden",
        "server_attributes" => accepted_attrs, "version" => 3
      }])
      @transport.events_to_yield = [
        { "type" => "Memo", "id" => "m-3", "operation" => "create", "version" => 1, "cursor" => 14,
          "attributes" => { "id" => "m-3", "title" => "concurrent peer", "updated_at" => Time.current.utc.iso8601(6) } }
      ]
      InstantRecord.tick
      assert_equal 3, @notifier.notices.size
      assert_equal "records_changed", @notifier.notices[0]
      _h3, d3, sync_notices = parse_notice_with_sync_notices(@notifier.notices[2])
      assert_equal [
        { "type" => "Memo", "id" => "m-1", "op" => "update" },
        { "type" => "Memo", "id" => "m-3", "op" => "create" }
      ], d3.map { |d| d.slice("type", "id", "op") }
      assert_equal 1, sync_notices.size
      assert_equal "forbidden", sync_notices.sole["reason"]
      assert_equal "my second edit", memo.reload.title
    end
  end

  def test_more_changes_than_can_be_listed_are_not_listed
    in_browser do
      frames = (0..InstantRecord::Client::MAX_LISTED_CHANGES).map { |i| sse_frame(100 + i, "many-#{i}") }.join
      InstantRecord::Client.consume_stream(frames)
      InstantRecord::Client.consume_stream(sse_frame(900, "after"))
    end

    assert_equal "records_changed", @notifier.notices.first
    header, deltas = parse_notice(@notifier.notices.last)
    assert_equal "records_changed", header
    assert_equal 1, deltas.size
    assert_equal({ "type" => "Memo", "id" => "after", "op" => "create" }, deltas.first.slice("type", "id", "op"))
  end

  def test_update_and_destroy_deltas_carry_changed_columns_and_context_attrs
    in_browser do
      InstantRecord::Client.apply_events([
        { "type" => "Memo", "id" => "u-1", "operation" => "create", "version" => 1, "cursor" => 1,
          "attributes" => { "id" => "u-1", "title" => "v1", "owner" => "maya", "updated_at" => Time.current.iso8601(6) } }
      ])
      InstantRecord::Client.apply_events([
        { "type" => "Memo", "id" => "u-1", "operation" => "update", "version" => 2, "cursor" => 2,
          "attributes" => { "id" => "u-1", "title" => "v2", "owner" => "maya", "updated_at" => (Time.current + 10).iso8601(6) } }
      ])
      InstantRecord::Client.apply_events([
        { "type" => "Memo", "id" => "u-1", "operation" => "destroy", "version" => 3, "cursor" => 3, "attributes" => {} }
      ])
    end

    _h1, create_deltas = parse_notice(@notifier.notices[0])
    _h2, update_deltas = parse_notice(@notifier.notices[1])
    _h3, destroy_deltas = parse_notice(@notifier.notices[2])

    assert_equal "create", create_deltas.sole["op"]
    assert_equal "v1", create_deltas.sole.dig("attrs", "title")

    update_delta = update_deltas.sole
    assert_equal "update", update_delta["op"]
    assert_includes update_delta["changed_columns"], "title"
    refute_includes update_delta["changed_columns"], "owner"
    assert_equal "v2", update_delta.dig("attrs", "title")
    assert_equal "u-1", update_delta.dig("attrs", "id")

    destroy_delta = destroy_deltas.sole
    assert_equal "destroy", destroy_delta["op"]
    assert_equal [], destroy_delta["changed_columns"]
    assert_equal "u-1", destroy_delta.dig("attrs", "id")
  end

  def test_batch_coalesces_repeated_changes_to_the_same_record
    now = Time.current
    in_browser do
      InstantRecord::Client.apply_events([
        { "type" => "Memo", "id" => "c-1", "operation" => "create", "version" => 1, "cursor" => 10,
          "attributes" => { "id" => "c-1", "title" => "first", "state" => "open", "updated_at" => now.iso8601(6) } },
        { "type" => "Memo", "id" => "c-1", "operation" => "update", "version" => 2, "cursor" => 11,
          "attributes" => { "id" => "c-1", "title" => "second", "state" => "open", "updated_at" => (now + 5).iso8601(6) } }
      ])
    end

    _h, deltas = parse_notice(@notifier.notices.sole)
    assert_equal 1, deltas.size
    assert_equal "create", deltas.sole["op"]
    assert_equal "second", deltas.sole.dig("attrs", "title")
  end

  def test_oversized_attr_is_omitted_from_attrs_while_staying_in_changed_columns
    big = "x" * (InstantRecord::Client::MAX_ATTR_BYTES + 100)
    in_browser do
      InstantRecord::Client.apply_events([
        { "type" => "Memo", "id" => "big-1", "operation" => "create", "version" => 1, "cursor" => 20,
          "attributes" => { "id" => "big-1", "title" => big, "state" => "ok", "updated_at" => Time.current.iso8601(6) } }
      ])
    end

    _h, deltas = parse_notice(@notifier.notices.sole)
    delta = deltas.sole
    assert_includes delta["changed_columns"], "title"
    refute delta["attrs"].key?("title"), "values above MAX_ATTR_BYTES must be omitted from compact delta attrs"
    assert_equal "ok", delta.dig("attrs", "state")
  end

  def test_capture_local_changes_emits_typed_deltas_for_local_writes
    in_browser do
      memo = nil
      InstantRecord::Client.capture_local_changes do
        memo = @model.create!(id: "loc-1", title: "draft", state: "open")
        memo.update!(title: "published")
      end
      InstantRecord::Client.capture_local_changes do
        memo.destroy!
      end
    end

    assert_equal 2, @notifier.notices.size
    _h1, d1 = parse_notice(@notifier.notices[0])
    assert_equal "create", d1.sole["op"]
    assert_equal "published", d1.sole.dig("attrs", "title")

    _h2, d2 = parse_notice(@notifier.notices[1])
    assert_equal "destroy", d2.sole["op"]
    assert_equal "loc-1", d2.sole["id"]
  end

  def test_a_server_result_that_rolls_back_is_not_announced
    in_browser do
      @model.create!(id: "refused", title: "local")
      refuse_result_for("refused")

      assert_equal "local", @model.find("refused").title
      assert_empty InstantRecord::Client.changed_records
      assert_empty InstantRecord::Client.recorded_notices
    end
  end

  def test_a_server_result_that_rolls_back_leaves_what_was_noted_before
    in_browser do
      InstantRecord::Client.capture_local_changes do
        @model.create!(id: "refused", title: "local")
        refuse_result_for("refused")
      end
    end

    _header, deltas = parse_notice(@notifier.notices.sole)
    assert_equal ["create", "local"], [deltas.sole["op"], deltas.sole["attrs"]["title"]]
  end

  def test_a_history_page_that_rolls_back_announces_no_notice
    in_browser do
      memo = @model.create!(id: "contested", title: "local")
      InstantRecord::OutboxMutation.delete_all
      page = {
        "records" => [{ "type" => @model.name, "id" => memo.id, "version" => 2, "attributes" => {
          "id" => memo.id, "title" => "server", "updated_at" => (Time.now.utc + 60).iso8601(6)
        } }],
        "has_more" => false
      }
      refusing("INSERT ON instant_record_sync_metadata WHEN NEW.key LIKE 'history:%'") do
        InstantRecord::Client.handle_history(key: "q=1", response: JSON.generate(page))
      end
      refusing("INSERT ON instant_record_sync_metadata WHEN NEW.key LIKE 'history:%'") do
        InstantRecord::Client.send(:apply_history_page, @model, nil, page["records"], has_more: false)
      end

      assert_equal 0, InstantRecord::SyncNotice.count
      assert_empty InstantRecord::Client.recorded_notices
    end
  end

  def test_a_write_in_a_commit_callback_is_told_after_the_write_that_caused_it
    @model.after_create_commit { update!(title: "final") }
    in_browser do
      InstantRecord::Client.capture_local_changes { @model.create!(id: "updated", title: "draft") }
    end

    _header, deltas = parse_notice(@notifier.notices.sole)
    assert_equal ["create", "final"], [deltas.sole["op"], deltas.sole["attrs"]["title"]]
  end

  def test_a_destroy_in_a_commit_callback_is_told_after_the_create_that_caused_it
    @model.after_create_commit { self.class.find(id).destroy! }
    in_browser do
      InstantRecord::Client.capture_local_changes { @model.create!(id: "destroyed", title: "draft") }
    end

    _header, deltas = parse_notice(@notifier.notices.sole)
    assert_equal "destroy", deltas.sole["op"]
  end

  def test_a_commit_callback_that_raises_leaves_its_write_announced
    @model.after_create_commit { raise "boom" }
    in_browser do
      InstantRecord::Client.capture_local_changes do
        assert_raises(RuntimeError) { @model.create!(id: "written", title: "kept") }
      end
    end

    _header, deltas = parse_notice(@notifier.notices.sole)
    assert_equal "written", deltas.sole["id"]
  end

  def test_a_rollback_in_a_commit_callback_leaves_the_outer_write_announced
    @model.after_create_commit { self.class.transaction { raise ActiveRecord::Rollback } }
    in_browser do
      InstantRecord::Client.capture_local_changes { @model.create!(id: "written", title: "kept") }
    end

    _header, deltas = parse_notice(@notifier.notices.sole)
    assert_equal "written", deltas.sole["id"]
  end

  # A rejection that writes the server's row and notes it, and then cannot be stored.
  def refuse_result_for(record_id)
    mutation = InstantRecord::OutboxMutation.find_by!(record_id: record_id)
    result = {
      "mutation_id" => mutation.id, "status" => "rejected", "reason" => "no", "hlc" => InstantRecord::HLC.tick,
      "server_attributes" => { "id" => record_id, "title" => "server", "updated_at" => (Time.now.utc + 60).iso8601(6) }
    }
    refusing("UPDATE ON instant_record_sync_metadata WHEN NEW.key LIKE 'hlc_row:%'") do
      InstantRecord::Client.apply_results([result])
    end
  end

  # The database refuses that write for as long as the block runs, as a full disk would.
  def refusing(write)
    connection = ActiveRecord::Base.connection
    connection.execute("CREATE TRIGGER refuse BEFORE #{write} BEGIN SELECT RAISE(ABORT, 'refused'); END")
    assert_raises(ActiveRecord::StatementInvalid) { yield }
  ensure
    connection.execute("DROP TRIGGER IF EXISTS refuse")
  end

  def test_bootstrapped_drain_emits_typed_deltas_for_rejected_and_keeps_self_ack_quiet
    InstantRecord::Client.cursor = 5
    in_browser do
      kept = @model.create!(id: "kept-1", title: "kept")
      doomed = @model.create!(id: "doomed-1", title: "rejected")
      m_kept = InstantRecord::OutboxMutation.find_by!(record_id: kept.id)
      m_doomed = InstantRecord::OutboxMutation.find_by!(record_id: doomed.id)
      @transport.respond_with([
        { "mutation_id" => m_kept.id, "status" => "applied", "version" => 3 },
        { "mutation_id" => m_doomed.id, "status" => "rejected", "reason" => "forbidden" }
      ])

      InstantRecord.start
      InstantRecord.tick
    end

    _h, deltas = parse_notice(@notifier.notices.sole)
    assert_equal [{ "type" => "Memo", "id" => "doomed-1", "op" => "destroy" }], deltas.map { |d| d.slice("type", "id", "op") }
    assert_equal "synced", @model.find("kept-1").sync_state
  end

  def test_notice_exceeding_byte_budget_degrades_to_wildcard
    payload = "a" * 2000
    in_browser do
      events = 40.times.map do |i|
        { "type" => "Memo", "id" => "b-#{i}", "operation" => "create", "version" => 1, "cursor" => 100 + i,
          "attributes" => { "id" => "b-#{i}", "title" => payload, "updated_at" => Time.current.iso8601(6) } }
      end
      InstantRecord::Client.apply_events(events)
    end

    assert_equal ["records_changed"], @notifier.notices
  end

  def test_reopening_the_stream_discards_a_half_received_frame
    in_browser do
      InstantRecord::Client.consume_stream(sse_frame(51, "dropped")[0, 25]) # connection dies mid-frame
      InstantRecord::Client.reset_stream

      # The next stream starts clean; the stale prefix must not corrupt it.
      assert_equal 1, InstantRecord::Client.consume_stream(sse_frame(52, "after-reconnect"))
    end

    assert_equal %w[after-reconnect], @model.pluck(:id)
    assert_equal 52, InstantRecord.cursor
  end

  def test_consume_stream_b64_round_trips_and_answers_busy
    encoded = Base64.strict_encode64(sse_frame(61, "b64-1"))

    in_browser do
      reply = JSON.parse(InstantRecord.consume_stream_b64(encoded))
      assert reply["ok"]
      assert_equal 1, reply["applied"]
      assert_equal 61, reply["cursor"]

      InstantRecord.instance_variable_set(:@ticking, true)
      assert_equal true, JSON.parse(InstantRecord.consume_stream_b64(encoded))["busy"],
        "a busy reply must leave the chunk unconsumed so the worker can resend it"
    end
  ensure
    InstantRecord.instance_variable_set(:@ticking, false)
  end

  def test_a_busy_chunk_is_not_half_consumed
    encoded = Base64.strict_encode64(sse_frame(71, "resend-me"))

    in_browser do
      InstantRecord.instance_variable_set(:@ticking, true)
      InstantRecord.consume_stream_b64(encoded)
      InstantRecord.instance_variable_set(:@ticking, false)

      # The worker resends the same chunk; it must apply exactly once.
      reply = JSON.parse(InstantRecord.consume_stream_b64(encoded))
      assert_equal 1, reply["applied"]
    end

    assert_equal %w[resend-me], @model.pluck(:id)
  end

  # Coalescing: the VM must not be re-entered, so a pass already in flight is
  # the natural place to absorb every request that arrives while it runs.

  def test_requests_arriving_during_a_pass_coalesce_into_one_more_pass
    in_browser do
      InstantRecord.start
      @model.create!(id: "first", title: "first")

      # 50 writes land while the pass is posting. None may start a second pass,
      # and none may be dropped — so exactly one more pass should follow.
      once = true
      @transport.on_post = lambda do
        next unless once

        once = false
        50.times { |i| @model.create!(id: "during-#{i}", title: "during #{i}") }
        50.times { InstantRecord.tick }
      end

      InstantRecord.tick
    end

    assert_equal 2, @transport.posts.size,
      "50 requests during one pass must collapse into a single extra pass"
    carried = @transport.posts.last.last[:mutations].map { |m| m[:record_id] || m["record_id"] }
    50.times { |i| assert_includes carried, "during-#{i}" }
  end

  def test_a_request_arriving_during_a_pass_is_never_dropped
    in_browser do
      InstantRecord.start
      @model.create!(id: "first", title: "first")

      once = true
      @transport.on_post = lambda do
        next unless once

        once = false
        @model.create!(id: "late", title: "arrived mid-pass")
        InstantRecord.tick
      end

      InstantRecord.tick
    end

    posted = @transport.posts.flat_map { |(_path, body)| body[:mutations].map { |m| m[:record_id] || m["record_id"] } }
    assert_includes posted, "late", "a write that arrived mid-pass must still reach the server"
  end

  def test_a_history_fetch_holding_the_guard_still_reports_busy
    in_browser do
      InstantRecord.start
      InstantRecord.instance_variable_set(:@ticking, true)

      assert_equal :busy, InstantRecord.tick,
        "the worker needs to hear busy so it retries; nothing is looping to absorb it"
    end
  ensure
    InstantRecord.instance_variable_set(:@ticking, false)
  end

  # --- tick_json: the worker's retry signal ----------------------------------
  # There is no heartbeat, so the pass has to say whether it is worth coming back.

  def test_tick_json_reports_an_empty_outbox_so_an_idle_client_goes_quiet
    in_browser do
      InstantRecord.start
      reply = JSON.parse(InstantRecord.tick_json)

      assert reply["ok"]
      assert_equal 0, reply["pending"], "nothing queued means the worker stops retrying"
    end
  end

  def test_tick_json_reports_work_still_queued_when_the_drain_fails
    @transport.define_singleton_method(:post_json) { |*| raise InstantRecord::Client::Transport::Error, "offline" }

    in_browser do
      InstantRecord.start
      @model.create!(id: "stuck-1", title: "cannot go up yet")
      reply = JSON.parse(InstantRecord.tick_json)

      assert_equal 1, reply["pending"], "a failed drain must keep the retry alive"
    end
  end

  def test_tick_json_answers_busy_rather_than_re_entering_the_vm
    InstantRecord.instance_variable_set(:@ticking, true)

    in_browser do
      InstantRecord.start
      assert_equal true, JSON.parse(InstantRecord.tick_json)["busy"]
    end
  ensure
    InstantRecord.instance_variable_set(:@ticking, false)
  end

  def test_tick_json_never_raises_across_the_boundary
    @transport.define_singleton_method(:post_json) { |*| raise "something unexpected" }

    in_browser do
      InstantRecord.start
      @model.create!(id: "boom-1", title: "unexpected failure")
      reply = JSON.parse(InstantRecord.tick_json)

      refute reply["ok"]
      assert_equal 1, reply["pending"], "an unexpected failure must still be retried"
    end
  end

  # --- Streamed changes ------------------------------------------------------
  # Ruby can't hold a tailing stream (each awaited chunk would suspend the
  # single-flight tick), so the worker holds it and feeds events in.

  def streamed_event(id, cursor)
    { "type" => "Memo", "id" => id, "operation" => "create", "version" => 1, "cursor" => cursor,
      "attributes" => { "id" => id, "title" => id, "updated_at" => Time.current.iso8601 } }
  end

  def test_streamed_events_apply_advance_the_cursor_and_notify_once
    in_browser do
      applied = InstantRecord.apply_events([streamed_event("s-1", 11), streamed_event("s-2", 12)])

      assert_equal 2, applied
    end

    assert_equal %w[s-1 s-2], @model.order(:id).pluck(:id)
    assert_equal 12, InstantRecord.cursor
    assert_equal 1, @notifier.notifications, "one notification per batch, not per event"
  end

  def test_streamed_events_are_idempotent
    in_browser do
      InstantRecord.apply_events([streamed_event("s-1", 11)])
      InstantRecord.apply_events([streamed_event("s-1", 11)])
    end

    assert_equal 1, @model.count, "a replayed batch must not duplicate rows"
    assert_equal 11, InstantRecord.cursor
  end

  def test_an_empty_batch_changes_nothing_and_stays_quiet
    in_browser { assert_equal 0, InstantRecord.apply_events([]) }

    assert_equal 0, @notifier.notifications
    assert_equal 0, InstantRecord.cursor
  end

  def test_a_live_stream_stands_the_catch_up_poll_down
    InstantRecord::Client.cursor = 0 # already bootstrapped; exercise the poll branch
    polled = false
    @transport.define_singleton_method(:each_event) { |_path, &_blk| polled = true }

    in_browser do
      InstantRecord.start
      InstantRecord.streaming = true
      InstantRecord.tick

      refute polled, "the stream is already delivering; the poll must not duplicate it"

      # And when the stream drops, the poll takes over again.
      InstantRecord.streaming = false
      InstantRecord.tick
      assert polled
    end
  ensure
    InstantRecord.streaming = false
  end

  def test_streaming_does_not_stop_the_outbox_draining
    in_browser do
      InstantRecord.start
      InstantRecord.streaming = true
      @model.create!(id: "local-1", title: "written locally")
      InstantRecord.tick
    end

    assert_equal 1, @transport.posts.size, "writes must still go up while the stream carries changes down"
  ensure
    InstantRecord.streaming = false
  end

  def test_nothing_changed_means_no_notification
    InstantRecord::Client.cursor = 0 # already bootstrapped; a fresh client's bootstrap counts as a change
    in_browser do
      InstantRecord.start
      InstantRecord.tick
    end
    assert_equal 0, @notifier.notifications
  end

  def test_overlapping_tick_is_skipped_not_queued
    in_browser do
      @model.create!(title: "hello")
      nested_result = nil
      @transport.on_post = -> { nested_result = InstantRecord.tick }

      InstantRecord.start
      assert_equal :ok, InstantRecord.tick

      assert_equal :busy, nested_result
      assert_equal 1, @transport.posts.size, "no duplicate POST from the nested tick"
    end
  end

  def test_guard_releases_after_transport_failure
    InstantRecord::Client.cursor = 0
    in_browser do
      @model.create!(title: "hello")
      failing = Object.new
      def failing.post_json(*) = raise(InstantRecord::Client::Transport::Error, "offline")
      def failing.each_event(*) = raise(InstantRecord::Client::Transport::Error, "offline")
      def failing.get_json(*) = raise(InstantRecord::Client::Transport::Error, "offline")
      InstantRecord::Client.transport = failing

      InstantRecord.start
      assert_equal :ok, InstantRecord.tick, "failures are caught per phase"
      assert_equal 1, InstantRecord.pending_count, "mutation stays queued for retry"

      InstantRecord::Client.transport = @transport
      assert_equal :ok, InstantRecord.tick, "guard released; next tick runs"
      assert_equal 1, @transport.posts.size
    end
  end

  def test_sync_now_works_without_start
    in_browser do
      @model.create!(title: "hello")
      mutation_id = InstantRecord::OutboxMutation.sole.id
      @transport.respond_with([{ "mutation_id" => mutation_id, "status" => "applied", "version" => 1 }])

      assert_equal :ok, InstantRecord.sync_now
      assert_equal 0, InstantRecord.pending_count
    end
  end
end

class SseParserTest < Minitest::Test
  def test_joins_multiline_data_across_chunks
    events = []
    parser = InstantRecord::Client::Transport::SseParser.new { |event| events << event }

    parser.feed("id: 42\ndata: {\n: comment\ndata:\n")
    assert_empty events
    parser.feed('data: "type":"Memo",' + "\ndata:" + '"id":"m-1"}' + "\n\n")

    assert_equal [{ "type" => "Memo", "id" => "m-1", "cursor" => 42 }], events
  end

  def test_accepts_fields_with_or_without_the_optional_space
    ["", " "].product(["", " "]).each do |id_space, data_space|
      events = []
      parser = InstantRecord::Client::Transport::SseParser.new { |event| events << event }

      parser.feed("id:#{id_space}42\ndata:#{data_space}{\"type\":\"Memo\",\"id\":\"m-1\"}\n\n")

      assert_equal [{ "type" => "Memo", "id" => "m-1", "cursor" => 42 }], events
    end
  end

  def test_parses_events_and_merges_cursor_from_id
    events = []
    parser = InstantRecord::Client::Transport::SseParser.new { |e| events << e }

    parser.feed("id: 42\nevent: change\ndata: {\"type\":\"Memo\",\"id\":\"m-1\"}\n\n")

    assert_equal [{ "type" => "Memo", "id" => "m-1", "cursor" => 42 }], events
  end

  def test_handles_chunks_split_mid_event
    events = []
    parser = InstantRecord::Client::Transport::SseParser.new { |e| events << e }

    parser.feed("id: 7\nevent: change\ndata: {\"a\"")
    assert_empty events

    parser.feed(":1}\n\nid: 8\nevent: change\ndata: {\"a\":2}\n\n")
    assert_equal [{ "a" => 1, "cursor" => 7 }, { "a" => 2, "cursor" => 8 }], events
  end

  def test_handles_crlf_events_at_every_chunk_boundary
    stream = "id: 7\r\ndata: {\"a\":1}\r\n\r\nid: 8\r\ndata: {\"a\":2}\r\n\r\n"

    (0..stream.length).each do |boundary|
      events = []
      parser = InstantRecord::Client::Transport::SseParser.new { |event| events << event }
      parser.feed(stream[0...boundary])
      parser.feed(stream[boundary..])

      assert_equal [{ "a" => 1, "cursor" => 7 }, { "a" => 2, "cursor" => 8 }], events,
        "split at byte #{boundary}"
    end
  end

  def test_ignores_blocks_without_data
    events = []
    parser = InstantRecord::Client::Transport::SseParser.new { |e| events << e }

    parser.feed(": keepalive comment\n\n")
    assert_empty events
  end
end
