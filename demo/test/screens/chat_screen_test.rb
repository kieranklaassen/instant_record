require "test_helper"

class ChatScreenTest < ActiveSupport::TestCase
  setup do
    [Message, Channel, ChatUser].each(&:delete_all)
    ChatUser.create!(id: "bot-max", name: "Max Baseline", handle: "max", bot: true)
  end

  test "lists the channels and then the direct messages, each opening its conversation" do
    Channel.create!(id: "random", name: "random", kind: "channel")
    Channel.create!(id: "general", name: "general", kind: "channel")
    Channel.create!(id: "dm-max", name: "max", kind: "dm", dm_user_id: "bot-max")

    channels, dms = nodes.select { |node| node.kind == "section" }

    assert_equal ["Channels", "Direct messages"], [channels.text, dms.text]
    assert_equal %w[#general #random], channels.children.map { |row| row.children.first.text }
    assert_equal ["Max Baseline"], dms.children.map { |row| row.children.first.children.last.text }
    assert_equal [["channel", { "channel" => "general" }], ["channel", { "channel" => "dm-max" }]],
      [channels, dms].map { |section| section.children.first }.map { |row| [row.props["link"], row.link_params] }
  end

  test "says so when there are no channels" do
    assert_includes nodes.map(&:text), "No channels yet."
  end

  private

  def nodes(node = ChatScreen.new.render) = [node] + node.children.flat_map { |child| nodes(child) }
end
