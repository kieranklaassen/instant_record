import Foundation

extension AppHost {
    // MARK: - Streaming

    // Follow the server's events while in front, from the database now open.
    // Called again when another database opens, which drops the request
    // held for the one that was left.
    func follow() {
        stream.stop()
        ensureFollowing()
    }

    func ensureFollowing() {
        guard !stream.isRunning else { return }
        #if DEBUG
        if Development.offline { return }
        #endif
        if inFront && engine.syncs && follows { stream.start(epoch: currentSyncEpoch()) }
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
            guard let encodedCursor = Self.queryValue(cursor),
                  let who = Self.who(position) else { return nil }
            return ("\(store.endpoint)/events?after=\(encodedCursor)\(who)", store, epoch)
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
            let targetEpoch = epoch ?? self.currentSyncEpoch()
            let heard = self.engine.call("stream", event)
            if heard == nil { self.report(epoch: targetEpoch) }
            if self.recordsChanged(epoch: targetEpoch) { self.draw(recordsChanged: true, epoch: targetEpoch) }
            // The event reset the database, which now starts over. Notices
            // went with the rows they were about.
            if heard?.hasSuffix(" bootstrap=needed") == true {
                self.loadNoticesIfNeeded(from: self.position(), epoch: targetEpoch)
                DispatchQueue.main.async {
                    guard self.isCurrentSyncEpoch(targetEpoch) else { return }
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
        let enqueued = thread.run {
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
                let effectiveEpoch = outcome.syncEpoch ?? syncEpoch
                self.ended(outcome, pagingToken: pagingToken, syncEpoch: effectiveEpoch)
                // A tap between the fetch and the hand-over changed what the
                // app wanted to send, or the server reset the database, which
                // then starts over. Either goes out with a pass of its own.
                if !outcome.stale, outcome.outdated {
                    DispatchQueue.main.async {
                        guard self.isCurrentSyncEpoch(effectiveEpoch) else { return }
                        self.schedule.request()
                    }
                }
            }
        }
        if !enqueued {
            ended(Outcome(stale: true), pagingToken: pagingToken, syncEpoch: currentSyncEpoch())
        }
    }

    /// One sync pass for `store`: ask the app what it will want, fetch that
    /// off this thread, then let the app sync against the answers alone.
    /// When a brand-new database needs a bootstrap and carries a schema
    /// fingerprint, try hydrating from a prebuilt SQLite shell via `ir_open`
    /// first, falling back seamlessly to `/bootstrap` on any miss or error.
    /// `then` runs on this thread when the pass has ended, or on `network` with
    /// a stale outcome if the engine thread stopped before the reply returned.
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
        var wanted: [(address: String, request: String, alias: String?)] = []
        if !push.isEmpty {
            let address = "\(store.endpoint)/mutations"
            wanted.append((address, "POST \(address)\n\(push)", nil))
        }
        if needsBootstrap {
            let address = "\(store.endpoint)/bootstrap"
            wanted.append((address, "GET \(address)\n", nil))
        } else {
            let rawCursor = position["cursor"] ?? "0"
            let rawAddress = "\(store.endpoint)/events?after=\(rawCursor)&window=0\(Self.rawWho(position))"
            let rawRequest = "GET \(rawAddress)\n"
            if let encodedCursor = Self.queryValue(rawCursor), let who = Self.who(position) {
                let address = "\(store.endpoint)/events?after=\(encodedCursor)&window=0\(who)"
                let request = "GET \(address)\n"
                wanted.append((address, request, rawRequest == request ? nil : rawRequest))
            } else {
                // Reject control characters in cursor or identity so sync fails closed as offline.
                wanted.append(("", rawRequest, nil))
            }
        }
        let requests = wanted
        network.async {
            var replies: [String: String] = [:]
            var outcome = Outcome()
            for (address, request, alias) in requests {
                let answer = HTTPHeader.isAddress(address)
                    ? (Self.withHeaders(request, store.headers).map(self.exchange) ?? Transport.offline)
                    : Transport.offline
                replies[request] = answer
                if let alias { replies[alias] = answer }
                let reply = Reply(answer)
                if reply.status == 0 {
                    outcome.offline = true
                    break
                }
                if !reply.ok, outcome.error == nil {
                    let asked = request.prefix { $0 != "\n" }.replacingOccurrences(of: store.endpoint, with: "")
                    outcome.error = String(localized: "Could not sync: \(asked) answered \(reply.status)")
                }
            }
            let fetchedReplies = replies
            let fetchedOutcome = outcome
            let enqueued = self.thread.run {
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
                if self.recordsChanged(epoch: syncEpoch) { self.draw(recordsChanged: true, epoch: syncEpoch) } else if !push.isEmpty { self.followWrites(epoch: syncEpoch) }
                let state = self.position()
                outcome.pending = Int(state["pending"] ?? "") ?? 0
                outcome.nextRelease = Self.releaseDelay(from: state)
                let reset = !needsBootstrap && synced != nil && state["bootstrap"] == "needed"
                // Notices went with the rows they were about.
                if reset { self.loadNoticesIfNeeded(from: state, epoch: syncEpoch) }
                outcome.outdated = (self.unanswered && !outcome.offline) || reset
                outcome.ok = synced != nil && !outcome.offline && outcome.error == nil
                then(outcome)
            }
            if !enqueued {
                then(Outcome(stale: true))
            }
        }
    }

