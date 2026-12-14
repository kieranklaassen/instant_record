module InstantRecord
  module Native
    class Widget < Screen
      # -- Row-based layouts.

      # 4. As many lines as fit.
      def list_tile(title, rows, icon: "", color: "tint")
        return lock_rows(title, rows) if lock_screen_tile?
        tile_frame do
          tile_head(title, icon, color)
          tile_rows(rows)
          spacer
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
          each_tile_row(rows, tile_room) do |name, value|
            ticked = value.length > 0
            stack("horizontal") do
              image(ticked ? "checkmark.circle.fill" : "circle").styled("color", ticked ? color : "secondary")
              text(name, style: "subheadline", tone: ticked ? "secondary" : "", lines: 1)
            end
          end
          spacer
        end
      end

      # 12. Who leads: rows in order, "Rae=120".
      def leaderboard_tile(title, rows, color: "yellow")
        return lock_rows(title, rows) if lock_screen_tile?
        tile_frame do
          tile_head(title, "trophy.fill", color)
          place = 0
          each_tile_row(rows, tile_room) do |name, value|
            place += 1
            stack("horizontal") do
              text(place.to_s, style: "caption", tone: "secondary").styled("monospaced")
              text(name, style: "subheadline", lines: 1)
              spacer
              text(value, style: "subheadline", lines: 1).styled("bold").styled("monospaced")
            end
          end
          spacer
        end
      end

      # 17. Several bars, each of the same total: "Read=40\nWrite=70".
      def bars_tile(title, rows, total: "100", color: "tint")
        return lock_rows(title, rows) if lock_screen_tile?
        tile_frame do
          tile_head(title, "", color)
          each_tile_row(rows, tile_room) do |name, value|
            progress(name, value: value, total: total).styled("tint", color).styled("font", "caption")
          end
          spacer
        end
      end

      # 21. Rows with a light each: "API=ok\nMail=slow\nJobs=down".
      def status_tile(title, rows)
        return lock_rows(title, rows) if lock_screen_tile?
        tile_frame do
          tile_head(title, "", "tint")
          each_tile_row(rows, tile_room) do |name, value|
            stack("horizontal") do
              tile_dot(status_color(value))
              text(name, style: "subheadline", lines: 1)
              spacer
              text(value, style: "caption", tone: "secondary", lines: 1)
            end
          end
          spacer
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
            # The line above takes the room of a row.
            each_tile_row(rows, tile_room - 1) do |name, value|
              table_line do
                text(name, style: "subheadline", lines: 1)
                text(value, style: "subheadline", lines: 1).styled("monospaced")
              end
            end
          end
          spacer
        end
      end

      private

      def status_color(word)
        case word
        when "ok", "up", "good" then "green"
        when "slow", "warning" then "orange"
        when "down", "error", "bad" then "red"
        else "gray"
        end
      end
    end
  end
end
