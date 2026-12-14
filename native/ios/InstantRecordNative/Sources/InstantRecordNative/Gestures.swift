import SwiftUI

/// The gestures of an element, as Node's `on_` methods wrote them: each a
/// node whose kind is the gesture, with the action and `args` it performs.
/// SwiftUI follows the finger, and Ruby is told once, when it ends.
enum Touch {
    private final class Held: Sendable {
        let node: Node?
        init(_ node: Node?) { self.node = node }
    }

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private let storage: NSCache<NSString, Held>

        init(limit: Int) {
            let cache = NSCache<NSString, Held>()
            cache.countLimit = limit
            storage = cache
        }

        func node(for line: String) -> Node? {
            let key = line as NSString
            if let held = lock.withLock({ storage.object(forKey: key) }) { return held.node }
            let node = try? Node(json: line)
            lock.withLock { storage.setObject(Held(node), forKey: key) }
            return node
        }
    }

    private static let cache = Cache(limit: 1000)

    /// Read once, however often it is drawn.
    static func read(_ line: String) -> Node? { cache.node(for: line) }

    /// Those of an element.
    static func lines(_ node: Node) -> [Node] { Modified.parse(node.prop("with")).filter { $0.name == "gesture" }.compactMap { read($0.value) } }

    static func amount(_ touch: Node, _ name: String, _ usual: Double) -> Double { Motion.number(touch.prop(name)) ?? usual }

    nonisolated static func isHighPriority(_ touch: Node) -> Bool { touch.prop("priority") == "high" }

    /// Whether a high-priority `AxisPan` should require another recognizer to
    /// fail before recognizing, preserving axis-gated scroll handoff and system
    /// screen-edge back-swipe while avoiding cycles between nested high-priority
    /// `AxisPan` recognizers.
    nonisolated static func panPreempts(
        highPriority: Bool,
        isPanOrSwipe: Bool,
        isScreenEdgePan: Bool = false,
        otherIsHighPriorityAxisPan: Bool,
        otherIsStrictDescendant: Bool
    ) -> Bool {
        guard highPriority, isPanOrSwipe, !isScreenEdgePan else { return false }
        if otherIsHighPriorityAxisPan { return otherIsStrictDescendant }
        return true
    }

    static func written(_ number: Double) -> String {
        guard number.isFinite else { return "0" }
        let rounded = (number * 100).rounded() / 100
        return ElementView.written(rounded.isFinite ? rounded : number)
    }

    /// The action's name for who cannot make the gesture.
    static func label(_ touch: Node) -> String {
        let text = touch.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return text }
        let words = touch.action.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = words.isEmpty ? touch.kind.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespacesAndNewlines) : words
        return fallback.prefix(1).uppercased() + fallback.dropFirst()
    }

    /// How far a drag went towards an edge.
    static func towards(_ edge: String, _ way: CGSize, rightToLeft: Bool) -> Double {
        switch edge {
        case "leading": rightToLeft ? way.width : -way.width
        case "trailing": rightToLeft ? -way.width : way.width
        case "top": -way.height
        case "bottom": way.height
        default: 0
        }
    }

    private static func edge(_ way: CGSize, axis: String, rightToLeft: Bool) -> String {
        let across = axis == "horizontal" || (axis != "vertical" && abs(way.width) >= abs(way.height))
        if across { return (way.width < 0) != rightToLeft ? "leading" : "trailing" }
        return way.height < 0 ? "top" : "bottom"
    }

    /// The swipe a drag that ended comes to: the edge it went beyond, or was
    /// thrown at. Nil when it went nowhere far enough.
    static func swipe(_ touches: [Node], way: CGSize, thrown: CGSize, rightToLeft: Bool) -> Node? {
        guard way.width.isFinite, way.height.isFinite else { return nil }
        let safeThrown = thrown.width.isFinite && thrown.height.isFinite ? thrown : .zero
        return touches.filter { $0.kind == "swipe" }
            .filter { touch in
                let room = max(1, amount(touch, "threshold", 110))
                let went = towards(touch.prop("edge"), way, rightToLeft: rightToLeft)
                return went >= room || (went >= room / 3 && towards(touch.prop("edge"), safeThrown, rightToLeft: rightToLeft) >= room * 2)
            }
            .max { towards($0.prop("edge"), way, rightToLeft: rightToLeft) < towards($1.prop("edge"), way, rightToLeft: rightToLeft) }
    }

    /// What Ruby is told of a drag, or nil for one that stopped short.
    static func drag(_ touch: Node, way: CGSize, rightToLeft: Bool) -> [String: String]? {
        let axis = touch.prop("axis")
        let x = axis == "vertical" ? 0 : way.width, y = axis == "horizontal" ? 0 : way.height
        guard x.isFinite, y.isFinite, hypot(x, y) >= max(1, amount(touch, "threshold", 60)) else { return nil }
        return ["x": written(x), "y": written(y), "edge": edge(CGSize(width: x, height: y), axis: axis, rightToLeft: rightToLeft)]
    }

    static func scale(_ touch: Node, _ scale: Double) -> Double {
        let rawLeast = amount(touch, "least", 0.5)
        let least = rawLeast > 0 ? rawLeast : 0.5
        let rawMost = amount(touch, "most", 4)
        let most = max(least, rawMost > 0 ? rawMost : 4)
        let value = scale.isNaN ? 1 : scale
        return min(max(value, least), most)
    }

    static func begins(speed: CGPoint, translation: CGPoint = .zero, across: Bool, down: Bool) -> Bool {
        let vector = speed.x == 0 && speed.y == 0 ? translation : speed
        guard vector.x.isFinite, vector.y.isFinite else { return false }
        let x = abs(vector.x), y = abs(vector.y)
        if x == 0 && y == 0 { return false }
        if x > y { return across }
        if y > x { return down }
        return across && down
    }

    /// What VoiceOver offers in the gestures' place. A pinch has the
    /// system's own zoom action instead.
    static func accessible(_ touches: [Node], rightToLeft: Bool = false) -> [(label: String, touch: Node, values: [String: String])] {
        touches.flatMap { touch -> [(label: String, touch: Node, values: [String: String])] in
            let label = label(touch)
            switch touch.kind {
            case "drag":
                let far = max(1, amount(touch, "threshold", 60))
                let all: [(String, String, Double, Double)] = [("left", rightToLeft ? "trailing" : "leading", -far, 0), ("right", rightToLeft ? "leading" : "trailing", far, 0), ("up", "top", 0, -far), ("down", "bottom", 0, far)]
                let ways = touch.prop("axis") == "horizontal" ? Array(all[..<2]) : touch.prop("axis") == "vertical" ? Array(all[2...]) : all
                return ways.map { ("\(label) \($0.0)", touch, ["edge": $0.1, "x": written($0.2), "y": written($0.3)]) }
            case "swipe":
                let edge = touch.prop("edge")
                guard ["leading", "trailing", "top", "bottom"].contains(edge) else { return [] }
                return [(label, touch, ["edge": edge])]
            case "turn":
                let rawStep = abs(amount(touch, "step", 90))
                let step = rawStep > 0 ? rawStep : 90
                return [("\(label) right", touch, ["degrees": written(step)]), ("\(label) left", touch, ["degrees": written(-step)])]
            case "hold", "taps", "pull": return [(label, touch, [:])]
            default: return []
            }
        }
    }
}

