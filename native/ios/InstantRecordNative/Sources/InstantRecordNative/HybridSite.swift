import Foundation
import WebKit

/// The Rails server an app's pages come from, shared by every web view in
/// the app: its sign-in, and which of its addresses open as native places.
@MainActor
public final class HybridSite {
    public let server: URL
    /// What pages may ask of the device.
    public var capabilities: Capabilities?
    /// Draws pages on the device, in an app with compiled Rails.
    private(set) var local: LocalPages?
    let data: WKWebsiteDataStore
    let outside: @MainActor (URL) -> Void
    /// The native place an address opens, if it opens one.
    private(set) var routes: [HybridConfig.Place] = [] {
        didSet { if routes != oldValue { changed.values.forEach { $0() } } }
    }
    private var changed: [UUID: () -> Void] = [:]
    private var accountSwitched: [UUID: () -> Void] = [:]

    /// `outside` opens what is another server's, or mail's, or the phone's.
    public convenience init(server: URL, outside: @escaping @MainActor (URL) -> Void) {
        self.init(server: server, data: .default(), outside: outside)
    }

    init(server: URL, data: WKWebsiteDataStore, outside: @escaping @MainActor (URL) -> Void) {
        self.server = server
        self.data = data
        self.outside = outside
    }

    deinit {
        tasks.cancelAll()
    }

    func watchSwitch(on app: AppHost?) {
        if let previous = switchApp, previous !== app {
            previous.switched = nil
        }
        switchApp = app
        app?.switched = { [weak self] in
            self?.accountChanged()
        }
    }

    func draw(with app: AppHost?, pages: LocalPages? = nil) {
        if let previousApp = self.app, previousApp !== app {
            #if DEBUG
            previousApp.redrawn = nil
            #endif
            previousApp.changed = nil
            previousApp.replaced = nil
            previousApp.shared = nil
        }
        self.app = app
        watchSwitch(on: app)
        localGeneration &+= 1
        opening = nil
        local = pages ?? LocalPages(app: app, server: server)
        scheduleLearn(waitForSettled: true) { site in
            site.tellRoutes()
        }
        guard let app else { return }
        #if DEBUG
        app.redrawn = { [weak self] in
            self?.scheduleLearn { site in
                site.tellRoutes()
                site.tabs.forEach { $0.tab?.redrawn() }
            }
        }
        #endif
        app.changed = { [weak self] in self?.tabs.forEach { $0.tab?.recordsChanged() } }
        // The page that wrote has drawn what it wrote.
        app.replaced = { [weak self] in self?.tabs.forEach { $0.tab?.databaseReplaced() } }
        app.shared = { [weak self] writer in self?.tabs.forEach { if $0.tab?.web !== writer { $0.tab?.recordsChanged() } } }
    }

    private let tasks = SiteTasks()
    var learnTask: Task<Void, Never>? { tasks.learnTask }
    var readyTask: Task<Void, Never>? { tasks.readyTask }

    private func isCurrentLocal(_ expectedLocal: LocalPages?) -> Bool {
        guard let expectedLocal else { return false }
        return local === expectedLocal
    }

