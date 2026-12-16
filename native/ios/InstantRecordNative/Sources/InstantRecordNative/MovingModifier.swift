import SwiftUI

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
        // What waits for something that moves first has nothing to wait for with
        // Reduce Motion.
        let own: Animation = reduced ? .easeInOut(duration: 0.2) : (curve ?? .spring).delay(staggered)
        return AnyView(view.modifier(Appears(away: Motion.Away(effects, reduced: reduced), curve: own)))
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
