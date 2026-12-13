import Foundation
import SwiftUI

/// Apple Pencil gesture, external event routing, and assistive scroll action
/// modifiers (`on-pencil-double-tap`, `on-pencil-squeeze`, `external-events`,
/// `accessibility-scroll-action`) dispatched from `RareStyleStep`.
enum PencilAndEventModifiers {
    struct PencilDoubleTapSpec: Equatable, Sendable {
        let action: String

        nonisolated func values(hoverLocation: CGPoint?) -> [String: String] {
            guard let hoverLocation, hoverLocation.x.isFinite, hoverLocation.y.isFinite else {
                return [:]
            }
            return [
                "x": Touch.written(Double(hoverLocation.x)),
                "y": Touch.written(Double(hoverLocation.y)),
            ]
        }

        nonisolated func handle(
            hoverLocation: CGPoint?,
            perform: (String, [String: String]) -> Void
        ) {
            perform(action, values(hoverLocation: hoverLocation))
        }
    }

    enum PencilSqueezePhaseValue: Equatable, Sendable {
        case active(CGPoint?)
        case ended(CGPoint?)
        case failed

        #if os(iOS) || os(macOS)
        @available(iOS 17.5, macOS 14.5, *)
        nonisolated init(_ phase: PencilSqueezeGesturePhase) {
            switch phase {
            case .active(let value): self = .active(value.hoverPose?.location)
            case .ended(let value): self = .ended(value.hoverPose?.location)
            case .failed: self = .failed
            }
        }
        #endif

        nonisolated var name: String {
            switch self {
            case .active: "active"
            case .ended: "ended"
            case .failed: "failed"
            }
        }

        nonisolated func values() -> [String: String] {
            var payload: [String: String] = ["phase": name]
            let location: CGPoint? = switch self {
            case .active(let point), .ended(let point): point
            case .failed: nil
            }
            if let location, location.x.isFinite, location.y.isFinite {
                payload["x"] = Touch.written(Double(location.x))
                payload["y"] = Touch.written(Double(location.y))
            }
            return payload
        }
    }

    struct PencilSqueezeSpec: Equatable, Sendable {
        let action: String

        nonisolated func values(phase: PencilSqueezePhaseValue) -> [String: String] {
            phase.values()
        }

        nonisolated func handle(
            phase: PencilSqueezePhaseValue,
            perform: (String, [String: String]) -> Void
        ) {
            perform(action, values(phase: phase))
        }
    }

    struct ExternalEventsSpec: Equatable, Sendable {
        let preferring: Set<String>
        let allowing: Set<String>
    }

    /// Resolves the winning `external-events` entry on a node so at most one
    /// `.handlesExternalEvents(preferring:allowing:)` modifier is attached per
    /// node.
    struct ExternalEventsStylePlan: Equatable, Sendable {
        let spec: ExternalEventsSpec
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> ExternalEventsStylePlan? {
            var resolved: ExternalEventsSpec?
            var anchorIndex: Int?
            for (index, entry) in list.enumerated() where entry.name == "external-events" {
                if let parsed = externalEventsSpec(entry.value) {
                    resolved = parsed
                    anchorIndex = index
                }
            }
            guard let spec = resolved, let anchorIndex else { return nil }
            return ExternalEventsStylePlan(spec: spec, anchorIndex: anchorIndex)
        }
    }

    struct AccessibilityScrollActionSpec: Equatable, Sendable {
        let action: String

        nonisolated func values(edge: Edge) -> [String: String] {
            ["edge": PencilAndEventModifiers.edgeName(edge)]
        }

        nonisolated func handle(
            edge: Edge,
            perform: (String, [String: String]) -> Void
        ) {
            perform(action, values(edge: edge))
        }
    }

    nonisolated static func edgeName(_ edge: Edge) -> String {
        switch edge {
        case .top: "top"
        case .bottom: "bottom"
        case .leading: "leading"
        case .trailing: "trailing"
        }
    }

    // MARK: - Parsers

    nonisolated static func pencilDoubleTapSpec(_ raw: String) -> PencilDoubleTapSpec? {
        Modified.actionName(raw).map(PencilDoubleTapSpec.init)
    }

    nonisolated static func pencilSqueezeSpec(_ raw: String) -> PencilSqueezeSpec? {
        Modified.actionName(raw).map(PencilSqueezeSpec.init)
    }

    private nonisolated static func parsePatternList(_ slice: Substring) -> Set<String>? {
        let parts = slice.split(separator: ",", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var out: Set<String> = []
        for part in parts {
            let token = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { return nil }
            out.insert(token)
        }
        return out
    }

    nonisolated static func externalEventsSpec(_ raw: String) -> ExternalEventsSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let segments = trimmed.split(separator: ";", omittingEmptySubsequences: false)
        guard segments.count <= 2 else { return nil }
        guard let preferring = parsePatternList(segments[0]) else { return nil }
        if segments.count == 1 {
            return ExternalEventsSpec(preferring: preferring, allowing: preferring)
        }
        guard let allowing = parsePatternList(segments[1]) else { return nil }
        return ExternalEventsSpec(preferring: preferring, allowing: allowing)
    }

    nonisolated static func accessibilityScrollActionSpec(_ raw: String) -> AccessibilityScrollActionSpec? {
        Modified.actionName(raw).map(AccessibilityScrollActionSpec.init)
    }
}

@MainActor
struct OnPencilDoubleTapStep: ViewModifier {
    let spec: PencilAndEventModifiers.PencilDoubleTapSpec
    let perform: (String, [String: String]) -> Void

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS)
        if #available(iOS 17.5, macOS 14.5, *) {
            content.onPencilDoubleTap { value in
                spec.handle(hoverLocation: value.hoverPose?.location, perform: perform)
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
struct OnPencilSqueezeStep: ViewModifier {
    let spec: PencilAndEventModifiers.PencilSqueezeSpec
    let perform: (String, [String: String]) -> Void

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS)
        if #available(iOS 17.5, macOS 14.5, *) {
            content.onPencilSqueeze { phase in
                spec.handle(phase: PencilAndEventModifiers.PencilSqueezePhaseValue(phase), perform: perform)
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
struct ExternalEventsStep: ViewModifier {
    let spec: PencilAndEventModifiers.ExternalEventsSpec

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS)
        content.handlesExternalEvents(preferring: spec.preferring, allowing: spec.allowing)
        #else
        content
        #endif
    }
}

@MainActor
struct AccessibilityScrollActionStep: ViewModifier {
    let spec: PencilAndEventModifiers.AccessibilityScrollActionSpec
    let perform: (String, [String: String]) -> Void

    func body(content: Content) -> some View {
        content.accessibilityScrollAction { edge in
            spec.handle(edge: edge, perform: perform)
        }
    }
}
