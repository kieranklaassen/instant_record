# frozen_string_literal: true

module InstantRecord
  module Native
    class Screen
      # -- Motion and what a screen keeps to itself (docs/ios/motion.md):
      # a value by name that a tap, a control or a carousel writes and other
      # elements read, with no call into Ruby. It lasts while the screen is on
      # show, and reaches `perform` in `values`. A name holds no space.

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

      # Its first value, and again when that is another than last time.
      def local_value(name, value = "")
        root = @root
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
      def drag_order(action:, args: Node.empty_strings, axis: "vertical")
        node = add("drag-order")
        node.action = action
        node.args = args
        node.set("axis", axis)
        inside(node) { yield }
      end
    end
  end
end
