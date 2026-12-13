import Foundation
import SwiftUI

/// Scroll observation, geometry reporting, find-navigator, search-focus, and
/// coordinate-space modifiers (`on-scroll-visibility`,
/// `on-scroll-target-visibility`, `on-scroll-phase`, `on-scroll-geometry`,
/// `on-geometry`, `find-navigator`, `search-focused`, `coordinate-space`)
/// dispatched from `RareStyleStep`.
enum ScrollAndSearchModifiers {
    struct ScrollVisibilitySpec: Equatable, Sendable {
        let threshold: Double
        let action: String

        nonisolated func values(visible: Bool) -> [String: String] {
            ["visible": visible ? "true" : "false"]
        }
    }

    /// Deduplicates consecutive identical visibility reports for the same
    /// action while allowing immediate delivery when visibility or action
    /// changes.
    struct ScrollVisibilityDispatcher: Sendable {
        private var last: (action: String, visible: Bool)?

        nonisolated init() {}

        @discardableResult
        nonisolated mutating func handle(
            spec: ScrollVisibilitySpec,
            visible: Bool,
            perform: (String, [String: String]) -> Void
        ) -> Bool {
            if let last, last.action == spec.action, last.visible == visible {
                return false
            }
            last = (spec.action, visible)
            perform(spec.action, spec.values(visible: visible))
            return true
        }
    }

    /// Deduplicates consecutive identical visible target ID snapshots for the
    /// same action and encodes IDs as a JSON string array.
    struct ScrollTargetVisibilityDispatcher: Sendable {
        private var last: (action: String, ids: [String])?

        nonisolated init() {}

