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

/// Follows one finger. Let go beyond a threshold, it performs: a card has
/// left by then, and anything else springs back.
struct Dragged: ViewModifier {
    let node: Node
    let swipes: [Node]
    let drag: Node?
    let perform: (Node, [String: String]) -> Void
    let afterwards: (@escaping () -> Void) -> Void
    @State private var way = CGSize.zero
    @State private var leaving = false
    // Which swipe it is leaving by, and whether Ruby has been told of it.
    @State private var flight = 0
    @State private var told = false
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var rightToLeft: Bool { direction == .rightToLeft }

    /// Cards whose gestures carry the same `args` are told apart only once
    /// Ruby has been told.
    static func another(_ was: Node, _ now: Node, told: Bool) -> Bool {
        func args(_ node: Node) -> [[String: String]] { Touch.lines(node).map(\.args) }
        return args(was) != args(now) || (told && args(now).allSatisfy(\.isEmpty))
    }

    private var across: Bool { swipes.contains { ["leading", "trailing"].contains($0.prop("edge")) } || drag.map { $0.prop("axis") != "vertical" } ?? false }
    private var down: Bool { swipes.contains { ["top", "bottom"].contains($0.prop("edge")) } || drag.map { $0.prop("axis") != "horizontal" } ?? false }
    private var highPriority: Bool { (drag.map(Touch.isHighPriority) ?? false) || swipes.contains(where: Touch.isHighPriority) }

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(drag == nil && across && !reduced ? Double(way.width) / 22 : 0))
            // `way` is the finger's, and an offset is mirrored right to left.
            .offset(reduced && leaving ? .zero : CGSize(width: rightToLeft ? -way.width : way.width, height: way.height))
            .opacity(leaving ? 0 : 1)
            .onChange(of: node) { was, now in
                // Another card in the same place, and not a word changed on
                // the one that leaves.
                guard leaving, Self.another(was, now, told: told) else { return }
                leaving = false
                way = .zero
            }
            .modifier(Pan(across: across, down: down, highPriority: highPriority, moved: moved, ended: ended, cancelled: rest))
    }

    // It gives little towards an edge that it cannot leave by.
    private func moved(_ to: CGSize) {
        guard !leaving else { return }
        func give(_ amount: Double, _ less: String, _ more: String) -> Double {
            let free = drag != nil || swipes.contains { $0.prop("edge") == (amount < 0 ? less : more) }
            return free ? amount : amount / 4
        }
        way = CGSize(width: across ? give(to.width, rightToLeft ? "trailing" : "leading", rightToLeft ? "leading" : "trailing") : 0,
                     height: down ? give(to.height, "top", "bottom") : 0)
    }

    private func rest() {
        withAnimation(reduced ? nil : .spring(duration: 0.4, bounce: 0.25)) {
            way = .zero
            leaving = false
        }
    }

    private func ended(_ at: CGSize, _ thrown: CGSize) {
        guard !leaving else { return }
        if let swipe = Touch.swipe(swipes, way: at, thrown: thrown, rightToLeft: rightToLeft) { return leave(swipe, at) }
        if let drag, let values = Touch.drag(drag, way: at, rightToLeft: rightToLeft) { perform(drag, values) }
        rest()
    }

    private func leave(_ swipe: Node, _ at: CGSize) {
        let edge = swipe.prop("edge")
        let far = 700.0
        flight += 1
        told = false
        let mine = flight
        withAnimation(reduced ? nil : .easeOut(duration: 0.25)) {
            leaving = true
            way = switch edge {
            case "leading": CGSize(width: rightToLeft ? far : -far, height: at.height)
            case "trailing": CGSize(width: rightToLeft ? -far : far, height: at.height)
            case "top": CGSize(width: at.width, height: -far)
            default: CGSize(width: at.width, height: far)
            }
        } completion: {
            perform(swipe, ["edge": edge])
            if mine == flight { told = true }
            // It is back when Ruby kept it.
            afterwards { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if leaving, mine == flight { rest() } } }
        }
    }
}

