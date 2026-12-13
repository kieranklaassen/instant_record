import Foundation
import SwiftUI

/// Visual transform and opacity values animated by `phase_animator` and `keyframe_animator`.
struct AnimatorVisualValues: Equatable, Sendable {
    var scale: Double = 1.0
    var opacity: Double = 1.0
    var offsetX: Double = 0.0
    var offsetY: Double = 0.0
    var rotation: Double = 0.0
    var blur: Double = 0.0

    nonisolated static let identity = AnimatorVisualValues()

    nonisolated static func preset(_ raw: String) -> AnimatorVisualValues? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "idle", "rest", "identity":
            return .identity
        case "pulse":
            return AnimatorVisualValues(scale: 1.08, opacity: 0.85)
        case "bounce":
            return AnimatorVisualValues(scale: 1.05, offsetY: -8)
        case "fade":
            return AnimatorVisualValues(opacity: 0.35)
        case "wiggle":
            return AnimatorVisualValues(rotation: 6)
        default:
            return nil
        }
    }

    nonisolated static func isPropertyKey(_ raw: String) -> Bool {
        switch raw.lowercased() {
        case "scale", "opacity", "offset-x", "offsetx", "x", "offset-y", "offsety", "y", "rotation", "rotate", "blur":
            return true
        default:
            return false
        }
    }

    nonisolated mutating func apply(key rawKey: String, value rawValue: String) -> Bool {
        guard let amount = Double(rawValue), amount.isFinite else { return false }
        switch rawKey.lowercased() {
        case "scale":
            scale = amount
        case "opacity":
            opacity = min(max(amount, 0), 1)
        case "offset-x", "offsetx", "x":
            offsetX = amount
        case "offset-y", "offsety", "y":
            offsetY = amount
        case "rotation", "rotate":
            rotation = amount
        case "blur":
            blur = max(0, amount)
        default:
            return false
        }
        return true
    }

    /// Parses a single phase or keyframe property list (`preset`, `key=value`, or `key value`
    /// separated by commas or whitespace) on top of `base`. Returns `nil` if any token is invalid.
    nonisolated static func parse(_ raw: String, over base: AnimatorVisualValues = .identity) -> AnimatorVisualValues? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var values = base
        let clauses = trimmed.split(separator: ",", omittingEmptySubsequences: false)
        var parsedAny = false

        for clause in clauses {
            let clean = clause.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return nil }
            let tokens = clean.split(whereSeparator: \.isWhitespace).map(String.init)
            guard !tokens.isEmpty else { return nil }

            var index = 0
            while index < tokens.count {
                let token = tokens[index]
                if let equals = token.firstIndex(of: "=") {
                    let key = String(token[..<equals])
                    let val = String(token[token.index(after: equals)...])
                    guard !key.isEmpty, !val.isEmpty, values.apply(key: key, value: val) else { return nil }
                    parsedAny = true
                    index += 1
                } else if index + 1 < tokens.count, isPropertyKey(token), !tokens[index + 1].contains("=") {
                    guard values.apply(key: token, value: tokens[index + 1]) else { return nil }
                    parsedAny = true
                    index += 2
                } else if let named = preset(token) {
                    values = named
                    parsedAny = true
                    index += 1
                } else {
                    return nil
                }
            }
        }

        return parsedAny ? values : nil
    }
}

/// Interpolation mode for a declarative `keyframe_animator` step.
enum KeyframeInterpolation: String, Equatable, Sendable {
    case linear
    case spring
    case cubic
    case move

    nonisolated static func parse(_ raw: String) -> KeyframeInterpolation? {
        KeyframeInterpolation(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}

/// One parsed step in a `keyframe_animator` sequence.
struct AnimatorKeyframeStep: Equatable, Sendable {
    let duration: Double
    let interpolation: KeyframeInterpolation?
    let values: AnimatorVisualValues
}

/// Parsers for `phase_animator` and `keyframe_animator` node props.
enum AnimatorSpec {
    /// Extracts a non-empty local variable name from `trigger` (accepting `"name"` or `"$name"`).
    nonisolated static func triggerLocalName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        let name = trimmed.hasPrefix("$") ? String(trimmed.dropFirst()) : trimmed
        return name.isEmpty ? nil : name
    }

    /// Parses semicolon-separated phase specs. A single non-idle preset (such as `"pulse"`)
    /// expands to `[.identity, preset]`. Any malformed phase returns `[]` so rendering never traps.
    nonisolated static func parsePhases(_ raw: String) -> [AnimatorVisualValues] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let segments = trimmed.split(separator: ";", omittingEmptySubsequences: false)
        var out: [AnimatorVisualValues] = []
        out.reserveCapacity(segments.count)

        for segment in segments {
            guard let frame = AnimatorVisualValues.parse(String(segment)) else { return [] }
            out.append(frame)
        }

        if out.count == 1 {
            guard segments.count == 1,
                  let preset = AnimatorVisualValues.preset(trimmed),
                  preset != .identity else {
                return []
            }
            return [.identity, preset]
        }

        return out.count >= 2 ? out : []
    }