    private func scheduleLearn(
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

    private struct Epoch {
        let accountGeneration: UInt64
        let localGeneration: UInt64
        let localID: ObjectIdentifier?
    }

    private struct OpeningRelease {
        let number: Int
        let localID: ObjectIdentifier?
        let shares: Bool
        let accountGeneration: UInt64
    }

    private(set) weak var app: AppHost?
    private weak var switchApp: AppHost?
    var activeApp: AppHost? { app ?? switchApp }
    private var taking = false
    private(set) var accountGeneration: UInt64 = 0
    private var localGeneration: UInt64 = 0
    private var openingRelease: OpeningRelease?
    private var storedSeeing: (token: UUID, task: Task<Void, Never>)?
    var seeingTask: Task<Void, Never>? {
        get { storedSeeing?.task }
        set { storedSeeing = newValue.map { (UUID(), $0) } }
    }
    var opening: Releases? {
        didSet {
            if opening !== oldValue { openingRelease = nil }
        }
    }
    var heeding = false
    /// Another account was opened since the app was.
    private(set) var switched = false

    private func captureEpoch() -> Epoch {
        Epoch(
            accountGeneration: accountGeneration,
            localGeneration: localGeneration,
            localID: local.map(ObjectIdentifier.init)
        )
    }

    private func isCurrent(_ epoch: Epoch) -> Bool {
        accountGeneration == epoch.accountGeneration
            && localGeneration == epoch.localGeneration
            && local.map(ObjectIdentifier.init) == epoch.localID
    }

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
                tabs.forEach { $0.tab?.databaseReplaced() }
                if !Task.isCancelled, await drained(), !Task.isCancelled, isCurrent(epoch) { await releases.drained() }
            }
            return .success(release.list.number)
        } catch { return .failure(error) }
    }

    /// Use a release from the next page on. A page on show is left as it is.
    func turn(to release: (folder: URL, list: Releases.List)?, before: URL? = nil, shares: Bool = false) {
        opening = nil
        local?.turn(to: release, before: before, shares: shares)
        tellRoutes()
    }

    /// Say again which addresses the device draws.
    func tellRoutes(reloading: Bool = false) {
        tabs.compactMap(\.tab).forEach { tab in
            tab.tellRoutes()
            if reloading, tab.web.url?.scheme == LocalPages.scheme { tab.reload() }
        }
    }

    private struct Held { weak var tab: HybridTab? }
    private var tabs: [Held] = []
    func hold(_ tab: HybridTab) {
        tabs.removeAll { $0.tab == nil }
        guard !tabs.contains(where: { $0.tab === tab }) else { return }
        tabs.append(Held(tab: tab))
    }

    /// Whether an address is this app's: the server's, or the device's own.
    func owns(_ url: URL) -> Bool {
        url.scheme == LocalPages.scheme ? local != nil && url.host == "app" : Origin.matches(url, server)
    }

    func use(_ routes: [HybridConfig.Place]) { self.routes = routes }

    func place(at url: URL) -> (route: Route, sheet: Bool)? {
        guard owns(url) else { return nil }
        // The first that matches decides, also that it is a page.
        guard let place = routes.first(where: { $0.params(for: url) != nil }) else { return nil }
        return place.route(for: url).map { ($0, place.sheet) }
    }

    func accountChanged() {
        accountGeneration &+= 1
        local?.forget()
        // Records of a release's own are the account's it was taken for.
        switched = true
        if let local {
            if !local.shares { turn(to: nil) }
            scheduleLearn { site in
                site.tellRoutes()
            }
        } else {
            opening = nil
        }
        tabs.forEach { $0.tab?.accountChanged() }
        accountSwitched.values.forEach { $0() }
    }

    func watch(_ id: UUID, _ block: @escaping () -> Void) { changed[id] = block }
    func unwatch(_ id: UUID) { changed[id] = nil }
    func watchAccountSwitch(_ id: UUID, _ block: @escaping () -> Void) { accountSwitched[id] = block }
    func unwatchAccountSwitch(_ id: UUID) { accountSwitched[id] = nil }

    private nonisolated static func appShares(_ app: WeakAppBox, _ list: Releases.List) async -> Bool {
        await app.value?.shares(list) ?? false
    }

    private nonisolated static func appTrial(_ app: WeakAppBox) async -> TrialCopy? {
        guard let trial = await app.value?.trial() else { return nil }
        return TrialCopy(lender: trial.lender, done: trial.done)
    }
}

private final class WeakAppBox: @unchecked Sendable {
    weak var value: AppHost?

    init(_ value: AppHost?) {
        self.value = value
    }
}

private struct TrialCopy: @unchecked Sendable {
    let lender: DatabaseLender
    let done: () -> Void
}

private final class SiteTasks: @unchecked Sendable {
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
