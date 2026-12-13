import Foundation
import QuartzCore
import SwiftUI

/// Assistive focus, search scope, clipboard (`cuttable`, `paste-destination`),
/// and 2D/3D projection (`projection`) modifiers dispatched from `RareStyleStep`.
enum FocusScopeAndClipboardModifiers {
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

    struct SearchScopeOption: Equatable, Hashable, Identifiable, Sendable {
        let value: String
        let label: String

        nonisolated var id: String { value }
    }

    struct SearchScopesSpec: Equatable, Sendable {
        let local: String
        let options: [SearchScopeOption]

        nonisolated var defaultSelection: String {
            options[0].value
        }

        /// Returns `storedValue` when it matches one of `options`, otherwise
        /// falls back to the first option's value.
        nonisolated func resolvedSelection(for storedValue: String) -> String {
            if options.contains(where: { $0.value == storedValue }) {
                return storedValue
            }
            return defaultSelection
        }

        /// Returns the new value to write to `LocalState` when SwiftUI's search
        /// scope selection changes to `selected`, or `nil` when `selected` is
        /// not a valid option or already matches the resolved value of
        /// `currentStoredValue` (avoiding redundant writes and mount clobbers).
        nonisolated func nextStoredValue(selected: String, currentStoredValue: String) -> String? {
            guard options.contains(where: { $0.value == selected }) else { return nil }
            if currentStoredValue == selected || resolvedSelection(for: currentStoredValue) == selected {
                return nil
            }
            return selected
        }
    }

    /// Resolves the winning `search-scopes` entry on a node so at most one
    /// `.searchScopes` modifier is attached per node.
    struct SearchScopesStylePlan: Equatable, Sendable {
        let spec: SearchScopesSpec
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> SearchScopesStylePlan? {
            var resolved: SearchScopesSpec?
            var anchorIndex: Int?
            for (index, entry) in list.enumerated() where entry.name == "search-scopes" {
                if let parsed = searchScopesSpec(entry.value) {
                    resolved = parsed
                    anchorIndex = index
                }
            }
            guard let spec = resolved, let anchorIndex else { return nil }
            return SearchScopesStylePlan(spec: spec, anchorIndex: anchorIndex)
        }
    }

    struct PasteDestinationSpec: Equatable, Sendable {
        let action: String

        nonisolated func values(items: [String]) -> [String: String]? {
            guard !items.isEmpty else { return nil }
            return [
                "text": items[0],
                "items": Self.encodeItems(items),
                "count": String(items.count),
            ]
        }

        @discardableResult
        nonisolated func handle(
            items: [String],
            perform: (String, [String: String]) -> Void
        ) -> Bool {
            guard let payload = values(items: items) else { return false }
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

    struct CuttableSpec: Equatable, Sendable {
        let text: String
        let action: String?

        nonisolated func handle(perform: (String, [String: String]) -> Void) -> [String] {
            if let action {
                perform(action, ["text": text])
            }
            return [text]
        }
    }

    // MARK: - Parsers

    private nonisolated static func containsNewline(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029: true
            default: false
            }
        }
    }

    /// Matches Ruby `Vocabulary.finite_number?` (`\A-?(\d+(\.\d*)?|\.\d+)(e[-+]?\d+)?\z`
    /// plus IEEE-754 double finiteness).
    private nonisolated static func strictFiniteNumber(_ token: Substring) -> CGFloat? {
        let bytes = Array(token.utf8)
        guard !bytes.isEmpty else { return nil }
        var i = 0
        if bytes[i] == 0x2D { // '-'
            i += 1
        }
        let digitStart = i
        while i < bytes.count, bytes[i] >= 0x30 && bytes[i] <= 0x39 {
            i += 1
        }
        let hasWholeDigits = i > digitStart
        var hasFractionDigits = false
        if i < bytes.count, bytes[i] == 0x2E { // '.'
            i += 1
            let fracStart = i
            while i < bytes.count, bytes[i] >= 0x30 && bytes[i] <= 0x39 {
                i += 1
            }
            hasFractionDigits = i > fracStart
        }
        guard hasWholeDigits || hasFractionDigits else { return nil }
        if i < bytes.count, bytes[i] == 0x65 { // lowercase 'e' only
            i += 1
            if i < bytes.count, bytes[i] == 0x2B || bytes[i] == 0x2D { // '+' or '-'
                i += 1
            }
            let expStart = i
            while i < bytes.count, bytes[i] >= 0x30 && bytes[i] <= 0x39 {
                i += 1
            }
            guard i > expStart else { return nil }
        }
        guard i == bytes.count, let value = Double(token), value.isFinite else { return nil }
        return CGFloat(value)
    }

