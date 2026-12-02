require "test_helper"
require "instant_record/inertia"

class InertiaTest < ActiveSupport::TestCase
  FakeRequest = Struct.new(:fullpath, :headers, keyword_init: true)

  test "live props name one event per model on the local channel" do
    issue = Class.new { def self.name = "Issue" }
    live = InstantRecord::Inertia.live_props(mail: issue, counts: [issue, "Comment"])

    assert_equal %i[mail counts], live.keys
    assert_equal [{ channel: { name: "instant_record", type: "local" }, events: ["Issue"] }], live[:mail][:listeners]
    assert_equal %w[Issue Comment], live[:counts][:listeners].first[:events]
    assert_equal 150, live[:mail][:throttle]
  end

  test "live props accept optional partition constraints without changing plain-model shape" do
    mail = Class.new { def self.name = "MailEntry" }
    live = InstantRecord::Inertia.live_props(
      mail: { models: [mail], partitions: { mailbox_id: "support" }, throttle: 50 }
    )

    listener = live[:mail][:listeners].first
    assert_equal ["MailEntry"], listener[:events]
    assert_equal({ name: "instant_record", type: "local", partitions: { "mailbox_id" => ["support"] } }, listener[:channel])
    assert_equal 50, live[:mail][:throttle]
  end

  test "Page builds a full Inertia response with typed props and liveProps matching live_props" do
    req = FakeRequest.new(fullpath: "/email?member=maya&inbox=support", headers: {})
    page = InstantRecord::Inertia::Page.for_request("Email/Inbox", req)
    page.string("member", "maya")
    page.int("count", 3)
    page.bool("composing", false)
    page.strings("inboxes", %w[support billing])
    page.raw("meta", '{"ok":true}')
    page.lazy("people") { '[["maya","support"]]' }
    page.live("mail", "MailEntry") { '{"rows":[]}' }
    page.live_many("counts", %w[MailEntry Issue]) { '{"total":3}' }

    refute page.inertia?
    refute page.partial?

    parsed = JSON.parse(page.json)
    assert_equal "Email/Inbox", parsed["component"]
    assert_equal "/email?member=maya&inbox=support", parsed["url"]
    assert_equal "", parsed["version"]
    assert_equal(
      {
        "errors" => {},
        "member" => "maya",
        "count" => 3,
        "composing" => false,
        "inboxes" => %w[support billing],
        "meta" => { "ok" => true },
        "people" => [["maya", "support"]],
        "mail" => { "rows" => [] },
        "counts" => { "total" => 3 }
      },
      parsed["props"]
    )
    assert_equal(
      InstantRecord::Inertia.live_props(mail: "MailEntry", counts: %w[MailEntry Issue]).as_json,
      parsed["liveProps"]
    )
  end

  test "Page honors X-Inertia-Partial-Component, Partial-Data, and Partial-Except without running skipped blocks" do
    req = FakeRequest.new(
      fullpath: "/email?member=maya&inbox=support",
      headers: {
        "X-Inertia" => "true",
        "X-Inertia-Partial-Component" => "Email/Inbox",
        "X-Inertia-Partial-Data" => "mail, counts",
        "X-Inertia-Partial-Except" => "counts"
      }
    )
    page = InstantRecord::Inertia::Page.for_request("Email/Inbox", req)
    assert page.inertia?
    assert page.partial?

    evaluated = []
    page.string("member", "maya")
    page.lazy("people") { evaluated << "people"; "[]" }
    page.live("mail", "MailEntry") { evaluated << "mail"; '{"rows":[1]}' }
    page.live("thread", "MailEntry") { evaluated << "thread"; '{"id":"t1"}' }
    page.live("counts", "MailEntry") { evaluated << "counts"; "5" }
    page.always_raw("flash", '{"notice":"saved"}')

    assert_equal ["mail"], evaluated
    parsed = JSON.parse(page.json)
    assert_equal %w[errors flash mail], parsed["props"].keys.sort
    assert_equal({ "rows" => [1] }, parsed["props"]["mail"])
    assert_equal({ "notice" => "saved" }, parsed["props"]["flash"])
    assert_equal %w[mail thread counts], parsed["liveProps"].keys
  end

  test "Page ignores partial headers when X-Inertia-Partial-Component does not match" do
    req = FakeRequest.new(
      fullpath: "/email",
      headers: {
        "X-Inertia" => "true",
        "X-Inertia-Partial-Component" => "Other/Page",
        "X-Inertia-Partial-Data" => "mail"
      }
    )
    page = InstantRecord::Inertia::Page.for_request("Email/Inbox", req)
    assert page.inertia?
    refute page.partial?

    page.string("member", "maya")
    page.live("thread", "MailEntry") { '{"id":"t1"}' }

    parsed = JSON.parse(page.json)
    assert_equal %w[errors member thread], parsed["props"].keys.sort
  end

  test "Page escapes control characters, quotes, and backslashes in JSON strings and omits empty liveProps" do
    page = InstantRecord::Inertia::Page.for_request("Test/View", nil, version: "v1")
    page.string("text", "a\"b\\c\nd\re\tf\u0001")

    parsed = JSON.parse(page.json)
    assert_equal "/", parsed["url"]
    assert_equal "v1", parsed["version"]
    assert_equal "a\"b\\c\nd\re\tf\u0001", parsed["props"]["text"]
    refute parsed.key?("liveProps")
  end

  test "Page builds nested JSON objects and arrays with escaping and respects partial reload filters" do
    req = FakeRequest.new(
      fullpath: "/local_pages",
      headers: {
        "X-Inertia" => "true",
        "X-Inertia-Partial-Component" => "local_pages/index",
        "X-Inertia-Partial-Data" => "rows, meta"
      }
    )
    page = InstantRecord::Inertia::Page.for_request("local_pages/index", req)
    skipped_called = false

    page.object("skipped") do |obj|
      skipped_called = true
      obj.string("never", "evaluated")
    end

    page.object("meta") do |meta|
      meta.string("identity", "user:\"1\"\\a\nb")
      meta.int("count", 2)
      meta.bool("ready", true)
      meta.null("error")
      meta.strings("tags", %w[a b])
      meta.array("nested") do |arr|
        arr.string("x")
        arr.int(42)
        arr.bool(false)
        arr.null
        arr.raw('{"raw":true}')
      end
    end

    page.array("rows") do |rows|
      rows.object do |row|
        row.string("key", "page:\"quoted\"")
        row.raw("payload", '{"ok":1}')
        row.object("extra") { |e| e.string("note", "hi\\there") }
      end
      rows.array { |inner| inner.int(1); inner.int(2) }
    end

    refute skipped_called
    parsed = JSON.parse(page.json)
    assert_equal %w[errors meta rows], parsed["props"].keys.sort
    assert_equal(
      {
        "identity" => "user:\"1\"\\a\nb",
        "count" => 2,
        "ready" => true,
        "error" => nil,
        "tags" => %w[a b],
        "nested" => ["x", 42, false, nil, { "raw" => true }]
      },
      parsed["props"]["meta"]
    )
    assert_equal(
      [
        { "key" => "page:\"quoted\"", "payload" => { "ok" => 1 }, "extra" => { "note" => "hi\\there" } },
        [1, 2]
      ],
      parsed["props"]["rows"]
    )
  end
end
