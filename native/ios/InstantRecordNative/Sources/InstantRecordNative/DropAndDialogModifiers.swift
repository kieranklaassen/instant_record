import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Plain-text `NSItemProvider` drop targets (`on-drop`), safe file dialog
/// default directories (`file-dialog-directory`), and dismissal confirmation
/// dialogs (`dismissal-confirmation`) dispatched from `RareStyleStep`.
enum DropAndDialogModifiers {
    struct OnDropSpec: Equatable, Sendable {
        let targetedLocal: String?
        let action: String

        nonisolated func values(items: [String]) -> [String: String]? {
            guard !items.isEmpty else { return nil }
            return [
                "text": items[0],
                "items": Self.encodeItems(items),
                "count": String(items.count),
            ]
        }

        nonisolated func handle(
            providers: [NSItemProvider],
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) -> Bool {
            let action = self.action
            let spec = self
            return DropAndDialogModifiers.loadPlainTextItems(from: providers) { items in
                guard let payload = spec.values(items: items) else { return }
                perform(action, payload)
            }
        }

        private nonisolated static func encodeItems(_ items: [String]) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: items, options: [.withoutEscapingSlashes]),
                  let encoded = String(data: data, encoding: .utf8) else {
                return "[]"
            }
            return encoded
        }
    }

    /// Resolves the winning `on-drop` entry on a node so at most one `.onDrop`
    /// modifier attaches per node (last valid wins; invalid entries ignored).
    struct OnDropStylePlan: Equatable, Sendable {
        let spec: OnDropSpec
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> OnDropStylePlan? {
            var resolved: OnDropSpec?
            var anchorIndex: Int?
            for (index, entry) in list.enumerated() where entry.name == "on-drop" {
                if let parsed = onDropSpec(entry.value) {
                    resolved = parsed
                    anchorIndex = index
                }
            }
            guard let spec = resolved, let anchorIndex else { return nil }
            return OnDropStylePlan(spec: spec, anchorIndex: anchorIndex)
        }
    }

    enum FileDialogDirectory: String, Equatable, Sendable {
        case documents
        case caches
        case temporary

        nonisolated var url: URL {
            switch self {
            case .documents: .documentsDirectory
            case .caches: .cachesDirectory
            case .temporary: .temporaryDirectory
            }
        }
    }

    struct DismissalConfirmationSpec: Equatable, Sendable {
        let title: String
        let presented: String
        let confirmLabel: String
        let action: String
    }

    /// Resolves the winning `dismissal-confirmation` entry on a node so at most
    /// one `.dismissalConfirmationDialog` attaches per node (last valid wins).
    struct DismissalConfirmationStylePlan: Equatable, Sendable {
        let spec: DismissalConfirmationSpec
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> DismissalConfirmationStylePlan? {
            var resolved: DismissalConfirmationSpec?
            var anchorIndex: Int?
            for (index, entry) in list.enumerated() where entry.name == "dismissal-confirmation" {
                if let parsed = dismissalConfirmationSpec(entry.value) {
                    resolved = parsed
                    anchorIndex = index
                }
            }
            guard let spec = resolved, let anchorIndex else { return nil }
            return DismissalConfirmationStylePlan(spec: spec, anchorIndex: anchorIndex)
        }
    }

    // MARK: - Parsers

    /// Parses `<action>` or `$<local>; <action>` for `on-drop`.
    nonisolated static func onDropSpec(_ raw: String) -> OnDropSpec? {
        guard !raw.isEmpty,
              !FocusScopeAndClipboardModifiers.containsNewline(raw),
              raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw else {
            return nil
        }
        if raw.hasPrefix("$") {
            let segments = raw.split(separator: ";", omittingEmptySubsequences: false)
            guard segments.count == 2 else { return nil }
            let localPart = segments[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let local = String(localPart.dropFirst())
            let action = segments[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !local.isEmpty, !local.contains(where: \.isWhitespace), !action.isEmpty else {
                return nil
            }
            return OnDropSpec(targetedLocal: local, action: action)
        }
        guard !raw.contains(";") else { return nil }
        return OnDropSpec(targetedLocal: nil, action: raw)
    }

    /// Parses `documents`, `caches`, or `temporary` for `file-dialog-directory`.
    nonisolated static func fileDialogDirectory(_ raw: String) -> FileDialogDirectory? {
        switch raw {
        case "documents": .documents
        case "caches": .caches
        case "temporary": .temporary
        default: nil
        }
    }

    /// Parses `"<title>; $<presented>; <confirm-label>; <action>"` for
    /// `dismissal-confirmation`.
    nonisolated static func dismissalConfirmationSpec(_ raw: String) -> DismissalConfirmationSpec? {
        guard !raw.isEmpty,
              !FocusScopeAndClipboardModifiers.containsNewline(raw),
              raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw else {
            return nil
        }
        let segments = raw.split(separator: ";", omittingEmptySubsequences: false)
        guard segments.count == 4 else { return nil }

        let title = segments[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let presentedRaw = segments[1].trimmingCharacters(in: .whitespacesAndNewlines)
        let confirmLabel = segments[2].trimmingCharacters(in: .whitespacesAndNewlines)
        let action = segments[3].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty,
              presentedRaw.hasPrefix("$"),
              !confirmLabel.isEmpty,
              !action.isEmpty else {
            return nil
        }
        let presented = String(presentedRaw.dropFirst())
        guard !presented.isEmpty, !presented.contains(where: \.isWhitespace) else {
            return nil
        }
        return DismissalConfirmationSpec(
            title: title,
            presented: presented,
            confirmLabel: confirmLabel,
            action: action
        )
    }

    // MARK: - NSItemProvider Loading

    final class TextDropCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var results: [String?]
        private var settled: [Bool]
        private var remaining: Int
        private let completion: @Sendable ([String]) -> Void

        nonisolated init(count: Int, completion: @escaping @Sendable ([String]) -> Void) {
            self.results = Array(repeating: nil, count: count)
            self.settled = Array(repeating: false, count: count)
            self.remaining = count
            self.completion = completion
        }

        nonisolated func record(_ text: String?, at index: Int) {
            let finished: [String]? = lock.withLock {
                guard remaining > 0, settled.indices.contains(index), !settled[index] else { return nil }
                settled[index] = true
                results[index] = text
                remaining -= 1
                guard remaining == 0 else { return nil }
                return results.compactMap { $0 }
            }
            if let items = finished {
                completion(items)
            }
        }
    }

    /// Loads plain text from every provider conforming to `.plainText` while
    /// preserving provider order, then delivers the collected strings on the
    /// main actor. Returns `true` iff at least one provider conforms.
    nonisolated static func loadPlainTextItems(
        from providers: [NSItemProvider],
        completion: @escaping @MainActor @Sendable ([String]) -> Void
    ) -> Bool {
        let typeIdentifier = UTType.plainText.identifier
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(typeIdentifier) }
        guard !matching.isEmpty else { return false }

        let collector = TextDropCollector(count: matching.count) { items in
            Task { @MainActor in
                completion(items)
            }
        }

        for (index, provider) in matching.enumerated() {
            _ = provider.loadObject(ofClass: String.self) { text, _ in
                collector.record(text, at: index)
            }
        }

        return true
    }
}

