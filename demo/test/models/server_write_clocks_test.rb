require "test_helper"
require "instant_record/change_clocks"

# The server's own write stores its change's two clocks in one statement on
# PostgreSQL, in a savepoint of its own. change_clocks_test.rb has a client's.
class ServerWriteClocksTest < ActiveSupport::TestCase
  Clocks = InstantRecord::ChangeClocks
  HLC = InstantRecord::HLC
  Meta = InstantRecord::SyncMetadata

  test "create and update store both clocks in one statement, in one savepoint" do
    note = nil
    [-> { note = Note.create!(title: "one") }, -> { note.update!(title: "two") }].each do |write|
      statements = sql_of(&write)
      logged = statements.index { |sql| sql.start_with?("INSERT INTO \"instant_record_changes\"") }
      server_clock = statements.index { |sql| sql.include?("instant_record_sync_metadata") && sql.start_with?("UPDATE", "INSERT") }

      assert_operator server_clock, :<, logged, "the server clock's row is taken before the change is logged"
      assert_match(/\ASAVEPOINT/, statements[logged + 1])
      assert_match(/\AINSERT INTO "instant_record_sync_metadata".* ON CONFLICT/, statements[logged + 2])
      assert_match(/\ARELEASE SAVEPOINT/, statements[logged + 3])
      assert_equal 1, statements.grep(/ON CONFLICT/).size
    end
  end

  test "a destroy keeps its two writes" do
    note = Note.create!(title: "one")
    assert_empty sql_of { note.destroy! }.grep(/ON CONFLICT/)

    assert_nil HLC.record_hlc("Note", note.id)
    assert_equal Meta.get("hlc_last"), InstantRecord::Change.last.hlc
  end

  test "the stored clocks are the ones two writes store" do
    both_ways do |id|
      note = Note.create!(id: id, title: "one")
      Meta.where(key: "hlc_rec:Note:#{id}").update_all(created_at: long_ago, updated_at: long_ago)
      first = Meta.get("hlc_last")
      note.update!(title: "two")
      row = Meta.find("hlc_rec:Note:#{id}")

      assert_equal [first, Meta.get("hlc_last")], InstantRecord::Change.where(record_id: id).order(:id).map(&:hlc)
      assert_equal [Meta.get("hlc_last"), long_ago], [row.value, row.created_at]
      assert_in_delta Time.now.to_f, row.updated_at.to_f, 5
    end
  end

  test "a transaction that rescues a failed clock goes on as it did with two writes" do
    refuse("hlc_rec:Note:bad")
    record_refused = both_ways { |id| rescued_create("bad-#{id}") }
    refuse("hlc_chg:")
    change_refused = both_ways { |id| rescued_create("good-#{id}") }

    record_refused.each do |outcome|
      assert_equal [ActiveRecord::StatementInvalid, "refused hlc_rec", true, true, true, false], outcome
    end
    change_refused.each do |outcome|
      assert_equal [ActiveRecord::StatementInvalid, "refused hlc_chg", true, true, false, false], outcome
    end
  end

  test "a failed clock that is not rescued undoes the write" do
    refuse("hlc_rec:Note:bad")
    both_ways do |id|
      before = [InstantRecord::Change.count, Meta.count, Meta.get("hlc_last")]
      assert_raises(ActiveRecord::StatementInvalid) do
        Note.transaction(requires_new: true) { Note.create!(id: "bad-#{id}", title: "one") }
      end
      assert_equal before, [InstantRecord::Change.count, Meta.count, Meta.get("hlc_last")]
      assert_not Note.exists?(id: "bad-#{id}")
    end
  end

  test "a lost connection is not written to again" do
    change = InstantRecord::Change.create!(record_type: "Note", record_id: "x", operation: "create")
    lost = false
    Meta.define_singleton_method(:transaction) do |**options, &block|
      next super(**options, &block) if lost

      lost = true
      raise ActiveRecord::ConnectionFailed, "gone"
    end
    assert_raises(ActiveRecord::ConnectionFailed) { Clocks.store(change, Note.new(id: "x"), clock) }
    assert_nil change.hlc
  ensure
    Meta.singleton_class.remove_method(:transaction)
  end

  test "a set of the app's own hears of both clocks" do
    heard = []
    stock = Meta.method(:set)
    # In a file named like the gem's.
    set = eval("->(key, value) { heard << key; stock.call(key, value) }", binding, "/app/instant_record/sync_metadata.rb", 1)
    Meta.define_singleton_method(:set, &set)
    note = Note.create!(title: "one")

    assert_includes heard, "hlc_rec:Note:#{note.id}"
    assert_includes heard, "hlc_chg:#{InstantRecord::Change.last.id}"
  ensure
    Meta.define_singleton_method(:set, stock)
  end

  test "a callback of the app's own, another database or no clock keeps the two writes" do
    hooks = Meta.__callbacks
    Meta.__callbacks = hooks.dup
    heard = 0
    Meta.before_save { heard += 1 }
    Note.create!(title: "heard")
    assert_equal 3, heard
    Meta.__callbacks = hooks

    change = InstantRecord::Change.new(id: 1)
    assert_nil Clocks.store(change, Note.new(id: "x"), "no clock")
    elsewhere = Struct.new(:db_config).new(Meta.connection_pool.db_config)
    Meta.define_singleton_method(:connection_pool) { elsewhere }
    assert_nil Clocks.store(change, Note.new(id: "x"), clock)
  ensure
    Meta.__callbacks = hooks
    Meta.singleton_class.remove_method(:connection_pool) if Meta.singleton_methods(false).include?(:connection_pool)
  end

  private

  # The block's outcome with the statement, then with the two writes it replaced.
  def both_ways
    yielded = [yield("statement")]
    Clocks.define_singleton_method(:available?) { |_| false }
    yielded << yield("writes")
  ensure
    Clocks.singleton_class.class_eval { remove_method(:available?); private define_method(:available?, AVAILABLE) }
  end

  AVAILABLE = InstantRecord::ChangeClocks.method(:available?).unbind

  # The error, then what stands after it: the row, its change, the change's
  # clock and the record's.
  def rescued_create(id)
    error = nil
    Note.transaction do
      Note.create!(id: id, title: "one")
    rescue ActiveRecord::StatementInvalid => e
      error = e
      Meta.get("hlc_last")
    end
    change = InstantRecord::Change.find_by(record_id: id)
    [error.class, error.message[/refused hlc_\w+/], Note.exists?(id: id), !change.nil?, !change&.hlc.nil?, !HLC.record_hlc("Note", id).nil?]
  end

  def refuse(prefix)
    Meta.connection.execute(<<~SQL)
      CREATE OR REPLACE FUNCTION refuse_clock() RETURNS trigger AS $$ BEGIN RAISE EXCEPTION 'refused %', split_part(NEW.key, ':', 1); END $$ LANGUAGE plpgsql;
      CREATE OR REPLACE TRIGGER refuse_clock BEFORE INSERT ON instant_record_sync_metadata
        FOR EACH ROW WHEN (NEW.key LIKE '#{prefix}%') EXECUTE FUNCTION refuse_clock();
    SQL
  end

  def clock = HLC.from_time(Time.utc(2026, 1, 1), node: "abcdef12")

  def long_ago = Time.utc(2020, 1, 2, 3, 4, 5)

  def sql_of
    seen = []
    callback = ->(*, payload) { seen << payload[:sql] unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    seen
  end
end