    private func ended(_ outcome: Outcome, pagingToken: PagingToken, syncEpoch: UInt64) {
        let staleOnEngine = outcome.stale || !isCurrentSyncEpoch(syncEpoch)
        if !staleOnEngine {
            draw(recordsChanged: false, epoch: syncEpoch)
            if widgetsRetryNeeded, isCurrentSyncEpoch(syncEpoch) { drawDueWidgets() }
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
                if outcome.ok, outcome.error == nil, self.isCurrentPagingToken(pagingToken), self.paging.values.contains(.failed) {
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

    private static let queryValueAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func queryValue(_ value: String) -> String? {
        guard value.utf8.allSatisfy({ $0 >= 0x20 && $0 != 0x7F }) else { return nil }
        return value.addingPercentEncoding(withAllowedCharacters: queryValueAllowed)
    }

    // Whose events are asked for, when the app knows.
    private static func who(_ position: [String: String]) -> String? {
        let identity = position["identity"] ?? ""
        guard !identity.isEmpty else { return "" }
        guard let encoded = queryValue(identity) else { return nil }
        return "&identity=" + encoded
    }

    private static func rawWho(_ position: [String: String]) -> String {
        let identity = position["identity"] ?? ""
        return identity.isEmpty ? "" : "&identity=" + identity
    }

    static func releaseDelay(from state: [String: String]) -> TimeInterval? {
        guard let raw = state["next_release_ms"],
              let ms = Double(raw),
              ms.isFinite else { return nil }
        let seconds = ms / 1000.0
        guard seconds.isFinite else { return nil }
        return max(0, seconds)
    }

    // A screen that cannot be drawn keeps the last one that could, and the
    // reason is shown.
    func draw(recordsChanged: Bool? = nil, paged: PagingCompletion? = nil, epoch: UInt64? = nil) {
        if let epoch, !isCurrentSyncEpoch(epoch) {
            if let paged {
                DispatchQueue.main.async {
                    guard self.isCurrentPagingToken(paged.token) else { return }
                    self.paging[paged.key] = paged.failed ? .failed : nil
                }
            }
            return
        }
        let targetEpoch = epoch ?? currentSyncEpoch()
        if case .unavailable(let message) = databaseState {
            DispatchQueue.main.async {
                if let paged, self.isCurrentPagingToken(paged.token) {
                    self.paging[paged.key] = paged.failed ? .failed : nil
                }
                guard self.isCurrentSyncEpoch(targetEpoch) else { return }
                self.say(message)
            }
            return
        }
        let changed = recordsChanged ?? self.recordsChanged(epoch: targetEpoch)
        if changed {
            DispatchQueue.main.async {
                guard self.isCurrentSyncEpoch(targetEpoch) else { return }
                self.changed?()
            }
        }
        // An engine that keeps nothing on the phone does not say.
        if changed { widgetsChanged(epoch: targetEpoch) }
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
            guard self.isCurrentSyncEpoch(targetEpoch) else { return }
            let showing = self.showing
            var rootUpdated = false
            for (route, node) in rendered where showing.contains(route) && self.screens[route] != node {
                self.locals.declare(node, on: route)
                self.screens[route] = node
                if route == self.root { rootUpdated = true }
            }
            if rootUpdated { self.clearComingIfRootTabChanged() }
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
