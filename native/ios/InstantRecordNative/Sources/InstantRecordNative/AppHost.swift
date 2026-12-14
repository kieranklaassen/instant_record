import Combine
import Foundation
import os

/// Runs a compiled InstantRecord app behind its screens: boots it, keeps the
/// screens on show drawn from its local database, sends it taps and keeps it
/// in sync with the server. It knows a screen only by name and params.
///
/// Every call into the app runs on one thread, and none of them waits for
/// the network. A sync pass asks the app what it needs, fetches that on
/// another queue, and only then hands the answers over, so a tap made
/// meanwhile is performed and drawn first.
///
/// Concurrency invariants (`@unchecked Sendable`):
/// - Immutable / thread-safe (`let` or set once in `init`): `home`, `views`,
///   `engine` (mutating/FFI calls serialized on `thread`; `syncs` read-only;
///   debug engine locked properties thread-safe), `store` (called on
///   main thread), `transport`, `exchange` and `download` (called on `network`),
///   `shellFingerprint`, `follows`, `syncsWithServer`, `leaveWithin`,
///   `reachability`, `thread` (`EngineThread`), `lender` (`DatabaseLender`),
///   `network` (`DispatchQueue`), `lock` (`NSLock`), `stream` (`StreamClient`),
///   `locals` (`Locals`, lock-synchronized; off-main writes marshal SwiftUI
///   `@Observable` notifications to main).
/// - Protected by `lock` (`NSLock`): `visible`, `keptWidgets`, `typedState`
///   (versioned mirror of main-thread `@Published typed` with snapshot, epoch,
///   and per-key sequence numbers for lock-synchronized off-main reads/writes
///   in `perform`, `local`, `held`, `hold`, and `write`), `pagingFence`
///   (generation and store-epoch fence synchronizing `paging` / `loadMore`
///   across store switches and `askerChanged()`), `syncEpoch` (monotonic fence
///   incremented on `thread` whenever the active store changes and on main in
///   `askerChanged()`, so stale sync passes, shell hydrations, SSE stream
///   deliveries, and main-thread `draw`/`report`/`notices`/`typed`-clear/
///   `changed?()`/`schedule.request()` publications are ignored), `storeEpoch`
///   (monotonic store-transition fence incremented on `thread` whenever
///   `databaseState` changes store or enters/leaves `.closed`/`.unavailable`
///   without advancing in `askerChanged()`, so `performNative` drops stale
///   results across A->B->A store switches while preserving session-sign-in
///   capabilities that call `askerChanged()` on the same store),
///   `replaceGeneration` (monotonic fence incremented on main in `start()` and
///   `replace(with:)` so superseded `replace(with:)` switches and delayed
///   `leaveWithin` flush callbacks become no-ops on `thread` before opening a
///   stale database), and `storePublicationFence` (engine-thread committed
///   publication fence so superseded `start()` and `arrive(at:)` main-thread
///   completions do not clobber the active store while preserving consistency
///   when a subsequent `replace(with:)` fails `engine.open` and carrying
///   forward unapplied store-switch metadata). Lock ordering is strictly
///   `AppHost.lock` -> `LocalState.lock` / `LocalState.Box.lock`, never
///   inverted.
/// - Engine-thread-only (`thread`, plus `deinit` for `retainedStagedShell`):
///   `databaseState`, `retainedStagedShell`, `prepared`, `unanswered`,
///   `widgetsDue`, `widgetsRetryNeeded`, `pagesUnsettled`.
/// - Main-thread-only (UI / `@MainActor` / `DispatchQueue.main`): all `@Published`
///   properties (`screens`, `status`, `notices`, `fetchingFirst`, `paging`,
///   `typed`, `root`, `path`, `sheet`, and DEBUG `screenTrouble`/`pageTrouble`),
///   `guests`, `site`, `schedule`, `refreshing`, `passing`, `inFront`, `undrawn`,
///   `changed`, `switched`, `replaced`, `shared`, `linked`, `capabilities`, and
///   DEBUG `redrawn`/`heardOffline`. Public imperative entry points that touch
///   main-thread-only state (`start`, `sync`, `front`, `replace(with:)`,
///   `loadMore`, `askerChanged`, `dismissError`) run synchronously on main and marshal off-main
///   calls onto `DispatchQueue.main.async` without blocking.
public final class AppHost: ObservableObject, @unchecked Sendable {
    /// The screens on show, as the app last described them.
    @Published public internal(set) var screens: [Route: Node] = [:]
    @Published public internal(set) var status = Status()
    /// Quarantined offline writes the server rejected or LWW overwrote.
    @Published public internal(set) var notices: [SyncNotice] = []
    /// True from launch until the first sync of a database that has never
    /// synced has ended: there is nothing to show yet, and that is not "empty".
    @Published public internal(set) var fetchingFirst = false
    @Published public internal(set) var paging: [String: Paging] = [:]
    #if DEBUG
    /// What is wrong with the Ruby that is being written (DevelopmentEngine).
    public var trouble: String? { screenTrouble ?? pageTrouble }
    @Published var screenTrouble: String?
    // A page's, which the next page that can be drawn takes away.
    @Published var pageTrouble: String?
    /// Told when what draws pages was saved.
    var redrawn: (() -> Void)?
    var developing: Bool { (engine as? DevelopmentEngine)?.developing ?? false }
    #endif
    /// What has been typed into each screen's fields and not yet sent.
    @Published public var typed: [Route: [String: String]] = [:] {
        didSet {
            syncTypedDidSet(oldValue: oldValue)
        }
    }
    /// What each screen keeps to itself (LocalState.swift).
    let locals = Locals()
    /// The first screen.
    @Published public private(set) var root: Route
    /// The screens pushed over the first one.
    @Published public var path: [Route] = [] {
        didSet {
            // A screen pushed over the others, or put in the top screen's place,
            // is told it opened before it is drawn.
            if path.count == oldValue.count + 1, Array(path.dropLast()) == oldValue, let opened = path.last {
                tellOpened(opened)
            } else if !path.isEmpty,
                      path.count == oldValue.count,
                      Array(path.dropLast()) == Array(oldValue.dropLast()),
                      let replaced = path.last,
                      replaced != oldValue.last {
                tellOpened(replaced)
            }
            show()
        }
    }
    /// The screen brought up as a sheet over the others, if one is. It is
    /// told it opened, like a pushed one, and forgotten once it is put away.
    @Published public var sheet: Route? {
        didSet {
            guard sheet != oldValue else { return }
            if let sheet { tellOpened(sheet) }
            show()
        }
    }
    // Screens on show in another's stack, such as one a web page opened.
    private var guests: [ObjectIdentifier: [Route]] = [:]
    var showing: [Route] {
        var seen: Set<Route> = []
        return ([root] + path + (sheet.map { [$0] } ?? []) + guests.values.flatMap { $0 })
            .filter { $0.isScreen && seen.insert($0).inserted }
    }

