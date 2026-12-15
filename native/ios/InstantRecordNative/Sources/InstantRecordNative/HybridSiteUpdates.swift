import Foundation
import WebKit

extension HybridSite {
    private func activateOpening(
        _ release: (folder: URL, list: Releases.List),
        before: URL?,
        shares: Bool,
        releases: Releases,
        epoch: Epoch
    ) {
        turn(to: release, before: before, shares: shares)
        opening = releases
        openingRelease = OpeningRelease(
            number: release.list.number,
            localID: epoch.localID,
            shares: shares,
            accountGeneration: epoch.accountGeneration
        )
    }

    /// The release in use at launch, watched until a page of it has opened.
    func start(with releases: Releases) async {
        guard !Task.isCancelled else { return }
        let epoch = captureEpoch()
        if switched, let current = await releases.current(), !(await releases.sharers().contains(current.list.number)) {
            return
        }
        guard !Task.isCancelled, isCurrent(epoch), let release = await releases.start() else { return }
        guard !Task.isCancelled, isCurrent(epoch) else {
            await releases.left()
            return
        }
        // One goes on as it was taken into use: with the phone's database, or
        // with one of its own, in which writes may wait.
        let isSharer = await releases.sharers().contains(release.list.number)
        guard !Task.isCancelled, isCurrent(epoch) else {
            await releases.left()
            return
        }
        guard isSharer else {
            guard !switched else {
                await releases.left()
                return
            }
            let previous = await releases.previous()
            guard !Task.isCancelled, !switched, isCurrent(epoch) else {
                await releases.left()
                return
            }
            activateOpening(release, before: previous, shares: false, releases: releases, epoch: epoch)
            return
        }
        // Nothing of it is in a database of its own, so the library may take over at once.
        let caughtUp = await releases.caughtUp()
        guard !Task.isCancelled, isCurrent(epoch) else {
            await releases.left()
            return
        }
        if caughtUp { return await releases.retire() }
        // Its schema is no longer the library's, which has its records and draws.
        let shares = await Self.appShares(WeakAppBox(app), release.list)
        guard !Task.isCancelled, isCurrent(epoch), shares else { return await releases.left() }
        let previous = await releases.previous()
        guard !Task.isCancelled, isCurrent(epoch) else { return await releases.left() }
        activateOpening(release, before: previous, shares: true, releases: releases, epoch: epoch)
    }

    /// A page of this app was seen.
    func saw() {
        guard let releases = opening, let local, let active = local.release else { return }
        if let opened = openingRelease {
            guard opened.number == active.list.number,
                  opened.localID == ObjectIdentifier(local),
                  opened.shares || (!switched && opened.accountGeneration == accountGeneration) else {
                opening = nil
                return
            }
        } else if !local.shares && switched {
            opening = nil
            return
        }
        opening = nil
        let previous = storedSeeing?.task
        let token = UUID()
        let task = Task { @MainActor [weak self] in
            defer {
                if self?.storedSeeing?.token == token {
                    self?.storedSeeing = nil
                }
            }
            await previous?.value
            await releases.wasSeen()
        }
        storedSeeing = (token, task)
    }

    /// The app's own library is as new as the release: send what waits in
    /// the release, and draw with the library from the next launch.
    func retire(_ releases: Releases, mount: String, prepare: @escaping (inout URLRequest) -> Void) async {
        guard !Task.isCancelled else { return }
        let epoch = captureEpoch()
        let expectedLocal = self.local
        guard let release = await releases.current(), await releases.caughtUp() else { return }
        guard !Task.isCancelled, isCurrent(epoch) else { return }
        // One with no database of its own has nothing to send.
        let isSharer = await releases.sharers().contains(release.list.number)
        guard !Task.isCancelled, isCurrent(epoch) else { return }
        if isSharer, expectedLocal?.release == nil || expectedLocal?.shares == true {
            await releases.retire()
            if localGeneration == epoch.localGeneration, let currentLocal = self.local, currentLocal === expectedLocal,
               currentLocal.shares, currentLocal.release?.list.number == release.list.number {
                turn(to: nil)
                if !Task.isCancelled, accountGeneration != epoch.accountGeneration {
                    scheduleLearn { site in
                        site.tellRoutes()
                    }
                }
            }
            return
        }
        guard !Task.isCancelled, !switched, isCurrent(epoch) else { return }
        let trial = ReleaseTrial(release: release, server: server, mount: mount, prepare: prepare, data: data)
        let path = release.list.routes.first { $0.hasPrefix("GET /") && !$0.contains(":") }.map { String($0.dropFirst(4)) } ?? "/"
        if await trial.drained(path: path), !Task.isCancelled, !switched, isCurrent(epoch) {
            await releases.retire()
        }
    }

