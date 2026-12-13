import SwiftUI

/// How a Ruby screen moves. Ruby names it once, as styles, and SwiftUI runs
/// it each frame. An element that names none of these never comes here.
enum Motion {
    /// The styles this file draws. Modifiers.swift draws the others.
    static let names: Set<String> = [
        "enter", "leave", "appear", "stagger", "content", "matched", "opens", "scroll-effect", "parallax", "phases", "keyframes", "keyframes-loop",
        "symbol-change", "haptic", "trigger", "shown", "when", "glass-id", "glass-union", "accessibility-linked-group", "accessibility-rotor-entry", "accessibility-rotor", "touches", "gesture",
    ]

    /// Reduce Motion, outside a view.
    @MainActor
    static var reduced: Bool {
        #if os(iOS)
        UIAccessibility.isReduceMotionEnabled
        #else
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #endif
    }

    /// "spring 0.4 0.2 delay 0.1": its name, seconds, bounce, and how long it waits.
    static func curve(_ text: String) -> Animation {
        let words = text.split(separator: " ").map(String.init)
        let wait = words.firstIndex(of: "delay")
        let amounts = words[..<(wait ?? words.endIndex)].dropFirst().compactMap(number)
        let seconds = amounts.first.map { max(0.01, $0) }
        let bounce = amounts.count > 1 ? min(max(amounts[1], -1), 1) : nil
        var curve: Animation
        switch words.first {
        case "spring": curve = seconds == nil ? .spring : .spring(duration: seconds ?? 0.5, bounce: bounce ?? 0)
        case "bouncy": curve = .bouncy(duration: seconds ?? 0.5, extraBounce: bounce ?? 0)
        case "snappy": curve = .snappy(duration: seconds ?? 0.5, extraBounce: bounce ?? 0)
        case "smooth": curve = .smooth(duration: seconds ?? 0.5, extraBounce: bounce ?? 0)
        case "ease-in": curve = .easeIn(duration: seconds ?? 0.35)
        case "ease-out": curve = .easeOut(duration: seconds ?? 0.35)
        case "ease-in-out": curve = .easeInOut(duration: seconds ?? 0.35)
        case "linear": curve = .linear(duration: seconds ?? 0.35)
        default: curve = .default
        }
        if let wait, wait + 1 < words.count, let delay = number(words[wait + 1]) { curve = curve.delay(max(0, delay)) }
        return curve
    }

    static func number(_ text: String) -> Double? { Double(text).flatMap { $0.isFinite ? $0 : nil } }

    /// Non-empty identifier for `glass-union` with no leading/trailing whitespace or newlines.
    nonisolated static func glassUnionID(_ raw: String) -> String? {
        AccessibilityAndLayoutModifiers.namespaceID(raw)
    }

    /// "fade bottom" as a transition. With Reduce Motion, all of them fade.
    static func transition(_ text: String, reduced: Bool) -> AnyTransition {
        let words = text.split(separator: " ")
        if words == ["none"] { return .identity }
        if reduced { return .opacity }
        return words.reduce(AnyTransition.identity) { $0.combined(with: part(String($1))) }
    }

    private static func part(_ word: String) -> AnyTransition {
        switch word {
        case "fade": .opacity
        case "scale": .scale(scale: 0.8)
        case "blur": .modifier(active: Blurred(radius: 10), identity: Blurred(radius: 0))
        case "top": .move(edge: .top)
        case "bottom": .move(edge: .bottom)
        case "leading": .move(edge: .leading)
        case "trailing": .move(edge: .trailing)
        default: .identity
        }
    }

    /// Where an element is while it is not yet there, for `appear` and `scroll-effect`.
    struct Away: Equatable {
        var opacity = 1.0, scale = 1.0, blur = 0.0, x = 0.0, y = 0.0

        init(_ text: String, reduced: Bool) {
            let words = Set(text.split(separator: " ").map(String.init))
            if reduced {
                opacity = words.isEmpty || words == ["none"] ? 1 : 0
                return
            }
            if words.contains("fade") { opacity = 0 }
            if words.contains("scale") { scale = 0.8 }
            if words.contains("blur") { blur = 10 }
            if words.contains("top") { y = -40 }
            if words.contains("bottom") { y = 40 }
            if words.contains("leading") { x = -40 }
            if words.contains("trailing") { x = 40 }
        }
    }

