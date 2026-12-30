require "test_helper"
require "rails"
require "action_controller"
require "rack/mock"
require "instant_record/shell"
require "instant_record/testing"
require File.expand_path("../app/controllers/instant_record/bootstraps_controller", __dir__)
require File.expand_path("../app/controllers/instant_record/records_controller", __dir__)

# Clocks read in batches: the same JSON the single forms give, in a fixed
# number of queries.
class PayloadBatchTest < Minitest::Test
  HLC = InstantRecord::HLC

  def setup
    @open = syncable_model("Open")
    @ruled = syncable_model("Ruled") { syncable_to { |owner| where(owner: owner) } }
    InstantRecord.sync(@open, @ruled)
    reset_instant_record_tables!
  end

  def teardown
    InstantRecord.sync
  end

  def seed(model, count, prefix: model.name.downcase, owner: "ada")
    on_server { count.times { |i| model.create!(id: "#{prefix}-#{i}", title: "t#{i}", owner: owner) } }
  end

  # Statements that reached the database, cache hits left out.
  def sql
    statements = []
    counter = lambda do |*, payload|
      statements << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:cached]
    end
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    statements
  end

  # How many rows of `model` were asked for their `attributes`.
  def columns_asked(model = @open, &block)
    calls = 0
    method = ActiveRecord::AttributeMethods.instance_method(:attributes)
    TracePoint.new(:call) { |trace| calls += 1 if trace.self.instance_of?(model) }.enable(target: method, &block)
    calls
  end

  # How many ActiveRecord objects of `model` were instantiated from DB rows.
  def rows_instantiated(model = @open, &block)
    calls = 0
    method = ActiveRecord::Core.instance_method(:init_with_attributes)
    TracePoint.new(:call) { |trace| calls += 1 if trace.self.instance_of?(model) }.enable(target: method, &block)
    calls
  end

  # What events_for did before it read clocks together.
  def one_by_one(changes, identity)
    changes.map do |change|
      next [change.id, change.as_event] if change.operation == "destroy" || change.record_type == "Open"

      record = @ruled.where(owner: identity).find_by(id: change.record_id)
      event =
        if record
          InstantRecord.record_payload(record).merge(operation: change.operation)
        else
          { type: change.record_type, id: change.record_id, operation: "destroy", version: 0, attributes: {} }
        end
      [change.id, event]
    end
  end

  def test_record_payloads_are_the_single_payloads
    seed(@open, 4)
    HLC.delete_record_hlc("Open", "open-1")
    InstantRecord::SyncMetadata.set("#{HLC::RECORD_PREFIX}Open:open-2", "not a clock")
    records = @open.order(:id).to_a

    batched = InstantRecord.record_payloads(records)

    assert_equal records.map { |record| InstantRecord.record_payload(record) }.to_json, batched.to_json
    refute batched[1].key?(:hlc)
    assert_equal "not a clock", batched[2][:hlc]
    assert HLC.valid?(batched[3][:hlc])
    assert_equal batched.to_json, InstantRecord.record_payloads(@open.order(:id)).to_json
  end

  # Rows of one query are read together. Each of these has a row that differs.
  def test_a_relation_of_unlike_rows_is_the_single_payloads
    extension = Module.new { def attributes = super.slice("id", "title").merge("extra" => 1) }
    # A saved change leaves a row's attributes in another order.
    reorder = lambda do |record|
      next unless record.id.to_s.end_with?("-2")

      record.state = "closed"
      record.send(:clear_changes_information)
    end
    models = {
      "answers for its attributes" => syncable_model { def attributes = super.except("owner").merge("extra" => 1) },
      "answers for one attribute" => syncable_model { def _read_attribute(name, &block) = name == "title" ? "other" : super },
      "has other readers" => syncable_model { def title = "reader" },
      "has a virtual attribute" => syncable_model { attribute :virtual, :integer, default: 7 },
      "extends one row" => syncable_model { after_find { extend(extension) if id.end_with?("-0") } },
      "extends another row" => syncable_model { after_find { extend(extension) if id.end_with?("-2") } },
      "reorders one row as it is found" => syncable_model { after_find { reorder.call(self) } },
      "reorders one row as it is made" => syncable_model { after_initialize { reorder.call(self) } }
    }
    seed(@open, 4)

    models.each do |how, model|
      singles = model.order(:id).map { |record| InstantRecord.record_payload(record) }
      assert_equal singles.to_json, InstantRecord.record_payloads(model.order(:id)).to_json, how
      assert_equal singles.to_json, InstantRecord.record_payloads(model.order(:id).load).to_json, how
    end

    loaded = @open.order(:id).load
    reorder.call(loaded.to_a[2])
    assert_equal loaded.map { |record| InstantRecord.record_payload(record) }.to_json, InstantRecord.record_payloads(loaded).to_json
  end

  def test_an_extended_relation_is_the_single_payloads
    hiding = Module.new { def attributes = super.except("owner") }
    extension = Module.new do
      define_method(:records) { super().each { |record| record.extend(hiding) if record.id.end_with?("-2") } }
    end
    seed(@open, 4)

    rows = @open.order(:id).extending(extension)
    singles = rows.spawn.map { |record| InstantRecord.record_payload(record) }

    refute singles[2][:attributes].key?("owner")
    assert_equal singles.to_json, InstantRecord.record_payloads(rows.spawn).to_json
  end

  # As above, with the relation given the same by Object#extend, and by a
  # method of its own. The extension's method may be private.
  def test_a_relation_with_methods_of_its_own_is_the_single_payloads
    hiding = Module.new { def attributes = super.except("owner") }
    hide = ->(records) { records.each { |record| record.extend(hiding) if record.id.end_with?("-2") } }
    open = Module.new { define_method(:records) { hide.call(super()) } }
    hidden = Module.new do
      define_method(:exec_queries) { |&block| hide.call(super(&block)) }
      private :exec_queries
    end
    seed(@open, 4)

    {
      "extended" => ->(rows) { rows.extend(open) },
      "extended in private" => ->(rows) { rows.extend(hidden) },
      "by extending, in private" => ->(rows) { rows.extending(hidden) },
      "its own" => ->(rows) { rows.tap { rows.define_singleton_method(:records) { hide.call(super()) } } }
    }.each do |how, change|
      singles = change.call(@open.order(:id)).to_a.map { |record| InstantRecord.record_payload(record) }

      refute singles[2][:attributes].key?("owner"), how
      assert_equal singles.to_json, InstantRecord.record_payloads(change.call(@open.order(:id))).to_json, how
    end
  end

  # A collection puts the rows it was given in place of the ones it reads.
  def test_an_associations_collection_is_the_single_payloads
    children
    given = @open.find("open-2")
    given.extend(Module.new { def attributes = super.except("title") })
    rows = @open.find("parent").children
    on_server { rows << given }
    refute rows.loaded?

    batched = InstantRecord.record_payloads(rows)

    assert_equal rows.map { |record| InstantRecord.record_payload(record) }.to_json, batched.to_json
    assert_equal 1, batched.count { |payload| !payload[:attributes].key?("title") }
  end

  # The output is the same either way: these rows are asked one by one because
  # Active Record makes them from a join.
  def test_eager_loaded_rows_are_asked_one_by_one
    children
    rows = @open.where(owner: "parent").eager_load(:children).order(:id)
    singles = rows.spawn.map { |record| InstantRecord.record_payload(record) }

    assert_equal singles.to_json, InstantRecord.record_payloads(rows.spawn).to_json
    assert_equal 4, columns_asked { InstantRecord.record_payloads(rows.spawn) }
  end

  # The output is the same either way, so this is what says the rows of a
  # bootstrap are read by name.
  def test_a_relation_asks_one_row_of_a_class_for_its_columns
    seed(@open, 4)

    assert_equal 1, columns_asked { InstantRecord.record_payloads(@open.order(:id)) }
    assert_equal 4, columns_asked { InstantRecord.record_payloads(@open.order(:id).to_a) }
    assert_equal 4, columns_asked { InstantRecord.record_payloads(@open.order(:id).load) }
    assert_equal 1, columns_asked { get(InstantRecord::BootstrapsController, :show) }
  end

  def test_rows_of_several_classes_and_selections_are_the_single_payloads
    base = syncable_model("Base") { self.inheritance_column = "state" }
    wide = Class.new(base) { attribute :virtual, :integer, default: 3 }
    narrow = Class.new(base) { def attributes = super.except("owner") }
    classes = { "wide" => wide, "narrow" => narrow }
    base.define_singleton_method(:find_sti_class) { |name| classes.fetch(name, base) }
    seed(@open, 6)
    @open.where(id: %w[open-1 open-4]).update_all(state: "wide")
    @open.where(id: %w[open-2 open-5]).update_all(state: "narrow")

    [
      base.order(:id),
      @open.order(:id).select(:id, :title, :server_version),
      @open.order(:id).select("items.*", "1 + 1 AS two")
    ].each do |rows|
      singles = rows.spawn.map { |record| InstantRecord.record_payload(record) }
      assert_equal singles.to_json, InstantRecord.record_payloads(rows.spawn).to_json
    end
  end

  def test_events_are_the_single_events
    seed(@open, 3)
    seed(@ruled, 3)
    seed(@ruled, 2, prefix: "hidden", owner: "bob")
    on_server do
      @ruled.find("ruled-0").update!(title: "again")
      @ruled.find("ruled-2").destroy!
      @open.find("open-2").destroy!
    end
    ids = InstantRecord::Change.order(:id).pluck(:id)
    InstantRecord::SyncMetadata.delete("#{HLC::CHANGE_PREFIX}#{ids[0]}")
    InstantRecord::SyncMetadata.set("#{HLC::CHANGE_PREFIX}#{ids[1]}", "not a clock")
    HLC.delete_record_hlc("Ruled", "ruled-1")
    changes = InstantRecord::Change.order(:id).to_a

    batched = InstantRecord::SyncScope.events_for(changes, "ada")

    assert_equal one_by_one(changes, "ada").to_json, batched.to_json
    refute batched[0].last.key?(:hlc)
    assert_equal "not a clock", batched[1].last[:hlc]
  end

  def test_record_payloads_read_every_clock_at_once
    seed(@open, 30)
    records = @open.all.to_a

    assert_equal 1, sql { InstantRecord.record_payloads(records) }.size
    assert_empty sql { InstantRecord.record_payloads([]) }
  end

  def test_events_take_the_same_queries_however_many_changes
    seed(@open, 30)
    changes = InstantRecord::Change.order(:id).to_a
    assert_equal 1, sql { InstantRecord::SyncScope.events_for(changes, "ada") }.size

    seed(@ruled, 30)
    changes = InstantRecord::Change.order(:id).to_a

    # The visible rows, their clocks, and the open changes' clocks.
    assert_equal 3, sql { InstantRecord::SyncScope.events_for(changes, "ada") }.size
    assert_empty sql { InstantRecord::SyncScope.events_for([], "ada") }
  end

  def test_a_long_list_of_clocks_is_read_in_slices
    slice = InstantRecord::PayloadBatch::SLICE
    last = "#{HLC::CHANGE_PREFIX}#{slice + 1}"
    InstantRecord::SyncMetadata.set(last, "stamp")
    keys = (1..slice + 1).map { |id| "#{HLC::CHANGE_PREFIX}#{id}" }
    stamps = nil

    assert_equal 2, sql { stamps = InstantRecord::PayloadBatch.stamps(keys) }.size
    assert_equal({ last => "stamp" }, stamps)
  end

  def test_a_poll_inside_a_query_cache_sees_a_clock_written_elsewhere
    key = "#{HLC::CHANGE_PREFIX}1"
    InstantRecord::SyncMetadata.set(key, "old")

    ActiveRecord::Base.cache do
      InstantRecord::PayloadBatch.stamps([key])
      # Straight to the driver, as another process would: no cache is cleared.
      ActiveRecord::Base.connection.raw_connection
        .execute("UPDATE instant_record_sync_metadata SET value = 'new' WHERE key = '#{key}'")

      assert_equal({ key => "new" }, InstantRecord::PayloadBatch.stamps([key]))
    end
  end

  def test_bootstrap_sends_the_single_payloads_for_whole_shaped_and_windowed_models
    shaped = syncable_model("Shaped") { sync_shape limit: 10 }
    windowed = syncable_model("Windowed") { sync_window limit: 10 }

    [@open, shaped, windowed].each do |model|
      reset_instant_record_tables!
      InstantRecord.sync(model)
      seed(model, 3)
      records = nil
      few = sql { records = get(InstantRecord::BootstrapsController, :show) }.size
      assert_sends_single_payloads(model, records, 3)

      seed(model, 4, prefix: "more")
      assert_equal few, sql { get(InstantRecord::BootstrapsController, :show) }.size, model.name
    end
  end

  def test_a_shaped_lookup_and_page_send_the_single_payloads
    shaped = syncable_model("Shaped") { sync_shape limit: 10 }
    InstantRecord.sync(shaped)
    seed(shaped, 3)

    assert_sends_single_payloads(shaped, get(InstantRecord::RecordsController, :index, type: "Shaped", id: "shaped-1"), 1)
    older = { type: "Shaped", before_created_at: 1.hour.from_now.utc.iso8601(6), before_id: "zzz" }
    assert_sends_single_payloads(shaped, get(InstantRecord::RecordsController, :index, **older), 3)
  end

  def test_a_window_page_sends_the_single_payloads
    windowed = syncable_model("Windowed") { sync_window limit: 10 }
    InstantRecord.sync(windowed)
    seed(windowed, 3)

    older = { type: "Windowed", before_created_at: 1.hour.from_now.utc.iso8601(6), before_id: "zzz" }
    assert_sends_single_payloads(windowed, get(InstantRecord::RecordsController, :index, **older), 3)
  end

  def test_a_shell_snapshot_holds_the_single_payloads
    seed(@open, 3)

    records = InstantRecord::Shell.snapshot(models: [@open])[:records]
    assert_sends_single_payloads(@open, JSON.parse(records.to_json), 3)
  end

  def test_the_standalone_server_sends_the_single_payloads
    server = InstantRecord::Testing::AuthoritativeServer.build(database_url: nil)
    windowed = syncable_model("Windowed") do
      self.table_name = "issues"
      sync_window limit: 10
    end
    server.send(:with_server_shard) do
      InstantRecord.sync(windowed)
      on_server { 3.times { |i| windowed.create!(id: "w-#{i}", title: "t#{i}") } }
      url = "/instant_record/records?" + Rack::Utils.build_query(
        type: "Windowed", before_created_at: 1.hour.from_now.utc.iso8601(6), before_id: "zzz"
      )

      response = server.exchange("GET", url)
      assert_equal 200, response[:status]
      assert_sends_single_payloads(windowed, JSON.parse(response[:body]).fetch("records"), 3)
    end
  ensure
    server&.close
  end

  def test_record_payloads_exact_parity_across_types_timezones_and_edge_cases
    ActiveRecord::Schema.define do
      create_table :rich_items, id: :string, force: true do |t|
        t.string :title
        t.text :body
        t.integer :count
        t.boolean :active
        t.date :due_on
        t.datetime :happened_at
        t.integer :server_version
        t.timestamps
      end
    end

    custom_usec_class = Struct.new(:stamp) do
      def usec = 0
      def iso8601(precision = 0) = "#{stamp}.#{'0' * precision}Z"
    end
    custom_type = Class.new(ActiveModel::Type::Value) do
      define_method(:deserialize) { |v| v ? custom_usec_class.new(v) : nil }
    end

    rich = Class.new(ActiveRecord::Base) do
      self.table_name = "rich_items"
      define_singleton_method(:name) { "RichItem" }
      include InstantRecord::Syncable
      attribute :title, custom_type.new
    end

    plain_rich = Class.new(ActiveRecord::Base) do
      self.table_name = "rich_items"
      define_singleton_method(:name) { "PlainRichItem" }
      include InstantRecord::Syncable
    end

    plain_rich.insert_all!([
      { id: "r-1", title: "2026-01-02T03:04:05", body: "hello", count: 10, active: true, due_on: Date.new(2026, 5, 1), happened_at: Time.utc(2024, 2, 29, 12, 30, 45, 123456), server_version: 2, created_at: Time.utc(2026, 11, 28, 5, 6, 7, 890123), updated_at: Time.utc(2026, 11, 28, 5, 6, 7, 0) },
      { id: "r-2", title: nil, body: nil, count: nil, active: false, due_on: nil, happened_at: nil, server_version: nil, created_at: Time.utc(2026, 3, 15, 0, 0, 0, 0), updated_at: Time.utc(2026, 3, 15, 23, 59, 59, 999999) },
      { id: "r'quote\\slash", title: "2026-06-07T08:09:10", body: "quoted", count: -5, active: true, due_on: Date.new(2025, 12, 31), happened_at: Time.utc(2026, 7, 4, 1, 2, 3, 456000), server_version: 0, created_at: Time.utc(2026, 7, 4, 1, 2, 3, 0), updated_at: Time.utc(2026, 7, 4, 1, 2, 3, 456789) }
    ])
    InstantRecord::SyncMetadata.set("#{HLC::RECORD_PREFIX}PlainRichItem:r'quote\\slash", "2026-11-28T00:00:00.000000Z-0000-00000000")
    InstantRecord::SyncMetadata.set("#{HLC::RECORD_PREFIX}RichItem:r-1", "2026-11-28T00:00:00.000001Z-0000-00000000")

    # Plain model without sync_state column, with Date, nil server_version, leap day, special chars in key
    assert_exact_payload_parity(plain_rich.order(:id))
    assert_exact_payload_parity(plain_rich.order(:id).to_a)
    # Custom type returning an object responding to :usec
    assert_exact_payload_parity(rich.order(:id))
    assert_exact_payload_parity(rich.order(:id).to_a)

    # Non-UTC and GMT time zones with time_zone_aware_attributes enabled
    previous_tz_aware = plain_rich.time_zone_aware_attributes
    begin
      plain_rich.time_zone_aware_attributes = true
      plain_rich.reset_column_information
      ["UTC", "GMT", "America/New_York"].each do |zone|
        Time.use_zone(zone) do
          assert_exact_payload_parity(plain_rich.order(:id), "zone=#{zone}")
        end
      end
    ensure
      plain_rich.time_zone_aware_attributes = previous_tz_aware
      plain_rich.reset_column_information
    end

    # ActiveRecord.default_timezone = :local
    previous_default_tz = ActiveRecord.default_timezone
    begin
      ActiveRecord.default_timezone = :local
      assert_exact_payload_parity(plain_rich.order(:id), "default_timezone=:local")
    ensure
      ActiveRecord.default_timezone = previous_default_tz
    end
  end

  def test_record_payloads_preserves_frozen_and_shared_attributes_and_heterogeneous_arrays
    seed(@open, 3)
    seed(@ruled, 2)

    frozen_model = syncable_model("FrozenModel") do
      def attributes
        super.freeze
      end
    end
    shared_hash = { "id" => "open-0", "title" => "kept", "sync_state" => "synced", "server_version" => 1 }
    shared_model = syncable_model("SharedModel") do
      define_method(:attributes) { shared_hash }
    end
    custom_id_model = syncable_model("CustomId") do
      def id = "custom:#{super}"
    end
    custom_bracket_model = syncable_model("CustomBracket") do
      def [](attr)
        attr == :server_version ? 42 : super
      end
    end

    [frozen_model, shared_model, custom_id_model, custom_bracket_model].each do |model|
      assert_exact_payload_parity(model.order(:id), model.name)
      assert_exact_payload_parity(model.order(:id).to_a, "#{model.name} array")
    end
    assert shared_hash.key?("sync_state"), "shared attribute hash must not be mutated"

    # Heterogeneous array: multiple classes, mixed select projections, duplicates, singleton overrides
    r_full = @open.order(:id).first
    r_narrow = @open.select(:id, :title, :server_version).order(:id).second
    r_ruled = @ruled.order(:id).first
    r_ext = @open.order(:id).last
    r_ext.extend(Module.new { def [](attr) = attr == :server_version ? 99 : super })
    mixed = [r_full, r_narrow, r_full, r_ruled, r_ext]

    assert_exact_payload_parity(mixed, "heterogeneous array")
    assert_equal [], InstantRecord.record_payloads(@open.none)
    assert_equal [], InstantRecord.record_payloads(@open.where(id: []))
    assert_equal [], InstantRecord.record_payloads([])
  end

  def test_record_payloads_query_cache_and_row_reader_api
    seed(@open, 3)

    ActiveRecord::Base.cache do
      first = InstantRecord.record_payloads(@open.order(:id))
      second = InstantRecord.record_payloads(@open.order(:id))
      expected = @open.order(:id).to_a.map { |r| InstantRecord.record_payload(r) }
      assert_equal expected, first
      assert_equal expected, second
    end

    # Duplicate column names from a join fall back cleanly to Active Record instantiation.
    assert_exact_payload_parity(@open.select("items.*", "items.id AS id").order(:id), "duplicate select column")

    # Plain non-Syncable ActiveRecord model (zero find callbacks).
    plain_ar = Class.new(ActiveRecord::Base) do
      self.table_name = "items"
      define_singleton_method(:name) { "PlainAr" }
    end
    assert_exact_payload_parity(plain_ar.order(:id), "non-syncable AR model")

    # When SyncActions is enforcing a server mutator, Syncable's after_find still runs.
    noted = []
    InstantRecord::SyncActions.singleton_class.class_eval do
      alias_method :orig_enforcing_server_mutator?, :enforcing_server_mutator?
      alias_method :orig_server_note_read, :server_note_read
      remove_method :enforcing_server_mutator?, :server_note_read
      define_method(:enforcing_server_mutator?) { true }
      define_method(:server_note_read) { |record| noted << record.id }
    end
    begin
      assert_exact_payload_parity(@open.order(:id), "enforcing server mutator")
    ensure
      InstantRecord::SyncActions.singleton_class.class_eval do
        remove_method :enforcing_server_mutator?, :server_note_read
        alias_method :enforcing_server_mutator?, :orig_enforcing_server_mutator?
        alias_method :server_note_read, :orig_server_note_read
        remove_method :orig_enforcing_server_mutator?, :orig_server_note_read
      end
    end
    assert_equal %w[open-0 open-1 open-2], noted.uniq.sort

    reader = InstantRecord::PayloadBatch::RowReader.new
    rows = @open.order(:id).to_a
    assert_equal rows.map(&:attributes), rows.map { |r| reader.attributes(r) }
  end

  def test_record_payloads_honors_singleton_bracket_missing_version_usec_pk_callbacks_and_non_plain_stamps
    seed(@open, 3)

    # Finding #1a: unloaded relation whose after_find extends a row with singleton [] or read_attribute.
    singleton_bracket = syncable_model("SingletonBracket") do
      after_find do
        extend(Module.new { def [](attr) = attr == :server_version ? 999 : super }) if id == "open-1"
      end
    end
    singleton_reader = syncable_model("SingletonReader") do
      after_find do
        extend(Module.new { def read_attribute(attr, &block) = attr.to_s == "server_version" ? 777 : super }) if id == "open-2"
      end
    end
    assert_exact_payload_parity(singleton_bracket.order(:id), "singleton [] in after_find")
    assert_exact_payload_parity(singleton_reader.order(:id), "singleton read_attribute in after_find")

    # Finding #1b: partial select omitting server_version raises ActiveModel::MissingAttributeError on fallback path.
    virt_model = syncable_model("VirtModel") { attribute :virtual_tag, :string, default: "v" }
    assert_raises(ActiveModel::MissingAttributeError) do
      InstantRecord.record_payloads(virt_model.select(:id, :title).order(:id))
    end

    # Finding #2: :usec-typed primary_key and server_version keep unformatted Ruby values on rows 1..N.
    ActiveRecord::Schema.define do
      create_table :dt_key_items, id: false, force: true do |t|
        t.datetime :happened_at, null: false
        t.datetime :server_version
        t.string :title
      end
    end
    dt_pk = Class.new(ActiveRecord::Base) do
      self.table_name = "dt_key_items"
      self.primary_key = "happened_at"
      define_singleton_method(:name) { "DtPkItem" }
      include InstantRecord::Syncable
    end
    t1 = Time.utc(2026, 1, 1, 1, 2, 3, 123456)
    t2 = Time.utc(2026, 1, 2, 4, 5, 6, 654321)
    dt_pk.insert_all!([
      { happened_at: t1, server_version: t1, title: "one" },
      { happened_at: t2, server_version: t2, title: "two" }
    ])
    InstantRecord::SyncMetadata.set("#{HLC::RECORD_PREFIX}DtPkItem:#{t2}", "2026-11-28T00:00:00.000002Z-0000-00000000")
    assert_exact_payload_parity(dt_pk.order(:happened_at), "datetime pk and server_version")

    # Finding #3: init_with_attributes, attributes_builder, and reset_callbacks(:find) + custom after_find.
    init_override = syncable_model("InitOverride") do
      def init_with_attributes(attributes, &block)
        super
        write_attribute(:title, "init:#{self[:title]}")
        self
      end
    end
    builder_override = syncable_model("BuilderOverride") do
      def self.attributes_builder
        super
      end
    end
    fired = []
    custom_find = syncable_model("CustomFindOnly") do
      reset_callbacks(:find)
      after_find do
        fired << id
        write_attribute(:title, "found:#{id}")
      end
    end
    assert_exact_payload_parity(init_override.order(:id), "init_with_attributes override")
    refute InstantRecord::PayloadBatch.direct_relation?(builder_override.order(:id))
    assert_exact_payload_parity(builder_override.order(:id), "attributes_builder override")
    refute InstantRecord::PayloadBatch.direct_relation?(custom_find.order(:id))
    fired.clear
    assert_exact_payload_parity(custom_find.order(:id), "reset_callbacks(:find) + custom after_find")
    assert_equal %w[open-0 open-1 open-2 open-0 open-1 open-2], fired

    # Finding #4: PayloadBatch.stamps handles non-String keys, nil, and invalid UTF-8 safely.
    InstantRecord::SyncMetadata.set("123", "num-stamp")
    assert_equal({ "123" => "num-stamp" }, InstantRecord::PayloadBatch.stamps([123]))
    assert_equal({ "123" => "num-stamp" }, InstantRecord::PayloadBatch.stamps([nil, 123]))
    assert_equal({}, InstantRecord::PayloadBatch.stamps([nil]))
    bad_utf8 = "\xFF".dup.force_encoding(Encoding::UTF_8)
    refute InstantRecord::PayloadBatch.send(:plain_sql_string?, bad_utf8)
    assert_equal({}, InstantRecord::PayloadBatch.stamps([bad_utf8]))
  end

  def test_change_stamps_handles_slices_non_integer_ids_relations_and_nil_values
    assert_equal({}, InstantRecord::PayloadBatch.change_stamps([]))

    slice = InstantRecord::PayloadBatch::SLICE
    last_id = slice + 2
    InstantRecord::SyncMetadata.set("#{HLC::CHANGE_PREFIX}1", "s-1")
    InstantRecord::SyncMetadata.set("#{HLC::CHANGE_PREFIX}#{last_id}", "s-last")
    InstantRecord::SyncMetadata.create!(key: "#{HLC::CHANGE_PREFIX}2", value: nil)

    stub = Struct.new(:id)
    int_changes = (1..last_id).map { |i| stub.new(i) }
    stamps = nil
    assert_equal 2, sql { stamps = InstantRecord::PayloadBatch.change_stamps(int_changes) }.size
    assert_equal({ 1 => "s-1", last_id => "s-last" }, stamps)

    # Single integer id and duplicate integer ids
    assert_equal({ 1 => "s-1" }, InstantRecord::PayloadBatch.change_stamps([stub.new(1)]))
    assert_equal({ 1 => "s-1" }, InstantRecord::PayloadBatch.change_stamps([stub.new(1), stub.new(1)]))

    # Non-integer IDs fall back cleanly to PayloadBatch.stamps
    InstantRecord::SyncMetadata.set("#{HLC::CHANGE_PREFIX}abc", "s-abc")
    assert_equal({ "abc" => "s-abc", 1 => "s-1" }, InstantRecord::PayloadBatch.change_stamps([stub.new("abc"), stub.new(1), stub.new(2)]))

    # ActiveRecord::Relation input
    seed(@open, 2)
    rel = InstantRecord::Change.order(:id)
    assert_equal rel.to_a.to_h { |c| [c.id, c.hlc] }, InstantRecord::PayloadBatch.change_stamps(rel)
  end

  # SQLite keeps what it was given in a column of any type, so a row can hold
  # what its column's type does not.
  def test_values_unlike_their_columns_type_are_the_single_payloads
    seed(@open, 1)
    odd = [
      "'2026-02-29 00:00:00.000000'", "'2024-02-29 12:00:00.000001'", "'2026-04-31 01:00:00.000000'", "'2026-01-02 24:00:00.000000'",
      "'2026-01-02 03:04:05'", "'2026-01-02T03:04:05.123456Z'", "'2026-01-02 03:04:05.123456' || char(10)", "'garbage'", "''", "12"
    ]
    odd.each_with_index do |stored, i|
      ActiveRecord::Base.connection.execute(
        "INSERT INTO items (id, title, state, server_version, sync_state, created_at, updated_at) " \
        "VALUES ('z-#{i}', x'6162', 1.5, '#{i.odd? ? i : "odd"}', 'synced', #{stored}, #{stored})"
      )
    end
    assert_exact_payload_parity(@open.order(:id))
    retyped = syncable_model do
      attribute :server_version, :string
      attribute :title, :integer
      attribute :created_at, :string
    end
    assert_exact_payload_parity(retyped.order(:id))
    refute InstantRecord.record_payloads(@open.order(:id)).any? { |payload| payload[:attributes].key?("sync_state") }
  end

  # Nothing sent is a string the query cache will hand out again.
  def test_changing_a_payload_leaves_the_query_cache_as_it_was
    seed(@open, 3)

    ActiveRecord::Base.cache do
      before = InstantRecord.record_payloads(@open.order(:id)).to_json
      InstantRecord.record_payloads(@open.order(:id)).each do |payload|
        payload[:attributes].each_value { |value| value << "changed" if value.is_a?(String) && !value.frozen? }
      end

      assert_equal before, InstantRecord.record_payloads(@open.order(:id)).to_json
    end
  end

  # A driver may hand out strings that can be changed, which the cache keeps.
  def test_a_cached_string_that_can_be_changed_is_copied
    rows = Array.new(2) { |i| [+"open-#{i}", +"title", 1] }
    result = ActiveRecord::Result.new(%w[id title server_version], rows)

    ActiveRecord::Base.cache do
      payload = InstantRecord::PayloadBatch.direct_payloads(@open.all, result).last

      assert_equal({ "id" => "open-1", "title" => "title", "server_version" => 1 }, payload[:attributes])
      refute_same rows[1][1], payload[:attributes]["title"]
      assert_same payload[:id], payload[:attributes]["id"]
    end
    assert_same rows[1][1], InstantRecord::PayloadBatch.direct_payloads(@open.all, result).last[:attributes]["title"]
  end

  def test_a_type_that_answers_for_no_value_is_asked
    seed(@open, 3)
    @open.update_all(owner: nil)
    type = Class.new(ActiveModel::Type::String) { def deserialize(value) = value || "nobody" }
    owned = syncable_model { attribute :owner, type.new }

    assert_exact_payload_parity(owned.order(:id))
    assert_equal ["nobody"], InstantRecord.record_payloads(owned.order(:id)).map { |payload| payload[:attributes]["owner"] }.uniq
  end

  def test_a_selection_without_a_version_raises_what_its_row_does
    seed(@open, 2)
    rows = @open.select(:id, :title).order(:id)
    error = assert_raises(ActiveModel::MissingAttributeError) { InstantRecord.record_payloads(rows) }
    assert_equal assert_raises(ActiveModel::MissingAttributeError) { rows.first[:server_version] }.message, error.message
  end

  # Values hold times as Ruby objects when asked plainly, and as the wire's
  # strings when asked for that. A reader can be asked for both.
  def test_a_row_reader_gives_attributes_and_wire_attributes
    seed(@open, 3)
    plain = @open.order(:id).to_a
    overriding = syncable_model("Overriding") { def attributes = super.merge("extra" => Time.utc(2026)) }.order(:id).to_a

    [%i[attributes wire_attributes], %i[wire_attributes attributes]].each do |order|
      reader = InstantRecord::PayloadBatch::RowReader.new
      order.each do |asked|
        (plain + overriding).each do |row|
          expected = asked == :attributes ? row.attributes : InstantRecord::PayloadBatch.wire_hash(row.attributes)
          assert_equal expected.to_a, reader.public_send(asked, row).to_a
        end
      end
    end
  end

  def test_the_statements_that_read_clocks
    select = %(SELECT "key", "value" FROM "instant_record_sync_metadata" WHERE "key")
    batch = InstantRecord::PayloadBatch

    assert_equal ["#{select} = 'a'"], sql { batch.stamps(%w[a a]) }
    assert_equal ["#{select} IN ('a','b')"], sql { batch.stamps(%w[a b a]) }
    assert_equal ["#{select} = 'hlc_chg:7'"], sql { batch.change_stamps_for_ids([7, 7]) }
    assert_equal ["#{select} IN ('hlc_chg:7','hlc_chg:8')"], sql { batch.change_stamps_for_ids([7, 8, 7]) }
    assert_equal ["#{select} IN ('hlc_chg:-7','hlc_chg:8')"], sql { batch.change_stamps_for_ids([-7, 8]) }
    assert_empty sql { batch.change_stamps_for_ids([]) }
    assert_empty sql { batch.stamps([]) }

    # A key that cannot be written into the statement is bound.
    ["it's", "back\\slash", "nul\0"].each do |key|
      refute(sql { batch.stamps([key, "a"]) }.any? { |statement| statement.include?(key) })
    end
    InstantRecord::SyncMetadata.set("it's", "quoted")
    InstantRecord::SyncMetadata.set("a", "plain")
    assert_equal({ "it's" => "quoted", "a" => "plain" }, batch.stamps(["it's", "a"]))
  end

  def test_clocks_of_changes_are_read_past_the_query_cache
    key = "#{HLC::CHANGE_PREFIX}1"
    InstantRecord::SyncMetadata.set(key, "old")

    ActiveRecord::Base.cache do
      assert_equal({ 1 => "old" }, InstantRecord::PayloadBatch.change_stamps_for_ids([1]))
      ActiveRecord::Base.connection.raw_connection
        .execute("UPDATE instant_record_sync_metadata SET value = 'new' WHERE key = '#{key}'")

      assert_equal({ 1 => "new" }, InstantRecord::PayloadBatch.change_stamps_for_ids([1]))
    end
  end

  def test_sync_window_and_plain_sync_shape_endpoints_use_direct_payload_fast_path
    windowed = syncable_model("FastWindow") { sync_window limit: 4 }
    shaped = syncable_model("FastShape") do
      sync_shape(
        limit: 4,
        roots: -> { where(state: "open") },
        search: ->(term) { where("title LIKE ?", "%#{term}%") },
        lookup: ->(owner) { where(owner: owner).order(:id) }
      )
    end

    InstantRecord.sync(windowed)
    on_server do
      5.times { |i| windowed.create!(id: "w-#{i}", title: "t#{i}", state: "open", owner: "ada", created_at: Time.utc(2026, 11, 20, 12, 0, i), updated_at: Time.utc(2026, 11, 20, 12, 0, i)) }
    end
    HLC.delete_record_hlc("FastWindow", "w-2")
    InstantRecord::SyncMetadata.set("#{HLC::RECORD_PREFIX}FastWindow:w-3", "custom-stamp")

    cursor = { type: "FastWindow", before_created_at: 1.hour.from_now.utc.iso8601(6), before_id: "zzz", limit: 4 }
    win_response = nil
    assert_equal 1, columns_asked(windowed) { assert_equal 1, rows_instantiated(windowed) { win_response = get_body(InstantRecord::RecordsController, :index, **cursor) } }
    assert_equal true, win_response["has_more"]
    assert_equal %w[w-4 w-3 w-2 w-1], win_response["records"].map { |r| r["id"] }
    assert_equal({ "created_at" => windowed.find("w-1").created_at.utc.iso8601(6), "id" => "w-1" }, win_response["next_before"])
    assert_equal "custom-stamp", win_response["records"][1]["hlc"]
    refute win_response["records"][2].key?("hlc")
    expected_win = %w[w-4 w-3 w-2 w-1].map { |id| InstantRecord.record_payload(windowed.find(id)) }
    assert_equal JSON.generate(JSON.parse(expected_win.to_json)), JSON.generate(win_response["records"])

    reset_instant_record_tables!
    InstantRecord.sync(shaped)
    on_server do
      5.times { |i| shaped.create!(id: "s-#{i}", title: "t#{i}", state: "open", owner: "thread-1", created_at: Time.utc(2026, 11, 20, 12, 0, i), updated_at: Time.utc(2026, 11, 20, 12, 0, i)) }
    end

    boot_body = nil
    assert_equal 1, columns_asked(shaped) { assert_equal 1, rows_instantiated(shaped) { boot_body = get_body(InstantRecord::BootstrapsController, :show) } }
    assert_sends_single_payloads(shaped, boot_body["records"], 4)

    shape_cursor = { type: "FastShape", before_created_at: 1.hour.from_now.utc.iso8601(6), before_id: "zzz", limit: 4 }
    page_body = nil
    assert_equal 1, columns_asked(shaped) { assert_equal 1, rows_instantiated(shaped) { page_body = get_body(InstantRecord::RecordsController, :index, **shape_cursor) } }
    assert_equal true, page_body["has_more"]
    assert_equal({ "created_at" => shaped.find("s-1").created_at.utc.iso8601(6), "id" => "s-1" }, page_body["next_before"])
    assert_sends_single_payloads(shaped, page_body["records"], 4)

    search_body = nil
    assert_equal 1, columns_asked(shaped) { assert_equal 1, rows_instantiated(shaped) { search_body = get_body(InstantRecord::RecordsController, :index, type: "FastShape", search: "t", limit: 4) } }
    assert_equal true, search_body["has_more"]
    assert_sends_single_payloads(shaped, search_body["records"], 4)

    lookup_body = nil
    assert_equal 1, columns_asked(shaped) { assert_equal 1, rows_instantiated(shaped) { lookup_body = get_body(InstantRecord::RecordsController, :index, type: "FastShape", lookup: "thread-1") } }
    assert_equal false, lookup_body["has_more"]
    assert_sends_single_payloads(shaped, lookup_body["records"], 5)

    # Direct Ruby SyncShape methods still return ActiveRecord instances.
    shape = shaped.instant_record_sync_shape
    assert shape.bootstrap_records(shaped.all, asker: nil).all? { |r| r.is_a?(shaped) }
    assert shape.page(shaped.all, limit: 2, asker: nil)[:records].all? { |r| r.is_a?(shaped) }
    assert shape.lookup(shaped.all, "thread-1", asker: nil).all? { |r| r.is_a?(shaped) }
  end

  def test_direct_page_boundaries_empty_single_row_exact_limit_and_timezones
    windowed = syncable_model("BoundWindow") { sync_window limit: 2 }
    shaped = syncable_model("BoundShape") { sync_shape limit: 2 }

    [windowed, shaped].each do |model|
      reset_instant_record_tables!
      InstantRecord.sync(model)
      future = 1.hour.from_now.utc.iso8601(6)

      # Empty page
      empty = get_body(InstantRecord::RecordsController, :index, type: model.name, before_created_at: future, before_id: "zzz", limit: 2)
      assert_equal [], empty["records"]
      assert_equal false, empty["has_more"]
      refute empty.key?("next_before")

      # Single-row page (has_more: false)
      t1 = Time.utc(2026, 11, 20, 12, 0, 1, 123456)
      on_server { model.create!(id: "row-1", title: "one", created_at: t1, updated_at: t1) }
      single = get_body(InstantRecord::RecordsController, :index, type: model.name, before_created_at: future, before_id: "zzz", limit: 2)
      assert_equal %w[row-1], single["records"].map { |r| r["id"] }
      assert_equal false, single["has_more"]
      assert_equal({ "created_at" => t1.utc.iso8601(6), "id" => "row-1" }, single["next_before"])

      # Exact limit boundary (2 rows, limit 2 -> has_more: false; limit 1 -> has_more: true)
      t2 = Time.utc(2026, 11, 20, 12, 0, 2, 654321)
      on_server { model.create!(id: "row-2", title: "two", created_at: t2, updated_at: t2) }
      exact = get_body(InstantRecord::RecordsController, :index, type: model.name, before_created_at: future, before_id: "zzz", limit: 2)
      assert_equal %w[row-2 row-1], exact["records"].map { |r| r["id"] }
      assert_equal false, exact["has_more"]
      assert_equal({ "created_at" => t1.utc.iso8601(6), "id" => "row-1" }, exact["next_before"])

      overflow = get_body(InstantRecord::RecordsController, :index, type: model.name, before_created_at: future, before_id: "zzz", limit: 1)
      assert_equal %w[row-2], overflow["records"].map { |r| r["id"] }
      assert_equal true, overflow["has_more"]
      assert_equal({ "created_at" => t2.utc.iso8601(6), "id" => "row-2" }, overflow["next_before"])

      # Non-UTC Time.zone: next_before stays UTC while attributes keep local zone formatting.
      previous_tz_aware = model.time_zone_aware_attributes
      begin
        model.time_zone_aware_attributes = true
        model.reset_column_information
        Time.use_zone("America/New_York") do
          tz_body = get_body(InstantRecord::RecordsController, :index, type: model.name, before_created_at: future, before_id: "zzz", limit: 2)
          assert_equal t1.utc.iso8601(6), tz_body.dig("next_before", "created_at")
          expected = [model.find("row-2"), model.find("row-1")].map { |r| InstantRecord.record_payload(r) }
          assert_equal JSON.generate(JSON.parse(expected.to_json)), JSON.generate(tz_body["records"])
        end
      ensure
        model.time_zone_aware_attributes = previous_tz_aware
        model.reset_column_information
      end
    end
  end

  def test_sync_shape_direct_page_handles_nil_created_at_on_next_before
    ActiveRecord::Migration.suppress_messages do
      ActiveRecord::Schema.define do
        create_table :direct_nullable_items, id: :string, force: true do |t|
          t.string :title
          t.integer :server_version, null: false, default: 0
          t.string :sync_state, null: false, default: "synced"
          t.timestamps null: true
        end
      end
    end

    model = Class.new(ActiveRecord::Base) do
      self.table_name = "direct_nullable_items"
      define_singleton_method(:name) { "DirectNullableShape" }
      include InstantRecord::Syncable
      sync_shape limit: 2, search: ->(_q) { all }
    end
    InstantRecord.sync(model)

    conn = ActiveRecord::Base.connection
    stamped = Time.utc(2026, 11, 20, 12, 0, 0).iso8601(6)
    conn.execute("INSERT INTO direct_nullable_items (id, title, server_version, sync_state, created_at, updated_at) VALUES ('s-1', 'stamped', 1, 'synced', '#{stamped}', '#{stamped}')")
    conn.execute("INSERT INTO direct_nullable_items (id, title, server_version, sync_state, created_at, updated_at) VALUES ('n-1', 'null-1', 1, 'synced', NULL, NULL)")
    conn.execute("INSERT INTO direct_nullable_items (id, title, server_version, sync_state, created_at, updated_at) VALUES ('n-2', 'null-2', 1, 'synced', NULL, NULL)")

    body = nil
    assert_equal 1, columns_asked(model) { assert_equal 1, rows_instantiated(model) { body = get_body(InstantRecord::RecordsController, :index, type: "DirectNullableShape", search: "x", limit: 2) } }
    assert_equal %w[s-1 n-2], body["records"].map { |r| r["id"] }
    assert_equal false, body["has_more"]
    refute body.key?("next_before")
  ensure
    ActiveRecord::Base.connection.drop_table(:direct_nullable_items, if_exists: true)
  end

  def test_page_payloads_rejects_non_positive_limit
    [0, -1, "2", nil].each do |bad|
      err = assert_raises(ArgumentError) do
        InstantRecord::PayloadBatch.page_payloads(@open.order(:id), limit: bad)
      end
      assert_match(/limit must be a positive integer/, err.message)
    end
  end

  def test_direct_read_paths_fall_back_with_exact_parity_for_overrides_callbacks_sti_virtual_and_extensions
    extension = Module.new { def attributes = super.slice("id", "title", "created_at", "server_version").merge("extra" => 1) }
    rel_ext = Module.new do
      define_method(:records) { super().each { |r| r.extend(extension) if r.id.end_with?("-1") } }
    end

    custom_models = {
      "custom attributes" => syncable_model("CustomAttrsShape") do
        sync_shape limit: 3
        def attributes = super.except("owner").merge("extra" => 1)
      end,
      "custom _read_attribute" => syncable_model("CustomReadShape") do
        sync_shape limit: 3
        def _read_attribute(name, &block) = name == "title" ? "overridden" : super
      end,
      "custom created_at reader" => syncable_model("CustomCreatedAtShape") do
        sync_shape limit: 3
        def created_at = Time.utc(2025, 1, 2, 3, 4, 5)
      end,
      "aliased created_at" => syncable_model("AliasedCreatedAtShape") do
        sync_shape limit: 3
        alias_attribute :created_at, :updated_at
      end,
      "after_find callback" => syncable_model("AfterFindShape") do
        sync_shape limit: 3
        after_find { extend(extension) if id.end_with?("-1") }
      end,
      "after_initialize callback" => syncable_model("AfterInitShape") do
        sync_shape limit: 3
        after_initialize { self.title = "init:#{title}" if title }
      end,
      "virtual attribute" => syncable_model("VirtualAttrShape") do
        sync_shape limit: 3
        attribute :virtual_score, :integer, default: 9
      end,
      "extended roots relation" => syncable_model("ExtendedRelShape") do
        sync_shape limit: 3, roots: -> { extending(rel_ext) }, lookup: ->(_id) { extending(rel_ext).order(:id) }
      end
    }

    future = 1.hour.from_now.utc.iso8601(6)
    custom_models.each do |label, model|
      reset_instant_record_tables!
      InstantRecord.sync(model)
      on_server do
        4.times do |i|
          ts = Time.utc(2026, 11, 20, 12, 0, i)
          @open.create!(id: "m-#{i}", title: "t#{i}", state: "open", owner: "ada", created_at: ts, updated_at: ts + 10)
        end
      end

      shape = model.instant_record_sync_shape
      expected_boot = shape.bootstrap_records(model.all, asker: nil).map { |r| InstantRecord.record_payload(r) }
      boot = get_body(InstantRecord::BootstrapsController, :show)
      assert_equal JSON.generate(JSON.parse(expected_boot.to_json)), JSON.generate(boot["records"]), "#{label} bootstrap"

      expected_page = shape.page(model.all, before_at: Time.zone.parse(future), before_id: "zzz", limit: 3, asker: nil)
      page = get_body(InstantRecord::RecordsController, :index, type: model.name, before_created_at: future, before_id: "zzz", limit: 3)
      assert_equal JSON.generate(JSON.parse(expected_page[:records].map { |r| InstantRecord.record_payload(r) }.to_json)), JSON.generate(page["records"]), "#{label} page"
      assert_equal expected_page[:has_more], page["has_more"], "#{label} page has_more"
      assert_equal JSON.parse(expected_page[:next_before].to_json), page["next_before"], "#{label} page next_before"

      expected_lookup = shape.lookup(model.all, "m-1", asker: nil).map { |r| InstantRecord.record_payload(r) }
      lookup = get_body(InstantRecord::RecordsController, :index, type: model.name, id: "m-1")
      assert_equal JSON.generate(JSON.parse(expected_lookup.to_json)), JSON.generate(lookup["records"]), "#{label} lookup"
    end

    # STI model fallback parity
    reset_instant_record_tables!
    sti_base = syncable_model("StiShapeBase") do
      self.inheritance_column = "state"
      sync_shape limit: 3
    end
    sti_sub = Class.new(sti_base) { attribute :extra_tag, :string, default: "sub" }
    sti_base.define_singleton_method(:find_sti_class) { |name| name == "sub" ? sti_sub : sti_base }
    InstantRecord.sync(sti_base)
    on_server do
      3.times { |i| @open.create!(id: "sti-#{i}", title: "t#{i}", state: i.odd? ? "sub" : "base", created_at: Time.utc(2026, 11, 20, 12, 0, i), updated_at: Time.utc(2026, 11, 20, 12, 0, i)) }
    end
    expected_sti = sti_base.instant_record_sync_shape.page(sti_base.all, before_at: Time.zone.parse(future), before_id: "zzz", limit: 2, asker: nil)
    actual_sti = get_body(InstantRecord::RecordsController, :index, type: "StiShapeBase", before_created_at: future, before_id: "zzz", limit: 2)
    assert_equal JSON.generate(JSON.parse(expected_sti[:records].map { |r| InstantRecord.record_payload(r) }.to_json)), JSON.generate(actual_sti["records"])
    assert_equal expected_sti[:has_more], actual_sti["has_more"]
  end

  def test_custom_record_payloads_and_custom_sync_shape_subclasses_bypass_fast_path
    windowed = syncable_model("OverrideWindow") { sync_window limit: 2 }
    shaped = syncable_model("OverrideShape") { sync_shape limit: 2 }
    InstantRecord.sync(windowed, shaped)
    on_server do
      3.times { |i| windowed.create!(id: "ov-#{i}", title: "t#{i}", created_at: Time.utc(2026, 11, 20, 12, 0, i), updated_at: Time.utc(2026, 11, 20, 12, 0, i)) }
    end

    # Custom InstantRecord.record_payloads override is honored on all 4 read paths.
    seen_calls = []
    InstantRecord.singleton_class.class_eval do
      alias_method :_test_orig_record_payloads, :record_payloads
      define_method(:record_payloads) do |records|
        seen_calls << records.class
        _test_orig_record_payloads(records).map { |p| p.merge(custom_tag: "hooked") }
      end
    end
    begin
      future = 1.hour.from_now.utc.iso8601(6)
      win_body = get_body(InstantRecord::RecordsController, :index, type: "OverrideWindow", before_created_at: future, before_id: "zzz", limit: 2)
      shape_page = get_body(InstantRecord::RecordsController, :index, type: "OverrideShape", before_created_at: future, before_id: "zzz", limit: 2)
      shape_lookup = get_body(InstantRecord::RecordsController, :index, type: "OverrideShape", id: "ov-1")
      InstantRecord.sync(shaped)
      shape_boot = get_body(InstantRecord::BootstrapsController, :show)

      [win_body, shape_page, shape_lookup, shape_boot].each do |body|
        refute_empty body["records"]
        assert body["records"].all? { |r| r["custom_tag"] == "hooked" }
      end
      assert_equal [Array, Array, Array, Array], seen_calls
    ensure
      InstantRecord.singleton_class.class_eval do
        remove_method :record_payloads
        alias_method :record_payloads, :_test_orig_record_payloads
        remove_method :_test_orig_record_payloads
      end
    end

    # Custom SyncShape subclass overriding bootstrap_records / page / lookup / expand.
    custom_shape_class = Class.new(InstantRecord::SyncShape) do
      def bootstrap_records(base, asker:) = super.reverse
      def page(base, **opts)
        res = super
        res.merge(records: res[:records].reverse)
      end
      def lookup(base, _id, asker:) = base.order(:id).to_a
    end
    subclassed = syncable_model("SubclassedShape")
    subclassed.instance_variable_set(:@instant_record_sync_shape, custom_shape_class.new(subclassed, limit: 2))
    InstantRecord.sync(subclassed)

    future = 1.hour.from_now.utc.iso8601(6)
    assert_equal %w[ov-1 ov-2], get_body(InstantRecord::BootstrapsController, :show)["records"].map { |r| r["id"] }
    assert_equal %w[ov-1 ov-2], get_body(InstantRecord::RecordsController, :index, type: "SubclassedShape", before_created_at: future, before_id: "zzz", limit: 2)["records"].map { |r| r["id"] }
    assert_equal %w[ov-0 ov-1 ov-2], get_body(InstantRecord::RecordsController, :index, type: "SubclassedShape", id: "ov-1")["records"].map { |r| r["id"] }

    # Custom expand override on a SyncShape instance.
    expand_shape_class = Class.new(InstantRecord::SyncShape) do
      private

      def expand(_base, roots, _asker) = roots.reverse
    end
    subclassed.instance_variable_set(:@instant_record_sync_shape, expand_shape_class.new(subclassed, limit: 2))
    assert_equal %w[ov-1 ov-2], get_body(InstantRecord::BootstrapsController, :show)["records"].map { |r| r["id"] }
    assert_equal %w[ov-1 ov-2], get_body(InstantRecord::RecordsController, :index, type: "SubclassedShape", before_created_at: future, before_id: "zzz", limit: 2)["records"].map { |r| r["id"] }

    # Duck-typed custom shape implementing only bootstrap_records/page/lookup (no *_payloads).
    duck_shape = Object.new
    duck_shape.define_singleton_method(:searchable?) { false }
    duck_shape.define_singleton_method(:fill_descriptor) { |**| nil }
    duck_shape.define_singleton_method(:bootstrap_records) { |base, asker:| base.order(:id).limit(2).to_a }
    duck_shape.define_singleton_method(:lookup) { |base, id, asker:| base.where(id: id).to_a }
    duck_shape.define_singleton_method(:page) do |base, limit:, **|
      rows = base.order(:id).limit((limit || 2).to_i).to_a
      { records: rows, has_more: false, next_before: nil }
    end
    subclassed.instance_variable_set(:@instant_record_sync_shape, duck_shape)
    assert_equal %w[ov-0 ov-1], get_body(InstantRecord::BootstrapsController, :show)["records"].map { |r| r["id"] }
    assert_equal %w[ov-1], get_body(InstantRecord::RecordsController, :index, type: "SubclassedShape", id: "ov-1")["records"].map { |r| r["id"] }
    assert_equal %w[ov-0 ov-1], get_body(InstantRecord::RecordsController, :index, type: "SubclassedShape", before_created_at: future, before_id: "zzz", limit: 2)["records"].map { |r| r["id"] }
  end

  def test_page_payloads_fallbacks_preserve_local_timestamps_and_execute_single_query
    future = 1.hour.from_now.utc.iso8601(6)
    item_selects = ->(statements) { statements.select { |s| s.match?(/\ASELECT .*FROM "items"/i) } }

    # 1. sync_window post-query fallback (virtual attribute + STI) on overflow and non-overflow pages: single SELECT.
    virt_window = syncable_model("VirtWindow") do
      sync_window limit: 2
      attribute :virtual_tag, :string, default: "vt"
    end
    sti_window = syncable_model("StiWindowBase") do
      self.inheritance_column = "state"
      sync_window limit: 2
    end
    sti_sub = Class.new(sti_window) { attribute :sub_flag, :integer, default: 7 }
    sti_window.define_singleton_method(:find_sti_class) { |name| name == "sub" ? sti_sub : sti_window }

    [virt_window, sti_window].each do |model|
      reset_instant_record_tables!
      InstantRecord.sync(model)
      on_server do
        3.times do |i|
          ts = Time.utc(2026, 11, 20, 12, 0, i, 123456)
          @open.create!(id: "pw-#{i}", title: "t#{i}", state: i.odd? ? "sub" : "base", created_at: ts, updated_at: ts)
        end
      end

      { overflow: [2, true, %w[pw-2 pw-1]], exact: [3, false, %w[pw-2 pw-1 pw-0]] }.each do |kind, (lim, expected_more, expected_ids)|
        body = nil
        queries = sql { body = get_body(InstantRecord::RecordsController, :index, type: model.name, before_created_at: future, before_id: "zzz", limit: lim) }
        assert_equal 1, item_selects.call(queries).size, "#{model.name} #{kind} must execute only one SELECT"
        assert_equal expected_ids, body["records"].map { |r| r["id"] }, "#{model.name} #{kind} ids"
        assert_equal expected_more, body["has_more"], "#{model.name} #{kind} has_more"
        last_rec = model.find(expected_ids.last)
        assert_equal({ "created_at" => last_rec.created_at.getutc.iso8601(6), "id" => last_rec.id }, body["next_before"], "#{model.name} #{kind} next_before")
        expected_records = expected_ids.map { |id| InstantRecord.record_payload(model.find(id)) }
        assert_equal JSON.generate(JSON.parse(expected_records.to_json)), JSON.generate(body["records"]), "#{model.name} #{kind} parity"
      end
    end

    # 2. Fallback paths must not mutate last.created_at in place under ActiveRecord.default_timezone = :local.
    reset_instant_record_tables!
    local_window = syncable_model("LocalFallbackWindow") do
      sync_window limit: 2
      attribute :virtual_tag, :string, default: "local"
    end
    local_pre_window = syncable_model("LocalPreFallbackWindow") do
      sync_window limit: 2
      after_find { @seen = true }
    end
    local_shape = syncable_model("LocalIncludeShape") do
      sync_shape limit: 2, include: ->(_roots) { [] }
    end
    on_server do
      3.times do |i|
        ts = Time.utc(2026, 11, 20, 12, 0, i, 250000)
        @open.create!(id: "loc-#{i}", title: "t#{i}", state: "open", created_at: ts, updated_at: ts)
      end
    end

    previous_default_tz = ActiveRecord.default_timezone
    begin
      ActiveRecord.default_timezone = :local
      [local_window, local_pre_window, local_shape].each do |model|
        InstantRecord.sync(model)
        body = nil
        queries = sql { body = get_body(InstantRecord::RecordsController, :index, type: model.name, before_created_at: future, before_id: "zzz", limit: 2) }
        assert_equal 1, item_selects.call(queries).size, "#{model.name} single SELECT under local tz"
        expected_last = InstantRecord.record_payload(model.find("loc-1"))
        assert_equal expected_last[:attributes]["created_at"], body["records"].last.dig("attributes", "created_at"), "#{model.name} must not mutate last.created_at to UTC before serializing"
        assert_equal model.find("loc-1").created_at.getutc.iso8601(6), body.dig("next_before", "created_at"), "#{model.name} next_before must stay UTC"
      end
    ensure
      ActiveRecord.default_timezone = previous_default_tz
    end

    # 3. sync_window pre-query fallback with custom created_at reader: single SELECT and exact cursor parity.
    custom_ts_window = syncable_model("CustomTsWindow") do
      sync_window limit: 2
      def created_at = Time.utc(2025, 2, 3, 4, 5, 6, 789000)
    end
    InstantRecord.sync(custom_ts_window)
    custom_body = nil
    custom_queries = sql { custom_body = get_body(InstantRecord::RecordsController, :index, type: "CustomTsWindow", before_created_at: future, before_id: "zzz", limit: 2) }
    assert_equal 1, item_selects.call(custom_queries).size
    assert_equal "2025-02-03T04:05:06.789000Z", custom_body.dig("next_before", "created_at")

    # 4. sync_shape post-query fallback (virtual attribute) ending on NULL created_at: single SELECT, has_more false, no next_before.
    ActiveRecord::Migration.suppress_messages do
      ActiveRecord::Schema.define do
        create_table :fallback_nullable_items, id: :string, force: true do |t|
          t.string :title
          t.integer :server_version, null: false, default: 0
          t.string :sync_state, null: false, default: "synced"
          t.timestamps null: true
        end
      end
    end

    virt_nullable = Class.new(ActiveRecord::Base) do
      self.table_name = "fallback_nullable_items"
      define_singleton_method(:name) { "VirtNullableShape" }
      include InstantRecord::Syncable
      attribute :virtual_tag, :string, default: "vn"
      sync_shape limit: 2, search: ->(_q) { all }
    end
    InstantRecord.sync(virt_nullable)
    conn = ActiveRecord::Base.connection
    stamped = Time.utc(2026, 11, 20, 12, 0, 0).iso8601(6)
    conn.execute("INSERT INTO fallback_nullable_items (id, title, server_version, sync_state, created_at, updated_at) VALUES ('s-1', 'stamped', 1, 'synced', '#{stamped}', '#{stamped}')")
    conn.execute("INSERT INTO fallback_nullable_items (id, title, server_version, sync_state, created_at, updated_at) VALUES ('n-1', 'null-1', 1, 'synced', NULL, NULL)")
    conn.execute("INSERT INTO fallback_nullable_items (id, title, server_version, sync_state, created_at, updated_at) VALUES ('n-2', 'null-2', 1, 'synced', NULL, NULL)")

    vn_body = nil
    vn_queries = sql { vn_body = get_body(InstantRecord::RecordsController, :index, type: "VirtNullableShape", search: "x", limit: 2) }
    assert_equal 1, vn_queries.count { |s| s.match?(/\ASELECT .*FROM "fallback_nullable_items"/i) }
    assert_equal %w[s-1 n-2], vn_body["records"].map { |r| r["id"] }
    assert_equal %w[vn vn], vn_body["records"].map { |r| r.dig("attributes", "virtual_tag") }
    assert_equal false, vn_body["has_more"]
    refute vn_body.key?("next_before")
  ensure
    ActiveRecord::Base.connection.drop_table(:fallback_nullable_items, if_exists: true)
  end

  private

  def get_body(controller, action, **params)
    app = Struct.new(:config).new(Struct.new(:eager_load).new(true))
    with_rails_application(app) do
      status, _headers, body = controller.action(action).call(Rack::MockRequest.env_for("/?#{Rack::Utils.build_query(params)}"))
      assert_equal 200, status

      json = +""
      body.each { |part| json << part }
      body.close if body.respond_to?(:close)
      JSON.parse(json)
    end
  end

  def assert_exact_payload_parity(records, label = nil)
    materialized = records.is_a?(ActiveRecord::Relation) ? records.spawn.to_a : records
    expected = materialized.map { |r| InstantRecord.record_payload(r) }
    actual = InstantRecord.record_payloads(records)

    assert_equal expected, actual, label
    assert_equal expected.to_json, actual.to_json, label
    expected.zip(actual).each_with_index do |(exp, act), idx|
      assert_equal exp.keys, act.keys, "#{label} row #{idx} top keys"
      assert_equal exp[:id].class, act[:id].class, "#{label} row #{idx} id class"
      assert_equal exp[:version].class, act[:version].class, "#{label} row #{idx} version class"
      assert_equal exp[:attributes].keys, act[:attributes].keys, "#{label} row #{idx} attr keys"
      assert_equal exp[:attributes].values.map(&:class), act[:attributes].values.map(&:class), "#{label} row #{idx} attr value classes"
    end
  end

  # Four rows that belong to another, "parent".
  def children
    model = @open
    model.has_many :children, -> { order(:id) }, anonymous_class: model, foreign_key: :owner
    on_server { model.create!(id: "parent", title: "p", owner: "ada") }
    seed(model, 4, owner: "parent")
  end

  def get(controller, action, **params)
    get_body(controller, action, **params).fetch("records")
  end

  def assert_sends_single_payloads(model, sent, count)
    assert_equal count, sent.size
    expected = sent.map { |record| InstantRecord.record_payload(model.find(record["id"])) }
    assert_equal JSON.generate(JSON.parse(expected.to_json)), JSON.generate(sent)
    assert(sent.all? { |record| HLC.valid?(record["hlc"]) })
  end
end