/// Taps of more than one, inside whatever answers to one, which is the order
/// in which SwiftUI waits for the second.
struct CountedTaps: ViewModifier {
    let touches: [Node]
    let route: Route
    let host: AppHost

    func body(content: Content) -> some View {
        touches.filter { $0.kind == "taps" }.sorted { Touch.amount($0, "count", 2) > Touch.amount($1, "count", 2) }.reduce(AnyView(content)) { view, touch in
            let count = Int(min(max(Touch.amount(touch, "count", 2), 1), 10))
            let high = Touch.isHighPriority(touch)
            let tap = TapGesture(count: count).onEnded {
                host.perform(touch.action, args: touch.args, on: route)
            }
            return AnyView(
                view
                    .contentShape(Rectangle())
                    .gesture(tap, isEnabled: !high)
                    .highPriorityGesture(tap, isEnabled: high)
            )
        }
    }
}

struct Gestures: ViewModifier {
    let touches: [Node]
    let route: Route
    let host: AppHost
    let node: Node
    @Environment(\.layoutDirection) private var direction

    /// What VoiceOver works one by one, and a stack read as one would hide.
    private static let worked: Set<String> = ["field", "secure", "editor", "search", "toggle", "slider", "stepper", "picker", "dates", "colors", "days", "rating", "signature", "paste", "photo",
                                              "scroll", "list", "form", "pages", "carousel", "dots", "drag-order", "disclosure", "map", "video", "web", "swift"]

    static func readAsOne(_ node: Node) -> Bool { !node.children.isEmpty && !holds(node) }
    private static func holds(_ node: Node) -> Bool { worked.contains(node.kind) || node.children.contains(where: holds) }