        nonisolated static func encodeIDs(_ ids: [String]) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: ids, options: [.withoutEscapingSlashes]),
                  let encoded = String(data: data, encoding: .utf8) else {
                return "[]"
            }
            return encoded
        }

        nonisolated static func values(ids: [String]) -> [String: String] {
            [
                "ids": encodeIDs(ids),
                "count": String(ids.count),
            ]
        }

        @discardableResult
        nonisolated mutating func handle(
            spec: ScrollVisibilitySpec,
            ids: [String],
            perform: (String, [String: String]) -> Void
        ) -> Bool {
            if let last, last.action == spec.action, last.ids == ids {
                return false
            }
            last = (spec.action, ids)
            perform(spec.action, Self.values(ids: ids))
            return true
        }
    }

    /// Whole-point quantized scroll geometry, finite- and range-guarded so
    /// sub-pixel scroll jitter cannot flood the engine thread or trap on
    /// integer conversion.
    struct QuantizedScrollGeometry: Equatable, Sendable {
        static let maxMagnitude: Double = 1_000_000

        let x: Int
        let y: Int
        let width: Int
        let height: Int
        let contentWidth: Int
        let contentHeight: Int

        nonisolated init(x: Int, y: Int, width: Int, height: Int, contentWidth: Int, contentHeight: Int) {
            self.x = x
            self.y = y
            self.width = max(0, width)
            self.height = max(0, height)
            self.contentWidth = max(0, contentWidth)
            self.contentHeight = max(0, contentHeight)
        }

        nonisolated init?(contentOffset: CGPoint, visibleSize: CGSize, contentSize: CGSize) {
            guard let ox = Self.quantizeSigned(contentOffset.x),
                  let oy = Self.quantizeSigned(contentOffset.y),
                  let vw = Self.quantizeNonNegative(visibleSize.width),
                  let vh = Self.quantizeNonNegative(visibleSize.height),
                  let cw = Self.quantizeNonNegative(contentSize.width),
                  let ch = Self.quantizeNonNegative(contentSize.height) else {
                return nil
            }
            self.x = ox
            self.y = oy
            self.width = vw
            self.height = vh
            self.contentWidth = cw
            self.contentHeight = ch
        }

        @available(iOS 18, macOS 15, *)
        nonisolated init?(_ geometry: ScrollGeometry) {
            self.init(
                contentOffset: geometry.contentOffset,
                visibleSize: CGSize(width: geometry.visibleRect.width, height: geometry.visibleRect.height),
                contentSize: geometry.contentSize
            )
        }

        private nonisolated static func quantizeSigned(_ value: CGFloat) -> Int? {
            let d = Double(value)
            guard d.isFinite else { return nil }
            let rounded = d.rounded()
            guard rounded >= -Self.maxMagnitude, rounded <= Self.maxMagnitude else { return nil }
            return Int(rounded)
        }

        private nonisolated static func quantizeNonNegative(_ value: CGFloat) -> Int? {
            let d = Double(value)
            guard d.isFinite, d >= 0 else { return nil }
            let rounded = d.rounded()
            guard rounded <= Self.maxMagnitude else { return nil }
            return Int(rounded)
        }
    }

    struct ScrollGeometrySpec: Equatable, Sendable {
        let action: String

        nonisolated func values(geometry: QuantizedScrollGeometry) -> [String: String] {
            [
                "x": String(geometry.x),
                "y": String(geometry.y),
                "width": String(geometry.width),
                "height": String(geometry.height),
                "content_width": String(geometry.contentWidth),
                "content_height": String(geometry.contentHeight),
            ]
        }
    }

    /// Deduplicates identical quantized scroll geometries per action and
    /// ignores non-finite or out-of-range snapshots without clearing state.
    struct ScrollGeometryDispatcher: Sendable {
        private var last: (action: String, geometry: QuantizedScrollGeometry)?

        nonisolated init() {}

        @discardableResult
        nonisolated mutating func handle(
            spec: ScrollGeometrySpec,
            geometry: QuantizedScrollGeometry?,
            perform: (String, [String: String]) -> Void
        ) -> Bool {
            guard let geometry else { return false }
            if let last, last.action == spec.action, last.geometry == geometry {
                return false
            }
            last = (spec.action, geometry)
            perform(spec.action, spec.values(geometry: geometry))
            return true
        }
    }

    enum ScrollPhaseValue: String, Equatable, Sendable {
        case idle
        case tracking
        case interacting
        case decelerating
        case animating

        @available(iOS 18, macOS 15, *)
        nonisolated init(_ phase: ScrollPhase) {
            switch phase {
            case .idle: self = .idle
            case .tracking: self = .tracking
            case .interacting: self = .interacting
            case .decelerating: self = .decelerating
            case .animating: self = .animating
            }
        }
    }

    enum ScrollPhaseSpec: Equatable, Sendable {
        case action(String)
        case local(String)

        nonisolated func dispatch(
            old: ScrollPhaseValue,
            new: ScrollPhaseValue,
            perform: (String, [String: String]) -> Void
        ) {
            switch self {
            case .action(let action):
                perform(action, ["old": old.rawValue, "phase": new.rawValue])
            case .local(let local):
                perform("local:set \(local) \(new.rawValue)", [:])
            }
        }
    }

    /// Suppresses no-op transitions (`old == new`) and consecutive duplicate
    /// phase reports for the same spec so scrolling never floods `AppHost`.
    struct ScrollPhaseDispatcher: Sendable {
        private var last: (spec: ScrollPhaseSpec, phase: ScrollPhaseValue)?

        nonisolated init() {}

        @discardableResult
        nonisolated mutating func handle(
            spec: ScrollPhaseSpec,
            old: ScrollPhaseValue,
            new: ScrollPhaseValue,
            perform: (String, [String: String]) -> Void
        ) -> Bool {
            guard old != new else { return false }
            if let last, last.spec == spec, last.phase == new {
                return false
            }
            last = (spec, new)
            spec.dispatch(old: old, new: new, perform: perform)
            return true
        }
    }

    /// Whole-point quantized view size, finite- and range-guarded so sub-pixel
    /// rounding jitter cannot cause layout feedback loops or integer traps.
    struct QuantizedSize: Equatable, Sendable {
        static let maxDimension: Double = 1_000_000

        let width: Int
        let height: Int

        nonisolated init(width: Int, height: Int) {
            self.width = max(0, width)
            self.height = max(0, height)
        }

        nonisolated init?(cgSize: CGSize) {
            let w = Double(cgSize.width)
            let h = Double(cgSize.height)
            guard w.isFinite, h.isFinite, w >= 0, h >= 0 else { return nil }
            let rw = w.rounded()
            let rh = h.rounded()
            guard rw <= Self.maxDimension, rh <= Self.maxDimension else { return nil }
            self.width = Int(rw)
            self.height = Int(rh)
        }
    }

    struct GeometrySpec: Equatable, Sendable {
        let action: String

        nonisolated func values(size: QuantizedSize, old: QuantizedSize?) -> [String: String] {
            var payload: [String: String] = [
                "width": String(size.width),
                "height": String(size.height),
            ]
            if let old {
                payload["old_width"] = String(old.width)
                payload["old_height"] = String(old.height)
            }
            return payload
        }
    }

    /// Deduplicates identical quantized sizes per action and tracks the prior
    /// reported size for `old_width` / `old_height`.
    struct GeometryDispatcher: Sendable {
        private var last: (action: String, size: QuantizedSize)?

        nonisolated init() {}

        @discardableResult
        nonisolated mutating func handle(
            spec: GeometrySpec,
            size: QuantizedSize?,
            perform: (String, [String: String]) -> Void
        ) -> Bool {
            guard let size else { return false }
            let previous: QuantizedSize?
            if let last, last.action == spec.action {
                if last.size == size {
                    return false
                }
                previous = last.size
            } else {
                previous = nil
            }
            last = (spec.action, size)
            perform(spec.action, spec.values(size: size, old: previous))
            return true
        }
    }

    struct FindNavigatorSpec: Equatable, Sendable {
        let local: String

        nonisolated func isPresented(for storedValue: String) -> Bool {
            storedValue == "true"
        }

        nonisolated func nextStoredValue(presented: Bool, currentStoredValue: String) -> String? {
            let desired = presented ? "true" : "false"
            return currentStoredValue == desired ? nil : desired
        }
    }

    /// Resolves the winning `find-navigator` entry on a node so at most one
    /// `.findNavigator(isPresented:)` modifier is attached per node.
    struct FindNavigatorStylePlan: Equatable, Sendable {
        let spec: FindNavigatorSpec
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> FindNavigatorStylePlan? {
            var resolved: FindNavigatorSpec?
            var anchorIndex: Int?
            for (index, entry) in list.enumerated() where entry.name == "find-navigator" {
                if let parsed = findNavigatorSpec(entry.value) {
                    resolved = parsed
                    anchorIndex = index
                }
            }
            guard let spec = resolved, let anchorIndex else { return nil }
            return FindNavigatorStylePlan(spec: spec, anchorIndex: anchorIndex)
        }
    }

    /// Resolves the winning `search-focused` entry on a node so at most one
    /// `@FocusState` + `.searchFocused` modifier is attached per node.
    struct SearchFocusStylePlan: Equatable, Sendable {
        let focusSpec: InteractiveModifiers.FocusSpec
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> SearchFocusStylePlan? {
            var resolved: InteractiveModifiers.FocusSpec?
            var anchorIndex: Int?
            for (index, entry) in list.enumerated() where entry.name == "search-focused" {
                if let parsed = InteractiveModifiers.focusSpec(entry.value) {
                    resolved = parsed
                    anchorIndex = index
                }
            }
            guard let focusSpec = resolved, let anchorIndex else { return nil }
            return SearchFocusStylePlan(focusSpec: focusSpec, anchorIndex: anchorIndex)
        }
    }

    // MARK: - Parsers

    private nonisolated static func asciiLowercased(_ slice: Substring) -> String {
        String(decoding: slice.utf8.map { ($0 >= 0x41 && $0 <= 0x5A) ? ($0 + 32) : $0 }, as: UTF8.self)
    }

    /// Matches Ruby's `Vocabulary.scroll_visibility?` numeric-like token rule:
    /// an optional leading `+`/`-` followed by an ASCII digit or `.`, or a
    /// non-finite float spelling (`nan`, `snan`, `nan(...)`, `snan(...)`,
    /// `inf`, `infinity`, ASCII case-insensitive).
    private nonisolated static func looksNumericToken(_ token: String) -> Bool {
        var slice = token[...]
        if let first = slice.first, first == "+" || first == "-" {
            slice = slice.dropFirst()
        }
        guard let firstByte = slice.utf8.first else { return false }
        if (firstByte >= 0x30 && firstByte <= 0x39) || firstByte == 0x2E {
            return true
        }
        let lowered = asciiLowercased(slice)
        if lowered == "nan" || lowered == "snan" || lowered == "inf" || lowered == "infinity" {
            return true
        }
        if lowered.hasSuffix(")") {
            let inner: Substring?
            if lowered.hasPrefix("nan(") {
                inner = lowered.dropFirst(4).dropLast()
            } else if lowered.hasPrefix("snan(") {
                inner = lowered.dropFirst(5).dropLast()
            } else {
                inner = nil
            }
            if let inner, !inner.contains(")") {
                return true
            }
        }
        return false
    }

    private nonisolated static func parseThreshold(_ token: String) -> Double? {
        guard !token.hasPrefix("+"), !token.contains("x"), !token.contains("X"), !token.contains("E") else {
            return nil
        }
        guard let value = Double(token), value.isFinite, value >= 0.0, value <= 1.0 else { return nil }
        return value == 0 ? 0.0 : value
    }

    nonisolated static func scrollVisibilitySpec(_ raw: String) -> ScrollVisibilitySpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
        guard let firstSlice = parts.first else { return nil }
        let first = String(firstSlice)
        if looksNumericToken(first) {
            guard parts.count == 2, let threshold = parseThreshold(first) else { return nil }
            let action = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !action.isEmpty else { return nil }
            return ScrollVisibilitySpec(threshold: threshold, action: action)
        }
        return ScrollVisibilitySpec(threshold: 0.5, action: trimmed)
    }

    nonisolated static func scrollPhaseSpec(_ raw: String) -> ScrollPhaseSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("$") {
            let local = String(trimmed.dropFirst())
            guard !local.isEmpty, !local.contains(where: \.isWhitespace), !local.contains(";") else { return nil }
            return .local(local)
        }
        return .action(trimmed)
    }

    nonisolated static func geometrySpec(_ raw: String) -> GeometrySpec? {
        Modified.actionName(raw).map(GeometrySpec.init)
    }

    nonisolated static func scrollGeometrySpec(_ raw: String) -> ScrollGeometrySpec? {
        Modified.actionName(raw).map(ScrollGeometrySpec.init)
    }

    nonisolated static func findNavigatorSpec(_ raw: String) -> FindNavigatorSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        return FindNavigatorSpec(local: trimmed)
    }

    nonisolated static func coordinateSpaceName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

