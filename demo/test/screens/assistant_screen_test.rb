require "test_helper"

class AssistantScreenTest < ActiveSupport::TestCase
  setup { [AssistantTurn, AssistantChat].each(&:delete_all) }

  test "lists the chats newest first, and no other visitor's" do
    travel_to(2.minutes.ago) { AssistantChat.create!(id: "example", title: "An example") }
    AssistantChat.create!(id: "mine", title: "Mine", visitor_id: "screens")
    AssistantChat.create!(id: "theirs", title: "Theirs", visitor_id: "someone")

    rows = nodes.select { |node| node.kind == "row" }

    assert_equal %w[mine example], rows.map(&:id)
    assert_equal ["assistant_chat", { "chat" => "mine" }], [rows.first.props["link"], rows.first.link_params]
  end

  test "a new chat opens over the list with an id no chat has" do
    button = nodes.find { |node| node.kind == "button" }

    assert_equal ["New chat", "assistant_chat", "trailing"], [button.text, button.props["link"], button.props["position"]]
    assert_not AssistantChat.exists?(button.link_params.fetch("chat"))
    assert_includes nodes.map(&:text), "No chats yet. Start one with the button above."
  end

  private

  def nodes(node = AssistantScreen.new.render) = [node] + node.children.flat_map { |child| nodes(child) }
end
