# The first screen of the iPhone app: the demos of the website's home page.
# Todo, Chat, Assistant and Auth share one database, so they open over this
# screen. Each teammate's inbox has a database of its own, so the Inbox takes
# this screen's place, and its Demos button leads back.
class DemosScreen < InstantRecord::Native::Screen
  SITE = "https://instant-record.kieranklaassen.com"

  def body
    navigation title: "InstantRecord" do
      list do
        section "Demos" do
          demo "todo", "Todo", "Optimistic writes", "Writes land instantly, and a server-only rule can still reject a title after the phone accepted it."
          demo "chat", "Chat", "Channels and threads", "Channels, direct messages and threads, with replies from server-side users."
          demo "assistant", "Assistant", "Saved conversations", "Ask Rails about your workspace, and pick up any saved conversation later."
          demo "auth", "Auth", "Sessions and permissions", "Sign in as Ada, Ben or Cleo and each one's notes arrive. Sign out, and they leave this phone again."
        end
        section "Inbox" do
          card_words "Inbox", "Shared mailboxes", "Reply offline, then switch teammates to see who gets the conversation in Support or Billing."
          button "Open as…", image: "person" do
            MailDirectory.members.each do |member|
              MailDirectory.inboxes(member).each do |inbox|
                item "#{member.capitalize}, #{inbox.capitalize}", replace: "mailbox", params: { "member" => "#{member}", "inbox" => "#{inbox}" }, image: "inbox"
              end
            end
          end
        end
        section "On the website" do
          web_link "Ship v2: migrations", url: SITE + "/migrate"
          web_link "Console: live ActiveRecord", url: SITE + "/console"
        end
      end
    end
  end

  private

  def demo(screen, name, tag, words)
    row id: screen, link: screen do
      card_words name, tag, words
    end
  end

  def card_words(name, tag, words)
    stack do
      text name, style: "headline"
      text tag, style: "subheadline", tone: "secondary"
      text words, style: "subheadline"
    end
  end
end
