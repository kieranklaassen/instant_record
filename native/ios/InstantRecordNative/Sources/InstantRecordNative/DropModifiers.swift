import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Plain-text drop target specs, style plans, parsers, and `OnDropStep`
/// dispatched from `RareStyleStep`.
extension DropAndDialogModifiers {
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
            handleCancellable(providers: providers, perform: perform) != nil
        }

        nonisolated func handleCancellable(
            providers: [NSItemProvider],
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) -> DropLoadHandle? {
            let action = self.action
            let spec = self
            return DropAndDialogModifiers.loadPlainTextItemsCancellable(from: providers) { items in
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

    // MARK: - Parser & Delivery

    /// Parses `<action>` or `$<local>; <action>` for `on-drop`.
    nonisolated static func onDropSpec(_ raw: String) -> OnDropSpec? {
        guard FocusScopeAndClipboardModifiers.isTrimmedSingleLine(raw) else {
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

    @MainActor
    static func actionDeliverer(
        route: Route,
        host: AppHost,
        args: [String: String]
    ) -> @MainActor @Sendable (String, [String: String]) -> Void {
        { [weak host] action, payload in
            host?.perform(action, args: args, values: payload, on: route)
        }
    }
}

@MainActor
struct OnDropStep: ViewModifier {
    let spec: DropAndDialogModifiers.OnDropSpec
    let route: Route
    let host: AppHost
    let args: [String: String]
    @StateObject private var controller = DropAndDialogModifiers.DropController()

    init(
        spec: DropAndDialogModifiers.OnDropSpec,
        route: Route,
        host: AppHost,
        args: [String: String]
    ) {
        self.spec = spec
        self.route = route
        self.host = host
        self.args = args
    }

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS)
        let targeted: Binding<Bool>? = spec.targetedLocal.map { localName in
            Binding<Bool>(
                get: { [weak host] in host?.locals.of(route).box(localName).value == "true" },
                set: { [weak host] isTargeted in
                    guard let host else { return }
                    let desired = isTargeted ? "true" : "false"
                    let liveBox = host.locals.of(route).box(localName)
                    if liveBox.value != desired {
                        host.write(desired, to: localName, on: route, moving: false)
                    }
                }
            )
        }
        let spec = self.spec
        let deliver = DropAndDialogModifiers.actionDeliverer(route: route, host: host, args: args)
        let controller = self.controller
        content.onDrop(of: [.plainText], isTargeted: targeted) { [weak controller] providers in
            controller?.handle(spec: spec, providers: providers, perform: deliver) ?? false
        }
        .onDisappear { [weak controller] in
            controller?.cancel()
        }
        #else
        content
        #endif
    }
}