    /// One phase, or one key frame.
    struct Frame: Equatable {
        var seconds = 0.0, scale = 1.0, opacity = 1.0, rotate = 0.0, x = 0.0, y = 0.0, blur = 0.0

        /// Over what came before, for a key frame. Nil when it cannot be read.
        init?(_ words: [String], over before: Frame = Frame()) {
            guard !words.isEmpty, words.count % 2 == 0 else { return nil }
            self = before
            for at in stride(from: 0, to: words.count, by: 2) {
                guard let amount = Motion.number(words[at + 1]) else { return nil }
                switch words[at] {
                case "scale": scale = amount
                case "opacity": opacity = min(max(amount, 0), 1)
                case "rotate": rotate = amount
                case "x": x = amount
                case "y": y = amount
                case "blur": blur = max(0, amount)
                default: return nil
                }
            }
        }

        init() {}
    }

    /// "scale 1; scale 1.1 opacity 0.8". Empty when any of it cannot be read.
    static func phases(_ text: String) -> [Frame] {
        let all = text.split(separator: ";").map { Frame($0.split(separator: " ").map(String.init)) }
        return all.count > 1 && !all.contains(nil) ? all.compactMap { $0 } : []
    }

    /// "0.1 scale 1.3; 0.2 scale 1". A frame keeps what it does not name.
    static func frames(_ text: String) -> [Frame] {
        var out: [Frame] = []
        for one in text.split(separator: ";") {
            let words = one.split(separator: " ").map(String.init)
            guard let seconds = words.first.flatMap(number), seconds >= 0, var frame = Frame(Array(words.dropFirst()), over: out.last ?? Frame()) else { return [] }
            frame.seconds = max(seconds, 0.01)
            out.append(frame)
        }
        return out
    }

    /// What a style is while `when` does not hold.
    static let rests = ["opacity": "1", "zoom": "1", "offset-x": "0", "offset-y": "0", "rotate": "0", "rotate-3d": "0", "blur": "0", "saturation": "1",
                        "contrast": "1", "brightness": "0", "grayscale": "0", "hue": "0", "padding": "0", "corner": "0"]

    /// What else it may swap, given an `else`. Another style would make and
    /// unmake the view each time.
    static let swapped: Set<String> = ["color", "background", "tint", "font", "weight", "width", "height", "border"]

    /// "liked true zoom 1.3 else 1": the style it comes to.
    static func when(_ text: String, local: (String) -> String) -> (name: String, value: String)? {
        let parts = text.split(separator: " ", maxSplits: 3).map(String.init)
        guard parts.count > 2 else { return nil }
        let rest = (parts.count > 3 ? parts[3] : "").components(separatedBy: " else ")
        let name = parts[2]
        guard rests[name] != nil || (swapped.contains(name) && rest.count > 1) else { return nil }
        if local(parts[0]) == parts[1] { return (name, rest[0]) }
        return (rest.count > 1 ? rest[1] : rests[name]).map { (name, $0) }
    }

    /// "open true", "tab !2", or "open" alone for "true".
    static func shown(_ text: String, local: (String) -> String) -> Bool {
        let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
        guard let name = parts.first else { return true }
        let wanted = parts.count > 1 ? parts[1] : "true"
        return wanted.hasPrefix("!") ? local(name) != String(wanted.dropFirst()) : local(name) == wanted
    }
}

private struct Blurred: ViewModifier {
    let radius: CGFloat
    func body(content: Content) -> some View { content.blur(radius: radius) }
}

/// What a screen's elements share: the space their geometry is matched in.
private struct MotionSpaceKey: EnvironmentKey { static let defaultValue: Namespace.ID? = nil }

/// What a stack's screens share: the space a zoom happens in, and the places
/// a row on show zooms into.
final class Zooms {
    private var shown: [Route: Int] = [:]
    func contains(_ route: Route) -> Bool { (shown[route] ?? 0) > 0 }
    func came(_ route: Route) { shown[route, default: 0] += 1 }
    func went(_ route: Route) { shown[route] = contains(route) && shown[route] != 1 ? shown[route]! - 1 : nil }
}

private struct ZoomSpaceKey: EnvironmentKey { static var defaultValue: (space: Namespace.ID, zooms: Zooms)? { nil } }

extension EnvironmentValues {
    var motionSpace: Namespace.ID? {
        get { self[MotionSpaceKey.self] }
        set { self[MotionSpaceKey.self] = newValue }
    }

