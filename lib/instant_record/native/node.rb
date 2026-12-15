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

      # Combined masks for Screen's single-step inline prop initializers:
      # all keys safe, plus the final value safe (e.g. "true", line counts, prop types).
      SAFE_P1_KV = SAFE_P1K | SAFE_P1V
      SAFE_P2_KEYS = SAFE_P1K | SAFE_P2K
      SAFE_P2_KEYS_V2 = SAFE_P1K | SAFE_P2K | SAFE_P2V
      SAFE_P3_KEYS = SAFE_P1K | SAFE_P2K | SAFE_P3K
      SAFE_P3_KEYS_V3 = SAFE_P1K | SAFE_P2K | SAFE_P3K | SAFE_P3V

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
      # Falls back to #set if props were already materialized or inline slots are occupied.
      def set_p1(k1, v1, safe = SAFE_P1K)
        return set(k1, v1) unless @props.equal?(EMPTY_STRINGS) && @p1k.empty?

        @p1k = k1
        @p1v = v1
        @safe = (@safe & SAFE_KIND) | safe
        nil
      end

      def set_p2(k1, v1, k2, v2, safe = SAFE_P2_KEYS)
        unless @props.equal?(EMPTY_STRINGS) && @p1k.empty?
          set(k1, v1)
          return set(k2, v2)
        end

        @p1k = k1
        @p1v = v1
        @p2k = k2
        @p2v = v2
        @safe = (@safe & SAFE_KIND) | safe
        nil
      end

      def set_p3(k1, v1, k2, v2, k3, v3, safe = SAFE_P3_KEYS)
        unless @props.equal?(EMPTY_STRINGS) && @p1k.empty?
          set(k1, v1)
          set(k2, v2)
          return set(k3, v3)
        end

        @p1k = k1
        @p1v = v1
        @p2k = k2
        @p2v = v2
        @p3k = k3
        @p3v = v3
        @safe = (@safe & SAFE_KIND) | safe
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
            @p1v = @p1v.empty? ? format_style(name, value) : append_style(@p1v, name, value)
            @safe &= ~SAFE_P1V
            return self
          elsif @p2k.empty?
            @p2k = "with"
            @p2v = format_style(name, value)
            @safe |= SAFE_P2K
            return self
          elsif @p2k == "with"
            @p2v = @p2v.empty? ? format_style(name, value) : append_style(@p2v, name, value)
            @safe &= ~SAFE_P2V
            return self
          elsif @p3k.empty?
            @p3k = "with"
            @p3v = format_style(name, value)
            @safe |= SAFE_P3K
            return self
          elsif @p3k == "with"
            @p3v = @p3v.empty? ? format_style(name, value) : append_style(@p3v, name, value)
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
    end
  end
end

require_relative "node/writer"
