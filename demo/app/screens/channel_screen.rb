# One conversation, a channel or a direct message, opened with `channel`.
# With `thread` as well it is that one message and its replies, as the
# website's page is with ?thread=. The newest message is at the bottom, and
# scrolling up asks the server for older ones.
class ChannelScreen < InstantRecord::Native::Screen
  extend InstantRecord::RuntimeScoped

  def body
    channel = Channel.find_by(id: param("channel"))
    if channel.nil?
      gone "This conversation is not here."
    elsif param("thread").empty?
      conversation(channel)
    else
      parent = parent_in(channel)
      parent.nil? ? gone("This message is not here.") : thread(channel, parent)
    end
  end

  # "send" carries what was typed as `body`. It is written as the visitor,
  # and into the thread when one is open.
  def perform(action, args, values)
    return unless action == "send"
    channel = Channel.find_by(id: param("channel"))
    words = values.fetch("body", "").strip
    return if channel.nil? || words.empty?

    if param("thread").empty?
      Message.create!(channel_id: channel.id, chat_user_id: ChatUser::VISITOR_ID, body: words)
    else
      parent = parent_in(channel)
      Message.create!(channel_id: channel.id, chat_user_id: ChatUser::VISITOR_ID, body: words, parent_message_id: parent.id) if parent
    end
  end

  private

  def gone(words)
    navigation(title: "Chat") { text words, tone: "secondary" }
  end

  def conversation(channel)
    shown = held(Message.top_level.where(channel_id: channel.id))
    replies = reply_counts(channel)
    names = people
    title = channel.dm? ? names.fetch(channel.dm_user_id.to_s, channel.name) : "##{channel.name}"
    navigation title: title do
      conversation_scroll(shown) do
        older = oldest_held(channel)
        more "older:#{channel.id}", query: below(older) if older && older?(channel)
        text "No messages yet.", tone: "secondary" if shown.empty?
        shown.each do |message|
          id = message.id.to_s
          row id: id, link: "channel", params: { "channel" => channel.id.to_s, "thread" => id } do
            said message, names
            count = replies.fetch(id, 0)
            text count == 1 ? "1 reply" : "#{count} replies", style: "caption", tone: "accent" if count > 0
          end
        end
      end
      composer "Message #{title}"
    end
  end

  def thread(channel, parent)
    replies = Message.where(channel_id: channel.id, parent_message_id: parent.id).order(:created_at, :id).to_a
    names = people
    navigation title: "Thread" do
      conversation_scroll(replies) do
        stack { said parent, names }
        divider
        text "No replies yet.", tone: "secondary" if replies.empty?
        replies.each { |reply| stack { said reply, names }.keyed(reply.id.to_s) }
      end
      composer "Reply in thread"
    end
  end

  # It opens at its end and stays there as messages arrive. Someone who reads
  # further up stays where they are, until they send a message of their own.
  def conversation_scroll(messages)
    last = messages.last
    scroll(to: last && last.from_visitor? ? last.id.to_s : "") { yield }.styled("anchor", "bottom")
  end

  def said(message, names)
    name = names.fetch(message.chat_user_id.to_s, "Unknown")
    stack "horizontal" do
      avatar_image name, width: "32"
      text name, style: "headline", lines: 1
      date message.created_at.utc.iso8601(6), style: "caption", tone: "secondary"
      spacer
    end
    text(message.body).styled("align", "leading")
    text "Waiting to send", style: "caption", tone: "secondary" if message.sync_state != "synced"
  end

  def composer(label)
    bottom do
      field "body", label: label, multiline: true
      button "Send", action: "send", image: "send"
    end
  end

  def people
    names = {}
    ChatUser.all.each { |user| names[user.id.to_s] = user.name }
    names
  end

  # A thread hangs off a message of this channel that is no reply itself.
  def parent_in(channel)
    Message.top_level.find_by(id: param("thread"), channel_id: channel.id)
  end

  # How many replies each message of the channel has, by its id.
  def reply_counts(channel)
    Message.where(channel_id: channel.id).where.not(parent_message_id: nil).group(:parent_message_id).count
  end

  # The server counts and pages every message of a channel, replies too, so
  # the next page starts below the oldest one held, reply or not.
  def oldest_held(channel)
    Message.where(channel_id: channel.id).order(:created_at, :id).first
  end

  def below(message)
    "type=Message&partition=" + message.channel_id.to_s + "&before_created_at=" + message.created_at.utc.iso8601(6) + "&before_id=" + message.id.to_s
  end

  # Oldest first. The server shows the newest page, as the website's first
  # render does. The phone shows every page it has loaded.
  server_only do
    def held(messages) = messages.order(created_at: :desc, id: :desc).limit(Message::PAGE_SIZE).to_a.reverse
    def older?(channel) = false
  end

  client_only do
    def held(messages) = messages.order(:created_at, :id).to_a

    # What the last page of older messages said, or before any was asked for,
    # whether the first page came full.
    def older?(channel)
      mark = InstantRecord::SyncMetadata.get("history:older:" + channel.id.to_s)
      return mark == "more" unless mark.nil?
      Message.where(channel_id: channel.id).count >= Message::PAGE_SIZE
    end
  end
end
