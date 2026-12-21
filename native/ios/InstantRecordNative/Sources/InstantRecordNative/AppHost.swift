import Combine
import Foundation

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
///   stale database), `leaveTimeout` (active cancellable `DispatchWorkItem` for
///   a pending `leaveWithin` fallback, cancelled outside `lock` when switching,
///   when superseded by `start()`/`replace(with:)`, or in `deinit`), and
///   `storePublicationFence` (engine-thread committed
///   publication fence so superseded `start()` and `arrive(at:)` main-thread
///   completions do not clobber the active store while preserving consistency
///   when a subsequent `replace(with:)` fails `engine.open` and carrying
///   forward unapplied store-switch metadata), `activeComingToken` (mirrors
///   `coming.token` so engine-thread `ready` work skips rendering a superseded
///   or timed-out route; cleared by `markComingPlaced(_:)` when placed while
///   leaving the token in `readyTokens`), `readyTokens` (`Set<UInt64>` of live
///   ready tokens whose engine-thread `act("open")` has not yet been cancelled
///   or finished, pruned on completion, supersession, aborted `put`, or
///   `clearReadyState()` so cancelled `ready()` calls skip `act("open")` while
///   timed-out placed routes still execute `open` once), and `nativeTasks` (active
///   `performNativeTask` and `performClipboardWrite` capability tasks keyed by
///   UUID with their optional bound `storeEpoch`; store-bound tasks are
///   drained under `lock` and cancelled outside `lock` on store transitions,
///   all active tasks are cancelled in `deinit`, and none are cancelled by
///   same-store `askerChanged()`). Lock ordering is strictly
///   `AppHost.lock` -> `LocalState.lock` -> `LocalState.Box.lock`, never
///   inverted.
/// - Engine-thread-only (`thread`, plus `deinit` for `retainedStagedShell`):
///   `databaseState`, `retainedStagedShell`, `prepared`, `unanswered`,
///   `widgetsDue`, `widgetsRetryNeeded`, `pagesUnsettled`.
/// - Main-thread-only (UI / `@MainActor` / `DispatchQueue.main`): all `@Published`
///   properties (`screens`, `status`, `notices`, `fetchingFirst`, `paging`,
///   `typed`, `root`, `path`, `sheet`, and DEBUG `screenTrouble`/`pageTrouble`),
///   `guests`, `site`, `schedule`, `refreshing` and `passing` (plus `deinit`
///   to drain pending `RefreshWaiter` continuations), `inFront`, `undrawn`,
///   `changed`, `switched`, `replaced`, `shared`, `linked`, `coming` and
///   `told` (`TimedRoute`, with timers cancelled in `deinit`),
///   `capabilities`, and
///   DEBUG `redrawn`/`heardOffline`/`scheduleReadyTimeout`. Public imperative entry points that touch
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
    @Published public internal(set) var root: Route
    /// The screens pushed over the first one.
    @Published public var path: [Route] = [] {
        didSet {
            if path != oldValue { clearComing() }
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
            clearComing()
            if let sheet { tellOpened(sheet) }
            show()
        }
    }
    // Screens on show in another's stack, such as one a web page opened.
    var guests: [ObjectIdentifier: [Route]] = [:]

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
    let store: (Route) -> Store
    private let transport: Transport
    let exchange: (String) -> String
    let download: (String) -> (status: Int, data: Data)?
    let shellFingerprint: String
    let follows: Bool
    let syncsWithServer: Bool
    let leaveWithin: TimeInterval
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
    var nativeTasks: [UUID: NativeTaskEntry] = [:]
    var replaceGeneration: UInt64 = 0
    var leaveTimeout: (generation: UInt64, item: DispatchWorkItem)?
    var storePublicationFence = StorePublicationFence()
    var activeComingToken: UInt64?
    var readyTokens: Set<UInt64> = []
    // Main-thread-only flag set while flushing a versioned off-main delta to `typed`.
    var flushingTypedToMain = false
    var schedule: SyncSchedule!
    var stream: StreamClient!
    // Who waits for a pass, and who for the one that is running.
    var refreshing: [RefreshWaiter] = []
    var passing: [RefreshWaiter] = []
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
    var linked: Route?

    var coming = TimedRoute()
    var told = TimedRoute()
    #if DEBUG
    var scheduleReadyTimeout: TimedRoute.TimerScheduler = TimedRoute.defaultScheduleTimeout
    #endif

    /// What the device can do, for this app's screens and pages.
    public var capabilities: Capabilities?

    #if DEBUG
    var heardOffline = Development.offline
    #endif

    deinit {
        clearReadyState()
        let pendingRefresh = refreshing
        let pendingPass = passing
        refreshing = []
        passing = []
        for waiter in pendingRefresh { waiter.resume() }
        for waiter in pendingPass { waiter.resume() }
        let (pendingNativeTasks, pendingLeaveTimeout) = lock.withLock { () -> ([Task<Void, Never>], DispatchWorkItem?) in
            let tasks = nativeTasks.values.compactMap(\.task)
            nativeTasks = [:]
            let timeout = leaveTimeout?.item
            leaveTimeout = nil
            return (tasks, timeout)
        }
        pendingLeaveTimeout?.cancel()
        for task in pendingNativeTasks { task.cancel() }
        if let lender {
            lender.close()
            thread.stop(finishing: { lender.letGo() })
        } else {
            thread.stop()
        }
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
        self.leaveWithin = leaveWithin.isFinite && leaveWithin >= 0 ? leaveWithin : 1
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
}
