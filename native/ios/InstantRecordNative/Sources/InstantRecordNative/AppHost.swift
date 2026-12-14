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
///   in `perform`, `local`, `held`, `hold`, and `write`). Lock ordering is
///   strictly `AppHost.lock` -> `LocalState.lock` / `LocalState.Box.lock`,
///   never inverted.
/// - Engine-thread-only (`thread`, plus `deinit` for `retainedStagedShell`):
///   `databaseState`, `retainedStagedShell`, `prepared`, `unanswered`,
///   `widgetsDue`, `widgetsRetryNeeded`, `pagesUnsettled`.
/// - Main-thread-only (UI / `@MainActor` / `DispatchQueue.main`): all `@Published`
///   properties (`screens`, `status`, `notices`, `fetchingFirst`, `paging`,
///   `typed`, `root`, `path`, `sheet`, and DEBUG `screenTrouble`/`pageTrouble`),
///   `guests`, `site`, `schedule`, `refreshing`, `inFront`, `undrawn`,
///   `changed`, `switched`, `replaced`, `shared`, `linked`, `coming`, `told`,
///   `capabilities`, and DEBUG `redrawn`/`heardOffline`. Public imperative entry points that touch
///   main-thread-only state (`start`, `sync`, `front`, `replace(with:)`,
///   `loadMore`, `dismissError`) run synchronously on main and marshal off-main
///   calls onto `DispatchQueue.main.async` without blocking.
public final class AppHost: ObservableObject, @unchecked Sendable {
    /// Carries a main-thread-only value across `EngineThread` back to the main
    /// queue, ensuring it is consumed and released only on the main thread.
    final class MainThreadBox<Value>: @unchecked Sendable {
        private final class Holder: @unchecked Sendable {
            var value: Value?
            init(_ value: Value) { self.value = value }
        }

        private let lock = NSLock()
        private var holder: Holder?

        init(_ value: Value) {
            self.holder = Holder(value)
        }

        func takeOnMain() -> Value? {
            precondition(Thread.isMainThread, "MainThreadBox must only be consumed on the main thread")
            let taken = lock.withLock { () -> Holder? in
                let current = holder
                holder = nil
                return current
            }
            let value = taken?.value
            taken?.value = nil
            return value
        }

        deinit {
            let remaining = lock.withLock { () -> Holder? in
                let current = holder
                holder = nil
                return current
            }
            if let remaining, !Thread.isMainThread {
                DispatchQueue.main.async {
                    remaining.value = nil
                }
            }
        }
    }

    /// Where a first screen keeps its data: the SQLite file, the sync endpoint,
    /// and any per-store headers (e.g. X-Instant-Record-Partition).
    public struct Store: Equatable, Sendable {
        public let database: String
        public let endpoint: String
        public let headers: [String: String]

        public init(database: String, endpoint: String, headers: [String: String] = [:]) {
            self.database = database
            self.endpoint = endpoint
            self.headers = headers
        }
    }

    /// What the app's one line says: what went wrong with a tap or a screen,
    /// then what went wrong with sync, then whether it is offline, then how
    /// many changes wait. Its sentences are looked up in the app's own strings,
    /// so an app in another language says them in that language.
    public struct Status: Equatable, Sendable {
        public var pending = 0
        public var offline = false
        /// What a tap, an opened screen or a draw reported. It stays until it
        /// is dismissed, or, for a screen that could not be drawn, until it can.
        public var error = ""
        /// What the last sync pass reported. The next pass that succeeds clears it.
        public var syncError = ""

        public var message: String? {
            if !error.isEmpty { return error }
            if !syncError.isEmpty { return syncError }
            if offline { return String(localized: "Offline. Changes will send when you are back.") }
            if pending > 0 { return pending == 1 ? String(localized: "1 change waiting to send") : String(localized: "\(pending) changes waiting to send") }
            return nil
        }
    }

    /// How a list's next page stands, by the key its `more` element gave.
    public enum Paging: Equatable, Sendable {
        case loading, failed
    }