@MainActor
struct OnScrollVisibilityStep: ViewModifier {
    private final class StateBox {
        var dispatcher = ScrollAndSearchModifiers.ScrollVisibilityDispatcher()
    }

    let spec: ScrollAndSearchModifiers.ScrollVisibilitySpec
    let perform: (String, [String: String]) -> Void
    @State private var state = StateBox()

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.onScrollVisibilityChange(threshold: spec.threshold) { visible in
                state.dispatcher.handle(spec: spec, visible: visible, perform: perform)
            }
        } else {
            content
        }
    }
}

@MainActor
struct OnScrollTargetVisibilityStep: ViewModifier {
    private final class StateBox {
        var dispatcher = ScrollAndSearchModifiers.ScrollTargetVisibilityDispatcher()
    }

    let spec: ScrollAndSearchModifiers.ScrollVisibilitySpec
    let perform: (String, [String: String]) -> Void
    @State private var state = StateBox()

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.onScrollTargetVisibilityChange(idType: String.self, threshold: spec.threshold) { ids in
                state.dispatcher.handle(spec: spec, ids: ids, perform: perform)
            }
        } else {
            content
        }
    }
}

@MainActor
struct OnScrollGeometryStep: ViewModifier {
    private final class StateBox {
        var dispatcher = ScrollAndSearchModifiers.ScrollGeometryDispatcher()
    }