    /// The server whose pages this app's screens can link to (`page:/orders`)
    /// and hold (`web`). A HybridHost sets it.
    public var site: HybridSite?
    /// A compiled app draws pages. One that asks a server for screens does not.
    public var drawsPages: Bool { engine.syncs }
    /// The screen the app was made with, whatever has since replaced it.
    let home: String
    /// Which account's database is the first screen's, and what its requests carry.
    var accountHeaders: [String: String] { store(root).headers }
    /// The database of the account on show, as the main thread knows it.
    var shownDatabase: String { store(root).database }

    /// The SwiftUI views a screen can ask for by name.
    public let views: Screens
    let engine: Engine
    private let store: (Route) -> Store
    private let transport: Transport
    let exchange: (String) -> String
    let download: (String) -> (status: Int, data: Data)?
    let shellFingerprint: String
    let follows: Bool
    let syncsWithServer: Bool
    private let leaveWithin: TimeInterval
    private let reachability: Reachability
    let thread = EngineThread()
    /// Lends the database to a release's pages.
    private(set) var lender: DatabaseLender!
    let network = DispatchQueue(label: "instant-record-network", attributes: .concurrent)

    let lock = NSLock()
    var visible: [Route]
    var typedState = TypedState()
    var pagingFence = PagingFence()
    var syncEpoch: UInt64 = 0
    var storeEpoch: UInt64 = 0
    var replaceGeneration: UInt64 = 0
    var storePublicationFence = StorePublicationFence()
    // Main-thread-only flag set while flushing a versioned off-main delta to `typed`.
    var flushingTypedToMain = false
    var schedule: SyncSchedule!
    var stream: StreamClient!
    // Who waits for a pass, and who for the one that is running.
    var refreshing: [() -> Void] = []
    var passing: [() -> Void] = []
    var inFront = false
    // True while the error on show is a screen that could not be drawn.
    var undrawn = false