    /// Look for a newer release, try it, and use it from the next page on.
    /// Writes of the library's that still wait to sync would be left behind
    /// by the first one, so it waits for them.
    @discardableResult
    func update(from releases: Releases, mount: String, prepare: @escaping (inout URLRequest) -> Void, waiting: @escaping () -> Int, synced: Bool = true) async -> Result<Int, Error> {
        guard let expectedLocal = local, !taking else { return .failure(Releases.Trouble.old) }
        guard !Task.isCancelled else { return .failure(Releases.Trouble.untried) }
        let epoch = captureEpoch()
        taking = true
        defer { taking = false }
        do {
            let release = try await releases.take()
            guard !Task.isCancelled, isCurrent(epoch) else { return .failure(Releases.Trouble.untried) }
            let shares = await Self.appShares(WeakAppBox(app), release.list)
            guard !Task.isCancelled, isCurrent(epoch) else { return .failure(Releases.Trouble.untried) }
            // It would open on an empty database of its own.
            let first = !shares && (expectedLocal.release == nil || expectedLocal.shares)
            let path = release.list.routes.first { $0.hasPrefix("GET /") && !$0.contains(":") }.map { String($0.dropFirst(4)) } ?? "/"
            let copy = shares ? await Self.appTrial(WeakAppBox(app)) : nil
            defer { copy?.done() }
            guard !Task.isCancelled, isCurrent(epoch) else { return .failure(Releases.Trouble.untried) }
            guard !shares || copy != nil else { return .failure(Releases.Trouble.untried) }
            let trial = ReleaseTrial(release: release, server: server, mount: mount, prepare: prepare, data: first ? data : .nonPersistent(), lender: copy?.lender)
            let outcome = await trial.run(path: path, synced: synced && first)
            guard !Task.isCancelled, isCurrent(epoch) else { return .failure(Releases.Trouble.untried) }
            switch outcome {
            case .opened: break
            case .untried: return .failure(Releases.Trouble.untried)
            case .broken:
                await releases.refuse(release.list.number)
                await releases.note(release.list.number, .refused, "trial")
                return .failure(Releases.Trouble.refused)
            }
            guard !first || waiting() == 0 else { return .failure(Releases.Trouble.old) }
            // What waits in the own database of the one in use is sent before it is left.
            let own = shares && !expectedLocal.shares ? expectedLocal.release : nil
            func drained() async -> Bool {
                guard let own else { return true }
                return await ReleaseTrial(release: own, server: server, mount: mount, prepare: prepare, data: data).drained(path: path)
            }
            guard await drained() else { return .failure(Releases.Trouble.untried) }
            guard !Task.isCancelled, isCurrent(epoch) else { return .failure(Releases.Trouble.untried) }
            // Written down first: the app may be put away before all is sent.
            if let own {
                await releases.drain(own.list.number)
                guard !Task.isCancelled, isCurrent(epoch) else { return .failure(Releases.Trouble.untried) }
            }
            // Clear opening and drain any in-flight saw() task before committing the new
            // release so an older launch release's wasSeen() cannot mark the new release
            // seen and disable its neverOpened rollback guard.
            guard !Task.isCancelled, isCurrent(epoch) else { return .failure(Releases.Trouble.untried) }
            let clearedOpening: (releases: Releases, meta: OpeningRelease?)?
            if self.opening === releases {
                clearedOpening = (releases, openingRelease)
                opening = nil
            } else {
                clearedOpening = nil
            }
            func restoreOpeningIfNeeded() {
                if let clearedOpening, self.opening == nil, isCurrent(epoch),
                   let active = local?.release,
                   clearedOpening.meta == nil || clearedOpening.meta?.number == active.list.number {
                    opening = clearedOpening.releases
                    openingRelease = clearedOpening.meta
                }
            }
            if let pendingSeeing = seeingTask {
                await pendingSeeing.value
                guard !Task.isCancelled, isCurrent(epoch) else {
                    restoreOpeningIfNeeded()
                    return .failure(Releases.Trouble.untried)
                }
            }
            do {
                try await releases.use(release.list.number, shares: shares)
            } catch {
                restoreOpeningIfNeeded()
                throw error
            }
            if self.opening === releases { opening = nil }
            let previous = await releases.previous()
            guard !Task.isCancelled, isCurrent(epoch) else {
                if self.opening === releases { opening = nil }
                return .failure(Releases.Trouble.untried)
            }
            // Seen at the next launch: turn(to:) clears opening because a page on show now is of what was before.
            turn(to: release, before: previous, shares: shares)
            if own != nil {
                // Its pages would go on writing where nobody looks any more,
                // and what one wrote until now is sent.
                notifyDatabaseReplaced()
                if !Task.isCancelled, await drained(), !Task.isCancelled, isCurrent(epoch) { await releases.drained() }
            }
            return .success(release.list.number)
        } catch { return .failure(error) }
    }
}
