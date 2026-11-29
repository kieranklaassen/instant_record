require "test_helper"
# All of Rails's own module, not the part of it Action View loads: the helper
# asks `Rails.application` wherever Rails is.
require "rails"
require "action_view"
require File.expand_path("../app/helpers/instant_record/sync_notices_helper", __dir__)

class SyncNoticesHelperTest < Minitest::Test
  def setup
    reset_instant_record_tables!
    views_path = File.expand_path("../app/views", __dir__)
    lookup = ActionView::LookupContext.new([views_path])
    @view = ActionView::Base.with_empty_template_cache.new(lookup, {}, nil)
    @view.extend(InstantRecord::SyncNoticesHelper)
  end

  def test_renders_hidden_empty_container_when_no_notices
    html = @view.instant_record_sync_notices

    assert_includes html, 'id="instant-record-sync-notices"'
    assert_includes html, 'data-notice-count="0"'
    assert_includes html, "hidden"
    refute_includes html, "ir-sync-notice__btn"
  end

  def test_renders_quarantined_notices_with_diffs_and_action_forms
    conflict = InstantRecord::SyncNotice.record!(
      kind: "conflict",
      record_type: "Note",
      record_id: "n-1",
      operation: "update",
      reason: "Overwritten by a newer server change",
      attempted_changes: { "title" => "Offline <draft>" },
      server_attributes: { "title" => "Server winner" },
      server_version: 3
    )
    rejected = InstantRecord::SyncNotice.record!(
      kind: "rejected",
      record_type: "Issue",
      record_id: "i-2",
      operation: "create",
      reason: "Title is not allowed",
      attempted_changes: { "title" => "reject me" }
    )

    html = @view.instant_record_sync_notices(return_to: "/todo")

    assert_includes html, 'data-notice-count="2"'
    refute_includes html, "hidden>"
    assert_includes html, "Conflict"
    assert_includes html, "Rejected"
    assert_includes html, "Offline &lt;draft&gt;"
    assert_includes html, "Server winner"
    assert_includes html, "Title is not allowed"
    assert_includes html, %(action="/instant_record/sync_notices/#{conflict.id}/retry")
    assert_includes html, %(action="/instant_record/sync_notices/#{conflict.id}/fork")
    assert_includes html, %(action="/instant_record/sync_notices/#{conflict.id}/dismiss")
    assert_includes html, %(action="/instant_record/sync_notices/#{rejected.id}/retry")
    assert_includes html, 'name="return_to" value="/todo"'
  end

  def test_filters_by_record_type_and_supports_custom_mount_path
    InstantRecord::SyncNotice.record!(
      kind: "conflict", record_type: "Note", record_id: "n-1",
      operation: "update", reason: "stale", attempted_changes: { "title" => "a" }
    )
    InstantRecord::SyncNotice.record!(
      kind: "rejected", record_type: "Issue", record_id: "i-1",
      operation: "create", reason: "nope", attempted_changes: { "title" => "b" }
    )

    html = @view.instant_record_sync_notices(record_type: "Issue", mount_path: "/sync")

    assert_includes html, 'data-notice-count="1"'
    assert_includes html, "Issue (create)"
    refute_includes html, "Note (update)"
    assert_includes html, 'action="/sync/sync_notices/'
  end

  # -- How one write stands.

  def test_a_returned_write_shows_its_reason_what_was_written_and_what_can_be_done
    model = syncable_model("Note")
    InstantRecord.sync(model)
    html = in_browser do
      note = model.create!(title: "Offline <draft>", state: "open")
      InstantRecord::Client.apply_results([{ "mutation_id" => InstantRecord::OutboxMutation.sole.id, "status" => "rejected", "reason" => "Too <long>" }])
      @view.instant_record_write_status(InstantRecord.write_status("Note", note.id), amend: %w[title body], mount_path: "/sync/", return_to: "/notes")
    end
    assert_includes html, 'data-write-state="returned"'
    assert_includes html, "Too &lt;long&gt;"
    assert_includes html, "Offline &lt;draft&gt;</textarea>"
    assert_includes html, 'name="overrides[title]"'
    refute_includes html, "overrides[body]", "only what was written is offered"
    %w[amend retry let_go].each { |action| assert_includes html, %(action="/sync/sync_notices/writes/#{action}") }
    assert_includes html, 'name="record_type" value="Note"'
    assert_includes html, 'name="return_to" value="/notes"'
    refute_match(/seen|everyone|others|delivered/i, html)
  ensure
    InstantRecord.sync
  end

  def test_a_settled_write_shows_only_where_asked_and_claims_no_more_than_that_the_server_has_it
    model = syncable_model("Note")
    in_browser do
      note = model.create!(title: "Mine")
      waiting = @view.instant_record_write_status(note.write_status, amend: [:title])
      assert_includes waiting, "Waiting for the server."
      assert_includes waiting, "writes/amend"
      refute_includes waiting, "writes/let_go"

      InstantRecord::Client.apply_results([{ "mutation_id" => InstantRecord::OutboxMutation.sole.id, "status" => "applied", "version" => 1 }])
      quiet = @view.instant_record_write_status(note.write_status)
      assert_includes quiet, "hidden"
      refute_includes quiet, "The server has it."
      shown = @view.instant_record_write_status(note.write_status, settled: true)
      assert_includes shown, "The server has it."
      refute_includes shown, "<form"
    end
  end

  def test_the_server_shows_nothing_for_a_record
    model = syncable_model("Note")
    on_server do
      note = model.create!(title: "Served")
      html = @view.instant_record_write_status(note.write_status, amend: ["title"], settled: true)
      assert_includes html, "hidden"
      refute_includes html, "<form"
    end
  end

  # Spinel refuses the call in a view, and form_with brings the token itself.
  def test_the_partial_asks_for_no_token_by_hand
    refute_includes File.read(File.expand_path("../app/views/instant_record/write_statuses/_write_status.html.erb", __dir__)), "protect_against_forgery?"
  end
end
