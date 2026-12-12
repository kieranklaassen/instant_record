import SwiftUI

struct DrawingPaint: Equatable, Sendable {
    enum DefaultMode: Equatable, Sendable {
        case fill
        case stroke
    }

    let fill: Color?
    let stroke: Color?
    let lineWidth: CGFloat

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

struct PathSpec: Equatable, Sendable {
    enum Segment: Equatable, Sendable {
        case move(CGPoint)
        case line(CGPoint)
        case quad(control: CGPoint, to: CGPoint)
        case curve(control1: CGPoint, control2: CGPoint, to: CGPoint)
        case close
    }

    private enum Token {
        case command(Character)
        case number(CGFloat)
    }

    static let maxSegments = 4096

    let segments: [Segment]

    nonisolated static func parse(_ raw: String) -> PathSpec? {
        guard let tokens = tokenize(raw), !tokens.isEmpty else { return nil }
        var segments: [Segment] = []
        var index = 0
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var hasCurrent = false

        func takeNumber() -> CGFloat? {
            guard index < tokens.count, case let .number(value) = tokens[index] else { return nil }
            index += 1
            return value
        }

        func hasMoreNumbers() -> Bool {
            guard index < tokens.count, case .number = tokens[index] else { return false }
            return true
        }

        func append(_ segment: Segment) -> Bool {
            guard segments.count < maxSegments else { return false }
            segments.append(segment)
            return true
        }

        func finitePoint(x: CGFloat, y: CGFloat) -> CGPoint? {
            guard x.isFinite, y.isFinite else { return nil }
            return CGPoint(x: x, y: y)
        }

        while index < tokens.count {
            guard case let .command(cmd) = tokens[index] else { return nil }
            index += 1
            if !hasCurrent && cmd != "M" && cmd != "m" {
                return nil
            }
            switch cmd {
            case "M", "m":
                let relative = cmd == "m"
                var first = true
                repeat {
                    guard let dx = takeNumber(), let dy = takeNumber() else { return nil }
                    let nextX = relative && hasCurrent ? current.x + dx : dx
                    let nextY = relative && hasCurrent ? current.y + dy : dy
                    guard let point = finitePoint(x: nextX, y: nextY) else { return nil }
                    if first {
                        guard append(.move(point)) else { return nil }
                        subpathStart = point
                        first = false
                    } else {
                        guard append(.line(point)) else { return nil }
                    }
                    current = point
                    hasCurrent = true
                } while hasMoreNumbers()
            case "L", "l":
                let relative = cmd == "l"
                repeat {
                    guard let dx = takeNumber(), let dy = takeNumber() else { return nil }
                    guard let point = finitePoint(x: relative ? current.x + dx : dx, y: relative ? current.y + dy : dy) else { return nil }
                    guard append(.line(point)) else { return nil }
                    current = point
                } while hasMoreNumbers()
            case "H", "h":
                let relative = cmd == "h"
                repeat {
                    guard let dx = takeNumber() else { return nil }
                    guard let point = finitePoint(x: relative ? current.x + dx : dx, y: current.y) else { return nil }
                    guard append(.line(point)) else { return nil }
                    current = point
                } while hasMoreNumbers()
            case "V", "v":
                let relative = cmd == "v"
                repeat {
                    guard let dy = takeNumber() else { return nil }
                    guard let point = finitePoint(x: current.x, y: relative ? current.y + dy : dy) else { return nil }
                    guard append(.line(point)) else { return nil }
                    current = point
                } while hasMoreNumbers()
            case "Q", "q":
                let relative = cmd == "q"
                repeat {
                    guard let cx = takeNumber(), let cy = takeNumber(),
                          let dx = takeNumber(), let dy = takeNumber() else { return nil }
                    guard let control = finitePoint(x: relative ? current.x + cx : cx, y: relative ? current.y + cy : cy),
                          let end = finitePoint(x: relative ? current.x + dx : dx, y: relative ? current.y + dy : dy) else { return nil }
                    guard append(.quad(control: control, to: end)) else { return nil }
                    current = end
                } while hasMoreNumbers()
            case "C", "c":
                let relative = cmd == "c"
                repeat {
                    guard let c1x = takeNumber(), let c1y = takeNumber(),
                          let c2x = takeNumber(), let c2y = takeNumber(),
                          let dx = takeNumber(), let dy = takeNumber() else { return nil }
                    guard let control1 = finitePoint(x: relative ? current.x + c1x : c1x, y: relative ? current.y + c1y : c1y),
                          let control2 = finitePoint(x: relative ? current.x + c2x : c2x, y: relative ? current.y + c2y : c2y),
                          let end = finitePoint(x: relative ? current.x + dx : dx, y: relative ? current.y + dy : dy) else { return nil }
                    guard append(.curve(control1: control1, control2: control2, to: end)) else { return nil }
                    current = end
                } while hasMoreNumbers()
            case "Z", "z":
                guard !hasMoreNumbers() else { return nil }
                guard append(.close) else { return nil }
                current = subpathStart
            default:
                return nil
            }
        }

        return segments.isEmpty ? nil : PathSpec(segments: segments)
    }