@MainActor
struct OnDropStep: ViewModifier {
    let spec: DropAndDialogModifiers.OnDropSpec
    let route: Route
    let host: AppHost
    let args: [String: String]

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS)
        let targeted: Binding<Bool>? = spec.targetedLocal.map { localName in
            Binding<Bool>(
                get: { host.locals.of(route).box(localName).value == "true" },
                set: { isTargeted in
                    let desired = isTargeted ? "true" : "false"
                    let liveBox = host.locals.of(route).box(localName)
                    if liveBox.value != desired {
                        host.write(desired, to: localName, on: route, moving: false)
                    }
                }
            )
        }
        let spec = self.spec
        let route = self.route
        let host = self.host
        let args = self.args
        content.onDrop(of: [.plainText], isTargeted: targeted) { providers in
            spec.handle(providers: providers) { action, payload in
                host.perform(action, args: args, values: payload, on: route)
            }
        }
        #else
        content
        #endif
    }
}

@MainActor
struct DismissalConfirmationStep: ViewModifier {
    let spec: DropAndDialogModifiers.DismissalConfirmationSpec
    let route: Route
    let host: AppHost
    let args: [String: String]

    var shouldPresent: Bool {
        host.locals.of(route).box(spec.presented).value == "true"
    }

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS)
        if #available(iOS 27, macOS 15, *) {
            content.dismissalConfirmationDialog(spec.title, shouldPresent: shouldPresent) {
                Button(spec.confirmLabel, role: .destructive) {
                    host.perform(spec.action, args: args, on: route)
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
