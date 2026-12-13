import Foundation
import SwiftUI

/// Interactive and state-observing modifiers (`on-change`, `focused`,
/// `default-focus`, `drop-destination`, `on-continuous-hover`) dispatched from
/// `RareStyleStep`.
enum InteractiveModifiers {
    struct OnChangeSpec: Equatable, Sendable {
        let local: String
        let action: String

        nonisolated func values(old: String, new: String) -> [String: String] {
            var payload: [String: String] = ["value": new, "old": old]
            payload[local] = new
            return payload
        }
    }

    struct FocusSpec: Equatable, Sendable {
        let local: String
        /// When `nil`, syncs boolean `"true"` / `"false"`.
        /// When non-`nil`, focused iff `box.value == matchValue`, and losing focus
        /// clears the local to `""` only when it currently equals `matchValue`.
        let matchValue: String?

        nonisolated func isFocused(for storedValue: String) -> Bool {
            if let matchValue {
                return storedValue == matchValue
            }
            return storedValue == "true"
        }

        /// Returns the new local value to write when SwiftUI focus transitions to
        /// `focused`, or `nil` when no write is needed (avoiding redundant writes
        /// and preventing blur from clobbering another focused field's value).
        nonisolated func nextStoredValue(focused: Bool, currentStoredValue: String) -> String? {
            if let matchValue {
                if focused {
                    return currentStoredValue == matchValue ? nil : matchValue
                }
                return currentStoredValue == matchValue ? "" : nil
            }
            let desired = focused ? "true" : "false"
            return currentStoredValue == desired ? nil : desired
        }
    }

    enum DefaultFocusSpec: Equatable, Sendable {
        case enabled
        case disabled
        case local(FocusSpec)
    }

    /// Resolved focus configuration for a node's full style list.
    ///
    /// Coordinates `focused` and `default-focus` so each node attaches at most
    /// one `@FocusState` and one focus modifier, anchored at `anchorIndex` (the
    /// last valid `focused` or `default-focus` entry in `fullList`):
    /// - When multiple valid `focused` entries appear, the last valid one wins.
    /// - When multiple valid `default-focus` entries appear, the last valid one wins.
    /// - Invalid `focused` or `default-focus` values are ignored.
    /// - `isDefault` is `true` iff the winning `default-focus` is `.enabled` or `.local`.
    ///   An explicit `default-focus false` (`.disabled`) disables default focus even when
    ///   paired with `focused`.
    /// - `focusSpec` prefers the winning `focused` entry (so explicit `focused` owns
    ///   the `@FocusState` <-> `LocalState` binding even if `default-focus` names a
    ///   different local), falling back to `default-focus`'s `.local` spec when no valid
    ///   `focused` entry is present.
    /// - Returns `nil` when neither `focusSpec` nor `isDefault` is active (e.g. no valid
    ///   focus entries, or only `default-focus false`).
    struct FocusStylePlan: Equatable, Sendable {
        let focusSpec: FocusSpec?
        let isDefault: Bool
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> FocusStylePlan? {
            var explicitFocus: FocusSpec?
            var defaultFocus: DefaultFocusSpec?
            var lastValidIndex: Int?

            for (index, entry) in list.enumerated() {
                switch entry.name {
                case "focused":
                    if let parsed = InteractiveModifiers.focusSpec(entry.value) {
                        explicitFocus = parsed
                        lastValidIndex = index
                    }
                case "default-focus":
                    if let parsed = InteractiveModifiers.defaultFocusSpec(entry.value) {
                        defaultFocus = parsed
                        lastValidIndex = index
                    }
                default:
                    break
                }
            }

            guard let anchorIndex = lastValidIndex else { return nil }

            let isDefault: Bool
            let defaultLocalSpec: FocusSpec?
            switch defaultFocus {
            case .enabled:
                isDefault = true
                defaultLocalSpec = nil
            case .local(let spec):
                isDefault = true
                defaultLocalSpec = spec
            case .disabled, nil:
                isDefault = false
                defaultLocalSpec = nil
            }

            let resolvedSpec = explicitFocus ?? defaultLocalSpec
            guard resolvedSpec != nil || isDefault else { return nil }
            return FocusStylePlan(focusSpec: resolvedSpec, isDefault: isDefault, anchorIndex: anchorIndex)
        }
    }

    struct DropDestinationSpec: Equatable, Sendable {
        let action: String

