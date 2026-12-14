module InstantRecord
  module Native
    class Widget < Screen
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
        each_tile_row(rows, tile_room) do |name, value|
          stack("horizontal") do
            text(name, style: "subheadline", lines: 1)
            spacer
            text(value, style: "subheadline", tone: "secondary", lines: 1)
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

      def row_lines(rows)
        rows.split("\n").reject { |line| line.length == 0 }
      end

      # The name and value of each row there is room for. Answers with all rows.
      def each_tile_row(rows, room)
        shown = 0
        row_lines(rows).each do |line|
          shown += 1
          yield row_name(line), row_value(line) if shown <= room
        end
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
