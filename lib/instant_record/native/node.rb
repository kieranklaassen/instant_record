module InstantRecord
  module Native
    # One element of a screen. Every element is this class with these fields,
    # whatever it draws: the compiler that builds the phone app infers one type
    # for a whole tree, and the renderer switches on `kind`.
    #
    # `link_params` are the params of the screen a link opens ("params" in the
    # JSON). The accessor is not called `params`: the compiler types a method
    # by its name across the whole app, and a Rails app already has a `params`
    # that holds anything.
    class Node
      # The phone's compiler reads these (inline RBS): each is a hash of
      # strings, and a screen that hands it any other kind fails the build.
      # @rbs @link_params: Hash[String, String]
      # @rbs @args: Hash[String, String]
      # @rbs @props: Hash[String, String]

      attr_reader :kind, :props, :children
      attr_accessor :id, :text, :action, :link_params, :args

      def initialize(kind)
        @kind = kind
        @id = ""
        @text = ""
        @action = ""
        @link_params = Node.strings
        @args = Node.strings
        @props = Node.strings
        @children = []
      end

      # An empty hash of strings by name. Not `{}`: the phone's compiler types
      # a hash by what it holds, an empty literal holds nothing it can go by,
      # and it would then treat a hash of strings given in its place as
      # another kind of hash.
      #: () -> Hash[String, String]
      def self.strings
        none = { "" => "" }
        none.clear
        none
      end

      def set(name, value)
        @props[name] = value if value.length > 0
      end

      # One of SwiftUI's modifiers, in the order they are given:
      #
      #   text("Hello").styled("font", "title2").styled("padding", "12")
      #
      # docs/ios/elements.md lists them. One the app does not know does nothing,
      # and in development it is told of (InstantRecord::Native::Vocabulary).
      def styled(name, value = "")
        line = value.length > 0 ? name + " " + value.gsub("\n", " ") : name
        had = @props.fetch("with", "")
        @props["with"] = had.length > 0 ? had + "\n" + line : line
        self
      end

      # Who this is, when the screen is drawn again: what is put in, moved or
      # taken out of an `animate`d list or stack is then known from the rest.
      def keyed(id)
        @id = id
        self
      end

      # -- Gestures (docs/ios/motion.md). SwiftUI follows the finger, and Ruby
      # hears of it once, when it ends, as `perform(action, args, values)`.
      # `label` is the action's name for who uses VoiceOver.

      # It follows the finger along `axis` ("horizontal", "vertical" or
      # "any"), and springs back. Beyond `threshold` points the action is
      # performed, with "x", "y" and "edge" in `values`.
      def on_drag(action, args: Node.strings, axis: "any", threshold: "60", label: "")
        gesture = gesture_node("drag", action, args, label)
        gesture.set("axis", axis)
        gesture.set("threshold", threshold)
        add_gesture(gesture)
      end

      # A card that leaves by `edge` ("leading", "trailing", "top" or
      # "bottom"), and then performs. One call for each edge.
      def on_swipe_away(action, edge:, args: Node.strings, threshold: "110", label: "")
        gesture = gesture_node("swipe", action, args, label)
        gesture.set("edge", edge)
        gesture.set("threshold", threshold)
        add_gesture(gesture)
      end

      def on_hold(action, args: Node.strings, seconds: "0.5", label: "")
        gesture = gesture_node("hold", action, args, label)
        gesture.set("seconds", seconds)
        add_gesture(gesture)
      end

      # "scale" in `values`, between `least` and `most`.
      def on_pinch(action, args: Node.strings, least: "0.5", most: "4", label: "")
        gesture = gesture_node("pinch", action, args, label)
        gesture.set("least", least)
        gesture.set("most", most)
        add_gesture(gesture)
      end

      # "degrees" in `values`. `step` is how far the accessible action turns.
      def on_turn(action, args: Node.strings, step: "90", label: "")
        gesture = gesture_node("turn", action, args, label)
        gesture.set("step", step)
        add_gesture(gesture)
      end

      def on_taps(action, count: "2", args: Node.strings, label: "")
        gesture = gesture_node("taps", action, args, label)
        gesture.set("count", count)
        add_gesture(gesture)
      end

      # A pull on a `list` or a `scroll`, in place of `refreshable`. The app
      # syncs after it.
      def on_pull(action, args: Node.strings, label: "")
        @props.delete("refresh")
        add_gesture(gesture_node("pull", action, args, label))
      end

      # One line of "with", so that an element with no gesture carries nothing
      # for it. It is a node, written as any other.
      def gesture_node(kind, action, args, label)
        gesture = Node.new(kind)
        gesture.action = action
        gesture.args = args
        gesture.text = label
        gesture
      end

      def add_gesture(gesture)
        styled("gesture", gesture.json)
      end

      # Written by hand so the compiled app and CRuby produce the same bytes.
      # Not `to_json`: JSON.generate calls that with an argument, and the
      # compiled app's runtime gives every object one of its own.
      def json
        out = +""
        write(out)
        out
      end

      def write(out)
        out << "{\"kind\":" << Node.quote(@kind)
        out << ",\"id\":" << Node.quote(@id)
        out << ",\"text\":" << Node.quote(@text)
        out << ",\"action\":" << Node.quote(@action)
        # Three loops and not one method called three times: the phone's
        # compiler gives each hash the type of what it was handed, and a
        # shared method would have to convert between them.
        out << ",\"params\":{"
        first = true
        @link_params.each do |name, value|
          out << "," unless first
          first = false
          out << Node.quote(name.to_s) << ":" << Node.quote(value.to_s)
        end
        out << "}"
        out << ",\"args\":{"
        first = true
        @args.each do |name, value|
          out << "," unless first
          first = false
          out << Node.quote(name.to_s) << ":" << Node.quote(value.to_s)
        end
        out << "}"
        out << ",\"props\":{"
        first = true
        @props.each do |name, value|
          out << "," unless first
          first = false
          out << Node.quote(name.to_s) << ":" << Node.quote(value.to_s)
        end
        out << "}"
        out << ",\"children\":["
        first = true
        @children.each do |child|
          out << "," unless first
          first = false
          child.write(out)
        end
        out << "]}"
      end

      HEX = "0123456789abcdef".freeze

      # What JSON does not take as it is.
      ESCAPED = /["\\\x00-\x1f]/

      # Broken UTF-8 goes through character by character: the compiled app
      # writes it as it is, and a regular expression refuses it.
      def self.quote(value)
        return "\"" + value.gsub(ESCAPED) { |char| escape(char) } + "\"" if value.valid_encoding?

        out = +"\""
        value.each_char { |char| out << escape(char) }
        out << "\""
        out
      end

      def self.escape(char)
        case char
        when "\"" then "\\\""
        when "\\" then "\\\\"
        when "\n" then "\\n"
        when "\r" then "\\r"
        when "\t" then "\\t"
        else
          code = char.ord
          code < 32 ? "\\u00" + HEX[code / 16] + HEX[code % 16] : char
        end
      end
    end
  end
end