    /// The screens on show, as the app last described them.
    @Published public private(set) var screens: [Route: Node] = [:]
    @Published public private(set) var status = Status()
    /// Quarantined offline writes the server rejected or LWW overwrote.
    @Published public private(set) var notices: [SyncNotice] = []
    /// True from launch until the first sync of a database that has never
    /// synced has ended: there is nothing to show yet, and that is not "empty".
    @Published public private(set) var fetchingFirst = false
    @Published public private(set) var paging: [String: Paging] = [:]
    #if DEBUG
    /// What is wrong with the Ruby that is being written (DevelopmentEngine).
    public var trouble: String? { screenTrouble ?? pageTrouble }
    @Published private var screenTrouble: String?
    // A page's, which the next page that can be drawn takes away.
    @Published private var pageTrouble: String?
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
    private var showing: [Route] {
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

    /// The SwiftUI views a screen can ask for by name.
    public let views: Screens
    private let engine: Engine
    private let store: (Route) -> Store
    private let transport: Transport
    private let exchange: (String) -> String
    private let download: (String) -> (status: Int, data: Data)?
    private let shellFingerprint: String
    private let follows: Bool
    private let syncsWithServer: Bool
    private let leaveWithin: TimeInterval
    private let reachability: Reachability
    private let thread = EngineThread()
    /// Lends the database to a release's pages.
    private(set) var lender: DatabaseLender!
    private let network = DispatchQueue(label: "instant-record-network", attributes: .concurrent)
    private struct TypedState {
        var snapshot: [Route: [String: String]] = [:]
        var epoch: UInt64 = 0
        var sequence: UInt64 = 0
        var versions: [Route: [String: UInt64]] = [:]
    }

    private let lock = NSLock()
    private var visible: [Route]
    private var typedState = TypedState()
    // Main-thread-only flag set while flushing a versioned off-main delta to `typed`.
    private var flushingTypedToMain = false
    private var schedule: SyncSchedule!
    private var stream: StreamClient!
    // Who waits for a pass, and who for the one that is running.
    private var refreshing: [() -> Void] = []
    private var passing: [() -> Void] = []
    private var inFront = false
    // True while the error on show is a screen that could not be drawn.
    private var undrawn = false
    private enum DatabaseState: Equatable, Sendable {
        case closed
        case open(Store)
        case unavailable(String)

        var store: Store? {
            if case .open(let store) = self { return store }
            return nil
        }

        var unavailableMessage: String? {
            if case .unavailable(let message) = self { return message }
            return nil
        }
    }

    private enum ShellPromotion {
        case promoted
        case rolledBack
        case unavailable(String)
    }

    // Read and written on the engine's thread only.
    private var databaseState: DatabaseState = .closed
    private var retainedStagedShell: String?
    private var prepared: [String: String]?
    private var unanswered = false
    private var widgetsDue = false
    private var widgetsRetryNeeded = false
    private var keptWidgets: Widgets?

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
        stream = StreamClient(transport: transport, address: { [weak self] in await self?.streamAddress() }, feed: { [weak self] in await self?.feed($0, from: $1) })
        self.reachability.watch { [weak self] in
            guard let self else { return }
            if Thread.isMainThread {
                self.schedule.reachable()
            } else {
                DispatchQueue.main.async { [weak self] in self?.schedule.reachable() }
            }
        }
    }

