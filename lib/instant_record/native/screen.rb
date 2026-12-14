module InstantRecord
  module Native
    # A screen of a native app, written in Ruby.
    #
    #   class MailboxScreen < InstantRecord::Native::Screen
    #     def body
    #       navigation title: "Support" do
    #         list do
    #           MailEntry.open_messages.each do |entry|
    #             row id: entry.id, link: "thread", params: { "id" => entry.id } do
    #               text entry.author, style: "headline"
    #               text entry.subject, lines: 1
    #               swipe "Archive", action: "archive", args: { "id" => entry.id }, role: "destructive"
    #             end
    #           end
    #         end
    #       end
    #     end
    #
    #     def perform(action, args, values)
    #       case action
    #       when "archive" then archive(args["id"])
    #       end
    #     end
    #   end
    #
    # `body` describes the screen with the words iOS draws. The app's renderer
    # turns the description into native views and knows nothing else about the
    # app. A tap comes back as `perform` with the action and `args` the
    # element named, together with what was typed into the screen's fields
    # (`values`), and the screen is rendered again afterwards. A screen that
    # was just opened over another is told so: `perform("open", {}, {})`.
    #
    # A screen, or one part of it, can instead be a view the app wrote in
    # SwiftUI. `swift` names the view and hands it props, as a Rails action
    # hands a React page its props with `render inertia: "Email/Index",
    # props: { ... }`:
    #
    #   def body
    #     swift "ConversationView" do
    #       prop "subject", message.subject
    #       props "messages" do
    #         replies.each do |reply|
    #           record do
    #             prop "author", reply.author
    #             prop "body", reply.body
    #           end
    #         end
    #       end
    #     end
    #   end
    #
    # The app registers the view under that name and reads `props["subject"]`
    # and `props.list("messages")`. `flag`, `number` and `time` hand it a
    # boolean, a whole number and a moment. What the view does comes back through
    # `perform`, like any tap. Used inside a list or a stack, `swift` puts one
    # hand-written view among the stock ones, as a partial would.
    #
    # Keep to plain Ruby here: blocks, `yield` and `case`. The phone runs this
    # file through an ahead-of-time compiler with no `method_missing`, no
    # `instance_eval` and no `send` to a computed name.
    class Screen
      # `params` are what the screen was opened with, strings by name. Every
      # hash a screen gives to `params:` or `args:` holds strings too: write
      # `entry.id.to_s` for a value that comes from a record, since the
      # phone's compiler types a hash by what it holds and refuses another.
      def initialize(params = Node.strings)
        open_with(params)
        @open = []
      end

      # Keeps the params. A method of its own because the phone's compilers
      # take a type for it from sig/instant_record/native.rbs, which they do
      # not for `initialize`.
      def open_with(params)
        @given = params
      end

      # What a host sent as a JSON object, as strings by name. Anything that
      # is not an object gives an empty hash.
      def self.strings(parsed)
        out = Node.strings
        parsed.each { |name, value| out[name.to_s] = value.to_s } if parsed.is_a?(Hash)
        out
      end

      # One of the params, or "" when the screen was opened without it.
      def param(name)
        @given.fetch(name, "").to_s
      end

      def body
      end

      # A tap. `args` are what the tapped element was given, and `values` are
      # what a form's fields held, both strings by name.
      def perform(action, args, values)
      end

      def render
        root = Node.new("screen")
        @open = [root]
        body
        root
      end

      def json
        render.json
      end

      # A navigation bar with a title over whatever the block holds.
      def navigation(title: "")
        node = add("navigation")
        node.set("title", title)
        inside(node) { yield }
      end

      # `refreshable: true` lets a pull on the list sync and draw it again.
      def list(refreshable: false)
        node = add("list")
        node.set("refresh", "true") if refreshable
        inside(node) { yield } if block_given?
        node
      end

      def section(title = "")
        inside(add("section", title)) { yield }
      end

      # Actions shown beside a section's header on iOS 18+ / macOS 15+.
      def section_actions
        node = add("section-actions")
        inside(node) { yield } if block_given?
        node
      end

      # One line of a list. `id` is the record it shows, which is how the list
      # keeps its place when it is drawn again. `link` names the screen a tap
      # opens over this one ("thread"), or a SwiftUI view ("swift:MapView") or
      # a page Rails serves ("page:/orders/1") in its place, and `params` are handed to that screen, which
      # hears of it as `perform("open", ...)`.
      def row(id: "", link: "", params: Node.strings)
        node = add("row")
        node.id = id
        node.link_params = params
        node.set("link", link)
        inside(node) { yield }
      end

      # Elements side by side ("horizontal") or one under another ("vertical").
      def stack(axis = "vertical")
        node = add("stack")
        node.set("axis", axis)
        inside(node) { yield }
      end

      # Empty room in a stack: what follows it sits at the far edge.
      def spacer
        add("spacer")
      end

      # `style` is one of the system's text styles: "headline", "body",
      # "subheadline", "caption", "title". `tone` is "secondary" for quieter
      # text. `lines` is the most lines it may take, or 0 for as many as it
      # needs.
      def text(value, style: "", tone: "", lines: 0)
        node = add("text", value)
        node.set("style", style)
        node.set("tone", tone)
        node.set("lines", lines.to_s) if lines > 0
        node
      end

      # A moment, as ISO 8601. The phone writes it out in its own language and
      # time zone. `style` and `tone` are as for text.
      def date(iso8601, style: "", tone: "")
        node = add("date", iso8601)
        node.set("style", style)
        node.set("tone", tone)
        node
      end

      # An icon by what it means: "person", "filter", "archive", "inbox",
      # "unread", "read", "send", "compose". The renderer picks the platform's
      # symbol for it and says its name aloud. A name it does not know is
      # used as the platform's own, such as "envelope.badge".
      def image(name, tone: "")
        node = add("image", name)
        node.set("tone", tone)
        node
      end

      # In a toolbar, `position` is "leading" or "trailing". A button given a
      # block is a menu, and the block holds its items. One given a `link`,
      # `replace` or `sheet` opens that screen with `params`, as a menu's item
      # does.
      def button(label, action: "", args: Node.strings, link: "", replace: "", sheet: "", params: Node.strings, role: "", image: "", position: "")
        node = add("button")
        act(node, label, action, args, role)
        leads(node, link, replace, sheet, params)
        node.set("image", image)
        node.set("position", position)
        inside(node) { yield } if block_given?
        node
      end

      # One line of a menu. With an `action` it is performed like a button's.
      # With a `link` it opens that screen with `params` over this one, as a
      # row does. With `replace` the screen it names takes the place of the
      # first screen, as choosing another account does. With `sheet` the screen
      # it names comes up over this one and is dismissed, not gone back from.
      # `selected` gives it a tick.
      def item(title, action: "", args: Node.strings, link: "", replace: "", sheet: "", params: Node.strings, image: "", role: "", selected: false)
        node = add("item")
        act(node, title, action, args, role)
        leads(node, link, replace, sheet, params)
        node.set("image", image)
        node.set("selected", "true") if selected
        node
      end

      # A swipe on the row that holds it. `edge` is "trailing" or "leading".
      def swipe(label, action:, args: Node.strings, role: "", edge: "", image: "")
        node = add("swipe")
        act(node, label, action, args, role)
        node.set("edge", edge)
        node.set("image", image)
        node
      end

      # A view written in SwiftUI (or Compose), by the name the app registered
      # it under. The block hands it typed props.
      def swift(name)
        node = add("swift", name)
        inside(node) { yield } if block_given?
        node
      end

      # A page Rails serves, among native elements: the part of a screen that
      # ships with a deploy. Its bar is the screen's. It fills what room is
      # left, so it stands beside a list and not in one. Needs the network, and
      # an app that was given its server (HybridHost, or AppHost's `site`).
      def web(path)
        add("web", path)
      end

      # Platform-neutral alias for `swift`: hands typed props to a registered
      # native component.
      def component(name)
        node = add("swift", name)
        inside(node) { yield } if block_given?
        node
      end

      # A string for the native view, by name: `props["subject"]` in Swift.
      # Passing nil omits the prop (matching an optional field in a contract).
      def prop(name, value)
        return nil if value.nil?
        typed(name, "string", value.to_s)
      end

      # A yes or no for the native view: `props.bool("archived")`.
      def flag(name, value)
        return nil if value.nil?
        typed(name, "bool", value ? "true" : "false")
      end

      # A whole number for the native view: `props.int("unread")`.
      def number(name, value)
        return nil if value.nil?
        typed(name, "int", value.to_s)
      end

      # A floating-point number for the native view: `props.double("score")`.
      def decimal(name, value)
        return nil if value.nil?
        typed(name, "float", value.to_s)
      end

      # A moment for the native view, as ISO 8601: `props.date("sent")`.
      def time(name, iso8601)
        return nil if iso8601.nil?
        typed(name, "date", iso8601.to_s)
      end

      # A list for the native view, by name. The block holds its records or
      # unnamed scalar items (`prop "", value`).
      def props(name)
        node = add("props")
        node.set("name", name)
        inside(node) { yield }
      end

      # One entry of a list (`record { ... }`), or a named nested object
      # (`record("sender") { ... }`): the block holds its props.
      def record(name = "")
        node = add("record")
        node.set("name", name)
        inside(node) { yield }
      end

      # Controls in the navigation bar: buttons, and buttons that open a menu.
      def toolbar
        inside(add("toolbar")) { yield }
      end

      # Controls in a view's content toolbar (such as a tab view's sidebar toolbar on iOS 18.4+).
      def content_toolbar
        node = add("content-toolbar")
        inside(node) { yield } if block_given?
        node
      end

      # Controls placed in the navigation bar's overflow menu on iOS 27+.
      def toolbar_overflow_menu
        node = add("toolbar-overflow-menu")
        inside(node) { yield } if block_given?
        node
      end

      # A bar pinned under the screen, above the keyboard: a reply box.
      def bottom
        inside(add("bottom")) { yield }
      end

      # A bar inset along an edge of the screen (`edge:` is "top", "bottom",
      # "leading" or "trailing"; `alignment:` is "leading", "center" or
      # "trailing" for vertical edges, and "top", "center" or "bottom" for
      # horizontal edges; `spacing:` is points). Uses `.safeAreaBar` on
      # iOS 26+ / macOS 26+ and falls back to `.safeAreaInset` before.
      def safe_area_bar(edge: "bottom", alignment: "center", spacing: "")
        node = add("safe-area-bar")
        node.set("edge", edge)
        node.set("alignment", alignment)
        node.set("spacing", spacing)
        inside(node) { yield } if block_given?
        node
      end

      # The system's tab bar, under the whole app. Each `tab` is drawn in a
      # navigation stack of its own, so what a row opens is pushed in that tab
      # and stays there when another is chosen. `name` is the local value that
      # says which tab is on show (`local_value name, first`): the bar writes
      # it, and a `local_set` elsewhere switches tabs. On the first screen,
      # as the whole of its body. Give `customization:` a non-empty key to
      # persist sidebar/tab customization via `.tabViewCustomization` on iOS 18+
      # / macOS 15+.
      def tab_view(name, customization: "")
        node = add("tabs")
        node.set("name", name)
        node.set("customization", customization)
        inside(node) { yield }
      end

      # One tab: its title and SF Symbol on the bar, and the `value` it writes
      # to the tab view's local value.
      def tab(title, value:, image: "")
        node = add("tab", title)
        node.set("value", value)
        node.set("image", image)
        inside(node) { yield }
      end

      # Content shown at the top of a sidebar-style `tab_view` on iOS 18+ / macOS 15+.
      def tab_sidebar_header
        node = add("tab-sidebar-header")
        inside(node) { yield } if block_given?
        node
      end

      # Content shown at the end of a sidebar-style `tab_view` on iOS 18+ / macOS 15+.
      def tab_sidebar_footer
        node = add("tab-sidebar-footer")
        inside(node) { yield } if block_given?
        node
      end

      # Content pinned at the bottom of a sidebar-style `tab_view` on iOS 18+ / macOS 15+.
      def tab_sidebar_bottom_bar
        node = add("tab-sidebar-bottom-bar")
        inside(node) { yield } if block_given?
        node
      end

      # Accessory view shown above the tab bar inside `tab_view` on iOS 26+.
      def tab_bottom_accessory
        node = add("tab-bottom-accessory")
        inside(node) { yield } if block_given?
        node
      end

      # A box to type in. `label` is what it shows while empty and what it is
      # called aloud. What is typed stays on the phone until the next action
      # from this screen, reaches `perform` in `values` under `name`, and the
      # box is emptied once that action has been performed. A button beside a
      # field cannot be pressed while every field of the screen is blank.
      def field(name, label: "", value: "", multiline: false)
        node = add("field", value)
        node.set("name", name)
        node.set("label", label)
        node.set("multiline", "true") if multiline
        node
      end

      # The list goes on at the server. When this comes into view the app
      # asks the sync address for `records?<query>` and hands the answer to
      # the library, which keeps the page and writes down whether more lies
      # below it: `InstantRecord::SyncMetadata.get("history:" + key)` is
      # "more" or "end", and nil before any page. The screen is then drawn
      # again, and leaves this out once the answer is "end".
      def more(key, query:)
        node = add("more")
        node.id = key
        node.set("query", query)
        node
      end

      # -- Controls. Each is kept by `name` and reaches `perform` in `values`,
      # as a field's text does. With an `action` it is performed at once.
      # Amounts are strings, as every value that crosses is: min: "0".

      # A switch. Its value is "true" or "false".
      def toggle(name, label: "", on: false, action: "", args: Node.strings)
        control("toggle", name, label, on ? "true" : "false", action, args)
      end

      # A slider says where the finger left it.
      def slider(name, label: "", value: "", min: "0", max: "1", step: "0.01", action: "", args: Node.strings)
        bounds(control("slider", name, label, value, action, args), min, max, step)
      end

      def stepper(name, label: "", value: "0", min: "0", max: "100", step: "1", action: "", args: Node.strings)
        bounds(control("stepper", name, label, value, action, args), min, max, step)
      end

      # One of several `option`s. `style` is "menu", "segmented" or "inline".
      def picker(name, label: "", value: "", style: "menu", action: "", args: Node.strings)
        node = control("picker", name, label, value, action, args)
        node.set("style", style)
        inside(node) { yield }
      end

      def option(label, value)
        node = add("option", label)
        node.set("value", value)
        node
      end

      # A day, and with `time: true` a moment, as ISO 8601.
      def date_picker(name, label: "", value: "", time: false, action: "", args: Node.strings)
        node = control("dates", name, label, value, action, args)
        node.set("time", "true") if time
        node
      end

      # A colour, as "#RRGGBB".
      def color_picker(name, label: "", value: "", action: "", args: Node.strings)
        control("colors", name, label, value, action, args)
      end

      # -- Showing.

      # Without a `value` it turns, for work with no known end.
      def progress(label = "", value: "", total: "1")
        node = add("progress", label)
        node.set("value", value)
        node.set("total", total)
        node
      end

      def gauge(label, value:, total: "1")
        node = add("gauge", label)
        node.set("value", value)
        node.set("total", total)
        node
      end

      def divider
        add("divider")
      end

      # Words beside an icon.
      def labeled(text, image:)
        node = add("label", text)
        node.set("image", image)
        node
      end

      # A picture from the web, or from the app's server by its path. `label`
      # is what it is called aloud.
      def picture(url, label: "", height: "")
        media(add("picture"), url, label, height)
      end

      # A button that opens the share sheet.
      def share_link(text, url:)
        node = add("share", text)
        node.set("url", url)
        node
      end

      def video(url, height: "")
        media(add("video"), url, "", height)
      end

      # A 3D model, a USDZ, that a finger turns.
      def model_3d(url, label: "", height: "")
        media(add("model"), url, label, height)
      end

      # `style` is "bar", "line", "area", "point" or "pie". The block holds
      # its points. `title:`, `summary:`, `x_label:` and `y_label:` describe
      # the chart for VoiceOver Audio Graphs (sensible defaults are derived
      # from the points when omitted).
      def chart(style: "bar", height: "", title: "", summary: "", x_label: "", y_label: "")
        node = add("chart")
        node.set("style", style)
        node.set("height", height)
        node.set("title", title)
        node.set("summary", summary)
        node.set("x_label", x_label)
        node.set("y_label", y_label)
        inside(node) { yield }
      end

      def point(label, value, series: "")
        node = add("point", label)
        node.set("value", value)
        node.set("series", series)
        node
      end

      # A map of its pins.
      def map_view(height: "")
        node = add("map")
        node.set("height", height)
        inside(node) { yield }
      end

      def pin(label, latitude:, longitude:)
        node = add("pin", label)
        node.set("latitude", latitude)
        node.set("longitude", longitude)
        node
      end

      # -- Arranging.

      # Outside a list: what scrolls, "vertical" or "horizontal". With `to:` it
      # scrolls to the child with that id (`row id:` or `.keyed`).
      def scroll(axis = "vertical", to: "")
        node = add("scroll")
        node.set("axis", axis)
        node.set("to", to)
        inside(node) { yield }
      end

      # As many columns as fit, each at least `width` points. With `axis: "horizontal"`,
      # as many rows as fit instead.
      def grid(width: "150", axis: "")
        node = add("grid")
        node.set("width", width)
        node.set("axis", axis)
        inside(node) { yield }
      end

      # With a `name` that is a local's, it is open while that is "true".
      def disclosure(label, name: "")
        node = add("disclosure", label)
        node.set("name", name)
        inside(node) { yield }
      end

      # A tree of expandable `outline_branch` entries.
      def outline
        node = add("outline")
        inside(node) { yield } if block_given?
        node
      end

      # One branch or leaf in an `outline`. Give a block for nested children.
      def outline_branch(label, id: "", image: "")
        node = add("outline-branch", label)
        node.id = id
        node.set("image", image)
        inside(node) { yield } if block_given?
        node
      end

      def card
        inside(add("card")) { yield }
      end

      # One child to a page, swiped between.
      def pages(height: "")
        node = add("pages")
        node.set("height", height)
        inside(node) { yield }
      end

      # -- More controls and presentations.

      def secure_field(name, label: "")
        control("secure", name, label, "", "", Node.strings)
      end

      def text_editor(name, label: "", value: "", height: "")
        node = control("editor", name, label, value, "", Node.strings)
        node.set("height", height)
        node
      end

      # What is typed is performed when it is sent.
      def search_field(name, label: "Search", value: "", action: "", args: Node.strings)
        control("search", name, label, value, action, args)
      end

      # A search field in the navigation bar, over a screen or list.
      # What is typed is performed when it is sent, and again when cleared.
      def search_bar(name, label: "Search", value: "", action: "", args: Node.strings)
        control("search-bar", name, label, value, action, args)
      end

      # Held down, `held_content` shows the buttons of `held_menu`.
      def context_menu
        inside(add("context")) { yield }
      end

      def held_content
        inside(add("content")) { yield }
      end

      def held_menu
        inside(add("menu")) { yield }
      end

      # A button that asks first. With `suppress:` naming a local, the dialog
      # shows a "Do not ask again" toggle (labelled `suppress_label:` when
      # given) and skips asking while that local is "true".
      def confirm(label, title:, yes:, action:, args: Node.strings, note: "", role: "", suppress: "", suppress_label: "")
        node = add("confirm")
        act(node, label, action, args, role)
        node.set("title", title)
        node.set("yes", yes)
        node.set("note", note)
        node.set("suppress", suppress)
        node.set("suppress_label", suppress_label)
        node
      end

      # A button that asks first, in an alert. With `suppress:` naming a local,
      # the alert shows a "Do not ask again" toggle (labelled `suppress_label:`
      # when given) and skips asking while that local is "true".
      def alert(label, title:, yes:, action:, args: Node.strings, note: "", role: "", cancel: "", suppress: "", suppress_label: "")
        node = add("alert")
        act(node, label, action, args, role)
        node.set("title", title)
        node.set("yes", yes)
        node.set("note", note)
        node.set("cancel", cancel)
        node.set("suppress", suppress)
        node.set("suppress_label", suppress_label)
        node
      end

      def popover(label, image: "")
        node = add("popover", label)
        node.set("image", image)
        inside(node) { yield }
      end

      # Presents a full-screen cover on iOS (a sheet on macOS). Give `link:`
      # (and optional `params:`) to open another screen, Swift view or page, or
      # give a block for inline content. With `presented:` naming a local value
      # ("true" when open), the screen controls presentation; otherwise a button
      # labelled `label` (with optional `image:`) opens it.
      def full_screen(label = "", link: "", params: Node.strings, presented: "", image: "", close: "Done")
        node = add("full-screen", label)
        node.link_params = params
        node.set("link", link)
        node.set("presented", presented)
        node.set("image", image)
        node.set("close", close)
        inside(node) { yield } if block_given?
        node
      end

      # Attaches a trailing inspector panel to its content. `presented:` names a
      # local value ("true" when open); put the panel's views inside
      # `inspector_content` and the main content beside it.
      def inspector(presented:)
        node = add("inspector")
        node.set("presented", presented)
        inside(node) { yield } if block_given?
        node
      end

      # The panel shown inside an `inspector`.
      def inspector_content
        node = add("inspector-content")
        inside(node) { yield } if block_given?
        node
      end

      # What stands where there is nothing yet.
      def empty_state(title, image:, note: "")
        node = add("empty", title)
        node.set("image", image)
        node.set("note", note)
        inside(node) { yield } if block_given?
        node
      end

      def group_box(title = "")
        inside(add("group", title)) { yield }
      end

      def labeled_value(label, value)
        node = add("labeled", label)
        node.set("value", value)
        node
      end

      def web_link(label, url:)
        node = add("web-link", label)
        node.set("url", url)
        node
      end

      # One over the other.
      def layers(align: "")
        node = add("layers")
        node.set("align", align)
        inside(node) { yield }
      end

      # "rectangle", "rounded", "circle", "capsule", "ellipse", "container" or "concentric" (from iOS 26; rounded before).
      def shape_view(style = "rectangle", color: "tint", width: "", height: "")
        node = add("shape")
        node.set("style", style)
        node.set("color", color)
        node.set("width", width)
        node.set("height", height)
        node
      end

      # `colors` is their names with spaces between. "linear", "radial",
      # "elliptical" or "angular".
      def gradient(colors, style: "linear", height: "")
        node = add("gradient")
        node.set("colors", colors)
        node.set("style", style)
        node.set("height", height)
        node
      end

      # A 2D colour mesh on a `columns` by `rows` grid (from iOS 18; linear gradient before).
      # `colors` is their names with spaces between.
      def mesh_gradient(colors, columns: "2", rows: "2", smooth: true, height: "")
        node = add("mesh")
        node.set("colors", colors)
        node.set("columns", columns)
        node.set("rows", rows)
        node.set("smooth", "false") unless smooth
        node.set("height", height)
        node
      end

      # A 2D drawing surface. The block holds `canvas_rect`, `canvas_oval`,
      # `canvas_line` and `canvas_path` primitives.
      def canvas(width: "", height: "")
        node = add("canvas")
        node.set("width", width)
        node.set("height", height)
        inside(node) { yield } if block_given?
        node
      end

      # A rectangle drawn inside a `canvas`.
      def canvas_rect(x:, y:, width:, height:, fill: "", stroke: "", line_width: "1", corner: "")
        node = add("canvas-rect")
        node.set("x", x)
        node.set("y", y)
        node.set("width", width)
        node.set("height", height)
        node.set("fill", fill)
        node.set("stroke", stroke)
        node.set("line_width", line_width)
        node.set("corner", corner)
        node
      end

      # An ellipse drawn inside a `canvas`.
      def canvas_oval(x:, y:, width:, height:, fill: "", stroke: "", line_width: "1")
        node = add("canvas-oval")
        node.set("x", x)
        node.set("y", y)
        node.set("width", width)
        node.set("height", height)
        node.set("fill", fill)
        node.set("stroke", stroke)
        node.set("line_width", line_width)
        node
      end

      # A line segment drawn inside a `canvas`.
      def canvas_line(from_x:, from_y:, to_x:, to_y:, color: "tint", line_width: "1")
        node = add("canvas-line")
        node.set("from_x", from_x)
        node.set("from_y", from_y)
        node.set("to_x", to_x)
        node.set("to_y", to_y)
        node.set("color", color)
        node.set("line_width", line_width)
        node
      end

      # A vector path drawn inside a `canvas` from SVG-like commands
      # (`M`, `L`, `H`, `V`, `Q`, `C`, `Z`).
      def canvas_path(commands, fill: "", stroke: "", line_width: "1")
        node = add("canvas-path", commands)
        node.set("fill", fill)
        node.set("stroke", stroke)
        node.set("line_width", line_width)
        node
      end

      # A standalone vector `Path` view from SVG-like commands
      # (`M`, `L`, `H`, `V`, `Q`, `C`, `Z`).
      def path_shape(commands, fill: "", stroke: "", line_width: "1", width: "", height: "")
        node = add("path", commands)
        node.set("fill", fill)
        node.set("stroke", stroke)
        node.set("line_width", line_width)
        node.set("width", width)
        node.set("height", height)
        node
      end

      def clock_text
        add("clock")
      end

      # To a moment, as ISO 8601.
      def countdown(to)
        node = add("countdown")
        node.set("value", to)
        node
      end

      # Rows of `table_line`s. Without columns, sorting, or selection, draws a
      # static `Grid` where `head: true` makes the first `table_line` titles.
      # Adding `table_column`s, `selection:`, `multiple:`, `sort:`,
      # `sort_order:`, `sortable:`, `action:`, or `sort_action:` renders
      # SwiftUI's native sortable and selectable `Table`.
      def data_table(head: true, selection: "", multiple: false, sort: "", sort_order: "", sortable: false, action: "", sort_action: "", args: Node.strings, height: "")
        node = add("table")
        node.action = action
        node.args = args
        node.set("head", "true") if head
        node.set("selection", selection)
        node.set("multiple", "true") if multiple
        node.set("sort", sort)
        node.set("sort_order", sort_order)
        node.set("sortable", "true") if sortable
        node.set("sort_action", sort_action)
        node.set("height", height)
        inside(node) { yield } if block_given?
        node
      end

      # One column in a `data_table`. `key:` identifies the column in
      # `sort_order:` / `sort_values:` (defaults to `title`). `sort_type:` is
      # "text", "number", or "date" and implies `sortable: true`.
      def table_column(title, key: "", sortable: false, sort_type: "", width: "", min_width: "", max_width: "")
        node = add("table-column", title)
        node.set("key", key)
        node.set("sortable", "true") if sortable
        node.set("sort_type", sort_type)
        node.set("width", width)
        node.set("min_width", min_width)
        node.set("max_width", max_width)
        node
      end

      # One row in a `data_table`. `id:` identifies the row for selection;
      # `sort_values:` maps column keys to explicit sortable strings when a
      # cell's formatted text differs from its sort key.
      def table_line(id: "", sort_values: Node.strings)
        node = add("line")
        node.id = id
        node.args = sort_values
        inside(node) { yield } if block_given?
        node
      end

      # Several days, as "2026-11-28,2026-11-29".
      def days_picker(name, label: "", value: "", action: "", args: Node.strings)
        control("days", name, label, value, action, args)
      end

      def paste_button(name, action: "", args: Node.strings)
        control("paste", name, "", "", action, args)
      end

      # In a list: its rows take another order under a finger. `args` then
      # hold "order", the rows' ids with commas between. Give each row an id.
      def reorderable(action:, args: Node.strings)
        node = add("reorder")
        node.action = action
        node.args = args
        inside(node) { yield }
      end

      # Two panes where there is room: an iPad, a Mac, an open iPhone Duo.
      # The block holds a `first_pane` and a `second_pane`.
      def two_panes
        inside(add("split")) { yield }
      end

      def first_pane
        inside(add("primary")) { yield }
      end

      def second_pane
        inside(add("secondary")) { yield }
      end

      # A two- or three-column NavigationSplitView: `split_sidebar` and
      # `split_detail`, with an optional `split_content` column between them.
      # `visibility` is "automatic", "all", "double" or "detail".
      def split_navigation(visibility: "")
        node = add("split-navigation")
        node.set("visibility", visibility)
        inside(node) { yield } if block_given?
        node
      end

      def split_sidebar
        node = add("split-sidebar")
        inside(node) { yield } if block_given?
        node
      end

      def split_content
        node = add("split-content")
        inside(node) { yield } if block_given?
        node
      end

      def split_detail
        node = add("split-detail")
        inside(node) { yield } if block_given?
        node
      end

      # The first of its children that fits.
      def first_that_fits
        inside(add("fit")) { yield }
      end

      def control_group
        inside(add("controls")) { yield }
      end

      # Outside a list: fields and controls in the system's form.
      def settings_form
        inside(add("form")) { yield }
      end

      # A photo the person picks, as base64 JPEG of at most 1024 points a side.
      def photo_picker(name, label: "Choose a photo", action: "", args: Node.strings)
        control("photo", name, label, "", action, args)
      end

      def qr_code(text, width: "160")
        node = add("code", text)
        node.set("width", width)
        node
      end

      def audio_player(label, url:)
        node = add("audio", label)
        node.set("url", url)
        node
      end

      # One to five stars.
      def star_rating(name, label: "", value: "0", action: "", args: Node.strings)
        control("rating", name, label, value, action, args)
      end

      # A round picture, or the initials of `name`.
      def avatar_image(name, url: "", width: "40")
        node = add("avatar", name)
        node.set("url", url)
        node.set("width", width)
        node
      end

      def chip(label, action: "", args: Node.strings, selected: false)
        node = add("chip")
        act(node, label, action, args, "")
        node.set("selected", "true") if selected
        node
      end

      def notice_banner(text, image: "info.circle", color: "tint")
        node = add("banner", text)
        node.set("image", image)
        node.set("color", color)
        node
      end

      # How a write stands, beside the record it was made on, and what can be
      # done about it:
      #
      #   write_standing note.write_status.facts, amend: "title body"
      #
      # `amend` names the columns a person may change, with spaces between. A
      # settled write is not shown without `settled: true`. The buttons are the
      # app's own: `perform` hears nothing of them, and the screen is drawn again.
      def write_standing(facts, amend: "", settled: false)
        node = add("write")
        node.args = facts
        node.set("amend", amend)
        node.set("settled", "true") if settled
        node
      end

      # Grey lines where text is on its way.
      def skeleton(lines: "3")
        node = add("skeleton")
        node.set("lines", lines)
        node
      end

      # What a finger draws, as an SVG path.
      def signature_pad(name, height: "160", action: "", args: Node.strings)
        node = control("signature", name, "", "", action, args)
        node.set("height", height)
        node
      end

      def copy_button(label, value)
        node = add("copy", label)
        node.set("value", value)
        node
      end

      # Side by side, what is `styled("glass")` in it is drawn as one piece
      # of glass that parts and meets. Before iOS 26, a plain row.
      def glass_group
        inside(add("glass")) { yield }
      end

      # Animates its content through `phases` (semicolon-separated presets like
      # "idle", "pulse", "bounce", "fade", "wiggle" or visual properties such as
      # "scale=1.1, opacity=0.8"). Without `trigger:` it cycles continuously;
      # with `trigger:` naming a local value (or `$name`), it runs each time
      # that local changes. `duration:` sets seconds per transition and
      # `animation:` sets the curve name or curve string.
      def phase_animator(phases:, trigger: "", duration: "", animation: "")
        node = add("phase-animator")
        node.set("phases", phases)
        node.set("trigger", trigger)
        node.set("duration", duration)
        node.set("animation", animation)
        inside(node) { yield } if block_given?
        node
      end

      # Animates its content along `keyframes` (semicolon-separated steps, each
      # with a duration in seconds, optional interpolation "linear", "spring",
      # "cubic" or "move", and visual properties such as "scale=1.2, opacity=0.8").
      # With `trigger:` naming a local value it runs each time that local changes;
      # otherwise it runs on appear and loops when `repeating: true`.
      def keyframe_animator(keyframes:, trigger: "", repeating: false)
        node = add("keyframe-animator")
        node.set("keyframes", keyframes)
        node.set("trigger", trigger)
        node.set("repeating", "true") if repeating
        inside(node) { yield } if block_given?
        node
      end

      # Replaces or augments its content's accessibility children using SwiftUI's
      # `.accessibilityChildren`. Put the replacement elements inside
      # `accessibility_content` alongside the visual content. Omitting
      # `accessibility_content` keeps the default accessibility children, whereas
      # an empty `accessibility_content {}` replaces them with an empty
      # container. Keep whether `accessibility_content` is declared stable across
      # renders to preserve visual `@State`.
      def accessibility_children
        node = add("accessibility-children")
        inside(node) { yield } if block_given?
        node
      end

      # Provides an alternative accessibility representation for its content using
      # SwiftUI's `.accessibilityRepresentation`. Put the representation inside
      # `accessibility_content` alongside the visual content. Omitting
      # `accessibility_content` keeps the default accessibility representation,
      # whereas an empty `accessibility_content {}` replaces it with an empty
      # container. Keep whether `accessibility_content` is declared stable across
      # renders to preserve visual `@State`.
      def accessibility_representation
        node = add("accessibility-representation")
        inside(node) { yield } if block_given?
        node
      end

      # Accessibility elements declared inside `accessibility_children` or
      # `accessibility_representation`. Omitting `accessibility_content` keeps
      # default accessibility; declaring an empty `accessibility_content {}`
      # replaces accessibility with an empty container. Keep the slot declaration
      # stable across renders to preserve visual `@State`.
      def accessibility_content
        node = add("accessibility-content")
        inside(node) { yield } if block_given?
        node
      end

      # In a toolbar: the system's Edit, which shows the handles of a list's
      # `reorderable` rows. `position` is as for a button.
      def edit_button(position: "")
        node = add("edit")
        node.set("position", position)
        node
      end

      # Triggers the enclosing `styled("on-rename", action)` action.
      # In a toolbar, `position` is as for a button.
      def rename_button(position: "")
        node = add("rename")
        node.set("position", position)
        node
      end

      # -- What a screen keeps to itself (docs/ios/motion.md): a value by name
      # that a tap, a control or a carousel writes and other elements read,
      # with no call into Ruby. It lasts while the screen is on show, and
      # reaches `perform` in `values`. A name holds no space.

      # Its first value, and again when that is another than last time.
      def local_value(name, value = "")
        root = @open.first
        line = name + " " + value.gsub("\n", " ")
        had = root.props.fetch("local", "")
        root.set("local", had.length > 0 ? had + "\n" + line : line)
        root
      end

      # Actions that write a local: button "Yes", action: local_set("answer", "yes")
      def local_set(name, value)
        "local:set " + name + " " + value
      end

      def local_toggle(name)
        "local:toggle " + name
      end

      # Adds `by`, and stays between `least` and `most`.
      def local_step(name, by, least, most)
        "local:step " + name + " " + by + " " + least + " " + most
      end

      # A local, or what is typed into the field of that name. `shows` is
      # "value", "length", or "left": how many of `limit` characters remain.
      def local_text(name, shows: "value", limit: "", before: "", after: "", style: "", tone: "")
        node = add("local-text")
        node.set("name", name)
        node.set("shows", shows)
        node.set("limit", limit)
        node.set("before", before)
        node.set("after", after)
        node.set("style", style)
        node.set("tone", tone)
        node
      end

      # One child to a page, swiped between. The local `name` is the page on
      # show, counted from 0. `peek` is how much of the next one shows.
      def carousel(name, height: "", peek: "0")
        node = add("carousel")
        node.set("name", name)
        node.set("height", height)
        node.set("peek", peek)
        inside(node) { yield }
      end

      # A dot for each page. A tap or a VoiceOver swipe goes to it.
      def carousel_dots(name, count, label: "Page")
        node = add("dots", label)
        node.set("name", name)
        node.set("count", count)
        node
      end

      # Outside a list: its children take another order under a finger held
      # on one. `args` then hold "order", the ids with commas between, as for
      # `reorderable`. Give each child an id, with `keyed` or `row id:`.
      def drag_order(action:, args: Node.strings, axis: "vertical")
        node = add("drag-order")
        node.action = action
        node.args = args
        node.set("axis", axis)
        inside(node) { yield }
      end

      private

      def control(kind, name, label, value, action, args)
        node = add(kind, label)
        node.action = action
        node.args = args
        node.set("name", name)
        node.set("value", value)
        node
      end

      def bounds(node, min, max, step)
        node.set("min", min)
        node.set("max", max)
        node.set("step", step)
        node
      end

      def media(node, url, label, height)
        node.set("url", url)
        node.set("label", label)
        node.set("height", height)
        node
      end

      def add(kind, text = "")
        node = Node.new(kind)
        node.text = text
        @open.last.children << node
        node
      end

      def inside(node)
        @open << node
        yield
        @open.pop
        node
      end

      def act(node, label, action, args, role)
        node.text = label
        node.action = action
        node.args = args
        node.set("role", role)
      end

      # The screen a button or a menu's item opens, and how.
      def leads(node, link, replace, sheet, params)
        places = 0
        places += 1 if link.length > 0
        places += 1 if replace.length > 0
        places += 1 if sheet.length > 0
        raise ArgumentError, "Give a button or a menu's item one of link:, replace: or sheet:" if places > 1
        node.link_params = params
        node.set("link", link)
        node.set("replace", replace)
        node.set("sheet", sheet)
      end

      def typed(name, type, value)
        node = add("prop", value)
        node.set("name", name)
        node.set("type", type)
        node
      end
    end
  end
end
