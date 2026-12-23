import SwiftUI

struct PathSpec: Equatable, Sendable {
    enum Segment: Equatable, Sendable {
        case move(CGPoint)
        case line(CGPoint)
        case quad(control: CGPoint, to: CGPoint)
        case curve(control1: CGPoint, control2: CGPoint, to: CGPoint)
        case close
    }

    private enum Command {
        case move(relative: Bool)
        case line(relative: Bool)
        case horizontal(relative: Bool)
        case vertical(relative: Bool)
        case quad(relative: Bool)
        case curve(relative: Bool)
        case close

        nonisolated init?(byte: UInt8) {
            switch byte {
            case UInt8(ascii: "M"): self = .move(relative: false)
            case UInt8(ascii: "m"): self = .move(relative: true)
            case UInt8(ascii: "L"): self = .line(relative: false)
            case UInt8(ascii: "l"): self = .line(relative: true)
            case UInt8(ascii: "H"): self = .horizontal(relative: false)
            case UInt8(ascii: "h"): self = .horizontal(relative: true)
            case UInt8(ascii: "V"): self = .vertical(relative: false)
            case UInt8(ascii: "v"): self = .vertical(relative: true)
            case UInt8(ascii: "Q"): self = .quad(relative: false)
            case UInt8(ascii: "q"): self = .quad(relative: true)
            case UInt8(ascii: "C"): self = .curve(relative: false)
            case UInt8(ascii: "c"): self = .curve(relative: true)
            case UInt8(ascii: "Z"), UInt8(ascii: "z"): self = .close
            default: return nil
            }
        }
    }

    private struct Scanner {
        let utf8: String.UTF8View
        var index: String.UTF8View.Index
        let end: String.UTF8View.Index

        nonisolated init(_ raw: String) {
            self.utf8 = raw.utf8
            self.index = utf8.startIndex
            self.end = utf8.endIndex
        }

        nonisolated private static func isDigit(_ byte: UInt8) -> Bool {
            byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
        }

        nonisolated private static func isNumberStart(_ byte: UInt8) -> Bool {
            byte == UInt8(ascii: "-") || byte == UInt8(ascii: "+") || byte == UInt8(ascii: ".") || isDigit(byte)
        }

        nonisolated mutating func skipSeparators() {
            while index < end {
                switch utf8[index] {
                case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r"), 0x0C, UInt8(ascii: ","):
                    utf8.formIndex(after: &index)
                default:
                    return
                }
            }
        }

        nonisolated mutating func isAtEnd() -> Bool {
            skipSeparators()
            return index >= end
        }

        nonisolated mutating func peekIsNumberStart() -> Bool {
            skipSeparators()
            guard index < end else { return false }
            return Self.isNumberStart(utf8[index])
        }

        nonisolated mutating func takeCommand() -> Command? {
            skipSeparators()
            guard index < end, let command = Command(byte: utf8[index]) else { return nil }
            utf8.formIndex(after: &index)
            return command
        }

        nonisolated mutating func takeNumber() -> CGFloat? {
            skipSeparators()
            guard index < end, Self.isNumberStart(utf8[index]) else { return nil }
            let start = index
            var sawDigit = false
            var sawDot = false
            var sawExp = false

            if utf8[index] == UInt8(ascii: "-") || utf8[index] == UInt8(ascii: "+") {
                utf8.formIndex(after: &index)
            }

            while index < end {
                let byte = utf8[index]
                if Self.isDigit(byte) {
                    sawDigit = true
                    utf8.formIndex(after: &index)
                } else if byte == UInt8(ascii: ".") && !sawDot && !sawExp {
                    sawDot = true
                    utf8.formIndex(after: &index)
                } else if (byte == UInt8(ascii: "e") || byte == UInt8(ascii: "E")) && sawDigit && !sawExp {
                    sawExp = true
                    utf8.formIndex(after: &index)
                    if index < end && (utf8[index] == UInt8(ascii: "+") || utf8[index] == UInt8(ascii: "-")) {
                        utf8.formIndex(after: &index)
                    }
                    var expDigits = false
                    while index < end && Self.isDigit(utf8[index]) {
                        expDigits = true
                        utf8.formIndex(after: &index)
                    }
                    guard expDigits else { return nil }
                } else {
                    break
                }
            }

            guard sawDigit,
                  let parsed = Double(Substring(utf8[start..<index])),
                  parsed.isFinite else {
                return nil
            }
            let value = CGFloat(parsed)
            guard value.isFinite else { return nil }
            return value
        }
    }

