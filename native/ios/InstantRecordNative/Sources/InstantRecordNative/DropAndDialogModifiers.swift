import Foundation
import SwiftUI

/// Safe file dialog default directories (`file-dialog-directory`) and dismissal
/// confirmation dialogs (`dismissal-confirmation`) dispatched from `RareStyleStep`.
/// Plain-text drag-and-drop specs and loading live in `DropModifiers.swift` and
/// `DropTextLoader.swift`.
enum DropAndDialogModifiers {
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
        guard FocusScopeAndClipboardModifiers.isTrimmedSingleLine(raw) else {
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