    nonisolated static func searchScopesSpec(_ raw: String) -> SearchScopesSpec? {
        guard !raw.isEmpty,
              !containsNewline(raw),
              raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw else {
            return nil
        }
        let segments = raw.split(separator: ";", omittingEmptySubsequences: false)
        guard segments.count == 2 else { return nil }

        let local = segments[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !local.isEmpty, !local.contains(where: \.isWhitespace) else { return nil }

        let rawItems = segments[1].split(separator: ",", omittingEmptySubsequences: false)
        guard !rawItems.isEmpty else { return nil }

        var options: [SearchScopeOption] = []
        var seenValues: Set<String> = []
        options.reserveCapacity(rawItems.count)

        for item in rawItems {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }

            let value: String
            let label: String
            if let eq = trimmed.firstIndex(of: "=") {
                value = trimmed[..<eq].trimmingCharacters(in: .whitespacesAndNewlines)
                label = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty, !label.isEmpty else { return nil }
            } else {
                value = trimmed
                label = trimmed
            }
            guard seenValues.insert(value).inserted else { return nil }
            options.append(SearchScopeOption(value: value, label: label))
        }

        return SearchScopesSpec(local: local, options: options)
    }

    nonisolated static func pasteDestinationSpec(_ raw: String) -> PasteDestinationSpec? {
        Modified.actionName(raw).map(PasteDestinationSpec.init)
    }

    nonisolated static func cuttableSpec(_ raw: String) -> CuttableSpec? {
        guard !raw.isEmpty,
              !containsNewline(raw),
              raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw else {
            return nil
        }
        let segments = raw.split(separator: ";", omittingEmptySubsequences: false)
        guard segments.count <= 2 else { return nil }
        if segments.count == 1 {
            return CuttableSpec(text: raw, action: nil)
        }
        let text = segments[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let action = segments[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !action.isEmpty else { return nil }
        return CuttableSpec(text: text, action: action)
    }

    nonisolated static func projectionTransform(_ raw: String) -> ProjectionTransform? {
        guard !raw.isEmpty,
              !containsNewline(raw),
              raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw else {
            return nil
        }
        let parts = raw.split(omittingEmptySubsequences: true) { $0 == " " || $0 == "\t" }
        guard parts.count == 6 || parts.count == 16 else { return nil }

        var values: [CGFloat] = []
        values.reserveCapacity(parts.count)
        for part in parts {
            guard let n = strictFiniteNumber(part) else { return nil }
            values.append(n)
        }

        if values.count == 6 {
            return ProjectionTransform(CGAffineTransform(
                a: values[0], b: values[1],
                c: values[2], d: values[3],
                tx: values[4], ty: values[5]
            ))
        }
        return ProjectionTransform(CATransform3D(
            m11: values[0], m12: values[1], m13: values[2], m14: values[3],
            m21: values[4], m22: values[5], m23: values[6], m24: values[7],
            m31: values[8], m32: values[9], m33: values[10], m34: values[11],
            m41: values[12], m42: values[13], m43: values[14], m44: values[15]
        ))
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

@MainActor
struct SearchScopesStep: ViewModifier {
    private struct Observation: Equatable {
        let route: Route
        let local: String
        let desired: String
    }

    let spec: FocusScopeAndClipboardModifiers.SearchScopesSpec
    let route: Route
    let host: AppHost
    @State private var selected: String

    init(spec: FocusScopeAndClipboardModifiers.SearchScopesSpec, route: Route, host: AppHost) {
        self.spec = spec
        self.route = route
        self.host = host
        let initialStored = host.locals.of(route).box(spec.local).value
        self._selected = State(initialValue: spec.resolvedSelection(for: initialStored))
    }

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS) || os(tvOS)
        let box = host.locals.of(route).box(spec.local)
        let observation = Observation(route: route, local: spec.local, desired: spec.resolvedSelection(for: box.value))
        content
            .searchScopes($selected) {
                ForEach(spec.options) { option in
                    Text(option.label).tag(option.value)
                }
            }
            .onChange(of: observation, initial: true) { _, next in
                if selected != next.desired {
                    selected = next.desired
                }
            }
            .onChange(of: selected) { _, now in
                let liveBox = host.locals.of(route).box(spec.local)
                if let next = spec.nextStoredValue(selected: now, currentStoredValue: liveBox.value) {
                    host.write(next, to: spec.local, on: route, moving: false)
                }
            }
        #else
        content
        #endif
    }
}

@MainActor
struct PasteDestinationStep: ViewModifier {
    let spec: FocusScopeAndClipboardModifiers.PasteDestinationSpec
    let perform: (String, [String: String]) -> Void

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS)
        if #available(iOS 27, macOS 13, *) {
            content.pasteDestination(for: String.self) { items in
                spec.handle(items: items, perform: perform)
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

@MainActor
struct CuttableStep: ViewModifier {
    let spec: FocusScopeAndClipboardModifiers.CuttableSpec
    let perform: (String, [String: String]) -> Void

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS)
        if #available(iOS 27, macOS 13, *) {
            content.cuttable(for: String.self) {
                spec.handle(perform: perform)
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}