    // Read and written on the engine's thread only.
    var databaseState: DatabaseState = .closed
    var retainedStagedShell: String?
    var prepared: [String: String]?
    var unanswered = false
    var widgetsDue = false
    var widgetsRetryNeeded = false
    var keptWidgets: Widgets?

    // The pages the library drew that show a write the server has yet to
    // answer. Screens are drawn after every pass, and a page when records
    // changed, which an accepted write does not. One stays here until it has
    // been drawn without, or was left: a page that is being filled in is not
    // drawn again at once, and one that is not in five passes is gone. The
    // engine's thread's.
    var pagesUnsettled: [String: Int] = [:]

    /// Told on the main thread when the app's data may have changed, so that
    /// a page drawn from it can be drawn again.
    var changed: (() -> Void)?
    /// Told when another database has been opened in this one's place.
    var switched: (() -> Void)?
    /// Told on the main thread when another file was put in the database's place.
    var replaced: (() -> Void)?
    /// Told on the main thread when a release's page wrote to the database,
    /// with the web view it is in.
    var shared: ((AnyObject?) -> Void)?

    // A place a link opened is told so: a stranger may have written it.
    private var linked: Route?

    /// What the device can do, for this app's screens and pages.
    public var capabilities: Capabilities?

    #if DEBUG
    private var heardOffline = Development.offline
    #endif

    deinit {
        if let retainedStagedShell {
            Self.removeSQLiteFiles(atPath: retainedStagedShell)
        }
    }

