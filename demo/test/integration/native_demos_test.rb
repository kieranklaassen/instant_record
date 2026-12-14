require "test_helper"
require "tmpdir"
require_relative "../support/native_phone"

# The other demos as the phone runs them, as native_inbox_test.rb does for the
# Inbox: one database for Todo, Chat, Assistant and Auth, synced as one visitor
# and with Rails' own session cookie.
class NativeDemosTest < ActionDispatch::IntegrationTest
  ENDPOINT = NativePhone::ENDPOINT

  setup do
    @binary = ENV["INSTANT_RECORD_NATIVE_HOST"]&.then { |path| File.expand_path(path) }
    skip "Build the native host (ruby compiled/pipeline/build_native.rb) and set INSTANT_RECORD_NATIVE_HOST to run this." unless @binary && File.executable?(@binary)
    [Issue, Message, Channel, ChatUser, AssistantTurn, AssistantChat, AuthNote].each(&:delete_all)
    @folder = Dir.mktmpdir
    @phones = []
    @phone = phone("visitor-one")
  end

  teardown do
    @phones&.each(&:close)
    FileUtils.remove_entry(@folder) if @folder
  end

  test "the first screen, and every demo behind it, is what this server would draw" do
    Slack::Seeds.apply
    AssistantChat.create!(id: "example", title: "An example", created_at: 2.days.ago)
    AssistantTurn.create!(assistant_chat_id: "example", prompt: "How?", engine: "server", author: "Guide", reply: "So.\n\n- one\n- two\n\n1. a\n2. b\n\n```ruby\nIssue.open\n```")
    AuthNote.seed_demo
    Issue.create!(title: "Open one")
    Issue.create!(title: "Done one", state: "done")
    @phone.sync
    assert load_older("channel" => "dm-bot-max"), "only the server knows that it has no more"

    [
      [DemosScreen, "demos", {}], [TodoScreen, "todo", {}], [ChatScreen, "chat", {}],
      [ChannelScreen, "channel", { "channel" => "dm-bot-max" }], [ChannelScreen, "channel", { "channel" => "none" }],
      [AssistantChatScreen, "assistant_chat", { "chat" => "example" }], [AssistantChatScreen, "assistant_chat", { "chat" => "new" }]
    ].each do |screen, name, params|
      assert_equal JSON.parse(screen.new(params).json), @phone.render(name, params), "#{name} #{params}"
    end
    assert_equal ["Welcome"], notes
  end

  test "an issue written, ticked and deleted offline reaches the server on reconnect" do
    gone = Issue.create!(title: "Old")
    @phone.sync
    @phone.online = false

    @phone.tap("todo", {}, "add", {}, { "title" => "Water the plants ☘" })
    assert_equal ["Water the plants ☘", "Old"], issues
    plants = rows("todo").first["id"]
    @phone.tap("todo", {}, "toggle", { "id" => plants })
    @phone.tap("todo", {}, "delete", { "id" => gone.id })
    @phone.sync
    assert_equal 1, Issue.count
    assert_operator @phone.pending, :>, 0
    assert_equal ["waiting"], find(rows("todo").first, "write").map { |write| write["args"]["state"] }

    @phone.online = true
    @phone.sync

    assert_equal 0, @phone.pending
    assert_empty find(@phone.render("todo", {}), "write").reject { |write| write["args"]["state"] == "settled" }
    assert_equal [[plants, "Water the plants ☘", "done"]], Issue.pluck(:id, :title, :state)
  end

  test "a title the server refuses leaves the list, says why, and is taken once changed" do
    @phone.sync
    @phone.tap("todo", {}, "add", {}, { "title" => "reject me" })
    assert_equal ["reject me"], issues
    @phone.sync

    assert_equal 0, Issue.count
    assert_empty issues
    refused = find(@phone.render("todo", {}), "write").sole
    assert_equal ["returned", "reject me", "title"], [refused["args"]["state"], refused["args"]["wrote:title"], refused["props"]["amend"]]
    assert_includes refused["args"]["reason"], "is not allowed by the server"

    @phone.call("notices", JSON.generate(action: "write_amend", type: "Issue", id: refused["args"]["id"], mutation_id: refused["args"]["mutation"], overrides: { title: "take me" }))
    assert_equal ["take me"], issues
    waiting = find(@phone.render("todo", {}), "write").sole
    assert_equal "waiting", waiting["args"]["state"], "not refused any more, and not sent yet"
    assert_nil waiting["props"]["amend"], "it may be sent while it is being changed"
    @phone.sync

    assert_equal [[refused["args"]["id"], "take me"]], Issue.pluck(:id, :title)
  end

  test "older messages arrive a page at a time, replies among them or not" do
    Channel.create!(id: "general", name: "general", kind: "channel")
    ChatUser.create!(id: "bot-max", name: "Max Baseline", handle: "max", bot: true)
    start = Time.utc(2026, 12, 1)
    parent = Message.create!(channel_id: "general", chat_user_id: "bot-max", body: "Oldest", created_at: start)
    120.times do |n|
      Message.create!(channel_id: "general", chat_user_id: "bot-max", body: "Message #{n}", created_at: start + (n + 1).minutes,
        parent_message_id: (parent.id if n % 10 == 9))
    end
    @phone.sync
    place = { "channel" => "general" }
    assert_equal 45, said(place).size, "five of the newest 50 are replies"

    pages = 0
    while load_older(place)
      pages += 1
      flunk "more and more" if pages > 5
    end

    assert_equal 2, pages
    assert_equal Message.top_level.order(:created_at, :id).pluck(:id), said(place).map { |row| row["id"] }
    assert_includes texts(said(place).first), "12 replies"
    assert_equal 12, texts(@phone.render("channel", place.merge("thread" => parent.id))).grep(/Message/).size
  end

  test "older messages are offered after some of the newest were deleted" do
    Channel.create!(id: "general", name: "general", kind: "channel")
    ChatUser.create!(id: "bot-max", name: "Max Baseline", handle: "max", bot: true)
    60.times { |n| Message.create!(channel_id: "general", chat_user_id: "bot-max", body: "Message #{n}", created_at: Time.utc(2026, 12, 1) + n.minutes) }
    @phone.sync
    Message.order(:created_at).last(5).each(&:destroy!)
    @phone.sync
    place = { "channel" => "general" }
    assert_equal 45, said(place).size

    assert load_older(place)

    assert_equal 55, said(place).size
    assert_not load_older(place)
  end

  test "a message and a reply written on the phone reach the server as the visitor's, and the answer comes back" do
    Slack::Seeds.apply
    @phone.sync
    place = { "channel" => "dm-bot-max" }
    @phone.tap("channel", place, "send", {}, { "body" => "Hello Max" })
    assert_includes texts(@phone.render("channel", place)), "Waiting to send"
    perform_enqueued_jobs { @phone.sync }
    @phone.sync

    sent = Message.find_by!(body: "Hello Max")
    assert_equal ["dm-bot-max", ChatUser::VISITOR_ID], [sent.channel_id, sent.chat_user_id]
    assert_not_includes texts(@phone.render("channel", place)), "Waiting to send"
    assert_equal Message.top_level.where(channel_id: "dm-bot-max").order(:created_at, :id).pluck(:id), said(place).map { |row| row["id"] }
    assert_equal ["Max Baseline", "bot-max"], [texts(said(place).last).first, Message.find(said(place).last["id"]).chat_user_id], "Max did not answer"

    @phone.tap("channel", place.merge("thread" => sent.id), "send", {}, { "body" => "One more thing" })
    @phone.sync
    assert_equal [sent.id], Message.where(body: "One more thing").pluck(:parent_message_id)
  end

  test "a question is answered by Rails, and no other phone is sent it" do
    @phone.sync
    chat = next_chat
    assert_equal chat, next_chat, "the link changed between two renders"

    @phone.tap("assistant_chat", { "chat" => chat }, "ask", {}, { "prompt" => "Explain offline sync" })
    assert_not_equal chat, next_chat
    assert_includes texts(@phone.render("assistant_chat", { "chat" => chat })), "Waiting to send"
    perform_enqueued_jobs { @phone.sync }
    @phone.sync

    turn = AssistantTurn.sole
    assert_equal [chat, true], [turn.assistant_chat_id, turn.answered?]
    drawn = texts(@phone.render("assistant_chat", { "chat" => chat }))
    assert_includes drawn, turn.author
    assert_equal [chat], rows("assistant").map { |row| row["id"] }

    other = phone("visitor-two")
    other.sync
    assert_empty find(other.render("assistant", {}), "row")
    other.tap("assistant_chat", { "chat" => "theirs" }, "ask", {}, { "prompt" => "Mine alone" })
    other.sync
    @phone.sync
    assert_equal [chat], rows("assistant").map { |row| row["id"] }
  end

  test "each person's notes come and go with the session, and nothing else of the phone's does" do
    AuthNote.seed_demo
    Issue.create!(title: "Stays")
    @phone.sync
    assert_equal ["Welcome"], notes

    hear "native:session.sign_in", "ada"
    2.times { @phone.sync }
    assert_equal ["Ada's draft", "Payroll runs on the 28th", "Team lunch is Thursday", "Welcome"], notes.sort
    assert_includes texts(@phone.render("auth", {})), "Signed in as Ada."

    @phone.tap("todo", {}, "add", {}, { "title" => "Unsent" })
    hear "native:session.sign_in", "ben"
    2.times { @phone.sync }
    assert_equal ["Ben's gift list", "Team lunch is Thursday", "Welcome"], notes.sort
    assert_equal ["Stays", "Unsent"], issues.sort

    @phone.tap("auth", {}, "add", {}, { "title" => "From the phone", "body" => "Hi", "audience" => "everyone" })
    @phone.sync
    assert_equal ["ben", "everyone"], AuthNote.find_by!(title: "From the phone").slice(:owner_id, :audience).values

    hear "native:session.sign_out"
    2.times { @phone.sync }
    assert_equal ["From the phone", "Welcome"], notes.sort
    assert_includes texts(@phone.render("auth", {})), "Signed out."
  end

  # What a notice says is the person's own words, or the note's.
  test "a write that was refused, or never sent, says nothing of itself to the next person" do
    AuthNote.seed_demo
    hear "native:session.sign_in", "ada"
    2.times { @phone.sync }
    @phone.tap("auth", {}, "delete", { "id" => "auth-lunch" })
    assert_includes @phone.sync.last, "Team lunch is Thursday"
    @phone.online = false
    @phone.tap("auth", {}, "add", {}, { "title" => "Ada's own", "body" => "Secret" })
    @phone.sync
    @phone.online = true

    hear "native:session.sign_in", "ben"
    told = @phone.sync.last

    assert_includes told, "records_changed"
    assert_not_includes told, "Ada's own"
    assert_equal "0", @phone.call("cursor").first[/notices=(\d+)/, 1]
    assert_not AuthNote.exists?(title: "Ada's own")
  end

  test "a note that is someone else's comes back after it is deleted" do
    AuthNote.seed_demo
    hear "native:session.sign_in", "ben"
    @phone.sync
    @phone.tap("auth", {}, "delete", { "id" => "auth-welcome" })
    assert_not_includes notes, "Welcome"

    2.times { @phone.sync }

    assert_includes notes, "Welcome"
    assert AuthNote.exists?("auth-welcome")
  end

  private

  def phone(visitor)
    @headers = { "X-Instant-Record-Scope" => visitor }
    @phones << NativePhone.new(@binary, File.join(@folder, "#{visitor}.sqlite3"), self, headers: @headers)
    @phones.last
  end

  # What DemoSession does on the phone: ask the server to change the session,
  # whose cookie this test keeps as the app does, and tell the screen.
  def hear(action, person = nil)
    path = person ? "/auth/session" : "/auth/session/sign_out"
    post path, params: { person: person }.to_json, headers: { "CONTENT_TYPE" => "application/json" }
    assert_response :success
    said = response.parsed_body
    @phone.tap("auth", {}, action, {}, {
      "person" => said.dig("person", "id").to_s, "role" => said.dig("person", "role").to_s, "since" => said["signed_in_at"].to_s,
      "notes_on_server" => said["notes_on_server"].to_s, "notes_for_you" => said["notes_for_you"].to_s
    })
  end

  # What the app does when a `more` comes on screen. False when there is none.
  def load_older(place)
    more = find(@phone.render("channel", place), "more").first or return false
    get "/instant_record/records?#{more["props"]["query"]}", headers: @headers
    assert_response :success
    @phone.call("history", JSON.generate(key: more["id"], response: response.body))
    true
  end

  def find(node, kind) = (node["kind"] == kind ? [node] : []) + node["children"].flat_map { |child| find(child, kind) }
  def texts(node) = find(node, "text").map { |text| text["text"] }
  def rows(screen) = find(@phone.render(screen, {}), "row")
  def issues = rows("todo").map { |row| row["children"].first["text"] }
  def notes = rows("auth").map { |row| row["children"].first["text"] }
  def said(place) = find(@phone.render("channel", place), "row")
  def next_chat = find(@phone.render("assistant", {}), "button").first["params"].fetch("chat")
end