/// One finger, along the axes it may go. From iOS 18 a recognizer that does
/// not begin along another, so that what scrolls around it still scrolls.
private struct Pan: ViewModifier {
    let across: Bool
    let down: Bool
    let highPriority: Bool
    let moved: (CGSize) -> Void
    let ended: (CGSize, CGSize) -> Void
    let cancelled: () -> Void
    @GestureState private var held = false
    @State private var begun: Bool?

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 14)
            .updating($held) { _, held, _ in held = true }
            .onChanged { now in
                if begun == nil { begun = Touch.begins(speed: .zero, translation: CGPoint(x: now.translation.width, y: now.translation.height), across: across, down: down) }
                if begun == true { moved(now.translation) }
            }
            .onEnded { now in
                if begun == true { ended(now.translation, now.predictedEndTranslation) }
                begun = nil
            }
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18, *) {
            // SwiftUI only exposes `View.gesture(_ representable: some UIGestureRecognizerRepresentable)`
            // (no `highPriorityGesture` overload exists in the iOS SDK because
            // `UIGestureRecognizerRepresentable` does not conform to `Gesture`), and falling back to
            // `.highPriorityGesture(dragGesture)` would break axis-gated `ScrollView` handoff.
            // `AxisPan.Coordinator` enforces `highPriority` at the UIKit failure-requirement layer.
            content.gesture(AxisPan(across: across, down: down, highPriority: highPriority, moved: moved, ended: ended, cancelled: cancelled))
        } else {
            dragged(content)
        }
        #else
        dragged(content)
        #endif
    }

    private func dragged(_ content: Content) -> some View {
        content
            .gesture(dragGesture, isEnabled: !highPriority)
            .highPriorityGesture(dragGesture, isEnabled: highPriority)
            .onChange(of: held) { _, now in
                // Taken from it by what scrolls.
                guard !now else { return }
                DispatchQueue.main.async {
                    if begun == true { cancelled() }
                    begun = nil
                }
            }
    }
}

#if os(iOS)
@available(iOS 18, *)
struct AxisPan: UIGestureRecognizerRepresentable {
    let across: Bool
    let down: Bool
    let highPriority: Bool
    let moved: (CGSize) -> Void
    let ended: (CGSize, CGSize) -> Void
    let cancelled: () -> Void

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var across = false, down = false, highPriority = false

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            return Touch.begins(speed: pan.velocity(in: pan.view), translation: pan.translation(in: pan.view), across: across, down: down)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            let isScreenEdgePan = otherGestureRecognizer is UIScreenEdgePanGestureRecognizer
            let isPanOrSwipe = (otherGestureRecognizer is UIPanGestureRecognizer && !isScreenEdgePan) || otherGestureRecognizer is UISwipeGestureRecognizer
            let otherCoordinator = otherGestureRecognizer.delegate as? Coordinator
            let otherIsHighPriorityAxisPan = otherCoordinator?.highPriority ?? false
            let otherIsStrictDescendant: Bool
            if let mine = gestureRecognizer.view, let theirs = otherGestureRecognizer.view, mine !== theirs {
                otherIsStrictDescendant = theirs.isDescendant(of: mine)
            } else {
                otherIsStrictDescendant = false
            }
            return Touch.panPreempts(
                highPriority: highPriority,
                isPanOrSwipe: isPanOrSwipe,
                isScreenEdgePan: isScreenEdgePan,
                otherIsHighPriorityAxisPan: otherIsHighPriorityAxisPan,
                otherIsStrictDescendant: otherIsStrictDescendant
            )
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        context.coordinator.across = across
        context.coordinator.down = down
        context.coordinator.highPriority = highPriority
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        context.coordinator.across = across
        context.coordinator.down = down
        context.coordinator.highPriority = highPriority
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        // In the window, since the view itself moves with the finger.
        let at = pan.translation(in: pan.view?.window), speed = pan.velocity(in: pan.view?.window)
        let way = CGSize(width: at.x, height: at.y)
        switch pan.state {
        case .began, .changed: moved(way)
        case .ended: ended(way, CGSize(width: at.x + speed.x * 0.25, height: at.y + speed.y * 0.25))
        case .cancelled, .failed: cancelled()
        default: break
        }
    }
}

/// Held, and then moved, which leaves a finger that does not wait to what scrolls.
@available(iOS 18, *)
private struct HeldDrag: UIGestureRecognizerRepresentable {
    let moved: (CGSize) -> Void
    let ended: (Bool) -> Void

    final class Coordinator: NSObject { var from = CGPoint.zero }
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0.3
        return press
    }

    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        let at = press.location(in: press.view?.window)
        switch press.state {
        case .began:
            context.coordinator.from = at
            moved(.zero)
        case .changed: moved(CGSize(width: at.x - context.coordinator.from.x, height: at.y - context.coordinator.from.y))
        case .ended: ended(true)
        case .cancelled, .failed: ended(false)
        default: break
        }
    }
}
#endif