    /// `store` says where the first screen's data lives. It is asked again
    /// when a menu item puts another screen in the first one's place.
    /// `syncs` is false for an app with no server: its data is the phone's.
    /// `follows` is whether it follows the server's events while in front.
    /// `leaveWithin` is how long writes waiting in a database may hold up
    /// leaving it. `exchange` stands in for the network in tests.
    public init(engine: Engine, root: Route, views: Screens = Screens(), store: @escaping (Route) -> Store,
                transport: Transport = Transport(), follows: Bool = true, syncs: Bool = true, leaveWithin: TimeInterval = 1, exchange: ((String) -> String)? = nil,
                download: ((String) -> (status: Int, data: Data)?)? = nil, shellFingerprint: String = "",
                pace: SyncSchedule.Pace = SyncSchedule.Pace(), clock: Timekeeper = MainClock(), reachability: Reachability = NetworkPath()) {
        self.engine = engine
        self.root = root
        home = root.screen
        self.views = views
        self.store = store
        self.transport = transport
        self.follows = follows && syncs
        syncsWithServer = syncs
        self.leaveWithin = leaveWithin
        self.exchange = exchange ?? transport.exchange
        self.download = download ?? transport.download
        self.shellFingerprint = shellFingerprint
        self.reachability = reachability
        visible = [root]
        lender = DatabaseLender(run: thread.run, path: { [weak self] in self?.databaseState.store?.database }, open: { [weak self] path in self?.engine.pages(of: path) })
        lender.wrote = { [weak self] client in self?.lent(to: client) }
        schedule = SyncSchedule(pace: pace, clock: clock) { [weak self] in self?.pass() }
        stream = StreamClient(
            transport: transport,
            address: { [weak self] in await self?.streamAddress() },
            feed: { [weak self] event, store, epoch in await self?.feed(event, from: store, epoch: epoch) }
        )
        self.reachability.watch { [weak self] in
            guard let self else { return }
            if Thread.isMainThread {
                self.schedule.reachable()
            } else {
                DispatchQueue.main.async { [weak self] in self?.schedule.reachable() }
            }
        }
    }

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
                if let previous = previousState.store, previous != store {
                    pagingStoreEpoch = self.advancePagingStoreEpoch()
                } else {
                    pagingStoreEpoch = nil
                }
                bootError = nil
            } else {
                if previousState != .closed {
                    self.advanceStoreTransitionEpochs()
                }
                self.databaseState = .closed
                pagingStoreEpoch = nil
                bootError = self.engine.error()
            }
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
            }
            if let bootError { self.report(bootError) }
            self.draw()
            self.widgetsChanged()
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
        advanceSyncEpoch()
        resetPagingOnMain()
        typed = [:]
        follow()
        schedule.request()
    }

    /// A pull on a list: sync now, and return when that pass has ended and
    /// the screens have been drawn again. A pass that is running already was
    /// asked for with less, so the one after it is waited for.
    @MainActor
    public func refresh() async {
        await withCheckedContinuation { done in
            refreshing.append { done.resume() }
            schedule.now()
        }
    }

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
        thread.run {
            guard self.isCurrentReplaceGeneration(generation) else { return }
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
            let change: @Sendable () -> Void = {
                guard self.isCurrentReplaceGeneration(generation) else { return }
                guard switched.withLock({ done -> Bool in
                    guard !done else { return false }
                    done = true
                    return true
                }) else { return }
                self.lender.letGo()
                if self.engine.open(database: next.database) {
                    let recovered = self.databaseState.unavailableMessage != nil
                    self.databaseState = .open(next)
                    self.clearRetainedStagedShell()
                    self.advanceStoreTransitionEpochs()
                    let pagingStoreEpoch = self.advancePagingStoreEpoch()
                    self.arrive(at: route, another: true, recovered: recovered, pagingStoreEpoch: pagingStoreEpoch)
                } else if let unavailable = self.databaseState.unavailableMessage {
                    self.report(unavailable)
                } else {
                    // The app has gone back to the database it had, so the
                    // screen stays where it was.
                    self.report()
                }
            }
            guard self.syncsWithServer, let leaving, self.pending() > 0 else { return change() }
            self.run(leaving) { _ in change() }
            self.network.asyncAfter(deadline: .now() + self.leaveWithin) {
                guard self.isCurrentReplaceGeneration(generation) else { return }
                self.thread.run(change)
            }
        }
    }

    /// The error on show has been read.
    public func dismissError() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.dismissError() }
            return
        }
        status.error = ""
        status.syncError = ""
        undrawn = false
    }

    // What `work` answers, run on the engine's thread. Not for a caller on the
    // main actor: it would leave the main thread before it joins the line.
    func onThread<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in thread.run { done.resume(returning: work()) } }
    }

    /// On the main thread, once Ruby has done and drawn what was asked so far.
    func afterwards(_ then: @escaping () -> Void) {
        let callback = MainThreadBox(then)
        thread.run { DispatchQueue.main.async { callback.takeOnMain()?() } }
    }

    /// Returns when everything asked of the app so far has run and its
    /// results have been published. For tests.
    func settle() {
        var canDrainMain = true
        for _ in 0..<3 {
            if canDrainMain { canDrainMain = Self.drainMainQueue() }
            thread.wait()
            network.sync(flags: .barrier) {}
        }
        thread.wait()
        if canDrainMain { _ = Self.drainMainQueue() }
    }

    /// Drains blocks already queued on `DispatchQueue.main` up to a sentinel.
    /// Returns `false` when called re-entrantly from inside an active main-queue
    /// turn (such as a `@MainActor` async continuation) where the main dispatch
    /// port cannot re-enter until the caller yields, or when `timeout` expires.
    private static func drainMainQueue(timeout: TimeInterval = 5) -> Bool {
        if !Thread.isMainThread {
            DispatchQueue.main.sync {}
            return true
        }
        let drained = OSAllocatedUnfairLock(initialState: false)
        DispatchQueue.main.async {
            drained.withLock { $0 = true }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var consecutiveTimeouts = 0
        while !drained.withLock({ $0 }) {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return false }
            let slice = consecutiveTimeouts < 2 ? 0 : min(0.002, remaining)
            let result = CFRunLoopRunInMode(.defaultMode, slice, true)
            if drained.withLock({ $0 }) { return true }
            switch result {
            case .handledSource:
                consecutiveTimeouts = 0
            case .timedOut:
                consecutiveTimeouts += 1
                if consecutiveTimeouts >= 4 { return false }
            case .stopped, .finished:
                return false
            @unknown default:
                return false
            }
        }
        return true
    }

    // MARK: - Navigation & Visible Routes

    /// Show a place over the first screen, with nothing over it.
    func go(to route: Route) {
        sheet = nil
        if route == root { path = []; return }
        guard path.last != route else { return }
        // Emptied first, so that the one pushed is told it opened.
        path = []
        linked = route
        path.append(route)
    }

    func comesByLink(_ route: Route) { linked = route }

    /// What another's stack shows over its own first page, oldest first. A
    /// screen that was just pushed there is told it opened.
    func visited(_ routes: [Route], in stack: ObjectIdentifier, opening: Bool = true) {
        let before = guests[stack] ?? []
        let opened = opening && routes.count == before.count + 1 && Array(routes.dropLast()) == before ? routes.last : nil
        visited(routes, in: stack, openingRoute: opened)
    }

    /// Updates `stack`'s guest routes atomically and tells `openingRoute` it
    /// opened when non-nil (for root presentation or in-place route replacement).
    func visited(_ routes: [Route], in stack: ObjectIdentifier, openingRoute: Route?) {
        let before = guests[stack] ?? []
        guard routes != before || openingRoute != nil else { return }
        let previousShowing = showing
        guests[stack] = routes.isEmpty ? nil : routes
        if let openingRoute { tellOpened(openingRoute) }
        if openingRoute != nil || showing != previousShowing { show() }
    }

    private func tellOpened(_ route: Route) {
        guard route.isScreen else { return }
        if screens[route] == nil { locals.forget(route) }
        let args = linked == route ? ["from": "link"] : [:]
        linked = nil
        thread.run {
            let epoch = self.currentSyncEpoch()
            if case .unavailable(let message) = self.databaseState {
                self.report(message)
                return
            }
            self.act("open", args, [:], on: route)
            // Opening may write, as marking a message read does.
            DispatchQueue.main.async {
                guard self.isCurrentSyncEpoch(epoch) else { return }
                self.schedule.request()
            }
        }
    }

    private func show() {
        let showing = showing
        let showingSet = Set(showing)
        lock.withLock {
            visible = showing
            let pruned = typedState.snapshot.keys.filter { !showingSet.contains($0) }
            for route in pruned {
                typedState.snapshot[route] = nil
                typedState.versions[route] = nil
            }
        }
        screens = screens.filter { showingSet.contains($0.key) }
        let filteredTyped = typed.filter { showingSet.contains($0.key) }
        if filteredTyped != typed {
            flushingTypedToMain = true
            defer { flushingTypedToMain = false }
            typed = filteredTyped
        }
        // A screen on its way out is still seen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self.map { $0.locals.forget(except: $0.showing) } }
        thread.run { self.draw() }
    }

    // The first screen changes. It is drawn here, on the engine's thread,
    // from the database now open, and shown together with the change, so
    // its rows are on screen before anything is fetched. Only a database
    // that has never synced has nothing to show yet.
    private func arrive(at route: Route, another: Bool, recovered: Bool = false, pagingStoreEpoch: UInt64? = nil) {
        let drawn = engine.call("render", route.input()).flatMap { try? Node(json: $0) }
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

    // MARK: - Error Reporting & Development

    func report() {
        report(engine.error())
    }

    func report(_ message: String) {
        let epoch = currentSyncEpoch()
        DispatchQueue.main.async {
            guard self.isCurrentSyncEpoch(epoch) else { return }
            self.say(message)
        }
    }

    // On the main thread. It stays until it is dismissed.
    func say(_ error: String) {
        status.error = error
        undrawn = false
    }

    #if DEBUG
    /// Once the engine has booted: whether that is the Mac's.
    func develops() async -> Bool {
        await onThread { self.developing }
    }

    // Files were saved, or the developer turned the network off or on.
    private func heard(_ news: DevelopmentEngine.News) {
        DispatchQueue.main.async {
            switch news {
            case .offline(let on):
                // The engine's answer to a boot may have said so already.
                guard self.heardOffline != on || Development.offline != on else { return }
                self.heardOffline = on
                Development.offline = on
                self.follow()
                self.schedule.reachable()
            case .lost:
                self.screenTrouble = DevelopmentEngine.gone
            case .redraw(let number):
                // What a tap or a pass met with may be what was just put right.
                self.dismissError()
                self.pageTrouble = nil
                self.thread.run {
                    self.draw()
                    self.widgetsChanged()
                    // What was drawn is published on the main queue by now,
                    // and is on the screen a frame or two later.
                    DispatchQueue.main.async {
                        if self.screenTrouble == nil { self.redrawn?() }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 30) { (self.engine as? DevelopmentEngine)?.drew(number) }
                    }
                }
                // Other models may sync now.
                self.schedule.request()
            }
        }
    }
    #endif
}
