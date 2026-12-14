require "test_helper"

class AssistantChatScreenTest < ActiveSupport::TestCase
  setup { [AssistantTurn, AssistantChat].each(&:delete_all) }

  test "the first question makes the chat, titled with its beginning, and later ones add to it" do
    long = "Why " + "very " * 30 + "long?"
    ask "  #{long} "
    ask "And then?"

    assert_equal [["fresh", long[0, 80]]], AssistantChat.pluck(:id, :title)
    assert_equal [long, "And then?"], AssistantTurn.order(:created_at).pluck(:prompt)
    assert_equal [["fresh", "server", "screens"]], AssistantTurn.distinct.pluck(:assistant_chat_id, :engine, :visitor_id)
    assert_equal long[0, 80], title
  end

  test "a blank question, and one with no chat to go to, ask nothing" do
    ask "   "
    AssistantChatScreen.new({}).perform("ask", {}, { "prompt" => "Hello" })

    assert_equal 0, AssistantChat.count + AssistantTurn.count
  end

  test "an empty chat offers starters, which ask their own words" do
    starters = found("button").select { |button| button.args.key?("prompt") }
    assert_equal ["Inspect my workspace", "Explain offline sync", "Show a Rails query"], starters.map(&:text)
    assert_equal "New chat", title

    screen.perform("ask", starters.second.args, { "prompt" => "half typed" })

    assert_equal ["Explain offline sync"], AssistantTurn.pluck(:prompt)
    assert_empty found("button").select { |button| button.args.key?("prompt") }
  end

  test "a turn waits for Rails, and then shows who answered and the answer block by block" do
    ask "How?"
    assert_includes texts, "Waiting for Rails…"

    AssistantTurn.sole.update!(author: "Guide", reply: "Like so.\n\n- one\n- two\n\n1. first\n2. then\n\n```ruby\nIssue.open\n```")

    assert_not_includes texts, "Waiting for Rails…"
    assert_equal ["How?", "Guide", "Like so.", "•", "one", "•", "two", "1.", "first", "2.", "then", "Issue.open"], texts
    assert_equal ["Issue.open"], found("copy").map { |node| node.props["value"] }
  end

  test "another visitor's chat is not drawn" do
    AssistantChat.create!(id: "fresh", title: "Secret", visitor_id: "someone")
    AssistantTurn.create!(assistant_chat_id: "fresh", prompt: "Secret question", visitor_id: "someone", engine: "server", reply: "Yes")

    assert_empty texts.grep(/Secret/)
    assert_equal "New chat", title
  end

  private

  def screen = AssistantChatScreen.new({ "chat" => "fresh" })
  def ask(words) = screen.perform("ask", {}, { "prompt" => words })
  def title = screen.render.children.first.props["title"]
  def nodes(node = screen.render) = [node] + node.children.flat_map { |child| nodes(child) }
  def found(kind) = nodes.select { |node| node.kind == kind }
  def texts = found("text").map(&:text)
end
