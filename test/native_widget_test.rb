require "test_helper"

class NativeWidgetTest < ActiveSupport::TestCase
  Widget = InstantRecord::Native::Widget
  SIZES = %w[small medium large extraLarge accessoryCircular accessoryRectangular accessoryInline].freeze

  # Every layout, by one line of Ruby each.
  class GalleryWidgetScreen < InstantRecord::Native::Widget
    LAYOUTS = {
      "stat" => ->(w) { w.stat_tile "Stock", "128", note: "products", icon: "shippingbox" },
      "trend" => ->(w) { w.trend_tile "Sales", "$1,204", "Mon=3\nTue=5\nWed=4\nThu=9" },
      "ring" => ->(w) { w.ring_tile "Read", "72" },
      "list" => ->(w) { w.list_tile "Orders", "Tea=3\nMilk=5\nJam=1\nRice=2", icon: "cart" },
      "countdown" => ->(w) { w.countdown_tile "Launch", "2030-01-01T00:00:00Z" },
      "quote" => ->(w) { w.quote_tile "Less, but better.", author: "Dieter Rams" },
      "weather" => ->(w) { w.weather_tile "Utrecht", "12°", "Cloudy", high: "14°", low: "7°", hours: "14=12°\n15=12°\n16=11°" },
      "event" => ->(w) { w.event_tile "Standup", "2026-11-28T09:00:00Z", place: "Room 2" },
      "streak" => ->(w) { w.streak_tile "Days in a row", "5", days: "1101111" },
      "checklist" => ->(w) { w.checklist_tile "Today", "Milk=done\nTea=\nCall Rae" },
      "two_stat" => ->(w) { w.two_stat_tile "In", "12", "Out", "7" },
      "leaderboard" => ->(w) { w.leaderboard_tile "Top", "Rae=120\nSam=90\nJo=80\nKit=70" },
      "profile" => ->(w) { w.profile_tile "Rae Stone", role: "Support", note: "On call" },
      "battery" => ->(w) { w.battery_tile "Phone", "64" },
      "pie" => ->(w) { w.pie_tile "Spent", "Rent=900\nFood=400\nFun=120" },
      "timer" => ->(w) { w.timer_tile "Focus", "2026-11-28T09:00:00Z", note: "Writing" },
      "bars" => ->(w) { w.bars_tile "Habits", "Read=40\nWrite=70\nRun=10" },
      "month" => ->(w) { w.month_tile "November", days: "30", starts: "6", today: "28", marked: "3,12" },
      "goal" => ->(w) { w.goal_tile "Saved", "450", "1000", unit: "euro" },
      "ticker" => ->(w) { w.ticker_tile "TEA", "41.20", "-1.3%", points: "1=40\n2=43\n3=41" },
      "status" => ->(w) { w.status_tile "Systems", "API=ok\nMail=slow\nJobs=down" },
      "number" => ->(w) { w.number_tile "42", label: "unread" },
      "link" => ->(w) { w.link_tile "New order", "page:/orders/new", params: { "from" => "widget" } },
      "table" => ->(w) { w.table_tile "Hours", "Day", "Open", "Mon=8:00\nTue=9:30" }
    }.freeze

    def body = LAYOUTS.fetch(param("layout")).call(self)
  end

  def tree(layout, size)
    JSON.parse(GalleryWidgetScreen.new({ "layout" => layout, "family" => size }).json)
  end

  def drawn(layout, size)
    JSON.parse(Class.new(Widget) { define_method(:body) { layout.call(self) } }.new({ "family" => size }).json)
  end

  def flat(node) = [node] + node["children"].flat_map { |child| flat(child) }
  def words(node) = flat(node).map { |each| each["text"] }.reject(&:empty?)

  test "the gallery has 24 layouts and the tests know each" do
    tiles = Widget.public_instance_methods(false).map(&:to_s).grep(/_tile\z/)
    assert_equal 24, GalleryWidgetScreen::LAYOUTS.size
    GalleryWidgetScreen::LAYOUTS.each_key { |name| assert_includes tiles, "#{name}_tile" }
  end

  GalleryWidgetScreen::LAYOUTS.each_key do |layout|
    test "#{layout} draws something in every size, of elements a widget can draw" do
      known = %w[screen stack spacer text date image gauge progress label shape gradient chart point countdown countup grid divider table line avatar opens backdrop row]
      SIZES.each do |size|
        nodes = flat(tree(layout, size))
        assert_empty nodes.map { |node| node["kind"] }.uniq - known, size
        assert_operator nodes.size, :>, 1, size
        assert nodes.any? { |node| node["text"] != "" || node["props"]["value"] }, "#{size} says nothing"
      end
      refute_equal tree(layout, "small"), tree(layout, "accessoryInline"), "the line above the clock is drawn as a square is"
      refute_includes flat(tree(layout, "accessoryInline")).map { |node| node["kind"] }, "stack", "one line holds no stack"
    end

    test "#{layout} takes empty strings and text of any kind" do
      hostile = "a=b=\"c\"\\\n\n=\n日本語=9e999"
      SIZES.each do |size|
        widget = GalleryWidgetScreen.new({ "family" => size })
        method = widget.method("#{layout}_tile")
        [hostile, ""].each do |given|
          args = method.parameters.select { |kind, _| kind == :req }.map { given }
          keys = method.parameters.select { |kind, name| kind == :key && name != :params }.to_h { |_, name| [name, given] }
          plain = Class.new(Widget) { define_method(:body) { public_send("#{layout}_tile", *args, **keys) } }
          assert_equal "screen", JSON.parse(plain.new({ "family" => size }).json)["kind"]
        end
      end
    end
  end

  test "a row is split at its last equals sign, and a list ends where the size does" do
    assert_equal ["Orders", "Tea", "3", "Milk", "5", "Jam", "1"], words(tree("list", "small")).drop(1)
    assert_includes words(tree("list", "large")), "Rice"
    names = Class.new(Widget) { def body = list_tile("T", "a=b=1\nplain") }
    assert_equal %w[T a=b 1 plain], words(JSON.parse(names.new({}).json))
  end

  test "every layout of rows ends where the size does" do
    rows = (1..12).map { |n| "Row#{n}=#{n}" }.join("\n\n")
    shown = { "small" => 3, "medium" => 3, "large" => 9, "extraLarge" => 9 }
    layouts = {
      "list" => ->(w) { w.list_tile "T", rows },
      "checklist" => ->(w) { w.checklist_tile "T", rows },
      "leaderboard" => ->(w) { w.leaderboard_tile "T", rows },
      "bars" => ->(w) { w.bars_tile "T", rows },
      "status" => ->(w) { w.status_tile "T", rows },
      "table" => ->(w) { w.table_tile "T", "L", "R", rows }
    }
    layouts.each do |name, layout|
      shown.each do |size, room|
        # The line of a table's two names takes the place of a row.
        room -= 1 if name == "table"
        assert_equal (1..room).map { |n| "Row#{n}" }, words(drawn(layout, size)).grep(/\ARow/), "#{name}, #{size}"
      end
      next if name == "checklist"

      assert_equal %w[Row1 Row2], words(drawn(layout, "accessoryRectangular")).grep(/\ARow/), name
      assert_equal ["Row1 1"], words(drawn(layout, "accessoryInline")), name
      assert_equal %w[1 Row1], words(drawn(layout, "accessoryCircular")), name
    end
    assert_equal ["12/12", "T"], words(drawn(layouts["checklist"], "accessoryCircular"))
  end

  test "a layout of rows draws each as its own" do
    ticks = flat(tree("checklist", "small")).select { |node| node["kind"] == "image" }.drop(1)
    assert_equal ["checklist", "Today 1/3", "checkmark.circle.fill", "Milk", "circle", "Tea", "circle", "Call Rae"], words(tree("checklist", "small"))
    assert_equal ["color green", "color secondary", "color secondary"], ticks.map { |node| node["props"]["with"] }
    assert_equal %w[trophy.fill Top 1 Rae 120 2 Sam 90 3 Jo 80], words(tree("leaderboard", "small"))
    bars = flat(tree("bars", "small")).select { |node| node["kind"] == "progress" }
    assert_equal [%w[Read 40 100], %w[Write 70 100], %w[Run 10 100]], bars.map { |node| [node["text"], *node["props"].values_at("value", "total")] }
    assert_equal %w[Systems API ok Mail slow Jobs down], words(tree("status", "small"))
    assert_equal %w[green orange red], flat(tree("status", "small")).filter_map { |node| node["props"]["color"] if node["kind"] == "shape" }
    assert_equal %w[Hours Day Open Mon 8:00 Tue 9:30], words(tree("table", "small"))
  end

  test "tile_rows answers with every row, also those that do not fit" do
    answer = nil
    drawn(->(w) { answer = w.tile_rows("a=1\n\nb\nc=3\nd") }, "small")
    assert_equal %w[a=1 b c=3 d], answer
  end

  test "a share is between none and all, whatever it is given" do
    widget = Widget.new({})
    assert_equal %w[72% 0% 100% 0% 0% 33%], [%w[72 100], %w[-5 100], %w[300 100], ["x", "y"], ["", "0"], %w[1 3]].map { |value, total| widget.tile_percent(value, total) }
  end

  test "a month begins on its weekday and ends on its last day" do
    days = flat(tree("month", "small")).select { |node| node["kind"] == "line" }.map { |line| line["children"].map { |day| day["text"] } }
    assert_equal [" ", " ", " ", " ", " ", " ", "1"], days.first
    assert_equal (1..30).map(&:to_s), days.flatten - [" "]
    assert days.all? { |week| week.size == 7 }
    marked = flat(tree("month", "small")).select { |node| node["props"]["with"].to_s.lines(chomp: true).include?("bold") }.map { |node| node["text"] }
    assert_equal %w[3 12 28], marked
  end

  test "a tap leads where the widget says" do
    opens = flat(tree("link", "small")).find { |node| node["kind"] == "opens" }
    assert_equal "page:/orders/new", opens["props"]["link"]
    assert_equal({ "from" => "widget" }, opens["params"])
  end

  test "without a size it is small, and the lock screen's are told apart" do
    assert_equal "small", Widget.new.tile_size
    refute Widget.new.lock_screen_tile?
    assert Widget.new({ "family" => "accessoryInline" }).lock_screen_tile?
    assert Widget.new({ "family" => "large" }).wide_tile?
  end

  test "a widget is a screen named by its file, and the gem's own class is none" do
    assert_equal "StockWidgetScreen", InstantRecord::Native.class_name("stock_widget")
    assert_instance_of GalleryWidgetScreen, InstantRecord::Native.screen("gallery_widget", { "layout" => "stat" })
    refute_includes InstantRecord::Native.screens, Widget
  end

  test "its layouts are plain Ruby, and are in the compiled app with a type for each" do
    root = File.expand_path("..", __dir__)
    widget_kit_parts = Dir.glob("lib/instant_record/native/widget_kit/*.rb", base: root).sort
    refute_empty widget_kit_parts
    widget_kit_files = ["lib/instant_record/native/widget_kit.rb", *widget_kit_parts]
    source = widget_kit_files.sum("") { |rel| File.read(File.join(root, rel)) }
    assert_no_match(/method_missing|instance_eval|define_method|\bsend\b|public_send/, source)
    if load_vendor
      widget_kit_files.each do |rel|
        assert_includes InstantRecord::Compiler::GemVendor::COPY, rel
      end
    end
    types = File.read(File.join(root, "sig/instant_record/native.rbs"))
    source.scan(/^      def (\w+\??)/).flatten.each do |name|
      # Their block is what they answer with.
      next if %w[tile_frame lock_clock].include?(name)
      assert_match(/def #{Regexp.escape(name)}: /, types)
    end
  end

  test "Widget preserves exact public and private method tables across modular files" do
    expected_public = %i[
      bars_tile battery_tile checklist_tile count_up countdown_tile event_tile
      goal_tile leaderboard_tile link_tile list_tile lock_screen_tile? month_tile
      number_tile pie_tile profile_tile quote_tile ring_tile stat_tile
      status_tile streak_tile table_tile ticker_tile tile_backdrop tile_chart
      tile_columns tile_dot tile_frame tile_head tile_note tile_opens
      tile_percent tile_room tile_rows tile_size tile_value timer_tile
      trend_tile two_stat_tile weather_tile wide_tile?
    ]
    expected_private = %i[
      each_tile_row lock_clock lock_icon lock_rows lock_tile month_day
      row_lines row_mark row_name row_value status_color tile_gauge tile_half
    ]

    assert_equal expected_public, Widget.public_instance_methods(false).sort
    assert_equal expected_private, Widget.private_instance_methods(false).sort
    assert_empty Widget.protected_instance_methods(false)
  end

  private

  def load_vendor = require("instant_record/compiler/gem_vendor") || true
end