    private nonisolated static func tokenize(_ raw: String) -> [Token]? {
        var tokens: [Token] = []
        var i = raw.startIndex
        let end = raw.endIndex

        func isCommand(_ ch: Character) -> Bool {
            switch ch {
            case "M", "m", "L", "l", "H", "h", "V", "v", "Q", "q", "C", "c", "Z", "z": true
            default: false
            }
        }

        while i < end {
            let ch = raw[i]
            if ch.isWhitespace || ch == "," {
                i = raw.index(after: i)
                continue
            }
            if isCommand(ch) {
                tokens.append(.command(ch))
                i = raw.index(after: i)
                continue
            }
            if ch == "-" || ch == "+" || ch == "." || (ch >= "0" && ch <= "9") {
                let start = i
                var sawDigit = false
                var sawDot = false
                var sawExp = false
                if ch == "-" || ch == "+" {
                    i = raw.index(after: i)
                }
                while i < end {
                    let c = raw[i]
                    if c >= "0" && c <= "9" {
                        sawDigit = true
                        i = raw.index(after: i)
                    } else if c == "." && !sawDot && !sawExp {
                        sawDot = true
                        i = raw.index(after: i)
                    } else if (c == "e" || c == "E") && sawDigit && !sawExp {
                        sawExp = true
                        i = raw.index(after: i)
                        if i < end && (raw[i] == "+" || raw[i] == "-") {
                            i = raw.index(after: i)
                        }
                        var expDigits = false
                        while i < end && raw[i] >= "0" && raw[i] <= "9" {
                            expDigits = true
                            i = raw.index(after: i)
                        }
                        guard expDigits else { return nil }
                    } else {
                        break
                    }
                }
                guard sawDigit, let value = Modified.number(raw[start..<i]) else { return nil }
                tokens.append(.number(value))
                continue
            }
            return nil
        }
        return tokens
    }

    nonisolated func makePath() -> Path {
        Path { path in
            for segment in segments {
                switch segment {
                case let .move(point):
                    path.move(to: point)
                case let .line(point):
                    path.addLine(to: point)
                case let .quad(control, to):
                    path.addQuadCurve(to: to, control: control)
                case let .curve(control1, control2, to):
                    path.addCurve(to: to, control1: control1, control2: control2)
                case .close:
                    path.closeSubpath()
                }
            }
        }
    }
}

struct PathShapeView: View {
    let node: Node
    let theme: Theme

