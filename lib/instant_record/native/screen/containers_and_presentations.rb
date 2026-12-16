# frozen_string_literal: true

module InstantRecord
  module Native
    class Screen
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
      def confirm(label, title:, yes:, action:, args: Node.empty_strings, note: "", role: "", suppress: "", suppress_label: "")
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
      def alert(label, title:, yes:, action:, args: Node.empty_strings, note: "", role: "", cancel: "", suppress: "", suppress_label: "")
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
      def full_screen(label = "", link: "", params: Node.empty_strings, presented: "", image: "", close: "Done")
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

      # One over the other.
      def layers(align: "")
        node = add("layers")
        node.set("align", align)
        inside(node) { yield }
      end

      # The first of its children that fits, or the last one. With `axis`
      # "horizontal" or "vertical" only its width or its height counts. For
      # words on a button or on one line, say "horizontal": without it a large
      # button did not fit by its height, where it had the room, and the last
      # one was taken.
      def first_that_fits(axis: "")
        node = add("fit")
        node.set("axis", axis)
        inside(node) { yield }
      end

      # Side by side, what is `styled("glass")` in it is drawn as one piece
      # of glass that parts and meets. Before iOS 26, a plain row.
      def glass_group
        inside(add("glass")) { yield }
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
    end
  end
end