    var zoomSpace: (space: Namespace.ID, zooms: Zooms)? {
        get { self[ZoomSpaceKey.self] }
        set { self[ZoomSpaceKey.self] = newValue }
    }
}

/// Around a screen.
struct MotionScreen: ViewModifier {
    @Namespace private var space
    func body(content: Content) -> some View { content.environment(\.motionSpace, space) }
}

/// Around a navigation stack.
struct ZoomStack: ViewModifier {
    @Namespace private var space
    @State private var zooms = Zooms()
    func body(content: Content) -> some View { content.environment(\.zoomSpace, (space, zooms)) }
}

/// On a place pushed over another: out of the row that leads to it, when that
/// row said so. Decided once, so that the place is not made anew while open.
struct ZoomArrival: ViewModifier {
    let route: Route
    @Environment(\.zoomSpace) private var zoom
    private final class Once { var zooms: Bool? }
    @State private var once = Once()

    private var zooms: Bool {
        if let zooms = once.zooms { return zooms }
        let found = zoom?.zooms.contains(route) ?? false
        once.zooms = found
        return found
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18, *), zooms, let zoom {
            content.navigationTransition(.zoom(sourceID: route, in: zoom.space))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// An element that names any of `Motion.names`.
struct Moving: ViewModifier {
    let list: [(name: String, value: String)]
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.motionSpace) private var space
    @Environment(\.zoomSpace) private var zoom

    private func local(_ name: String) -> String { host.local(name, on: route) }
    private func value(_ name: String) -> String? { list.last { $0.name == name }?.value }
    private var curve: Animation? { value("animate").map(Motion.curve) }

    private var trigger: String {
        guard let named = value("trigger") else { return node.kind == "local-text" ? LocalElementView.said(node, local(node.prop("name"))) : node.text + node.prop("value") }
        return named.hasPrefix("$") ? local(String(named.dropFirst())) : named
    }

    func body(content: Content) -> some View {
        let touches = list.filter { $0.name == "gesture" }.compactMap { Touch.read($0.value) }
        let tapped = touches.isEmpty ? AnyView(content) : AnyView(content.modifier(CountedTaps(touches: touches, route: route, host: host)))
        if value("shown").map({ Motion.shown($0, local: local) }) ?? true {
            appearing(gestures(touches, moved(tapped))).transition(transition)
        }
    }

    /// The styles Modifiers.swift draws, with each `when` as what it comes to.
    private var plain: [(name: String, value: String)] {
        list.compactMap { one in
            if one.name == "when" { return Motion.when(one.value, local: local) }
            return Motion.names.contains(one.name) ? nil : one
        }
    }

    private func moved(_ content: AnyView) -> AnyView {
        var view = AnyView(content.modifier(Modified(list: plain, act: { host.perform($0, args: node.args, on: route) }, node: node, route: route, host: host)))
        for (name, value) in list {
            switch name {
            case "content": view = AnyView(view.contentTransition(change(value)))
            case "matched": view = matched(view, value)
            case "opens": view = AnyView(opens(view))
            case "glass-id": view = AnyView(glass(view, value))
            case "glass-union": view = AnyView(glassUnion(view, value))
            case "accessibility-linked-group": view = AnyView(accessibilityLinkedGroup(view, value))
            case "accessibility-rotor-entry": view = AnyView(accessibilityRotorEntry(view, value))
            case "accessibility-rotor": view = AnyView(accessibilityRotor(view, value))
            case "touches": view = AnyView(view.allowsHitTesting(value != "false"))
            case "haptic": if let feedback = feedback(value) { view = AnyView(view.sensoryFeedback(feedback, trigger: trigger)) }
            case "phases": if !reduced { view = phases(view, Motion.phases(value)) }
            case "keyframes": if !reduced { view = frames(view, Motion.frames(value), loops: false) }
            case "keyframes-loop": if !reduced { view = frames(view, Motion.frames(value), loops: true) }
            case "symbol-change": if !reduced { view = AnyView(symbol(view, value)) }
            case "scroll-effect": if !reduced { view = scrolled(view, Motion.Away(value, reduced: false)) }
            case "parallax": if !reduced { view = parallax(view, Motion.number(value) ?? 0) }
            default: break
            }
        }
        return view
    }

    // MARK: Coming and going

    private var transition: AnyTransition {
        guard value("enter") != nil || value("leave") != nil else { return .opacity }
        var enters = Motion.transition(value("enter") ?? value("leave") ?? "", reduced: reduced)
        var leaves = Motion.transition(value("leave") ?? value("enter") ?? "", reduced: reduced)
        let wait = staggered
        // A container that does not animate, as none does with Reduce
        // Motion, leaves it to the element.
        let own: Animation? = reduced ? .easeInOut(duration: 0.2) : curve
        if wait > 0 || own != nil { enters = enters.animation((own ?? .default).delay(wait)) }
        if let own { leaves = leaves.animation(own) }
        return .asymmetric(insertion: enters, removal: leaves)
    }

    private var staggered: Double {
        let amounts = (value("stagger") ?? "").split(separator: " ").compactMap { Motion.number(String($0)) }
        guard let place = amounts.first, !reduced else { return 0 }
        return min(max(0, place * (amounts.count > 1 ? amounts[1] : 0.05)), 3)
    }

    private func appearing(_ view: AnyView) -> AnyView {
        guard let effects = value("appear") else { return view }
        return AnyView(view.modifier(Appears(away: Motion.Away(effects, reduced: reduced), curve: (curve ?? .spring).delay(staggered))))
    }

    private func gestures(_ touches: [Node], _ view: AnyView) -> AnyView {
        touches.isEmpty ? view : AnyView(view.modifier(Gestures(touches: touches, route: route, host: host, node: node)))
    }

    // MARK: Changing

    private func change(_ value: String) -> ContentTransition {
        switch value {
        case "fade": .opacity
        case "number": reduced ? .opacity : .numericText()
        case "number-down": reduced ? .opacity : .numericText(countsDown: true)
        case "interpolate": reduced ? .opacity : .interpolate
        default: .identity
        }
    }

    private func matched(_ view: AnyView, _ value: String) -> AnyView {
        let words = value.split(separator: " ")
        guard let space, let name = words.first, !reduced else { return view }
        return AnyView(view.matchedGeometryEffect(id: String(name), in: space, isSource: words.last != "follow"))
    }

    @ViewBuilder private func opens(_ view: AnyView) -> some View {
        let place = Route(node.prop("link"), node.params)
        #if os(iOS)
        if #available(iOS 18, *), let zoom, !node.prop("link").isEmpty {
            view.matchedTransitionSource(id: place, in: zoom.space).onAppear { zoom.zooms.came(place) }.onDisappear { zoom.zooms.went(place) }
        } else {
            view
        }
        #else
        view
        #endif
    }