    var body: some View {
        if let spec = PathSpec.parse(node.text),
           let paint = DrawingPaint.resolve(
               fill: node.prop("fill"),
               stroke: node.prop("stroke"),
               lineWidth: node.prop("line_width"),
               defaultWhenBothEmpty: .stroke,
               theme: theme
           ) {
            let built = spec.makePath()
            ZStack {
                if let fill = paint.fill {
                    built.fill(fill)
                }
                if let stroke = paint.stroke {
                    built.stroke(stroke, style: StrokeStyle(lineWidth: paint.lineWidth, lineCap: .round, lineJoin: .round))
                }
            }
        }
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

    nonisolated static func parse(_ node: Node) -> CanvasCommand? {
        switch node.kind {
        case "canvas-rect":
            guard let x = number(node.prop("x")),
                  let y = number(node.prop("y")),
                  let width = number(node.prop("width")), width > 0,
                  let height = number(node.prop("height")), height > 0,
                  (x + width).isFinite, (y + height).isFinite else {
                return nil
            }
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
                CGRect(x: x, y: y, width: width, height: height),
                cornerRadius: cornerRadius,
                fill: node.prop("fill"),
                stroke: node.prop("stroke"),
                lineWidth: node.prop("line_width")
            )
        case "canvas-oval":
            guard let x = number(node.prop("x")),
                  let y = number(node.prop("y")),
                  let width = number(node.prop("width")), width > 0,
                  let height = number(node.prop("height")), height > 0,
                  (x + width).isFinite, (y + height).isFinite else {
                return nil
            }
            return .oval(
                CGRect(x: x, y: y, width: width, height: height),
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
    private enum Resolved: Sendable {
        case rect(CGRect, cornerRadius: CGFloat, paint: DrawingPaint)
        case oval(CGRect, paint: DrawingPaint)
        case line(from: CGPoint, to: CGPoint, color: Color, lineWidth: CGFloat)
        case path(PathSpec, paint: DrawingPaint)
    }

    let node: Node
    let theme: Theme

    private func resolve(_ commands: [CanvasCommand]) -> [Resolved] {
        commands.compactMap { command in
            switch command {
            case let .rect(rect, cornerRadius, fill, stroke, lineWidth):
                guard let paint = DrawingPaint.resolve(fill: fill, stroke: stroke, lineWidth: lineWidth, defaultWhenBothEmpty: .fill, theme: theme) else { return nil }
                return .rect(rect, cornerRadius: cornerRadius, paint: paint)
            case let .oval(rect, fill, stroke, lineWidth):
                guard let paint = DrawingPaint.resolve(fill: fill, stroke: stroke, lineWidth: lineWidth, defaultWhenBothEmpty: .fill, theme: theme) else { return nil }
                return .oval(rect, paint: paint)
            case let .line(from, to, colorToken, lineWidth):
                let trimmed = colorToken.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let strokeColor = trimmed.isEmpty ? theme.tint : Modified.color(trimmed, theme: theme) else { return nil }
                return .line(from: from, to: to, color: strokeColor, lineWidth: lineWidth)
            case let .path(spec, fill, stroke, lineWidth):
                guard let paint = DrawingPaint.resolve(fill: fill, stroke: stroke, lineWidth: lineWidth, defaultWhenBothEmpty: .stroke, theme: theme) else { return nil }
                return .path(spec, paint: paint)
            }
        }
    }

    var body: some View {
        let resolved = resolve(CanvasCommand.commands(from: node))
        Canvas { context, _ in
            for command in resolved {
                switch command {
                case let .rect(rect, cornerRadius, paint):
                    let path: Path
                    if cornerRadius > 0 {
                        let clamped = min(cornerRadius, min(rect.width, rect.height) / 2)
                        path = Path(roundedRect: rect, cornerRadius: clamped)
                    } else {
                        path = Path(rect)
                    }
                    if let fillColor = paint.fill {
                        context.fill(path, with: .color(fillColor))
                    }
                    if let strokeColor = paint.stroke {
                        context.stroke(path, with: .color(strokeColor), style: StrokeStyle(lineWidth: paint.lineWidth, lineCap: .round, lineJoin: .round))
                    }
                case let .oval(rect, paint):
                    let path = Path(ellipseIn: rect)
                    if let fillColor = paint.fill {
                        context.fill(path, with: .color(fillColor))
                    }
                    if let strokeColor = paint.stroke {
                        context.stroke(path, with: .color(strokeColor), style: StrokeStyle(lineWidth: paint.lineWidth, lineCap: .round, lineJoin: .round))
                    }
                case let .line(from, to, strokeColor, lineWidth):
                    var path = Path()
                    path.move(to: from)
                    path.addLine(to: to)
                    context.stroke(path, with: .color(strokeColor), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                case let .path(spec, paint):
                    let path = spec.makePath()
                    if let fillColor = paint.fill {
                        context.fill(path, with: .color(fillColor))
                    }
                    if let strokeColor = paint.stroke {
                        context.stroke(path, with: .color(strokeColor), style: StrokeStyle(lineWidth: paint.lineWidth, lineCap: .round, lineJoin: .round))
                    }
                }
            }
        }
    }
}
