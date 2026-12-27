import Combine
import Foundation
import UniformTypeIdentifiers

/// Plain-text `NSItemProvider` drop loading, cancellable collection, and
/// lifecycle-bound controller for `DropAndDialogModifiers`.
extension DropAndDialogModifiers {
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

        private nonisolated init(count: Int, delivery: Delivery) {
            let safeCount = max(0, count)
            self.results = Array(repeating: nil, count: safeCount)
            self.settled = Array(repeating: false, count: safeCount)
            self.remaining = safeCount
            self.delivery = safeCount > 0 ? delivery : nil
        }

        nonisolated convenience init(count: Int, completion: @escaping @Sendable ([String]) -> Void) {
            self.init(count: count, delivery: .sync(completion))
        }

        nonisolated convenience init(count: Int, mainActorCompletion: @escaping @MainActor @Sendable ([String]) -> Void) {
            self.init(count: count, delivery: .mainActor(mainActorCompletion))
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
                results.removeAll()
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
                results.removeAll()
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
