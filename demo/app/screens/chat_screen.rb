# The website's Chat sidebar on a phone: the channels, then the direct
# messages. Each opens its conversation over this screen.
class ChatScreen < InstantRecord::Native::Screen
  def body
    channels = Channel.channels.to_a
    dms = Channel.dms.to_a
    navigation title: "Chat" do
      list refreshable: true do
        text "No channels yet.", tone: "secondary" if channels.empty? && dms.empty?
        unless channels.empty?
          section "Channels" do
            channels.each do |channel|
              row id: channel.id.to_s, link: "channel", params: { "channel" => channel.id.to_s } do
                text "##{channel.name}"
              end
            end
          end
        end
        direct_messages(dms) unless dms.empty?
      end
    end
  end

  private

  def direct_messages(dms)
    names = {}
    ChatUser.all.each { |user| names[user.id.to_s] = user.name }
    section "Direct messages" do
      dms.each do |dm|
        name = names.fetch(dm.dm_user_id.to_s, dm.name)
        row id: dm.id.to_s, link: "channel", params: { "channel" => dm.id.to_s } do
          stack "horizontal" do
            avatar_image name, width: "32"
            text name
          end
        end
      end
    end
  end
end
