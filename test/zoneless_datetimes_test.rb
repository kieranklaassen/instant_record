require "test_helper"

ActiveRecord::Schema.define do
  create_table :zoneless_events, id: :string, force: true do |t|
    t.string :title
    t.datetime :due_at
    t.datetime :rounded_at, precision: 3
    t.column :starts_at, ActiveRecord::Base.connection.adapter_name.match?(/postgres/i) ? :timestamptz : :timestamp
    t.datetime :own_at
    t.datetime :tidied_at
    t.date :due_on
    t.time :opens
    t.string :label
    t.text :secret
    t.text :packed
    t.text :typed_at
    t.integer :server_version, null: false, default: 0
    t.string :sync_state, null: false, default: "synced"
    t.timestamps
  end
end

# A compiled client posts a datetime column as it stores it: UTC, with no zone. Rails
# reads an assigned time that names no zone in the app's own.
class ZonelessDatetimesTest < Minitest::Test
  ZONES = %w[Europe/Amsterdam America/Los_Angeles UTC].freeze

  # In winter and summer, and times that a local clock skips or repeats.
  TIMES = [
    Time.utc(2026, 11, 29, 12, 3, 47, 198_452),
    Time.utc(2026, 7, 1, 12),
    Time.utc(2026, 3, 8, 2, 30),
    Time.utc(2026, 11, 1, 1, 30),
    Time.utc(2026, 3, 29, 2, 30),
    Time.utc(2026, 10, 25, 2, 30)
  ].freeze

  # Reads a time of its own accord, as an app that worked around this may.
  class OwnTime < ActiveRecord::Type::DateTime
    attr_reader :given

    def cast(value)
      (@given ||= []) << value
      super
    end
  end

  class Reversed
    def encrypt(text, **) = text.reverse
    def decrypt(text, **) = text.reverse
    def encrypted?(_text) = true
    def binary? = false
  end

  def setup
    @zone_before = Time.zone
    @seq = 0
    reset_instant_record_tables!
    @model = event_model
    InstantRecord.sync(@model)
  end

  def teardown
    Time.zone = @zone_before
    InstantRecord.sync
    InstantRecord.clear_outbox_upcasters!
    InstantRecord::SyncActions.reset_registry!
    InstantRecord::Client.notifier = nil
    ActiveRecord::Base.connection.execute("DELETE FROM zoneless_events")
  end

  def test_a_create_stores_and_streams_the_times_it_named
    each_zone do |zone|
      TIMES.each do |at|
        id = next_id
        result = push(id, "create", { "title" => "new", "due_at" => stored(at), "starts_at" => stored(at),
          "created_at" => stored(at), "updated_at" => stored(at) })

        assert_equal "applied", result[:status], zone
        assert_times id, { "due_at" => at, "starts_at" => at, "created_at" => at, "updated_at" => at }, "#{zone} #{at}"
      end
    end
  end

  def test_an_update_stores_and_streams_the_times_it_named
    each_zone do |zone|
      TIMES.each do |at|
        id = seed
        push(id, "update", { "due_at" => stored(at), "starts_at" => stored(at), "created_at" => stored(at) }, base_version: 1)

        assert_times id, { "due_at" => at, "starts_at" => at, "created_at" => at }, "#{zone} #{at}"
      end
    end
  end

  def test_a_client_of_the_change_has_the_time_that_was_sent
    InstantRecord::Client.notifier = Class.new { def records_changed = nil }.new
    each_zone do |zone|
      TIMES.each do |at|
        id = seed
        push(id, "update", { "due_at" => stored(at) }, base_version: 1)
        event = last_change(id).then do |change|
          { "type" => "Event", "id" => id, "operation" => "update", "version" => change.version, "attributes" => change.attributes_payload }
        end

        @model.where(id: id).delete_all
        in_browser { InstantRecord::Client.apply_change(event) }

        assert_equal at, @model.find(id).due_at.to_time.utc, "#{zone} #{at}"
      end
    end
  end

  def test_a_merge_takes_the_time_that_was_sent
    each_zone do |zone|
      { "disjoint" => "title", "same column" => "due_at" }.each do |conflict, column|
        TIMES.each do |at|
          id = seed
          push(id, "update", { column => column == "title" ? "other" : stored(at - 60) }, base_version: 1, node: "clientaa", at: now - 30)
          result = push(id, "update", { "due_at" => stored(at) }, base_version: 1, node: "clientbb")

          assert result[:merged], "#{zone} #{conflict}"
          assert_equal at, Time.parse(result[:server_attributes]["due_at"]).utc, "#{zone} #{conflict}"
          assert_times id, { "due_at" => at }, "#{zone} #{conflict} #{at}"
        end
      end
    end
  end

  # A union of two times is no time of its own: the server's stays, as with a zone.
  def test_a_union_takes_a_time_nobody_else_changed
    @model.sync_merge(:due_at, :union)
    each_zone do |zone|
      at = Time.utc(2026, 11, 29, 12)
      { "title" => at, "due_at" => at - 3600 }.each do |column, expected|
        [stored(at), at.iso8601(6)].each do |text|
          id = seed
          push(id, "update", { column => column == "title" ? "other" : (at - 3600).iso8601 }, base_version: 1, node: "clientaa", at: now - 30)
          push(id, "update", { "due_at" => text }, base_version: 1, node: "clientbb")

          assert_times id, { "due_at" => expected }, "#{zone} #{column} #{text}"
        end
      end
    end
  end

  def test_an_update_of_a_time_to_itself_is_no_change
    each_zone do |zone|
      at = TIMES.first
      id = next_id
      push(id, "create", { "due_at" => stored(at) })
      push(id, "update", { "due_at" => stored(at), "title" => "renamed" }, base_version: 1)

      assert_times id, { "due_at" => at }, zone
    end
  end

  def test_a_retry_answers_the_same_and_writes_nothing
    each_zone do |zone|
      id = seed
      mutation = mutation(id, "update", { "due_at" => stored(TIMES.first) }, base_version: 1)
      first = apply(mutation)
      logged = InstantRecord::Change.count

      assert_equal first, apply(mutation), zone
      assert_equal logged, InstantRecord::Change.count, zone
      assert_times id, { "due_at" => TIMES.first }, zone
    end
  end

  def test_a_value_means_utc_under_the_name_an_upcaster_gives_it
    InstantRecord.upcast_outbox("Event") { |changes| changes.transform_keys { |name| name == "deadline" ? "due_at" : name } }
    each_zone do |zone|
      id = seed
      push(id, "update", { "deadline" => stored(TIMES.first) }, base_version: 1)

      assert_times id, { "due_at" => TIMES.first }, zone
    end
  end

  def test_every_form_without_a_zone_means_utc
    each_zone do |zone|
      ["2026-11-29 12:03:47", "2026-11-29T12:03:47", "2026-11-29 12:03:47.000", "2026-11-29T12:03:47.000000000"].each do |text|
        assert_equal Time.utc(2026, 11, 29, 12, 3, 47), written(text), "#{zone} #{text}"
      end
      assert_equal Time.utc(2026, 11, 29, 12, 3), written("2026-11-29T12:03"), zone
      # Rails counts on from a day the month does not have.
      assert_equal Time.utc(2026, 3, 2, 12), written("2026-02-30 12:00:00"), zone
    end
  end

  def test_other_values_of_a_time_column_are_read_as_before
    each_zone do |zone|
      ["2026-11-29T12:00:00Z", "2026-11-29T12:00:00.198452+02:00", "2026-11-29 12:00:00 -0500", "2026-11-29 12:00:00 UTC",
        "2026-11-29 12:00:00 EST", "2026-11-29", "12:00", "tomorrow", "29 Nov 2026 12:00", "", " ", nil, 1_800_000_000, 12.5,
        true, "2026-13-45 99:99:99", "2026-11-29 25:00:00", "2026-11-29 12:61", "0000-00-00 00:00:00",
        "x2026-11-29 12:00:00", "2026-11-29 12:00:00\n"].each { |value| assert_same_reading value, zone }
    end
  end

  def test_an_app_in_utc_reads_every_text_as_before
    Time.zone = "UTC"
    (TIMES.map { |at| stored(at) } + ["2026-11-29T12:03", "2026-02-30 12:00:00", "2026-13-45 99:99:99", "2026-11-29 24:00:00",
      "2026-11-29 23:59:60", "2026-11-29 12:00:00.1234567891", "0000-00-00 00:00:00"]).each do |text|
      [true, false].each do |aware|
        @model = event_model(aware: aware)
        InstantRecord.sync(@model)
        assert_same_reading text, "aware: #{aware}"
      end
    end
  end

  def test_other_columns_hold_what_they_were_sent
    text = "2026-11-29 12:03:47.198452"
    each_zone do |zone|
      id = seed
      changes = { "due_on" => text, "opens" => "12:03:47", "label" => text, "title" => text }
      before = @model.new(changes)
      push(id, "update", changes, base_version: 1)

      row = @model.find(id)
      changes.each_key { |name| assert_same_value before[name], row[name], "#{zone} #{name}" }
      assert_equal text, row.label, zone
    end
  end

  def test_a_time_for_a_column_the_server_does_not_have_is_rejected
    result = push(seed, "update", { "gone_at" => stored(TIMES.first) }, base_version: 1)

    assert_equal "rejected", result[:status]
  end

  def test_a_time_of_day_sent_as_a_full_time_is_read_as_before
    each_zone do |zone|
      text = "2000-01-01 12:03:47"
      id = seed
      push(id, "update", { "opens" => text }, base_version: 1)

      assert_same_value @model.new(opens: text).opens, @model.find(id).opens, zone
    end
  end

  def test_an_attribute_with_a_type_of_its_own_gets_the_text_as_sent
    text = "2026-11-29 12:03:47"
    each_zone do |zone|
      own = OwnTime.new(precision: 6)
      @model = event_model do
        self.skip_time_zone_conversion_for_attributes = [:own_at]
        attribute :own_at, own
        attribute :typed_at, :datetime
        serialize :packed, coder: JSON
        encrypts :secret, encryptor: Reversed.new, key_provider: Object.new
      end
      InstantRecord.sync(@model)
      id = seed
      changes = { "own_at" => text, "typed_at" => text, "packed" => text, "secret" => text }
      before = @model.new(changes)
      push(id, "update", changes, base_version: 1)

      row = @model.find(id)
      changes.each_key { |name| assert_same_value before[name], row[name], "#{zone} #{name}" }
      assert_equal [text, text], [row.packed, row.secret], zone
      # As text, which a Time equals when it is the same time.
      assert_includes own.given.grep(String), text, zone
      refute_includes own.given.grep(String), "#{text}Z", zone
    end
  end

  def test_a_serialized_datetime_column_gets_the_text_as_sent
    text = "2026-11-29 12:03:47"
    each_zone do |zone|
      coder = Class.new do
        attr_reader :given

        def dump(value) = value.tap { (@given ||= []) << value }
        def load(value) = value
      end.new
      @model = event_model { serialize :own_at, coder: coder }
      InstantRecord.sync(@model)
      push(seed, "update", { "own_at" => text }, base_version: 1)

      assert_equal [text], coder.given.grep(String).uniq, zone
    end
  end

  def test_a_declared_or_normalized_datetime_column_means_utc
    each_zone do |zone|
      @model = event_model do
        attribute :due_at, :datetime, precision: 6
        normalizes :tidied_at, with: ->(time) { time.change(usec: 0) }
      end
      InstantRecord.sync(@model)
      id = seed
      at = TIMES.first
      push(id, "update", { "due_at" => stored(at), "tidied_at" => stored(at), "rounded_at" => stored(at) }, base_version: 1)

      assert_times id, { "due_at" => at, "tidied_at" => at.floor, "rounded_at" => at.floor(3) }, zone
    end
  end

  def test_a_time_sent_under_an_alias_means_utc
    (ZONES + ["Asia/Kolkata"]).each do |zone|
      Time.zone = zone
      @model = event_model do
        alias_attribute :deadline, :due_at
        alias_attribute :heading, :title
      end
      InstantRecord.sync(@model)
      TIMES.each do |at|
        ["due_at", "deadline"].each do |name|
          created = next_id
          push(created, "create", { name => stored(at) })
          assert_times created, { "due_at" => at }, "#{zone} #{at}: created as #{name}"

          updated = seed
          push(updated, "update", { name => stored(at) }, base_version: 1)
          assert_times updated, { "due_at" => at }, "#{zone} #{at}: updated as #{name}"
        end
      end

      id = seed
      push(id, "update", { "heading" => stored(TIMES.first) }, base_version: 1)
      assert_equal stored(TIMES.first), @model.find(id).title, zone
      result = push(seed, "update", { "gone_at" => stored(TIMES.first) }, base_version: 1)
      assert_equal "rejected", result[:status], zone
    end
  end

  # A name that is no column and no alias, but has a setter, gets the text as sent.
  def test_a_setter_that_is_no_attribute_gets_the_text_as_sent
    each_zone do |zone|
      @model = event_model do
        alias_attribute :deadline, :due_at
        define_method(:note_at=) { |text| self.label = text }
      end
      InstantRecord.sync(@model)
      id = seed
      push(id, "update", { "note_at" => stored(TIMES.first) }, base_version: 1)

      assert_equal stored(TIMES.first), @model.find(id).label, zone
    end
  end

  # An action's arguments are the app's own: none of them names a column.
  def test_an_actions_arguments_are_passed_as_sent
    seen = []
    @model.sync_action(:reschedule) { |args| seen << args }
    each_zone do |zone|
      args = { "due_at" => stored(TIMES.first), "at" => { "due_at" => stored(TIMES.first) } }
      result = apply(mutator: "Event.reschedule", args: args, mutation_id: next_id)

      assert_equal ["applied", args], [result[:status], seen.last], zone
    end
  end

  private

  # Rails makes every model's attributes aware of the zone.
  def event_model(aware: true, &body)
    syncable_model("Event") do
      self.table_name = "zoneless_events"
      self.time_zone_aware_attributes = aware
      self.inheritance_column = nil
      class_eval(&body) if body
    end
  end

  def each_zone
    ZONES.each do |zone|
      Time.zone = zone
      yield zone
    end
  end

  def next_id = "event-#{@seq += 1}"
  def now = Time.now.utc

  # The text a datetime(6) column holds.
  def stored(time) = time.strftime("%Y-%m-%d %H:%M:%S.%6N")

  def seed
    next_id.tap { |id| push(id, "create", { "title" => "first" }, at: now - 60) }
  end

  def push(id, operation, changes, **options)
    apply(mutation(id, operation, changes, **options))
  end

  def mutation(id, operation, changes, base_version: nil, node: "clientaa", at: now)
    {
      mutation_id: "#{operation}-#{next_id}", record_type: "Event", record_id: id, operation: operation,
      base_version: base_version, hlc: InstantRecord::HLC.from_time(at, node: node), changes: changes
    }
  end

  def apply(mutation) = on_server { InstantRecord::MutationApplier.apply(mutation) }

  def last_change(id) = InstantRecord::Change.where(record_id: id).order(:id).last

  def assert_times(id, times, message)
    row = @model.find(id)
    logged = last_change(id).attributes_payload
    times.each do |name, at|
      assert_equal at, row[name].to_time.utc, "#{message}: #{name} in the row"
      assert_equal at, Time.parse(logged[name]).utc, "#{message}: #{name} in the log"
    end
  end

  def written(value)
    id = seed
    push(id, "update", { "due_at" => value }, base_version: 1)
    @model.find(id).due_at&.to_time&.utc
  end

  # The row holds what the model makes of the value itself.
  def assert_same_reading(value, message)
    expected = begin
      id = next_id
      @model.new(id: id, due_at: value).save!
      @model.find(id).due_at&.to_time&.utc
    rescue => error
      error.class
    end
    actual = begin
      written(value)
    rescue => error
      error.class
    end
    assert_same_value expected, actual, "#{message}: #{value.inspect}"
  end

  def assert_same_value(expected, actual, message)
    expected.nil? ? assert_nil(actual, message) : assert_equal(expected, actual, message)
  end
end
