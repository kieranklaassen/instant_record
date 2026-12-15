import SwiftUI

/// Assistive focus style plan and SwiftUI modifier steps
/// (`accessibility-focused`, `accessibility-default-focus`) dispatched from
/// `RareStyleStep`.
extension FocusScopeAndClipboardModifiers {
    /// Resolved assistive focus configuration for a node's full style list.
    ///
    /// Coordinates `accessibility-focused` and `accessibility-default-focus` so
    /// each node attaches at most one `@AccessibilityFocusState` and one focus
    /// modifier, anchored at `anchorIndex` (the last valid entry in `fullList`):
    /// - When multiple valid `accessibility-focused` entries appear, the last valid one wins.
    /// - When multiple valid `accessibility-default-focus` entries appear, the last valid one wins.
    /// - Invalid entries are ignored and do not claim `anchorIndex`.
    /// - `isDefault` is `true` iff the winning `accessibility-default-focus` is `.enabled` or `.local`.
    /// - `focusSpec` prefers the winning `accessibility-focused` entry, falling back to
    ///   `accessibility-default-focus`'s `.local` spec when no valid `accessibility-focused` entry is present.
    /// - Returns `nil` when neither `focusSpec` nor `isDefault` is active.
    struct AccessibilityFocusStylePlan: Equatable, Sendable {
        let focusSpec: InteractiveModifiers.FocusSpec?
        let isDefault: Bool
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> AccessibilityFocusStylePlan? {
            var explicitFocus: InteractiveModifiers.FocusSpec?
            var defaultFocus: InteractiveModifiers.DefaultFocusSpec?
            var lastValidIndex: Int?

            for (index, entry) in list.enumerated() {
                switch entry.name {
                case "accessibility-focused":
                    if let parsed = InteractiveModifiers.focusSpec(entry.value) {
                        explicitFocus = parsed
                        lastValidIndex = index
                    }
                case "accessibility-default-focus":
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
            let defaultLocalSpec: InteractiveModifiers.FocusSpec?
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
            return AccessibilityFocusStylePlan(focusSpec: resolvedSpec, isDefault: isDefault, anchorIndex: anchorIndex)
        }
    }
}

@MainActor
struct AccessibilityFocusedSyncModifier: ViewModifier {
    private struct Observation: Equatable {
        let route: Route
        let local: String
        let desired: Bool
    }

    let spec: InteractiveModifiers.FocusSpec
    let route: Route
    let host: AppHost
    let isDefault: Bool
    var isFocused: AccessibilityFocusState<Bool>.Binding

    func body(content: Content) -> some View {
        let box = host.locals.of(route).box(spec.local)
        let observation = Observation(route: route, local: spec.local, desired: spec.isFocused(for: box.value))
        content
            .accessibilityFocused(isFocused)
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
            .onChange(of: observation) { _, next in
                if isFocused.wrappedValue != next.desired {
                    isFocused.wrappedValue = next.desired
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
struct AccessibilityFocusStep: ViewModifier {
    let plan: FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan
    let route: Route
    let host: AppHost
    @AccessibilityFocusState private var isFocused: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if let spec = plan.focusSpec {
            if plan.isDefault {
                if #available(iOS 26, macOS 26, *) {
                    content
                        .modifier(AccessibilityFocusedSyncModifier(spec: spec, route: route, host: host, isDefault: true, isFocused: $isFocused))
                        .accessibilityDefaultFocus($isFocused, true)
                } else {
                    content
                        .modifier(AccessibilityFocusedSyncModifier(spec: spec, route: route, host: host, isDefault: false, isFocused: $isFocused))
                }
            } else {
                content
                    .modifier(AccessibilityFocusedSyncModifier(spec: spec, route: route, host: host, isDefault: false, isFocused: $isFocused))
            }
        } else if plan.isDefault {
            if #available(iOS 26, macOS 26, *) {
                content
                    .accessibilityFocused($isFocused)
                    .accessibilityDefaultFocus($isFocused, true)
            } else {
                content
            }
        } else {
            content
        }
    }
}
