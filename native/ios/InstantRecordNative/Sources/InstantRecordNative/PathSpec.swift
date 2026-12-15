import SwiftUI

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
                    built.stroke(stroke, style: paint.strokeStyle)
                }
            }
        }
    }
}
