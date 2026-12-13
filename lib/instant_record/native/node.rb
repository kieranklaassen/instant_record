# frozen_string_literal: true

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

      attr_reader :kind
      attr_accessor :id, :text, :action
      attr_writer :link_params, :args

      # Shared frozen sentinels for freshly constructed nodes: most nodes never
      # populate link_params or args, and leaf nodes never populate children.
      # Accessors and mutators copy on demand so the public API stays mutable
      # and Spinel still types each hash field as Hash[String, String].
      EMPTY_STRINGS = begin
        none = { "" => "" }
        none.clear
        none.freeze
      end
      private_constant :EMPTY_STRINGS

      EMPTY_CHILDREN = [].freeze
      private_constant :EMPTY_CHILDREN

      def initialize(kind)
        @kind = kind
        @id = ""
        @text = ""
        @action = ""
        @link_params = EMPTY_STRINGS
        @args = EMPTY_STRINGS
        @props = EMPTY_STRINGS
        @children = EMPTY_CHILDREN
      end

      # An empty hash of strings by name. Not `{}`: the phone's compiler types
      # a hash by what it holds, an empty literal holds nothing it can go by,
      # and it would then treat a hash of strings given in its place as
      # another kind of hash.
      #: () -> Hash[String, String]
      def self.strings
        EMPTY_STRINGS.dup
      end

      def props
        @props = EMPTY_STRINGS.dup if @props.equal?(EMPTY_STRINGS)
        @props
      end

      def link_params
        @link_params = EMPTY_STRINGS.dup if @link_params.equal?(EMPTY_STRINGS)
        @link_params
      end

      def args
        @args = EMPTY_STRINGS.dup if @args.equal?(EMPTY_STRINGS)
        @args
      end

      def children
        @children = [] if @children.equal?(EMPTY_CHILDREN)
        @children
      end

      def set(name, value)
        return if value.empty?

        @props = EMPTY_STRINGS.dup if @props.equal?(EMPTY_STRINGS)
        @props[name] = value
      end

      # One of SwiftUI's modifiers, in the order they are given:
      #
      #   text("Hello").styled("font", "title2").styled("padding", "12")
      #
      # docs/ios/elements.md lists them. One the app does not know does nothing,
      # and in development it is told of (InstantRecord::Native::Vocabulary).
      def styled(name, value = "")
        line = value.empty? ? name : "#{name} #{value.include?("\n") ? value.gsub("\n", " ") : value}"
        @props = EMPTY_STRINGS.dup if @props.equal?(EMPTY_STRINGS)
        had = @props["with"]
        @props["with"] = had && !had.empty? ? "#{had}\n#{line}" : line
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
      def on_drag(action, args: Node.strings, axis: "any", threshold: "60", label: "", priority: "")
        gesture = gesture_node("drag", action, args, label)
        gesture.set("axis", axis)
        gesture.set("threshold", threshold)
        gesture.set("priority", priority)
        add_gesture(gesture)
      end

      # A card that leaves by `edge` ("leading", "trailing", "top" or
      # "bottom"), and then performs. One call for each edge.
      def on_swipe_away(action, edge:, args: Node.strings, threshold: "110", label: "", priority: "")
        gesture = gesture_node("swipe", action, args, label)
        gesture.set("edge", edge)
        gesture.set("threshold", threshold)
        gesture.set("priority", priority)
        add_gesture(gesture)
      end

      def on_hold(action, args: Node.strings, seconds: "0.5", label: "", priority: "")
        gesture = gesture_node("hold", action, args, label)
        gesture.set("seconds", seconds)
        gesture.set("priority", priority)
        add_gesture(gesture)
      end

      # "scale" in `values`, between `least` and `most`.
      def on_pinch(action, args: Node.strings, least: "0.5", most: "4", label: "", priority: "")
        gesture = gesture_node("pinch", action, args, label)
        gesture.set("least", least)
        gesture.set("most", most)
        gesture.set("priority", priority)
        add_gesture(gesture)
      end

      # "degrees" in `values`. `step` is how far the accessible action turns.
      def on_turn(action, args: Node.strings, step: "90", label: "", priority: "")
        gesture = gesture_node("turn", action, args, label)
        gesture.set("step", step)
        gesture.set("priority", priority)
        add_gesture(gesture)
      end

      def on_taps(action, count: "2", args: Node.strings, label: "", priority: "")
        gesture = gesture_node("taps", action, args, label)
        gesture.set("count", count)
        gesture.set("priority", priority)
        add_gesture(gesture)
      end

      # A pull on a `list` or a `scroll`, in place of `refreshable`. The app
      # syncs after it.
      def on_pull(action, args: Node.strings, label: "")
        @props.delete("refresh") unless @props.equal?(EMPTY_STRINGS)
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
        out << '{"kind":"'
        Node.write_escaped(out, @kind)

        if @id.empty?
          if @text.empty?
            out << '","id":"","text":""'
          else
            out << '","id":"","text":"'
            Node.write_escaped(out, @text)
            out << '"'
          end
        else
          out << '","id":"'
          Node.write_escaped(out, @id)
          if @text.empty?
            out << '","text":""'
          else
            out << '","text":"'
            Node.write_escaped(out, @text)
            out << '"'
          end
        end

        # Three loops and not one method called three times: the phone's
        # compiler gives each hash the type of what it was handed, and a
        # shared method would have to convert between them.
        if @action.empty? && @link_params.empty? && @args.empty?
          out << ',"action":"","params":{},"args":{}'
        else
          if @action.empty?
            out << ',"action":""'
          else
            out << ',"action":"'
            Node.write_escaped(out, @action)
            out << '"'
          end

          if @link_params.empty?
            out << ',"params":{}'
          else
            out << ',"params":{'
            sep = '"'
            @link_params.each do |name, value|
              out << sep
              sep = '","'
              Node.write_escaped(out, name.to_s)
              out << '":"'
              Node.write_escaped(out, value.to_s)
            end
            out << '"}'
          end

          if @args.empty?
            out << ',"args":{}'
          else
            out << ',"args":{'
            sep = '"'
            @args.each do |name, value|
              out << sep
              sep = '","'
              Node.write_escaped(out, name.to_s)
              out << '":"'
              Node.write_escaped(out, value.to_s)
            end
            out << '"}'
          end
        end

        if @props.empty?
          out << ',"props":{}'
        else
          out << ',"props":{'
          sep = '"'
          @props.each do |name, value|
            out << sep
            sep = '","'
            Node.write_escaped(out, name.to_s)
            out << '":"'
            Node.write_escaped(out, value.to_s)
          end
          out << '"}'
        end

        if @children.empty?
          out << ',"children":[]}'
        else
          out << ',"children":['
          first = true
          @children.each do |child|
            out << "," unless first
            first = false
            child.write(out)
          end
          out << "]}"
        end
      end

      HEX = "0123456789abcdef".freeze

      # What JSON does not take as it is.
      ESCAPED = /["\\\x00-\x1f]/

      ESCAPE_MAP = {
        "\"" => "\\\"",
        "\\" => "\\\\",
        "\n" => "\\n",
        "\r" => "\\r",
        "\t" => "\\t",
        "\x00" => "\\u0000", "\x01" => "\\u0001", "\x02" => "\\u0002", "\x03" => "\\u0003",
        "\x04" => "\\u0004", "\x05" => "\\u0005", "\x06" => "\\u0006", "\x07" => "\\u0007",
        "\x08" => "\\u0008", "\x0b" => "\\u000b", "\x0c" => "\\u000c", "\x0e" => "\\u000e",
        "\x0f" => "\\u000f", "\x10" => "\\u0010", "\x11" => "\\u0011", "\x12" => "\\u0012",
        "\x13" => "\\u0013", "\x14" => "\\u0014", "\x15" => "\\u0015", "\x16" => "\\u0016",
        "\x17" => "\\u0017", "\x18" => "\\u0018", "\x19" => "\\u0019", "\x1a" => "\\u001a",
        "\x1b" => "\\u001b", "\x1c" => "\\u001c", "\x1d" => "\\u001d", "\x1e" => "\\u001e",
        "\x1f" => "\\u001f"
      }.freeze
      private_constant :ESCAPE_MAP

      # Appends the escaped JSON body of `value` (without outer quotes) directly
      # into `out`, avoiding temporary string allocations on clean strings.
      def self.write_escaped(out, value)
        return out if value.empty?

        if value.valid_encoding? && !ESCAPED.match?(value)
          out << value
        else
          write_escaped_slow(out, value)
        end
      end

      def self.write_escaped_slow(out, value)
        if value.valid_encoding?
          out << value.gsub(ESCAPED, ESCAPE_MAP)
        else
          value.each_char { |char| out << escape(char) }
          out
        end
      end

      # Broken UTF-8 goes through character by character: the compiled app
      # writes it as it is, and a regular expression refuses it.
      def self.quote(value)
        if value.valid_encoding?
          return "\"" + value + "\"" if value.empty? || !ESCAPED.match?(value)

          return "\"" + value.gsub(ESCAPED, ESCAPE_MAP) + "\""
        end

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
