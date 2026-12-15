# frozen_string_literal: true

module InstantRecord
  module Native
    class Screen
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

      def labeled_value(label, value)
        node = add("labeled", label)
        node.set("value", value)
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

      def web_link(label, url:)
        node = add("web-link", label)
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

      def audio_player(label, url:)
        node = add("audio", label)
        node.set("url", url)
        node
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
      def data_table(head: true, selection: "", multiple: false, sort: "", sort_order: "", sortable: false, action: "", sort_action: "", args: Node.empty_strings, height: "")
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
      def table_line(id: "", sort_values: Node.empty_strings)
        node = add("line")
        node.id = id
        node.args = sort_values
        inside(node) { yield } if block_given?
        node
      end

      # In a list: its rows take another order under a finger. `args` then
      # hold "order", the rows' ids with commas between. Give each row an id.
      def reorderable(action:, args: Node.empty_strings)
        node = add("reorder")
        node.action = action
        node.args = args
        inside(node) { yield }
      end

      def qr_code(text, width: "160")
        node = add("code", text)
        node.set("width", width)
        node
      end

      # A round picture, or the initials of `name`.
      def avatar_image(name, url: "", width: "40")
        node = add("avatar", name)
        node.set("url", url)
        node.set("width", width)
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

      private

      def media(node, url, label, height)
        node.set("url", url)
        node.set("label", label)
        node.set("height", height)
        node
      end
    end
  end
end
