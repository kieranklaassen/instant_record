require "test_helper"

# What a client is told of each write the server refuses, and which answers
# the ledger keeps for a replay.
class MutationAnswersTest < Minitest::Test
  HLC = InstantRecord::HLC

  def setup
    reset_instant_record_tables!
    @model = syncable_model("Item") { validates :title, presence: true }
    InstantRecord.sync(@model)
    @sequence = 0
  end

  def teardown
    InstantRecord.sync
  end

  def test_a_refusal_carries_the_servers_row_where_the_client_rolls_back_to_it
    seed

    assert_equal({ status: "rejected", reason: "id already exists", server_attributes: row }, reply("create", title: "again"))
    assert_equal({ status: "rejected", reason: "Title can't be blank", server_attributes: row }, reply("update", title: ""))
    assert_equal({ status: "rejected", reason: "unknown attribute 'nope' for #{@model}.", server_attributes: row }, reply("update", nope: 1))
  end

  def test_a_refusal_with_no_row_to_roll_back_to
    assert_equal({ status: "rejected", reason: "Title can't be blank", server_attributes: nil }, reply("create"))
    assert_equal({ status: "rejected", reason: "record not found" }, reply("update", title: "new"))
    assert_equal({ status: "rejected", reason: "unknown operation" }, reply("rename", title: "new"))
    assert_equal({ status: "rejected", reason: "unknown record type" }, reply("create", type: "Nothing", title: "new"))
    assert_equal 4, InstantRecord::AppliedMutation.count
    assert_equal 0, InstantRecord::Change.count
  end

  def test_the_partition_is_settled_before_the_ledger_and_leaves_nothing_in_it
    @model = partitioned_model
    InstantRecord.sync(@model)
    seed(partition: "acme")

    assert_equal({ status: "rejected", reason: "a partition is required" }, reply("update", title: "new"))
    assert_equal({ status: "rejected", reason: "record not in active partition" },
      reply("update", partition: "owner:acme", title: "new", owner: "beta"))
    assert_equal({ status: "rejected", reason: "record not found" }, reply("update", partition: "owner:beta", title: "new"))
    assert_equal 0, InstantRecord::AppliedMutation.count

    assert_equal "applied", reply("update", mutation_id: "kept", partition: "owner:acme", title: "new")[:status]
    assert_equal({ status: "rejected", reason: "record not found" },
      reply("update", mutation_id: "kept", partition: "owner:beta", title: "new"))
  end

  def test_a_scoped_write_by_nobody_is_kept_in_the_ledger
    InstantRecord.sync(syncable_model("Memo") { sync_scope :owner })

    %w[create update destroy].each do |operation|
      assert_equal({ status: "rejected", reason: "a scope is required" }, reply(operation, type: "Memo", title: "new"))
    end
    assert_equal 3, InstantRecord::AppliedMutation.count
  end

  def test_the_allowed_operations_are_settled_before_an_unknown_operation
    @model = syncable_model("Item") { sync_operations :create }
    InstantRecord.sync(@model)
    seed

    %w[update destroy rename].each do |operation|
      assert_equal({ status: "rejected", reason: "not permitted", server_attributes: row }, reply(operation, title: "new"))
    end
  end

  def test_a_write_without_a_clock_takes_its_updated_at_or_the_servers_clock
    nodes = { "2026-01-02T03:04:05Z" => HLC::LEGACY_NODE, "not a time" => HLC::SERVER_NODE, nil => HLC::SERVER_NODE }

    nodes.each_with_index do |(time, node), index|
      hlc = reply("create", id: "new-#{index}", title: "new", updated_at: time)[:hlc]
      assert HLC.valid?(hlc)
      assert hlc.end_with?(node), "#{time.inspect} gave #{hlc}"
      assert_equal HLC.from_time(Time.iso8601(time), node: node), hlc if node == HLC::LEGACY_NODE
    end
  end

  def test_an_updated_at_ahead_of_the_server_is_clamped
    ahead = Time.now + 1.year
    hlc = reply("create", title: "new", updated_at: ahead.utc.iso8601)[:hlc]

    assert hlc.end_with?(HLC::LEGACY_NODE)
    assert_operator hlc, :<, HLC.from_time(ahead - 1.day, node: HLC::LEGACY_NODE)
  end

  def test_a_destroy_of_a_missing_record_is_applied_and_logged
    assert_equal({ status: "applied" }, reply("destroy"))
    assert_equal [["destroy", 0]], InstantRecord::Change.pluck(:operation, :version)
  end

  private

  def partitioned_model
    syncable_model("Item") { sync_partition :owner }
  end

  def seed(partition: nil)
    on_server { @model.create!({ id: "i", title: "kept", owner: partition }.compact) }
    InstantRecord::Change.delete_all
  end

  def row = InstantRecord.wire_attributes(@model.find("i").attributes)

  def reply(operation, type: "Item", id: "i", partition: nil, mutation_id: "m-#{@sequence += 1}", **changes)
    mutation = { id: mutation_id, record_type: type, record_id: id, operation: operation, changes: changes.transform_keys(&:to_s) }
    on_server { InstantRecord::MutationApplier.apply(mutation, nil, partition) }.except(:mutation_id)
  end
end
