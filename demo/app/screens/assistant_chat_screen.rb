# One chat with the Assistant, opened with `chat`. The chat need not exist
# yet: its first question makes it.
class AssistantChatScreen < InstantRecord::Native::Screen
  def body
    access = AssistantAccess.new
    turns = access.turns_of(param("chat"))
    chat = access.chats.find_by(id: param("chat"))
    standings = InstantRecord.write_statuses(turns)
    navigation title: chat ? chat.title : "New chat" do
      scroll(to: turns.empty? ? "" : turns.last.id.to_s) do
        starters if turns.empty?
        turns.each { |turn| exchange(turn, standings[turn.id.to_s]) }
      end.styled("anchor", turns.empty? ? "top" : "bottom")
      bottom do
        field "prompt", label: "Ask about your workspace", multiline: true
        button "Ask", action: "ask", image: "send"
      end
    end
  end

  # "ask" carries what was typed as `prompt`, or the words of a starter.
  def perform(action, args, values)
    AssistantAccess.new.ask(param("chat"), args.fetch("prompt", values.fetch("prompt", ""))) if action == "ask"
  end

  private

  def starters
    text("What are we building?", style: "title").styled("fill-width", "leading")
    ["Inspect my workspace", "Explain offline sync", "Show a Rails query"].each do |words|
      button(words, action: "ask", args: { "prompt" => "#{words}" }).styled("button", "bordered")
    end
  end

  def exchange(turn, standing)
    asked = stack do
      text(turn.prompt, style: "headline").styled("align", "leading")
      if turn.answered?
        text turn.author.to_s, style: "caption", tone: "secondary"
        # A stack's rows are 3 points apart, as a paragraph's lines nearly are.
        AssistantBlocks.of(turn.reply).each { |block| stack { answer(block[0], block[1]) }.styled("padding-top", "8") }
      elsif standing && (standing.returned? || standing.held?)
        write_standing standing.facts
      else
        text turn.sync_state == "synced" ? "Waiting for Rails…" : "Waiting to send", style: "subheadline", tone: "secondary"
      end
      divider
    end
    asked.keyed(turn.id.to_s)
  end

  def answer(kind, words)
    case kind
    when "code"
      # "monospaced" alone sets the digits only, and the words in the reading face.
      card { text(words).styled("design", "monospaced").styled("selectable").styled("fill-width", "leading") }
      copy_button "Copy code", words
    when "ul"
      words.split("\n").each { |item| line "•", item }
    when "ol"
      words.split("\n").each_with_index { |item, index| line "#{index + 1}.", item }
    else
      text(words).styled("align", "leading").styled("selectable")
    end
  end

  def line(mark, words)
    stack "horizontal" do
      # Digits of one width, so the items' words start in one column.
      text(mark, tone: "secondary").styled("monospaced")
      text(words).styled("align", "leading").styled("selectable")
      spacer
    end
  end
end
