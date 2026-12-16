require "test_helper"
require "instant_record/native/vocabulary"

class NativeScreenTest < ActiveSupport::TestCase
  Letter = Struct.new(:id, :from, :subject)

  class LettersScreen < InstantRecord::Native::Screen
    LETTERS = [Letter.new("a1", "Rae", "Night shift"), Letter.new("b2", "Sam", "October invoice")]

    def letters = LETTERS.reject { |letter| self.class.archived.include?(letter.id) }

    def self.archived = (@archived ||= [])

    def body
      navigation title: "Letters" do
        list do
          section "Open" do
            letters.each do |letter|
              row id: letter.id, link: "letter", params: { "id" => letter.id } do
                stack "horizontal" do
                  text letter.from, style: "headline", lines: 1
                  spacer
                end
                text letter.subject
                swipe "Archive", action: "archive", args: { "id" => letter.id }, role: "destructive"
              end
            end
          end
        end
      end
    end

    def perform(action, args, values)
      case action
      when "archive" then self.class.archived << args["id"]
      when "rename" then self.class.archived << values["id"]
      end
    end
  end

  class MenuScreen < InstantRecord::Native::Screen
    def body
      navigation title: "Letters" do
        list refreshable: true
        toolbar do
          button "Boxes", image: "person.crop.circle", position: "leading" do
            item "Inbox", link: "menu", params: { "box" => "inbox" }, image: "tray", selected: param("box") == "inbox"
            item "Sent", replace: "menu", params: { "box" => "sent" }, selected: param("box") == "sent"
            item "Empty", action: "empty", args: { "box" => param("box") }, role: "destructive"
          end
          button "New", action: "compose", position: "trailing"
        end
      end
    end
  end

  class SwiftScreen < InstantRecord::Native::Screen
    def body
      swift "LetterView" do
        prop "subject", "Night \"shift\""
        flag "archived", false
        number "unread", 3
        time "sent", "2026-11-19T06:00:00.000000Z"
        props "replies" do
          LettersScreen::LETTERS.each do |letter|
            record do
              prop "from", letter.from
              props("tags") { record { prop "name", letter.id } }
            end
          end
        end
        props("nobody") { }
      end
    end
  end

  class PartialScreen < InstantRecord::Native::Screen
    def body
      list do
        swift("Banner") { prop "count", "2" }
        row(id: "a1") { text "Rae" }
        swift "Footer"
      end
    end
  end

  class BothScreen < InstantRecord::Native::Screen
    def body
      toolbar { button("Boxes") { item "Inbox", link: "menu", replace: "menu" } }
    end
  end

  class PlacesScreen < InstantRecord::Native::Screen
    def body
      toolbar do
        button "Back", replace: "menu", params: { "box" => "in" }
        button "New", link: "letter"
        button "About", sheet: "about"
        button "Both", link: "letter", sheet: "about" if param("both") == "yes"
      end
    end
  end

  class SheetScreen < InstantRecord::Native::Screen
    def body
      toolbar { button("More") { item "About", sheet: "about", params: { "from" => "menu" } } }
    end
  end

  class ReplyScreen < InstantRecord::Native::Screen
    def body
      bottom do
        field "body", label: "Reply", value: param("draft"), multiline: true
        button "Send", action: "reply"
      end
      more "older:letters", query: "type=Letter&before_id=a1" if param("older") == "yes"
    end
  end

  class TabsScreen < InstantRecord::Native::Screen
    def body
      local_value "tab", "inbox"
      tab_view "tab" do
        tab("Inbox", value: "inbox", image: "tray") { navigation(title: "Inbox") { list { row { text "One" } } } }
        tab("Sent", value: "sent") { navigation(title: "Sent") { text "None" } }
      end
    end
  end

  class EmptyScreen < InstantRecord::Native::Screen
    def body
      list
    end
  end

  class QuotedScreen < InstantRecord::Native::Screen
    def body
      text "She said \"hi\"\n\tthen left \\ café ☕ \u0001"
    end
  end

  # One of each element with words, an action or a part of its own.
  class ElementsScreen < InstantRecord::Native::Screen
    attr_reader :made

    def body
      args = { "id" => "a1" }
      @made = [
        section("Open") { text "in" },
        text("T", style: "s", tone: "t", lines: 2),
        date("D", style: "s", tone: "t"),
        image("I", tone: "t"),
        button("B", action: "a", args: args, role: "r", image: "i", position: "p") { text "in" },
        item("M", action: "a", args: args, link: "l", params: args, image: "i", role: "r", selected: true),
        item("M", replace: "l"),
        item("M", sheet: "l"),
        swipe("S", action: "a", args: args, role: "r", edge: "e", image: "i"),
        swift("V") { prop "in", "x" },
        swift("V"),
        component("C") { prop "in", "x" },
        component("C"),
        web("/w"),
        prop("p", "x"),
        flag("p", true),
        number("p", 3),
        decimal("p", 1.5),
        time("p", "x"),
        field("f", label: "l", value: "v", multiline: true),
        toggle("f", label: "l", on: true, action: "a", args: args),
        toggle("f"),
        slider("f", label: "l", value: "v", action: "a", args: args),
        stepper("f", label: "l", action: "a", args: args),
        picker("f", label: "l", value: "v", action: "a", args: args) { option "in", "v" },
        option("O", "v"),
        date_picker("f", label: "l", value: "v", time: true, action: "a", args: args),
        color_picker("f", label: "l", value: "v", action: "a", args: args),
        progress("P", value: "v"),
        gauge("G", value: "v"),
        labeled("L", image: "i"),
        picture("/u", label: "l", height: "h"),
        share_link("S", url: "/u"),
        video("/u", height: "h"),
        model_3d("/u", label: "l", height: "h"),
        point("P", "v", series: "s"),
        pin("P", latitude: "1", longitude: "2"),
        disclosure("D", name: "n") { text "in" },
        secure_field("f", label: "l"),
        text_editor("f", label: "l", value: "v", height: "h"),
        search_field("f", value: "v", action: "a", args: args),
        confirm("C", title: "t", yes: "y", action: "a", args: args, note: "n", role: "r"),
        popover("P", image: "i") { text "in" },
        empty_state("E", image: "i", note: "n") { text "in" },
        empty_state("E", image: "i"),
        group_box("G") { text "in" },
        labeled_value("L", "v"),
        web_link("W", url: "/u"),
        days_picker("f", label: "l", value: "v", action: "a", args: args),
        paste_button("f", action: "a", args: args),
        photo_picker("f", action: "a", args: args),
        qr_code("Q"),
        audio_player("A", url: "/u"),
        star_rating("f", label: "l", action: "a", args: args),
        avatar_image("A", url: "/u"),
        chip("C", action: "a", args: args, selected: true),
        notice_banner("N"),
        signature_pad("f", action: "a", args: args),
        copy_button("C", "v"),
        carousel_dots("f", "3"),
        reorderable(action: "a", args: args) { text "in" },
        drag_order(action: "a", args: args) { text "in" }
      ]
    end
  end

  # Each of them as kind, text, action, params, args, props and what it holds.
  ELEMENTS = <<~'LINES'
    ["section","Open","",{},{},{},[["text","in"]]]
    ["text","T","",{},{},{"style":"s","tone":"t","lines":"2"},[]]
    ["date","D","",{},{},{"style":"s","tone":"t"},[]]
    ["image","I","",{},{},{"tone":"t"},[]]
    ["button","B","a",{},{"id":"a1"},{"role":"r","image":"i","position":"p"},[["text","in"]]]
    ["item","M","a",{"id":"a1"},{"id":"a1"},{"role":"r","link":"l","image":"i","selected":"true"},[]]
    ["item","M","",{},{},{"replace":"l"},[]]
    ["item","M","",{},{},{"sheet":"l"},[]]
    ["swipe","S","a",{},{"id":"a1"},{"role":"r","edge":"e","image":"i"},[]]
    ["swift","V","",{},{},{},[["prop","x"]]]
    ["swift","V","",{},{},{},[]]
    ["swift","C","",{},{},{},[["prop","x"]]]
    ["swift","C","",{},{},{},[]]
    ["web","/w","",{},{},{},[]]
    ["prop","x","",{},{},{"name":"p","type":"string"},[]]
    ["prop","true","",{},{},{"name":"p","type":"bool"},[]]
    ["prop","3","",{},{},{"name":"p","type":"int"},[]]
    ["prop","1.5","",{},{},{"name":"p","type":"float"},[]]
    ["prop","x","",{},{},{"name":"p","type":"date"},[]]
    ["field","v","",{},{},{"name":"f","label":"l","multiline":"true"},[]]
    ["toggle","l","a",{},{"id":"a1"},{"name":"f","value":"true"},[]]
    ["toggle","","",{},{},{"name":"f","value":"false"},[]]
    ["slider","l","a",{},{"id":"a1"},{"name":"f","value":"v","min":"0","max":"1","step":"0.01"},[]]
    ["stepper","l","a",{},{"id":"a1"},{"name":"f","value":"0","min":"0","max":"100","step":"1"},[]]
    ["picker","l","a",{},{"id":"a1"},{"name":"f","value":"v","style":"menu"},[["option","in"]]]
    ["option","O","",{},{},{"value":"v"},[]]
    ["dates","l","a",{},{"id":"a1"},{"name":"f","value":"v","time":"true"},[]]
    ["colors","l","a",{},{"id":"a1"},{"name":"f","value":"v"},[]]
    ["progress","P","",{},{},{"value":"v","total":"1"},[]]
    ["gauge","G","",{},{},{"value":"v","total":"1"},[]]
    ["label","L","",{},{},{"image":"i"},[]]
    ["picture","","",{},{},{"url":"/u","label":"l","height":"h"},[]]
    ["share","S","",{},{},{"url":"/u"},[]]
    ["video","","",{},{},{"url":"/u","height":"h"},[]]
    ["model","","",{},{},{"url":"/u","label":"l","height":"h"},[]]
    ["point","P","",{},{},{"value":"v","series":"s"},[]]
    ["pin","P","",{},{},{"latitude":"1","longitude":"2"},[]]
    ["disclosure","D","",{},{},{"name":"n"},[["text","in"]]]
    ["secure","l","",{},{},{"name":"f"},[]]
    ["editor","l","",{},{},{"name":"f","value":"v","height":"h"},[]]
    ["search","Search","a",{},{"id":"a1"},{"name":"f","value":"v"},[]]
    ["confirm","C","a",{},{"id":"a1"},{"role":"r","title":"t","yes":"y","note":"n"},[]]
    ["popover","P","",{},{},{"image":"i"},[["text","in"]]]
    ["empty","E","",{},{},{"image":"i","note":"n"},[["text","in"]]]
    ["empty","E","",{},{},{"image":"i"},[]]
    ["group","G","",{},{},{},[["text","in"]]]
    ["labeled","L","",{},{},{"value":"v"},[]]
    ["web-link","W","",{},{},{"url":"/u"},[]]
    ["days","l","a",{},{"id":"a1"},{"name":"f","value":"v"},[]]
    ["paste","","a",{},{"id":"a1"},{"name":"f"},[]]
    ["photo","Choose a photo","a",{},{"id":"a1"},{"name":"f"},[]]
    ["code","Q","",{},{},{"width":"160"},[]]
    ["audio","A","",{},{},{"url":"/u"},[]]
    ["rating","l","a",{},{"id":"a1"},{"name":"f","value":"0"},[]]
    ["avatar","A","",{},{},{"url":"/u","width":"40"},[]]
    ["chip","C","a",{},{"id":"a1"},{"selected":"true"},[]]
    ["banner","N","",{},{},{"image":"info.circle","color":"tint"},[]]
    ["signature","","a",{},{"id":"a1"},{"name":"f","height":"160"},[]]
    ["copy","C","",{},{},{"value":"v"},[]]
    ["dots","Page","",{},{},{"name":"f","count":"3"},[]]
    ["reorder","","a",{},{"id":"a1"},{},[["text","in"]]]
    ["drag-order","","a",{},{"id":"a1"},{"axis":"vertical"},[["text","in"]]]
  LINES

  setup { LettersScreen.archived.clear }

  test "a screen returns its nodes nested in the order the body wrote them" do
    root = LettersScreen.new.render

    assert_equal "screen", root.kind
    navigation = root.children.first
    assert_equal ["navigation", "Letters"], [navigation.kind, navigation.props["title"]]
    section = navigation.children.first.children.first
    assert_equal ["section", "Open"], [section.kind, section.text]
    assert_equal %w[a1 b2], section.children.map(&:id)
    assert_equal %w[stack text swipe], section.children.first.children.map(&:kind)
  end

  test "a row names its record, the screen it opens and that screen's params" do
    row = rows(LettersScreen.new.render).first

    assert_equal "a1", row.id
    assert_equal ["letter", { "id" => "a1" }], [row.props["link"], row.link_params]
    assert_equal ["", {}], [row.action, row.args]
  end

  test "a swipe carries the action the host sends back" do
    swipe = rows(LettersScreen.new.render).first.children.last

    assert_equal ["Archive", "archive", { "id" => "a1" }, "destructive"], [swipe.text, swipe.action, swipe.args, swipe.props["role"]]
  end

  test "the tree is JSON a host can parse" do
    tree = JSON.parse(LettersScreen.new.json)

    row = tree.dig("children", 0, "children", 0, "children", 0, "children", 0)
    assert_equal "row", row["kind"]
    assert_equal "a1", row["id"]
    assert_equal({ "link" => "letter" }, row["props"])
    assert_equal({ "id" => "a1" }, row["params"])
    assert_equal({}, row["args"])
    assert_equal({ "id" => "a1" }, row["children"].last["args"])
    assert_equal({ "kind" => "text", "id" => "", "text" => "Night shift", "action" => "", "params" => {}, "args" => {}, "props" => {}, "children" => [] }, row["children"][1])
  end

  test "quotes, newlines, control characters and non-ASCII text survive" do
    text = JSON.parse(QuotedScreen.new.json).dig("children", 0, "text")

    assert_equal "She said \"hi\"\n\tthen left \\ café ☕ \u0001", text
  end

  test "a list with nothing in it is still a list" do
    list = EmptyScreen.new.render.children.first

    assert_equal "list", list.kind
    assert_empty list.children
  end

  test "a toolbar button says which side of the bar it sits on" do
    menu, plain = toolbar(MenuScreen.new("box" => "inbox"))

    assert_equal ["leading", "person.crop.circle"], [menu.props["position"], menu.props["image"]]
    assert_equal ["trailing", "compose"], [plain.props["position"], plain.action]
    assert_empty plain.children
  end

  test "a button with a block is a menu of items" do
    inbox, sent, empty = toolbar(MenuScreen.new("box" => "sent")).first.children

    assert_equal %w[item item item], [inbox, sent, empty].map(&:kind)
    assert_equal ["Inbox", "menu", { "box" => "inbox" }, "tray"], [inbox.text, inbox.props["link"], inbox.link_params, inbox.props["image"]]
    assert_equal ["empty", { "box" => "sent" }, "destructive"], [empty.action, empty.args, empty.props["role"]]
    assert_nil empty.props["link"]
  end

  test "only the chosen item is selected" do
    inbox, sent, empty = toolbar(MenuScreen.new("box" => "sent")).first.children

    assert_equal [nil, "true", nil], [inbox, sent, empty].map { |item| item.props["selected"] }
    assert_equal({ "replace" => "menu", "selected" => "true" }, JSON.parse(MenuScreen.new("box" => "sent").json).dig("children", 0, "children", 1, "children", 0, "children", 1, "props"))
  end

  test "a list can ask to be refreshed by a pull, and does not by default" do
    assert_equal "true", MenuScreen.new.render.children.first.children.first.props["refresh"]
    assert_nil EmptyScreen.new.render.children.first.props["refresh"]
  end

  test "a screen can be one Swift view, named, with its props" do
    view = SwiftScreen.new.render.children.sole

    assert_equal ["swift", "LetterView"], [view.kind, view.text]
    assert_equal [%w[prop subject], %w[prop archived], %w[prop unread], %w[prop sent], %w[props replies], %w[props nobody]], view.children.map { |node| [node.kind, node.props["name"]] }
    assert_equal ["Night \"shift\"", "false", "3", "2026-11-19T06:00:00.000000Z"], view.children.first(4).map(&:text)
  end

  test "a prop says what type it is, so the host need not guess" do
    view = SwiftScreen.new.render.children.sole

    assert_equal %w[string bool int date], view.children.first(4).map { |node| node.props["type"] }
    assert_equal "true", flagged(true).text
    assert_empty view.children.first.id
  end

  test "a list of props holds records, and a record can hold a list" do
    replies, nobody = SwiftScreen.new.render.children.sole.children.last(2)

    assert_equal %w[record record], replies.children.map(&:kind)
    assert_equal [%w[from Rae], %w[tags]], replies.children.first.children.map { |node| [node.props["name"], node.text].reject(&:empty?) }
    assert_equal "b2", replies.children.last.children.last.children.sole.children.sole.text
    assert_empty nobody.children
  end

  test "the props reach the host as JSON it can read by name" do
    view = JSON.parse(SwiftScreen.new.json).dig("children", 0)

    assert_equal({ "kind" => "prop", "id" => "", "text" => "Night \"shift\"", "action" => "", "params" => {}, "args" => {}, "props" => { "name" => "subject", "type" => "string" }, "children" => [] }, view["children"].first)
    assert_equal %w[Rae Sam], view["children"][4]["children"].map { |record| record["children"].first["text"] }
  end

  test "a Swift view sits among stock elements, with or without props" do
    banner, row, footer = PartialScreen.new.render.children.sole.children

    assert_equal %w[swift row swift], [banner, row, footer].map(&:kind)
    assert_equal ["Banner", "count", "2"], [banner.text, banner.children.sole.props["name"], banner.children.sole.text]
    assert_equal ["Footer", []], [footer.text, footer.children]
  end

  test "an action changes what the next render shows" do
    LettersScreen.new.perform("archive", { "id" => "a1" }, {})

    assert_equal %w[b2], rows(LettersScreen.new.render).map(&:id)
  end

  test "a stack holds a spacer where room is wanted, and text says how many lines it may take" do
    name, room = rows(LettersScreen.new.render).first.children.first.children

    assert_equal ["text", "1", "spacer"], [name.kind, name.props["lines"], room.kind]
    assert_nil rows(LettersScreen.new.render).first.children[1].props["lines"]
  end

  test "a menu item opens a screen over this one or in place of the first, and may not ask for both" do
    inbox, sent = MenuScreen.new.render.children.first.children.last.children.first.children

    assert_equal ["menu", nil], inbox.props.values_at("link", "replace")
    assert_equal [nil, "menu"], sent.props.values_at("link", "replace")
    error = assert_raises(ArgumentError) { BothScreen.new.render }
    assert_match "one of link:, replace: or sheet:", error.message
  end

  test "a button opens a screen in each of the ways a menu item does" do
    back, new, about = PlacesScreen.new.render.children.first.children

    assert_equal ["menu", { "box" => "in" }], [back.props["replace"], back.link_params]
    assert_equal ["letter", nil], new.props.values_at("link", "replace")
    assert_equal ["about", ""], [about.props["sheet"], about.action]
    assert_raises(ArgumentError) { PlacesScreen.new({ "both" => "yes" }).render }
  end

  test "a menu item may bring a screen up as a sheet" do
    about = SheetScreen.new.render.children.first.children.first.children.first

    assert_equal ["about", nil, nil], about.props.values_at("sheet", "link", "replace")
    assert_equal({ "from" => "menu" }, about.link_params)
  end

  test "a bar under the screen holds a field by name and the button that sends it" do
    bar = ReplyScreen.new.render.children.sole
    field, send = bar.children

    assert_equal ["bottom", "field", "button"], [bar.kind, field.kind, send.kind]
    assert_equal({ "name" => "body", "label" => "Reply", "multiline" => "true" }, field.props)
    assert_equal ["", "reply"], [field.text, send.action]
    assert_equal "kept", ReplyScreen.new("draft" => "kept").render.children.sole.children.first.text
  end

  test "a tab view is the system's tab bar over the local value that says which tab is on show" do
    root = TabsScreen.new.render
    tabs = root.children.sole

    assert_equal ["tabs", "tab", "tab inbox"], [tabs.kind, tabs.props["name"], root.props["local"]]
    assert_equal [["Inbox", "inbox", "tray"], ["Sent", "sent", nil]], tabs.children.map { |tab| [tab.text, *tab.props.values_at("value", "image")] }
    assert_equal [["navigation", "Inbox"], ["navigation", "Sent"]], tabs.children.map { |tab| [tab.children.sole.kind, tab.children.sole.props["title"]] }
  end

  test "a list that goes on at the server says what to ask for and the key the answer is kept under" do
    more = ReplyScreen.new("older" => "yes").render.children.last

    assert_equal ["more", "older:letters", "type=Letter&before_id=a1"], [more.kind, more.id, more.props["query"]]
  end

  test "a form's values reach the action beside its args" do
    LettersScreen.new.perform("rename", {}, { "id" => "b2" })

    assert_equal %w[a1], rows(LettersScreen.new.render).map(&:id)
  end

  test "a param holds whatever characters it was given, and one not given is empty" do
    odd = "a\nb/c \"q\" ☕"
    screen = LettersScreen.new("box" => odd)

    assert_equal [odd, ""], [screen.param("box"), screen.param("missing")]
  end

  test "params and args cross to the host as objects, whatever they hold" do
    odd = "a\nb/c \"q\""
    item = JSON.parse(MenuScreen.new("box" => odd).json).dig("children", 0, "children", 1, "children", 0, "children", 2)

    assert_equal({ "box" => odd }, item["args"])
  end

  test "what a host sends becomes strings by name" do
    strings = InstantRecord::Native::Screen.strings(JSON.parse('{"id":"a1","count":3,"gone":null}'))

    assert_equal({ "id" => "a1", "count" => "3", "gone" => "" }, strings)
    assert_equal({}, InstantRecord::Native::Screen.strings(nil))
    assert_equal({}, InstantRecord::Native::Screen.strings("maya/support"))
  end

  test "an action the screen does not know does nothing" do
    assert_nothing_raised { LettersScreen.new.perform("shred", { "id" => "a1" }, {}) }
    assert_nothing_raised { EmptyScreen.new.perform("archive", { "id" => "a1" }, {}) }
    assert_equal 2, rows(LettersScreen.new.render).size
  end

  test "a screen is found by the name its class gives it" do
    screen = InstantRecord::Native.screen("letters", { "box" => "x" })

    assert_instance_of LettersScreen, screen
    assert_equal "x", screen.param("box")
    assert_raises(ArgumentError) { InstantRecord::Native.screen("nowhere") }
  end

  test "a screen's file names its class, and the class names it back" do
    assert_equal "TwoWordsScreen", InstantRecord::Native.class_name("two_words")
    assert_equal "letters", InstantRecord::Native.screen_name(LettersScreen)
    %w[mailbox two_words inbox2 a1_b].each do |name|
      assert_equal name, InstantRecord::Native.underscore(InstantRecord::Native.class_name(name).delete_suffix("Screen"))
    end
  end

  test "a file name the rule cannot turn back is refused, with the rule" do
    %w[a_1 Two two__words _x 1st two-words].each do |name|
      error = assert_raises(ArgumentError) { InstantRecord::Native.class_name(name) }
      assert_match "<name>_screen.rb", error.message
    end
  end

  test "the client forgets what it held in memory about a database that was closed" do
    client = InstantRecord::Client
    client.note_change("Letter", "a1")
    client.unlisted_changes

    client.forget_database

    assert_empty client.changed_records
    client.note_change("Letter", "b2", op: "create", changed_columns: ["subject"], attrs: { "subject" => "Hi" })
    lines = client.changes_notice.split("\n")
    assert_equal "records_changed", lines.first
    assert_equal(
      { "type" => "Letter", "id" => "b2", "op" => "create", "changed_columns" => ["subject"], "attrs" => { "subject" => "Hi" } },
      JSON.parse(lines[1])
    )
  ensure
    client.forget_database
  end

  private

  def flagged(value)
    screen = Class.new(InstantRecord::Native::Screen) { define_method(:body) { flag "on", value } }
    screen.new.render.children.sole
  end

  def toolbar(screen)
    screen.render.children.first.children.last.children
  end

  def rows(root)
    root.children.first.children.first.children.first.children
  end

  class ControlsScreen < InstantRecord::Native::Screen
    def body
      toggle "on", label: "On", on: true, action: "flip"
      picker("sort", value: "a") { option "A", "a" }
      chart(style: "pie") { point "x", "1" }
      map_view { pin "Home", latitude: "1", longitude: "2" }
      button "Buzz", action: "native:haptics.play", args: { "style" => "success" }
    end
  end

  test "controls carry their name, value and action, and holders their parts" do
    toggle, picker, chart, map, button = JSON.parse(ControlsScreen.new.json)["children"]

    assert_equal ["toggle", "On", "flip", { "name" => "on", "value" => "true" }], toggle.values_at("kind", "text", "action", "props")
    assert_equal [["option", "A"]], picker["children"].map { |child| child.values_at("kind", "text") }
    assert_equal({ "value" => "1" }, chart["children"].first["props"])
    assert_equal({ "latitude" => "1", "longitude" => "2" }, map["children"].first["props"])
    assert_equal "native:haptics.play", button["action"]
  end

  test "the app draws every element Ruby has" do
    screen_files = [
      File.expand_path("../lib/instant_record/native/screen.rb", __dir__),
      *Dir[File.expand_path("../lib/instant_record/native/screen/*.rb", __dir__)].sort
    ]
    ruby = screen_files.sum("") { |file| File.read(file) }
    swift = Dir[File.expand_path("../native/ios/InstantRecordNative/Sources/InstantRecordNative/*.swift", __dir__)].sum("") { |file| File.read(file) }
    kinds = ruby.scan(/(?:add|control)\("([a-z-]+)"/).flatten.uniq
    assert_operator kinds.size, :>, 70
    assert_empty kinds.reject { |kind| swift.include?(%("#{kind}")) }
  end

  test "each element holds what it was given, in the order it is written, and is what its method returns" do
    screen = ElementsScreen.new
    elements = screen.render.children

    assert_equal elements.size, screen.made.size
    elements.zip(screen.made) { |element, made| assert_same element, made }
    lines = elements.map do |node|
      [node.kind, node.text, node.action, node.link_params, node.args, node.props, node.children.map { |child| [child.kind, child.text] }].to_json
    end
    assert_equal ELEMENTS.lines(chomp: true), lines
  end

  test "a gesture is one line of the styles, with an action and args of its own" do
    node = InstantRecord::Native::Node.new("card")
    same = node.on_swipe_away("skip", edge: "leading", args: { "id" => "a\"\n1" }, label: "Skip").on_swipe_away("keep", edge: "trailing")

    assert_same node, same
    lines = node.props.fetch("with").split("\n")
    assert_equal 2, lines.size
    skip, keep = lines.map { |line| JSON.parse(line.delete_prefix("gesture ")) }
    assert_equal ["swipe", "skip", "Skip", { "id" => "a\"\n1" }, { "edge" => "leading", "threshold" => "110" }], skip.values_at("kind", "action", "text", "args", "props")
    assert_equal ["keep", {}], keep.values_at("action", "args")
    assert_equal "", node.action
  end

  test "every gesture is one the vocabulary knows" do
    node = InstantRecord::Native::Node.new("card")
    node.on_drag("a").on_swipe_away("a", edge: "top").on_hold("a").on_pinch("a").on_turn("a").on_taps("a").on_pull("a")
    kinds = node.props.fetch("with").split("\n").map { |line| JSON.parse(line.delete_prefix("gesture "))["kind"] }
    assert_equal InstantRecord::Native::Vocabulary::GESTURES, kinds
  end

  test "a pull takes the place of the list's own" do
    node = InstantRecord::Native::Node.new("list")
    node.set("refresh", "true")
    assert_equal "", node.on_pull("more").props.fetch("refresh", "")
  end

  test "an element with no motion is written as it always was" do
    assert_equal '{"kind":"text","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":[]}', InstantRecord::Native::Node.new("text").json
  end

  test "locals are declared on the screen, in no child of it" do
    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        list { local_value "note", "two\nwords" }
        local_value "open"
      end
    end
    tree = JSON.parse(screen.new.json)
    assert_equal({ "local" => "note two words\nopen " }, tree["props"])
    assert_equal [["list", []]], tree["children"].map { |child| child.values_at("kind", "children") }
  end

  test "a local is written by an action" do
    screen = InstantRecord::Native::Screen.new
    assert_equal ["local:set tab a b", "local:toggle open", "local:step page -1 0 4"], [screen.local_set("tab", "a b"), screen.local_toggle("open"), screen.local_step("page", "-1", "0", "4")]
  end

  test "styles keep their order, and a value's line breaks do not make another" do
    node = InstantRecord::Native::Node.new("text").styled("bold").styled("label", "a\nb").styled("padding", "4")
    assert_equal "bold\nlabel a b\npadding 4", node.props["with"]
  end

  test "a grid keeps its default width without an axis prop, and carries axis when given" do
    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        grid { text "A" }
        grid(width: "120", axis: "horizontal") { text "B" }
      end
    end

    vertical, horizontal = screen.new.render.children
    assert_equal ["grid", { "width" => "150" }], [vertical.kind, vertical.props]
    assert_equal ["grid", { "width" => "120", "axis" => "horizontal" }], [horizontal.kind, horizontal.props]
  end

  test "shape_view supports container style alongside container-shape, copyable, border and line-height styles" do
    told = []
    InstantRecord::Native::Vocabulary.watch { |said, _| told << said }
    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        stack do
          shape_view("container", color: "tint", width: "40", height: "40")
            .styled("border", "rectangle red 2")
          text("Order #42")
            .styled("copyable", "Order #42")
            .styled("line-height", "multiple 1.4")
        end.styled("container-shape", "rounded 16")
      end
    end

    stack_node = screen.new.render.children.sole
    shape_node, text_node = stack_node.children
    assert_empty told
    assert_equal "container-shape rounded 16", stack_node.props["with"]
    assert_equal ["shape", { "style" => "container", "color" => "tint", "width" => "40", "height" => "40", "with" => "border rectangle red 2" }], [shape_node.kind, shape_node.props]
    assert_equal "copyable Order #42\nline-height multiple 1.4", text_node.props["with"]
  ensure
    InstantRecord::Native::Vocabulary.unwatch
  end

  test "alert, search_bar, concentric shape_view, mesh_gradient and dialog-icon build their nodes cleanly" do
    told = []
    InstantRecord::Native::Vocabulary.watch { |said, _| told << said }
    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        navigation title: "Catalog" do
          search_bar "q", label: "Search catalog", value: "mug", action: "find", args: { "scope" => "all" }
          alert("Erase", title: "Erase all?", yes: "Erase", action: "erase", args: { "id" => "9" }, note: "Cannot be undone", role: "destructive", cancel: "Keep")
            .styled("dialog-icon", "trash")
          alert("Reset", title: "Reset?", yes: "Reset", action: "reset")
            .styled("dialog-icon")
          shape_view("concentric", color: "tint", width: "40", height: "40")
          mesh_gradient("red orange yellow blue", columns: "2", rows: "2", height: "120")
          mesh_gradient("mint teal", columns: "3", rows: "2", smooth: false)
        end
      end
    end

    nav = screen.new.render.children.sole
    bar, destructive_alert, plain_alert, concentric, smooth_mesh, sharp_mesh = nav.children

    assert_empty told
    assert_equal ["search-bar", "Search catalog", "find", { "scope" => "all" }, { "name" => "q", "value" => "mug" }],
                 [bar.kind, bar.text, bar.action, bar.args, bar.props]
    assert_equal ["alert", "Erase", "erase", { "id" => "9" },
                  { "role" => "destructive", "title" => "Erase all?", "yes" => "Erase", "note" => "Cannot be undone", "cancel" => "Keep", "with" => "dialog-icon trash" }],
                 [destructive_alert.kind, destructive_alert.text, destructive_alert.action, destructive_alert.args, destructive_alert.props]
    assert_equal ["alert", "Reset", "reset", {}, { "title" => "Reset?", "yes" => "Reset", "with" => "dialog-icon" }],
                 [plain_alert.kind, plain_alert.text, plain_alert.action, plain_alert.args, plain_alert.props]
    assert_equal ["shape", { "style" => "concentric", "color" => "tint", "width" => "40", "height" => "40" }],
                 [concentric.kind, concentric.props]
    assert_equal ["mesh", { "colors" => "red orange yellow blue", "columns" => "2", "rows" => "2", "height" => "120" }],
                 [smooth_mesh.kind, smooth_mesh.props]
    assert_equal ["mesh", { "colors" => "mint teal", "columns" => "3", "rows" => "2", "smooth" => "false" }],
                 [sharp_mesh.kind, sharp_mesh.props]
  ensure
    InstantRecord::Native::Vocabulary.unwatch
  end

  test "rename_button, lifecycle actions, input-labels and navigation-document build their nodes cleanly" do
    told = []
    InstantRecord::Native::Vocabulary.watch { |said, _| told << said }
    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        navigation title: "Note" do
          text("Draft")
            .styled("on-appear", "note_opened")
            .styled("on-disappear", "note_closed")
            .styled("on-rename", "start_rename")
            .styled("input-labels", "Draft, Edit Note")
          rename_button
          toolbar do
            rename_button position: "leading"
          end
        end.styled("navigation-document", "https://example.com/notes/1")
      end
    end

    nav = screen.new.render.children.sole
    draft, inline_rename, bar = nav.children
    toolbar_rename = bar.children.sole

    assert_empty told
    assert_equal({ "title" => "Note", "with" => "navigation-document https://example.com/notes/1" }, nav.props)
    assert_equal "on-appear note_opened\non-disappear note_closed\non-rename start_rename\ninput-labels Draft, Edit Note", draft.props["with"]
    assert_equal ["rename", {}], [inline_rename.kind, inline_rename.props]
    assert_equal ["rename", { "position" => "leading" }], [toolbar_rename.kind, toolbar_rename.props]
  ensure
    InstantRecord::Native::Vocabulary.unwatch
  end

  test "outline, scroll target, custom-content, user-activity and transform build their nodes cleanly" do
    told = []
    InstantRecord::Native::Vocabulary.watch { |said, _| told << said }
    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        navigation title: "Tree" do
          outline do
            outline_branch "Mailboxes", id: "mailboxes", image: "tray" do
              outline_branch "Inbox", id: "inbox", image: "inbox"
              outline_branch "Folders", id: "folders" do
                outline_branch "Work", id: "work"
              end
            end
            outline_branch "Archive"
          end
          outline
          scroll { text "Plain" }
          scroll("horizontal", to: "msg-42") do
            text("First").keyed("msg-1")
            text("Target").keyed("msg-42")
          end
          text("Summary")
            .styled("custom-content", "Status: Open")
            .styled("transform", "1 0 0 1 8 -4")
        end.styled("user-activity", "com.example.tree.view Mail Tree")
      end
    end

    nav = screen.new.render.children.sole
    tree, empty_tree, plain_scroll, targeted_scroll, summary = nav.children
    mailboxes, archive = tree.children
    inbox, folders = mailboxes.children
    work = folders.children.sole

    assert_empty told
    assert_equal({ "title" => "Tree", "with" => "user-activity com.example.tree.view Mail Tree" }, nav.props)
    assert_equal ["outline", {}], [tree.kind, tree.props]
    assert_equal ["outline", []], [empty_tree.kind, empty_tree.children]
    assert_equal ["outline-branch", "mailboxes", "Mailboxes", { "image" => "tray" }], [mailboxes.kind, mailboxes.id, mailboxes.text, mailboxes.props]
    assert_equal ["outline-branch", "inbox", "Inbox", { "image" => "inbox" }, []], [inbox.kind, inbox.id, inbox.text, inbox.props, inbox.children]
    assert_equal ["outline-branch", "work", "Work", {}], [work.kind, work.id, work.text, work.props]
    assert_equal ["outline-branch", "", "Archive", {}, []], [archive.kind, archive.id, archive.text, archive.props, archive.children]
    assert_equal ["scroll", { "axis" => "vertical" }], [plain_scroll.kind, plain_scroll.props]
    assert_equal ["scroll", { "axis" => "horizontal", "to" => "msg-42" }], [targeted_scroll.kind, targeted_scroll.props]
    assert_equal %w[msg-1 msg-42], targeted_scroll.children.map(&:id)
    assert_equal "custom-content Status: Open\ntransform 1 0 0 1 8 -4", summary.props["with"]
  ensure
    InstantRecord::Native::Vocabulary.unwatch
  end

  test "split_navigation, dialog suppression, on-hover, on-key-press and on-continue-user-activity build their nodes cleanly" do
    told = []
    InstantRecord::Native::Vocabulary.watch { |said, _| told << said }
    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        local_value "skip_delete", "false"
        split_navigation(visibility: "all") do
          split_sidebar { text "Boxes" }.styled("navigation-split-view-column-width", "- 240 -")
          split_content { text "List" }
          split_detail do
            alert("Erase", title: "Erase all?", yes: "Erase", action: "erase", suppress: "skip_delete", suppress_label: "Don't ask again")
            confirm("Delete", title: "Delete item?", yes: "Delete", action: "delete", suppress: "skip_delete")
            text("Shortcut target")
              .styled("focusable", "true automatic")
              .styled("on-hover", "$hovered")
              .styled("on-hover", "hover_in; hover_out")
              .styled("on-key-press", "return open_selected")
              .styled("on-key-press", "j next_item")
              .styled("on-continue-user-activity", "com.example.letters.view open_handoff")
          end
        end
        split_navigation do
          split_sidebar { text "Only two" }
          split_detail { text "Columns" }
        end
      end
    end

    three_col, two_col = screen.new.render.children
    sidebar, content, detail = three_col.children
    suppressed_alert, suppressed_confirm, target = detail.children

    assert_empty told
    assert_equal ["split-navigation", { "visibility" => "all" }], [three_col.kind, three_col.props]
    assert_equal ["split-sidebar", { "with" => "navigation-split-view-column-width - 240 -" }], [sidebar.kind, sidebar.props]
    assert_equal ["split-content", "List"], [content.kind, content.children.sole.text]
    assert_equal ["split-navigation", {}], [two_col.kind, two_col.props]
    assert_equal %w[split-sidebar split-detail], two_col.children.map(&:kind)

    assert_equal({ "title" => "Erase all?", "yes" => "Erase", "suppress" => "skip_delete", "suppress_label" => "Don't ask again" }, suppressed_alert.props)
    assert_equal({ "title" => "Delete item?", "yes" => "Delete", "suppress" => "skip_delete" }, suppressed_confirm.props)
    assert_equal "focusable true automatic\non-hover $hovered\non-hover hover_in; hover_out\non-key-press return open_selected\non-key-press j next_item\non-continue-user-activity com.example.letters.view open_handoff", target.props["with"]
  ensure
    InstantRecord::Native::Vocabulary.unwatch
  end

  test "canvas, path_shape, inspector, full_screen and on-task produce valid nodes" do
    told = []
    InstantRecord::Native::Vocabulary.watch { |said, _| told << said }

    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        canvas width: "160", height: "80" do
          canvas_rect x: "4", y: "6", width: "40", height: "20", fill: "tint", stroke: "ink", line_width: "2", corner: "6"
          canvas_oval x: "52", y: "6", width: "24", height: "24", stroke: "#112233", line_width: "1.5"
          canvas_line from_x: "4", from_y: "50", to_x: "120", to_y: "50", color: "red", line_width: "2"
          canvas_path "M 90 10 L 110 10 L 100 30 Z", fill: "blue"
        end
        path_shape "M 0 0 L 20 20 Q 30 0 40 20 Z", fill: "tint", stroke: "ink", line_width: "2", width: "40", height: "20"
        inspector presented: "inspecting" do
          text("Main").styled("on-task", "load_once").styled("on-task", "v1; refresh_item")
          inspector_content do
            text "Details"
          end.styled("inspector-column-width", "240 280 360")
        end
        full_screen "Preview", image: "photo", close: "Close" do
          text "Inline cover"
        end
        full_screen "Compose", link: "compose", params: { "draft" => "1" }, presented: "composing"
      end
    end

    canvas_node, path_node, inspector_node, inline_cover, linked_cover = screen.new.render.children

    assert_empty told
    assert_equal ["canvas", { "width" => "160", "height" => "80" }], [canvas_node.kind, canvas_node.props]
    assert_equal %w[canvas-rect canvas-oval canvas-line canvas-path], canvas_node.children.map(&:kind)
    assert_equal({ "x" => "4", "y" => "6", "width" => "40", "height" => "20", "fill" => "tint", "stroke" => "ink", "line_width" => "2", "corner" => "6" }, canvas_node.children[0].props)
    assert_equal({ "x" => "52", "y" => "6", "width" => "24", "height" => "24", "stroke" => "#112233", "line_width" => "1.5" }, canvas_node.children[1].props)
    assert_equal({ "from_x" => "4", "from_y" => "50", "to_x" => "120", "to_y" => "50", "color" => "red", "line_width" => "2" }, canvas_node.children[2].props)
    assert_equal ["M 90 10 L 110 10 L 100 30 Z", { "fill" => "blue", "line_width" => "1" }], [canvas_node.children[3].text, canvas_node.children[3].props]

    assert_equal ["path", "M 0 0 L 20 20 Q 30 0 40 20 Z", { "fill" => "tint", "stroke" => "ink", "line_width" => "2", "width" => "40", "height" => "20" }], [path_node.kind, path_node.text, path_node.props]

    assert_equal ["inspector", { "presented" => "inspecting" }], [inspector_node.kind, inspector_node.props]
    main_text, panel = inspector_node.children
    assert_equal "on-task load_once\non-task v1; refresh_item", main_text.props["with"]
    assert_equal ["inspector-content", { "with" => "inspector-column-width 240 280 360" }], [panel.kind, panel.props]

    assert_equal ["full-screen", "Preview", { "image" => "photo", "close" => "Close" }], [inline_cover.kind, inline_cover.text, inline_cover.props]
    assert_equal ["Inline cover"], inline_cover.children.map(&:text)
    assert_equal ["full-screen", "Compose", { "draft" => "1" }, { "link" => "compose", "presented" => "composing", "close" => "Done" }], [linked_cover.kind, linked_cover.text, linked_cover.link_params, linked_cover.props]

    assert_raises(ArgumentError) do
      Class.new(InstantRecord::Native::Screen) do
        def body
          inspector { text "Main" }
        end
      end.new.render
    end
  ensure
    InstantRecord::Native::Vocabulary.unwatch
  end

  test "on-change, focused, default-focus, drop-destination and on-continuous-hover build valid nodes" do
    told = []
    InstantRecord::Native::Vocabulary.watch { |said, _| told << said }

    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        local_value "active_field", ""
        local_value "filter", "all"
        field("email", label: "Email")
          .styled("focused", "active_field=email")
          .styled("default-focus", "active_field=email")
        field("note", label: "Note")
          .styled("focused", "note_focused")
          .styled("default-focus")
        text("Drop target")
          .styled("on-change", "filter filter_changed")
          .styled("on-change", "active_field; focus_changed")
          .styled("drop-destination", "dropped")
          .styled("on-continuous-hover", "pointer_moved")
      end
    end

    email_field, note_field, target = screen.new.render.children

    assert_empty told
    assert_equal "focused active_field=email\ndefault-focus active_field=email", email_field.props["with"]
    assert_equal "focused note_focused\ndefault-focus", note_field.props["with"]
    assert_equal "on-change filter filter_changed\non-change active_field; focus_changed\ndrop-destination dropped\non-continuous-hover pointer_moved", target.props["with"]
  ensure
    InstantRecord::Native::Vocabulary.unwatch
  end

  test "on-scroll-visibility, on-scroll-phase, on-geometry, find-navigator, search-focused and coordinate-space build valid nodes" do
    told = []
    InstantRecord::Native::Vocabulary.watch { |said, _| told << said }

    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        local_value "finding", "false"
        local_value "search_active", ""
        navigation title: "Search" do
          scroll("vertical") do
            text("Item")
              .styled("on-scroll-visibility", "0.5 mark_seen")
              .styled("on-geometry", "measured")
          end
            .styled("coordinate-space", "results-scroll")
            .styled("on-scroll-phase", "phase_changed")
            .styled("on-scroll-phase", "$scroll_phase")
          search_bar "q", label: "Search", action: "find"
        end
          .styled("search-focused", "search_active")
          .styled("find-navigator", "finding")
      end
    end

    nav = screen.new.render.children.sole
    scroll_node = nav.children.first
    item_node = scroll_node.children.first

    assert_empty told
    assert_equal "search-focused search_active\nfind-navigator finding", nav.props["with"]
    assert_equal "coordinate-space results-scroll\non-scroll-phase phase_changed\non-scroll-phase $scroll_phase", scroll_node.props["with"]
    assert_equal "on-scroll-visibility 0.5 mark_seen\non-geometry measured", item_node.props["with"]
  ensure
    InstantRecord::Native::Vocabulary.unwatch
  end

  test "on-scroll-target-visibility, on-scroll-geometry, pencil, glass-union, external-events and accessibility-scroll-action build their nodes cleanly" do
    told = []
    InstantRecord::Native::Vocabulary.watch { |said, _| told << said }
    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        navigation title: "Canvas" do
          scroll("vertical") do
            glass_group do
              text("Brush")
                .styled("glass")
                .styled("glass-union", "toolbar-glass")
                .styled("on-pencil-double-tap", "pencil_tapped")
                .styled("on-pencil-squeeze", "pencil_squeezed")
            end
          end
            .styled("on-scroll-target-visibility", "0.5 targets_seen")
            .styled("on-scroll-geometry", "scroll_moved")
            .styled("accessibility-scroll-action", "scroll_page")
        end.styled("external-events", "canvas; canvas, *")
      end
    end

    nav = screen.new.render.children.sole
    scroll_node = nav.children.sole
    brush_node = scroll_node.children.sole.children.sole

    assert_empty told
    assert_equal "external-events canvas; canvas, *", nav.props["with"]
    assert_equal "on-scroll-target-visibility 0.5 targets_seen\non-scroll-geometry scroll_moved\naccessibility-scroll-action scroll_page", scroll_node.props["with"]
    assert_equal "glass\nglass-union toolbar-glass\non-pencil-double-tap pencil_tapped\non-pencil-squeeze pencil_squeezed", brush_node.props["with"]
  ensure
    InstantRecord::Native::Vocabulary.unwatch
  end

  test "accessibility focus, search-scopes, paste-destination, cuttable and projection build their nodes cleanly" do
    told = []
    InstantRecord::Native::Vocabulary.watch { |said, _| told << said }
    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        navigation title: "Mail" do
          stack do
            field("subject")
              .styled("accessibility-focused", "a11y_field=subject")
              .styled("accessibility-default-focus", "a11y_field=subject")
            text("Snippet")
              .styled("cuttable", "Snippet; cut_snippet")
              .styled("paste-destination", "pasted_snippet")
              .styled("projection", "1 0 0 0.002 0 1 0 0 0 0 1 0 12 4 0 1")
          end
        end.styled("search-scopes", "scope; all=All, unread=Unread")
      end
    end

    nav = screen.new.render.children.sole
    subject_node, snippet_node = nav.children.sole.children

    assert_empty told
    assert_equal "search-scopes scope; all=All, unread=Unread", nav.props["with"]
    assert_equal "accessibility-focused a11y_field=subject\naccessibility-default-focus a11y_field=subject", subject_node.props["with"]
    assert_equal "cuttable Snippet; cut_snippet\npaste-destination pasted_snippet\nprojection 1 0 0 0.002 0 1 0 0 0 0 1 0 12 4 0 1", snippet_node.props["with"]
  ensure
    InstantRecord::Native::Vocabulary.unwatch
  end

  test "accessibility linked group, rotor, alignment-guide, on-interactive-resize and on-drag build their nodes cleanly" do
    told = []
    InstantRecord::Native::Vocabulary.watch { |said, _| told << said }
    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        navigation title: "Board" do
          stack do
            text("Item A")
              .styled("accessibility-linked-group", "card-a")
              .styled("accessibility-rotor-entry", "item-a")
              .styled("alignment-guide", "leading 12")
              .styled("on-interactive-resize", "resize_changed")
              .styled("on-drag", "Item A")
            text("Item B")
              .styled("accessibility-rotor-entry", "item-b")
              .styled("on-interactive-resize", "$resizing")
          end.styled("accessibility-rotor", "Items; item-a: First, item-b: Second")
        end
      end
    end

    nav = screen.new.render.children.sole
    stack_node = nav.children.sole
    item_a, item_b = stack_node.children

    assert_empty told
    assert_equal "accessibility-rotor Items; item-a: First, item-b: Second", stack_node.props["with"]
    assert_equal "accessibility-linked-group card-a\naccessibility-rotor-entry item-a\nalignment-guide leading 12\non-interactive-resize resize_changed\non-drag Item A", item_a.props["with"]
    assert_equal "accessibility-rotor-entry item-b\non-interactive-resize $resizing", item_b.props["with"]
  ensure
    InstantRecord::Native::Vocabulary.unwatch
  end

  test "Node#json and Node.quote handle empty, plain, escaped, C0 control and multi-byte UTF-8 strings" do
    c0_all = (0..0x1f).map(&:chr).join
    plain = "Plain ASCII 123 / <> & 'ok'"
    utf8 = "café ☕ 👋 — résumé \u2028\u2029"
    special = "a\"b\\c\nd\re\tf\x00g\x1fh"

    assert_equal '""', InstantRecord::Native::Node.quote("")
    assert_equal "\"#{plain}\"", InstantRecord::Native::Node.quote(plain)
    assert_equal "\"#{utf8}\"", InstantRecord::Native::Node.quote(utf8)
    assert_equal '"a\\"b\\\\c\\nd\\re\\tf\\u0000g\\u001fh"', InstantRecord::Native::Node.quote(special)

    root = InstantRecord::Native::Node.new("row")
    root.id = "r\"1"
    root.text = special
    root.action = "go\\now"
    root.link_params = { "empty" => "", "plain" => plain }
    root.args = { "c0" => c0_all }
    root.set("utf8", utf8)
    root.set("ignored", "")

    child = InstantRecord::Native::Node.new("text")
    child.text = plain
    root.children << child

    out = +""
    returned = root.write(out)
    assert_same out, returned
    assert_equal root.json, out

    parsed = JSON.parse(out)
    assert_equal "row", parsed["kind"]
    assert_equal "r\"1", parsed["id"]
    assert_equal special, parsed["text"]
    assert_equal "go\\now", parsed["action"]
    assert_equal({ "empty" => "", "plain" => plain }, parsed["params"])
    assert_equal({ "c0" => c0_all }, parsed["args"])
    assert_equal({ "utf8" => utf8 }, parsed["props"])
    assert_equal [plain], parsed["children"].map { |c| c["text"] }
    assert_equal({ "kind" => "text", "id" => "", "text" => plain, "action" => "", "params" => {}, "args" => {}, "props" => {}, "children" => [] }, parsed["children"].sole)
  end

  test "Node#json and Node.quote handle invalid UTF-8 byte sequences consistently" do
    invalid = "a\xffb".dup.force_encoding(Encoding::UTF_8)
    assert_raises(ArgumentError) { InstantRecord::Native::Node.quote(invalid) }

    node = InstantRecord::Native::Node.new("text")
    node.text = invalid
    assert_raises(ArgumentError) { node.json }

    broken = +"\"\xff\n"
    byte = +"\xff"
    byte.define_singleton_method(:ord) { 255 }
    broken.define_singleton_method(:each_char) { |&block| ["\"", byte, "\n"].each(&block) }

    assert_equal "\"\\\"\xff\\n\"".b, InstantRecord::Native::Node.quote(broken).b

    broken_node = InstantRecord::Native::Node.new("text")
    broken_node.text = broken
    assert_equal "{\"kind\":\"text\",\"id\":\"\",\"text\":\"\\\"\xff\\n\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[]}".b, broken_node.json.b
  end

  test "fresh nodes keep mutable, isolated props, link_params, args and children" do
    first = InstantRecord::Native::Node.new("text")
    second = InstantRecord::Native::Node.new("text")

    first.props["tone"] = "secondary"
    first.link_params["id"] = "1"
    first.args["ok"] = "yes"
    first.children << InstantRecord::Native::Node.new("spacer")

    assert_equal({ "tone" => "secondary" }, first.props)
    assert_equal({ "id" => "1" }, first.link_params)
    assert_equal({ "ok" => "yes" }, first.args)
    assert_equal 1, first.children.size

    assert_equal({}, second.props)
    assert_equal({}, second.link_params)
    assert_equal({}, second.args)
    assert_equal [], second.children
    assert_equal '{"kind":"text","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":[]}', second.json

    fresh = InstantRecord::Native::Node.new("list")
    fresh.on_pull("refresh")
    assert_equal "gesture ", fresh.props["with"][0, 8]
  end

  test "inline props preserve order, updates, escaping, spill to hash and stay isolated on Screen defaults" do
    node = InstantRecord::Native::Node.new("text", "hi")
    node.set("first", "1")
    node.set("second", "2")
    node.set("third", "3")
    assert_equal '{"kind":"text","id":"","text":"hi","action":"","params":{},"args":{},"props":{"first":"1","second":"2","third":"3"},"children":[]}', node.json

    # Overwriting inline slots preserves key order and escapes newly assigned values.
    node.set("second", "two \"quoted\"\nline")
    assert_equal '{"kind":"text","id":"","text":"hi","action":"","params":{},"args":{},"props":{"first":"1","second":"two \\"quoted\\"\\nline","third":"3"},"children":[]}', node.json

    # A fourth prop spills cleanly to a materialized hash preserving exact order.
    node.set("fourth", "4")
    assert_equal %w[first second third fourth], node.props.keys
    assert_equal '{"kind":"text","id":"","text":"hi","action":"","params":{},"args":{},"props":{"first":"1","second":"two \\"quoted\\"\\nline","third":"3","fourth":"4"},"children":[]}', node.json

    # Unsafe keys and empty keys are escaped and serialized properly.
    odd_keys = InstantRecord::Native::Node.new("box\"1")
    odd_keys.set("a\"b", "x\\y")
    odd_keys.set("", "empty-key")
    parsed_odd = JSON.parse(odd_keys.json)
    assert_equal "box\"1", parsed_odd["kind"]
    assert_equal({ "a\"b" => "x\\y", "" => "empty-key" }, parsed_odd["props"])

    # Screen default empty hashes remain isolated and mutable per node.
    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        list refreshable: true do
          row(id: "r1") do
            text "Line zero", lines: 0
            text "Line ten", style: "headline", lines: 10
            text "Line eleven", style: "body", tone: "secondary", lines: 11
            swipe "Act", action: "act"
            button "Tap", action: "tap"
          end
          row(id: "r2") do
            swipe "Act2", action: "act2"
            button "Tap2", action: "tap2"
          end
        end
      end
    end

    root = screen.new.render
    list_node = root.children.sole
    r1, r2 = list_node.children
    t0, t10, t11, s1, b1 = r1.children
    s2, b2 = r2.children

    assert_nil t0.props["lines"]
    assert_equal({ "style" => "headline", "lines" => "10" }, t10.props)
    assert_equal({ "style" => "body", "tone" => "secondary", "lines" => "11" }, t11.props)

    r1.link_params["k"] = "v1"
    s1.args["a"] = "1"
    b1.link_params["b"] = "2"
    b1.args["c"] = "3"

    assert_equal({}, r2.link_params)
    assert_equal({}, s2.args)
    assert_equal({}, b2.link_params)
    assert_equal({}, b2.args)

    # Overwriting a Screen-set safe prop value still escapes unsafe content.
    t10.set("lines", "1\"2")
    assert_equal({ "style" => "headline", "lines" => "1\"2" }, JSON.parse(t10.json)["props"])

    # on_pull removes "refresh" even when stored in an inline prop slot.
    list_node.on_pull("sync")
    refute list_node.props.key?("refresh")
    assert_equal "gesture ", list_node.props["with"][0, 8]
  end

  test "Node#write preserves multi-byte prefixes when falling back to safe writer on broken UTF-8" do
    broken = +"\"\xff\n"
    byte = +"\xff"
    byte.define_singleton_method(:ord) { 255 }
    broken.define_singleton_method(:each_char) { |&block| ["\"", byte, "\n"].each(&block) }

    node = InstantRecord::Native::Node.new("text", "ok")
    node.set("note", broken)

    out = +"café:"
    returned = node.write(out)
    assert_same out, returned
    expected = "café:{\"kind\":\"text\",\"id\":\"\",\"text\":\"ok\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{\"note\":\"\\\"\xff\\n\"},\"children\":[]}"
    assert_equal expected.b, out.b

    # Real invalid UTF-8 inside an inline prop still raises ArgumentError.
    invalid = "a\xffb".dup.force_encoding(Encoding::UTF_8)
    bad_node = InstantRecord::Native::Node.new("text", "ok")
    bad_node.set("note", invalid)
    assert_raises(ArgumentError) { bad_node.json }
  end

  test "Node#styled keeps empty-name parity across inline slots and materialized props" do
    slot1 = InstantRecord::Native::Node.new("text").styled("").styled("bold")
    slot2 = InstantRecord::Native::Node.new("text")
    slot2.set("a", "1")
    slot2.styled("").styled("bold")

    slot3 = InstantRecord::Native::Node.new("text")
    slot3.set("a", "1")
    slot3.set("b", "2")
    slot3.styled("").styled("padding", "4")

    materialized = InstantRecord::Native::Node.new("text")
    materialized.props["a"] = "1"
    materialized.styled("").styled("bold")

    materialized_val = InstantRecord::Native::Node.new("text")
    materialized_val.props["a"] = "1"
    materialized_val.props["b"] = "2"
    materialized_val.styled("").styled("padding", "4")

    assert_equal "bold", JSON.parse(slot1.json).dig("props", "with")
    assert_equal "bold", slot1.props["with"]
    assert_equal JSON.parse(materialized.json), JSON.parse(slot2.json)
    assert_equal "bold", slot2.props["with"]
    assert_equal JSON.parse(materialized_val.json), JSON.parse(slot3.json)
    assert_equal "padding 4", slot3.props["with"]
  end

  test "Node#set_p1, set_p2 and set_p3 fall back safely on materialized and non-fresh nodes" do
    node_cls = InstantRecord::Native::Node

    # Materialized node: existing props stay intact and unsafe values are escaped.
    mat1 = node_cls.new("text", "hi")
    mat1.props["existing"] = "keep"
    mat1.set_p1("title", "a\"b\nc", node_cls::SAFE_P1_KV)
    assert_equal({ "existing" => "keep", "title" => "a\"b\nc" }, JSON.parse(mat1.json)["props"])
    assert_equal({ "existing" => "keep", "title" => "a\"b\nc" }, mat1.props)

    mat2 = node_cls.new("text", "hi")
    mat2.props["existing"] = "keep"
    mat2.set_p2("style", "headline", "lines", "1\"2", node_cls::SAFE_P2_KEYS_V2)
    assert_equal({ "existing" => "keep", "style" => "headline", "lines" => "1\"2" }, JSON.parse(mat2.json)["props"])
    assert_equal({ "existing" => "keep", "style" => "headline", "lines" => "1\"2" }, mat2.props)

    mat3 = node_cls.new("text", "hi")
    mat3.props["existing"] = "keep"
    mat3.set_p3("style", "body", "tone", "muted", "lines", "3\\4", node_cls::SAFE_P3_KEYS_V3)
    assert_equal({ "existing" => "keep", "style" => "body", "tone" => "muted", "lines" => "3\\4" }, JSON.parse(mat3.json)["props"])
    assert_equal({ "existing" => "keep", "style" => "body", "tone" => "muted", "lines" => "3\\4" }, mat3.props)

    # Non-fresh inline node: existing slot is kept and overwritten safe slot clears safety bit.
    occupied = node_cls.new("text", "hi")
    occupied.set_p1("lines", "1", node_cls::SAFE_P1_KV)
    occupied.set_p2("lines", "bad\"val", "tone", "q\"w", node_cls::SAFE_P2_KEYS_V2)
    assert_equal({ "lines" => "bad\"val", "tone" => "q\"w" }, JSON.parse(occupied.json)["props"])
    assert_equal({ "lines" => "bad\"val", "tone" => "q\"w" }, occupied.props)
  end

  test "section_actions, safe_area_bar, and tab chrome build their nodes cleanly" do
    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        navigation title: "Chrome" do
          list do
            section "Open" do
              section_actions do
                button "Mark Read", action: "mark_read"
              end
              section_actions
              row(id: "r1") { text "Item" }
            end
          end
          safe_area_bar { text "Default" }
          safe_area_bar(edge: "top", alignment: "leading", spacing: "12") { text "Banner" }
          safe_area_bar(edge: "trailing", alignment: "bottom")
        end
        tab_view "tab" do
          tab_sidebar_header { text "Mailboxes" }
          tab_sidebar_footer { text "Synced" }
          tab_sidebar_bottom_bar { button "Settings", action: "settings" }
          tab_bottom_accessory { text "Now Playing" }
          tab_bar(room: 64) { button "Sent", action: local_set("tab", "sent") }
          tab_bar
          tab_sidebar_header
          tab("Inbox", value: "inbox", image: "inbox") { text "Inbox" }
        end
      end
    end

    nav, tabs = screen.new.render.children
    list_node, default_bar, top_bar, empty_bar = nav.children
    section = list_node.children.sole
    actions, empty_actions, row_node = section.children

    assert_equal ["section-actions", {}, ["button"]], [actions.kind, actions.props, actions.children.map(&:kind)]
    assert_equal ["section-actions", {}, []], [empty_actions.kind, empty_actions.props, empty_actions.children]
    assert_equal "r1", row_node.id

    assert_equal ["safe-area-bar", { "edge" => "bottom", "alignment" => "center" }, ["Default"]],
                 [default_bar.kind, default_bar.props, default_bar.children.map(&:text)]
    assert_equal ["safe-area-bar", { "edge" => "top", "alignment" => "leading", "spacing" => "12" }, ["Banner"]],
                 [top_bar.kind, top_bar.props, top_bar.children.map(&:text)]
    assert_equal ["safe-area-bar", { "edge" => "trailing", "alignment" => "bottom" }, []],
                 [empty_bar.kind, empty_bar.props, empty_bar.children]

    header, footer, bottom_bar, accessory, own_bar, empty_bar_of_own, empty_header, inbox_tab = tabs.children
    assert_equal %w[tab-sidebar-header tab-sidebar-footer tab-sidebar-bottom-bar tab-bottom-accessory tab-bar tab-bar tab-sidebar-header tab],
                 [header, footer, bottom_bar, accessory, own_bar, empty_bar_of_own, empty_header, inbox_tab].map(&:kind)
    assert_equal [{ "room" => "64" }, ["local:set tab sent"]], [own_bar.props, own_bar.children.map(&:action)]
    assert_equal [{ "room" => "0" }, []], [empty_bar_of_own.props, empty_bar_of_own.children]
    assert_equal ["Mailboxes"], header.children.map(&:text)
    assert_equal ["Synced"], footer.children.map(&:text)
    assert_equal ["Settings"], bottom_bar.children.map(&:text)
    assert_equal ["Now Playing"], accessory.children.map(&:text)
    assert_empty empty_header.children
  end

  test "high priority gestures, content_toolbar, toolbar_overflow_menu, on-drop, file-dialog-directory and dismissal-confirmation build cleanly" do
    told = []
    InstantRecord::Native::Vocabulary.watch { |said, _| told << said }

    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        navigation title: "Editor" do
          local_value "dirty", "false"
          local_value "drop_over", "false"
          card { text "Surface" }
            .on_taps("like", count: "2", priority: "high")
            .on_drag("move", axis: "horizontal", priority: "high")
            .on_swipe_away("archive", edge: "leading", priority: "high")
            .on_hold("menu", seconds: "0.4", priority: "high")
            .on_pinch("zoom", priority: "high")
            .on_turn("rotate", priority: "high")
          text("Normal").on_taps("tap_once", count: "1")
          text("Target")
            .styled("on-drop", "$drop_over; dropped_text")
            .styled("file-dialog-directory", "documents")
            .styled("dismissal-confirmation", "Discard draft?; $dirty; Discard; discard_draft")
          content_toolbar do
            button "Filter", action: "filter", image: "filter"
          end
          content_toolbar
          toolbar_overflow_menu do
            button "Export", action: "export"
          end
          toolbar_overflow_menu
        end
      end
    end

    nav = screen.new.render.children.sole
    surface, normal, target, ctb, empty_ctb, overflow, empty_overflow = nav.children

    assert_empty told

    gestures = surface.props.fetch("with").split("\n").map { |line| JSON.parse(line.delete_prefix("gesture ")) }
    assert_equal %w[taps drag swipe hold pinch turn], gestures.map { |g| g["kind"] }
    assert gestures.all? { |g| g.dig("props", "priority") == "high" }

    normal_gesture = JSON.parse(normal.props.fetch("with").delete_prefix("gesture "))
    refute normal_gesture["props"].key?("priority")

    assert_equal "on-drop $drop_over; dropped_text\nfile-dialog-directory documents\ndismissal-confirmation Discard draft?; $dirty; Discard; discard_draft", target.props["with"]

    assert_equal ["content-toolbar", ["Filter"]], [ctb.kind, ctb.children.map(&:text)]
    assert_equal ["content-toolbar", []], [empty_ctb.kind, empty_ctb.children]
    assert_equal ["toolbar-overflow-menu", ["Export"]], [overflow.kind, overflow.children.map(&:text)]
    assert_equal ["toolbar-overflow-menu", []], [empty_overflow.kind, empty_overflow.children]
  ensure
    InstantRecord::Native::Vocabulary.unwatch
  end

  test "phase_animator, keyframe_animator, accessibility_children, accessibility_representation, and tab_view customization build cleanly" do
    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        phase_animator phases: "idle; pulse", trigger: "open", duration: "0.4", animation: "spring" do
          image "heart"
        end
        phase_animator phases: "scale=1; scale=1.1"
        keyframe_animator keyframes: "0.15 spring scale=1.2; 0.2 linear scale=1", trigger: "open", repeating: true do
          text "Pop"
        end
        keyframe_animator keyframes: "0.2 fade"
        accessibility_children do
          canvas(width: "80", height: "30") { canvas_rect x: "0", y: "0", width: "40", height: "20", fill: "tint" }
          accessibility_content do
            button "Bar 1", action: "pick_1"
            button "Bar 2", action: "pick_2"
          end
        end
        accessibility_representation do
          shape_view "capsule", color: "tint", width: "80", height: "16"
          accessibility_content do
            progress "Download", value: "0.5"
          end
        end
        accessibility_children
        accessibility_representation
        accessibility_content
        tab_view "tab", customization: "main-tabs" do
          tab("Inbox", value: "inbox", image: "inbox") { text "Inbox" }
        end
        tab_view "plain" do
          tab("Home", value: "home") { text "Home" }
        end
      end
    end

    phase_full, phase_min, kf_full, kf_min, a11y_children, a11y_rep, empty_children, empty_rep, empty_content, custom_tabs, plain_tabs = screen.new.render.children

    assert_equal ["phase-animator", { "phases" => "idle; pulse", "trigger" => "open", "duration" => "0.4", "animation" => "spring" }, ["image"]],
                 [phase_full.kind, phase_full.props, phase_full.children.map(&:kind)]
    assert_equal ["phase-animator", { "phases" => "scale=1; scale=1.1" }, []],
                 [phase_min.kind, phase_min.props, phase_min.children]

    assert_equal ["keyframe-animator", { "keyframes" => "0.15 spring scale=1.2; 0.2 linear scale=1", "trigger" => "open", "repeating" => "true" }, ["text"]],
                 [kf_full.kind, kf_full.props, kf_full.children.map(&:kind)]
    assert_equal ["keyframe-animator", { "keyframes" => "0.2 fade" }, []],
                 [kf_min.kind, kf_min.props, kf_min.children]

    assert_equal ["accessibility-children", %w[canvas accessibility-content]],
                 [a11y_children.kind, a11y_children.children.map(&:kind)]
    assert_equal %w[button button], a11y_children.children.last.children.map(&:kind)

    assert_equal ["accessibility-representation", %w[shape accessibility-content]],
                 [a11y_rep.kind, a11y_rep.children.map(&:kind)]
    assert_equal %w[progress], a11y_rep.children.last.children.map(&:kind)

    assert_equal %w[accessibility-children accessibility-representation accessibility-content],
                 [empty_children, empty_rep, empty_content].map(&:kind)
    assert [empty_children, empty_rep, empty_content].all? { |node| node.children.empty? }

    assert_equal({ "name" => "tab", "customization" => "main-tabs" }, custom_tabs.props)
    assert_equal({ "name" => "plain" }, plain_tabs.props)
  end

  test "data_table supports static grid and sortable selectable SwiftUI Table options, and chart supports accessibility descriptor options" do
    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        data_table do
          table_line { text "Col" }
        end
        data_table(head: false) do
          table_line { text "Plain" }
        end
        data_table(selection: "empty_sel")
        data_table do
          table_line id: "empty-row"
        end
        data_table(
          selection: "selected_row",
          multiple: true,
          sort: "table_sort",
          sort_order: "amount:desc",
          sortable: true,
          action: "row_picked",
          sort_action: "table_sorted",
          args: { "scope" => "orders" },
          height: "320"
        ) do
          table_column "Name", key: "name", sortable: true, min_width: "120", max_width: "260"
          table_column "Amount", key: "amount", sortable: true, sort_type: "number", width: "90"
          table_column "Created", key: "created", sort_type: "date"
          table_column "Note"
          table_line id: "ord-1", sort_values: { "name" => "Tea", "amount" => "12.5" } do
            text "Tea"
            text "$12.50"
            date "2026-11-19T06:00:00Z"
            text "Rush"
          end
        end
        chart style: "bar" do
          point "Mon", "4"
        end
        chart style: "line", height: "200", title: "Weekly Orders", summary: "Orders climbed all week", x_label: "Day", y_label: "Orders" do
          point "Mon", "4", series: "Online"
          point "Tue", "9", series: "Online"
        end
      end
    end

    legacy, headless, empty_table, empty_row_table, interactive, plain_chart, described_chart = screen.new.render.children

    assert_equal ["table", { "head" => "true" }, "", {}], [legacy.kind, legacy.props, legacy.action, legacy.args]
    assert_equal ["line", "", {}], [legacy.children.sole.kind, legacy.children.sole.id, legacy.children.sole.args]
    assert_equal ["table", {}], [headless.kind, headless.props]
    assert_equal ["table", { "head" => "true", "selection" => "empty_sel" }, []],
                 [empty_table.kind, empty_table.props, empty_table.children]
    assert_equal ["line", "empty-row", []],
                 [empty_row_table.children.sole.kind, empty_row_table.children.sole.id, empty_row_table.children.sole.children]

    assert_equal "table", interactive.kind
    assert_equal "row_picked", interactive.action
    assert_equal({ "scope" => "orders" }, interactive.args)
    assert_equal(
      {
        "head" => "true",
        "selection" => "selected_row",
        "multiple" => "true",
        "sort" => "table_sort",
        "sort_order" => "amount:desc",
        "sortable" => "true",
        "sort_action" => "table_sorted",
        "height" => "320"
      },
      interactive.props
    )

    col_name, col_amount, col_created, col_note, row = interactive.children
    assert_equal ["table-column", "Name", { "key" => "name", "sortable" => "true", "min_width" => "120", "max_width" => "260" }],
                 [col_name.kind, col_name.text, col_name.props]
    assert_equal ["table-column", "Amount", { "key" => "amount", "sortable" => "true", "sort_type" => "number", "width" => "90" }],
                 [col_amount.kind, col_amount.text, col_amount.props]
    assert_equal ["table-column", "Created", { "key" => "created", "sort_type" => "date" }],
                 [col_created.kind, col_created.text, col_created.props]
    assert_equal ["table-column", "Note", {}],
                 [col_note.kind, col_note.text, col_note.props]
    assert_equal ["line", "ord-1", { "name" => "Tea", "amount" => "12.5" }, 4],
                 [row.kind, row.id, row.args, row.children.size]

    assert_equal ["chart", { "style" => "bar" }], [plain_chart.kind, plain_chart.props]
    assert_equal(
      {
        "style" => "line",
        "height" => "200",
        "title" => "Weekly Orders",
        "summary" => "Orders climbed all week",
        "x_label" => "Day",
        "y_label" => "Orders"
      },
      described_chart.props
    )
  end
end
