# frozen_string_literal: true

module InstantRecord
  module Native
    class Screen
      # "rectangle", "rounded", "circle", "capsule", "ellipse", "container" or "concentric" (from iOS 26; rounded before).
      def shape_view(style = "rectangle", color: "tint", width: "", height: "")
        node = add("shape")
        node.set("style", style)
        node.set("color", color)
        node.set("width", width)
        node.set("height", height)
        node
      end

      # `colors` is their names with spaces between. "linear", "radial",
      # "elliptical" or "angular".
      def gradient(colors, style: "linear", height: "")
        node = add("gradient")
        node.set("colors", colors)
        node.set("style", style)
        node.set("height", height)
        node
      end

      # A 2D colour mesh on a `columns` by `rows` grid (from iOS 18; linear gradient before).
      # `colors` is their names with spaces between.
      def mesh_gradient(colors, columns: "2", rows: "2", smooth: true, height: "")
        node = add("mesh")
        node.set("colors", colors)
        node.set("columns", columns)
        node.set("rows", rows)
        node.set("smooth", "false") unless smooth
        node.set("height", height)
        node
      end

      # A 2D drawing surface. The block holds `canvas_rect`, `canvas_oval`,
      # `canvas_line` and `canvas_path` primitives.
      def canvas(width: "", height: "")
        node = add("canvas")
        node.set("width", width)
        node.set("height", height)
        inside(node) { yield } if block_given?
        node
      end

      # A rectangle drawn inside a `canvas`.
      def canvas_rect(x:, y:, width:, height:, fill: "", stroke: "", line_width: "1", corner: "")
        node = add("canvas-rect")
        node.set("x", x)
        node.set("y", y)
        node.set("width", width)
        node.set("height", height)
        node.set("fill", fill)
        node.set("stroke", stroke)
        node.set("line_width", line_width)
        node.set("corner", corner)
        node
      end

      # An ellipse drawn inside a `canvas`.
      def canvas_oval(x:, y:, width:, height:, fill: "", stroke: "", line_width: "1")
        node = add("canvas-oval")
        node.set("x", x)
        node.set("y", y)
        node.set("width", width)
        node.set("height", height)
        node.set("fill", fill)
        node.set("stroke", stroke)
        node.set("line_width", line_width)
        node
      end

      # A line segment drawn inside a `canvas`.
      def canvas_line(from_x:, from_y:, to_x:, to_y:, color: "tint", line_width: "1")
        node = add("canvas-line")
        node.set("from_x", from_x)
        node.set("from_y", from_y)
        node.set("to_x", to_x)
        node.set("to_y", to_y)
        node.set("color", color)
        node.set("line_width", line_width)
        node
      end

      # A vector path drawn inside a `canvas` from SVG-like commands
      # (`M`, `L`, `H`, `V`, `Q`, `C`, `Z`).
      def canvas_path(commands, fill: "", stroke: "", line_width: "1")
        node = add("canvas-path", commands)
        node.set("fill", fill)
        node.set("stroke", stroke)
        node.set("line_width", line_width)
        node
      end

      # A standalone vector `Path` view from SVG-like commands
      # (`M`, `L`, `H`, `V`, `Q`, `C`, `Z`).
      def path_shape(commands, fill: "", stroke: "", line_width: "1", width: "", height: "")
        node = add("path", commands)
        node.set("fill", fill)
        node.set("stroke", stroke)
        node.set("line_width", line_width)
        node.set("width", width)
        node.set("height", height)
        node
      end
    end
  end
end