    let spec: ScrollAndSearchModifiers.ScrollGeometrySpec
    let perform: (String, [String: String]) -> Void
    @State private var state = StateBox()

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.onScrollGeometryChange(
                for: ScrollAndSearchModifiers.QuantizedScrollGeometry?.self,
                of: { geometry in ScrollAndSearchModifiers.QuantizedScrollGeometry(geometry) }
            ) { _, newGeometry in
                state.dispatcher.handle(spec: spec, geometry: newGeometry, perform: perform)
            }
        } else {
            content
        }
    }
}

@MainActor
struct OnScrollPhaseStep: ViewModifier {
    private final class StateBox {
        var dispatcher = ScrollAndSearchModifiers.ScrollPhaseDispatcher()
    }

    let spec: ScrollAndSearchModifiers.ScrollPhaseSpec
    let perform: (String, [String: String]) -> Void
    @State private var state = StateBox()

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.onScrollPhaseChange { oldPhase, newPhase in
                state.dispatcher.handle(
                    spec: spec,
                    old: ScrollAndSearchModifiers.ScrollPhaseValue(oldPhase),
                    new: ScrollAndSearchModifiers.ScrollPhaseValue(newPhase),
                    perform: perform
                )
            }
        } else {
            content
        }
    }
}

@MainActor
struct OnGeometryStep: ViewModifier {
    private final class StateBox {
        var dispatcher = ScrollAndSearchModifiers.GeometryDispatcher()
    }

