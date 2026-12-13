require "test_helper"

class TodoScreenTest < ActiveSupport::TestCase
  setup { Issue.delete_all }

  test "lists what is open, newest first, and then what is done" do
    travel_to(2.minutes.ago) { issue("Older") }
    finished = issue("Finished", state: "done")
    issue("Newer")

    assert_equal ["Open (2)", "Done (1)", ""], sections.map(&:text)
    assert_equal ["Newer", "Older"], titles(sections.first)
    assert_equal ["Finished"], titles(sections.second)
    assert_equal finished.id, rows(sections.second).first.id
  end

  test "a line says in words whether it is done" do
    issue("Open one")
    issue("Done one", state: "done")

    styles = nodes.select { |node| node.kind == "button" && node.action == "toggle" }.map { |node| node.props["with"].split("\n") }

    assert_includes styles.first, "label Open one, open"
    assert_includes styles.second, "label Done one, done"
    assert_includes styles.second, "strike"
  end

  test "an empty list says so, and has no Done part" do
    assert_equal ["Open (0)", ""], sections.map(&:text)
    assert_equal ["Nothing to do. Add an issue below."], sections.first.children.map(&:text)
  end

  test "adds an open issue from what was typed, and nothing from blanks" do
    screen.perform("add", {}, { "title" => "  Water the plants " })
    screen.perform("add", {}, { "title" => "   " })
    screen.perform("add", {}, {})

    assert_equal [["Water the plants", "open"]], Issue.pluck(:title, :state)
  end

  test "a tap finishes an issue and another opens it again" do
    plants = issue("Plants")

    screen.perform("toggle", { "id" => plants.id }, {})
    assert_equal "done", plants.reload.state
    screen.perform("toggle", { "id" => plants.id }, {})
    assert_equal "open", plants.reload.state
  end

  test "a swipe deletes, and an id that is not there does nothing" do
    plants = issue("Plants")

    %w[toggle delete].each { |action| screen.perform(action, { "id" => "missing" }, {}) }
    screen.perform("delete", {}, {})
    assert Issue.exists?(plants.id)
    screen.perform("delete", { "id" => plants.id }, {})
    assert_not Issue.exists?(plants.id)
  end

  test "a render asks the database the same number of questions however many issues there are" do
    2.times { |n| issue("Few #{n}") }
    queries { screen.render }
    few = queries { screen.render }
    18.times { |n| issue("Many #{n}") }

    assert_equal few, queries { screen.render }
  end

  private

  def screen = TodoScreen.new
  def issue(title, state: "open") = Issue.create!(title: title, state: state)
  def nodes(node = screen.render) = [node] + node.children.flat_map { |child| nodes(child) }
  def sections = nodes.select { |node| node.kind == "section" }
  def rows(section) = section.children.select { |node| node.kind == "row" }
  def titles(section) = rows(section).map { |row| row.children.first.text }

  def queries(&block)
    asked = 0
    counter = ->(*, payload) { asked += 1 unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
    asked
  end
end
