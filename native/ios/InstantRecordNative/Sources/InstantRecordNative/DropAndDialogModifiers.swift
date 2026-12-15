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
        private enum Delivery {
            case sync(@Sendable ([String]) -> Void)
            case mainActor(@MainActor @Sendable ([String]) -> Void)
        }

        private let lock = NSLock()
        private var results: [String?]
        private var settled: [Bool]
        private var remaining: Int
        private var cancelled = false
        private var deliveryPending = false
        private var deliveryFinished = false
        private var progresses: [Progress] = []
        private var deliveryTask: Task<Void, Never>?
        private var delivery: Delivery?

        nonisolated init(count: Int, completion: @escaping @Sendable ([String]) -> Void) {
            self.results = Array(repeating: nil, count: count)
            self.settled = Array(repeating: false, count: count)
            self.remaining = count
            self.delivery = .sync(completion)
        }

        nonisolated init(count: Int, mainActorCompletion: @escaping @MainActor @Sendable ([String]) -> Void) {
            self.results = Array(repeating: nil, count: count)
            self.settled = Array(repeating: false, count: count)
            self.remaining = count
            self.delivery = .mainActor(mainActorCompletion)
        }

        nonisolated var isCancelled: Bool {
            lock.withLock { cancelled }
        }

        nonisolated func register(_ progress: Progress, at index: Int? = nil) {
            let shouldCancel: Bool = lock.withLock {
                if let index, settled.indices.contains(index), settled[index] {
                    return false
                }
                if cancelled { return true }
                guard remaining > 0 else { return false }
                progresses.append(progress)
                return false
            }
            if shouldCancel {
                progress.cancel()
            }
        }

        nonisolated func record(_ text: String?, at index: Int) {
            let finished: ([String], Delivery)? = lock.withLock {
                guard !cancelled, remaining > 0, settled.indices.contains(index), !settled[index] else { return nil }
                settled[index] = true
                results[index] = text
                remaining -= 1
                guard remaining == 0 else { return nil }
                let items = results.compactMap { $0 }
                let callback = delivery
                delivery = nil
                progresses.removeAll()
                guard let callback else { return nil }
                if case .mainActor = callback {
                    deliveryPending = true
                }
                return (items, callback)
            }
            guard let (items, callback) = finished else { return }
            switch callback {
            case .sync(let completion):
                completion(items)
            case .mainActor(let completion):
                let task = Task { @MainActor in
                    if Task.isCancelled {
                        self.clearDeliveryTask()
                        return
                    }
                    guard self.claimDelivery() else { return }
                    completion(items)
                }
                trackDeliveryTask(task)
            }
        }

        @discardableResult
        nonisolated func cancel() -> Bool {
            let (wasActive, activeProgresses, task): (Bool, [Progress], Task<Void, Never>?) = lock.withLock {
                let hadWork = !cancelled && (remaining > 0 || (deliveryPending && !deliveryFinished))
                cancelled = true
                remaining = 0
                delivery = nil
                let activeProgresses = progresses
                progresses.removeAll()
                let task = deliveryTask
                deliveryTask = nil
                return (hadWork, activeProgresses, task)
            }
            for progress in activeProgresses {
                progress.cancel()
            }
            task?.cancel()
            return wasActive
        }

        private nonisolated func trackDeliveryTask(_ task: Task<Void, Never>) {
            let shouldCancel: Bool = lock.withLock {
                if cancelled { return true }
                if deliveryFinished { return false }
                deliveryTask = task
                return false
            }
            if shouldCancel {
                task.cancel()
            }
        }

        private nonisolated func claimDelivery() -> Bool {
            lock.withLock {
                deliveryFinished = true
                deliveryTask = nil
                return !cancelled
            }
        }

        private nonisolated func clearDeliveryTask() {
            lock.withLock {
                deliveryFinished = true
                deliveryTask = nil
            }
        }
    }

    /// Cancellable handle for an in-flight plain-text `NSItemProvider` drop load.
    final class DropLoadHandle: @unchecked Sendable {
        private let collector: TextDropCollector

        nonisolated init(collector: TextDropCollector) {
            self.collector = collector
        }

        nonisolated var isCancelled: Bool {
            collector.isCancelled
        }

        @discardableResult
        nonisolated func cancel() -> Bool {
            collector.cancel()
        }
    }

    /// Lock-backed controller for `OnDropStep` that cancels active provider
    /// `Progress` handles and pending main-actor delivery tasks on replacement,
    /// view disappear, and `deinit` outside locks.
    final class DropController: ObservableObject, @unchecked Sendable {
        private let active = CancellationSlot()

        nonisolated init() {}

        deinit {
            active.cancel()
        }

        @discardableResult
        nonisolated func handle(
            spec: OnDropSpec,
            providers: [NSItemProvider],
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) -> Bool {
            let matching = DropAndDialogModifiers.matchingPlainTextProviders(from: providers)
            guard !matching.isEmpty else { return false }

            let slot = active.begin()
            let handle = DropAndDialogModifiers.startPlainTextLoad(matchingProviders: matching) { [weak active] items in
                guard let active, active.finish(ifGeneration: slot), !Task.isCancelled else { return }
                guard let payload = spec.values(items: items) else { return }
                perform(spec.action, payload)
            }
            active.store({ handle.cancel() }, for: slot)
            return true
        }

        @discardableResult
        nonisolated func cancel() -> Bool {
            active.cancel()
        }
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

    private nonisolated static func matchingPlainTextProviders(from providers: [NSItemProvider]) -> [NSItemProvider] {
        let typeIdentifier = UTType.plainText.identifier
        return providers.filter { $0.hasItemConformingToTypeIdentifier(typeIdentifier) }
    }

    private nonisolated static func startPlainTextLoad(
        matchingProviders matching: [NSItemProvider],
        completion: @escaping @MainActor @Sendable ([String]) -> Void
    ) -> DropLoadHandle {
        let collector = TextDropCollector(count: matching.count, mainActorCompletion: completion)
        let handle = DropLoadHandle(collector: collector)

        for (index, provider) in matching.enumerated() {
            guard !collector.isCancelled else { break }
            let progress = provider.loadObject(ofClass: String.self) { text, _ in
                collector.record(text, at: index)
            }
            collector.register(progress, at: index)
        }

        return handle
    }

    /// Loads plain text from every provider conforming to `.plainText` while
    /// preserving provider order, then delivers the collected strings on the
    /// main actor. Returns `true` iff at least one provider conforms.
    nonisolated static func loadPlainTextItems(
        from providers: [NSItemProvider],
        completion: @escaping @MainActor @Sendable ([String]) -> Void
    ) -> Bool {
        loadPlainTextItemsCancellable(from: providers, completion: completion) != nil
    }

    /// Cancellable variant of `loadPlainTextItems` returning a `DropLoadHandle`
    /// that cancels active `NSItemProvider` `Progress` handles and suppresses
    /// late main-actor delivery. Returns `nil` when no provider conforms.
    nonisolated static func loadPlainTextItemsCancellable(
        from providers: [NSItemProvider],
        completion: @escaping @MainActor @Sendable ([String]) -> Void
    ) -> DropLoadHandle? {
        let matching = matchingPlainTextProviders(from: providers)
        guard !matching.isEmpty else { return nil }
        return startPlainTextLoad(matchingProviders: matching, completion: completion)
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