/// Elements outside a list that a finger puts in another order. Ruby hears
/// the ids as they are, once, when the finger leaves.
struct DragOrder: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @State private var order: [String] = []
    @State private var held: String?
    @State private var way = CGSize.zero
    @State private var start = CGPoint.zero
    @State private var frames: [String: CGRect] = [:]
    @Namespace private var space
    @State private var asked = 0
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.layoutDirection) private var direction

    private var rightToLeft: Bool { across && direction == .rightToLeft }
    private var given: [String] { node.keyed.map(\.key) }
    private var shown: [String] { order.isEmpty || Set(order) != Set(given) ? given : order }
    private var across: Bool { node.prop("axis") == "horizontal" }

    var body: some View {
        let items = Dictionary(node.keyed.map { ($0.key, $0.node) }) { first, _ in first }
        let layout = across ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        layout {
            ForEach(shown, id: \.self) { id in
                if let item = items[id] { one(item, id) }
            }
        }
        .coordinateSpace(.named(space))
        .onChange(of: given) { _, now in
            guard let one = held, now.contains(one) else {
                held = nil
                way = .zero
                order = []
                return
            }
            order = Self.kept(order, of: now)
        }
    }

    /// The order under the finger, of what there is now.
    static func kept(_ order: [String], of given: [String]) -> [String] {
        order.filter(given.contains) + given.filter { !order.contains($0) }
    }

    private func one(_ item: Node, _ id: String) -> some View {
        let space = space
        return NodeView(node: item, route: route, host: host)
            .offset(held == id ? offset(id) : .zero)
            .scaleEffect(held == id && !reduced ? 1.03 : 1)
            .shadow(color: .black.opacity(held == id ? 0.2 : 0), radius: 8, y: 4)
            // Outside the offset, which is worked out from it: inside, each
            // would move the other without end.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { frames[id] = $0 }
            .zIndex(held == id ? 1 : 0)
            .sensoryFeedback(.selection, trigger: held == id ? shown : [])
            .modifier(Holding(moved: { moved(id, $0) }, ended: { ended(id, $0) }))
            .accessibilityAction(named: across ? "Move left" : "Move up") { step(id, rightToLeft ? 1 : -1) }
            .accessibilityAction(named: across ? "Move right" : "Move down") { step(id, rightToLeft ? -1 : 1) }
    }

    // Under the finger, wherever the layout has since put it.
    private func offset(_ id: String) -> CGSize {
        let now = frames[id].map { CGPoint(x: $0.midX, y: $0.midY) } ?? start
        // Frames and fingers are not mirrored right to left, and an offset is.
        let x = start.x + way.width - now.x
        return across ? CGSize(width: rightToLeft ? -x : x, height: 0) : CGSize(width: 0, height: start.y + way.height - now.y)
    }

    private func moved(_ id: String, _ to: CGSize) {
        if held == nil {
            start = frames[id].map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
            held = id
            order = shown
        }
        guard held == id else { return }
        way = to
        let sign = rightToLeft ? -1.0 : 1
        let next = Self.order(order, moving: id, to: across ? sign * (start.x + to.width) : start.y + to.height, middles: frames.mapValues { across ? sign * $0.midX : $0.midY })
        if next != order { withAnimation(reduced ? nil : .snappy) { order = next } }
    }

    /// The order with one element where its middle now is among the others'.
    static func order(_ order: [String], moving id: String, to place: Double, middles: [String: Double]) -> [String] {
        var others = order.filter { $0 != id }
        // An element's own slot is left out: the others' middles say where it fits.
        let at = others.firstIndex { place < (middles[$0] ?? .infinity) } ?? others.count
        others.insert(id, at: at)
        return others
    }

    private func ended(_ id: String, _ kept: Bool) {
        guard held == id else { return }
        withAnimation(reduced ? nil : .snappy) {
            held = nil
            way = .zero
            if !kept { order = [] }
        }
        if kept { tell() }
    }

    private func step(_ id: String, _ by: Int) {
        var now = shown
        guard let at = now.firstIndex(of: id), now.indices.contains(at + by) else { return }
        now.swapAt(at, at + by)
        order = now
        tell()
    }

    private func tell() {
        guard order != given, Set(order) == Set(given) else { return }
        host.perform(node.action, args: node.args.merging(["order": order.joined(separator: ",")]) { _, new in new }, on: route)
        // Ruby's order is the one that counts, also when it said no.
        asked += 1
        let mine = asked
        host.afterwards { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if held == nil, mine == asked { withAnimation(reduced ? nil : .default) { order = [] } } } }
    }
}

private struct Holding: ViewModifier {
    let moved: (CGSize) -> Void
    let ended: (Bool) -> Void
    @GestureState private var holding = false
    @State private var going = false

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18, *) {
            content.gesture(HeldDrag(moved: moved, ended: ended))
        } else {
            sequenced(content)
        }
        #else
        sequenced(content)
        #endif
    }

    private func sequenced(_ content: Content) -> some View {
        content
            .gesture(LongPressGesture(minimumDuration: 0.3).sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                .updating($holding) { now, holding, _ in if case .second(true, _) = now { holding = true } }
                .onChanged { now in
                    guard case .second(true, let drag) = now else { return }
                    going = true
                    moved(drag?.translation ?? .zero)
                }
                .onEnded { _ in
                    if going { ended(true) }
                    going = false
                })
            .onChange(of: holding) { _, now in
                guard !now else { return }
                DispatchQueue.main.async {
                    if going { ended(false) }
                    going = false
                }
            }
    }
}
