require "test_helper"
require "open3"
require "tmpdir"

class WriteStatusTest < Minitest::Test
  def setup
    @heard = heard = []
    @model = syncable_model("Note") do
      validates :title, presence: true
      on_returned_write { |status| heard << status }
    end
    InstantRecord.sync(@model)
    InstantRecord::Client.notifier = Class.new { def records_changed = nil }.new
    reset_instant_record_tables!
  end

  def teardown
    InstantRecord.sync
    InstantRecord::Client.notifier = nil
    InstantRecord::Client.forget_database
  end

  # -- States.

  def test_a_record_this_device_never_wrote_has_no_write_to_report
    in_browser do
      InstantRecord::Client.apply_change("type" => "Note", "id" => "n1", "operation" => "create", "version" => 1,
        "attributes" => { "id" => "n1", "title" => "Theirs", "updated_at" => Time.now.utc.iso8601(6) })
      status = @model.find("n1").write_status
      assert_equal ["none", "", []], [status.state, status.label, status.actions]
      assert_nil status.at
    end
  end

  def test_the_server_is_asked_nothing_and_says_none
    note = on_server { @model.create!(title: "Served") }
    on_server { assert_equal 0, queries { assert_equal "none", note.write_status.state } }
  end

  def test_a_queued_write_waits_and_says_what_was_written
    in_browser do
      note = @model.create!(title: "Mine", state: "open")
      status = note.write_status
      assert status.waiting?
      assert_equal ["create", "Mine", "open", 1], [status.operation, status.wrote["title"], status.wrote["state"], status.queued]
      refute status.wrote.key?("sync_state")
      assert_equal ["amend"], status.actions
      assert_in_delta Time.now.to_f, status.at.to_f, 5
      assert_raises(ArgumentError) { status.let_go! }
      assert_raises(ArgumentError) { status.retry! }
    end
  end

  def test_an_accepted_write_is_settled_and_says_only_that_the_server_has_it
    in_browser do
      note = @model.create!(title: "Mine")
      accept(note)
      status = note.reload.write_status
      assert status.settled?
      assert_equal "The server has it.", status.label
      assert_in_delta Time.now.to_f, status.at.to_f, 5
      assert_empty status.actions
    end
  end

  def test_a_skipped_write_is_returned_and_leaves_no_settled_mark
    in_browser do
      note = settled_note
      InstantRecord::WriteStatus.forget("Note", note.id)
      note.update!(title: "Losing")
      apply(note, "status" => "applied", "skipped" => true, "version" => 3, "server_attributes" => row(note, title: "Winning"))
      status = note.reload.write_status
      assert status.returned?
      assert_equal ["conflict", "Losing", "Winning"], [status.kind, status.wrote["title"], status.server_attributes["title"]]
      assert_equal "none", status.let_go!.state
    end
  end

  # Two processes on one file, as an app that was closed and opened again.
  RESTART = <<~'RUBY'
    require "test_helper"
    Minitest.seed ||= 0
    Minitest.define_singleton_method(:run) { |*| true }
    include InstantRecordTestHelpers
    first = !File.exist?(ARGV[0])
    ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ARGV[0])
    if first
      ActiveRecord::Migration.suppress_messages do
        ActiveRecord::MigrationContext.new(File.expand_path("db/migrate")).migrate
        ActiveRecord::Schema.define do
          create_table(:items, id: :string) { |t| t.string :title; t.string :state; t.string :owner; t.integer :server_version, null: false, default: 0; t.string :sync_state, null: false, default: "synced"; t.timestamps }
        end
      end
    end
    NOTE = syncable_model("Note")
    InstantRecord.sync(NOTE)
    answer = ->(result) { InstantRecord::Client.apply_results([{ "mutation_id" => InstantRecord::OutboxMutation.ordered.first.id }.merge(result)]) }
    in_browser do
      if first
        NOTE.create!(id: "n1", title: "reject me", state: "open")
        answer.call("status" => "rejected", "reason" => "Title is not allowed")
        NOTE.create!(id: "n2", title: "Accepted")
        answer.call("status" => "applied", "version" => 1)
        NOTE.create!(id: "n3", title: "Offline")
        NOTE.create!(id: "n4", title: "Held", hold_for: 600)
      else
        seen = %w[n1 n2 n3 n4].map { |id| InstantRecord.write_status("Note", id).as_status }
        amended = InstantRecord.write_status("Note", "n1").amend!("title" => "allowed")
        puts JSON.generate("gone" => seen, "amended" => amended.as_status, "state" => NOTE.find("n1").state)
      end
    end
  RUBY

  def test_every_state_is_reported_after_the_app_restarted
    Dir.mktmpdir do |dir|
      script = File.join(dir, "restart.rb")
      File.write(script, RESTART)
      root = File.expand_path("..", __dir__)
      out = nil
      2.times do
        out, status = Open3.capture2e(RbConfig.ruby, "-W0", "-I#{root}/lib", "-I#{root}/test", script, File.join(dir, "app.sqlite3"), chdir: root)
        assert status.success?, out
      end
      told = JSON.parse(out.lines.grep(/\A\{/).last)
      assert_equal %w[returned settled waiting held], told["gone"].map { |one| one["state"] }
      assert_equal ["Title is not allowed", "reject me"], [told["gone"][0]["reason"], told["gone"][0]["wrote"]["title"]]
      assert_equal ["waiting", "allowed", "open"], [told["amended"]["state"], told["amended"]["wrote"]["title"], told["state"]]
    end
  end

  def test_a_write_the_server_kept_failing_on_is_returned_and_can_be_sent_again
    in_browser do
      note = @model.create!(title: "Poison")
      fail_on_server(note)
      assert_equal 1, InstantRecord::Client.quarantined_mutations.size

      status = InstantRecord.write_status("Note", note.id)
      assert_equal ["returned", "failed", "Poison"], [status.state, status.kind, status.wrote["title"]]
      assert_includes status.reason, "500"
      assert_equal 0, InstantRecord::SyncNotice.count, "reading writes nothing"

      assert status.retry!.waiting?
      assert_equal "Poison", @model.find(note.id).title
      assert_empty InstantRecord::Client.quarantined_mutations
      assert_equal 0, InstantRecord::SyncNotice.active.count
    end
  end

  # -- Several writes on one record.

  def test_a_long_offline_spell_is_one_waiting_status_and_settles_as_one
    in_browser do
      note = @model.create!(title: "Day 0")
      start = Time.now.utc - 9 * 86_400
      InstantRecord::OutboxMutation.update_all(created_at: start)
      8.times { |day| note.update!(title: "Day #{day + 1}") }
      InstantRecord::Client.forget_database

      status = @model.find(note.id).write_status
      assert_equal ["waiting", 9, "Day 8"], [status.state, status.queued, status.wrote["title"]]

      results = InstantRecord::OutboxMutation.ordered.each_with_index.map { |m, i| { "mutation_id" => m.id, "status" => "applied", "version" => i + 1 } }
      InstantRecord::Client.apply_results(results[0..3])
      assert_equal ["waiting", 5], [note.write_status.state, note.write_status.queued]
      InstantRecord::Client.apply_results(results[4..])
      assert_equal ["settled", 0], [note.write_status.state, note.write_status.queued]
    end
  end

  def test_a_refused_create_and_the_edits_on_it_are_sent_again_as_one_create
    in_browser do
      note = @model.create!(title: "reject me", state: "open")
      note.update!(title: "Better")
      first, second = InstantRecord::OutboxMutation.ordered.to_a
      InstantRecord::Client.apply_results([
        { "mutation_id" => first.id, "status" => "rejected", "reason" => "Title is not allowed" },
        { "mutation_id" => second.id, "status" => "rejected", "reason" => "Record not found" }
      ])
      status = InstantRecord.write_status("Note", note.id)
      assert_equal ["returned", 2, "Title is not allowed"], [status.state, status.returned, status.reason]
      assert_equal ["Title is not allowed", "Record not found"], status.reasons
      assert_equal %w[Better open], status.wrote.values_at("title", "state")

      assert status.retry!.waiting?
      sent = InstantRecord::OutboxMutation.sole
      assert_equal ["create", "Better", "open"], [sent.operation, sent.changes_payload["title"], sent.changes_payload["state"]]
      assert_equal 0, InstantRecord::SyncNotice.active.count
    end
  end

  def test_a_newer_write_waits_first_and_the_older_returned_one_shows_again_after_it
    in_browser do
      note = settled_note
      note.update!(title: "Refused")
      note.update!(state: "done")
      refuse_first(note, "No")
      status = note.reload.write_status
      assert_equal ["waiting", 1, 1], [status.state, status.queued, status.returned]

      accept(note)
      status = note.reload.write_status
      assert_equal ["returned", "Refused"], [status.state, status.wrote["title"]]
      status.let_go!
      assert_equal "settled", note.write_status.state
    end
  end

  def test_a_write_that_failed_and_a_later_one_that_was_refused_are_sent_again_in_the_order_written
    in_browser do
      note = settled_note
      note.update!(title: "Old")
      fail_on_server(note)
      note.reload.update!(title: "New")
      refuse_first(note, "No")
      status = note.reload.write_status
      assert_equal ["New", 2], [status.wrote["title"], status.returned]
      status.retry!
      assert_equal "New", InstantRecord::OutboxMutation.sole.changes_payload["title"]
    end
  end

  def test_writes_that_came_back_in_the_same_moment_keep_their_order
    in_browser do
      6.times do
        note = settled_note
        note.update!(title: "One")
        note.update!(title: "Two")
        2.times { refuse_first(note, "No") }
        InstantRecord::SyncNotice.update_all(created_at: Time.now.utc)
        assert_equal "Two", note.write_status.wrote["title"]
      end
    end
  end

  def test_letting_go_puts_every_returned_write_of_the_record_away
    in_browser do
      note = settled_note
      note.update!(title: "One")
      note.update!(title: "Two")
      2.times { refuse_first(note, "No") }
      assert_equal 2, note.write_status.returned
      assert_equal "settled", note.write_status.let_go!.state
      assert_equal "First", note.reload.title
      assert_equal 2, InstantRecord::SyncNotice.where.not(dismissed_at: nil).count
    end
  end

  def test_a_refused_destroy_can_be_sent_again_or_let_go_and_not_amended
    in_browser do
      note = settled_note
      attributes = row(note)
      note.destroy!
      apply(note, "status" => "rejected", "reason" => "Not yours", "server_attributes" => attributes)
      status = InstantRecord.write_status("Note", note.id)
      assert_equal %w[retry let_go], status.actions
      assert_raises(ArgumentError) { status.amend!("title" => "x") }
      status.retry!
      refute @model.exists?(note.id)
      assert_equal "destroy", InstantRecord::OutboxMutation.sole.operation
    end
  end

  # -- Held.

  def test_a_held_write_amended_never_sends_its_first_text_and_keeps_its_release
    in_browser do
      note = @model.create!(title: "Frist", state: "open", hold_for: 60)
      status = note.write_status
      assert status.held?
      assert_equal %w[amend let_go], status.actions

      amended = status.amend!("title" => "First")
      assert amended.held?
      assert_equal status.release_at.to_f, amended.release_at.to_f
      assert_equal status.mutation_id, amended.mutation_id
      payload = InstantRecord::OutboxMutation.sole.changes_payload
      assert_equal %w[First open], payload.values_at("title", "state")
      assert_equal "First", @model.find(note.id).title

      later = Time.now.utc + 61
      sent = InstantRecord::Client.drain_batch(now: later).sole
      assert_equal ["create", "First"], [sent[:operation], sent[:changes]["title"]]
      assert InstantRecord::HLC.valid?(sent[:hlc])
    end
  end

  def test_a_held_edit_let_go_after_an_amend_goes_back_to_what_the_server_has
    in_browser do
      note = settled_note
      note.hold_for = 60
      note.update!(title: "Edit")
      note.write_status.amend!("title" => "Edited again", "state" => "done")
      assert_equal "settled", note.write_status.let_go!.state
      assert_equal "First", @model.find(note.id).title
      assert_nil @model.find(note.id).state
      assert_equal 0, InstantRecord::OutboxMutation.count
    end
  end

  def test_an_amend_of_one_column_does_not_win_back_another_the_server_changed_since
    in_browser do
      note = settled_note
      note.hold_for = 60
      note.update!(title: "Mine", owner: "me")
      InstantRecord::Client.apply_change("type" => "Note", "id" => note.id, "operation" => "update", "version" => 5,
        "hlc" => InstantRecord::HLC.from_time(Time.now.utc + 2, node: InstantRecord::HLC::SERVER_NODE),
        "attributes" => row(note, title: "Theirs", at: Time.now.utc + 2))
      assert_equal "Theirs", @model.find(note.id).title
      @model.find(note.id).write_status.amend!("state" => "done")
      payload = InstantRecord::OutboxMutation.sole.changes_payload
      refute payload.key?("title"), payload.inspect
      assert_equal ["done", "me"], payload.values_at("state", "owner")
    end
  end

  def test_a_held_destroy_let_go_is_settled_again
    in_browser do
      note = settled_note
      note.destroy!(hold_for: 60)
      assert_equal "held", InstantRecord.write_status("Note", note.id).state
      assert_equal "settled", InstantRecord.write_status("Note", note.id).let_go!.state
    end
  end

  def test_in_a_staging_branch_an_amend_of_a_write_from_before_it_is_queued_and_stays_held
    in_browser do
      note = @model.create!(title: "Frist", hold_for: 60)
      InstantRecord.singleton_class.class_eval { alias_method :unstubbed_branched?, :branched?; define_method(:branched?) { true } }
      status = note.write_status.amend!("title" => "First")
      assert_equal ["held", 2], [status.state, status.queued]
      assert_equal %w[Frist First], InstantRecord::OutboxMutation.ordered.map { |mutation| mutation.changes_payload["title"] }
    ensure
      InstantRecord.singleton_class.class_eval { alias_method :branched?, :unstubbed_branched? }
    end
  end

  def test_an_amend_the_model_refuses_changes_nothing
    in_browser do
      note = @model.create!(title: "Good", hold_for: 60)
      assert_raises(ActiveRecord::RecordInvalid) { note.write_status.amend!("title" => "") }
      assert_equal "Good", InstantRecord::OutboxMutation.sole.changes_payload["title"]
      assert_equal "Good", @model.find(note.id).title
    end
  end

  def test_a_held_write_that_has_been_released_cannot_be_amended_as_held
    in_browser do
      note = @model.create!(title: "Good", hold_for: 60)
      status = note.write_status
      InstantRecord::OutboxMutation.update_all(release_at: Time.now.utc - 1)
      assert_raises(ArgumentError) { status.amend!("title" => "Late") }
      assert_raises(ArgumentError) { status.let_go! }
      assert note.write_status.waiting?
    end
  end

  def test_a_waiting_write_amended_queues_another_behind_it
    in_browser do
      note = @model.create!(title: "One")
      status = note.write_status.amend!("title" => "Two", "sync_state" => "synced", "nonsense" => 1)
      assert_equal ["waiting", 2, "Two"], [status.state, status.queued, status.wrote["title"]]
      assert_equal "pending", @model.find(note.id).sync_state
    end
  end

  # -- Many at once.

  def test_a_long_list_takes_as_many_queries_as_a_short_one
    in_browser do
      notes = Array.new(200) { |i| @model.create!(title: "Note #{i}") }
      refuse(notes[0], "No")
      accept(notes[1])
      few = queries { InstantRecord.write_statuses(notes.first(2)) }
      many = queries { InstantRecord.write_statuses(notes) }
      assert_equal few, many
      assert_operator many, :<=, 6, "for 200 rows"

      statuses = InstantRecord.write_statuses(notes)
      assert_equal %w[returned settled waiting], notes.first(3).map { |note| statuses[note.id].state }
      assert_empty InstantRecord.write_statuses([])
    end
  end

  def test_a_list_is_of_one_model
    other = syncable_model("Other")
    in_browser { assert_raises(ArgumentError) { InstantRecord.write_statuses([@model.new(id: "a"), other.new(id: "b")]) } }
  end

  # -- The settled mark.

  def test_the_mark_goes_with_the_record
    in_browser do
      note = settled_note
      assert_equal 1, marks
      note.destroy!
      apply(note, "status" => "applied")
      assert_equal 0, marks, "an accepted destroy leaves none"

      other = settled_note
      InstantRecord::Client.apply_change("type" => "Note", "id" => other.id, "operation" => "destroy")
      assert_equal 0, marks
    end
  end

  def test_the_mark_goes_with_an_eviction_and_with_an_identity
    model = syncable_model("Note") { sync_window limit: 1 }
    namespaced = InstantRecord::WriteStatus.settled_key("Note::Draft", "d1")
    InstantRecord.sync(model)
    in_browser do
      2.times { |i| accept(model.create!(title: "Note #{i}", created_at: Time.now.utc - i * 60)) }
      InstantRecord::SyncMetadata.set(namespaced, Time.now.utc.iso8601(6))
      InstantRecord::Client.request_eviction
      InstantRecord::Client.evict_beyond_windows
      assert_equal [1, 2], [model.count, marks]
      assert InstantRecord::SyncMetadata.get(namespaced)

      InstantRecord::Client.reset("types" => ["Note"])
      assert_equal 1, marks
      assert InstantRecord::SyncMetadata.get(namespaced)
    end
  end

  # -- The callback.

  def test_the_model_hears_once_of_a_refused_a_failed_and_an_overwritten_write
    in_browser do
      refused = @model.create!(title: "Refused")
      refuse(refused, "No")
      failed = @model.create!(title: "Failed")
      fail_on_server(failed)
      overwritten = settled_note
      overwritten.update_columns(title: "Unsent", sync_state: "pending")
      InstantRecord::Client.apply_change("type" => "Note", "id" => overwritten.id, "operation" => "update", "version" => 9,
        "attributes" => row(overwritten, title: "Theirs", at: Time.now.utc + 60))
    end
    assert_equal %w[rejected failed conflict], @heard.map(&:kind)
    assert_equal %w[Refused Failed Unsent], @heard.map { |status| status.wrote["title"] }
  end

  def test_the_model_hears_of_the_write_that_came_back_and_not_of_one_queued_behind_it
    in_browser do
      note = @model.create!(title: "Refused")
      note.update!(title: "Behind")
      refuse_first(note, "No")
      heard = @heard.sole
      assert_equal ["returned", "No", "Refused"], [heard.state, heard.reason, heard.wrote["title"]]
      assert_equal "waiting", InstantRecord.write_status("Note", note.id).state
    end
  end

  def test_a_write_the_model_makes_then_is_listed_for_the_pages
    told = nil
    InstantRecord::Client.notifier = Class.new { define_method(:records_changed) { told = InstantRecord::Client.changes_notice } }.new
    model = syncable_model("Note") { on_returned_write { |_status| create!(id: "draft", title: "Draft") } }
    InstantRecord.sync(model)
    in_browser do
      note = model.create!(title: "Refused")
      refuse(note, "No")
      InstantRecord::Client.notify_changed
    end
    assert_includes told, '"id":"draft"'
  end

  def test_an_accepted_write_tells_the_model_nothing
    in_browser { settled_note }
    assert_empty @heard
  end

  def test_an_error_in_the_callback_does_not_stop_the_sync_and_a_write_in_it_is_queued
    model = syncable_model("Note") do
      on_returned_write do |status|
        create!(title: "Draft: #{status.wrote["title"]}")
        raise "boom"
      end
    end
    InstantRecord.sync(model)
    in_browser do
      note = model.create!(title: "Refused")
      _out, err = capture_io { refuse(note, "No") }
      assert_includes err, "on_returned_write of Note failed: boom"
      assert_equal "Draft: Refused", InstantRecord::OutboxMutation.sole.changes_payload["title"]

      kept = settled_note(model)
      kept.update_columns(title: "Unsent", sync_state: "pending")
      capture_io do
        InstantRecord::Client.apply_change("type" => "Note", "id" => kept.id, "operation" => "update", "version" => 9,
          "attributes" => row(kept, title: "Theirs", at: Time.now.utc + 60))
      end
      assert_equal 2, InstantRecord::OutboxMutation.count, "also when told amid the server's changes"
      refute InstantRecord::Client.applying_remote?
    end
  end

  # -- Actions.

  def test_an_action_reports_on_the_records_it_touched_and_can_be_sent_again
    model = @model
    @model.define_singleton_method(:rename_note) { |args| model.find(args["id"]).update!(title: args["title"]) }
    @model.sync_action :rename_note
    in_browser do
      note = settled_note
      InstantRecord.mutate("Note.rename_note", { "id" => note.id, "title" => "Renamed" })
      status = note.reload.write_status
      assert_equal ["waiting", "mutator", "Renamed"], [status.state, status.operation, status.wrote["title"]]
      assert_empty status.actions, "its arguments are not columns"

      apply(nil, "status" => "rejected", "reason" => "Not now")
      status = note.reload.write_status
      assert_equal ["returned", "Not now", "Renamed", "First"], [status.state, status.reason, status.wrote["title"], note.title]
      assert_equal [note.id], @heard.map(&:record_id)

      assert status.amend!("title" => "Renamed again").waiting?
      assert_equal "Renamed again", note.reload.title
      apply(nil, "status" => "applied", "records" => [])
      assert note.write_status.settled?
    end
  end

  def test_an_action_counts_once_on_each_row_it_touched
    touched = %w[a a b].map { |id| { "type" => "Note", "id" => id, "op" => "update" } } << { "type" => "Other", "id" => "c", "op" => "update" }
    payload = { "mutator" => "m", "args" => {}, "touched" => touched }
    in_browser do
      InstantRecord::OutboxMutation.create!(record_type: "instant_record/mutator", record_id: "m", operation: "mutator", base_version: 0, changes_payload: payload)
      [payload, {}].each do |changes|
        InstantRecord::SyncNotice.record!(kind: "rejected", record_type: "instant_record/mutator", record_id: "m", operation: "mutator",
          reason: "No", attempted_changes: changes, mutation_id: InstantRecord::OutboxMutation.next_monotonic_id)
      end
      statuses = InstantRecord.write_statuses(%w[a b c].map { |id| @model.new(id: id) })
      assert_equal [[1, 1], [1, 1], [0, 0]], statuses.values.map { |status| [status.queued, status.returned] }
    end
  end

  def test_an_action_s_notice_goes_when_a_row_it_touched_belongs_to_someone_else_now
    secret = syncable_model("Secret")
    InstantRecord.sync(@model, secret)
    @model.define_singleton_method(:reveal) { |args| secret.find(args["id"]).update!(title: args["title"]) }
    @model.sync_action :reveal
    in_browser do
      row = settled_note(secret)
      2.times do
        InstantRecord.mutate("Note.reveal", { "id" => row.id, "title" => "Private" })
        apply(nil, "status" => "rejected", "reason" => "No")
      end
      InstantRecord.mutate("Note.reveal", { "id" => row.id, "title" => "Private" })
      fail_on_server(InstantRecord::OutboxMutation.sole)
      assert_equal 3, InstantRecord.write_status("Secret", row.id).returned

      InstantRecord::Client.reset("types" => ["Secret"])
      assert_equal "none", InstantRecord.write_status("Secret", row.id).state
      assert_equal 0, InstantRecord::SyncNotice.count
      assert_empty InstantRecord::Client.quarantined_mutations
    end
  end

  def test_an_unconfirmed_action_sent_again_as_it_was_keeps_its_id_and_a_changed_one_does_not
    model = @model
    @model.define_singleton_method(:rename_note) { |args| model.find(args["id"]).update!(title: args["title"]) }
    @model.sync_action :rename_note
    in_browser do
      note = settled_note
      again = lambda do |changes|
        InstantRecord.mutate("Note.rename_note", { "id" => note.id, "title" => "Renamed" })
        sent = InstantRecord::OutboxMutation.sole
        fail_on_server(sent)
        status = note.reload.write_status
        assert_equal "The server did not confirm it.", status.label
        changes.empty? ? status.retry! : status.amend!(changes)
        now = InstantRecord::OutboxMutation.sole
        now.destroy!
        [sent.id, now.id]
      end
      assert_equal(*again.call({}))
      refute_equal(*again.call({ "title" => "Other" }))
    end
  end

  # -- Beside a newer change.

  def test_a_retry_leaves_a_newer_queued_edit_as_it_is
    model = syncable_model("Note") { on_returned_write { |status| status.retry! } }
    InstantRecord.sync(model)
    in_browser do
      note = settled_note(model)
      note.update!(title: "Old", owner: "me")
      note.update!(title: "New")
      apply(note, "status" => "rejected", "reason" => "No", "server_attributes" => row(note, title: "First").merge("owner" => nil), "version" => 1)
      assert_equal "New", model.find(note.id).title
      titles = InstantRecord::OutboxMutation.ordered.map { |mutation| mutation.changes_payload["title"] }
      assert_equal ["New", nil], titles
      assert_equal "me", InstantRecord::OutboxMutation.ordered.last.changes_payload["owner"]
      assert_equal 0, InstantRecord::SyncNotice.active.count
    end
  end

  def test_a_failed_edit_of_a_record_that_is_gone_makes_no_half_of_it
    in_browser do
      note = settled_note
      note.update!(title: "Edit")
      fail_on_server(note)
      InstantRecord::Client.apply_change("type" => "Note", "id" => note.id, "operation" => "destroy")
      assert_raises(ArgumentError) { InstantRecord.write_status("Note", note.id).retry! }
      refute @model.exists?(id: note.id)
      assert_equal "returned", InstantRecord.write_status("Note", note.id).state, "and it is still there to read"
    end
  end

  def test_no_amend_is_offered_where_there_is_no_row_to_change
    in_browser do
      note = @model.create!(title: "First")
      note.update!(title: "Second")
      mutation = InstantRecord::OutboxMutation.ordered.first
      was = InstantRecord.config.max_server_error_retries
      InstantRecord.config.max_server_error_retries = 1
      InstantRecord::Client.apply_prepared_sync(push: { status: 500, body: "", mutation_ids: [mutation.id] })
      InstantRecord.config.max_server_error_retries = was
      status = InstantRecord.write_status("Note", note.id)
      assert_equal ["waiting", 1, []], [status.state, status.returned, status.actions]
    end
  end

  def test_a_held_edit_amended_keeps_its_other_dates_and_decimals
    ActiveRecord::Schema.define { create_table(:priced, id: :string, force: true) { |t| t.string :title; t.date :due; t.decimal :price, precision: 8, scale: 2; t.boolean :done; t.integer :server_version, null: false, default: 0; t.string :sync_state, null: false, default: "synced"; t.timestamps } }
    model = syncable_model("Priced") { self.table_name = "priced" }
    InstantRecord.sync(model)
    in_browser do
      row = model.create!(title: "First")
      accept(row)
      row.reload
      row.hold_for = 60
      row.update!(title: "Edit", due: Date.new(2026, 1, 1), price: BigDecimal("1.5"), done: true)
      model.find(row.id).write_status.amend!("title" => "Edited")
      payload = InstantRecord::OutboxMutation.sole.changes_payload
      assert_equal ["Edited", "2026-01-01", "1.5", true], payload.values_at("title", "due", "price", "done")
    end
  ensure
    ActiveRecord::Base.connection.drop_table(:priced, if_exists: true)
  end

  # -- For the bridges.

  def test_an_action_is_on_the_write_that_was_shown_and_on_no_later_one
    in_browser do
      note = settled_note
      note.update!(title: "Refused")
      refuse_first(note, "No")
      shown = note.reload.write_status.mutation_id
      note.hold_for = 60
      note.update!(title: "Held")
      ask = ->(id) { InstantRecord::WriteStatus.answer("action" => "write_let_go", "type" => "Note", "id" => note.id, "mutation_id" => id) }
      assert_match(/has changed/, assert_raises(ArgumentError) { ask.call(shown) }.message)
      assert_equal "Held", @model.find(note.id).title
      assert ask.call(note.write_status.mutation_id)["ok"]
    end
  end

  def test_the_bridge_reads_many_and_settles_one
    in_browser do
      note = @model.create!(title: "Refused")
      refuse(note, "No")
      read = JSON.parse(JSON.generate(InstantRecord::WriteStatus.answer("action" => "write_statuses", "type" => "Note", "ids" => [note.id, "other"])))
      assert_equal %w[returned none], read["statuses"].map { |one| one["state"] }
      assert_equal "Refused", read["statuses"].first["wrote"]["title"]

      done = InstantRecord::WriteStatus.answer("action" => "write_amend", "type" => "Note", "id" => note.id, "overrides" => { "title" => "Fine" })
      assert_equal ["waiting", []], [done["statuses"].sole["state"], done["notices"]]
      assert_raises(ArgumentError) { InstantRecord::WriteStatus.answer("action" => "write_delete", "type" => "Note", "id" => note.id) }
    end
  end

  def test_a_form_s_untouched_fields_are_not_changes
    in_browser do
      note = @model.create!(title: "Mine", state: nil, owner: "me")
      InstantRecord::WriteStatus.answer("action" => "write_amend", "type" => "Note", "id" => note.id,
        "overrides" => { "title" => "Mine, shorter", "state" => "", "owner" => "me" })
      sent = InstantRecord::OutboxMutation.ordered.last.changes_payload
      assert_equal "Mine, shorter", sent["title"]
      refute sent.key?("state")
      assert_nil note.reload.state
    end
  end

  def test_facts_are_strings
    in_browser do
      note = @model.create!(title: "Mine")
      facts = note.write_status.facts
      assert facts.all? { |name, value| name.is_a?(String) && value.is_a?(String) }, facts.inspect
      assert_equal ["waiting", "Note", note.id, "amend", "Mine"], facts.values_at("state", "type", "id", "actions", "wrote:title")
    end
  end

  # -- What an acknowledgement costs, and a death inside one.

  def test_an_acknowledgement_reads_what_is_kept_for_it_once
    in_browser do
      notes = Array.new(2) { |i| @model.create!(title: "Note #{i}") }
      ids = InstantRecord::OutboxMutation.ordered.map(&:id)
      results = ids.map { |id| { "mutation_id" => id, "status" => "applied", "version" => 1 } }
      assert_operator queries("instant_record_sync_metadata") { InstantRecord::Client.apply_results(results) }, :<=, 6
      assert_equal %w[settled settled], notes.map { |note| note.write_status.state }
      %w[hlc_mut: confirmed_row: outbox_5xx:].each do |prefix|
        assert_empty InstantRecord::SyncMetadata.where("key LIKE ?", "#{prefix}%").pluck(:key)
      end
    end
  end

  def test_the_first_of_two_edits_acknowledged_leaves_the_clock_of_the_second_alone
    in_browser do
      note = settled_note
      note.update!(title: "Two")
      note.update!(title: "Three")
      second = InstantRecord::OutboxMutation.ordered.last
      clock = second.hlc
      assert InstantRecord::HLC.valid?(clock)
      accept(note)
      assert_equal({ "hlc_mut:#{second.id}" => clock },
        InstantRecord::SyncMetadata.where("key LIKE ?", "hlc_mut:%").pluck(:key, :value).to_h)
    end
  end

  def test_an_acknowledgement_takes_the_retry_count_along
    in_browser do
      note = @model.create!(title: "Mine")
      key = "outbox_5xx:#{InstantRecord::OutboxMutation.sole.id}"
      InstantRecord::SyncMetadata.set(key, 2)
      accept(note)
      assert_nil InstantRecord::SyncMetadata.get(key)
    end
  end

  def test_an_acknowledgement_takes_the_retry_count_of_an_action_along
    model = @model
    @model.define_singleton_method(:rename_note) { |args| model.find(args["id"]).update!(title: args["title"]) }
    @model.sync_action :rename_note
    in_browser do
      note = settled_note
      InstantRecord.mutate("Note.rename_note", { "id" => note.id, "title" => "Renamed" })
      mutation = InstantRecord::OutboxMutation.sole
      assert mutation.mutator?
      key = "outbox_5xx:#{mutation.id}"
      InstantRecord::SyncMetadata.set(key, 2)
      apply(nil, "status" => "applied", "records" => [])
      assert_nil InstantRecord::SyncMetadata.get(key)
    end
  end

  def test_the_mark_moves_when_a_settled_record_is_written_again
    in_browser do
      note = settled_note
      InstantRecord::SyncMetadata.set(InstantRecord::WriteStatus.settled_key("Note", note.id), (Time.now.utc - 3600).iso8601(6))
      note.update!(title: "Second")
      accept(note)
      assert_in_delta Time.now.to_f, note.write_status.at.to_f, 60
      assert_equal 1, marks
    end
  end

  def test_a_row_clock_newer_than_the_writes_stays_where_no_snapshot_is_left
    in_browser do
      key = InstantRecord::Client::Rebaser.snapshot_key("Note", (note = settled_note).id)
      [-> { InstantRecord::SyncMetadata.delete(key) }, -> { InstantRecord::SyncMetadata.set(key, "null") }].each_with_index do |lose, i|
        note.update!(title: "Mine #{i}")
        newer = InstantRecord::HLC.from_time(Time.now.utc + 2 + i, node: InstantRecord::HLC::SERVER_NODE)
        InstantRecord::HLC.set_row_hlc("Note", note.id, newer, force: true)
        lose.call
        apply(note, "status" => "applied", "version" => 2, "hlc" => InstantRecord::OutboxMutation.sole.hlc)
        assert_equal newer, InstantRecord::HLC.row_hlc("Note", note.id)
        note.reload
      end
    end
  end

  def test_an_acknowledgement_that_dies_leaves_those_before_it_and_itself_whole
    in_browser do
      notes = Array.new(3) { |i| @model.create!(title: "Note #{i}") }
      ids = InstantRecord::OutboxMutation.ordered.map(&:id)
      results = ids.map { |id| { "mutation_id" => id, "status" => "applied", "version" => 1 } }
      clocks = ids.map { |id| InstantRecord::HLC.mutation_hlc(id) }
      rebaser = InstantRecord::Client::Rebaser.singleton_class
      calls = 0
      real = InstantRecord::Client::Rebaser.method(:pending_for)
      rebaser.define_method(:pending_for) { |type, id| (calls += 1) == 2 ? raise("died") : real.call(type, id) }
      begin
        assert_raises(RuntimeError) { InstantRecord::Client.apply_results(results) }
      ensure
        rebaser.define_method(:pending_for, real.unbind)
      end
      assert_equal ids.drop(1), InstantRecord::OutboxMutation.ordered.map(&:id)
      assert_equal [nil, *clocks.drop(1)], ids.map { |id| InstantRecord::HLC.mutation_hlc(id) }
      assert_equal %w[settled waiting waiting], notes.map { |note| note.write_status.state }
      InstantRecord::Client.apply_results(results)
      assert_equal %w[settled] * 3, notes.map { |note| note.reload.write_status.state }
    end
  end

  private

  def settled_note(model = @model)
    note = model.create!(title: "First")
    accept(note)
    note.reload
  end

  def apply(note, result)
    scope = note ? InstantRecord::OutboxMutation.where(record_id: note.id) : InstantRecord::OutboxMutation
    InstantRecord::Client.apply_results([{ "mutation_id" => scope.ordered.first.id }.merge(result)])
  end

  def accept(note) = apply(note, "status" => "applied", "version" => 1)
  def refuse(note, reason) = apply(note, "status" => "rejected", "reason" => reason)

  def refuse_first(note, reason)
    apply(note, "status" => "rejected", "reason" => reason, "server_attributes" => row(note, title: "First"), "version" => 1)
  end

  def fail_on_server(note)
    mutation = note.is_a?(InstantRecord::OutboxMutation) ? note : InstantRecord::OutboxMutation.where(record_id: note.id).sole
    was = InstantRecord.config.max_server_error_retries
    InstantRecord.config.max_server_error_retries = 1
    InstantRecord::Client.apply_prepared_sync(push: { status: 500, body: "", mutation_ids: [mutation.id] })
  ensure
    InstantRecord.config.max_server_error_retries = was
  end

  def row(note, title: note.title, at: note.updated_at)
    { "id" => note.id, "title" => title, "state" => note.state, "created_at" => note.created_at.utc.iso8601(6), "updated_at" => at.utc.iso8601(6) }
  end

  def marks
    InstantRecord::SyncMetadata.all.count { |entry| entry.key.start_with?("settled:") }
  end

  def queries(on = "")
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] || !payload[:sql].include?(on) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end
end
