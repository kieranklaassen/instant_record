# frozen_string_literal: true

module InstantRecord
  module Native
    # A home screen widget, written in Ruby: a screen whose file is
    # app/screens/<name>_widget_screen.rb.
    #
    #   class StockWidgetScreen < InstantRecord::Native::Widget
    #     def body
    #       stat_tile "Stock", Product.count.to_s, note: "products", icon: "shippingbox"
    #     end
    #   end
    #
    # A widget is drawn by another process, which has no Ruby and no database.
    # The app renders each widget after its data changes, once for every size
    # it comes in, and leaves the JSON where that process reads it. So a
    # widget has no `perform`: a tap on it opens a place in the app.
    #
    # The methods named *_tile are ready-made layouts. Each draws whatever
    # fits the size, takes strings, and can be mixed with a screen's own
    # elements. Rows are one string with a line for each: "Tea=3\nMilk=5",
    # where what follows the last "=" is the row's value.
    class Widget < Screen
      # The size being drawn: "small", "medium", "large", "extraLarge", or on
      # the lock screen "accessoryCircular", "accessoryRectangular" or
      # "accessoryInline".
      def tile_size
        size = param("family")
        size.length > 0 ? size : "small"
      end

      def lock_screen_tile?
        tile_size.start_with?("accessory")
      end

      def wide_tile?
        size = tile_size
        size == "medium" || size == "large" || size == "extraLarge"
      end

      # How many lines of a list fit.
      def tile_room
        size = tile_size
        return 9 if size == "large" || size == "extraLarge"
        return 2 if size == "accessoryRectangular"
        return 1 if lock_screen_tile?
        3
      end

      # Where a tap on the widget leads: an address as in `link:` ("product",
      # "swift:MapView", "page:/orders/1"). A `row` with a `link` leads to its
      # own, in the sizes that have room for more than one.
      def tile_opens(place, params: Node.empty_strings)
        node = add("opens")
        node.link_params = params
        node.set("link", place)
        node
      end

      # What lies behind the widget: colours with spaces between.
      def tile_backdrop(colors)
        node = add("backdrop")
        node.set("colors", colors)
        node
      end

      # A clock that counts up from a moment, as ISO 8601.
      def count_up(from)
        node = add("countup")
        node.set("value", from)
        node
      end
    end
  end
end

require_relative "widget_kit/metric_tiles"
require_relative "widget_kit/list_tiles"
require_relative "widget_kit/time_and_info_tiles"
require_relative "widget_kit/parts"