        nonisolated func values(items: [String], location: CGPoint) -> [String: String]? {
            guard !items.isEmpty, location.x.isFinite, location.y.isFinite else { return nil }
            return [
                "text": items[0],
                "items": Self.encodeItems(items),
                "count": String(items.count),
                "x": Touch.written(Double(location.x)),
                "y": Touch.written(Double(location.y)),
            ]
        }

        nonisolated func handle(
            items: [String],
            location: CGPoint,
            perform: (String, [String: String]) -> Void
        ) -> Bool {
            guard let payload = values(items: items, location: location) else { return false }
            perform(action, payload)
            return true
        }

        private nonisolated static func encodeItems(_ items: [String]) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: items, options: [.withoutEscapingSlashes]),
                  let encoded = String(data: data, encoding: .utf8) else {
                return "[]"
            }
            return encoded
        }
    }

    struct ContinuousHoverSpec: Equatable, Sendable {
        let action: String

        nonisolated func values(phase: HoverPhase) -> [String: String]? {
            switch phase {
            case .active(let point):
                guard point.x.isFinite, point.y.isFinite else { return nil }
                return [
                    "phase": "active",
                    "x": Touch.written(Double(point.x)),
                    "y": Touch.written(Double(point.y)),
                ]
            case .ended:
                return ["phase": "ended"]
            }
        }

        nonisolated func handle(
            phase: HoverPhase,
            perform: (String, [String: String]) -> Void
        ) {
            guard let payload = values(phase: phase) else { return }
            perform(action, payload)
        }
    }

    /// Deduplicates and throttles continuous hover events so high-frequency pointer
    /// movement (60-120 Hz) cannot flood `AppHost`'s action thread:
    /// - Initial `.active` (entering hover) and `.ended` (leaving hover) always dispatch
    ///   immediately, even inside a throttle window.
    /// - Consecutive `.active` events whose formatted payload matches the last delivered
    ///   payload for the same action (including sub-0.01pt jitter) are suppressed.
    /// - Subsequent `.active` moves within `minInterval` of the last delivered `.active`
    ///   event are suppressed.
    /// - Repeated `.ended` events are suppressed; `.ended` resets deduplication and
    ///   throttle state so re-entering at the same coordinates dispatches immediately.
    /// - Non-finite coordinates are ignored without altering dispatcher state.
    struct HoverDispatcher: Sendable {
        static let defaultMinInterval: TimeInterval = 0.05

        private enum State: Sendable {
            case initial
            case active(action: String, payload: [String: String], sentAt: TimeInterval)
            case ended
        }

        let minInterval: TimeInterval
        private var state: State = .initial

        nonisolated init(minInterval: TimeInterval = Self.defaultMinInterval) {
            self.minInterval = minInterval.isFinite ? max(0, minInterval) : Self.defaultMinInterval
        }

        @discardableResult
        nonisolated mutating func handle(
            spec: ContinuousHoverSpec,
            phase: HoverPhase,
            now: TimeInterval = ProcessInfo.processInfo.systemUptime,
            perform: (String, [String: String]) -> Void
        ) -> Bool {
            guard let payload = spec.values(phase: phase) else { return false }

            switch phase {
            case .ended:
                if case .ended = state {
                    return false
                }
                state = .ended
                perform(spec.action, payload)
                return true

            case .active:
                if case .active(let lastAction, let lastPayload, let sentAt) = state,
                   lastAction == spec.action {
                    if payload == lastPayload {
                        return false
                    }
                    if minInterval > 0, now.isFinite, sentAt.isFinite, now >= sentAt,
                       (now - sentAt) + 1e-9 < minInterval {
                        return false
                    }
                }
                state = .active(action: spec.action, payload: payload, sentAt: now)
                perform(spec.action, payload)
                return true
            }
        }
    }

    nonisolated static func onChangeSpec(_ raw: String) -> OnChangeSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let local: String
        let action: String
        if trimmed.contains(";") {
            let parts = trimmed.split(separator: ";", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            local = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            action = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            let parts = trimmed.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { return nil }
            local = String(parts[0])
            action = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !local.isEmpty, !local.contains(where: \.isWhitespace), !action.isEmpty else { return nil }
        return OnChangeSpec(local: local, action: action)
    }

    nonisolated static func focusSpec(_ raw: String) -> FocusSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let eq = trimmed.firstIndex(of: "=") {
            let local = trimmed[..<eq].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !local.isEmpty, !local.contains(where: \.isWhitespace), !value.isEmpty else { return nil }
            return FocusSpec(local: local, matchValue: value)
        }
        guard !trimmed.contains(where: \.isWhitespace) else { return nil }
        return FocusSpec(local: trimmed, matchValue: nil)
    }

    nonisolated static func defaultFocusSpec(_ raw: String) -> DefaultFocusSpec? {
        if raw.isEmpty { return .enabled }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch trimmed {
        case "true": return .enabled
        case "false": return .disabled
        default:
            guard let spec = focusSpec(trimmed) else { return nil }
            return .local(spec)
        }
    }

    nonisolated static func dropDestinationSpec(_ raw: String) -> DropDestinationSpec? {
        Modified.actionName(raw).map(DropDestinationSpec.init)
    }

    nonisolated static func continuousHoverSpec(_ raw: String) -> ContinuousHoverSpec? {
        Modified.actionName(raw).map(ContinuousHoverSpec.init)
    }
}