    /// Parses an optional positive finite duration in seconds, clamped to at least `0.01`.
    nonisolated static func parseDuration(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let value = Double(trimmed), value.isFinite, value > 0 else { return nil }
        return max(0.01, value)
    }

    /// Resolves the SwiftUI `Animation` for `phase_animator` from `animation:` and `duration:`.
    nonisolated static func animation(named rawAnimation: String, duration rawDuration: String) -> Animation {
        let trimmed = rawAnimation.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitDuration = parseDuration(rawDuration)

        if trimmed.isEmpty {
            return .easeInOut(duration: explicitDuration ?? 0.8)
        }

        if let explicitDuration, !trimmed.contains(where: \.isWhitespace) {
            return Motion.curve("\(trimmed) \(explicitDuration)")
        }
        return Motion.curve(trimmed)
    }

    /// Parses semicolon-separated keyframe steps. Each step accepts an optional leading duration
    /// in seconds (or `duration=`/`seconds=`), an optional interpolation (`linear`, `spring`,
    /// `cubic`, `move`, or `mode=`/`curve=`), and one or more visual properties or presets.
    /// Returns `[]` if any step is malformed.
    nonisolated static func parseKeyframes(_ raw: String) -> [AnimatorKeyframeStep] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let segments = trimmed.split(separator: ";", omittingEmptySubsequences: false)
        var steps: [AnimatorKeyframeStep] = []
        steps.reserveCapacity(segments.count)
        var previous = AnimatorVisualValues.identity

        for segment in segments {
            let clean = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return [] }

            var duration: Double?
            var interpolation: KeyframeInterpolation?
            var values = previous
            var parsedVisual = false

            let clauses = clean.split(separator: ",", omittingEmptySubsequences: false)
            for (clauseIndex, clause) in clauses.enumerated() {
                let clauseTrimmed = clause.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clauseTrimmed.isEmpty else { return [] }
                let tokens = clauseTrimmed.split(whereSeparator: \.isWhitespace).map(String.init)
                guard !tokens.isEmpty else { return [] }

                var index = 0
                if clauseIndex == 0, index < tokens.count,
                   !tokens[index].contains("="),
                   let leadingSeconds = Double(tokens[index]),
                   leadingSeconds.isFinite, leadingSeconds >= 0 {
                    duration = leadingSeconds
                    index += 1
                }

                while index < tokens.count {
                    let token = tokens[index]
                    if let equals = token.firstIndex(of: "=") {
                        let key = String(token[..<equals]).lowercased()
                        let val = String(token[token.index(after: equals)...])
                        guard !key.isEmpty, !val.isEmpty else { return [] }
                        if key == "duration" || key == "seconds" || key == "at" {
                            guard let parsed = Double(val), parsed.isFinite, parsed >= 0 else { return [] }
                            duration = parsed
                        } else if key == "mode" || key == "interpolation" || key == "curve" {
                            guard let parsed = KeyframeInterpolation.parse(val) else { return [] }
                            interpolation = parsed
                        } else {
                            guard values.apply(key: key, value: val) else { return [] }
                            parsedVisual = true
                        }
                        index += 1
                    } else if let parsedMode = KeyframeInterpolation.parse(token) {
                        interpolation = parsedMode
                        index += 1
                    } else if index + 1 < tokens.count, AnimatorVisualValues.isPropertyKey(token), !tokens[index + 1].contains("=") {
                        guard values.apply(key: token, value: tokens[index + 1]) else { return [] }
                        parsedVisual = true
                        index += 2
                    } else if let named = AnimatorVisualValues.preset(token) {
                        values = named
                        parsedVisual = true
                        index += 1
                    } else {
                        return []
                    }
                }
            }

            guard parsedVisual else { return [] }

            let resolvedDuration: Double
            if interpolation == .move {
                resolvedDuration = 0
            } else {
                guard let specified = duration else { return [] }
                resolvedDuration = max(specified, 0.01)
            }

            steps.append(AnimatorKeyframeStep(duration: resolvedDuration, interpolation: interpolation, values: values))
            previous = values
        }

        return steps
    }
}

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
private struct ContainerChildrenView: View {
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

/// Separates visual content from `accessibility-content` slot nodes for
/// `accessibility_children` and `accessibility_representation`.
struct AccessibilitySlotSplit: Equatable, Sendable {
    let main: [Node]
    let slots: [Node]

