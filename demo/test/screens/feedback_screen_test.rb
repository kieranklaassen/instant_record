require "test_helper"

class FeedbackScreenTest < ActiveSupport::TestCase
  MAYA = { "member" => "maya", "inbox" => "support" }.freeze

  test "the form says who is writing and from which inbox, and holds no notes yet" do
    navigation = FeedbackScreen.new(MAYA).render.children.first
    list, bottom = navigation.children

    assert_equal ["navigation", "Feedback"], [navigation.kind, navigation.props["title"]]
    assert_equal ["Sent with your note"], list.children.map(&:text)
    assert_equal [["From", "maya"], ["Inbox", "support"]], list.children.first.children.map { |line| [line.text, line.props["value"]] }
    assert_equal [["field", "note"], ["button", nil]], bottom.children.map { |node| [node.kind, node.props["name"]] }
    assert_equal "send", bottom.children.last.action
  end

  test "a note is mail from the member to the inbox, shown under the form newest first" do
    send_note " One "
    travel 1.minute
    send_note "Two"

    assert_equal [["maya", "maya@example.test", "One"], ["maya", "maya@example.test", "Two"]],
      MailEntry.where(subject: "Feedback").order(:created_at).pluck(:author, :address, :body)
    assert_equal %w[Two One], notes(MAYA)
    assert_empty notes(MAYA.merge("member" => "theo"))
    assert_empty notes(MAYA.merge("inbox" => "billing"))
  end

  test "only the latest notes are shown" do
    (FeedbackScreen::SHOWN + 2).times { |n| travel_to(n.minutes.from_now) { send_note "Note #{n}" } }

    assert_equal FeedbackScreen::SHOWN, notes(MAYA).size
    assert_equal "Note #{FeedbackScreen::SHOWN + 1}", notes(MAYA).first
  end

  test "nothing is written from blank words, another action, or an inbox that is not the member's" do
    assert_no_difference -> { MailEntry.count } do
      send_note " \n "
      FeedbackScreen.new(MAYA).perform("open", {}, {})
      FeedbackScreen.new(MAYA.merge("member" => "jo")).perform("send", {}, { "note" => "Hi" })
    end
    assert_equal "text", FeedbackScreen.new(MAYA.merge("member" => "jo")).render.children.first.children.first.kind
  end

  private

  def send_note(words) = FeedbackScreen.new(MAYA).perform("send", {}, { "note" => words })

  def notes(place)
    list = FeedbackScreen.new(place).render.children.first.children.first
    list.children.drop(1).flat_map { |section| section.children.map { |row| row.children.first.text } }
  end
end
