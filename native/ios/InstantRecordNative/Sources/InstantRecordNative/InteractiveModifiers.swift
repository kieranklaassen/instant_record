import Foundation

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