    private func first(_ kind: String) -> Node? { touches.first { $0.kind == kind } }
    private func perform(_ touch: Node, _ values: [String: String] = [:]) { host.perform(touch.action, args: touch.args, values: values, on: route) }

    func body(content: Content) -> some View {
        var view = AnyView(content)
        if first("pinch") != nil || first("turn") != nil { view = AnyView(view.modifier(Pinched(pinch: first("pinch"), turn: first("turn"), perform: perform))) }
        if let hold = first("hold") {
            let duration = max(0.1, Touch.amount(hold, "seconds", 0.5))
            let high = Touch.isHighPriority(hold)
            let longPress = LongPressGesture(minimumDuration: duration).onEnded { _ in perform(hold) }
            view = AnyView(
                view
                    .contentShape(Rectangle())
                    .gesture(longPress, isEnabled: !high)
                    .highPriorityGesture(longPress, isEnabled: high)
            )
        }
        let swipes = touches.filter { $0.kind == "swipe" }
        if !swipes.isEmpty || first("drag") != nil { view = AnyView(view.contentShape(Rectangle()).modifier(Dragged(node: node, swipes: swipes, drag: first("drag"), perform: perform, afterwards: host.afterwards))) }
        if let pull = first("pull") {
            view = AnyView(view.refreshable {
                perform(pull)
                await host.refresh()
            })
        }
        // What scrolls is read row by row.
        if Self.readAsOne(node) { view = AnyView(view.accessibilityElement(children: .combine)) }
        let others = Touch.accessible(touches, rightToLeft: direction == .rightToLeft)
        return view.accessibilityActions {
            ForEach(Array(others.enumerated()), id: \.offset) { _, other in Button(other.label) { perform(other.touch, other.values) } }
        }
    }
}

/// Follows two fingers, and goes back when they leave: what lasts is Ruby's.
struct Pinched: ViewModifier {
    enum Mode: Equatable, Sendable {
        case none
        case pinch(high: Bool)
        case turn(high: Bool)
        case both(high: Bool)

        nonisolated static func resolve(pinch: Node?, turn: Node?) -> Mode {
            let highPinch = pinch.map(Touch.isHighPriority) ?? false
            let highTurn = turn.map(Touch.isHighPriority) ?? false
            switch (pinch != nil, turn != nil) {
            case (true, true):
                return .both(high: highPinch || highTurn)
            case (true, false):
                return .pinch(high: highPinch)
            case (false, true):
                return .turn(high: highTurn)
            case (false, false):
                return .none
            }
        }
    }

    let pinch: Node?
    let turn: Node?
    let perform: (Node, [String: String]) -> Void
    @GestureState private var scale = 1.0
    @GestureState private var angle = Angle.zero

    private var magnify: some Gesture {
        MagnifyGesture()
            .updating($scale) { now, scale, _ in if let pinch { scale = Touch.scale(pinch, now.magnification) } }
            .onEnded { now in if let pinch { perform(pinch, ["scale": Touch.written(Touch.scale(pinch, now.magnification))]) } }
    }

    private var rotate: some Gesture {
        RotateGesture()
            .updating($angle) { now, angle, _ in angle = now.rotation }
            .onEnded { now in if let turn { perform(turn, ["degrees": Touch.written(now.rotation.degrees)]) } }
    }

    func body(content: Content) -> some View {
        let mode = Mode.resolve(pinch: pinch, turn: turn)
        let combined = magnify.simultaneously(with: rotate)
        content
            .scaleEffect(scale)
            .rotationEffect(angle)
            .animation(.spring(duration: 0.3), value: scale == 1 && angle == .zero)
            .gesture(magnify, isEnabled: mode == .pinch(high: false) || mode == .both(high: false))
            .highPriorityGesture(magnify, isEnabled: mode == .pinch(high: true))
            .simultaneousGesture(rotate, isEnabled: mode == .turn(high: false) || mode == .both(high: false))
            .highPriorityGesture(rotate, isEnabled: mode == .turn(high: true))
            .highPriorityGesture(combined, isEnabled: mode == .both(high: true))
            .modifier(ZoomAction(pinch: pinch, perform: perform))
    }
}

private struct ZoomAction: ViewModifier {
    let pinch: Node?
    let perform: (Node, [String: String]) -> Void

    func body(content: Content) -> some View {
        if let pinch {
            content.accessibilityZoomAction { perform(pinch, ["scale": Touch.written(Touch.scale(pinch, $0.direction == .zoomIn ? 1.5 : 1 / 1.5))]) }
        } else {
            content
        }
    }
}