    @ViewBuilder private func glass(_ view: AnyView, _ name: String) -> some View {
        if #available(iOS 26, macOS 26, *), let space { view.glassEffectID(name, in: space) } else { view }
    }

    @ViewBuilder private func glassUnion(_ view: AnyView, _ raw: String) -> some View {
        #if !os(visionOS)
        if #available(iOS 26, macOS 26, *), let space, let id = Motion.glassUnionID(raw) {
            view.glassEffectUnion(id: id, namespace: space)
        } else {
            view
        }
        #else
        view
        #endif
    }

    @ViewBuilder private func accessibilityLinkedGroup(_ view: AnyView, _ raw: String) -> some View {
        if let space, let id = AccessibilityAndLayoutModifiers.namespaceID(raw) {
            view.accessibilityLinkedGroup(id: id, in: space)
        } else {
            view
        }
    }

    @ViewBuilder private func accessibilityRotorEntry(_ view: AnyView, _ raw: String) -> some View {
        if let space, let id = AccessibilityAndLayoutModifiers.namespaceID(raw) {
            view.accessibilityRotorEntry(id: id, in: space)
        } else {
            view
        }
    }

    @ViewBuilder private func accessibilityRotor(_ view: AnyView, _ raw: String) -> some View {
        if let space, let spec = AccessibilityAndLayoutModifiers.accessibilityRotorSpec(raw) {
            view.accessibilityRotor(Text(spec.label)) {
                ForEach(spec.entries) { entry in
                    AccessibilityRotorEntry(Text(entry.label), id: entry.id, in: space)
                }
            }
        } else {
            view
        }
    }

    private func feedback(_ value: String) -> SensoryFeedback? {
        switch value {
        case "success": .success
        case "warning": .warning
        case "error": .error
        case "selection": .selection
        case "impact": .impact
        case "light": .impact(weight: .light)
        case "heavy": .impact(weight: .heavy)
        case "increase": .increase
        case "decrease": .decrease
        case "alignment": .alignment
        default: nil
        }
    }

    // MARK: Moving by itself

    private func phases(_ view: AnyView, _ phases: [Motion.Frame]) -> AnyView {
        guard !phases.isEmpty else { return view }
        let curve = curve ?? .easeInOut(duration: 0.8)
        return AnyView(view.phaseAnimator(Array(phases.indices)) { $0.modifier(Framed(frame: phases[$1])) } animation: { _ in curve })
    }

    private func frames(_ view: AnyView, _ frames: [Motion.Frame], loops: Bool) -> AnyView {
        guard !frames.isEmpty else { return view }
        if loops {
            return AnyView(view.keyframeAnimator(initialValue: Motion.Frame(), repeating: true) { $0.modifier(Framed(frame: $1)) } keyframes: { _ in Tracks(frames: frames) })
        }
        return AnyView(view.keyframeAnimator(initialValue: Motion.Frame(), trigger: trigger) { $0.modifier(Framed(frame: $1)) } keyframes: { _ in Tracks(frames: frames) })
    }

    @ViewBuilder private func symbol(_ view: AnyView, _ value: String) -> some View {
        switch value {
        case "pulse": view.symbolEffect(.pulse, value: trigger)
        case "variable": view.symbolEffect(.variableColor, value: trigger)
        case "bounce": view.symbolEffect(.bounce, value: trigger)
        case "wiggle": if #available(iOS 18, macOS 15, *) { view.symbolEffect(.wiggle, value: trigger) } else { view.symbolEffect(.bounce, value: trigger) }
        case "rotate": if #available(iOS 18, macOS 15, *) { view.symbolEffect(.rotate, value: trigger) } else { view.symbolEffect(.bounce, value: trigger) }
        case "breathe": if #available(iOS 18, macOS 15, *) { view.symbolEffect(.breathe, value: trigger) } else { view.symbolEffect(.bounce, value: trigger) }
        default: view
        }
    }

    // MARK: Scrolling

    private func scrolled(_ view: AnyView, _ away: Motion.Away) -> AnyView {
        AnyView(view.scrollTransition { content, phase in
            let there = phase.isIdentity
            return content
                .opacity(there ? 1 : away.opacity)
                .scaleEffect(there ? 1 : away.scale)
                .blur(radius: there ? 0 : away.blur)
                .offset(x: there ? 0 : away.x, y: there ? 0 : away.y)
        })
    }

    private func parallax(_ view: AnyView, _ points: Double) -> AnyView {
        AnyView(view.visualEffect { content, place in
            let room = place.bounds(of: .scrollView)?.height ?? 0
            return content.offset(y: room > 0 ? -points * place.frame(in: .scrollView).minY / room : 0)
        })
    }
}

