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
      # @rbs @kind: String
      # @rbs @id: String
      # @rbs @text: String
      # @rbs @action: String
      # @rbs @link_params: Hash[String, String]
      # @rbs @args: Hash[String, String]
      # @rbs @props: Hash[String, String]
      # @rbs @p1k: String
      # @rbs @p1v: String
      # @rbs @p2k: String
      # @rbs @p2v: String
      # @rbs @p3k: String
      # @rbs @p3v: String
      # @rbs @safe: Integer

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

      # Bitmask flags for `@safe` marking fields known at construction time to
      # be frozen ASCII tokens that need no JSON escaping.
      SAFE_KIND = 1
      SAFE_P1K  = 2
      SAFE_P1V  = 4
      SAFE_P2K  = 8
      SAFE_P2V  = 16
      SAFE_P3K  = 32
      SAFE_P3V  = 64
      private_constant :SAFE_KIND, :SAFE_P1K, :SAFE_P1V, :SAFE_P2K, :SAFE_P2V, :SAFE_P3K, :SAFE_P3V

      def initialize(kind, text = "", safe = 0)
        @kind = kind
        @id = ""
        @text = text
        @action = ""
        @link_params = EMPTY_STRINGS
        @args = EMPTY_STRINGS
        @props = EMPTY_STRINGS
        @children = EMPTY_CHILDREN
        @p1k = ""
        @p1v = ""
        @p2k = ""
        @p2v = ""
        @p3k = ""
        @p3v = ""
        @safe = safe
      end

      # An empty hash of strings by name. Not `{}`: the phone's compiler types
      # a hash by what it holds, an empty literal holds nothing it can go by,
      # and it would then treat a hash of strings given in its place as
      # another kind of hash.
      #: () -> Hash[String, String]
      def self.strings
        EMPTY_STRINGS.dup
      end

      # Shared frozen empty Hash[String, String] for default parameter values
      # in Screen/Node methods; Node accessors copy on demand before mutation.
      #: () -> Hash[String, String]
      def self.empty_strings
        EMPTY_STRINGS
      end

      def props
        materialize_props if @props.equal?(EMPTY_STRINGS)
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

        if @props.equal?(EMPTY_STRINGS) && name.is_a?(String) && !name.empty?
          if @p1k.empty?
            @p1k = name
            @p1v = value
            return
          elsif @p1k == name
            @p1v = value
            @safe &= ~SAFE_P1V
            return
          elsif @p2k.empty?
            @p2k = name
            @p2v = value
            return
          elsif @p2k == name
            @p2v = value
            @safe &= ~SAFE_P2V
            return
          elsif @p3k.empty?
            @p3k = name
            @p3v = value
            return
          elsif @p3k == name
            @p3v = value
            @safe &= ~SAFE_P3V
            return
          end
          materialize_props
        elsif @props.equal?(EMPTY_STRINGS)
          materialize_props
        end
        @props[name] = value
        nil
      end

      # Internal fast path for Screen methods passing a known-safe ASCII key.
      def set_prop(name, value)
        return if value.empty?

        if @props.equal?(EMPTY_STRINGS)
          if @p1k.empty?
            @p1k = name
            @p1v = value
            @safe |= SAFE_P1K
            return
          elsif @p1k == name
            @p1v = value
            @safe &= ~SAFE_P1V
            return
          elsif @p2k.empty?
            @p2k = name
            @p2v = value
            @safe |= SAFE_P2K
            return
          elsif @p2k == name
            @p2v = value
            @safe &= ~SAFE_P2V
            return
          elsif @p3k.empty?
            @p3k = name
            @p3v = value
            @safe |= SAFE_P3K
            return
          elsif @p3k == name
            @p3v = value
            @safe &= ~SAFE_P3V
            return
          end
          materialize_props
        end
        @props[name] = value
        nil
      end

      # Internal fast path for Screen methods passing a known-safe ASCII key
      # and value (e.g. "true", "false", small positive integers).
      def set_prop_safe(name, value)
        return if value.empty?

        if @props.equal?(EMPTY_STRINGS)
          if @p1k.empty?
            @p1k = name
            @p1v = value
            @safe |= (SAFE_P1K | SAFE_P1V)
            return
          elsif @p1k == name
            @p1v = value
            @safe |= SAFE_P1V
            return
          elsif @p2k.empty?
            @p2k = name
            @p2v = value
            @safe |= (SAFE_P2K | SAFE_P2V)
            return
          elsif @p2k == name
            @p2v = value
            @safe |= SAFE_P2V
            return
          elsif @p3k.empty?
            @p3k = name
            @p3v = value
            @safe |= (SAFE_P3K | SAFE_P3V)
            return
          elsif @p3k == name
            @p3v = value
            @safe |= SAFE_P3V
            return
          end
          materialize_props
        end
        @props[name] = value
        nil
      end

      # Fast single-step inline prop initializers for freshly created Screen nodes.
      def set_p1(k1, v1, safe = SAFE_P1K)
        @p1k = k1
        @p1v = v1
        @safe |= safe
        nil
      end

      def set_p2(k1, v1, k2, v2, safe = SAFE_P1K | SAFE_P2K)
        @p1k = k1
        @p1v = v1
        @p2k = k2
        @p2v = v2
        @safe |= safe
        nil
      end

      def set_p3(k1, v1, k2, v2, k3, v3, safe = SAFE_P1K | SAFE_P2K | SAFE_P3K)
        @p1k = k1
        @p1v = v1
        @p2k = k2
        @p2v = v2
        @p3k = k3
        @p3v = v3
        @safe |= safe
        nil
      end

      # One of SwiftUI's modifiers, in the order they are given:
      #
      #   text("Hello").styled("font", "title2").styled("padding", "12")
      #
      # docs/ios/elements.md lists them. One the app does not know does nothing,
      # and in development it is told of (InstantRecord::Native::Vocabulary).
      def styled(name, value = "")
        if @props.equal?(EMPTY_STRINGS)
          if @p1k.empty?
            @p1k = "with"
            @p1v = format_style(name, value)
            @safe |= SAFE_P1K
            return self
          elsif @p1k == "with"
            @p1v = append_style(@p1v, name, value)
            @safe &= ~SAFE_P1V
            return self
          elsif @p2k.empty?
            @p2k = "with"
            @p2v = format_style(name, value)
            @safe |= SAFE_P2K
            return self
          elsif @p2k == "with"
            @p2v = append_style(@p2v, name, value)
            @safe &= ~SAFE_P2V
            return self
          elsif @p3k.empty?
            @p3k = "with"
            @p3v = format_style(name, value)
            @safe |= SAFE_P3K
            return self
          elsif @p3k == "with"
            @p3v = append_style(@p3v, name, value)
            @safe &= ~SAFE_P3V
            return self
          end
          materialize_props
        end
        had = @props["with"]
        @props["with"] = had && !had.empty? ? append_style(had, name, value) : format_style(name, value)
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
      def on_drag(action, args: EMPTY_STRINGS, axis: "any", threshold: "60", label: "", priority: "")
        gesture = gesture_node("drag", action, args, label)
        gesture.set_prop("axis", axis)
        gesture.set_prop("threshold", threshold)
        gesture.set_prop("priority", priority)
        add_gesture(gesture)
      end

      # A card that leaves by `edge` ("leading", "trailing", "top" or
      # "bottom"), and then performs. One call for each edge.
      def on_swipe_away(action, edge:, args: EMPTY_STRINGS, threshold: "110", label: "", priority: "")
        gesture = gesture_node("swipe", action, args, label)
        gesture.set_prop("edge", edge)
        gesture.set_prop("threshold", threshold)
        gesture.set_prop("priority", priority)
        add_gesture(gesture)
      end

      def on_hold(action, args: EMPTY_STRINGS, seconds: "0.5", label: "", priority: "")
        gesture = gesture_node("hold", action, args, label)
        gesture.set_prop("seconds", seconds)
        gesture.set_prop("priority", priority)
        add_gesture(gesture)
      end

      # "scale" in `values`, between `least` and `most`.
      def on_pinch(action, args: EMPTY_STRINGS, least: "0.5", most: "4", label: "", priority: "")
        gesture = gesture_node("pinch", action, args, label)
        gesture.set_prop("least", least)
        gesture.set_prop("most", most)
        gesture.set_prop("priority", priority)
        add_gesture(gesture)
      end

      # "degrees" in `values`. `step` is how far the accessible action turns.
      def on_turn(action, args: EMPTY_STRINGS, step: "90", label: "", priority: "")
        gesture = gesture_node("turn", action, args, label)
        gesture.set_prop("step", step)
        gesture.set_prop("priority", priority)
        add_gesture(gesture)
      end

      def on_taps(action, count: "2", args: EMPTY_STRINGS, label: "", priority: "")
        gesture = gesture_node("taps", action, args, label)
        gesture.set_prop("count", count)
        gesture.set_prop("priority", priority)
        add_gesture(gesture)
      end

      # A pull on a `list` or a `scroll`, in place of `refreshable`. The app
      # syncs after it.
      def on_pull(action, args: EMPTY_STRINGS, label: "")
        if @props.equal?(EMPTY_STRINGS)
          materialize_props unless @p1k.empty?
        end
        @props.delete("refresh") unless @props.equal?(EMPTY_STRINGS)
        add_gesture(gesture_node("pull", action, args, label))
      end

      # One line of "with", so that an element with no gesture carries nothing
      # for it. It is a node, written as any other.
      def gesture_node(kind, action, args, label)
        gesture = Node.new(kind, label, SAFE_KIND)
        gesture.action = action
        gesture.args = args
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
        write_fast(out)
        out
      rescue ArgumentError
        out.clear
        write_safe(out)
        out
      end

      def write(out)
        mark = out.bytesize
        write_fast(out)
        out
      rescue ArgumentError
        out.replace(out.byteslice(0, mark))
        write_safe(out)
        out
      end

      # Fast recursive writer assuming valid UTF-8 strings (the universal case).
      # Any invalid byte sequence raises ArgumentError from ESCAPED.match? and is
      # caught once at the top-level #json / #write to replay through #write_safe.
      def write_fast(out)
        out << '{"kind":"'
        if (@safe & SAFE_KIND) != 0
          out << @kind
        elsif !@kind.empty?
          out << (ESCAPED.match?(@kind) ? @kind.gsub(ESCAPED, ESCAPE_MAP) : @kind)
        end

        if @id.empty? && @action.empty? && @link_params.empty? && @args.empty?
          if @text.empty?
            if !@p1k.empty?
              out << '","id":"","text":"","action":"","params":{},"args":{},"props":{"'
            elsif @props.empty?
              if @children.empty?
                out << '","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":[]}'
                return out
              end
              out << '","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":['
              i = 0
              len = @children.length
              while i < len
                out << "," if i > 0
                @children[i].write_fast(out)
                i += 1
              end
              out << "]}"
              return out
            else
              out << '","id":"","text":"","action":"","params":{},"args":{},"props":'
              write_fast_hash_props(out)
              return write_fast_children(out)
            end
          else
            out << '","id":"","text":"'
            out << (ESCAPED.match?(@text) ? @text.gsub(ESCAPED, ESCAPE_MAP) : @text)
            if !@p1k.empty?
              out << '","action":"","params":{},"args":{},"props":{"'
            elsif @props.empty?
              if @children.empty?
                out << '","action":"","params":{},"args":{},"props":{},"children":[]}'
                return out
              end
              out << '","action":"","params":{},"args":{},"props":{},"children":['
              i = 0
              len = @children.length
              while i < len
                out << "," if i > 0
                @children[i].write_fast(out)
                i += 1
              end
              out << "]}"
              return out
            else
              out << '","action":"","params":{},"args":{},"props":'
              write_fast_hash_props(out)
              return write_fast_children(out)
            end
          end
        else
          if @id.empty?
            if @text.empty?
              out << '","id":"","text":""'
            else
              out << '","id":"","text":"'
              out << (ESCAPED.match?(@text) ? @text.gsub(ESCAPED, ESCAPE_MAP) : @text) << '"'
            end
          else
            out << '","id":"'
            out << (ESCAPED.match?(@id) ? @id.gsub(ESCAPED, ESCAPE_MAP) : @id)
            if @text.empty?
              out << '","text":""'
            else
              out << '","text":"'
              out << (ESCAPED.match?(@text) ? @text.gsub(ESCAPED, ESCAPE_MAP) : @text) << '"'
            end
          end

          write_fast_action_params_args(out)

          if !@p1k.empty?
            out << ',"props":{"'
          elsif @props.empty?
            if @children.empty?
              out << ',"props":{},"children":[]}'
              return out
            end
            out << ',"props":{},"children":['
            i = 0
            len = @children.length
            while i < len
              out << "," if i > 0
              @children[i].write_fast(out)
              i += 1
            end
            out << "]}"
            return out
          else
            out << ',"props":'
            write_fast_hash_props(out)
            return write_fast_children(out)
          end
        end

        if (@safe & SAFE_P1K) != 0
          out << @p1k << '":"'
        else
          out << (ESCAPED.match?(@p1k) ? @p1k.gsub(ESCAPED, ESCAPE_MAP) : @p1k) << '":"'
        end
        if (@safe & SAFE_P1V) != 0
          out << @p1v
        else
          out << (ESCAPED.match?(@p1v) ? @p1v.gsub(ESCAPED, ESCAPE_MAP) : @p1v)
        end

        unless @p2k.empty?
          out << '","'
          if (@safe & SAFE_P2K) != 0
            out << @p2k << '":"'
          else
            out << (ESCAPED.match?(@p2k) ? @p2k.gsub(ESCAPED, ESCAPE_MAP) : @p2k) << '":"'
          end
          if (@safe & SAFE_P2V) != 0
            out << @p2v
          else
            out << (ESCAPED.match?(@p2v) ? @p2v.gsub(ESCAPED, ESCAPE_MAP) : @p2v)
          end

          unless @p3k.empty?
            out << '","'
            if (@safe & SAFE_P3K) != 0
              out << @p3k << '":"'
            else
              out << (ESCAPED.match?(@p3k) ? @p3k.gsub(ESCAPED, ESCAPE_MAP) : @p3k) << '":"'
            end
            if (@safe & SAFE_P3V) != 0
              out << @p3v
            else
              out << (ESCAPED.match?(@p3v) ? @p3v.gsub(ESCAPED, ESCAPE_MAP) : @p3v)
            end
          end
        end

        if @children.empty?
          out << '"},"children":[]}'
          return out
        end
        out << '"},"children":['
        i = 0
        len = @children.length
        while i < len
          out << "," if i > 0
          @children[i].write_fast(out)
          i += 1
        end
        out << "]}"
      end

      def write_fast_hash_props(out)
        out << "{"
        sep = '"'
        @props.each do |name, value|
          out << sep
          sep = '","'
          k = name.is_a?(String) ? name : name.to_s
          out << (ESCAPED.match?(k) ? k.gsub(ESCAPED, ESCAPE_MAP) : k) unless k.empty?
          out << '":"'
          v = value.is_a?(String) ? value : value.to_s
          out << (ESCAPED.match?(v) ? v.gsub(ESCAPED, ESCAPE_MAP) : v) unless v.empty?
        end
        out << '"}'
      end

      def write_fast_children(out)
        if @children.empty?
          out << ',"children":[]}'
          return out
        end
        out << ',"children":['
        i = 0
        len = @children.length
        while i < len
          out << "," if i > 0
          @children[i].write_fast(out)
          i += 1
        end
        out << "]}"
      end

      # Cold-ish helper for nodes that carry action, link_params, or args.
      # Keeps #write_fast small and avoids extra frames on the majority leaf nodes.
      def write_fast_action_params_args(out)
        # Three loops and not one method called three times: the phone's
        # compiler gives each hash the type of what it was handed, and a
        # shared method would have to convert between them.
        if @action.empty?
          out << ',"action":""'
        else
          out << ',"action":"'
          out << (ESCAPED.match?(@action) ? @action.gsub(ESCAPED, ESCAPE_MAP) : @action)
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
            k = name.is_a?(String) ? name : name.to_s
            out << (ESCAPED.match?(k) ? k.gsub(ESCAPED, ESCAPE_MAP) : k) unless k.empty?
            out << '":"'
            v = value.is_a?(String) ? value : value.to_s
            out << (ESCAPED.match?(v) ? v.gsub(ESCAPED, ESCAPE_MAP) : v) unless v.empty?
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
            k = name.is_a?(String) ? name : name.to_s
            out << (ESCAPED.match?(k) ? k.gsub(ESCAPED, ESCAPE_MAP) : k) unless k.empty?
            out << '":"'
            v = value.is_a?(String) ? value : value.to_s
            out << (ESCAPED.match?(v) ? v.gsub(ESCAPED, ESCAPE_MAP) : v) unless v.empty?
          end
          out << '"}'
        end
      end

      # Slow fallback writer used only when a string in the tree has invalid UTF-8.
      def write_safe(out)
        out << '{"kind":"'
        Node.write_escaped(out, @kind)
        out << '","id":"'
        Node.write_escaped(out, @id)
        out << '","text":"'
        Node.write_escaped(out, @text)
        out << '","action":"'
        Node.write_escaped(out, @action)

        if @link_params.empty?
          out << '","params":{}'
        else
          out << '","params":{'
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

        if !@p1k.empty?
          out << ',"props":{"'
          Node.write_escaped(out, @p1k)
          out << '":"'
          Node.write_escaped(out, @p1v)
          unless @p2k.empty?
            out << '","'
            Node.write_escaped(out, @p2k)
            out << '":"'
            Node.write_escaped(out, @p2v)
            unless @p3k.empty?
              out << '","'
              Node.write_escaped(out, @p3k)
              out << '":"'
              Node.write_escaped(out, @p3v)
            end
          end
          out << '"}'
        elsif @props.empty?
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
            child.write_safe(out)
          end
          out << "]}"
        end
      end

      private

      def materialize_props
        if @p1k.empty?
          @props = EMPTY_STRINGS.dup
          return @props
        end
        h = EMPTY_STRINGS.dup
        h[@p1k] = @p1v
        h[@p2k] = @p2v unless @p2k.empty?
        h[@p3k] = @p3v unless @p3k.empty?
        @p1k = ""
        @p1v = ""
        @p2k = ""
        @p2v = ""
        @p3k = ""
        @p3v = ""
        @props = h
      end

      def format_style(name, value)
        return name if value.empty?

        clean = value.include?("\n") ? value.gsub("\n", " ") : value
        "#{name} #{clean}"
      end

      def append_style(had, name, value)
        return "#{had}\n#{name}" if value.empty?

        clean = value.include?("\n") ? value.gsub("\n", " ") : value
        "#{had}\n#{name} #{clean}"
      end

      public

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
