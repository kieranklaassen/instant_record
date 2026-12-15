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
            guard self.isCurrentPagingToken(token) else { return }
            guard let store = self.databaseState.store else {
                if let message = self.databaseState.unavailableMessage { self.report(message) }
                return self.paged(key, failed: true, token: token)
            }
            self.network.async {
                let recordsAddress = "\(store.endpoint)/records?\(query)"
                let answer = HTTPHeader.isAddress(recordsAddress)
                    ? (Self.withHeaders("GET \(recordsAddress)\n", store.headers).map(self.exchange) ?? Transport.offline)
                    : Transport.offline
                let reply = Reply(answer)
                self.thread.run {
                    guard self.isCurrentPagingToken(token) else { return }
                    guard self.databaseState == .open(store) else {
                        if let message = self.databaseState.unavailableMessage {
                            self.report(message)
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
                    if !kept { self.report() }
                    self.draw(paged: PagingCompletion(key: key, failed: !kept, token: token))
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

    func resetPagingOnMain() {
        lock.withLock {
            pagingFence.generation &+= 1
        }
        if !paging.isEmpty { paging = [:] }
    }

    private func paged(_ key: String, failed: Bool, token: PagingToken) {
        DispatchQueue.main.async {
            guard self.isCurrentPagingToken(token) else { return }
            self.paging[key] = failed ? .failed : nil
        }
    }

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

    // MARK: - Streaming

    // Follow the server's events while in front, from the database now open.
    // Called again when another database opens, which drops the request
    // held for the one that was left.
    func follow() {
        stream.stop()
        #if DEBUG
        if Development.offline { return }
        #endif
        if inFront && engine.syncs && follows { stream.start() }
    }

    // Where the stream client should ask, from the app's present cursor, the
    // database that address belongs to, and the sync epoch fencing it.
    func streamAddress() async -> (address: String, store: Store, epoch: UInt64)? {
        await onThread {
            guard let store = self.databaseState.store else { return nil }
            let epoch = self.currentSyncEpoch()
            let position = self.position()
            guard let cursor = position["cursor"], position["bootstrap"] == "ready" else { return nil }
            guard self.isCurrentSync(store: store, epoch: epoch) else { return nil }
            return ("\(store.endpoint)/events?after=\(cursor)\(Self.who(position))", store, epoch)
        }
    }

    // One event from the server, handed to the app. The screens are drawn
    // again when it says records changed. An event read for a database or
    // sync epoch that has since been superseded is dropped.
    func feed(_ event: String, from store: Store, epoch: UInt64? = nil) async {
        await onThread {
            if let epoch {
                guard self.isCurrentSync(store: store, epoch: epoch) else { return }
            } else {
                guard self.databaseState == .open(store) else { return }
            }
            let heard = self.engine.call("stream", event)
            if heard == nil { self.report() }
            if self.recordsChanged() { self.draw(recordsChanged: true) }
            // The event reset the database, which now starts over. Notices
            // went with the rows they were about.
            if heard?.hasSuffix(" bootstrap=needed") == true {
                self.loadNoticesIfNeeded(from: self.position())
                DispatchQueue.main.async {
                    if let epoch {
                        guard self.isCurrentSyncEpoch(epoch) else { return }
                    }
                    self.schedule.request()
                }
            }
        }
    }

    // MARK: - Sync Loop (Engine Thread)

    // The schedule starts a pass on the main thread.
    func pass() {
        let pagingToken = currentPagingToken()
        passing += refreshing
        refreshing = []
        thread.run {
            let syncEpoch = self.currentSyncEpoch()
            if case .unavailable(let message) = self.databaseState {
                return self.ended(Outcome(ok: true, error: message), pagingToken: pagingToken, syncEpoch: syncEpoch)
            }
            guard self.engine.syncs, self.syncsWithServer else {
                // Nothing can sync. Say the pass ended, or the schedule
                // would wait for it and never start another.
                return self.ended(Outcome(ok: true), pagingToken: pagingToken, syncEpoch: syncEpoch)
            }
            guard let store = self.databaseState.store else {
                // No database is open to sync. Release the schedule without backoff
                // or clobbering UI state, so any queued pass runs once a store opens.
                return self.ended(Outcome(stale: true), pagingToken: pagingToken, syncEpoch: syncEpoch)
            }
            self.run(store, syncEpoch: syncEpoch) { outcome in
                self.ended(outcome, pagingToken: pagingToken, syncEpoch: syncEpoch)
                // A tap between the fetch and the hand-over changed what the
                // app wanted to send, or the server reset the database, which
                // then starts over. Either goes out with a pass of its own.
                if !outcome.stale, outcome.outdated {
                    DispatchQueue.main.async {
                        guard self.isCurrentSyncEpoch(syncEpoch) else { return }
                        self.schedule.request()
                    }
                }
            }
        }
    }

    /// One sync pass for `store`: ask the app what it will want, fetch that
    /// off this thread, then let the app sync against the answers alone.
    /// When a brand-new database needs a bootstrap and carries a schema
    /// fingerprint, try hydrating from a prebuilt SQLite shell via `ir_open`
    /// first, falling back seamlessly to `/bootstrap` on any miss or error.
    /// `then` runs on this thread when the pass has ended.
    func run(_ store: Store, allowShell: Bool = true, syncEpoch: UInt64? = nil, then: @escaping @Sendable (Outcome) -> Void) {
        let syncEpoch = syncEpoch ?? currentSyncEpoch()
        guard isCurrentSync(store: store, epoch: syncEpoch) else {
            return then(Outcome(stale: true))
        }
        guard let plan = engine.call("sync_plan", "").flatMap(Self.object) else {
            return then(Outcome(pending: pending(), error: engine.error(), nextRelease: nextRelease()))
        }
        let push = (plan["push"] as? String) ?? ""
        let needsBootstrap = plan["bootstrap"] as? Bool == true
        let planFingerprint = (plan["fingerprint"] as? String) ?? ""
        let fingerprint = planFingerprint.isEmpty ? shellFingerprint : planFingerprint
        // A file that was reset starts over in place: what else it holds stays.
        let wasReset = plan["reset"] as? Bool == true
        var shell = allowShell && needsBootstrap && !wasReset && push.isEmpty && !fingerprint.isEmpty
        #if DEBUG
        // It would be a file of the phone's, and the database is on the Mac.
        if developing { shell = false }
        #endif
        if shell {
            return hydrateFromShell(store, fingerprint: fingerprint, syncEpoch: syncEpoch, then: then)
        }
        let position = position()
        var wanted: [(address: String, request: String)] = []
        if !push.isEmpty {
            let address = "\(store.endpoint)/mutations"
            wanted.append((address, "POST \(address)\n\(push)"))
        }
        if needsBootstrap {
            let address = "\(store.endpoint)/bootstrap"
            wanted.append((address, "GET \(address)\n"))
        } else {
            let address = "\(store.endpoint)/events?after=\(position["cursor"] ?? "0")&window=0\(Self.who(position))"
            wanted.append((address, "GET \(address)\n"))
        }
        let requests = wanted
        network.async {
            var replies: [String: String] = [:]
            var outcome = Outcome()
            for (address, request) in requests {
                let answer = HTTPHeader.isAddress(address)
                    ? (Self.withHeaders(request, store.headers).map(self.exchange) ?? Transport.offline)
                    : Transport.offline
                replies[request] = answer
                let reply = Reply(answer)
                if reply.status == 0 {
                    outcome.offline = true
                    break
                }
                if !reply.ok, outcome.error == nil {
                    outcome.error = "Could not sync: \(request.prefix { $0 != "\n" }.replacingOccurrences(of: store.endpoint, with: "")) answered \(reply.status)"
                }
            }
            let fetchedReplies = replies
            let fetchedOutcome = outcome
            self.thread.run {
                // The database may have been changed for another while the
                // answers were fetched. They are not this one's.
                guard self.isCurrentSync(store: store, epoch: syncEpoch) else {
                    return then(Outcome(stale: true))
                }
                var outcome = fetchedOutcome
                self.prepared = fetchedReplies
                self.unanswered = false
                let synced = self.engine.call("sync", store.endpoint)
                self.prepared = nil
                if synced == nil { outcome.error = self.engine.error() }
                if self.recordsChanged() { self.draw(recordsChanged: true) } else if !push.isEmpty { self.followWrites() }
                let state = self.position()
                outcome.pending = Int(state["pending"] ?? "") ?? 0
                outcome.nextRelease = Self.releaseDelay(from: state)
                let reset = !needsBootstrap && synced != nil && state["bootstrap"] == "needed"
                // Notices went with the rows they were about.
                if reset { self.loadNoticesIfNeeded(from: state) }
                outcome.outdated = (self.unanswered && !outcome.offline) || reset
                outcome.ok = synced != nil && !outcome.offline && outcome.error == nil
                then(outcome)
            }
        }
    }

    private func ended(_ outcome: Outcome, pagingToken: PagingToken, syncEpoch: UInt64) {
        let staleOnEngine = outcome.stale || !isCurrentSyncEpoch(syncEpoch)
        if !staleOnEngine {
            draw()
            if widgetsRetryNeeded { drawDueWidgets() }
        }
        DispatchQueue.main.async {
            let stale = staleOnEngine || !self.isCurrentSyncEpoch(syncEpoch)
            let waiting = self.passing
            self.passing = []
            if stale {
                self.schedule.finished(ok: true, pending: 0, nextRelease: nil)
            } else {
                self.fetchingFirst = false
                self.status.pending = outcome.pending
                self.status.offline = outcome.offline
                if let error = outcome.error { self.status.syncError = error } else if outcome.ok { self.status.syncError = "" }
                // The server answers again, so a page that could not be had is asked
                // for once its place is on show.
                if outcome.ok, self.isCurrentPagingToken(pagingToken), self.paging.values.contains(.failed) {
                    self.paging = self.paging.filter { $0.value != .failed }
                }
                self.schedule.finished(ok: outcome.ok, pending: outcome.pending, nextRelease: outcome.nextRelease)
            }
            waiting.forEach { $0.resume() }
        }
    }

    // MARK: - Engine Position & Screen Drawing

    /// The app's own account of where it is: cursor, pending, bootstrap, identity.
    func position() -> [String: String] {
        guard databaseState.unavailableMessage == nil else { return [:] }
        var fields: [String: String] = [:]
        for field in (engine.call("cursor", "") ?? "").split(separator: " ") {
            let pair = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2 { fields[String(pair[0])] = String(pair[1]) }
        }
        return fields
    }

    /// Where a database just opened is, and whether its first sync is to come.
    func opened() -> (position: [String: String], first: Bool) {
        let position = engine.syncs ? position() : [:]
        return (position, syncsWithServer && position["bootstrap"] == "needed")
    }

    func pending() -> Int {
        Int(position()["pending"] ?? "") ?? 0
    }

    func nextRelease() -> TimeInterval? {
        Self.releaseDelay(from: position())
    }

    // Whose events are asked for, when the app knows.
    private static func who(_ position: [String: String]) -> String {
        let identity = position["identity"] ?? ""
        return identity.isEmpty ? "" : "&identity=" + identity
    }

    private static func releaseDelay(from state: [String: String]) -> TimeInterval? {
        guard let raw = state["next_release_ms"], let ms = Double(raw) else { return nil }
        return max(0, ms / 1000.0)
    }

    // A screen that cannot be drawn keeps the last one that could, and the
    // reason is shown.
    func draw(recordsChanged: Bool? = nil, paged: PagingCompletion? = nil) {
        let epoch = currentSyncEpoch()
        if case .unavailable(let message) = databaseState {
            DispatchQueue.main.async {
                if let paged, self.isCurrentPagingToken(paged.token) {
                    self.paging[paged.key] = paged.failed ? .failed : nil
                }
                guard self.isCurrentSyncEpoch(epoch) else { return }
                self.say(message)
            }
            return
        }
        let changed = recordsChanged ?? self.recordsChanged()
        if changed {
            DispatchQueue.main.async {
                guard self.isCurrentSyncEpoch(epoch) else { return }
                self.changed?()
            }
        }
        // An engine that keeps nothing on the phone does not say.
        if changed { widgetsChanged() }
        let routes = lock.withLock { visible }
        var drawn: [Route: Node] = [:]
        var problem: String?
        for route in routes {
            guard let json = engine.call("render", route.input()) else {
                problem = engine.error()
                continue
            }
            if let node = try? Node(json: json) { drawn[route] = node } else { problem = "The screen \(route.screen) could not be read." }
        }
        let rendered = drawn
        let renderProblem = problem
        DispatchQueue.main.async {
            if let paged, self.isCurrentPagingToken(paged.token) {
                self.paging[paged.key] = paged.failed ? .failed : nil
            }
            guard self.isCurrentSyncEpoch(epoch) else { return }
            let showing = self.showing
            for (route, node) in rendered where showing.contains(route) && self.screens[route] != node {
                self.locals.declare(node, on: route)
                self.screens[route] = node
            }
            #if DEBUG
            if self.developing {
                if self.screenTrouble != renderProblem { self.screenTrouble = renderProblem }
                return
            }
            #endif
            if let renderProblem {
                self.status.error = renderProblem
                self.undrawn = true
            } else if self.undrawn {
                self.status.error = ""
                self.undrawn = false
            }
        }
    }
}
