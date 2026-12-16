import Foundation

extension AppHost {
    // MARK: - Paging

    /// Fetch the page a `more` element stands for and hand it to the app,
    /// which keeps it and says whether more lies below.
    public func loadMore(_ key: String, query: String) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.loadMore(key, query: query) }
            return
        }
        guard syncsWithServer, paging[key] != .loading else { return }
        let token = currentPagingToken()
        paging[key] = .loading
        thread.run {
            guard let epoch = self.currentSyncEpochIfPagingCurrent(token) else { return }
            guard let store = self.databaseState.store else {
                if let message = self.databaseState.unavailableMessage { self.report(message, epoch: epoch) }
                return self.paged(key, failed: true, token: token)
            }
            self.network.async {
                let recordsAddress = "\(store.endpoint)/records?\(query)"
                let answer = HTTPHeader.isAddress(recordsAddress)
                    ? (Self.withHeaders("GET \(recordsAddress)\n", store.headers).map(self.exchange) ?? Transport.offline)
                    : Transport.offline
                let reply = Reply(answer)
                self.thread.run {
                    guard let epoch = self.currentSyncEpochIfPagingCurrent(token) else { return }
                    guard self.databaseState == .open(store) else {
                        if let message = self.databaseState.unavailableMessage {
                            self.report(message, epoch: epoch)
                            self.paged(key, failed: true, token: token)
                        } else if self.databaseState == .closed {
                            self.paged(key, failed: true, token: token)
                        }
                        return
                    }
                    guard reply.ok else {
                        return self.paged(key, failed: true, token: token)
                    }
                    let input = Self.json(["key": key, "response": reply.body])
                    let kept = self.engine.call("history", input) != nil
                    if !kept { self.report(epoch: epoch) }
                    self.draw(paged: PagingCompletion(key: key, failed: !kept, token: token), epoch: epoch)
                }
            }
        }
    }

    func currentPagingToken() -> PagingToken {
        lock.withLock {
            PagingToken(generation: pagingFence.generation, storeEpoch: pagingFence.shownStoreEpoch)
        }
    }

    func isCurrentPagingToken(_ token: PagingToken) -> Bool {
        lock.withLock {
            pagingFence.generation == token.generation && pagingFence.storeEpoch == token.storeEpoch
        }
    }

    func currentSyncEpochIfPagingCurrent(_ token: PagingToken) -> UInt64? {
        lock.withLock {
            guard pagingFence.generation == token.generation,
                  pagingFence.storeEpoch == token.storeEpoch else { return nil }
            return syncEpoch
        }
    }

    func advancePagingStoreEpoch() -> UInt64 {
        lock.withLock {
            pagingFence.storeEpoch &+= 1
            return pagingFence.storeEpoch
        }
    }

    func finishPagingStoreSwitchOnMain(to storeEpoch: UInt64) {
        lock.withLock {
            pagingFence.generation &+= 1
            pagingFence.shownStoreEpoch = storeEpoch
        }
        if !paging.isEmpty { paging = [:] }
    }

    func resetAccountEpochsOnMain() {
        lock.withLock {
            syncEpoch &+= 1
            pagingFence.generation &+= 1
            activeComingToken = nil
            readyTokens.removeAll()
        }
        coming.clear()
        told.clear()
        if !paging.isEmpty { paging = [:] }
    }

    private func paged(_ key: String, failed: Bool, token: PagingToken) {
        DispatchQueue.main.async {
            guard self.isCurrentPagingToken(token) else { return }
            self.paging[key] = failed ? .failed : nil
        }
    }

    // MARK: - Sync, Store & Replace Epochs

    func currentSyncEpoch() -> UInt64 {
        lock.withLock { syncEpoch }
    }

    @discardableResult
    func advanceSyncEpoch() -> UInt64 {
        lock.withLock {
            syncEpoch &+= 1
            return syncEpoch
        }
    }

    func isCurrentSyncEpoch(_ epoch: UInt64) -> Bool {
        lock.withLock { syncEpoch == epoch }
    }

    func isCurrentSync(store: Store, epoch: UInt64) -> Bool {
        databaseState == .open(store) && isCurrentSyncEpoch(epoch)
    }

    @discardableResult
    func advanceReplaceGeneration() -> UInt64 {
        let (generation, previous): (UInt64, DispatchWorkItem?) = lock.withLock {
            replaceGeneration &+= 1
            let prior = leaveTimeout?.item
            leaveTimeout = nil
            return (replaceGeneration, prior)
        }
        previous?.cancel()
        return generation
    }

    func isCurrentReplaceGeneration(_ generation: UInt64) -> Bool {
        lock.withLock { replaceGeneration == generation }
    }

    func installLeaveTimeout(_ item: DispatchWorkItem, for generation: UInt64) -> Bool {
        let (installed, previous): (Bool, DispatchWorkItem?) = lock.withLock {
            guard replaceGeneration == generation else { return (false, nil) }
            let prior = leaveTimeout?.item
            leaveTimeout = (generation: generation, item: item)
            return (true, prior)
        }
        previous?.cancel()
        return installed
    }

    func cancelLeaveTimeout(for generation: UInt64) {
        let pending: DispatchWorkItem? = lock.withLock {
            guard leaveTimeout?.generation == generation else { return nil }
            let item = leaveTimeout?.item
            leaveTimeout = nil
            return item
        }
        pending?.cancel()
    }

    func currentStoreEpoch() -> UInt64 {
        lock.withLock { storeEpoch }
    }

    func advanceStoreEpoch() {
        let superseded: [Task<Void, Never>] = lock.withLock {
            storeEpoch &+= 1
            return drainSupersededNativeTasksLocked()
        }
        for task in superseded { task.cancel() }
    }

    func advanceStoreTransitionEpochs() {
        let superseded: [Task<Void, Never>] = lock.withLock {
            storeEpoch &+= 1
            syncEpoch &+= 1
            return drainSupersededNativeTasksLocked()
        }
        for task in superseded { task.cancel() }
    }

    func isCurrentStoreEpoch(_ epoch: UInt64) -> Bool {
        lock.withLock { storeEpoch == epoch }
    }

    // MARK: - Native Tasks

    var activeNativeTaskCount: Int {
        lock.withLock { nativeTasks.count }
    }

    func reserveNativeTask() -> UUID {
        lock.withLock {
            let id = UUID()
            nativeTasks[id] = NativeTaskEntry(task: nil, storeEpoch: nil)
            return id
        }
    }

    func attachNativeTask(_ task: Task<Void, Never>, id: UUID) {
        let shouldCancel = lock.withLock { () -> Bool in
            guard var entry = nativeTasks[id] else { return true }
            entry.task = task
            nativeTasks[id] = entry
            return false
        }
        if shouldCancel {
            task.cancel()
        }
    }

    func bindNativeTaskStoreEpoch(_ id: UUID) -> UInt64? {
        lock.withLock {
            guard var entry = nativeTasks[id] else { return nil }
            entry.storeEpoch = storeEpoch
            nativeTasks[id] = entry
            return storeEpoch
        }
    }

    func finishNativeTask(_ id: UUID) {
        lock.withLock {
            _ = nativeTasks.removeValue(forKey: id)
        }
    }

    private func drainSupersededNativeTasksLocked() -> [Task<Void, Never>] {
        guard !nativeTasks.isEmpty else { return [] }
        let staleIDs = nativeTasks.compactMap { id, entry -> UUID? in
            guard let boundEpoch = entry.storeEpoch, boundEpoch != storeEpoch else { return nil }
            return id
        }
        guard !staleIDs.isEmpty else { return [] }
        return staleIDs.compactMap { nativeTasks.removeValue(forKey: $0)?.task }
    }

    // MARK: - Store Publication Fence

    func commitStorePublication(
        another: Bool,
        recovered: Bool,
        clearRecovered: Bool = false,
        storeReset: Bool,
        pagingStoreEpoch: UInt64?
    ) -> UInt64 {
        lock.withLock {
            storePublicationFence.generation &+= 1
            if another { storePublicationFence.unappliedAnother = true }
            if clearRecovered {
                storePublicationFence.unappliedRecovered = false
            } else if recovered {
                storePublicationFence.unappliedRecovered = true
            }
            if storeReset { storePublicationFence.unappliedStoreReset = true }
            if let pagingStoreEpoch { storePublicationFence.unappliedPagingStoreEpoch = pagingStoreEpoch }
            return storePublicationFence.generation
        }
    }

    func consumeStorePublication(_ generation: UInt64) -> StorePublication? {
        lock.withLock {
            guard storePublicationFence.generation == generation else { return nil }
            let publication = StorePublication(
                another: storePublicationFence.unappliedAnother,
                recovered: storePublicationFence.unappliedRecovered,
                storeReset: storePublicationFence.unappliedStoreReset,
                pagingStoreEpoch: storePublicationFence.unappliedPagingStoreEpoch
            )
            storePublicationFence.unappliedAnother = false
            storePublicationFence.unappliedRecovered = false
            storePublicationFence.unappliedStoreReset = false
            storePublicationFence.unappliedPagingStoreEpoch = nil
            return publication
        }
    }
}
