import SwiftUI

/// Applies `AnimatorVisualValues` to content.
private struct AnimatorVisualModifier: ViewModifier {
    let values: AnimatorVisualValues

    func body(content: Content) -> some View {
        content
            .scaleEffect(values.scale)
            .rotationEffect(.degrees(values.rotation))
            .offset(x: values.offsetX, y: values.offsetY)
            .opacity(values.opacity)
            .blur(radius: values.blur)
    }
}

/// Renders zero, one, or multiple child nodes without adding an unnecessary stack for a single child.
struct ContainerChildrenView: View {
    let nodes: [Node]
    let route: Route
    let host: AppHost

    var body: some View {
        if nodes.isEmpty {
            EmptyView()
        } else if nodes.count == 1 {
            NodeView(node: nodes[0], route: route, host: host)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Node.keyed(nodes)) { NodeView(node: $0.node, route: route, host: host) }
            }
        }
    }
}

/// Carries both phase index and visual values so `PhaseAnimator` never indexes into a changing array.
private struct IndexedAnimatorPhase: Equatable, Sendable {
    let index: Int
    let values: AnimatorVisualValues
}

/// Renders a `phase-animator` node using SwiftUI's `PhaseAnimator` view type.
struct PhaseAnimatorNodeView: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let phases = AnimatorSpec.parsePhases(node.prop("phases"))
        if reduced || phases.isEmpty {
            ContainerChildrenView(nodes: node.children, route: route, host: host)
        } else {
            let curve = AnimatorSpec.animation(named: node.prop("animation"), duration: node.prop("duration"))
            let indexed = phases.enumerated().map { IndexedAnimatorPhase(index: $0.offset, values: $0.element) }
            if let triggerLocal = AnimatorSpec.triggerLocalName(node.prop("trigger")) {
                PhaseAnimator(indexed, trigger: host.local(triggerLocal, on: route)) { phase in
                    ContainerChildrenView(nodes: node.children, route: route, host: host)
                        .modifier(AnimatorVisualModifier(values: phase.values))
                } animation: { _ in
                    curve
                }
            } else {
                PhaseAnimator(indexed) { phase in
                    ContainerChildrenView(nodes: node.children, route: route, host: host)
                        .modifier(AnimatorVisualModifier(values: phase.values))
                } animation: { _ in
                    curve
                }
            }
        }
    }
}

/// One typed track step supporting linear, spring, cubic, and move keyframes.
private struct AnimatorTrackStep: KeyframeTrackContent {
    let value: Double
    let duration: Double
    let interpolation: KeyframeInterpolation

    var body: some KeyframeTrackContent<Double> {
        switch interpolation {
        case .linear:
            LinearKeyframe(value, duration: duration)
        case .spring:
            SpringKeyframe(value, duration: duration)
        case .cubic:
            CubicKeyframe(value, duration: duration)
        case .move:
            MoveKeyframe(value)
        }
    }
}

/// Declarative keyframe tracks for `KeyframeAnimatorNodeView`.
private struct AnimatorKeyframeTracks: Keyframes {
    let steps: [AnimatorKeyframeStep]

    var body: some Keyframes<AnimatorVisualValues> {
        KeyframeTrack(\.scale) {
            for step in steps {
                AnimatorTrackStep(value: step.values.scale, duration: step.duration, interpolation: step.interpolation ?? .cubic)
            }
        }
        KeyframeTrack(\.opacity) {
            for step in steps {
                AnimatorTrackStep(value: step.values.opacity, duration: step.duration, interpolation: step.interpolation ?? .linear)
            }
        }
        KeyframeTrack(\.offsetX) {
            for step in steps {
                AnimatorTrackStep(value: step.values.offsetX, duration: step.duration, interpolation: step.interpolation ?? .cubic)
            }
        }
        KeyframeTrack(\.offsetY) {
            for step in steps {
                AnimatorTrackStep(value: step.values.offsetY, duration: step.duration, interpolation: step.interpolation ?? .cubic)
            }
        }
        KeyframeTrack(\.rotation) {
            for step in steps {
                AnimatorTrackStep(value: step.values.rotation, duration: step.duration, interpolation: step.interpolation ?? .cubic)
            }
        }
        KeyframeTrack(\.blur) {
            for step in steps {
                AnimatorTrackStep(value: step.values.blur, duration: step.duration, interpolation: step.interpolation ?? .linear)
            }
        }
    }
}

/// Renders a `keyframe-animator` node using SwiftUI's `KeyframeAnimator` view type.
struct KeyframeAnimatorNodeView: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var appeared = false

    var body: some View {
        let steps = AnimatorSpec.parseKeyframes(node.prop("keyframes"))
        if reduced || steps.isEmpty {
            ContainerChildrenView(nodes: node.children, route: route, host: host)
        } else if let triggerLocal = AnimatorSpec.triggerLocalName(node.prop("trigger")) {
            KeyframeAnimator(initialValue: AnimatorVisualValues.identity, trigger: host.local(triggerLocal, on: route)) { values in
                ContainerChildrenView(nodes: node.children, route: route, host: host)
                    .modifier(AnimatorVisualModifier(values: values))
            } keyframes: { _ in
                AnimatorKeyframeTracks(steps: steps)
            }
        } else if node.prop("repeating") == "true" {
            KeyframeAnimator(initialValue: AnimatorVisualValues.identity, repeating: true) { values in
                ContainerChildrenView(nodes: node.children, route: route, host: host)
                    .modifier(AnimatorVisualModifier(values: values))
            } keyframes: { _ in
                AnimatorKeyframeTracks(steps: steps)
            }
        } else {
            KeyframeAnimator(initialValue: AnimatorVisualValues.identity, trigger: appeared) { values in
                ContainerChildrenView(nodes: node.children, route: route, host: host)
                    .modifier(AnimatorVisualModifier(values: values))
            } keyframes: { _ in
                AnimatorKeyframeTracks(steps: steps)
            }
            .onAppear {
                appeared = true
            }
        }
    }
}
