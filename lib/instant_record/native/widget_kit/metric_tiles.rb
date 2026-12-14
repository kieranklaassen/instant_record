module InstantRecord
  module Native
    class Widget < Screen
      # -- Metric, progress, and chart layouts. `color` is a colour's name or "#RRGGBB".

      # 1. One value under its name.
      def stat_tile(title, value, note: "", icon: "", color: "tint")
        return lock_tile(title, value, note) if lock_screen_tile?
        tile_frame do
          tile_head(title, icon, color)
          spacer
          tile_value(value, color)
          tile_note(note)
        end
      end

      # 2. A value and how it came to be. `style` is a chart's.
      def trend_tile(title, value, points, style: "area", color: "tint")
        return lock_tile(title, value, "") if lock_screen_tile?
        tile_frame do
          tile_head(title, "", color)
          tile_value(value, color)
          tile_chart(points, style, color)
        end
      end

      # 3. A ring that fills.
      def ring_tile(title, value, total: "100", color: "tint")
        return tile_gauge(title, value, total) if tile_size == "accessoryCircular"
        return lock_tile(title, tile_percent(value, total), "") if lock_screen_tile?
        tile_frame do
          tile_head(title, "", color)
          gauge(tile_percent(value, total), value: value, total: total).styled("tint", color).styled("fill")
        end
      end

      # 9. Days in a row. `days` is a "1" or a "0" for each, oldest first.
      def streak_tile(title, count, days: "", color: "orange")
        return lock_tile(title, count, "") if lock_screen_tile?
        tile_frame do
          tile_head(title, "flame.fill", color)
          spacer
          tile_value(count, color)
          stack("horizontal") do
            days.each_char { |day| tile_dot(day == "1" ? color : "fill") }
          end
        end
      end

      # 11. Two values side by side, or one over the other.
      def two_stat_tile(title, value, other_title, other_value, color: "tint", other_color: "orange")
        return lock_rows("", title + "=" + value + "\n" + other_title + "=" + other_value) if lock_screen_tile?
        tile_frame do
          if wide_tile?
            stack("horizontal") do
              tile_half(title, value, color)
              tile_half(other_title, other_value, other_color)
            end
          else
            tile_half(title, value, color)
            divider
            tile_half(other_title, other_value, other_color)
          end
        end
      end

      # 14. How full, as a bar with its number.
      def battery_tile(title, value, total: "100", icon: "bolt.fill", color: "green")
        return tile_gauge(title, value, total) if tile_size == "accessoryCircular"
        return lock_tile(title, tile_percent(value, total), "") if lock_screen_tile?
        tile_frame do
          tile_head(title, icon, color)
          spacer
          tile_value(tile_percent(value, total), color)
          progress("", value: value, total: total).styled("tint", color)
        end
      end

      # 15. Parts of a whole: "Rent=900\nFood=400".
      def pie_tile(title, parts)
        return lock_rows(title, parts) if lock_screen_tile?
        tile_frame do
          tile_head(title, "", "tint")
          tile_chart(parts, "pie", "")
        end
      end

      # 19. How far towards a goal.
      def goal_tile(title, value, goal, unit: "", color: "green")
        return tile_gauge(title, value, goal) if tile_size == "accessoryCircular"
        said = value + " of " + goal + (unit.length > 0 ? " " + unit : "")
        return lock_tile(title, said, "") if lock_screen_tile?
        tile_frame do
          tile_head(title, "target", color)
          gauge(tile_percent(value, goal), value: value, total: goal).styled("tint", color).styled("fill")
          tile_note(said)
        end
      end

      # 20. A price and how it moved. A `change` with a "-" before it fell.
      def ticker_tile(symbol, price, change, points: "")
        fell = change.start_with?("-")
        color = fell ? "red" : "green"
        return lock_tile(symbol, price, change) if lock_screen_tile?
        tile_frame do
          stack("horizontal") do
            text(symbol, style: "headline", lines: 1)
            spacer
            image(fell ? "arrow.down.right" : "arrow.up.right").styled("color", color)
          end
          tile_chart(points, "line", color) if points.length > 0
          spacer
          tile_value(price, "ink")
          text(change, style: "caption", lines: 1).styled("color", color)
        end
      end

      # 22. A number as large as it fits.
      def number_tile(value, label: "", color: "tint")
        return lock_tile(label, value, "") if lock_screen_tile?
        stack do
          text(value).styled("font", "largeTitle").styled("weight", "heavy").styled("design", "rounded").styled("zoom", wide_tile? ? "1.8" : "1.3").styled("color", color).styled("lines", "1").styled("scale", "0.4").styled("fill")
          text(label, style: "caption", tone: "secondary", lines: 1).styled("fill-width", "center")
        end.styled("fill")
      end

      private

      def tile_half(title, value, color)
        stack do
          text(title, style: "caption", tone: "secondary", lines: 1)
          tile_value(value, color)
        end.styled("fill", "leading")
      end

      def tile_gauge(title, value, total)
        gauge(title, value: value, total: total)
      end
    end
  end
end