@MainActor
struct OnChangeStep: ViewModifier {
    private struct Observation: Equatable {
        let route: Route
        let local: String
        let value: String
    }

    let spec: InteractiveModifiers.OnChangeSpec
    let route: Route
    let host: AppHost
    let args: [String: String]

    func body(content: Content) -> some View {
        let box = host.locals.of(route).box(spec.local)
        let observation = Observation(route: route, local: spec.local, value: box.value)
        content.onChange(of: observation, initial: false) { old, new in
            guard old.route == new.route, old.local == new.local, old.value != new.value else { return }
            host.perform(spec.action, args: args, values: spec.values(old: old.value, new: new.value), on: route)
        }
    }
}

@MainActor
struct FocusedSyncModifier: ViewModifier {
    let spec: InteractiveModifiers.FocusSpec
    let route: Route
    let host: AppHost
    let isDefault: Bool
    var isFocused: FocusState<Bool>.Binding

    func body(content: Content) -> some View {
        let box = host.locals.of(route).box(spec.local)
        let desired = spec.isFocused(for: box.value)
        content
            .focused(isFocused)
            .onAppear {
                let liveBox = host.locals.of(route).box(spec.local)
                let currentDesired = spec.isFocused(for: liveBox.value)
                if isDefault {
                    if currentDesired && !isFocused.wrappedValue {
                        isFocused.wrappedValue = true
                    } else if isFocused.wrappedValue,
                              let next = spec.nextStoredValue(focused: true, currentStoredValue: liveBox.value) {
                        host.write(next, to: spec.local, on: route, moving: false)
                    }
                } else if isFocused.wrappedValue != currentDesired {
                    isFocused.wrappedValue = currentDesired
                }
            }
            .onChange(of: desired) { _, next in
                if isFocused.wrappedValue != next {
                    isFocused.wrappedValue = next
                }
            }
            .onChange(of: isFocused.wrappedValue) { _, now in
                let liveBox = host.locals.of(route).box(spec.local)
                if let next = spec.nextStoredValue(focused: now, currentStoredValue: liveBox.value) {
                    host.write(next, to: spec.local, on: route, moving: false)
                }
            }
    }
}

@MainActor
struct FocusStep: ViewModifier {
    let plan: InteractiveModifiers.FocusStylePlan
    let route: Route
    let host: AppHost
    @FocusState private var isFocused: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if let spec = plan.focusSpec {
            if plan.isDefault {
                content
                    .modifier(FocusedSyncModifier(spec: spec, route: route, host: host, isDefault: true, isFocused: $isFocused))
                    .defaultFocus($isFocused, true)
            } else {
                content
                    .modifier(FocusedSyncModifier(spec: spec, route: route, host: host, isDefault: false, isFocused: $isFocused))
            }
        } else if plan.isDefault {
            content
                .focused($isFocused)
                .defaultFocus($isFocused, true)
        } else {
            content
        }
    }
}

@MainActor
struct DropDestinationStep: ViewModifier {
    let spec: InteractiveModifiers.DropDestinationSpec
    let perform: (String, [String: String]) -> Void

    func body(content: Content) -> some View {
        content.dropDestination(for: String.self) { items, location in
            spec.handle(items: items, location: location, perform: perform)
        }
    }
}

@MainActor
struct OnContinuousHoverStep: ViewModifier {
    private final class StateBox {
        var dispatcher = InteractiveModifiers.HoverDispatcher()
    }

    let spec: InteractiveModifiers.ContinuousHoverSpec
    let perform: (String, [String: String]) -> Void
    @State private var state = StateBox()

    func body(content: Content) -> some View {
        content.onContinuousHover(coordinateSpace: .local) { phase in
            state.dispatcher.handle(spec: spec, phase: phase, perform: perform)
        }
    }
}
