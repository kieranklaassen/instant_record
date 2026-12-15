module InstantRecord
  module Native
    class Widget < Screen
      # -- Time, calendar, and content layouts.

      # 5. How long until a moment.
      def countdown_tile(title, moment, icon: "hourglass", color: "tint")
        return lock_clock(title) { countdown(moment) } if lock_screen_tile?
        tile_frame do
          tile_head(title, icon, color)
          spacer
          countdown(moment).styled("font", "title").styled("bold").styled("scale", "0.5").styled("lines", "1")
          date(moment, style: "caption", tone: "secondary")
        end
      end

      # 6. Words, and whose they are.
      def quote_tile(words, author: "", color: "tint")
        return lock_tile(author, words, "") if lock_screen_tile?
        tile_frame do
          image("quote.opening").styled("color", color)
          text(words).styled("font", wide_tile? ? "title3" : "subheadline").styled("design", "serif").styled("scale", "0.6")
          spacer
          tile_note(author)
        end
      end

      # 7. A place's sky. `hours` are rows: "14=12°".
      def weather_tile(place, degrees, sky, icon: "cloud.sun", high: "", low: "", hours: "")
        return lock_tile(place, degrees, sky) if lock_screen_tile?
        tile_frame do
          stack("horizontal") do
            text(place, style: "subheadline", lines: 1).styled("weight", "semibold")
            spacer
            image(icon).styled("rendering", "multicolor").styled("font", "title2")
          end
          text(degrees).styled("font", "largeTitle").styled("weight", "thin").styled("lines", "1").styled("scale", "0.5")
          spacer
          tile_note(sky)
          tile_note(high.length > 0 ? "H " + high + "  L " + low : "")
          tile_columns(hours) if wide_tile?
        end
      end

      # 8. What comes next, where and when.
      def event_tile(title, moment, place: "", color: "tint")
        return lock_clock(title) { date(moment) } if lock_screen_tile?
        tile_frame do
          stack("horizontal") do
            shape_view("capsule", color: color, width: "4", height: "36")
            stack do
              text("Next", style: "caption", tone: "secondary")
              date(moment, style: "headline")
            end
          end
          spacer
          text(title, style: "headline", lines: 2)
          tile_note(place)
        end
      end

      # 13. A person, as their initials.
      def profile_tile(name, role: "", note: "", color: "tint")
        return lock_tile(name, role, note) if lock_screen_tile?
        tile_frame do
          avatar_image(name, width: wide_tile? ? "56" : "44").styled("tint", color)
          spacer
          text(name, style: "headline", lines: 1)
          tile_note(role)
          tile_note(note)
        end
      end

      # 16. How long since a moment.
      def timer_tile(title, started, note: "", icon: "timer", color: "tint")
        return lock_clock(title) { count_up(started) } if lock_screen_tile?
        tile_frame do
          tile_head(title, icon, color)
          spacer
          count_up(started).styled("font", "title").styled("bold").styled("scale", "0.5").styled("lines", "1")
          tile_note(note)
        end
      end

      # 18. A month. `starts` is the first day's place in the week, 0 to 6.
      # `marked` are days with commas between.
      def month_tile(title, days: "30", starts: "0", today: "", marked: "", color: "tint")
        return lock_tile(title, today, "") if lock_screen_tile?
        before = starts.to_i % 7
        last = days.to_i
        last = 31 if last > 31
        tile_frame do
          tile_head(title, "", color)
          data_table(head: false) do
            week = 0
            while week * 7 < before + last
              table_line do
                weekday = 0
                while weekday < 7
                  month_day(week * 7 + weekday - before + 1, last, today, "," + marked + ",", color)
                  weekday += 1
                end
              end
              week += 1
            end
          end
          spacer
        end
      end

      # 23. A way into the app.
      def link_tile(title, place, params: Node.strings, icon: "arrow.up.forward.app", color: "tint")
        tile_opens(place, params: params)
        return lock_icon(icon) if tile_size == "accessoryCircular"
        return lock_tile("", title, "") if lock_screen_tile?
        tile_frame do
          image(icon).styled("font", "largeTitle").styled("color", color)
          spacer
          text(title, style: "headline", lines: 2)
        end
      end

      private

      def month_day(day, last, today, marked, color)
        inside = day > 0 && day <= last
        name = inside ? day.to_s : " "
        node = text(name).styled("font", "caption2").styled("monospaced").styled("scale", "0.5").styled("fill-width", "center")
        if inside && name == today
          node.styled("bold").styled("color", "white").styled("background", color).styled("clip", "capsule")
        elsif inside && marked.include?("," + name + ",")
          node.styled("bold").styled("color", color)
        end
      end
    end
  end
end
