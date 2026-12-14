require "test_helper"

class DemosScreenTest < ActiveSupport::TestCase
  # The website says what the demos are (app/views/home/index.html.erb), and
  # this screen leaves none of them out.
  test "names every demo of the website's home page" do
    page = File.read(Rails.root.join("app/views/home/index.html.erb"))
    demos = page.scan(/class="demo-card.*?<h3>(.*?)</m).flatten.map(&:strip)

    assert_operator demos.size, :>, 5
    demos.each { |demo| assert words.any? { |text| text.start_with?(demo) }, "#{demo} is missing" }
  end

  test "every link names a screen, and the two demos a phone cannot hold open the website" do
    links = found("row").map { |row| row.props["link"] }

    assert_equal %w[todo chat assistant auth], links
    links.each { |name| assert "#{name.camelize}Screen".safe_constantize, "#{name} has no screen" }
    assert_equal %w[/migrate /console], found("web-link").map { |link| URI(link.props["url"]).path }
  end

  test "each teammate is offered the inboxes they may open, in this screen's place" do
    items = found("item")

    assert_equal ["Maya, Support", "Maya, Billing", "Theo, Support", "Jo, Billing"], items.map(&:text)
    assert_equal ["mailbox"], items.map { |item| item.props["replace"] }.uniq
    assert_equal({ "member" => "jo", "inbox" => "billing" }, items.last.link_params)
  end

  private

  def nodes(node = DemosScreen.new.render) = [node] + node.children.flat_map { |child| nodes(child) }
  def found(kind) = nodes.select { |node| node.kind == kind }
  def words = nodes.map(&:text)
end