private struct Framed: ViewModifier {
    let frame: Motion.Frame
    func body(content: Content) -> some View {
        content
            .scaleEffect(frame.scale)
            .rotationEffect(.degrees(frame.rotate))
            .offset(x: frame.x, y: frame.y)
            .opacity(frame.opacity)
            .blur(radius: frame.blur)
    }
}

private struct Tracks: Keyframes {
    let frames: [Motion.Frame]

    var body: some Keyframes<Motion.Frame> {
        KeyframeTrack(\.scale) { for frame in frames { CubicKeyframe(frame.scale, duration: frame.seconds) } }
        KeyframeTrack(\.rotate) { for frame in frames { CubicKeyframe(frame.rotate, duration: frame.seconds) } }
        KeyframeTrack(\.x) { for frame in frames { CubicKeyframe(frame.x, duration: frame.seconds) } }
        KeyframeTrack(\.y) { for frame in frames { CubicKeyframe(frame.y, duration: frame.seconds) } }
        KeyframeTrack(\.opacity) { for frame in frames { LinearKeyframe(frame.opacity, duration: frame.seconds) } }
        KeyframeTrack(\.blur) { for frame in frames { LinearKeyframe(frame.blur, duration: frame.seconds) } }
    }
}

private struct Appears: ViewModifier {
    let away: Motion.Away
    let curve: Animation
    @State private var here = false

    func body(content: Content) -> some View {
        content
            .opacity(here ? 1 : away.opacity)
            .scaleEffect(here ? 1 : away.scale)
            .blur(radius: here ? 0 : away.blur)
            .offset(x: here ? 0 : away.x, y: here ? 0 : away.y)
            .onAppear { if !here { withAnimation(curve) { here = true } } }
    }
}