    /// Open the database, draw from it, then sync. The first screen does not
    /// wait for the network.
    public func start() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.start() }
            return
        }
        let store = store(root)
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
            if self.engine.boot(database: store.database) {
                self.databaseState = .open(store)
                self.clearRetainedStagedShell()
            } else {
                self.databaseState = .closed
                self.report()
            }
            let (pos, first) = self.opened()
            DispatchQueue.main.async { self.fetchingFirst = first }
            self.loadNoticesIfNeeded(from: pos)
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

    /// A tap: the screen at `route` performs `action` with the arguments the
    /// element carried and whatever is typed into the screen's fields (plus
    /// any explicit `values` passed by a typed native view). The screens are
    /// drawn again from the local database, and the write goes to the server
    /// soon after.
    public func perform(_ action: String, args: [String: String] = [:], values: [String: String] = [:], on route: Route) {
        guard route.isScreen else { return }
        if action.hasPrefix("native:") { return performNative(action, args: args, on: route) }
        if performLocal(action, on: route) { return }
        let fieldValues = typedValues(on: route)
        let mergedValues = locals.values(route).merging(fieldValues) { _, typed in typed }.merging(values) { _, explicit in explicit }
        thread.run {
            if case .unavailable(let message) = self.databaseState {
                self.report(message)
                return
            }
            let performed = self.act(action, args, mergedValues, on: route)
            if performed, !self.engine.syncs { self.widgetsChanged() }
            self.draw()
            // What was typed is forgotten once it has been handed over, unless
            // more was typed since.
            if performed, !fieldValues.isEmpty {
                DispatchQueue.main.async { if self.typed[route] == fieldValues { self.typed[route] = nil } }
            }
            DispatchQueue.main.async { self.schedule.request() }
        }
    }

    // What `work` answers, run on the engine's thread. Not for a caller on the
    // main actor: it would leave the main thread before it joins the line.
    private func onThread<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in thread.run { done.resume(returning: work()) } }
    }

    func typedValues(on route: Route) -> [String: String] {
        if Thread.isMainThread { return typed[route] ?? [:] }
        return lock.withLock { typedState.snapshot[route] ?? [:] }
    }

    func typedValue(_ name: String, on route: Route) -> String? {
        lock.withLock { typedState.snapshot[route]?[name] }
    }

    func holdTypedOffMain(_ value: String, for name: String, on route: Route) {
        let token = lock.withLock { () -> (epoch: UInt64, seq: UInt64) in
            typedState.sequence &+= 1
            let seq = typedState.sequence
            typedState.snapshot[route, default: [:]][name] = value
            typedState.versions[route, default: [:]][name] = seq
            return (typedState.epoch, seq)
        }
        DispatchQueue.main.async {
            self.flushTypedToMain(value, for: name, on: route, epoch: token.epoch, sequence: token.seq)
        }
    }

    func shouldWriteLocalOnMain(_ value: String, to name: String, on route: Route, localState: LocalState) -> Bool {
        let mainTyped = typed[route]?[name]
        return lock.withLock {
            let snapshotTyped = typedState.snapshot[route]?[name]
            let current = snapshotTyped ?? localState.currentValue(name)
            return current != value || (snapshotTyped != nil && mainTyped != value)
        }
    }

    func storeLocalAndTyped(_ value: String, to name: String, on route: Route, localState: LocalState) -> (epoch: UInt64, seq: UInt64)? {
        lock.withLock {
            _ = localState.store(value, to: name)
            guard typedState.snapshot[route]?[name] != nil else { return nil }
            typedState.sequence &+= 1
            let seq = typedState.sequence
            typedState.snapshot[route]?[name] = value
            typedState.versions[route, default: [:]][name] = seq
            return (typedState.epoch, seq)
        }
    }

    func writeLocalOffMain(_ value: String, to name: String, on route: Route) {
        let localState = locals.of(route)
        let pending: (box: LocalState.Box, boxChanged: Bool, typedToken: (epoch: UInt64, seq: UInt64)?)? = lock.withLock {
            let current = typedState.snapshot[route]?[name] ?? localState.currentValue(name)
            guard current != value else { return nil }
            let (box, boxChanged) = localState.store(value, to: name)
            var typedToken: (epoch: UInt64, seq: UInt64)?
            if typedState.snapshot[route]?[name] != nil {
                typedState.sequence &+= 1
                let seq = typedState.sequence
                typedState.snapshot[route]?[name] = value
                typedState.versions[route, default: [:]][name] = seq
                typedToken = (typedState.epoch, seq)
            }
            return (box, boxChanged, typedToken)
        }
        guard let pending else { return }
        if pending.boxChanged || pending.typedToken != nil {
            DispatchQueue.main.async {
                if pending.boxChanged {
                    pending.box.notifyMutationOnMain()
                }
                if let token = pending.typedToken {
                    self.flushTypedToMain(value, for: name, on: route, epoch: token.epoch, sequence: token.seq)
                }
            }
        }
    }

    func flushTypedToMain(_ value: String, for name: String, on route: Route, epoch: UInt64, sequence: UInt64) {
        let shouldApply = lock.withLock {
            typedState.epoch == epoch && typedState.versions[route]?[name] == sequence
        }
        guard shouldApply else { return }
        flushingTypedToMain = true
        defer { flushingTypedToMain = false }
        typed[route, default: [:]][name] = value
    }

    private func syncTypedDidSet(oldValue: [Route: [String: String]]) {
        guard !flushingTypedToMain else { return }
        let current = typed
        lock.withLock {
            if current.isEmpty {
                typedState.epoch &+= 1
                typedState.snapshot = current
                typedState.versions = [:]
                return
            }

            if current == oldValue {
                return
            }

            for (route, oldFields) in oldValue {
                guard let newFields = current[route] else {
                    typedState.snapshot[route] = nil
                    typedState.versions[route] = nil
                    continue
                }
                for name in oldFields.keys where newFields[name] == nil {
                    typedState.snapshot[route]?[name] = nil
                    typedState.versions[route]?[name] = nil
                }
            }

            for (route, newFields) in current {
                let oldFields = oldValue[route] ?? [:]
                if oldValue[route] == nil && newFields.isEmpty {
                    typedState.snapshot[route] = typedState.snapshot[route] ?? [:]
                    continue
                }
                guard newFields != oldFields else { continue }
                for (name, value) in newFields where oldFields[name] != value {
                    typedState.sequence &+= 1
                    typedState.snapshot[route, default: [:]][name] = value
                    typedState.versions[route, default: [:]][name] = typedState.sequence
                }
            }
        }
    }

    /// On the main thread, once Ruby has done and drawn what was asked so far.
    func afterwards(_ then: @escaping () -> Void) {
        let callback = MainThreadBox(then)
        thread.run { DispatchQueue.main.async { callback.takeOnMain()?() } }
    }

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

    // On the engine's thread.
    private func lent(to client: DatabaseLender.ClientHandle?) {
        draw()
        widgetsChanged()
        DispatchQueue.main.async {
            self.shared?(client?.resolve())
            self.schedule.request()
        }
    }

    /// The database of the account on show, as the main thread knows it.
    var shownDatabase: String { store(root).database }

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
            thread.run {
                over.withLock { $0 = true }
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
            if case .unavailable(let message) = self.databaseState {
                self.report(message)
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
        let outcome: (text: String?, trouble: String??, shouldSync: Bool) = await onThread {
            if case .unavailable(let message) = self.databaseState {
                self.report(message)
                return (nil, nil, false)
            }
            if self.left(database) { return (nil, nil, false) }
            let text = self.engine.call("request", request)
            if text == nil { self.report() } else if !reading { self.draw() }
            #if DEBUG
            let trouble: String?? = self.developing ? .some(text == nil ? self.engine.error() : nil) : nil
            #else
            let trouble: String?? = nil
            #endif
            if reading, let text {
                let page = String(request.prefix { !$0.isNewline })
                if WriteForm.shown(in: text) { self.pagesUnsettled[page] = 5 } else { self.pagesUnsettled[page] = nil }
            }
            return (text, trouble, !reading)
        }
        #if DEBUG
        if let trouble = outcome.trouble { await MainActor.run { pageTrouble = trouble } }
        #endif
        // What a form wrote goes to the server soon after, as a tap's does.
        if outcome.shouldSync { await MainActor.run { schedule.request() } }
        return outcome.text.flatMap(HTTPText.reply)
    }

    /// The app's widgets, if it has any. Given before `start`, they are drawn
    /// from the database as it opens, and after each change to its data.
    public var widgets: Widgets? {
        get { lock.withLock { keptWidgets } }
        set { lock.withLock { keptWidgets = newValue } }
    }

    /// Open the place a widget's tap names (DeepLink). False, and nothing
    /// happens, for a URL that names none this app lets links open.
    @MainActor @discardableResult
    public func open(_ url: URL) -> Bool {
        guard let widgets, let route = DeepLink.route(url, scheme: widgets.scheme, opens: widgets.opens.union([home]), views: views, server: site?.server) else { return false }
        go(to: route)
        return true
    }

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

    // A place a link opened is told so: a stranger may have written it.
    private var linked: Route?
    func comesByLink(_ route: Route) { linked = route }

    /// The person signed out: nothing of theirs is left on the widgets, and
    /// nothing that was about to be drawn is.
    public func clearWidgets() {
        thread.run {
            self.widgetsDue = false
            self.widgetsRetryNeeded = false
            if self.widgets?.forget() == false {
                Widgets.log.error("Could not clear widget snapshots on sign-out")
            }
        }
    }

    /// Draw the widgets that wait to be drawn, and do not wait longer.
    func drawWidgets() {
        thread.run { self.drawDueWidgets() }
    }

    // On the engine's thread, as the next two are. Many changes are one drawing.
    private func widgetsChanged() {
        guard let widgets else { return }
        guard !widgetsDue else { return }
        widgetsDue = true
        DispatchQueue.main.asyncAfter(deadline: .now() + widgets.wait) { [weak self] in self?.drawWidgets() }
    }

    private func drawDueWidgets() {
        guard widgetsDue || widgetsRetryNeeded, let widgets else { return }
        widgetsDue = false
        guard databaseState.unavailableMessage == nil else {
            widgetsRetryNeeded = true
            return
        }
        widgetsRetryNeeded = false
        // A server that does not answer is not asked for each.
        if !widgets.draw(owner: databaseState.store?.database ?? "", steadfast: engine.syncs, render: { engine.call("render", $0.input()) }) {
            widgetsRetryNeeded = true
        }
    }

    /// What the device can do, for this app's screens and pages.
    public var capabilities: Capabilities?

    // A tap on something the device does. The screen hears how it went under
    // the same action: what came of it in `values`, or an "error" there.
    private func performNative(_ action: String, args: [String: String], on route: Route) {
        Task { @MainActor in
            let before = await withCheckedContinuation { done in self.thread.run { done.resume(returning: self.databaseState) } }
            if case .unavailable(let message) = before {
                self.say(message)
                return
            }
            var values: [String: String]
            do {
                guard let capabilities else { throw Capabilities.Failure("This app was given no capabilities") }
                values = Capabilities.strings(try await capabilities.call(String(action.dropFirst("native:".count)), args))
            } catch {
                values = ["error": error.localizedDescription]
            }
            let answer = values
            let acted = await withCheckedContinuation { done in
                self.thread.run {
                    // Another account was opened while the person was asked.
                    guard self.databaseState == before else { return done.resume(returning: false) }
                    if case .unavailable(let message) = self.databaseState {
                        self.report(message)
                        return done.resume(returning: false)
                    }
                    self.act(action, args, answer, on: route)
                    self.draw()
                    done.resume(returning: true)
                }
            }
            if acted { self.schedule.request() }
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
        thread.run {
            let leaving = self.databaseState.store
            if leaving?.database == next.database || !self.engine.syncs {
                let another = leaving?.database != next.database
                let recovered = self.databaseState.unavailableMessage != nil
                self.databaseState = .open(next)
                self.clearRetainedStagedShell()
                return self.arrive(at: route, another: another, recovered: recovered)
            }
            let switched = OSAllocatedUnfairLock(initialState: false)
            let change: @Sendable () -> Void = {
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
                    self.arrive(at: route, another: true, recovered: recovered)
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
            self.network.asyncAfter(deadline: .now() + self.leaveWithin) { self.thread.run(change) }
        }
    }

    /// Fetch the page a `more` element stands for and hand it to the app,
    /// which keeps it and says whether more lies below.
    public func loadMore(_ key: String, query: String) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.loadMore(key, query: query) }
            return
        }
        guard syncsWithServer, paging[key] != .loading else { return }
        paging[key] = .loading
        thread.run {
            guard let store = self.databaseState.store else {
                if let message = self.databaseState.unavailableMessage { self.report(message) }
                return self.paged(key, failed: true)
            }
            self.network.async {
                let recordsAddress = "\(store.endpoint)/records?\(query)"
                let answer = HTTPHeader.isAddress(recordsAddress)
                    ? (Self.withHeaders("GET \(recordsAddress)\n", store.headers).map(self.exchange) ?? Transport.offline)
                    : Transport.offline
                let reply = Reply(answer)
                self.thread.run {
                    guard reply.ok, self.databaseState == .open(store) else {
                        if let message = self.databaseState.unavailableMessage { self.report(message) }
                        return self.paged(key, failed: true)
                    }
                    let input = Self.json(["key": key, "response": reply.body])
                    let kept = self.engine.call("history", input) != nil
                    if !kept { self.report() }
                    self.draw()
                    self.paged(key, failed: !kept)
                }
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

    /// Re-apply a quarantined local write so it queues a fresh outbox mutation.
    public func retryNotice(_ id: String, overrides: [String: String] = [:]) {
        resolveNotice("retry", id: id, overrides: overrides)
    }

    /// Fork a quarantined local write into a new record with a fresh UUID.
    public func forkNotice(_ id: String, overrides: [String: String] = [:]) {
        resolveNotice("fork", id: id, overrides: overrides)
    }

    /// Dismiss a quarantined sync notice without deleting its audit row.
    public func dismissNotice(_ id: String) {
        resolveNotice("dismiss", id: id, overrides: [:])
    }

    /// Amend a record's own last write, send it again or let it go
    /// (InstantRecord::WriteStatus).
    /// `done` is told on the main thread what was wrong, or nil.
    public func changeWrite(_ action: WriteAction, type: String, id: String, mutation: String = "", overrides: [String: String] = [:], done: ((String?) -> Void)? = nil) {
        let onDone = done.map(MainThreadBox.init)
        thread.run {
            let available = self.databaseState.unavailableMessage == nil
            let problem = self.change(action, type: type, id: id, mutation: mutation, overrides: overrides)
            DispatchQueue.main.async {
                if available && action.sends { self.schedule.request() }
                onDone?.takeOnMain()?(problem)
            }
        }
    }

    /// The same from a page's form. Answers what was wrong, or nil.
    func take(_ form: WriteForm, of database: String? = nil) async -> String? {
        let outcome: (problem: String?, shouldSync: Bool) = await onThread {
            if case .unavailable(let message) = self.databaseState {
                self.report(message)
                return (message, false)
            }
            if self.left(database) { return ("Another account was opened.", false) }
            let problem = self.change(form.action, type: form.type, id: form.id, mutation: form.mutation, overrides: form.overrides)
            return (problem, form.action.sends)
        }
        if outcome.shouldSync { await MainActor.run { schedule.request() } }
        return outcome.problem
    }

    // On the engine's thread.
    @discardableResult
    private func change(_ action: WriteAction, type: String, id: String, mutation: String, overrides: [String: String]) -> String? {
        if case .unavailable(let message) = databaseState {
            report(message)
            return message
        }
        let payload: [String: Any] = ["action": "write_" + action.rawValue, "type": type, "id": id, "mutation_id": mutation, "overrides": overrides]
        let input = Self.json(payload)
        guard let raw = engine.call("notices", input) else {
            report()
            return engine.error()
        }
        let response = Self.notices(raw)
        let problem = response?.ok == false ? response?.error ?? "The write could not be changed." : nil
        DispatchQueue.main.async {
            if let list = response?.notices { self.notices = list }
            if let problem { self.say(problem) }
        }
        draw()
        return problem
    }

    // The pages the library drew that show a write the server has yet to
    // answer. Screens are drawn after every pass, and a page when records
    // changed, which an accepted write does not. One stays here until it has
    // been drawn without, or was left: a page that is being filled in is not
    // drawn again at once, and one that is not in five passes is gone. The
    // engine's thread's.
    private var pagesUnsettled: [String: Int] = [:]

    private func followWrites() {
        // What a release's pages show of writes is not known here.
        guard !pagesUnsettled.isEmpty || lender.database != nil else { return }
        pagesUnsettled = pagesUnsettled.compactMapValues { $0 > 1 ? $0 - 1 : nil }
        DispatchQueue.main.async { self.changed?() }
    }

    // Follow the server's events while in front, from the database now open.
    // Called again when another database opens, which drops the request
    // held for the one that was left.
    private func follow() {
        stream.stop()
        #if DEBUG
        if Development.offline { return }
        #endif
        if inFront && engine.syncs && follows { stream.start() }
    }

    #if DEBUG
    /// Once the engine has booted: whether that is the Mac's.
    func develops() async -> Bool {
        await onThread { self.developing }
    }

    private var heardOffline = Development.offline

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

    /// Returns when everything asked of the app so far has run and its
    /// results have been published. For tests.
    func settle() {
        for _ in 0..<3 {
            thread.wait()
            network.sync(flags: .barrier) {}
        }
        thread.wait()
        if Thread.isMainThread {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        } else {
            DispatchQueue.main.sync {}
        }
    }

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

    // The screen a button is putting in another's place, until it is drawn,
    // and the one that was told it opened before it went there.
    private var coming: Route?
    private var told: Route?

    /// Draws a screen before `place` puts it in another's place, so that the
    /// one on show stays until there is something to see. What takes longer
    /// than `patience` goes there undrawn, for a tap that does nothing reads
    /// as a tap that was missed.
    @MainActor
    func ready(_ route: Route, patience: TimeInterval = 0.4, place: @escaping @MainActor @Sendable () -> Void) {
        guard route.isScreen, screens[route] == nil else { return place() }
        // A second tap on the same button.
        guard coming != route else { return }
        let from = (root: root, path: path, sheet: sheet, guests: guests)
        coming = route
        tellOpened(route)
        let put: @MainActor @Sendable (Node?) -> Void = { [weak self] node in
            guard let self, self.coming == route else { return }
            self.coming = nil
            // Who went elsewhere meanwhile is left there. A page or a view of
            // Swift is elsewhere too, so the whole stacks are compared.
            guard self.root == from.root, self.path == from.path, self.sheet == from.sheet, self.guests == from.guests else { return }
            if let node {
                self.locals.declare(node, on: route)
                self.screens[route] = node
            }
            // Some stacks tell of a new screen only once SwiftUI has seen it.
            self.told = route
            place()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                if self?.told == route { self?.told = nil }
            }
        }
        thread.run {
            let open = self.databaseState.unavailableMessage == nil
            // What opening it changed is asked before the next call to the
            // engine, which forgets it.
            if open, self.recordsChanged() {
                self.widgetsChanged()
                DispatchQueue.main.async { self.changed?() }
            }
            let node = open ? self.described(route) : nil
            DispatchQueue.main.async { MainActor.assumeIsolated { put(node) } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + patience) { MainActor.assumeIsolated { put(nil) } }
    }

    private func tellOpened(_ route: Route) {
        guard route.isScreen else { return }
        if told == route {
            told = nil
            return
        }
        if screens[route] == nil { locals.forget(route) }
        let args = linked == route ? ["from": "link"] : [:]
        linked = nil
        thread.run {
            if case .unavailable(let message) = self.databaseState {
                self.report(message)
                return
            }
            self.act("open", args, [:], on: route)
            // Opening may write, as marking a message read does.
            DispatchQueue.main.async { self.schedule.request() }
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

    // The schedule starts a pass on the main thread.
    private func pass() {
        passing += refreshing
        refreshing = []
        thread.run {
            if case .unavailable(let message) = self.databaseState {
                return self.ended(Outcome(ok: true, error: message))
            }
            guard let store = self.databaseState.store, self.engine.syncs, self.syncsWithServer else {
                // Nothing can sync. Say the pass ended, or the schedule
                // would wait for it and never start another.
                return self.ended(Outcome(ok: !self.engine.syncs || !self.syncsWithServer))
            }
            self.run(store) { outcome in
                self.ended(outcome)
                // A tap between the fetch and the hand-over changed what the
                // app wanted to send, or the server reset the database, which
                // then starts over. Either goes out with a pass of its own.
                if outcome.outdated { DispatchQueue.main.async { self.schedule.request() } }
            }
        }
    }

    // Where the stream client should ask, from the app's present cursor, and
    // the database that address belongs to.
    private func streamAddress() async -> (address: String, store: Store)? {
        await onThread {
            guard let store = self.databaseState.store else { return nil }
            let position = self.position()
            guard let cursor = position["cursor"], position["bootstrap"] == "ready" else { return nil }
            return ("\(store.endpoint)/events?after=\(cursor)\(Self.who(position))", store)
        }
    }

    // One event from the server, handed to the app. The screens are drawn
    // again when it says records changed. An event read for a database that
    // has since been left is not this one's and is dropped.
    func feed(_ event: String, from store: Store) async {
        await onThread {
            guard self.databaseState == .open(store) else { return }
            let heard = self.engine.call("stream", event)
            if heard == nil { self.report() }
            if self.recordsChanged() { self.draw(recordsChanged: true) }
            // The event reset the database, which now starts over. Notices
            // went with the rows they were about.
            if heard?.hasSuffix(" bootstrap=needed") == true {
                self.loadNoticesIfNeeded(from: self.position())
                DispatchQueue.main.async { self.schedule.request() }
            }
        }
    }

    // Everything below runs on the engine's thread, unless it says otherwise.

    // Whether `database`, when it is given, is not the one now open.
    private func left(_ database: String?) -> Bool {
        guard let database, let open = databaseState.store else { return false }
        return open.database != database
    }

    private struct Outcome: Sendable {
        var ok = false
        var pending = 0
        var offline = false
        var outdated = false
        var error: String?
        var nextRelease: TimeInterval?
    }

    private static let sqliteHeader = Data("SQLite format 3\0".utf8)

    /// One sync pass for `store`: ask the app what it will want, fetch that
    /// off this thread, then let the app sync against the answers alone.
    /// When a brand-new database needs a bootstrap and carries a schema
    /// fingerprint, try hydrating from a prebuilt SQLite shell via `ir_open`
    /// first, falling back seamlessly to `/bootstrap` on any miss or error.
    /// `then` runs on this thread when the pass has ended.
    private func run(_ store: Store, allowShell: Bool = true, then: @escaping @Sendable (Outcome) -> Void) {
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
            return hydrateFromShell(store, fingerprint: fingerprint, then: then)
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
                    let asked = request.prefix { $0 != "\n" }.replacingOccurrences(of: store.endpoint, with: "")
                    outcome.error = String(localized: "Could not sync: \(asked) answered \(reply.status)")
                }
            }
            let fetchedReplies = replies
            let fetchedOutcome = outcome
            self.thread.run {
                var outcome = fetchedOutcome
                // The database may have been changed for another while the
                // answers were fetched. They are not this one's.
                guard self.databaseState == .open(store) else { return then(outcome) }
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

    private func hydrateFromShell(_ store: Store, fingerprint: String, then: @escaping @Sendable (Outcome) -> Void) {
        let grantAddress = "\(store.endpoint)/shell?fingerprint=\(fingerprint)"
        let grantRequest = "GET \(grantAddress)\n"
        // On the engine's thread: no shell, so the rows are asked for.
        let bootstrap: @Sendable () -> Void = {
            guard self.databaseState == .open(store) else { return then(Outcome()) }
            self.run(store, allowShell: false, then: then)
        }
        network.async {
            // Whose shell it is follows from the account's headers.
            guard HTTPHeader.isAddress(grantAddress) else {
                return self.thread.run(bootstrap)
            }
            let grantAnswer = Self.withHeaders(grantRequest, store.headers).map(self.exchange) ?? Transport.offline
            let grantReply = Reply(grantAnswer)
            if grantReply.status == 0 {
                return self.thread.run { then(Outcome(offline: true)) }
            }
            guard grantReply.status == 200,
                  let grant = Self.object(grantReply.body),
                  let filePath = grant["path"] as? String,
                  filePath.hasPrefix("/shell/file"),
                  let cursor = grant["cursor"] as? Int,
                  cursor >= 0,
                  HTTPHeader.isAddress(store.endpoint + filePath),
                  let downloadAddress = store.headers.isEmpty ? store.endpoint + filePath : Self.withHeaders(store.endpoint + filePath + "\n", store.headers),
                  let fetched = self.download(downloadAddress),
                  fetched.status == 200,
                  fetched.data.count >= Self.sqliteHeader.count,
                  fetched.data.prefix(Self.sqliteHeader.count) == Self.sqliteHeader
            else {
                return self.thread.run(bootstrap)
            }
            let expectedIdentity = grant["identity"] as? String ?? ""
            let staged = store.database + ".shell.\(UUID().uuidString).tmp"
            let stagedURL = URL(fileURLWithPath: staged)
            do {
                try FileManager.default.createDirectory(at: stagedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fetched.data.write(to: stagedURL, options: .atomic)
            } catch {
                Self.removeSQLiteFiles(atPath: staged)
                return self.thread.run(bootstrap)
            }
            self.thread.run {
                let giveUp = {
                    Self.removeSQLiteFiles(atPath: staged)
                    bootstrap()
                }
                guard self.databaseState == .open(store), self.position()["bootstrap"] == "needed", self.pending() == 0 else { return giveUp() }
                // The file is about to be another.
                self.lender.letGo()
                guard self.engine.open(database: staged) else { return giveUp() }
                let state = self.position()
                let validCursor = state["bootstrap"] == "ready" && Int(state["cursor"] ?? "") == cursor
                let validIdentity = expectedIdentity.isEmpty || state["identity"] == expectedIdentity
                guard validCursor && validIdentity else {
                    if self.engine.open(database: store.database) {
                        self.clearRetainedStagedShell()
                        return giveUp()
                    }
                    let message = self.unavailableMessage(
                        context: "Could not reopen local database after rejecting shell",
                        engineError: self.engine.error()
                    )
                    self.enterUnavailable(message, retainingStagedShell: staged, then: then)
                    return
                }
                switch self.promoteShell(staged: staged, to: store.database) {
                case .promoted:
                    self.clearRetainedStagedShell()
                    self.draw()
                    self.widgetsChanged()
                    DispatchQueue.main.async { self.replaced?() }
                    // Hydrated and drawn; schedule an immediate catch-up pass from the shell's cursor.
                    then(Outcome(ok: true, pending: self.pending(), outdated: true, nextRelease: self.nextRelease()))
                case .rolledBack:
                    self.clearRetainedStagedShell()
                    return bootstrap()
                case .unavailable(let message):
                    self.enterUnavailable(message, retainingStagedShell: staged, then: then)
                }
            }
        }
    }

    private func promoteShell(staged: String, to target: String) -> ShellPromotion {
        let fm = FileManager.default
        let backup = target + ".shell-backup.\(UUID().uuidString).tmp"
        let allSuffixes = [""] + Self.companions
        var backedUp: [String] = []
        var backupCompleted = false

        func undoRestored(_ restored: [String]) {
            for suffix in restored.reversed() {
                let source = target + suffix
                let destination = backup + suffix
                if fm.fileExists(atPath: source) {
                    try? fm.moveItem(atPath: source, toPath: destination)
                }
            }
        }

        func restoreBackup() -> Error? {
            if backupCompleted {
                do {
                    // Remove the copied target file and any newly created target companions
                    // before putting the original database and its companions back.
                    for suffix in allSuffixes {
                        let path = target + suffix
                        if fm.fileExists(atPath: path) {
                            try fm.removeItem(atPath: path)
                        }
                    }
                } catch {
                    return error
                }
            }
            var restored: [String] = []
            do {
                for suffix in backedUp {
                    try fm.moveItem(atPath: backup + suffix, toPath: target + suffix)
                    restored.append(suffix)
                }
                return nil
            } catch {
                undoRestored(restored)
                return error
            }
        }

        func rollback(primaryError: String) -> ShellPromotion {
            if let restoreError = restoreBackup() {
                return .unavailable(unavailableMessage(
                    context: "Could not restore local database after shell promotion failed",
                    detail: restoreError.localizedDescription,
                    engineError: primaryError
                ))
            }
            guard engine.open(database: target) else {
                return .unavailable(unavailableMessage(
                    context: "Could not reopen local database after shell promotion failed",
                    detail: primaryError,
                    engineError: engine.error()
                ))
            }
            Self.removeSQLiteFiles(atPath: staged)
            return .rolledBack
        }

        do {
            for suffix in allSuffixes {
                let source = target + suffix
                if fm.fileExists(atPath: source) {
                    try fm.moveItem(atPath: source, toPath: backup + suffix)
                    backedUp.append(suffix)
                }
            }
            backupCompleted = true
            // Copy rather than move so `staged` remains on disk if `engine.open(target)`
            // fails and `NativeDatabase.open` rescues back to the previously open path.
            try fm.copyItem(atPath: staged, toPath: target)
            #if DEBUG
            if backedUp.contains("") { DevelopmentEngine.carry(from: backup, to: target) }
            #endif
            guard engine.open(database: target) else {
                return rollback(primaryError: engine.error())
            }
            Self.removeSQLiteFiles(atPath: staged)
            if !backedUp.isEmpty { Self.removeSQLiteFiles(atPath: backup) }
            return .promoted
        } catch {
            return rollback(primaryError: error.localizedDescription)
        }
    }

    private func enterUnavailable(_ message: String, retainingStagedShell staged: String, then: @escaping @Sendable (Outcome) -> Void) {
        lender.letGo()
        if let previous = retainedStagedShell, previous != staged {
            Self.removeSQLiteFiles(atPath: previous)
        }
        retainedStagedShell = staged
        databaseState = .unavailable(message)
        report(message)
        DispatchQueue.main.async { self.stream.stop() }
        then(Outcome(ok: true, error: message))
    }

    private func clearRetainedStagedShell() {
        guard let staged = retainedStagedShell else { return }
        retainedStagedShell = nil
        Self.removeSQLiteFiles(atPath: staged)
    }

    private func unavailableMessage(context: String, detail: String? = nil, engineError: String) -> String {
        let trimmedEngine = engineError.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedEngine.isEmpty { return "\(context): \(trimmedEngine)" }
        let trimmedDetail = detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedDetail.isEmpty { return "\(context): \(trimmedDetail)" }
        return "\(context)."
    }

    // What SQLite keeps beside a database file.
    private static let companions = ["-wal", "-shm", "-journal"]

    private static func removeSQLiteFiles(atPath path: String) {
        let fm = FileManager.default
        for suffix in [""] + companions {
            try? fm.removeItem(atPath: path + suffix)
        }
    }

    private func ended(_ outcome: Outcome) {
        draw()
        if widgetsRetryNeeded { drawDueWidgets() }
        DispatchQueue.main.async {
            self.fetchingFirst = false
            self.status.pending = outcome.pending
            self.status.offline = outcome.offline
            if let error = outcome.error { self.status.syncError = error } else if outcome.ok { self.status.syncError = "" }
            // The server answers again, so a page that could not be had is asked
            // for once its place is on show.
            if outcome.ok, self.paging.values.contains(.failed) { self.paging = self.paging.filter { $0.value != .failed } }
            self.schedule.finished(ok: outcome.ok, pending: outcome.pending, nextRelease: outcome.nextRelease)
            let waiting = self.passing
            self.passing = []
            waiting.forEach { $0() }
        }
    }

    // On the engine's thread. Nil when it cannot be drawn.
    private func described(_ route: Route) -> Node? {
        engine.call("render", route.input()).flatMap { try? Node(json: $0) }
    }

    // The first screen changes. It is drawn here, on the engine's thread,
    // from the database now open, and shown together with the change, so
    // its rows are on screen before anything is fetched. Only a database
    // that has never synced has nothing to show yet.
    private func arrive(at route: Route, another: Bool, recovered: Bool = false) {
        let drawn = described(route)
        let (pos, first) = opened()
        loadNoticesIfNeeded(from: pos)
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
        DispatchQueue.main.async {
            let fresh = another || self.root != route
            if recovered {
                self.status.error = ""
                self.status.syncError = ""
                self.undrawn = false
            }
            self.root = route
            self.switched?()
            // Also when its first screen could not be drawn.
            if another {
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

    private func paged(_ key: String, failed: Bool) {
        DispatchQueue.main.async { self.paging[key] = failed ? .failed : nil }
    }

    @discardableResult
    private func act(_ action: String, _ args: [String: String], _ values: [String: String], on route: Route) -> Bool {
        if case .unavailable(let message) = databaseState {
            report(message)
            return false
        }
        if engine.call("action", route.input(action: action, args: args, values: values)) != nil { return true }
        report()
        return false
    }

    /// The app's own account of where it is: cursor, pending, bootstrap, identity.
    private func position() -> [String: String] {
        guard databaseState.unavailableMessage == nil else { return [:] }
        var fields: [String: String] = [:]
        for field in (engine.call("cursor", "") ?? "").split(separator: " ") {
            let pair = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2 { fields[String(pair[0])] = String(pair[1]) }
        }
        return fields
    }

    /// Where a database just opened is, and whether its first sync is to come.
    private func opened() -> (position: [String: String], first: Bool) {
        let position = engine.syncs ? position() : [:]
        return (position, syncsWithServer && position["bootstrap"] == "needed")
    }

    private func pending() -> Int {
        Int(position()["pending"] ?? "") ?? 0
    }

    private func nextRelease() -> TimeInterval? {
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
    private func draw(recordsChanged: Bool? = nil) {
        if case .unavailable(let message) = databaseState {
            report(message)
            return
        }
        let changed = recordsChanged ?? self.recordsChanged()
        if changed { DispatchQueue.main.async { self.changed?() } }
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

    private func report() {
        report(engine.error())
    }

    private func report(_ message: String) {
        DispatchQueue.main.async { self.say(message) }
    }

    // On the main thread. It stays until it is dismissed.
    private func say(_ error: String) {
        status.error = error
        undrawn = false
    }

    private func resolveNotice(_ action: String, id: String, overrides: [String: String]) {
        let payload: [String: Any] = ["action": action, "id": id, "overrides": overrides]
        let input = Self.json(payload)
        thread.run {
            if case .unavailable(let message) = self.databaseState {
                self.report(message)
                return
            }
            guard let raw = self.engine.call("notices", input) else {
                self.report()
                return
            }
            if let response = Self.notices(raw) {
                DispatchQueue.main.async {
                    if let list = response.notices { self.notices = list }
                    if !response.ok, let message = response.error { self.say(message) }
                }
            }
            self.draw()
            if action == "retry" || action == "fork" {
                DispatchQueue.main.async { self.schedule.request() }
            }
        }
    }

    private func loadNoticesIfNeeded(from position: [String: String]) {
        let count = Int(position["notices"] ?? "") ?? 0
        guard count > 0 else {
            DispatchQueue.main.async { self.notices = [] }
            return
        }
        guard let raw = engine.call("notices", "{\"action\":\"list\"}"),
              let response = Self.notices(raw),
              let list = response.notices else { return }
        DispatchQueue.main.async { self.notices = list }
    }

    // Whether the last call says records changed. The notices that came
    // with it are taken in.
    private func recordsChanged() -> Bool {
        let signal = NoticeSignal.parse(engine.notice())
        if !signal.syncNotices.isEmpty { mergeNotices(signal.syncNotices) }
        return signal.recordsChanged
    }

    private func mergeNotices(_ incoming: [SyncNotice]) {
        DispatchQueue.main.async {
            var merged = incoming
            let incomingIds = Set(incoming.map(\.id))
            for existing in self.notices where !incomingIds.contains(existing.id) {
                merged.append(existing)
            }
            self.notices = merged
        }
    }

    private static func notices(_ raw: String) -> SyncNoticesResponse? {
        try? JSONDecoder().decode(SyncNoticesResponse.self, from: Data(raw.utf8))
    }

    private static func json(_ object: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    private static func object(_ json: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }

    static func withHeaders(_ request: String, _ headers: [String: String]) -> String? {
        guard !headers.isEmpty else { return request }
        guard let block = HTTPHeader.formattedBlock(headers),
              let newline = request.firstIndex(of: "\n") else { return nil }
        let line = request[..<newline]
        let body = request[request.index(after: newline)...]
        return "\(line)\n\(block)\n\n\(body)"
    }
}
