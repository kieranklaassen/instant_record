import SwiftUI

struct DrawingPaint: Equatable, Sendable {
    enum DefaultMode: Equatable, Sendable {
        case fill
        case stroke
    }

    let fill: Color?
    let stroke: Color?
    let lineWidth: CGFloat

    var strokeStyle: StrokeStyle {
        StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
    }

    @MainActor
    static func resolve(
        fill rawFill: String,
        stroke rawStroke: String,
        lineWidth rawLineWidth: String,
        defaultWhenBothEmpty: DefaultMode,
        theme: Theme
    ) -> DrawingPaint? {
        let fillToken = rawFill.trimmingCharacters(in: .whitespacesAndNewlines)
        let strokeToken = rawStroke.trimmingCharacters(in: .whitespacesAndNewlines)
        let widthToken = rawLineWidth.trimmingCharacters(in: .whitespacesAndNewlines)

        let parsedWidth: CGFloat?
        if widthToken.isEmpty {
            parsedWidth = 1
        } else if let n = Modified.number(widthToken), n > 0 {
            parsedWidth = n
        } else {
            parsedWidth = nil
        }

        let fill: Color?
        if !fillToken.isEmpty {
            fill = Modified.color(fillToken, theme: theme)
        } else if strokeToken.isEmpty && defaultWhenBothEmpty == .fill {
            fill = theme.tint
        } else {
            fill = nil
        }

        let stroke: Color?
        if !strokeToken.isEmpty {
            stroke = parsedWidth != nil ? Modified.color(strokeToken, theme: theme) : nil
        } else if fillToken.isEmpty && defaultWhenBothEmpty == .stroke {
            stroke = parsedWidth != nil ? theme.tint : nil
        } else {
            stroke = nil
        }

        guard fill != nil || stroke != nil else { return nil }
        return DrawingPaint(fill: fill, stroke: stroke, lineWidth: parsedWidth ?? 1)
    }
}

enum CanvasCommand: Equatable, Sendable {
    case rect(CGRect, cornerRadius: CGFloat, fill: String, stroke: String, lineWidth: String)
    case oval(CGRect, fill: String, stroke: String, lineWidth: String)
    case line(from: CGPoint, to: CGPoint, color: String, lineWidth: CGFloat)
    case path(PathSpec, fill: String, stroke: String, lineWidth: String)

    private nonisolated static func number(_ raw: String) -> CGFloat? {
        Modified.number(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private nonisolated static func rect(from node: Node) -> CGRect? {
        guard let x = number(node.prop("x")),
              let y = number(node.prop("y")),
              let width = number(node.prop("width")), width > 0,
              let height = number(node.prop("height")), height > 0,
              (x + width).isFinite, (y + height).isFinite else {
            return nil
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    nonisolated static func parse(_ node: Node) -> CanvasCommand? {
        switch node.kind {
        case "canvas-rect":
            guard let frame = rect(from: node) else { return nil }
            let cornerRaw = node.prop("corner").trimmingCharacters(in: .whitespacesAndNewlines)
            let cornerRadius: CGFloat
            if cornerRaw.isEmpty {
                cornerRadius = 0
            } else if let parsed = Modified.number(cornerRaw), parsed >= 0 {
                cornerRadius = parsed
            } else {
                return nil
            }
            return .rect(
                frame,
                cornerRadius: cornerRadius,
                fill: node.prop("fill"),
                stroke: node.prop("stroke"),
                lineWidth: node.prop("line_width")
            )
        case "canvas-oval":
            guard let frame = rect(from: node) else { return nil }
            return .oval(
                frame,
                fill: node.prop("fill"),
                stroke: node.prop("stroke"),
                lineWidth: node.prop("line_width")
            )
        case "canvas-line":
            guard let fromX = number(node.prop("from_x")),
                  let fromY = number(node.prop("from_y")),
                  let toX = number(node.prop("to_x")),
                  let toY = number(node.prop("to_y")) else {
                return nil
            }
            let widthRaw = node.prop("line_width").trimmingCharacters(in: .whitespacesAndNewlines)
            let width: CGFloat
            if widthRaw.isEmpty {
                width = 1
            } else if let parsed = Modified.number(widthRaw), parsed > 0 {
                width = parsed
            } else {
                return nil
            }
            return .line(
                from: CGPoint(x: fromX, y: fromY),
                to: CGPoint(x: toX, y: toY),
                color: node.prop("color"),
                lineWidth: width
            )
        case "canvas-path":
            guard let spec = PathSpec.parse(node.text) else { return nil }
            return .path(
                spec,
                fill: node.prop("fill"),
                stroke: node.prop("stroke"),
                lineWidth: node.prop("line_width")
            )
        default:
            return nil
        }
    }

    nonisolated static func commands(from node: Node) -> [CanvasCommand] {
        node.children.compactMap(parse)
    }
}

struct DrawingCanvas: View {
    struct Resolved: Equatable, Sendable {
        let path: Path
        let fill: Color?
        let stroke: Color?
        let strokeStyle: StrokeStyle

        init(path: Path, paint: DrawingPaint) {
            self.path = path
            self.fill = paint.fill
            self.stroke = paint.stroke
            self.strokeStyle = paint.strokeStyle
        }
    }

    let node: Node
    let theme: Theme

    func resolve(_ commands: [CanvasCommand]) -> [Resolved] {
        commands.compactMap { command in
            switch command {
            case let .rect(rect, cornerRadius, fill, stroke, lineWidth):
                guard let paint = DrawingPaint.resolve(
                    fill: fill,
                    stroke: stroke,
                    lineWidth: lineWidth,
                    defaultWhenBothEmpty: .fill,
                    theme: theme
                ) else { return nil }
                let path: Path
                if cornerRadius > 0 {
                    let clamped = min(cornerRadius, min(rect.width, rect.height) / 2)
                    path = Path(roundedRect: rect, cornerRadius: clamped)
                } else {
                    path = Path(rect)
                }
                return Resolved(path: path, paint: paint)
            case let .oval(rect, fill, stroke, lineWidth):
                guard let paint = DrawingPaint.resolve(
                    fill: fill,
                    stroke: stroke,
                    lineWidth: lineWidth,
                    defaultWhenBothEmpty: .fill,
                    theme: theme
                ) else { return nil }
                return Resolved(path: Path(ellipseIn: rect), paint: paint)
            case let .line(from, to, colorToken, lineWidth):
                let trimmed = colorToken.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let strokeColor = trimmed.isEmpty ? theme.tint : Modified.color(trimmed, theme: theme) else { return nil }
                var path = Path()
                path.move(to: from)
                path.addLine(to: to)
                return Resolved(
                    path: path,
                    paint: DrawingPaint(fill: nil, stroke: strokeColor, lineWidth: lineWidth)
                )
            case let .path(spec, fill, stroke, lineWidth):
                guard let paint = DrawingPaint.resolve(
                    fill: fill,
                    stroke: stroke,
                    lineWidth: lineWidth,
                    defaultWhenBothEmpty: .stroke,
                    theme: theme
                ) else { return nil }
                return Resolved(path: spec.makePath(), paint: paint)
            }
        }
    }

    var body: some View {
        let resolved = resolve(CanvasCommand.commands(from: node))
        Canvas { context, _ in
            for command in resolved {
                if let fillColor = command.fill {
                    context.fill(command.path, with: .color(fillColor))
                }
                if let strokeColor = command.stroke {
                    context.stroke(command.path, with: .color(strokeColor), style: command.strokeStyle)
                }
            }
        }
    }
}
