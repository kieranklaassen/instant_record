import Foundation
import SwiftUI

/// Search scope option, spec, style plan, parser, and `SearchScopesStep`
/// (`search-scopes`) dispatched from `RareStyleStep`.
extension FocusScopeAndClipboardModifiers {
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

    nonisolated static func searchScopesSpec(_ raw: String) -> SearchScopesSpec? {
        guard isTrimmedSingleLine(raw) else {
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
