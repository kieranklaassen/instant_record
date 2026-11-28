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
      def tile_opens(place, params: Node.strings)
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

      # -- Layouts. `color` is a colour's name or "#RRGGBB".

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

      # 4. As many lines as fit.
      def list_tile(title, rows, icon: "", color: "tint")
        return lock_rows(title, rows) if lock_screen_tile?
        tile_frame do
          tile_head(title, icon, color)
          tile_rows(rows)
          spacer
        end
      end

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

      # 10. Rows that are done or not: "Milk=done\nTea=".
      def checklist_tile(title, rows, color: "green")
        done = 0
        all = 0
        row_lines(rows).each do |line|
          all += 1
          done += 1 if row_value(line).length > 0
        end
        count = done.to_s + "/" + all.to_s
        return lock_tile(title, count, "") if lock_screen_tile?
        tile_frame do
          tile_head(title + " " + count, "checklist", color)
          shown = 0
          row_lines(rows).each do |line|
            if shown < tile_room
              shown += 1
              ticked = row_value(line).length > 0
              stack("horizontal") do
                image(ticked ? "checkmark.circle.fill" : "circle").styled("color", ticked ? color : "secondary")
                text(row_name(line), style: "subheadline", tone: ticked ? "secondary" : "", lines: 1)
              end
            end
          end
          spacer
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

      # 12. Who leads: rows in order, "Rae=120".
      def leaderboard_tile(title, rows, color: "yellow")
        return lock_rows(title, rows) if lock_screen_tile?
        tile_frame do
          tile_head(title, "trophy.fill", color)
          place = 0
          row_lines(rows).each do |line|
            place += 1
            if place <= tile_room
              stack("horizontal") do
                text(place.to_s, style: "caption", tone: "secondary").styled("monospaced")
                text(row_name(line), style: "subheadline", lines: 1)
                spacer
                text(row_value(line), style: "subheadline", lines: 1).styled("bold").styled("monospaced")
              end
            end
          end
          spacer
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

      # 17. Several bars, each of the same total: "Read=40\nWrite=70".
      def bars_tile(title, rows, total: "100", color: "tint")
        return lock_rows(title, rows) if lock_screen_tile?
        tile_frame do
          tile_head(title, "", color)
          shown = 0
          row_lines(rows).each do |line|
            shown += 1
            progress(row_name(line), value: row_value(line), total: total).styled("tint", color).styled("font", "caption") if shown <= tile_room
          end
          spacer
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

      # 21. Rows with a light each: "API=ok\nMail=slow\nJobs=down".
      def status_tile(title, rows)
        return lock_rows(title, rows) if lock_screen_tile?
        tile_frame do
          tile_head(title, "", "tint")
          shown = 0
          row_lines(rows).each do |line|
            shown += 1
            if shown <= tile_room
              stack("horizontal") do
                tile_dot(status_color(row_value(line)))
                text(row_name(line), style: "subheadline", lines: 1)
                spacer
                text(row_value(line), style: "caption", tone: "secondary", lines: 1)
              end
            end
          end
          spacer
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

      # 24. Two columns under two names: "Mon=8:00\nTue=9:30".
      def table_tile(title, left, right, rows)
        return lock_rows(title, rows) if lock_screen_tile?
        tile_frame do
          tile_head(title, "", "tint")
          data_table do
            table_line do
              text(left, style: "caption", tone: "secondary", lines: 1)
              text(right, style: "caption", tone: "secondary", lines: 1)
            end
            shown = 0
            row_lines(rows).each do |line|
              shown += 1
              if shown < tile_room
                table_line do
                  text(row_name(line), style: "subheadline", lines: 1)
                  text(row_value(line), style: "subheadline", lines: 1).styled("monospaced")
                end
              end
            end
          end
          spacer
        end
      end

      # -- Parts of the layouts, for layouts of your own.

      def tile_frame
        stack do
          yield
        end.styled("fill", "topLeading")
      end

      def tile_head(title, icon, color)
        stack("horizontal") do
          image(icon).styled("color", color) if icon.length > 0
          text(title, style: "caption", tone: "secondary", lines: 1).styled("weight", "semibold")
        end
      end

      def tile_value(value, color)
        text(value).styled("font", "title").styled("weight", "bold").styled("design", "rounded").styled("color", color).styled("lines", "1").styled("scale", "0.5")
      end

      def tile_note(note)
        text(note, style: "caption", tone: "secondary", lines: 1) if note.length > 0
      end

      def tile_dot(color)
        shape_view("circle", color: color, width: "8", height: "8")
      end

      def tile_chart(points, style, color)
        chart(style: style, height: "fill") do
          row_lines(points).each { |line| point(row_name(line), row_value(line)) }
        end.styled("color", color)
      end

      def tile_rows(rows)
        shown = 0
        row_lines(rows).each do |line|
          shown += 1
          if shown <= tile_room
            stack("horizontal") do
              text(row_name(line), style: "subheadline", lines: 1)
              spacer
              text(row_value(line), style: "subheadline", tone: "secondary", lines: 1)
            end
          end
        end
      end

      # A few rows as columns, each value under its name.
      def tile_columns(rows)
        stack("horizontal") do
          row_lines(rows).each do |line|
            stack do
              text(row_name(line), style: "caption", tone: "secondary", lines: 1)
              text(row_value(line), style: "caption", lines: 1)
            end.styled("fill-width", "center")
          end
        end
      end

      # "72%", between none and all.
      def tile_percent(value, total)
        whole = total.to_f
        whole = 1.0 if whole <= 0.0
        part = value.to_f * 100.0 / whole
        part = 0.0 if part < 0.0
        part = 100.0 if part > 100.0
        (part + 0.5).to_i.to_s + "%"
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

      # A value on the lock screen: one line, a circle or three lines.
      def lock_tile(title, value, note)
        size = tile_size
        if size == "accessoryInline"
          text(title.length > 0 ? title + " " + value : value)
        elsif size == "accessoryCircular"
          stack do
            text(value, style: "headline", lines: 1).styled("scale", "0.4").styled("fill-width", "center")
            text(title, style: "caption", lines: 1).styled("font", "caption2").styled("scale", "0.6").styled("fill-width", "center")
          end
        else
          tile_frame do
            text(title, style: "caption", lines: 1) if title.length > 0
            text(value, style: "headline", lines: 2).styled("scale", "0.6")
            tile_note(note)
          end
        end
      end

      def lock_rows(title, rows)
        if tile_size == "accessoryRectangular"
          tile_frame do
            text(title, style: "caption", lines: 1) if title.length > 0
            tile_rows(rows)
          end
        else
          first = ""
          row_lines(rows).each { |line| first = line if first.length == 0 }
          lock_tile(row_name(first), row_value(first), "")
        end
      end

      def lock_clock(title)
        if tile_size == "accessoryRectangular"
          tile_frame do
            text(title, style: "caption", lines: 1)
            yield
          end
        else
          yield
        end
      end

      def lock_icon(icon)
        image(icon).styled("font", "title2").styled("fill")
      end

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

      def status_color(word)
        case word
        when "ok", "up", "good" then "green"
        when "slow", "warning" then "orange"
        when "down", "error", "bad" then "red"
        else "gray"
        end
      end

      def row_lines(rows)
        rows.split("\n").reject { |line| line.length == 0 }
      end

      # Where the last "=" is, or -1.
      def row_mark(line)
        mark = -1
        at = 0
        line.each_char do |char|
          mark = at if char == "="
          at += 1
        end
        mark
      end

      def row_name(line)
        mark = row_mark(line)
        mark < 0 ? line : line[0, mark]
      end

      def row_value(line)
        mark = row_mark(line)
        mark < 0 ? "" : line[mark + 1, line.length - mark - 1]
      end
    end
  end
end
