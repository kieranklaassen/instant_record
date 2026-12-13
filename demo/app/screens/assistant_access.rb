# What the Assistant's two screens share: the chats and turns there are, and
# asking. Each screen makes one and asks it.
class AssistantAccess
  extend InstantRecord::RuntimeScoped

  NEXT_CHAT = "assistant:next_chat"

  # A question. It is kept here first, and the first of a chat makes the chat
  # with it. Rails answers once it reaches it.
  def ask(chat_id, words)
    prompt = words.strip
    return if chat_id.empty? || prompt.empty?
    own = stamp
    AssistantChat.create!(id: chat_id, title: prompt[0, 80], visitor_id: own) if chats.find_by(id: chat_id).nil?
    AssistantTurn.create!(assistant_chat_id: chat_id, prompt: prompt, engine: "server", visitor_id: own)
  end

  # Newest first.
  def recent_chats = chats.order(created_at: :desc, id: :desc).limit(60).to_a

  # Oldest first.
  def turns_of(chat_id) = turns.where(assistant_chat_id: chat_id).order(:created_at, :id).to_a

  # A phone holds only what Rails chose to send it, and Rails stamps what it
  # sends up with the visitor who asked.
  client_only do
    def chats = AssistantChat.all
    def turns = AssistantTurn.all
    def stamp = nil

    # The id the next chat will have. It is the same from one render to the
    # next, so the link to that chat does not change under a finger, until a
    # chat has it.
    def next_chat_id
      kept = InstantRecord::SyncMetadata.get(NEXT_CHAT)
      return kept.to_s if kept && chats.find_by(id: kept).nil?
      fresh = SecureRandom.uuid
      InstantRecord::SyncMetadata.set(NEXT_CHAT, fresh)
      fresh
    end
  end

  # Drawn on Rails, as tests and the development loop do, the screens are a
  # visitor of their own, who sees no other visitor's chats.
  server_only do
    def chats = AssistantChat.where("visitor_id IS NULL OR visitor_id = ?", stamp)
    def turns = AssistantTurn.where("visitor_id IS NULL OR visitor_id = ?", stamp)
    def stamp = "screens"
    def next_chat_id = SecureRandom.uuid
  end
end