    static let maxSegments = 4096

    let segments: [Segment]

    nonisolated static func parse(_ raw: String) -> PathSpec? {
        var scanner = Scanner(raw)
        var segments: [Segment] = []
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var hasCurrent = false

        func append(_ segment: Segment) -> Bool {
            guard segments.count < maxSegments else { return false }
            segments.append(segment)
            return true
        }

        func finitePoint(x: CGFloat, y: CGFloat) -> CGPoint? {
            guard x.isFinite, y.isFinite else { return nil }
            return CGPoint(x: x, y: y)
        }

        while !scanner.isAtEnd() {
            guard let command = scanner.takeCommand() else { return nil }
            if !hasCurrent {
                guard case .move = command else { return nil }
            }
            switch command {
            case let .move(relative):
                var first = true
                repeat {
                    guard let dx = scanner.takeNumber(), let dy = scanner.takeNumber() else { return nil }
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
                } while scanner.peekIsNumberStart()
            case let .line(relative):
                repeat {
                    guard let dx = scanner.takeNumber(), let dy = scanner.takeNumber() else { return nil }
                    guard let point = finitePoint(x: relative ? current.x + dx : dx, y: relative ? current.y + dy : dy) else { return nil }
                    guard append(.line(point)) else { return nil }
                    current = point
                } while scanner.peekIsNumberStart()
            case let .horizontal(relative):
                repeat {
                    guard let dx = scanner.takeNumber() else { return nil }
                    guard let point = finitePoint(x: relative ? current.x + dx : dx, y: current.y) else { return nil }
                    guard append(.line(point)) else { return nil }
                    current = point
                } while scanner.peekIsNumberStart()
            case let .vertical(relative):
                repeat {
                    guard let dy = scanner.takeNumber() else { return nil }
                    guard let point = finitePoint(x: current.x, y: relative ? current.y + dy : dy) else { return nil }
                    guard append(.line(point)) else { return nil }
                    current = point
                } while scanner.peekIsNumberStart()
            case let .quad(relative):
                repeat {
                    guard let cx = scanner.takeNumber(), let cy = scanner.takeNumber(),
                          let dx = scanner.takeNumber(), let dy = scanner.takeNumber() else { return nil }
                    guard let control = finitePoint(x: relative ? current.x + cx : cx, y: relative ? current.y + cy : cy),
                          let end = finitePoint(x: relative ? current.x + dx : dx, y: relative ? current.y + dy : dy) else { return nil }
                    guard append(.quad(control: control, to: end)) else { return nil }
                    current = end
                } while scanner.peekIsNumberStart()
            case let .curve(relative):
                repeat {
                    guard let c1x = scanner.takeNumber(), let c1y = scanner.takeNumber(),
                          let c2x = scanner.takeNumber(), let c2y = scanner.takeNumber(),
                          let dx = scanner.takeNumber(), let dy = scanner.takeNumber() else { return nil }
                    guard let control1 = finitePoint(x: relative ? current.x + c1x : c1x, y: relative ? current.y + c1y : c1y),
                          let control2 = finitePoint(x: relative ? current.x + c2x : c2x, y: relative ? current.y + c2y : c2y),
                          let end = finitePoint(x: relative ? current.x + dx : dx, y: relative ? current.y + dy : dy) else { return nil }
                    guard append(.curve(control1: control1, control2: control2, to: end)) else { return nil }
                    current = end
                } while scanner.peekIsNumberStart()
            case .close:
                guard !scanner.peekIsNumberStart() else { return nil }
                guard append(.close) else { return nil }
                current = subpathStart
            }
        }

        return segments.isEmpty ? nil : PathSpec(segments: segments)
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
