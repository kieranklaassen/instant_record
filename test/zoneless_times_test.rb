require "test_helper"

ActiveRecord::Schema.define do
  create_table :dated_items, id: :string, force: true do |t|
    t.string :title
    t.datetime :due_at
    t.integer :server_version, null: false, default: 0
    t.string :sync_state, null: false, default: "synced"
    t.timestamps
  end
end

# A compiled model's attributes hold a time as its column stores it: UTC, with no
# zone written. Such a time gets into snapshots and queued mutations, and the client
# reads it back on a machine in any zone. CRuby's own attributes always carry a zone,
# so these tests put the compiled form in by hand.
class ZonelessTimesTest < Minitest::Test
  ZONES = %w[UTC America/Los_Angeles Europe/Amsterdam Asia/Kolkata Pacific/Kiritimati].freeze

  # An ordinary time, then times written the way a local clock skips or repeats them
  # when Los Angeles and Amsterdam change theirs.
  TIMES = [
    Time.utc(2026, 7, 1, 12, 0, 0, 250_000),
    Time.utc(2026, 3, 8, 2, 30),
    Time.utc(2026, 11, 1, 1, 30),
    Time.utc(2026, 3, 29, 2, 30),
    Time.utc(2026, 10, 25, 2, 30)
  ].freeze

  class SilentNotifier
    def records_changed = nil
  end

  def setup
    @model = syncable_model("Note")
    InstantRecord.sync(@model)
    InstantRecord::Client.notifier = SilentNotifier.new
    ActiveRecord::Base.connection.execute("DELETE FROM dated_items")
    reset_instant_record_tables!
  end

  def teardown
    InstantRecord.sync
    InstantRecord::Client.notifier = nil
  end

  def test_a_row_with_a_pending_edit_takes_only_a_newer_server_change
    each_zone_and_time do |at, label, id|
      { "newer" => 1800, "older" => -1800 }.each do |age, seconds|
        { "no clock" => false, "a clock" => true }.each do |clocked, clock|
          row = "#{id}-#{age}-#{clock}"
          note = seed(row, at)
          in_browser { note.update!(state: "closed") }
          write_snapshot_without_zones(row)

          in_browser { InstantRecord::Client.apply_change(change(row, at + seconds, "server", 2, clock: clock)) }

          expected = age == "newer" ? "server" : "first"
          assert_equal [expected, "closed"], [note.reload.title, note.state], "#{label}: #{age} change with #{clocked}"
        end
      end
    end
  end

  def test_a_clean_row_takes_only_a_newer_server_change_whose_time_has_no_zone
    each_zone_and_time do |at, label, id|
      { "newer" => 1800, "older" => -1800 }.each do |age, seconds|
        row = "#{id}-#{age}"
        note = seed(row, at)
        event = change(row, at + seconds, "server", 2)
        event["attributes"]["updated_at"] = stored(at + seconds)

        in_browser { InstantRecord::Client.apply_change(event) }

        assert_equal (age == "newer" ? "server" : "first"), note.reload.title, "#{label}: #{age} change"
      end
    end
  end

  def test_an_acknowledged_edit_does_not_rewind_a_newer_confirmed_time
    each_zone_and_time do |at, label, id|
      note = seed(id, at)
      in_browser { note.update!(state: "closed") }
      mutation = InstantRecord::OutboxMutation.ordered.last
      changes = mutation.changes_payload.merge("updated_at" => stored(at + 60))
      snapshot = InstantRecord::Client::Rebaser.confirmed_snapshot("Note", id)
      advanced = advance(snapshot, mutation, changes)

      assert_equal stored(at + 60), advanced["attributes"]["updated_at"], "#{label}: a later edit moves the time"

      snapshot["attributes"]["updated_at"] = (at + 120).iso8601(6)
      advanced = advance(snapshot, mutation, changes)

      assert_equal (at + 120).iso8601(6), advanced["attributes"]["updated_at"], "#{label}: an earlier edit does not"
    end
  end

  def test_a_rejected_action_restores_the_time_the_row_had
    each_zone_and_time do |at, label, id|
      note = seed(id, at)
      before = InstantRecord.snapshot_attributes(note.attributes).merge("created_at" => stored(at), "updated_at" => stored(at))
      note.update_columns(title: "guess", updated_at: at + 60)
      mutation = InstantRecord::OutboxMutation.create!(
        record_type: "Note", record_id: id, operation: "mutator",
        changes_payload: { "mutator" => "Note.guess", "args" => {}, "touched" => [{ "type" => "Note", "id" => id, "op" => "update", "before" => before }] }
      )

      in_browser do
        InstantRecord::Client.apply_results([{ "mutation_id" => mutation.id, "status" => "rejected", "reason" => "no", "records" => [] }])
      end

      assert_equal ["first", at], [note.reload.title, note.updated_at.to_time.utc], label
    end
  end

  def test_a_branch_edit_is_stale_only_when_the_row_is_newer
    each_zone_and_time do |at, label, id|
      { "newer" => 1800, "older" => -1800 }.each do |age, seconds|
        row = "#{id}-#{age}"
        note = seed(row, at)
        replayed = in_browser do
          InstantRecord::Branch.replay_mutations([
            { "id" => "m-#{row}", "record_type" => "Note", "record_id" => row, "operation" => "update",
              "changes" => { "title" => "branch", "updated_at" => stored(at + seconds) } }
          ])
        end

        assert_equal (age == "newer" ? 1 : 0), replayed["applied"], "#{label}: #{age} edit"
        assert_equal (age == "newer" ? "branch" : "first"), note.reload.title, "#{label}: #{age} edit"
      end
    end
  end

  def test_a_replayed_branch_edit_keeps_the_time_it_was_made
    each_zone_and_time do |at, label, id|
      reset_instant_record_tables!
      in_browser do
        InstantRecord::Branch.replay_mutations([
          { "id" => "m-#{id}", "record_type" => "Note", "record_id" => id, "operation" => "create",
            "created_at" => stored(at), "changes" => { "title" => "branch" } }
        ])
      end

      assert_equal at, InstantRecord::OutboxMutation.find("m-#{id}").created_at.to_time.utc, label
    end
  end

  def test_a_time_that_names_its_zone_is_read_in_that_zone
    each_zone_and_time do |at, label, id|
      note = seed(id, at)
      event = change(id, at, "server", 2)
      event["attributes"]["updated_at"] = (at + 1800).getlocal("+05:30").iso8601(6)

      in_browser { InstantRecord::Client.apply_change(event) }
      assert_equal "server", note.reload.title, label

      event["attributes"].merge!("title" => "late", "updated_at" => (at + 900).getlocal("-08:00").iso8601(6))
      in_browser { InstantRecord::Client.apply_change(event) }
      assert_equal "server", note.reload.title, label
    end
  end

  def test_a_pending_edit_of_a_time_stands_unless_the_server_changed_that_time
    dated = syncable_model("Dated") { self.table_name = "dated_items" }
    InstantRecord.sync(dated)
    each_zone_and_time do |at, label, id|
      { "another column" => [at, at + 7200], "that time" => [at + 3600, at + 3600] }.each do |changed, (due, expected)|
        row = "#{id}-#{changed}"
        in_browser { InstantRecord::Client.apply_change(dated_change(row, Time.now.utc - 60, "first", 1, due: at)) }
        in_browser { dated.find(row).update!(due_at: at + 7200) }
        write_snapshot_without_zones(row, type: "Dated", columns: %w[due_at created_at updated_at])

        in_browser { InstantRecord::Client.apply_change(dated_change(row, Time.now.utc + 2, "server", 2, due: due)) }

        note = dated.find(row)
        assert_equal ["server", expected], [note.title, note.due_at.to_time.utc], "#{label}: the server changed #{changed}"
      end
    end
  end

  # A text column may hold what looks like a time: it is compared as written, unless one
  # text is the other's stored form.
  def test_a_pending_edit_of_a_text_column_gives_way_to_any_newer_text
    {
      "no such month" => ["2026-13-01 10:00:00", "2026-14-01 10:00:00"],
      "no such hour" => ["2026-01-01 25:00:00", "2026-01-01 26:00:00"],
      "no such month, one with a zone" => ["2026-13-01 10:00:00", "2026-14-01T10:00:00Z"],
      "no text before" => [nil, "2026-06-01 10:00:00"],
      "words and the same time" => ["June 1 2026 10:00:00", "2026-06-01T10:00:00Z"],
      "one time at two offsets" => ["2026-06-01T10:00:00+00:00", "2026-06-01T12:00:00+02:00"],
      "a day its month does not have" => ["2026-02-30 10:00:00", "2026-03-02 10:00:00"],
      "the end of a day" => ["2026-06-01 24:00:00", "2026-06-02 00:00:00"],
      "the sixtieth second" => ["2026-06-01 10:00:60", "2026-06-01 10:01:00"],
      "one time with and without a fraction" => ["2026-06-01 10:00:00", "2026-06-01 10:00:00.000"]
    }.each.with_index do |(label, (was, now)), index|
      row = "text-#{index}"
      in_browser { InstantRecord::Client.apply_change(change(row, Time.now.utc - 60, was, 1, clock: true)) }
      in_browser { @model.find(row).update!(title: "pending") }

      in_browser { InstantRecord::Client.apply_change(change(row, Time.now.utc + 2, now, 2, clock: true)) }

      assert_equal now, @model.find(row).title, label
    end
  end

  # A branch's approved edit, or one kept through a rebuild of the database, is queued
  # with no clock: the server orders it by its time.
  def test_the_server_takes_an_edit_with_no_clock_made_after_the_row_changed
    each_app_zone do |zone|
      id = "later-#{zone}"
      seed_on_server(id, minutes_ago: 30)

      result = push(id, 1, minutes_ago: 1)

      assert_equal [nil, "client"], [result[:skipped], @model.find(id).title], zone
    end
  end

  def test_the_server_drops_an_edit_with_no_clock_made_before_the_column_changed
    each_app_zone do |zone|
      id = "earlier-#{zone}"
      seed_on_server(id, minutes_ago: 60)
      push(id, 1, minutes_ago: 5, title: "other", clock: true)

      result = push(id, 1, minutes_ago: 30)

      assert_equal [true, "other"], [result[:skipped], @model.find(id).title], zone
    end
  end

  def test_the_server_keeps_the_time_an_edit_names_without_a_zone
    each_app_zone do |zone|
      id = "kept-#{zone}"
      seed_on_server(id, minutes_ago: 30)
      at = Time.now.utc.round(6) - 60

      push(id, 1, at: at)

      assert_equal at, @model.find(id).updated_at.to_time.utc, zone
    end
  end

  # Any other form of updated_at is ordered and stored as one and the same time.
  def test_the_server_orders_and_stores_a_date_alone_as_utc
    day = Time.now.utc.to_date - 1
    midnight = Time.utc(day.year, day.month, day.day)
    each_app_zone do |zone|
      { "before" => [midnight - 3600, "client"], "after" => [midnight + 3600, "first"] }.each do |label, (changed_at, title)|
        id = "date-#{label}-#{zone}"
        seed_on_server(id, minutes_ago: (Time.now.utc - changed_at) / 60)

        push(id, 1, at: midnight, text: day.iso8601)

        note = @model.find(id)
        assert_equal title, note.title, "#{zone}: the row changed #{label}"
        assert_equal midnight, note.updated_at.to_time.utc, zone if label == "before"
      end
    end
  end

  private

  def each_zone_and_time
    zone_before = ENV["TZ"]
    ZONES.each do |zone|
      ENV["TZ"] = zone
      TIMES.each_with_index { |at, index| yield at, "#{zone} at #{stored(at)}", "#{zone.tr("/", "-")}-#{index}" }
    end
  ensure
    ENV["TZ"] = zone_before
  end

  # Rails casts an assigned time in the app's zone.
  def each_app_zone
    zone_before = Time.zone
    @model.time_zone_aware_attributes = true
    @model.reset_column_information
    ZONES.each do |zone|
      Time.zone = zone
      on_server { yield zone }
    end
  ensure
    Time.zone = zone_before
  end

  def seed_on_server(id, minutes_ago:)
    at = Time.now.utc - minutes_ago * 60
    InstantRecord::MutationApplier.apply(
      mutation_id: "create-#{id}", record_type: "Note", record_id: id, operation: "create",
      changes: { "title" => "first", "updated_at" => at.iso8601(6) }, hlc: InstantRecord::HLC.from_time(at, node: "seed")
    )
  end

  def push(id, base_version, minutes_ago: nil, at: Time.now.utc - minutes_ago * 60, title: "client", clock: false, text: stored(at))
    mutation = {
      mutation_id: "#{title}-#{id}", record_type: "Note", record_id: id, operation: "update", base_version: base_version,
      changes: { "title" => title, "updated_at" => text }
    }
    mutation[:hlc] = InstantRecord::HLC.from_time(at, node: "other") if clock
    InstantRecord::MutationApplier.apply(mutation)
  end

  # The text a datetime(6) column holds.
  def stored(time) = time.strftime("%Y-%m-%d %H:%M:%S.%6N")

  def change(id, at, title, version, clock: false)
    event = {
      "type" => "Note", "id" => id, "operation" => version == 1 ? "create" : "update", "version" => version,
      "attributes" => {
        "id" => id, "title" => title, "state" => "open", "owner" => "alice",
        "created_at" => at.iso8601(6), "updated_at" => at.iso8601(6)
      }
    }
    event["hlc"] = InstantRecord::HLC.from_time(at, node: InstantRecord::HLC::SERVER_NODE) if clock
    event
  end

  # A row the server sent with no clock.
  def seed(id, at)
    in_browser { InstantRecord::Client.apply_change(change(id, at, "first", 1)) }
    @model.find(id)
  end

  def dated_change(id, at, title, version, due:)
    event = change(id, at, title, version, clock: true).merge("type" => "Dated")
    event["attributes"] = event["attributes"].except("state", "owner").merge("due_at" => due.iso8601(6))
    event
  end

  def write_snapshot_without_zones(id, type: "Note", columns: %w[created_at updated_at])
    rebaser = InstantRecord::Client::Rebaser
    snapshot = rebaser.confirmed_snapshot(type, id)
    %w[attributes initial_attributes].each do |part|
      columns.each { |column| snapshot[part][column] = stored(Time.parse(snapshot[part][column]).utc) }
    end
    rebaser.send(:write_confirmed_snapshot, type, id, snapshot)
  end

  def advance(snapshot, mutation, changes)
    mutation.changes_payload = changes
    InstantRecord::Client::Rebaser.send(:advance_confirmed_snapshot, snapshot, mutation, 2, @model)
  end
end
