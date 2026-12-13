require "test_helper"

class ChannelScreenTest < ActiveSupport::TestCase
  setup do
    [Message, Channel, ChatUser].each(&:delete_all)
    ChatUser.create!(id: "you", name: "You", handle: "you")
    ChatUser.create!(id: "bot-max", name: "Max Baseline", handle: "max", bot: true)
    Channel.create!(id: "general", name: "general", kind: "channel")
    Channel.create!(id: "random", name: "random", kind: "channel")
    Channel.create!(id: "dm-max", name: "max", kind: "dm", dm_user_id: "bot-max")
    @now = Time.utc(2026, 12, 13, 9)
  end

  test "reads oldest first, and counts replies under their message instead of listing them" do
    second = say("general", "Second", minutes: 2)
    first = say("general", "First", minutes: 1)
    say("general", "A reply", minutes: 3, parent: first)
    say("random", "Elsewhere")

    assert_equal [first.id, second.id], rows(at("general")).map(&:id)
    assert_equal [["1 reply"], []], rows(at("general")).map { |row| texts(row).grep(/repl/) }
    say("general", "Another", minutes: 4, parent: first)
    assert_equal ["2 replies"], texts(rows(at("general")).first).grep(/repl/)
  end

  test "a message opens its thread, in the same screen" do
    message = say("general", "Hello")
    row = rows(at("general")).first

    assert_equal ["channel", { "channel" => "general", "thread" => message.id }], [row.props["link"], row.link_params]
    assert_equal "Thread", title(at("general", message.id))
    assert_includes texts(screen(at("general", message.id)).render), "Hello"
    assert_includes texts(screen(at("general", message.id)).render), "No replies yet."
  end

  test "a channel is titled by its name, and a direct message by the other person's" do
    assert_equal ["#general", "Max Baseline"], [title(at("general")), title(at("dm-max"))]
  end

  test "what is typed is written as the visitor into the open channel, and blanks are not" do
    send_words at("general"), "  Hello there "
    send_words at("general"), "   "

    assert_equal [["general", "you", "Hello there", nil]], Message.pluck(:channel_id, :chat_user_id, :body, :parent_message_id)
  end

  test "a reply is written under its message" do
    parent = say("general", "Hello")
    send_words at("general", parent.id), "Hi"

    assert_equal [parent.id], Message.where(body: "Hi").pluck(:parent_message_id)
  end

  test "a thread on another channel's message, or on a reply, takes nothing and says so" do
    elsewhere = say("random", "Elsewhere")
    parent = say("general", "Hello")
    reply = say("general", "Hi", parent: parent)

    [elsewhere.id, reply.id, "missing"].each do |id|
      assert_no_difference(-> { Message.count }) { send_words at("general", id), "Lost" }
      assert_includes texts(screen(at("general", id)).render), "This message is not here."
    end
  end

  test "a channel that does not exist says so and takes no message" do
    assert_no_difference(-> { Message.count }) { send_words at("missing"), "Lost" }
    assert_includes texts(screen(at("missing")).render), "This conversation is not here."
    assert_empty nodes(screen(at("missing")).render).select { |node| node.kind == "field" }
  end

  test "the server shows the newest page and asks for no more" do
    assert_equal Message.instant_record_sync_window.limit, Message::PAGE_SIZE
    (Message::PAGE_SIZE + 2).times { |n| say("general", "Message #{n}", minutes: n) }

    shown = rows(at("general")).flat_map { |row| texts(row).grep(/Message/) }
    assert_equal ["Message 2", "Message 51"], [shown.first, shown.last]
    assert_equal Message::PAGE_SIZE, shown.size
    assert_empty nodes(screen(at("general")).render).select { |node| node.kind == "more" }
  end

  test "it scrolls to a message of one's own and not to someone else's" do
    scroll = -> { nodes(screen(at("general")).render).find { |node| node.kind == "scroll" } }
    mine = say("general", "Mine", by: "you", minutes: 1)
    assert_equal mine.id, scroll.call.props["to"]
    say("general", "Theirs", minutes: 2)
    assert_nil scroll.call.props["to"]
  end

  test "a render asks the database the same number of questions however much was said" do
    2.times { |n| say("general", "Few #{n}") }
    queries { screen(at("general")).render }
    few = queries { screen(at("general")).render }
    18.times { |n| say("general", "Many #{n}") }

    assert_equal few, queries { screen(at("general")).render }
  end

  private

  def at(channel, thread = nil) = { "channel" => channel, "thread" => thread }.compact
  def screen(params) = ChannelScreen.new(params)
  def send_words(params, words) = screen(params).perform("send", {}, { "body" => words })
  def title(params) = screen(params).render.children.first.props["title"]
  def rows(params) = nodes(screen(params).render).select { |node| node.kind == "row" }
  def nodes(node) = [node] + node.children.flat_map { |child| nodes(child) }
  def texts(node) = nodes(node).select { |one| one.kind == "text" }.map(&:text)

  def say(channel, body, by: "bot-max", minutes: 0, parent: nil)
    Message.create!(channel_id: channel, chat_user_id: by, body: body, parent_message_id: parent&.id, created_at: @now + minutes.minutes)
  end

  def queries(&block)
    asked = 0
    counter = ->(*, payload) { asked += 1 unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
    asked
  end
end
