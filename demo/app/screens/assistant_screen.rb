# The website's Assistant sidebar on a phone: the saved chats, newest first.
# Each opens over this screen, and so does a new one.
class AssistantScreen < InstantRecord::Native::Screen
  def body
    access = AssistantAccess.new
    chats = access.recent_chats
    navigation title: "Assistant" do
      list refreshable: true do
        text "No chats yet. Start one with the button above.", tone: "secondary" if chats.empty?
        chats.each do |chat|
          row id: chat.id.to_s, link: "assistant_chat", params: { "chat" => chat.id.to_s } do
            text chat.title, lines: 2
            date chat.created_at.utc.iso8601(6), style: "caption", tone: "secondary"
          end
        end
      end
      toolbar do
        button "New chat", link: "assistant_chat", params: { "chat" => access.next_chat_id }, image: "compose", position: "trailing"
      end
    end
  end
end
