# frozen_string_literal: true

module InstantRecord
  module Native
    class Screen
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

      # A bar of your own for a `tab_view`, in the place of the system's. What
      # the block draws lies over the foot of the tabs, while a tab shows its
      # first page. `room` is how many points of that page's foot are kept free
      # for it. A `local_set` of the tab view's value switches tabs:
      #
      #   tab_bar room: 64 do
      #     stack "horizontal" do
      #       button "Inbox", action: local_set("tab", "inbox")
      #       button "Sent", action: local_set("tab", "sent")
      #     end
      #   end
      #
      # A Swift view in it reads the tab on show as `\.shownTab`.
      def tab_bar(room: 0)
        node = add("tab-bar")
        node.set("room", room.to_s)
        inside(node) { yield } if block_given?
        node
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
    end
  end
end
