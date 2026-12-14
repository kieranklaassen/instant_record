import Foundation
import SwiftUI

/// Scroll observation, geometry reporting, find-navigator, search-focus,
/// search-selection, and coordinate-space modifiers (`on-scroll-visibility`,
/// `on-scroll-target-visibility`, `on-scroll-phase`, `on-scroll-geometry`,
/// `on-geometry`, `find-navigator`, `search-focused`, `search-selection`,
/// `coordinate-space`) dispatched from `RareStyleStep`.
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
}