    let spec: ScrollAndSearchModifiers.GeometrySpec
    let perform: (String, [String: String]) -> Void
    @State private var state = StateBox()

    func body(content: Content) -> some View {
        content.onGeometryChange(
            for: ScrollAndSearchModifiers.QuantizedSize?.self,
            of: { proxy in ScrollAndSearchModifiers.QuantizedSize(cgSize: proxy.size) }
        ) { newSize in
            state.dispatcher.handle(spec: spec, size: newSize, perform: perform)
        }
    }
}

@MainActor
struct FindNavigatorStep: ViewModifier {
    private struct Observation: Equatable {
        let route: Route
        let local: String
        let desired: Bool
    }

    let spec: ScrollAndSearchModifiers.FindNavigatorSpec
    let route: Route
    let host: AppHost
    @State private var isPresented = false

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS)
        if #available(iOS 16, macOS 26, *) {
            let box = host.locals.of(route).box(spec.local)
            let observation = Observation(route: route, local: spec.local, desired: spec.isPresented(for: box.value))
            content
                .findNavigator(isPresented: $isPresented)
                .onChange(of: observation, initial: true) { _, next in
                    if isPresented != next.desired {
                        isPresented = next.desired
                    }
                }
                .onChange(of: isPresented) { _, now in
                    let liveBox = host.locals.of(route).box(spec.local)
                    if let next = spec.nextStoredValue(presented: now, currentStoredValue: liveBox.value) {
                        host.write(next, to: spec.local, on: route, moving: false)
                    }
                }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

@available(iOS 18, macOS 15, *)
@MainActor
private struct SearchFocusedAvailableStep: ViewModifier {
    private struct Observation: Equatable {
        let route: Route
        let local: String
        let desired: Bool
    }

    let spec: InteractiveModifiers.FocusSpec
    let route: Route
    let host: AppHost
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        #if os(iOS) || os(macOS) || os(visionOS)
        let box = host.locals.of(route).box(spec.local)
        let observation = Observation(route: route, local: spec.local, desired: spec.isFocused(for: box.value))
        content
            .searchFocused($isFocused)
            .onAppear {
                let liveBox = host.locals.of(route).box(spec.local)
                let currentDesired = spec.isFocused(for: liveBox.value)
                if isFocused != currentDesired {
                    isFocused = currentDesired
                }
            }
            .onChange(of: observation) { _, next in
                if isFocused != next.desired {
                    isFocused = next.desired
                }
            }
            .onChange(of: isFocused) { _, now in
                let liveBox = host.locals.of(route).box(spec.local)
                if let next = spec.nextStoredValue(focused: now, currentStoredValue: liveBox.value) {
                    host.write(next, to: spec.local, on: route, moving: false)
                }
            }
        #else
        content
        #endif
    }
}

@MainActor
struct SearchFocusedStep: ViewModifier {
    let spec: InteractiveModifiers.FocusSpec
    let route: Route
    let host: AppHost

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.modifier(SearchFocusedAvailableStep(spec: spec, route: route, host: host))
        } else {
            content
        }
    }
}
