# frozen_string_literal: true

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
      LINES = ["", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10"].freeze
      private_constant :LINES

      # @rbs @root: InstantRecord::Native::Node

      # `params` are what the screen was opened with, strings by name. Every
      # hash a screen gives to `params:` or `args:` holds strings too: write
      # `entry.id.to_s` for a value that comes from a record, since the
      # phone's compiler types a hash by what it holds and refuses another.
      def initialize(params = Node.empty_strings)
        open_with(params)
        @root = nil
        @current_children = nil
        nil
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
        root = Node.new("screen", "", Node::SAFE_KIND)
        @root = root
        @current_children = root.children
        body
        root
      end

      def json
        render.json
      end

      # A navigation bar with a title over whatever the block holds.
      def navigation(title: "")
        node = add("navigation")
        node.set_p1("title", title) unless title.empty?
        parent = @current_children
        @current_children = node.children
        yield
        @current_children = parent
        node
      end

      # `refreshable: true` lets a pull on the list sync and draw it again.
      def list(refreshable: false)
        node = add("list")
        node.set_p1("refresh", "true", Node::SAFE_P1_KV) if refreshable
        if block_given?
          parent = @current_children
          @current_children = node.children
          yield
          @current_children = parent
        end
        node
      end

      def section(title = "")
        node = add("section", title)
        parent = @current_children
        @current_children = node.children
        yield
        @current_children = parent
        node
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
      def row(id: "", link: "", params: Node.empty_strings)
        node = add("row")
        node.id = id unless id.empty?
        node.link_params = params
        node.set_p1("link", link) unless link.empty?
        parent = @current_children
        @current_children = node.children
        yield
        @current_children = parent
        node
      end

      # Elements side by side ("horizontal") or one under another ("vertical").
      def stack(axis = "vertical")
        node = add("stack")
        node.set_p1("axis", axis) unless axis.empty?
        parent = @current_children
        @current_children = node.children
        yield
        @current_children = parent
        node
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
        if lines > 0
          ls = lines <= 10 ? LINES[lines] : lines.to_s
          if style.empty?
            if tone.empty?
              node.set_p1("lines", ls, Node::SAFE_P1_KV)
            else
              node.set_p2("tone", tone, "lines", ls, Node::SAFE_P2_KEYS_V2)
            end
          elsif tone.empty?
            node.set_p2("style", style, "lines", ls, Node::SAFE_P2_KEYS_V2)
          else
            node.set_p3("style", style, "tone", tone, "lines", ls, Node::SAFE_P3_KEYS_V3)
          end
        elsif !style.empty?
          if tone.empty?
            node.set_p1("style", style)
          else
            node.set_p2("style", style, "tone", tone)
          end
        elsif !tone.empty?
          node.set_p1("tone", tone)
        end
        node
      end

      # A moment, as ISO 8601. The phone writes it out in its own language and
      # time zone. `style` and `tone` are as for text.
      def date(iso8601, style: "", tone: "")
        node = add("date", iso8601)
        if !style.empty?
          if tone.empty?
            node.set_p1("style", style)
          else
            node.set_p2("style", style, "tone", tone)
          end
        elsif !tone.empty?
          node.set_p1("tone", tone)
        end
        node
      end

      # An icon by what it means: "person", "filter", "archive", "inbox",
      # "unread", "read", "send", "compose". The renderer picks the platform's
      # symbol for it and says its name aloud. A name it does not know is
      # used as the platform's own, such as "envelope.badge".
      def image(name, tone: "")
        node = add("image", name)
        node.set_p1("tone", tone) unless tone.empty?
        node
      end

      # In a toolbar, `position` is "leading" or "trailing". A button given a
      # block is a menu, and the block holds its items. One given a `link`,
      # `replace` or `sheet` opens that screen with `params`, as a menu's item
      # does.
      def button(label, action: "", args: Node.empty_strings, link: "", replace: "", sheet: "", params: Node.empty_strings, role: "", image: "", position: "")
        node = add("button", label)
        node.action = action unless action.empty?
        node.args = args
        node.set_prop("role", role) unless role.empty?
        leads(node, link, replace, sheet, params)
        node.set_prop("image", image) unless image.empty?
        node.set_prop("position", position) unless position.empty?
        inside(node) { yield } if block_given?
        node
      end

      # One line of a menu. With an `action` it is performed like a button's.
      # With a `link` it opens that screen with `params` over this one, as a
      # row does. With `replace` the screen it names takes the place of the
      # first screen, as choosing another account does. With `sheet` the screen
      # it names comes up over this one and is dismissed, not gone back from.
      # `selected` gives it a tick.
      def item(title, action: "", args: Node.empty_strings, link: "", replace: "", sheet: "", params: Node.empty_strings, image: "", role: "", selected: false)
        node = add("item", title)
        node.action = action unless action.empty?
        node.args = args
        node.set_prop("role", role) unless role.empty?
        leads(node, link, replace, sheet, params)
        node.set_prop("image", image) unless image.empty?
        node.set_prop_safe("selected", "true") if selected
        node
      end

      # A swipe on the row that holds it. `edge` is "trailing" or "leading".
      def swipe(label, action:, args: Node.empty_strings, role: "", edge: "", image: "")
        node = add("swipe", label)
        node.action = action unless action.empty?
        node.args = args
        if !role.empty? && !edge.empty? && !image.empty?
          node.set_p3("role", role, "edge", edge, "image", image)
        else
          node.set_prop("role", role) unless role.empty?
          node.set_prop("edge", edge) unless edge.empty?
          node.set_prop("image", image) unless image.empty?
        end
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
        node.set_p1("query", query) unless query.empty?
        node
      end

      private

      def add(kind, text = "")
        node = Node.new(kind, text, Node::SAFE_KIND)
        @current_children << node
        node
      end

      def inside(node)
        parent = @current_children
        @current_children = node.children
        yield
        @current_children = parent
        node
      end

      def act(node, label, action, args, role)
        node.text = label
        node.action = action
        node.args = args
        node.set_prop("role", role) unless role.empty?
      end

      # The screen a button or a menu's item opens, and how.
      def leads(node, link, replace, sheet, params)
        places = 0
        places += 1 if link.length > 0
        places += 1 if replace.length > 0
        places += 1 if sheet.length > 0
        raise ArgumentError, "Give a button or a menu's item one of link:, replace: or sheet:" if places > 1
        node.link_params = params
        node.set_prop("link", link) unless link.empty?
        node.set_prop("replace", replace) unless replace.empty?
        node.set_prop("sheet", sheet) unless sheet.empty?
      end
    end
  end
end

require_relative "screen/components"
require_relative "screen/bars_and_navigation"
require_relative "screen/controls"
require_relative "screen/media_and_data"
require_relative "screen/containers_and_presentations"
require_relative "screen/graphics"
require_relative "screen/motion_and_local_state"
