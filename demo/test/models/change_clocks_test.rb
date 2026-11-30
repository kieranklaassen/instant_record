require "test_helper"

# A logged change's two clocks are stored in one statement on PostgreSQL, which
# this suite runs on and the gem's own does not.
class ChangeClocksTest < ActiveSupport::TestCase
  Applier = InstantRecord::MutationApplier
  Meta = InstantRecord::SyncMetadata

  # The two calls the statement replaced.
  class TwoWrites < Applier
    private def upsert_clocks(*) = nil
  end

  # Not synced, so no other test meets their tables. Each child's rows load as it.
  class ClockInteger < ApplicationRecord; end
  class ClockIntegerChild < ClockInteger; end
  class ClockUuid < ApplicationRecord; end
  class ClockUuidChild < ClockUuid; end

  test "create and update store both clocks in one statement and take no savepoint for them" do
    create("one")
    statements = sql_of { update("one", "two") }
    logged = statements.index { |sql| sql.start_with?("INSERT INTO \"instant_record_changes\"") }
    server_clock = statements.index { |sql| sql.include?("instant_record_sync_metadata") && sql.start_with?("UPDATE", "INSERT") }

    assert_operator server_clock, :<, logged, "the server clock's row is taken before the change is logged"
    assert_match(/\AINSERT INTO "instant_record_sync_metadata".* ON CONFLICT/, statements[logged + 1])
    assert_match(/\ARELEASE SAVEPOINT/, statements[logged + 2])
    assert_equal 1, statements.count { |sql| sql.include?("ON CONFLICT") }
    assert_equal 1, sql_of { create("three") }.count { |sql| sql.include?("ON CONFLICT") }
  end

  test "the stored clocks are the ones two writes store" do
    [Applier, TwoWrites].each do |applier|
      id = applier.name
      given = [clock(1), clock(2), clock(3)]
      create(id, hlc: given[0], applier: applier)
      Meta.where(key: "hlc_rec:Note:#{id}").update_all(created_at: long_ago, updated_at: long_ago)
      update(id, "two", hlc: given[1], applier: applier)
      row = Meta.find("hlc_rec:Note:#{id}")

      assert_equal given.first(2), InstantRecord::Change.where(record_id: id).order(:id).map(&:hlc)
      assert_equal [given[1], long_ago], [row.value, row.created_at]
      assert_in_delta Time.now.to_f, row.updated_at.to_f, 5

      # An older clock is skipped, whichever way the stored one was written.
      assert update(id, "stale", hlc: given[0], base_version: nil, applier: applier)[:skipped]
      assert_equal given[1], InstantRecord::HLC.record_hlc("Note", id)
    end
  end

  test "a clock that is stored already changes no row" do
    create("same", hlc: clock(1))
    Meta.where(key: "hlc_rec:Note:same").update_all(updated_at: long_ago)
    update("same", "again", hlc: clock(1))

    assert_equal long_ago, Meta.find("hlc_rec:Note:same").updated_at
    assert_equal clock(1), InstantRecord::Change.where(record_id: "same").last.hlc
  end

  test "a missing clock of the mutation's is the server's" do
    create("ticked", hlc: "not a clock")

    assert InstantRecord::HLC.valid?(InstantRecord::HLC.record_hlc("Note", "ticked"))
    assert_nil Applier.new({}).send(:upsert_clocks, InstantRecord::Change.new(id: 1), Note.new(id: "x"), nil)
    assert_not Meta.exists?(key: ["hlc_chg:1", "hlc_rec:Note:x"])
  end

  test "integer and uuid ids, and a row that loads as a subclass, are keyed as two writes key them" do
    [[ClockIntegerChild, :bigint, 41], [ClockUuidChild, :uuid, SecureRandom.uuid]].each do |child, id_type, id|
      Meta.connection.create_table(child.table_name, id: id_type) { |t| t.string :type; t.timestamps }
      child.create!(id: id)
      record = child.superclass.find(id)
      key = "hlc_rec:#{child.name}:#{id}"

      change = InstantRecord::Change.create!(record_type: record.class.name, record_id: record.id, operation: "update")
      assert Applier.new({}).send(:upsert_clocks, change, record, clock(1))
      assert_equal clock(1), Meta.get(key)
      InstantRecord::HLC.set_record_hlc(record.class.name, record.id, clock(2))
      assert_equal clock(2), Meta.get(key)
      assert_equal [clock(1), clock(2)], [change.hlc, InstantRecord::HLC.record_hlc(change.record_type, change.record_id)]
    end
  end

  test "a failed clock write undoes its mutation alone, as two writes did" do
    Meta.connection.execute(<<~SQL)
      CREATE FUNCTION refuse_clock() RETURNS trigger AS $$ BEGIN RAISE EXCEPTION 'refused'; END $$ LANGUAGE plpgsql;
      CREATE TRIGGER refuse_clock BEFORE INSERT ON instant_record_sync_metadata
        FOR EACH ROW WHEN (NEW.key LIKE 'hlc_rec:Note:bad%') EXECUTE FUNCTION refuse_clock();
    SQL

    outcomes = [Applier, TwoWrites].map do |applier|
      ids = %w[before bad after].map { |name| "#{name}-#{applier.name}" }
      create(ids[0], applier: applier)
      before = [InstantRecord::Change.count, Meta.count, InstantRecord::AppliedMutation.count, Meta.get("hlc_last")]
      error = assert_raises(ActiveRecord::StatementInvalid) { create(ids[1], applier: applier) }

      assert_equal before, [InstantRecord::Change.count, Meta.count, InstantRecord::AppliedMutation.count, Meta.get("hlc_last")]
      assert_equal "applied", create(ids[2], applier: applier)[:status], "the caller's transaction goes on"
      [error.class, error.cause.class, ids.map { |id| Note.exists?(id: id) }]
    end

    assert_equal [true, false, true], outcomes[0].last
    assert_equal outcomes[1], outcomes[0]
  end

  test "a failed clock write in a batch keeps the mutations before it" do
    Meta.connection.execute("ALTER TABLE instant_record_sync_metadata ADD CONSTRAINT no_bad CHECK (key <> 'hlc_rec:Note:bad')")
    session = ActionDispatch::Integration::Session.new(Rails.application)
    batch = %w[good bad never].map do |id|
      { id: SecureRandom.uuid, record_type: "Note", record_id: id, operation: "create", base_version: 0, changes: { title: id } }
    end
    begin
      session.post "/instant_record/mutations", params: { mutations: batch }, as: :json
      assert_equal 500, session.response.status
    rescue ActiveRecord::StatementInvalid
      # Raised to the test where the environment shows no error page.
    end

    assert_equal [true, false, false], %w[good bad never].map { |id| Note.exists?(id: id) }
  end

  test "a callback or a validation on the model keeps the two saves" do
    hooks = Meta.__callbacks
    %i[before_save validate after_commit].each do |hook|
      Meta.__callbacks = hooks.dup
      heard = []
      Meta.public_send(hook, ->(*) { heard << hook })
      statements = sql_of { create("heard-#{hook}") }

      assert_includes heard, hook
      assert_empty statements.grep(/ON CONFLICT/)
    ensure
      Meta.__callbacks = hooks.dup
    end

    assert_equal 1, sql_of { create("after hooks") }.grep(/ON CONFLICT/).size
  end

  test "clocks kept on a connection of their own keep the two saves" do
    elsewhere = Struct.new(:db_config).new(Meta.connection_pool.db_config)
    applier = Applier.new({})
    Meta.define_singleton_method(:connection_pool) { elsewhere }
    assert_nil applier.send(:upsert_clocks, InstantRecord::Change.new(id: 1), Note.new(id: "x"), clock(1))
  ensure
    Meta.singleton_class.remove_method(:connection_pool)
  end

  test "another table name, no prepared statements and local times" do
    Meta.connection.execute("CREATE TABLE app_clocks (LIKE instant_record_sync_metadata INCLUDING ALL)")
    was_zone = ActiveRecord.default_timezone
    was_tz = ENV["TZ"]
    ENV["TZ"] = "Asia/Tokyo"
    ActiveRecord.default_timezone = :local
    Meta.table_name = "app_clocks"
    Meta.connection.unprepared_statement { create("renamed") }

    row = Meta.find("hlc_rec:Note:renamed")
    assert_in_delta Time.now.to_f, row.updated_at.to_f, 5
    assert_equal 2, Meta.connection.select_value("SELECT count(*) FROM app_clocks WHERE key LIKE 'hlc_chg:%' OR key LIKE 'hlc_rec:%'")
  ensure
    Meta.table_name = "instant_record_sync_metadata"
    ActiveRecord.default_timezone = was_zone
    ENV["TZ"] = was_tz
  end

  test "a cached read sees the new clock" do
    Meta.cache do
      create("cached", hlc: clock(1))
      assert_equal clock(1), InstantRecord::HLC.record_hlc("Note", "cached")
      update("cached", "two", hlc: clock(2))
      assert_equal clock(2), InstantRecord::HLC.record_hlc("Note", "cached")
    end
  end

  private

  def create(id, hlc: clock, applier: Applier)
    apply(applier, operation: "create", record_type: "Note", record_id: id, hlc: hlc, changes: { "title" => "one" })
  end

  def update(id, title, hlc: clock, base_version: 1, applier: Applier)
    apply(applier, operation: "update", record_type: "Note", record_id: id, base_version: base_version, hlc: hlc, changes: { "title" => title })
  end

  def apply(applier, **mutation) = applier.apply({ id: SecureRandom.uuid, **mutation })

  def clock(step = (@step = @step.to_i + 1)) = InstantRecord::HLC.from_time(Time.utc(2026, 1, 1) + step, node: "abcdef12")

  def long_ago = Time.utc(2020, 1, 2, 3, 4, 5)

  def sql_of
    seen = []
    callback = ->(*, payload) { seen << payload[:sql] unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    seen
  end
end
