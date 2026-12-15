import Foundation

/// Thread-safe single-slot cancellation handle whose `deinit` cancels any live
/// work without touching `@MainActor`-isolated state.
final class CancellationSlot: @unchecked Sendable {
    private enum State {
        case idle
        case pending
        case active(@Sendable () -> Void, cancelOnDeinit: Bool)
    }

    private let lock = NSLock()
    private var generation = 0
    private var state: State = .idle

    deinit {
        let stop = lock.withLock { () -> (@Sendable () -> Void)? in
            let current = state
            generation += 1
            state = .idle
            if case let .active(stop, true) = current { return stop }
            return nil
        }
        stop?()
    }

    @discardableResult
    func begin() -> Int {
        let (previous, next) = lock.withLock { transitionLocked(to: .pending) }
        previous?()
        return next
    }

    @discardableResult
    func cancel() -> Bool {
        let (previous, hadWork) = lock.withLock { () -> ((@Sendable () -> Void)?, Bool) in
            let wasBusy: Bool
            if case .idle = state { wasBusy = false } else { wasBusy = true }
            let (old, _) = transitionLocked(to: .idle)
            return (old, wasBusy)
        }
        previous?()
        return hadWork
    }

    func store(_ stop: @escaping @Sendable () -> Void, for expected: Int, cancelOnDeinit: Bool = true) {
        let shouldCancel = lock.withLock { () -> Bool in
            guard generation == expected else { return true }
            guard case .pending = state else { return false }
            state = .active(stop, cancelOnDeinit: cancelOnDeinit)
            return false
        }
        if shouldCancel { stop() }
    }

    @discardableResult
    func finish(ifGeneration expected: Int) -> Bool {
        lock.withLock {
            guard generation == expected else { return false }
            if case .idle = state { return false }
            state = .idle
            return true
        }
    }

    func isCurrent(_ expected: Int) -> Bool {
        lock.withLock {
            guard generation == expected else { return false }
            if case .idle = state { return false }
            return true
        }
    }

    @MainActor
    func start(cancelOnDeinit: Bool = true, _ work: @escaping @MainActor (Int) async -> Void) -> Task<Void, Never> {
        let slot = begin()
        let task = Task { @MainActor [weak self] in
            defer { _ = self?.finish(ifGeneration: slot) }
            guard !Task.isCancelled else { return }
            await work(slot)
        }
        store({ task.cancel() }, for: slot, cancelOnDeinit: cancelOnDeinit)
        return task
    }

    private func transitionLocked(to nextState: State) -> ((@Sendable () -> Void)?, Int) {
        let old: (@Sendable () -> Void)?
        if case let .active(stop, _) = state { old = stop } else { old = nil }
        generation += 1
        state = nextState
        return (old, generation)
    }
}
