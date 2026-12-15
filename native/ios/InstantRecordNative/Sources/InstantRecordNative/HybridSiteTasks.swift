import Foundation

extension HybridSite {
    var learnTask: Task<Void, Never>? { tasks.learnTask }
    var readyTask: Task<Void, Never>? { tasks.readyTask }

    private func isCurrentLocal(_ expectedLocal: LocalPages?) -> Bool {
        guard let expectedLocal else { return false }
        return local === expectedLocal
    }

    func scheduleLearn(
        waitForSettled: Bool = false,
        then after: @escaping @MainActor (HybridSite) -> Void
    ) {
        let tasks = self.tasks
        let previous = tasks.learnTask
        let expectedLocal = local
        let token = UUID()
        let task = Task { @MainActor [weak self, weak expectedLocal] in
            defer { tasks.clearLearn(matching: token) }
            await previous?.value
            guard !Task.isCancelled, self?.isCurrentLocal(expectedLocal) == true else { return }
            if waitForSettled {
                await Self.awaitSettled(self?.tasks.readyTask)
                guard !Task.isCancelled, self?.isCurrentLocal(expectedLocal) == true else { return }
            }
            await expectedLocal?.learn()
            guard !Task.isCancelled, let self, let expectedLocal, self.local === expectedLocal else { return }
            after(self)
        }
        tasks.replaceLearn(task, token: token)?.cancel()
    }

    func hold(until task: Task<Void, Never>) {
        tasks.replaceReady(task)?.cancel()
    }

    func settled() async {
        await tasks.readyTask?.value
    }

    func awaitSettled() async {
        await Self.awaitSettled(tasks.readyTask)
    }

    private nonisolated static func awaitSettled(_ ready: Task<Void, Never>?) async {
        guard !Task.isCancelled, let ready else { return }
        let waiter = AppHost.OneShotWaiter<Void>()
        Task {
            await ready.value
            waiter.resolve(())
        }
        await waiter.wait(cancellingWith: ())
    }

    nonisolated static func appShares(_ app: WeakAppBox, _ list: Releases.List) async -> Bool {
        await app.value?.shares(list) ?? false
    }

    nonisolated static func appTrial(_ app: WeakAppBox) async -> TrialCopy? {
        guard let trial = await app.value?.trial() else { return nil }
        return TrialCopy(lender: trial.lender, done: trial.done)
    }
}

final class WeakAppBox: @unchecked Sendable {
    weak var value: AppHost?

    init(_ value: AppHost?) {
        self.value = value
    }
}

struct TrialCopy: @unchecked Sendable {
    let lender: DatabaseLender
    let done: () -> Void
}

final class SiteTasks: @unchecked Sendable {
    private let lock = NSLock()
    private var storedLearn: (token: UUID, task: Task<Void, Never>)?
    private var storedReady: Task<Void, Never>?

    var learnTask: Task<Void, Never>? { lock.withLock { storedLearn?.task } }
    var readyTask: Task<Void, Never>? { lock.withLock { storedReady } }

    func replaceLearn(_ task: Task<Void, Never>, token: UUID) -> Task<Void, Never>? {
        lock.withLock {
            let previous = storedLearn?.task
            storedLearn = (token: token, task: task)
            return previous == task ? nil : previous
        }
    }

    func clearLearn(matching token: UUID) {
        lock.withLock {
            if storedLearn?.token == token {
                storedLearn = nil
            }
        }
    }

    func replaceReady(_ task: Task<Void, Never>) -> Task<Void, Never>? {
        lock.withLock {
            let previous = storedReady
            storedReady = task
            return previous == task ? nil : previous
        }
    }

    func cancelAll() {
        let (learn, ready): (Task<Void, Never>?, Task<Void, Never>?) = lock.withLock {
            let active = (storedLearn?.task, storedReady)
            storedLearn = nil
            storedReady = nil
            return active
        }
        learn?.cancel()
        ready?.cancel()
    }
}
