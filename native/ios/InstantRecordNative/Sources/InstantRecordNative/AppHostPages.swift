import Foundation
import os

extension AppHost {
    // On the engine's thread.
    func lent(to client: DatabaseLender.ClientHandle?) {
        let epoch = currentSyncEpoch()
        draw(recordsChanged: false, epoch: epoch)
        widgetsChanged(epoch: epoch)
        DispatchQueue.main.async {
            guard self.isCurrentSyncEpoch(epoch) else { return }
            self.shared?(client?.resolve())
            self.schedule.request()
        }
    }

    /// Whether a release may use this app's database: its schema, and the way
    /// records are kept in it, are the library's own.
    func shares(_ list: Releases.List) async -> Bool {
        guard let wanted = list.database, engine.syncs else { return false }
        return await onThread {
            guard self.databaseState.store != nil, self.lender.able(), let plan = self.engine.call("sync_plan", "").flatMap(Self.object),
                  let schema = plan["fingerprint"] as? String, !schema.isEmpty else { return false }
            return wanted == "\(Releases.database)-\(schema)"
        }
    }

    /// A copy of the database lent to a release that is tried, and what to
    /// call when it has been.
    func trial() async -> (lender: DatabaseLender, done: () -> Void)? {
        // Of an app that was ended while it tried one.
        let temporary = FileManager.default.temporaryDirectory
        for old in (try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: [.creationDateKey])) ?? [] where old.lastPathComponent.hasPrefix("instant-record-trial-") {
            let made = (try? old.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if made < Date(timeIntervalSinceNow: -3600) { try? FileManager.default.removeItem(at: old) }
        }
        let folder = temporary.appending(path: "instant-record-trial-\(UUID().uuidString)")
        let copy = folder.appending(path: "trial.sqlite3").path
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard await lender.copy(to: copy) else {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        let over = OSAllocatedUnfairLock(initialState: false)
        let trial = DatabaseLender(run: thread.run, path: { over.withLock { $0 } ? nil : copy }, open: { [weak self] path in self?.engine.pages(of: path) })
        return (trial, { [thread] in
            let first = over.withLock { already -> Bool in
                guard !already else { return false }
                already = true
                return true
            }
            guard first else { return }
            trial.close()
            let enqueued = thread.run {
                trial.letGo()
                try? FileManager.default.removeItem(at: folder)
            }
            if !enqueued {
                thread.wait()
                trial.letGo()
                try? FileManager.default.removeItem(at: folder)
            }
        })
    }

    /// One pass for a release's page, and how it went. The library syncs the
    /// database they share, and the page does not.
    @MainActor
    func passed() async -> [String: Any] {
        guard syncsWithServer else { return ["pending": 0, "offline": false, "failed": false] }
        await refresh()
        return ["pending": status.pending, "offline": status.offline, "failed": !status.syncError.isEmpty]
    }

    /// The pages the library draws, "VERB /path/:param" a line.
    /// Nil when the app could not say.
    func routes() async -> String? {
        await onThread {
            let epoch = self.currentSyncEpoch()
            if case .unavailable(let message) = self.databaseState {
                self.report(message, epoch: epoch)
                return nil
            }
            return self.engine.call("routes", "")
        }
    }

    /// One request through the app's own router, controllers and views.
    /// `database` is the one the page that asks was drawn from, when that is
    /// known: another account's is not written to.
    func page(_ request: String, of database: String? = nil) async -> HTTPText.Reply? {
        let reading = request.hasPrefix("GET ") || request.hasPrefix("HEAD ")
        let outcome: (text: String?, trouble: String??, shouldSync: Bool, epoch: UInt64) = await onThread {
            let epoch = self.currentSyncEpoch()
            if case .unavailable(let message) = self.databaseState {
                self.report(message, epoch: epoch)
                return (nil, nil, false, epoch)
            }
            if self.left(database) { return (nil, nil, false, epoch) }
            let text = self.engine.call("request", request)
            if text == nil { self.report(epoch: epoch) } else if !reading { self.draw(epoch: epoch) }
            #if DEBUG
            let trouble: String?? = self.developing ? .some(text == nil ? self.engine.error() : nil) : nil
            #else
            let trouble: String?? = nil
            #endif
            if reading, let text {
                let page = String(request.prefix { !$0.isNewline })
                if WriteForm.shown(in: text) { self.pagesUnsettled[page] = 5 } else { self.pagesUnsettled[page] = nil }
            }
            return (text, trouble, !reading && text != nil, epoch)
        }
        #if DEBUG
        let trouble = outcome.trouble
        #else
        let trouble: String?? = nil
        #endif
        if trouble != nil || outcome.shouldSync {
            await MainActor.run {
                guard self.isCurrentSyncEpoch(outcome.epoch) else { return }
                #if DEBUG
                if let trouble { self.pageTrouble = trouble }
                #endif
                if outcome.shouldSync { self.schedule.request() }
            }
        }
        return outcome.text.flatMap(HTTPText.reply)
    }

    // Engine's thread.
    func followWrites(epoch: UInt64? = nil) {
        // What a release's pages show of writes is not known here.
        guard !pagesUnsettled.isEmpty || lender.database != nil else { return }
        if let epoch, !isCurrentSyncEpoch(epoch) { return }
        pagesUnsettled = pagesUnsettled.compactMapValues { $0 > 1 ? $0 - 1 : nil }
        let targetEpoch = epoch ?? currentSyncEpoch()
        DispatchQueue.main.async {
            guard self.isCurrentSyncEpoch(targetEpoch) else { return }
            self.changed?()
        }
    }

    // Whether `database`, when it is given, is not the one now open.
    // Engine's thread.
    func left(_ database: String?) -> Bool {
        guard let database else { return false }
        return databaseState.store?.database != database
    }
}
