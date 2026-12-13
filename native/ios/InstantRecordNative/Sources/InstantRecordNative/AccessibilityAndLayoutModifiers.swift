import Foundation
import SwiftUI

/// Assistive namespace grouping/rotors (`accessibility-linked-group`,
/// `accessibility-rotor-entry`, `accessibility-rotor`), custom alignment guides
/// (`alignment-guide`), interactive resize observation (`on-interactive-resize`),
/// and plain-text drag providers (`on-drag`).
enum AccessibilityAndLayoutModifiers {
    struct AccessibilityRotorEntrySpec: Equatable, Hashable, Identifiable, Sendable {
        let id: String
        let label: String
    }

    struct AccessibilityRotorSpec: Equatable, Sendable {
        let label: String
        let entries: [AccessibilityRotorEntrySpec]
    }

    enum AlignmentGuideKind: Equatable, Sendable {
        case leading
        case center
        case trailing
        case top
        case centerY
        case bottom
        case firstTextBaseline
        case lastTextBaseline
    }

    struct AlignmentGuideSpec: Equatable, Sendable {
        let guide: AlignmentGuideKind
        let offset: CGFloat
    }

    enum InteractiveResizeSpec: Equatable, Sendable {
        case local(String)
        case action(String)
        case pair(start: String, end: String)

        nonisolated func handle(
            resizing: Bool,
            writeLocal: (String, String) -> Void,
            perform: (String, [String: String]) -> Void
        ) {
            switch self {
            case .local(let name):
                writeLocal(name, resizing ? "true" : "false")
            case .action(let action):
                perform(action, ["resizing": resizing ? "true" : "false"])
            case .pair(let start, let end):
                perform(resizing ? start : end, [:])
            }
        }
    }

    // MARK: - Parsers

    /// Non-empty namespace identifier with no leading/trailing whitespace or newlines.
    nonisolated static func namespaceID(_ raw: String) -> String? {
        guard !raw.isEmpty,
              !FocusScopeAndClipboardModifiers.containsNewline(raw),
              raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw else {
            return nil
        }
        return raw
    }

    /// Parses `"<rotor-label>; <entry1>, <entry2>, ..."` where each entry is
    /// `<id>` or `<id>: <entryLabel>` with unique non-blank IDs.
    nonisolated static func accessibilityRotorSpec(_ raw: String) -> AccessibilityRotorSpec? {
        guard !raw.isEmpty,
              !FocusScopeAndClipboardModifiers.containsNewline(raw),
              raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw else {
            return nil
        }
        let segments = raw.split(separator: ";", omittingEmptySubsequences: false)
        guard segments.count == 2 else { return nil }

        let label = segments[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { return nil }

        let rawItems = segments[1].split(separator: ",", omittingEmptySubsequences: false)
        guard !rawItems.isEmpty else { return nil }

        var entries: [AccessibilityRotorEntrySpec] = []
        var seenIDs: Set<String> = []
        entries.reserveCapacity(rawItems.count)

        for item in rawItems {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }

            let id: String
            let entryLabel: String
            if let colon = trimmed.firstIndex(of: ":") {
                id = trimmed[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
                entryLabel = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty, !entryLabel.isEmpty else { return nil }
            } else {
                id = trimmed
                entryLabel = trimmed
            }
            guard seenIDs.insert(id).inserted else { return nil }
            entries.append(AccessibilityRotorEntrySpec(id: id, label: entryLabel))
        }

        return AccessibilityRotorSpec(label: label, entries: entries)
    }

    /// Parses `"<guide> <offset>"` with a single ASCII space and a strict finite decimal offset.
    nonisolated static func alignmentGuideSpec(_ raw: String) -> AlignmentGuideSpec? {
        guard !raw.isEmpty,
              !FocusScopeAndClipboardModifiers.containsNewline(raw),
              raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw else {
            return nil
        }
        let parts = raw.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let offset = FocusScopeAndClipboardModifiers.strictFiniteNumber(parts[1]) else {
            return nil
        }
        let guide: AlignmentGuideKind
        switch parts[0] {
        case "leading": guide = .leading
        case "center": guide = .center
        case "trailing": guide = .trailing
        case "top": guide = .top
        case "center-y": guide = .centerY
        case "bottom": guide = .bottom
        case "first-text-baseline": guide = .firstTextBaseline
        case "last-text-baseline": guide = .lastTextBaseline
        default: return nil
        }
        return AlignmentGuideSpec(guide: guide, offset: offset)
    }

    /// Parses `<action>`, `<start>; <end>`, or `$<local>` for `on-interactive-resize`.
    nonisolated static func interactiveResizeSpec(_ raw: String) -> InteractiveResizeSpec? {
        guard !raw.isEmpty,
              !FocusScopeAndClipboardModifiers.containsNewline(raw),
              raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw else {
            return nil
        }
        if raw.hasPrefix("$") {
            let local = String(raw.dropFirst())
            guard !local.isEmpty, !local.contains(where: \.isWhitespace), !local.contains(";") else {
                return nil
            }
            return .local(local)
        }
        let parts = raw.split(separator: ";", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let first = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !first.isEmpty else { return nil }
        if parts.count == 1 {
            return .action(first)
        }
        let second = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !second.isEmpty else { return nil }
        return .pair(start: first, end: second)
    }

    /// Non-empty, non-blank plain-text payload for `on-drag` without newlines.
    nonisolated static func onDragPayload(_ raw: String) -> String? {
        guard !raw.isEmpty,
              !FocusScopeAndClipboardModifiers.containsNewline(raw),
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return raw
    }
}

@MainActor
struct AlignmentGuideStep: ViewModifier {
    let spec: AccessibilityAndLayoutModifiers.AlignmentGuideSpec

    @ViewBuilder func body(content: Content) -> some View {
        let offset = spec.offset
        switch spec.guide {
        case .leading:
            content.alignmentGuide(.leading) { $0[.leading] + offset }
        case .center:
            content.alignmentGuide(HorizontalAlignment.center) { $0[HorizontalAlignment.center] + offset }
        case .trailing:
            content.alignmentGuide(.trailing) { $0[.trailing] + offset }
        case .top:
            content.alignmentGuide(.top) { $0[.top] + offset }
        case .centerY:
            content.alignmentGuide(VerticalAlignment.center) { $0[VerticalAlignment.center] + offset }
        case .bottom:
            content.alignmentGuide(.bottom) { $0[.bottom] + offset }
        case .firstTextBaseline:
            content.alignmentGuide(.firstTextBaseline) { $0[.firstTextBaseline] + offset }
        case .lastTextBaseline:
            content.alignmentGuide(.lastTextBaseline) { $0[.lastTextBaseline] + offset }
        }
    }
}

@MainActor
struct OnInteractiveResizeStep: ViewModifier {
    let spec: AccessibilityAndLayoutModifiers.InteractiveResizeSpec
    let route: Route
    let host: AppHost
    let args: [String: String]

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26, macOS 26, *) {
            content.onInteractiveResizeChange { isResizing in
                spec.handle(
                    resizing: isResizing,
                    writeLocal: { name, value in
                        let liveBox = host.locals.of(route).box(name)
                        if liveBox.value != value {
                            host.write(value, to: name, on: route, moving: false)
                        }
                    },
                    perform: { action, values in
                        host.perform(action, args: args, values: values, on: route)
                    }
                )
            }
        } else {
            content
        }
    }
}

@MainActor
struct OnDragStep: ViewModifier {
    let payload: String

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS)
        let text = payload
        content.onDrag {
            NSItemProvider(object: text as NSString)
        }
        #else
        content
        #endif
    }
}
