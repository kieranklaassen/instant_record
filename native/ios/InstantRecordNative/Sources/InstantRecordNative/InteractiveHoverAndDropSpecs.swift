import Foundation
import SwiftUI

/// Drop-destination and continuous-hover specs and throttling dispatcher for
/// `InteractiveModifiers`.
extension InteractiveModifiers {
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
}
