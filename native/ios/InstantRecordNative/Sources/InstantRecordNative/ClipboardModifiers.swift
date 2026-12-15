import Foundation
import SwiftUI

/// Clipboard specs, parsers, and SwiftUI modifier steps (`paste-destination`,
/// `cuttable`) dispatched from `RareStyleStep`.
extension FocusScopeAndClipboardModifiers {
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

    nonisolated static func pasteDestinationSpec(_ raw: String) -> PasteDestinationSpec? {
        Modified.actionName(raw).map(PasteDestinationSpec.init)
    }

    nonisolated static func cuttableSpec(_ raw: String) -> CuttableSpec? {
        guard isTrimmedSingleLine(raw) else {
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
