import Foundation
import os

extension AppHost {
    // MARK: - Lifecycle

    /// Open the database, draw from it, then sync. The first screen does not
    /// wait for the network.
    public func start() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.start() }
            return
        }
        let store = store(root)
        _ = advanceReplaceGeneration()
        clearReadyState()
        #if DEBUG
        (engine as? DevelopmentEngine)?.heard = { [weak self] in self?.heard($0) }
        #endif
        thread.run {
            // During a pass the app is answered from what was fetched for it,
            // and anything else is "offline": the network is never asked here.
            self.engine.onExchange { [weak host = self] request in
                guard let host else { return Transport.offline }
                if let answer = host.prepared?[request] { return answer }
                host.unanswered = true
                return Transport.offline
            }
            let previousState = self.databaseState
            let booted = self.engine.boot(database: store.database)
            let pagingStoreEpoch: UInt64?
            let bootError: String?
            if booted {
                self.databaseState = .open(store)
                self.clearRetainedStagedShell()
                if previousState != .open(store) {
                    self.advanceStoreTransitionEpochs()
                }
                if previousState != .closed && previousState != .open(store) {
                    pagingStoreEpoch = self.advancePagingStoreEpoch()
                } else {
                    pagingStoreEpoch = nil
                }
                bootError = nil
            } else {
                if previousState != .closed {
                    self.advanceStoreTransitionEpochs()
                    pagingStoreEpoch = self.advancePagingStoreEpoch()
                } else {
                    pagingStoreEpoch = nil
                }
                self.databaseState = .closed
                bootError = self.engine.error()
            }
            let epoch = self.currentSyncEpoch()
            let (pos, first) = self.opened()
            let pending = Int(pos["pending"] ?? "") ?? 0
            let notices = self.readNotices(from: pos)
            let storeOpened = booted && previousState != .open(store)
            let recovered = booted && previousState.unavailableMessage != nil
            let publication = self.commitStorePublication(
                another: false,
                recovered: recovered,
                clearRecovered: !booted,
                storeReset: storeOpened,
                pagingStoreEpoch: pagingStoreEpoch
            )
            DispatchQueue.main.async {
                guard let applied = self.consumeStorePublication(publication) else { return }
                self.applyStoreSwitchOnMain(applied, pending: pending)
                if let notices { self.notices = notices }
                self.fetchingFirst = first
                if !booted {
                    self.stream.stop()
                } else if applied.recovered || applied.pagingStoreEpoch != nil || applied.another {
                    if self.stream.runningEpoch != self.currentSyncEpoch() {
                        self.follow()
                    }
                } else if applied.storeReset {
                    self.ensureFollowing()
                }
            }
            if let bootError { self.report(bootError, epoch: epoch) }
            self.draw(recordsChanged: false, epoch: epoch)
            self.widgetsChanged(epoch: epoch)
        }
        schedule.request()
    }

    /// Sync soon. Requests made close together run as one pass.
    public func sync() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.sync() }
            return
        }
        schedule.request()
    }

    /// The app came to the front, or left it. In front it syncs at once and
    /// follows the server's events, which is how changes from elsewhere arrive.
    public func front(_ on: Bool) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.front(on) }
            return
        }
        guard on != inFront else { return }
        schedule.front(on)
        inFront = on
        if !on {
            releaseQueuedRefreshWaiters()
        }
        follow()
        // iOS may stop the app before they are due.
        if !on {
            drawWidgets()
            // iOS lets the app finish that before it is put away.
            #if os(iOS)
            ProcessInfo.processInfo.performExpiringActivity(withReason: "Drawing widgets") { [thread] expired in
                if !expired { thread.wait() }
            }
            #endif
        }
    }

    /// Someone else is asking from now on: a person signed in, or out. The
    /// stream that is open was asked for as the last one, so it is asked for
    /// again, and the app syncs. What was typed and not sent is dropped, since
    /// it was the last one's. Call it once `prepare` gives what the new one
    /// sends.
    public func askerChanged() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.askerChanged() }
            return
        }
        resetAccountEpochsOnMain()
        typed = [:]
        MainActor.assumeIsolated { Code.clearCache() }
        follow()
        schedule.request()
    }

    /// A pull on a list: sync now, and return when that pass has ended and
    /// the screens have been drawn again. A pass that is running already was
    /// asked for with less, so the one after it is waited for. Returns early
    /// if the calling task is cancelled or if `front(false)` is called before
    /// the pass starts (an awaiting `refresh()` retains `self`, so releasing
    /// external references will not unblock it, though `deinit` defensively
    /// drains any remaining waiters).
    @MainActor
    public func refresh() async {
        guard !Task.isCancelled else { return }
        let waiter = RefreshWaiter()
        refreshing.append(waiter)
        schedule.now()
        defer { removeRefreshWaiter(waiter) }
        await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                waiter.attach(done)
            }
        } onCancel: {
            waiter.resume()
        }
    }

    private func releaseQueuedRefreshWaiters() {
        let waiting = refreshing
        refreshing = []
        for waiter in waiting { waiter.resume() }
    }

    @MainActor
    private func removeRefreshWaiter(_ waiter: RefreshWaiter) {
        refreshing.removeAll { $0 === waiter }
        passing.removeAll { $0 === waiter }
    }

    // MARK: - Store Switching

    /// Put another screen in the first one's place, as choosing another
    /// account does. Its data may live in another database, which is opened
    /// and drawn at once from what is on the phone: no network stands
    /// between the tap and the rows. It syncs afterwards, as any pass does.
    ///
    /// Writes still waiting in the database being left get one pass first,
    /// for at most `leaveWithin` seconds. Whatever comes of it the switch
    /// happens, and what did not go out stays in that file until it is
    /// opened again.
    public func replace(with route: Route) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.replace(with: route) }
            return
        }
        let next = store(route)
        let generation = advanceReplaceGeneration()
        clearReadyState()
        thread.run { [weak self] in
            guard let self, self.isCurrentReplaceGeneration(generation) else { return }
            let leaving = self.databaseState.store
            if leaving?.database == next.database || !self.engine.syncs {
                let another = leaving?.database != next.database
                let storeChanged = leaving != next
                let recovered = self.databaseState.unavailableMessage != nil
                self.databaseState = .open(next)
                self.clearRetainedStagedShell()
                if storeChanged {
                    self.advanceStoreTransitionEpochs()
                }
                let pagingStoreEpoch = storeChanged ? self.advancePagingStoreEpoch() : nil
                return self.arrive(at: route, another: another, recovered: recovered, pagingStoreEpoch: pagingStoreEpoch)
            }
            let switched = OSAllocatedUnfairLock(initialState: false)
            let change: @Sendable () -> Void = { [weak self] in
                guard let self, self.isCurrentReplaceGeneration(generation) else { return }
                guard switched.withLock({ done -> Bool in
                    guard !done else { return false }
                    done = true
                    return true
                }) else { return }
                let epoch = self.currentSyncEpoch()
                self.cancelLeaveTimeout(for: generation)
                self.lender.letGo()
                if self.engine.open(database: next.database) {
                    let recovered = self.databaseState.unavailableMessage != nil
                    self.databaseState = .open(next)
                    self.clearRetainedStagedShell()
                    self.advanceStoreTransitionEpochs()
                    let pagingStoreEpoch = self.advancePagingStoreEpoch()
                    self.arrive(at: route, another: true, recovered: recovered, pagingStoreEpoch: pagingStoreEpoch)
                } else if let unavailable = self.databaseState.unavailableMessage {
                    self.report(unavailable, epoch: epoch)
                } else {
                    // The app has gone back to the database it had, so the
                    // screen stays where it was.
                    self.report(epoch: epoch)
                }
            }
            guard self.syncsWithServer, let leaving, self.pending() > 0 else { return change() }
            self.run(leaving) { [weak self] _ in
                guard let self else { return }
                guard Thread.current === self.thread else {
                    self.cancelLeaveTimeout(for: generation)
                    return
                }
                change()
            }
            guard !switched.withLock({ $0 }) else { return }
            let timeout = DispatchWorkItem { [weak self] in
                guard let self, self.isCurrentReplaceGeneration(generation) else { return }
                self.thread.run(change)
            }
            guard self.installLeaveTimeout(timeout, for: generation) else { return }
            self.network.asyncAfter(deadline: .now() + self.leaveWithin, execute: timeout)
        }
    }

    // On the engine's thread. Nil when it cannot be drawn.
    func described(_ route: Route) -> Node? {
        engine.call("render", route.input()).flatMap { try? Node(json: $0) }
    }

    // The first screen changes. It is drawn here, on the engine's thread,
    // from the database now open, and shown together with the change, so
    // its rows are on screen before anything is fetched. Only a database
    // that has never synced has nothing to show yet.
    private func arrive(at route: Route, another: Bool, recovered: Bool = false, pagingStoreEpoch: UInt64? = nil) {
        let drawn = described(route)
        let (pos, first) = opened()
        let pending = Int(pos["pending"] ?? "") ?? 0
        let notices = readNotices(from: pos)
        if another {
            pagesUnsettled = [:]
            // What another account's widgets showed goes at once.
            widgetsDue = false
            widgetsRetryNeeded = false
            let widgets = self.widgets
            if widgets?.forget() == true {
                widgets?.snapshots.give(to: databaseState.store?.database ?? "")
            }
            widgetsChanged()
        }
        let publication = commitStorePublication(
            another: another,
            recovered: recovered,
            storeReset: pagingStoreEpoch != nil,
            pagingStoreEpoch: pagingStoreEpoch
        )
        DispatchQueue.main.async {
            guard let applied = self.consumeStorePublication(publication) else { return }
            self.clearReadyState()
            self.applyStoreSwitchOnMain(applied, pending: pending)
            if let notices { self.notices = notices }
            let fresh = applied.another || self.root != route
            self.root = route
            self.switched?()
            // Also when its first screen could not be drawn.
            if applied.another {
                self.typed = [:]
                self.locals.forget(except: [])
            }
            if fresh { self.locals.forget(route) }
            if let drawn {
                self.locals.declare(drawn, on: route)
                self.screens[route] = drawn
            }
            self.fetchingFirst = first
            self.sheet = nil
            self.path = []
            self.follow()
            self.schedule.now()
        }
    }

    private func applyStoreSwitchOnMain(_ applied: StorePublication, pending: Int) {
        if let pagingStoreEpoch = applied.pagingStoreEpoch {
            finishPagingStoreSwitchOnMain(to: pagingStoreEpoch)
        }
        if applied.another || applied.storeReset || applied.pagingStoreEpoch != nil {
            clearReadyState()
            MainActor.assumeIsolated { Code.clearCache() }
        }
        if applied.storeReset {
            status.pending = pending
            status.offline = false
            status.syncError = ""
            schedule.resetBackoff()
        }
        if applied.recovered {
            status.error = ""
            status.syncError = ""
            undrawn = false
        }
    }
}