    nonisolated var hasSlot: Bool { !slots.isEmpty }

    nonisolated static func split(_ node: Node) -> AccessibilitySlotSplit {
        var main: [Node] = []
        var slots: [Node] = []
        main.reserveCapacity(node.children.count)
        for child in node.children {
            if child.kind == "accessibility-content" {
                slots.append(child)
            } else {
                main.append(child)
            }
        }
        return AccessibilitySlotSplit(main: main, slots: slots)
    }
}

/// Renders an `accessibility-children` container with SwiftUI's `.accessibilityChildren`.
struct AccessibilityChildrenView: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost

    var body: some View {
        let split = AccessibilitySlotSplit.split(node)
        if split.hasSlot {
            ContainerChildrenView(nodes: split.main, route: route, host: host)
                .accessibilityChildren {
                    ForEach(Node.keyed(split.slots)) { NodeView(node: $0.node, route: route, host: host) }
                }
        } else {
            ContainerChildrenView(nodes: split.main, route: route, host: host)
        }
    }
}

/// Renders an `accessibility-representation` container with SwiftUI's `.accessibilityRepresentation`.
struct AccessibilityRepresentationView: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost

    var body: some View {
        let split = AccessibilitySlotSplit.split(node)
        if split.hasSlot {
            ContainerChildrenView(nodes: split.main, route: route, host: host)
                .accessibilityRepresentation {
                    ForEach(Node.keyed(split.slots)) { NodeView(node: $0.node, route: route, host: host) }
                }
        } else {
            ContainerChildrenView(nodes: split.main, route: route, host: host)
        }
    }
}

/// Key namespacing for persisted `.tabViewCustomization` storage on `tab_view`.
enum TabCustomizationSpec {
    nonisolated static let storagePrefix = "instant_record.tab_customization."
    nonisolated static let disabledSentinelKey = "instant_record.tab_customization_disabled"

    /// Returns a namespaced `UserDefaults` key for a non-empty single-token identifier,
    /// or `nil` if empty or containing whitespace or newlines.
    nonisolated static func storageKey(_ raw: String) -> String? {
        guard !raw.isEmpty,
              !FocusScopeAndClipboardModifiers.containsNewline(raw),
              raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw,
              !raw.contains(where: \.isWhitespace) else {
            return nil
        }
        return storagePrefix + raw
    }
}

/// Attaches `.tabViewCustomization` backed by `@AppStorage` on iOS 18+ / macOS 15+ while
/// preserving structural view identity when customization is toggled on or off.
struct TabViewCustomizationModifier: ViewModifier {
    let storageKey: String?
    let store: UserDefaults?
    private let observeBinding: (@MainActor (Any?) -> Void)?

    init(storageKey: String?, store: UserDefaults? = nil) {
        self.storageKey = storageKey
        self.store = store
        self.observeBinding = nil
    }

    #if os(iOS) || os(macOS) || os(visionOS)
    @available(iOS 18, macOS 15, visionOS 2, *)
    init(
        storageKey: String?,
        store: UserDefaults? = nil,
        observe: @escaping @MainActor (Binding<TabViewCustomization>?) -> Void
    ) {
        self.storageKey = storageKey
        self.store = store
        self.observeBinding = { raw in
            observe(raw as? Binding<TabViewCustomization>)
        }
    }
    #endif

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS) || os(visionOS)
        if #available(iOS 18, macOS 15, visionOS 2, *) {
            content.modifier(TabViewCustomizationStorageModifier(storageKey: storageKey, store: store, observeBinding: observeBinding))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if os(iOS) || os(macOS) || os(visionOS)
@available(iOS 18, macOS 15, visionOS 2, *)
private struct TabViewCustomizationStorageModifier: ViewModifier {
    let storageKey: String?
    let observeBinding: (@MainActor (Any?) -> Void)?
    @AppStorage private var customization: TabViewCustomization

    init(storageKey: String?, store: UserDefaults?, observeBinding: (@MainActor (Any?) -> Void)? = nil) {
        self.storageKey = storageKey
        self.observeBinding = observeBinding
        _customization = AppStorage(
            wrappedValue: TabViewCustomization(),
            storageKey ?? TabCustomizationSpec.disabledSentinelKey,
            store: store
        )
    }

    func body(content: Content) -> some View {
        let binding: Binding<TabViewCustomization>? = storageKey != nil ? $customization : nil
        let _ = observeBinding?(binding)
        return content.tabViewCustomization(binding)
    }
}
#endif
