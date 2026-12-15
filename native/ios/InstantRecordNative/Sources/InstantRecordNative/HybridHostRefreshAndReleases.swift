import Foundation

extension HybridHost {
    var currentReleaseTask: Task<Void, Never>? { activeReleaseTask?.task }
    var activeFrontTaskCount: Int { frontTasks.count }
    func activeFrontTasks() -> [Task<Void, Never>] { frontTasks.snapshot() }

    /// The app came to the front: read the config again.
    public func front() {
        trackFrontTask { hostBox in
            await Self.runRefresh(hostBox)
        }
        // Not after the config: a server that never ends it would end this.
        // Release checks use WeakBox<HybridHost> so deinit is not delayed, and
        // are not cancelled on deinit while ReleaseStages/ReleaseTrial remain
        // non-cancellable.
        guard releases != nil, !releasing, activeReleaseTask == nil else { return }
        let hostBox = WeakBox(self)
        let id = UUID()
        let releaseTask = Task { @MainActor in
            defer {
                if hostBox.value?.activeReleaseTask?.id == id {
                    hostBox.value?.activeReleaseTask = nil
                }
            }
            await Self.runUpdateReleases(hostBox)
        }
        activeReleaseTask = (id, releaseTask)
    }

    private func trackFrontTask(_ operation: @escaping @MainActor (WeakBox<HybridHost>) async -> Void) {
        let id = UUID()
        let bag = frontTasks
        let hostBox = WeakBox(self)
        let task = Task { @MainActor in
            defer { bag.remove(id) }
            guard !Task.isCancelled else { return }
            await operation(hostBox)
        }
        bag.insert(task, id: id)
    }

    private static func runUpdateReleases(_ hostBox: WeakBox<HybridHost>) async {
        guard !Task.isCancelled else { return }
        struct Context {
            let releases: Releases
            let site: HybridSite
            let mount: String
            let prepare: (inout URLRequest) -> Void
            let generation: UInt64
            let appBox: WeakBox<AppHost>
            let waiting: @MainActor () -> Int
        }
        let context: Context? = {
            guard let host = hostBox.value, let releases = host.releases, !host.releasing else { return nil }
            host.releasing = true
            let appBox = WeakBox(host.app)
            return Context(
                releases: releases,
                site: host.site,
                mount: host.mount,
                prepare: host.prepare,
                generation: host.accountGeneration,
                appBox: appBox,
                waiting: { appBox.value?.status.pending ?? 0 }
            )
        }()
        guard let context else { return }
        defer { hostBox.value?.releasing = false }
        func stillCurrent() -> Bool {
            guard !Task.isCancelled, let host = hostBox.value else { return false }
            return host.accountGeneration == context.generation
        }
        #if DEBUG
        // And what waits to be sent is counted in the Mac's database.
        if await Self.isDeveloping(context.appBox) { return }
        guard stillCurrent() else { return }
        #endif
        await context.site.heed(context.releases, mount: context.mount, prepare: context.prepare)
        guard stillCurrent() else { return }
        await context.site.retire(context.releases, mount: context.mount, prepare: context.prepare)
        guard stillCurrent() else { return }
        let result = await context.site.update(
            from: context.releases,
            mount: context.mount,
            prepare: context.prepare,
            waiting: context.waiting
        )
        guard stillCurrent() else { return }
        hostBox.value?.update = result
        guard !Task.isCancelled else { return }
        await context.releases.tell()
    }

    func refresh() async {
        await Self.runRefresh(WeakBox(self))
    }

    private static func runRefresh(_ hostBox: WeakBox<HybridHost>) async {
        guard !Task.isCancelled else { return }
        let initial: (store: HybridConfigStore, generation: UInt64)? = {
            guard let host = hostBox.value else { return nil }
            if let activeGeneration = host.readingGeneration {
                if activeGeneration != host.accountGeneration {
                    host.pendingRefreshGeneration = host.accountGeneration
                }
                return nil
            }
            let generation = host.accountGeneration
            host.readingGeneration = generation
            return (host.store, generation)
        }()
        guard var current = initial else { return }
        defer {
            if let host = hostBox.value {
                host.readingGeneration = nil
                host.pendingRefreshGeneration = nil
            }
        }
        while !Task.isCancelled {
            let storeBox = UncheckedTransfer(value: current.store)
            let fetched = await Self.fetchRaw(storeBox)
            guard !Task.isCancelled else { return }
            let next: (store: HybridConfigStore, generation: UInt64)? = {
                guard let host = hostBox.value else { return nil }
                if host.accountGeneration == current.generation {
                    if let fetched {
                        host.store.keep(fetched.body)
                        if fetched.config != host.config { host.show(fetched.config) }
                    }
                    return nil
                }
                guard host.pendingRefreshGeneration == host.accountGeneration else { return nil }
                host.pendingRefreshGeneration = nil
                let generation = host.accountGeneration
                host.readingGeneration = generation
                return (host.store, generation)
            }()
            guard let next else { return }
            current = next
        }
    }

    private nonisolated static func fetchRaw(
        _ storeBox: UncheckedTransfer<HybridConfigStore>
    ) async -> (config: HybridConfig, body: Data)? {
        guard !Task.isCancelled else { return nil }
        let waiter = AppHost.OneShotWaiter<UncheckedTransfer<(config: HybridConfig, body: Data)?>>()
        // `fetchRaw()` calls synchronous blocking `Transport.exchange`, so keep
        // it off Swift's cooperative thread pool.
        DispatchQueue.global(qos: .userInitiated).async {
            guard !waiter.isCancelled else { return }
            waiter.resolve(UncheckedTransfer(value: storeBox.value.fetchRaw()))
        }
        return await waiter.wait(cancellingWith: UncheckedTransfer(value: nil)).value
    }

    #if DEBUG
    nonisolated static func isDeveloping(_ app: WeakBox<AppHost>) async -> Bool {
        await app.value?.develops() == true
    }
    #endif
}

private struct UncheckedTransfer<Value>: @unchecked Sendable {
    let value: Value
}

final class WeakBox<Value: AnyObject>: @unchecked Sendable {
    weak var value: Value?

    init(_ value: Value?) {
        self.value = value
    }
}

final class FrontTaskBag: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var cancelled = false

    var count: Int { lock.withLock { tasks.count } }

    func snapshot() -> [Task<Void, Never>] {
        lock.withLock { Array(tasks.values) }
    }

    func insert(_ task: Task<Void, Never>, id: UUID) {
        let shouldCancel: Bool = lock.withLock {
            if cancelled { return true }
            tasks[id] = task
            return false
        }
        if shouldCancel {
            task.cancel()
        }
    }

    func remove(_ id: UUID) {
        lock.withLock {
            tasks[id] = nil
        }
    }

    func cancelAll() {
        let active: [Task<Void, Never>] = lock.withLock {
            cancelled = true
            let values = Array(tasks.values)
            tasks.removeAll()
            return values
        }
        for task in active {
            task.cancel()
        }
    }
}
