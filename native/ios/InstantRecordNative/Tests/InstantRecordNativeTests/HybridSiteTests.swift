import CryptoKit
import Foundation
import WebKit
import XCTest
@testable import InstantRecordNative

private final class StubEnginePages: EnginePages {
    func begin() -> (size: Int, count: Int, version: Int)? { nil }
    func read(first: Int, count: Int) -> Data? { nil }
    func commit(_ numbers: [UInt32], _ data: Data, count: Int) -> Bool { false }
    func rollback() {}
    func copy(to path: String) -> Bool {
        FileManager.default.createFile(atPath: path, contents: Data())
    }
    func close() {}
}

private final class SequencedRoutesEngine: Engine, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [String?]
    private var blockedIndex: Int?
    private var callCount = 0
    private var entered = false
    private let routesEnteredWaiter: AppHost.OneShotWaiter<Void>?
    let releaseBlocked = DispatchSemaphore(value: 0)
    private var syncPlanReply: String?
    private var blockSyncPlan: Bool
    private var syncPlanEntered = false
    let releaseSyncPlan = DispatchSemaphore(value: 0)

    init(
        responses: [String?],
        blockOnCallIndex: Int? = nil,
        routesEnteredWaiter: AppHost.OneShotWaiter<Void>? = nil,
        syncPlanReply: String? = nil,
        blockSyncPlan: Bool = false
    ) {
        self.responses = responses
        self.blockedIndex = blockOnCallIndex
        self.routesEnteredWaiter = routesEnteredWaiter
        self.syncPlanReply = syncPlanReply
        self.blockSyncPlan = blockSyncPlan
    }

    var routeCallCount: Int { lock.withLock { callCount } }
    var didEnterBlocked: Bool { lock.withLock { entered } }
    var didEnterSyncPlan: Bool { lock.withLock { syncPlanEntered } }

    func armSyncPlanBlock() {
        lock.withLock {
            blockSyncPlan = true
            syncPlanEntered = false
        }
    }

    func boot(database: String) -> Bool { true }
    func open(database: String) -> Bool { true }
    func notice() -> String { "" }
    func error() -> String { "" }
    func onExchange(_ answer: @escaping (String) -> String) {}
    func pages(of database: String) -> EnginePages? {
        lock.withLock { syncPlanReply != nil ? StubEnginePages() : nil }
    }

    func call(_ entry: String, _ input: String) -> String? {
        if entry == "sync_plan" {
            let (shouldBlock, reply): (Bool, String?) = lock.withLock {
                if blockSyncPlan { syncPlanEntered = true }
                return (blockSyncPlan, syncPlanReply)
            }
            if shouldBlock {
                releaseSyncPlan.wait()
            }
            return reply
        }
        guard entry == "routes" else { return "" }
        let (shouldBlock, reply): (Bool, String?) = lock.withLock {
            let current = callCount
            callCount += 1
            let text: String? = current < responses.count ? responses[current] : (responses.last ?? "")
            let block = blockedIndex == current
            if block { entered = true }
            return (block, text)
        }
        if shouldBlock {
            routesEnteredWaiter?.resolve(())
            releaseBlocked.wait()
        }
        return reply
    }
}

private final class ReleaseFixtureStore: @unchecked Sendable {
    private let lock = NSLock()
    private let key = Curve25519.Signing.PrivateKey()
    private var served: [String: Data] = [:]
    private var blockPaths: Set<String> = []
    private var entered = false
    let releaseFetch = DispatchSemaphore(value: 0)

    var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }
    var didEnterBlockedFetch: Bool { lock.withLock { entered } }

    func publish(_ number: Int, html: String, routes: [String] = ["GET /todo"], database: String? = nil) throws {
        let data = Data(html.utf8)
        let digest = Releases.sum(data)
        let list = try JSONEncoder().encode(Releases.List(number: number, requires: 1, routes: routes, files: ["index.html": digest], database: database))
        let envelope = try JSONEncoder().encode([
            "list": String(decoding: list, as: UTF8.self),
            "signature": key.signature(for: list).base64EncodedString(),
        ])
        lock.withLock {
            served["files/\(digest)"] = data
            served["release.json"] = envelope
        }
    }

    func block(path: String) {
        lock.withLock {
            blockPaths.insert(path)
            entered = false
        }
    }

    func fetch(_ url: URL) async throws -> Data {
        let path = url.path.replacingOccurrences(of: "/r/", with: "")
        let shouldBlock: Bool = lock.withLock {
            let block = blockPaths.contains(path)
            if block { entered = true }
            return block
        }
        if shouldBlock {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().async { [releaseFetch] in
                    releaseFetch.wait()
                    continuation.resume()
                }
            }
        }
        guard let data = lock.withLock({ served[path] }) else { throw Releases.Trouble.unreachable }
        return data
    }
}

private final class BlockingRequestEngine: Engine, @unchecked Sendable {
    let requestEntered = AppHost.OneShotWaiter<Void>()
    let releaseRequest = DispatchSemaphore(value: 0)
    private let routesReply: String

    init(routes: String) {
        routesReply = routes
    }

    func boot(database: String) -> Bool { true }
    func open(database: String) -> Bool { true }
    func notice() -> String { "" }
    func error() -> String { "" }
    func onExchange(_ answer: @escaping (String) -> String) {}

    func call(_ entry: String, _ input: String) -> String? {
        if entry == "routes" { return routesReply }
        if entry == "request" {
            requestEntered.resolve(())
            releaseRequest.wait()
            return "200\nContent-Type: text/html; charset=utf-8\n\n<p>ok</p>"
        }
        return ""
    }
}

private final class SiteSchemeTaskStub: NSObject, WKURLSchemeTask {
    let request: URLRequest
    var errors: [Error] = []

    init(_ request: URLRequest) {
        self.request = request
    }

    func didReceive(_ response: URLResponse) {}
    func didReceive(_ data: Data) {}
    func didFinish() {}
    func didFailWithError(_ error: Error) {
        errors.append(error)
    }
}

@MainActor
final class HybridSiteTests: XCTestCase {
    private let server = URL(string: "http://localhost:3999")!

    private func wait(_ what: String, _ until: () async throws -> Bool) async throws {
        for _ in 0..<200 {
            if try await until() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Waited in vain: \(what)")
    }

    private func loadSpyTab(on site: HybridSite) async throws -> HybridTab {
        let tab = HybridTab(site: site, path: "/")
        let html = """
        <!doctype html>
        <html>
        <body>
        <script>
        window.drawnHistory = [];
        window.routeCallCount = 0;
        const install = () => {
          window.instantRecordHybrid = {
            gather() {},
            back() {},
            routes(patterns, drawn) {
              window.routeCallCount += 1;
              window.drawnHistory.push(drawn);
            }
          };
          window.spyReady = true;
        };
        install();
        </script>
        </body>
        </html>
        """
        tab.web.loadSimulatedRequest(URLRequest(url: URL(string: "http://localhost:3999/orders")!), responseHTML: html)
        try await wait("spy ready and initial navigation settled") {
            guard !tab.web.isLoading else { return false }
            let state = (try await tab.web.callAsyncJavaScript("return [window.spyReady === true, window.routeCallCount || 0]", contentWorld: .page)) as? [Any]
            let ready = state?.first as? Bool == true
            let calls = state?.last as? Int ?? 0
            return ready && calls >= 1
        }
        return tab
    }

    func testHoldDeduplicatesSameTabAndDoesNotRetainTabs() async throws {
        let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        let tab = try await loadSpyTab(on: site)

        site.hold(tab)
        site.hold(tab)

        weak var weakEphemeral: HybridTab?
        autoreleasepool {
            let ephemeral = HybridTab(site: site, path: "/")
            weakEphemeral = ephemeral
            site.hold(ephemeral)
        }
        XCTAssertNil(weakEphemeral)
        site.hold(tab)

        _ = try await tab.web.callAsyncJavaScript("window.routeCallCount = 0", contentWorld: .page)
        site.tellRoutes()

        try await wait("tellRoutes delivered") {
            let count = (try await tab.web.callAsyncJavaScript("return window.routeCallCount", contentWorld: .page)) as? Int ?? 0
            return count >= 1
        }
        let finalCount = (try await tab.web.callAsyncJavaScript("return window.routeCallCount", contentWorld: .page)) as? Int
        XCTAssertEqual(finalCount, 1)
    }

    func testAccountSwitchSequencesLearnAndNotifiesTabsWithLatestRoutes() async throws {
        let engine = SequencedRoutesEngine(
            responses: ["GET /initial", "GET /stale_account", "GET /latest_account"],
            blockOnCallIndex: 1
        )
        let app = AppHost(
            engine: engine,
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: "d", endpoint: "e") },
            exchange: { _ in "0\n" },
            reachability: ManualReachability()
        )
        app.start()

        let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        let pages = LocalPages(app: app, server: server)
        site.draw(with: app, pages: pages)

        try await wait("initial learn") {
            pages.routes == LocalRoute.all("GET /initial")
        }

        let tab = try await loadSpyTab(on: site)
        _ = try await tab.web.callAsyncJavaScript("window.drawnHistory = []", contentWorld: .page)

        var released = false
        defer { if !released { engine.releaseBlocked.signal() } }

        app.switched?()
        try await wait("switch #1 entered engine.call(routes)") { engine.didEnterBlocked }

        app.switched?()
        app.switched?()

        released = true
        engine.releaseBlocked.signal()

        try await wait("latest routes learned and sent to tab") {
            let history = (try await tab.web.callAsyncJavaScript("return window.drawnHistory", contentWorld: .page)) as? [[String]] ?? []
            return pages.routes == LocalRoute.all("GET /latest_account") && history.last == ["^/latest_account/?$"]
        }

        let history = (try await tab.web.callAsyncJavaScript("return window.drawnHistory", contentWorld: .page)) as? [[String]] ?? []
        XCTAssertEqual(pages.routes, LocalRoute.all("GET /latest_account"))
        XCTAssertFalse(history.contains(["^/stale_account/?$"]), "superseded learn must not push stale routes: \(history)")
        XCTAssertEqual(history.last, ["^/latest_account/?$"])
        XCTAssertEqual(engine.routeCallCount, 3, "middle superseded switch should be skipped before fetching routes")
    }

    func testRedrawingWithNewLocalPagesSupersedesInFlightLearnAndDetachesOldApp() async throws {
        let oldEngine = SequencedRoutesEngine(responses: ["GET /old_app"], blockOnCallIndex: 0)
        let oldApp = AppHost(
            engine: oldEngine,
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: "d1", endpoint: "e1") },
            exchange: { _ in "0\n" },
            reachability: ManualReachability()
        )
        oldApp.start()

        let newEngine = SequencedRoutesEngine(responses: ["GET /new_app"])
        let newApp = AppHost(
            engine: newEngine,
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: "d2", endpoint: "e2") },
            exchange: { _ in "0\n" },
            reachability: ManualReachability()
        )
        newApp.start()

        let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        let tab = try await loadSpyTab(on: site)
        _ = try await tab.web.callAsyncJavaScript("window.drawnHistory = []", contentWorld: .page)

        var released = false
        defer { if !released { oldEngine.releaseBlocked.signal() } }

        let oldPages = LocalPages(app: oldApp, server: server)
        site.draw(with: oldApp, pages: oldPages)
        try await wait("old app entered engine.call(routes)") { oldEngine.didEnterBlocked }

        let newPages = LocalPages(app: newApp, server: server)
        site.draw(with: newApp, pages: newPages)
        XCTAssertEqual(newEngine.routeCallCount, 0)
        released = true
        oldEngine.releaseBlocked.signal()

        try await wait("new app routes notified") {
            let history = (try await tab.web.callAsyncJavaScript("return window.drawnHistory", contentWorld: .page)) as? [[String]] ?? []
            return newPages.routes == LocalRoute.all("GET /new_app") && history.last == ["^/new_app/?$"]
        }

        let history = (try await tab.web.callAsyncJavaScript("return window.drawnHistory", contentWorld: .page)) as? [[String]] ?? []
        XCTAssertEqual(history, [["^/new_app/?$"]], "superseded draw must not push premature or stale routes: \(history)")
        XCTAssertNil(oldApp.switched)
        XCTAssertNil(oldApp.changed)
        XCTAssertNil(oldApp.replaced)
        XCTAssertNil(oldApp.shared)
        #if DEBUG
        XCTAssertNil(oldApp.redrawn)
        #endif

        site.draw(with: nil)
        XCTAssertNil(site.app)
        XCTAssertNil(newApp.switched)
        XCTAssertNil(newApp.changed)
    }

    func testCancelledSwitchDoesNotWriteStaleRoutesWhenNextFetchReturnsNil() async throws {
        let engine = SequencedRoutesEngine(
            responses: ["GET /initial", "GET /stale_account", nil],
            blockOnCallIndex: 1
        )
        let app = AppHost(
            engine: engine,
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: "d", endpoint: "e") },
            exchange: { _ in "0\n" },
            reachability: ManualReachability()
        )
        app.start()

        let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        let pages = LocalPages(app: app, server: server)
        site.draw(with: app, pages: pages)
        try await wait("initial learn") { pages.routes == LocalRoute.all("GET /initial") }

        let tab = try await loadSpyTab(on: site)
        _ = try await tab.web.callAsyncJavaScript("window.drawnHistory = []", contentWorld: .page)

        var released = false
        defer { if !released { engine.releaseBlocked.signal() } }

        app.switched?()
        try await wait("switch #1 entered engine.call(routes)") { engine.didEnterBlocked }

        app.switched?()
        released = true
        engine.releaseBlocked.signal()

        try await wait("second switch finished nil fetch") { engine.routeCallCount == 3 }
        try await wait("post-switch tellRoutes delivered") {
            let history = (try await tab.web.callAsyncJavaScript("return window.drawnHistory", contentWorld: .page)) as? [[String]] ?? []
            return history.count >= 3
        }

        let history = (try await tab.web.callAsyncJavaScript("return window.drawnHistory", contentWorld: .page)) as? [[String]] ?? []
        XCTAssertEqual(pages.routes, [])
        XCTAssertFalse(history.contains(["^/stale_account/?$"]), "cancelled switch must not populate or broadcast stale routes: \(history)")
    }

    func testDrawSupersededWhileWaitingOnSettledDoesNotFetchRoutes() async throws {
        let oldEngine = SequencedRoutesEngine(responses: ["GET /old_app"])
        let oldApp = AppHost(
            engine: oldEngine,
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: "d1", endpoint: "e1") },
            exchange: { _ in "0\n" },
            reachability: ManualReachability()
        )
        oldApp.start()

        let newEngine = SequencedRoutesEngine(responses: ["GET /new_app"])
        let newApp = AppHost(
            engine: newEngine,
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: "d2", endpoint: "e2") },
            exchange: { _ in "0\n" },
            reachability: ManualReachability()
        )
        newApp.start()

        let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        var releaseSettled: CheckedContinuation<Void, Never>?
        let gate = Task<Void, Never> {
            await withCheckedContinuation { continuation in
                releaseSettled = continuation
            }
        }
        site.hold(until: gate)

        let oldPages = LocalPages(app: oldApp, server: server)
        site.draw(with: oldApp, pages: oldPages)
        try await wait("settled gate registered") { releaseSettled != nil }

        let newPages = LocalPages(app: newApp, server: server)
        site.draw(with: newApp, pages: newPages)
        releaseSettled?.resume()

        try await wait("new app learned after settled") { newPages.routes == LocalRoute.all("GET /new_app") }
        XCTAssertEqual(oldEngine.routeCallCount, 0)
        XCTAssertEqual(oldPages.routes, [])
    }

    #if DEBUG
    func testDebugRedrawnSupersedingSwitchStillNotifiesRemoteTabs() async throws {
        let engine = SequencedRoutesEngine(
            responses: ["GET /initial", "GET /stale_account", "GET /redrawn_route"],
            blockOnCallIndex: 1
        )
        let app = AppHost(
            engine: engine,
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: "d", endpoint: "e") },
            exchange: { _ in "0\n" },
            reachability: ManualReachability()
        )
        app.start()

        let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        let pages = LocalPages(app: app, server: server)
        site.draw(with: app, pages: pages)
        try await wait("initial learn") { pages.routes == LocalRoute.all("GET /initial") }

        let remoteTab = try await loadSpyTab(on: site)
        _ = try await remoteTab.web.callAsyncJavaScript("window.drawnHistory = []", contentWorld: .page)

        var released = false
        defer { if !released { engine.releaseBlocked.signal() } }

        app.switched?()
        try await wait("switch entered engine.call(routes)") { engine.didEnterBlocked }

        app.redrawn?()
        released = true
        engine.releaseBlocked.signal()

        try await wait("remote tab received redrawn route") {
            let history = (try await remoteTab.web.callAsyncJavaScript("return window.drawnHistory", contentWorld: .page)) as? [[String]] ?? []
            return pages.routes == LocalRoute.all("GET /redrawn_route") && history.last == ["^/redrawn_route/?$"]
        }

        let history = (try await remoteTab.web.callAsyncJavaScript("return window.drawnHistory", contentWorld: .page)) as? [[String]] ?? []
        XCTAssertEqual(history.last, ["^/redrawn_route/?$"])
        XCTAssertFalse(history.contains(["^/stale_account/?$"]))
    }
    #endif

    func testWatchAccountSwitchNotifiesAndIsolatesAcrossUnwatch() {
        let engine = SequencedRoutesEngine(responses: ["GET /initial"])
        let app = AppHost(
            engine: engine,
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: "d", endpoint: "e") },
            exchange: { _ in "0\n" },
            reachability: ManualReachability()
        )
        app.start()

        let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        site.draw(with: app, pages: LocalPages(app: app, server: server))

        let firstID = UUID()
        let secondID = UUID()
        var firstCalls = 0
        var secondCalls = 0
        site.watchAccountSwitch(firstID) { firstCalls += 1 }
        site.watchAccountSwitch(secondID) { secondCalls += 1 }
        site.unwatchAccountSwitch(firstID)

        app.switched?()
        XCTAssertEqual(firstCalls, 0)
        XCTAssertEqual(secondCalls, 1)
    }

    func testWatchSwitchDetachesOldAppAcrossReattachmentAndSkipsTurnWhenLocalIsNil() async throws {
        let firstEngine = SequencedRoutesEngine(responses: ["GET /first"])
        let firstApp = AppHost(
            engine: firstEngine,
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: "d1", endpoint: "e1") },
            exchange: { _ in "0\n" },
            reachability: ManualReachability()
        )
        firstApp.start()

        let secondEngine = SequencedRoutesEngine(responses: ["GET /second"])
        let secondApp = AppHost(
            engine: secondEngine,
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: "d2", endpoint: "e2") },
            exchange: { _ in "0\n" },
            reachability: ManualReachability()
        )
        secondApp.start()

        let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        let spyTab = try await loadSpyTab(on: site)
        _ = try await spyTab.web.callAsyncJavaScript("window.routeCallCount = 0", contentWorld: .page)

        var switches = 0
        site.watchAccountSwitch(UUID()) { switches += 1 }

        // Attach via watchSwitch (as when drawsPages == false, local == nil).
        site.watchSwitch(on: firstApp)
        XCTAssertNil(site.local)
        XCTAssertNotNil(firstApp.switched)

        firstApp.switched?()
        XCTAssertEqual(switches, 1)
        XCTAssertTrue(site.switched)
        try await Task.sleep(nanoseconds: 100_000_000)
        let routeCallsWhenLocalNil = (try await spyTab.web.callAsyncJavaScript("return window.routeCallCount", contentWorld: .page)) as? Int
        XCTAssertEqual(routeCallsWhenLocalNil, 0, "accountChanged with local == nil must not unnecessarily call turn(to: nil) / tellRoutes()")

        // Reattaching via draw(with: secondApp) must detach firstApp.switched.
        site.draw(with: secondApp, pages: LocalPages(app: secondApp, server: server))
        XCTAssertNil(firstApp.switched, "reattaching via draw(with:) must detach previously watched switchApp")
        XCTAssertNotNil(secondApp.switched)

        firstApp.switched?()
        XCTAssertEqual(switches, 1)

        secondApp.switched?()
        XCTAssertEqual(switches, 2)

        // Detaching via draw(with: nil) also clears secondApp.switched.
        site.draw(with: nil)
        XCTAssertNil(secondApp.switched)

        // Detaching a watchSwitch-only app via draw(with: nil) also clears its hook.
        site.watchSwitch(on: firstApp)
        XCTAssertNotNil(firstApp.switched)
        site.draw(with: nil)
        XCTAssertNil(firstApp.switched)
    }

    // MARK: - Release fencing across account switches and LocalPages replacement

    private func makeTempDBPath() -> String {
        let file = FileManager.default.temporaryDirectory.appending(path: "hybrid-site-db-\(UUID().uuidString).sqlite3")
        FileManager.default.createFile(atPath: file.path, contents: Data())
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return file.path
    }

    private func makeReleaseFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hybrid-site-releases-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func makeReleases(store: ReleaseFixtureStore, built: Int = 0, folder: URL) throws -> Releases {
        try XCTUnwrap(Releases(
            source: URL(string: "https://app.test/r")!,
            key: store.publicKey,
            built: built,
            folder: folder,
            fetch: { try await store.fetch($0) }
        ))
    }

    private func openingCount(in folder: URL) -> Int? {
        (try? String(contentsOf: folder.appending(path: "opening"), encoding: .utf8))
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    func testStartDoesNotActivateNonSharedReleaseAfterPriorAccountSwitch() async throws {
        let store = ReleaseFixtureStore()
        try store.publish(2, html: "<body><p>two</p></body>")
        let folder = makeReleaseFolder()
        let releases = try makeReleases(store: store, folder: folder)
        _ = try await releases.take()
        try await releases.use(2, shares: false)
        XCTAssertEqual(openingCount(in: folder), 0)

        let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        site.draw(with: nil, pages: LocalPages(app: nil, server: server, bundled: nil))

        site.accountChanged()
        XCTAssertTrue(site.switched)

        await site.start(with: releases)

        XCTAssertNil(site.local?.release, "start(with:) must not activate a stale account's non-shared release after accountChanged()")
        XCTAssertNil(site.opening)
        XCTAssertEqual(openingCount(in: folder), 0, "skipped start must not consume a launch try")
    }

    func testStartFencesAccountSwitchAndLocalReplacementDuringAppSharesSuspension() async throws {
        let schema = #"{"fingerprint":"abc123"}"#

        // 1. Account switch while start(with:) is suspended inside appShares.
        do {
            let store = ReleaseFixtureStore()
            try store.publish(2, html: "<body><p>shared</p></body>", database: "\(Releases.database)-abc123")
            let folder = makeReleaseFolder()
            let releases = try makeReleases(store: store, folder: folder)
            _ = try await releases.take()
            try await releases.use(2, shares: true)

            let dbPath = makeTempDBPath()
            let engine = SequencedRoutesEngine(responses: ["GET /initial"], syncPlanReply: schema)
            let app = AppHost(
                engine: engine,
                root: Route("mailbox"),
                store: { _ in AppHost.Store(database: dbPath, endpoint: "e") },
                exchange: { _ in "0\n" },
                reachability: ManualReachability()
            )
            app.start()
            app.settle()

            let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
            let pages = LocalPages(app: app, server: server, bundled: nil)
            site.draw(with: app, pages: pages)
            try await wait("initial routes learned") { pages.routes == LocalRoute.all("GET /initial") }

            engine.armSyncPlanBlock()
            var released = false
            defer { if !released { engine.releaseSyncPlan.signal() } }

            let startTask = Task { await site.start(with: releases) }
            try await wait("start entered sync_plan") { engine.didEnterSyncPlan }

            site.accountChanged()
            released = true
            engine.releaseSyncPlan.signal()
            await startTask.value

            XCTAssertNil(pages.release, "start(with:) must not activate release after mid-flight accountChanged()")
            XCTAssertNil(site.opening)
            XCTAssertEqual(openingCount(in: folder), 0, "aborted start must restore launch try via left()")
        }

        // 2. LocalPages replacement while start(with:) is suspended inside appShares.
        do {
            let store = ReleaseFixtureStore()
            try store.publish(2, html: "<body><p>shared</p></body>", database: "\(Releases.database)-abc123")
            let folder = makeReleaseFolder()
            let releases = try makeReleases(store: store, folder: folder)
            _ = try await releases.take()
            try await releases.use(2, shares: true)

            let oldDBPath = makeTempDBPath()
            let oldEngine = SequencedRoutesEngine(responses: ["GET /old"], syncPlanReply: schema)
            let oldApp = AppHost(
                engine: oldEngine,
                root: Route("mailbox"),
                store: { _ in AppHost.Store(database: oldDBPath, endpoint: "e1") },
                exchange: { _ in "0\n" },
                reachability: ManualReachability()
            )
            oldApp.start()
            oldApp.settle()

            let newDBPath = makeTempDBPath()
            let newEngine = SequencedRoutesEngine(responses: ["GET /new"])
            let newApp = AppHost(
                engine: newEngine,
                root: Route("mailbox"),
                store: { _ in AppHost.Store(database: newDBPath, endpoint: "e2") },
                exchange: { _ in "0\n" },
                reachability: ManualReachability()
            )
            newApp.start()
            newApp.settle()

            let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
            let oldPages = LocalPages(app: oldApp, server: server, bundled: nil)
            site.draw(with: oldApp, pages: oldPages)
            try await wait("old routes learned") { oldPages.routes == LocalRoute.all("GET /old") }

            oldEngine.armSyncPlanBlock()
            var released = false
            defer { if !released { oldEngine.releaseSyncPlan.signal() } }

            let startTask = Task { await site.start(with: releases) }
            try await wait("start entered sync_plan") { oldEngine.didEnterSyncPlan }

            let newPages = LocalPages(app: newApp, server: server, bundled: nil)
            site.draw(with: newApp, pages: newPages)
            released = true
            oldEngine.releaseSyncPlan.signal()
            await startTask.value

            XCTAssertNil(newPages.release, "start(with:) must not mutate replaced LocalPages")
            XCTAssertNil(oldPages.release)
            XCTAssertNil(site.opening)
            XCTAssertEqual(openingCount(in: folder), 0)
        }
    }

    func testUpdateFencesAccountSwitchAndLocalReplacementAcrossSuspensions() async throws {
        let okPage = "<body><p>ok</p><script>window.__spinel = { role: 'leader', marks: { firstResponse: 1 }, call: async () => ({ pending: 0 }) }</script></body>"

        // 1. Account switch during releases.take().
        do {
            let store = ReleaseFixtureStore()
            try store.publish(2, html: okPage)
            store.block(path: "release.json")
            let folder = makeReleaseFolder()
            let releases = try makeReleases(store: store, folder: folder)

            let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
            let pages = LocalPages(app: nil, server: server, bundled: nil)
            site.draw(with: nil, pages: pages)

            var released = false
            defer { if !released { store.releaseFetch.signal() } }

            let updateTask = Task {
                await site.update(from: releases, mount: "/instant_record", prepare: { _ in }, waiting: { 0 }, synced: false)
            }
            try await wait("update entered releases.take()") { store.didEnterBlockedFetch }

            site.accountChanged()
            released = true
            store.releaseFetch.signal()

            let result = await updateTask.value
            if case .failure(let error as Releases.Trouble) = result {
                XCTAssertEqual(error, .untried)
            } else {
                XCTFail("expected .failure(.untried), got \(result)")
            }
            XCTAssertNil(pages.release)
            let current = await releases.current()
            XCTAssertNil(current, "superseded update must not activate release on disk")
        }

        // 2. Account switch mid-trial.run() must neither activate nor refuse a release.
        do {
            let gatedPage = """
            <body><p>ok</p><script>
            (async () => {
              try { await fetch('/instant_record/trial-gate'); } catch {}
              window.__spinel = { role: 'leader', marks: { firstResponse: 1 }, call: async () => ({ pending: 0 }) };
            })();
            </script></body>
            """
            let store = ReleaseFixtureStore()
            try store.publish(2, html: gatedPage)
            let folder = makeReleaseFolder()
            let releases = try makeReleases(store: store, folder: folder)

            let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
            let pages = LocalPages(app: nil, server: server, bundled: nil)
            site.draw(with: nil, pages: pages)

            var triggered = false
            let result = await site.update(
                from: releases,
                mount: "/instant_record",
                prepare: { request in
                    if !triggered, request.url?.path.hasSuffix("/trial-gate") == true {
                        triggered = true
                        MainActor.assumeIsolated { site.accountChanged() }
                    }
                },
                waiting: { 0 },
                synced: false
            )

            XCTAssertTrue(triggered, "trial gate should have triggered accountChanged() mid-trial")
            if case .failure(let error as Releases.Trouble) = result {
                XCTAssertEqual(error, .untried)
            } else {
                XCTFail("expected .failure(.untried), got \(result)")
            }
            XCTAssertNil(pages.release, "accountChanged() mid-trial must not activate stale release")
            let current = await releases.current()
            XCTAssertNil(current)
            let refused = await releases.refused()
            XCTAssertFalse(refused.contains(2))
        }

        // 2b. Account switch mid-trial when trial reports .broken must not permanently refuse the release.
        do {
            let brokenAfterSwitch = """
            <body><p>err</p><script>
            (async () => {
              try { await fetch('/instant_record/trial-broken-gate'); } catch {}
              window.__spinel = { role: 'leader', marks: { firstResponse: 1, firstStatus: 500 } };
            })();
            </script></body>
            """
            let store = ReleaseFixtureStore()
            try store.publish(2, html: brokenAfterSwitch)
            let folder = makeReleaseFolder()
            let releases = try makeReleases(store: store, folder: folder)

            let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
            let pages = LocalPages(app: nil, server: server, bundled: nil)
            site.draw(with: nil, pages: pages)

            var triggered = false
            let result = await site.update(
                from: releases,
                mount: "/instant_record",
                prepare: { request in
                    if !triggered, request.url?.path.hasSuffix("/trial-broken-gate") == true {
                        triggered = true
                        MainActor.assumeIsolated { site.accountChanged() }
                    }
                },
                waiting: { 0 },
                synced: false
            )

            XCTAssertTrue(triggered, "broken trial gate should have triggered accountChanged() mid-trial")
            if case .failure(let error as Releases.Trouble) = result {
                XCTAssertEqual(error, .untried)
            } else {
                XCTFail("expected .failure(.untried), got \(result)")
            }
            let refused = await releases.refused()
            XCTAssertFalse(refused.contains(2), "broken trial after mid-flight accountChanged() must not refuse release")
        }

        // 3. LocalPages replacement while update(from:) is suspended in appShares.
        do {
            let store = ReleaseFixtureStore()
            try store.publish(2, html: okPage, database: "\(Releases.database)-abc123")
            let folder = makeReleaseFolder()
            let releases = try makeReleases(store: store, folder: folder)

            let oldDBPath = makeTempDBPath()
            let oldEngine = SequencedRoutesEngine(responses: ["GET /old"], syncPlanReply: #"{"fingerprint":"abc123"}"#)
            let oldApp = AppHost(
                engine: oldEngine,
                root: Route("mailbox"),
                store: { _ in AppHost.Store(database: oldDBPath, endpoint: "e1") },
                exchange: { _ in "0\n" },
                reachability: ManualReachability()
            )
            oldApp.start()
            oldApp.settle()

            let newDBPath = makeTempDBPath()
            let newEngine = SequencedRoutesEngine(responses: ["GET /new"])
            let newApp = AppHost(
                engine: newEngine,
                root: Route("mailbox"),
                store: { _ in AppHost.Store(database: newDBPath, endpoint: "e2") },
                exchange: { _ in "0\n" },
                reachability: ManualReachability()
            )
            newApp.start()
            newApp.settle()

            let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
            let oldPages = LocalPages(app: oldApp, server: server, bundled: nil)
            site.draw(with: oldApp, pages: oldPages)
            try await wait("old routes learned") { oldPages.routes == LocalRoute.all("GET /old") }

            oldEngine.armSyncPlanBlock()
            var released = false
            defer { if !released { oldEngine.releaseSyncPlan.signal() } }

            let updateTask = Task {
                await site.update(from: releases, mount: "/instant_record", prepare: { _ in }, waiting: { 0 }, synced: false)
            }
            try await wait("update entered sync_plan") { oldEngine.didEnterSyncPlan }

            let newPages = LocalPages(app: newApp, server: server, bundled: nil)
            site.draw(with: newApp, pages: newPages)
            released = true
            oldEngine.releaseSyncPlan.signal()

            let result = await updateTask.value
            if case .failure(let error as Releases.Trouble) = result {
                XCTAssertEqual(error, .untried)
            } else {
                XCTFail("expected .failure(.untried), got \(result)")
            }
            XCTAssertNil(newPages.release, "superseded update must not mutate replaced LocalPages")
            XCTAssertNil(oldPages.release)
            let current = await releases.current()
            XCTAssertNil(current)
        }
    }

    func testSawClearsAndBlocksDroppedOrReplacedReleases() async throws {
        let store = ReleaseFixtureStore()
        try store.publish(2, html: "<body><p>two</p></body>")
        let folder = makeReleaseFolder()
        let releases = try makeReleases(store: store, folder: folder)
        let taken = try await releases.take()
        try await releases.use(2, shares: false)

        let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        let pages = LocalPages(app: nil, server: server, bundled: nil)
        site.draw(with: nil, pages: pages)

        await site.start(with: releases)
        XCTAssertNotNil(site.opening)
        XCTAssertEqual(pages.release?.list.number, 2)
        XCTAssertEqual(openingCount(in: folder), 1)

        // Account switch drops non-shared release and must clear opening so saw() cannot mark it seen.
        site.accountChanged()
        XCTAssertNil(pages.release)
        XCTAssertNil(site.opening, "accountChanged() must clear opening when dropping a non-shared release")
        site.saw()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(openingCount(in: folder), 1, "dropped release must not be marked as seen")

        // draw(with:) replacing LocalPages must also clear opening even if the new LocalPages already has a release.
        let site2 = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        let pagesA = LocalPages(app: nil, server: server, bundled: nil)
        site2.draw(with: nil, pages: pagesA)
        await site2.start(with: releases)
        XCTAssertNotNil(site2.opening)
        let expectedOpeningCount = openingCount(in: folder)

        let pagesB = LocalPages(app: nil, server: server, bundled: nil)
        pagesB.turn(to: taken, shares: false)
        site2.draw(with: nil, pages: pagesB)
        XCTAssertNil(site2.opening, "draw(with:) replacing local must clear opening")
        site2.saw()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(openingCount(in: folder), expectedOpeningCount, "replaced local must not mark prior opening release as seen")

        // turn(to: nil) must also clear opening.
        let site3 = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        let pagesC = LocalPages(app: nil, server: server, bundled: nil)
        site3.draw(with: nil, pages: pagesC)
        await site3.start(with: releases)
        XCTAssertNotNil(site3.opening)
        site3.turn(to: nil)
        XCTAssertNil(site3.opening, "turn(to: nil) must clear opening")
    }

    func testRetireFencesAccountSwitchBeforeAndDuringDrain() async throws {
        // 1. Non-shared release must not drain or retire if accountChanged() already ran.
        do {
            let drainedImmediately = "<body><script>window.__spinel = { call: async () => ({ pending: 0 }) }</script></body>"
            let store = ReleaseFixtureStore()
            try store.publish(2, html: drainedImmediately)
            let folder = makeReleaseFolder()
            let before = try makeReleases(store: store, built: 0, folder: folder)
            let taken = try await before.take()
            try await before.use(2, shares: false)
            let releases = try makeReleases(store: store, built: 2, folder: folder)

            let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
            let pages = LocalPages(app: nil, server: server, bundled: nil)
            site.draw(with: nil, pages: pages)
            site.turn(to: taken, shares: false)
            site.accountChanged()

            await site.retire(releases, mount: "/instant_record", prepare: { _ in })
            let current = await releases.current()
            XCTAssertEqual(current?.list.number, 2, "retire() must not drain/retire a non-shared release after accountChanged()")
        }

        // 2. Non-shared release must not retire if accountChanged() runs mid-drain.
        do {
            let gatedDrain = """
            <body><script>
            window.__spinel = {
              call: async () => {
                try { await fetch('/instant_record/drain-gate'); } catch {}
                return { pending: 0 };
              }
            };
            </script></body>
            """
            let store = ReleaseFixtureStore()
            try store.publish(2, html: gatedDrain)
            let folder = makeReleaseFolder()
            let before = try makeReleases(store: store, built: 0, folder: folder)
            let taken = try await before.take()
            try await before.use(2, shares: false)
            let releases = try makeReleases(store: store, built: 2, folder: folder)

            let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
            let pages = LocalPages(app: nil, server: server, bundled: nil)
            site.draw(with: nil, pages: pages)
            site.turn(to: taken, shares: false)

            var triggered = false
            await site.retire(releases, mount: "/instant_record", prepare: { request in
                if !triggered, request.url?.path.hasSuffix("/drain-gate") == true {
                    triggered = true
                    MainActor.assumeIsolated { site.accountChanged() }
                }
            })

            XCTAssertTrue(triggered, "drain gate should have triggered accountChanged() mid-drain")
            let current = await releases.current()
            XCTAssertEqual(current?.list.number, 2, "retire() must not retire release after mid-drain accountChanged()")
        }

        // 3. Non-shared release must not retire if draw(with:) replaces local mid-drain.
        do {
            let gatedDrain = """
            <body><script>
            window.__spinel = {
              call: async () => {
                try { await fetch('/instant_record/drain-replace-gate'); } catch {}
                return { pending: 0 };
              }
            };
            </script></body>
            """
            let store = ReleaseFixtureStore()
            try store.publish(2, html: gatedDrain)
            let folder = makeReleaseFolder()
            let before = try makeReleases(store: store, built: 0, folder: folder)
            let taken = try await before.take()
            try await before.use(2, shares: false)
            let releases = try makeReleases(store: store, built: 2, folder: folder)

            let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
            let oldPages = LocalPages(app: nil, server: server, bundled: nil)
            site.draw(with: nil, pages: oldPages)
            site.turn(to: taken, shares: false)

            var triggered = false
            await site.retire(releases, mount: "/instant_record", prepare: { request in
                if !triggered, request.url?.path.hasSuffix("/drain-replace-gate") == true {
                    triggered = true
                    MainActor.assumeIsolated {
                        site.draw(with: nil, pages: LocalPages(app: nil, server: self.server, bundled: nil))
                    }
                }
            })

            XCTAssertTrue(triggered, "drain gate should have replaced LocalPages mid-drain")
            let current = await releases.current()
            XCTAssertEqual(current?.list.number, 2, "retire() must not retire release after mid-drain LocalPages replacement")
        }
    }

    func testUpdateDrainsSawAndClearsOpeningBeforeCommittingNewRelease() async throws {
        let store = ReleaseFixtureStore()
        try store.publish(2, html: "<body><p>two</p></body>")
        let folder = makeReleaseFolder()
        let outcomesURL = URL(string: "https://app.test/outcomes")!
        let releases = try XCTUnwrap(Releases(
            source: URL(string: "https://app.test/r")!,
            key: store.publicKey,
            built: 0,
            outcomes: outcomesURL,
            folder: folder,
            fetch: { try await store.fetch($0) }
        ))
        _ = try await releases.take()
        try await releases.use(2, shares: false)

        let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        let pages = LocalPages(app: nil, server: server, bundled: nil)
        site.draw(with: nil, pages: pages)

        await site.start(with: releases)
        XCTAssertNotNil(site.opening)
        XCTAssertEqual(openingCount(in: folder), 1)

        // Publish release 3 whose trial invokes saw() for the currently active release 2 right before commit.
        let gatedTrial = """
        <body><script>
        fetch('/instant_record/saw-during-update-gate').catch(() => {});
        window.__spinel = { role: 'leader', marks: { firstResponse: 1 }, call: async () => ({ pending: 0 }) };
        </script></body>
        """
        try store.publish(3, html: gatedTrial)

        var sawTriggered = false
        let result = await site.update(from: releases, mount: "/instant_record", prepare: { request in
            if !sawTriggered, request.url?.path.hasSuffix("/saw-during-update-gate") == true {
                sawTriggered = true
                MainActor.assumeIsolated { site.saw() }
            }
        }, waiting: { 0 }, synced: false)

        XCTAssertTrue(sawTriggered, "trial should have triggered saw() for release 2 before release 3 committed")
        XCTAssertEqual(try result.get(), 3)
        XCTAssertNil(site.opening, "update(from:) must clear opening")
        XCTAssertEqual(pages.release?.list.number, 3)

        // Release 2's in-flight saw() must have completed before releases.use(3), so outcomes.json
        // records .opened for release 2 only and never prematurely for release 3.
        let notesData = try Data(contentsOf: folder.appending(path: "outcomes.json"))
        let notes = try JSONDecoder().decode([Releases.Note].self, from: notesData)
        XCTAssertTrue(notes.contains(Releases.Note(number: 2, outcome: .opened, why: "")), "expected release 2 .opened in \(notes)")
        XCTAssertFalse(notes.contains(Releases.Note(number: 3, outcome: .opened, why: "")), "release 3 must not be marked .opened before it renders: \(notes)")

        // Calling saw() again on the updated site must be a no-op and leave release 3's launch counter intact.
        site.saw()
        let nextSite = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        nextSite.draw(with: nil, pages: LocalPages(app: nil, server: server, bundled: nil))
        await nextSite.start(with: releases)
        XCTAssertEqual(openingCount(in: folder), 1, "release 3 launch try counter must remain intact on next start")
    }

    // MARK: - Task teardown and replacement

    func testDeinitCancelsActiveLearnTaskAndReadyTaskPromptly() async throws {
        // Case 1: HybridSite deallocates while ready is suspended and learnTask awaits settled().
        do {
            let engine = SequencedRoutesEngine(responses: ["GET /orders"])
            let app = AppHost(
                engine: engine,
                root: Route("mailbox"),
                store: { _ in AppHost.Store(database: "d", endpoint: "e") },
                exchange: { _ in "0\n" },
                reachability: ManualReachability()
            )
            app.start()

            let readyEntered = AppHost.OneShotWaiter<Void>()
            let readyCancelled = AppHost.OneShotWaiter<Void>()
            let readyRelease = AppHost.OneShotWaiter<Bool>()
            let readyTask = Task<Void, Never> {
                readyEntered.resolve(())
                let cancelled = await readyRelease.wait(cancellingWith: true)
                if cancelled { readyCancelled.resolve(()) }
            }

            weak var weakSite: HybridSite?
            let learnTask: Task<Void, Never>
            do {
                let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
                weakSite = site
                site.hold(until: readyTask)
                site.draw(with: app, pages: LocalPages(app: app, server: server))
                learnTask = try XCTUnwrap(site.learnTask)
                await withCheckedContinuation { readyEntered.attach($0) }
                await Task.yield()
            }

            XCTAssertNil(weakSite, "HybridSite must deallocate while learnTask awaits settled()")
            await withCheckedContinuation { readyCancelled.attach($0) }
            XCTAssertTrue(readyTask.isCancelled, "HybridSite.deinit must cancel ready task")
            XCTAssertTrue(learnTask.isCancelled, "HybridSite.deinit must cancel learnTask")
            await readyTask.value
            await learnTask.value
            XCTAssertEqual(engine.routeCallCount, 0, "cancelled learnTask must not fetch routes after deinit")
        }

        // Case 2: HybridSite deallocates while learnTask is suspended inside local.learn().
        do {
            let routesEntered = AppHost.OneShotWaiter<Void>()
            let engine = SequencedRoutesEngine(
                responses: ["GET /orders"],
                blockOnCallIndex: 0,
                routesEnteredWaiter: routesEntered
            )
            let app = AppHost(
                engine: engine,
                root: Route("mailbox"),
                store: { _ in AppHost.Store(database: "d", endpoint: "e") },
                exchange: { _ in "0\n" },
                reachability: ManualReachability()
            )
            app.start()

            var released = false
            defer { if !released { engine.releaseBlocked.signal() } }

            let pages = LocalPages(app: app, server: server)
            weak var weakSite: HybridSite?
            let learnTask: Task<Void, Never>
            do {
                let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
                weakSite = site
                site.draw(with: app, pages: pages)
                learnTask = try XCTUnwrap(site.learnTask)
                await withCheckedContinuation { routesEntered.attach($0) }
            }

            XCTAssertNil(weakSite, "HybridSite must deallocate while learnTask awaits local.learn()")
            XCTAssertTrue(learnTask.isCancelled, "HybridSite.deinit must cancel in-flight learnTask synchronously")
            released = true
            engine.releaseBlocked.signal()
            await learnTask.value
            XCTAssertEqual(pages.routes, [], "cancelled learnTask must not populate LocalPages.routes")
        }
    }

    func testHoldCancelsSupersededReadyTaskAndPreservesSameTask() async {
        let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })

        let firstEntered = AppHost.OneShotWaiter<Void>()
        let firstCancelled = AppHost.OneShotWaiter<Void>()
        let firstRelease = AppHost.OneShotWaiter<Bool>()
        let firstReady = Task<Void, Never> {
            firstEntered.resolve(())
            let cancelled = await firstRelease.wait(cancellingWith: true)
            if cancelled { firstCancelled.resolve(()) }
        }

        let secondEntered = AppHost.OneShotWaiter<Void>()
        let secondRelease = AppHost.OneShotWaiter<Bool>()
        let secondReady = Task<Void, Never> {
            secondEntered.resolve(())
            _ = await secondRelease.wait(cancellingWith: true)
        }
        defer { secondRelease.resolve(false) }

        site.hold(until: firstReady)
        await withCheckedContinuation { firstEntered.attach($0) }

        site.hold(until: secondReady)
        await withCheckedContinuation { firstCancelled.attach($0) }
        XCTAssertTrue(firstReady.isCancelled, "hold(until:) must cancel the previously held ready task")
        await firstReady.value

        await withCheckedContinuation { secondEntered.attach($0) }
        XCTAssertFalse(secondReady.isCancelled)

        // Holding the same task again must not cancel it.
        site.hold(until: secondReady)
        XCTAssertFalse(secondReady.isCancelled)
    }

    func testDeinitAllowsStartedSawTaskToFinishRecordingWasSeen() async throws {
        let store = ReleaseFixtureStore()
        try store.publish(2, html: "<body><p>two</p></body>")
        let folder = makeReleaseFolder()
        let releases = try makeReleases(store: store, folder: folder)
        _ = try await releases.take()
        try await releases.use(2, shares: false)

        weak var weakSite: HybridSite?
        let seeingTask: Task<Void, Never>
        do {
            let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
            weakSite = site
            site.draw(with: nil, pages: LocalPages(app: nil, server: server, bundled: nil))
            await site.start(with: releases)
            XCTAssertEqual(openingCount(in: folder), 1)
            site.saw()
            seeingTask = try XCTUnwrap(site.seeingTask)
        }

        XCTAssertNil(weakSite, "seeingTask must not retain HybridSite")
        XCTAssertFalse(seeingTask.isCancelled, "HybridSite.deinit must let an already-started saw() task finish")
        await seeingTask.value
        XCTAssertNil(openingCount(in: folder), "wasSeen() must remove the opening launch-guard file after site deinit")
    }

    func testSettledWaitsForReadyOnCancellationWhileAwaitSettledWakesPromptly() async {
        let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        let readyGate = AppHost.OneShotWaiter<Void>()
        let readyEntered = AppHost.OneShotWaiter<Void>()
        let ready = Task<Void, Never> {
            readyEntered.resolve(())
            await withCheckedContinuation { readyGate.attach($0) }
        }
        defer { readyGate.resolve(()) }
        site.hold(until: ready)
        await withCheckedContinuation { readyEntered.attach($0) }

        // Cancellation-aware awaitSettled() returns promptly without cancelling ready.
        let cancellableWaiter = Task { @MainActor in
            await site.awaitSettled()
        }
        await Task.yield()
        cancellableWaiter.cancel()
        await cancellableWaiter.value
        XCTAssertFalse(ready.isCancelled, "awaitSettled() cancellation must not cancel the shared ready task")

        // Non-cancellable settled() (used by ReleaseStages.heed) waits until ready completes even if cancelled.
        var settledCompleted = false
        let settledTask = Task { @MainActor in
            await site.settled()
            settledCompleted = true
        }
        await Task.yield()
        settledTask.cancel()
        await Task.yield()
        XCTAssertFalse(settledCompleted, "settled() must not bypass ready when cancelled")
        readyGate.resolve(())
        await settledTask.value
        XCTAssertTrue(settledCompleted)
    }

    func testCancelledUpdateRestoresOpeningWhenDrainingSeeingTask() async throws {
        let store = ReleaseFixtureStore()
        try store.publish(2, html: "<body><p>two</p></body>")
        let folder = makeReleaseFolder()
        let releases = try makeReleases(store: store, folder: folder)
        _ = try await releases.take()
        try await releases.use(2, shares: false)

        let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        site.draw(with: nil, pages: LocalPages(app: nil, server: server, bundled: nil))
        await site.start(with: releases)
        XCTAssertTrue(site.opening === releases)

        let seeingGate = AppHost.OneShotWaiter<Void>()
        let seeingEntered = AppHost.OneShotWaiter<Void>()
        let blocker = Task<Void, Never> {
            seeingEntered.resolve(())
            await withCheckedContinuation { seeingGate.attach($0) }
        }
        defer { seeingGate.resolve(()) }
        site.seeingTask = blocker
        await withCheckedContinuation { seeingEntered.attach($0) }

        try store.publish(3, html: """
        <body><script>
        window.__spinel = { role: 'leader', marks: { firstResponse: 1 }, call: async () => ({ pending: 0 }) };
        </script></body>
        """)
        let updateTask = Task { @MainActor in
            await site.update(from: releases, mount: "/instant_record", prepare: { _ in }, waiting: { 0 }, synced: false)
        }
        // Wait until update() has cleared opening and suspended on pendingSeeing.
        try await wait("update clears opening before awaiting pendingSeeing") { site.opening == nil }
        updateTask.cancel()
        seeingGate.resolve(())
        let result = await updateTask.value
        if case .failure(let error) = result {
            XCTAssertEqual(error as? Releases.Trouble, .untried)
        } else {
            XCTFail("Expected cancelled update to fail with .untried, got \(result)")
        }
        XCTAssertTrue(site.opening === releases, "cancelled update() must restore opening when isCurrent(epoch) still holds")
    }

    func testSawClearsSeeingTaskOnCompletionAndDoesNotClearNewerSeeingTask() async throws {
        // Part 1: Completed saw() task clears seeingTask and does not retain Releases.
        let store = ReleaseFixtureStore()
        try store.publish(2, html: "<body><p>two</p></body>")
        let folder = makeReleaseFolder()

        let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        site.draw(with: nil, pages: LocalPages(app: nil, server: server, bundled: nil))

        weak var weakReleases: Releases?
        let firstSaw: Task<Void, Never>
        do {
            let releases = try makeReleases(store: store, folder: folder)
            weakReleases = releases
            _ = try await releases.take()
            try await releases.use(2, shares: false)
            await site.start(with: releases)
            site.saw()
            firstSaw = try XCTUnwrap(site.seeingTask)
        }

        await firstSaw.value
        XCTAssertNil(site.seeingTask, "completed saw() must clear seeingTask")
        XCTAssertNil(weakReleases, "clearing seeingTask on completion must release captured Releases actor")

        // Part 2: An older saw() completing must not clear a newer seeingTask.
        let folder2 = makeReleaseFolder()
        let releases2 = try makeReleases(store: store, folder: folder2)
        _ = try await releases2.take()
        try await releases2.use(2, shares: false)
        await site.start(with: releases2)

        let blockerGate = AppHost.OneShotWaiter<Void>()
        let blocker = Task<Void, Never> {
            await withCheckedContinuation { blockerGate.attach($0) }
        }
        defer { blockerGate.resolve(()) }
        site.seeingTask = blocker

        site.saw()
        let olderSaw = try XCTUnwrap(site.seeingTask)

        let newerGate = AppHost.OneShotWaiter<Void>()
        let newerBlocker = Task<Void, Never> {
            await withCheckedContinuation { newerGate.attach($0) }
        }
        defer { newerGate.resolve(()) }
        site.seeingTask = newerBlocker

        blockerGate.resolve(())
        await olderSaw.value

        XCTAssertEqual(site.seeingTask, newerBlocker, "completing older saw() must not clear a newer seeingTask")
        newerGate.resolve(())
        await newerBlocker.value
        site.seeingTask = nil
    }

    func testDrawReplacingLocalPagesForgetsSupersededPagesAndPreservesSamePages() async throws {
        let oldEngine = BlockingRequestEngine(routes: "GET /old")
        var released = false
        defer { if !released { oldEngine.releaseRequest.signal() } }
        let oldApp = AppHost(
            engine: oldEngine,
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: "d1", endpoint: "e1") },
            exchange: { _ in "0\n" },
            reachability: ManualReachability()
        )
        oldApp.start()

        let newEngine = SequencedRoutesEngine(responses: ["GET /new"])
        let newApp = AppHost(
            engine: newEngine,
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: "d2", endpoint: "e2") },
            exchange: { _ in "0\n" },
            reachability: ManualReachability()
        )
        newApp.start()

        let copiesDir = FileManager.default.temporaryDirectory.appending(path: "hybrid-site-copies-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: copiesDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: copiesDir) }
        let cachedAsset = copiesDir.appending(path: "cached.js")
        try Data("console.log(1)".utf8).write(to: cachedAsset)

        let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        let oldPages = LocalPages(app: oldApp, server: server, bundled: nil, copies: copiesDir)
        oldPages.keep(["session=old"])
        site.draw(with: oldApp, pages: oldPages)
        try await wait("old routes learned") { oldPages.routes == LocalRoute.all("GET /old") }

        let webView = WKWebView()
        let stubTask = SiteSchemeTaskStub(URLRequest(url: URL(string: "instant-record://app/old")!))
        oldPages.webView(webView, start: stubTask)
        await withCheckedContinuation { oldEngine.requestEntered.attach($0) }

        let inFlightSchemeTask = try XCTUnwrap(oldPages.schemeTasks[ObjectIdentifier(stubTask)]?.task)
        XCTAssertEqual(oldPages.running.count, 1)
        XCTAssertEqual(oldPages.cacheEpoch, 0)
        XCTAssertEqual(oldPages.cookies, ["session": "old"])
        XCTAssertTrue(stubTask.errors.isEmpty)

        // Calling draw(with:pages:) with the same LocalPages instance must NOT forget it.
        site.draw(with: oldApp, pages: oldPages)
        XCTAssertEqual(oldPages.running.count, 1)
        XCTAssertEqual(oldPages.cacheEpoch, 0)
        XCTAssertEqual(oldPages.cookies, ["session": "old"])
        XCTAssertFalse(inFlightSchemeTask.isCancelled)
        XCTAssertTrue(stubTask.errors.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cachedAsset.path))

        // Replacing with a distinct LocalPages instance must forget the superseded LocalPages promptly.
        let newPages = LocalPages(app: newApp, server: server, bundled: nil)
        site.draw(with: newApp, pages: newPages)

        XCTAssertTrue(oldPages.running.isEmpty, "superseded LocalPages must fail and clear running scheme tasks")
        XCTAssertTrue(oldPages.schemeTasks.isEmpty, "superseded LocalPages must drain tracked scheme tasks")
        XCTAssertTrue(inFlightSchemeTask.isCancelled, "superseded LocalPages must cancel in-flight scheme task")
        XCTAssertEqual(stubTask.errors.count, 1)
        XCTAssertEqual((stubTask.errors.first as? URLError)?.code, .cancelled)
        XCTAssertTrue(oldPages.cookies.isEmpty, "superseded LocalPages must clear cookies")
        XCTAssertEqual(oldPages.cacheEpoch, 1, "superseded LocalPages must advance cacheEpoch")
        XCTAssertFalse(FileManager.default.fileExists(atPath: cachedAsset.path), "superseded LocalPages must remove cached copies")

        released = true
        oldEngine.releaseRequest.signal()
        await inFlightSchemeTask.value

        try await wait("new LocalPages learned routes cleanly") {
            newPages.routes == LocalRoute.all("GET /new")
        }
        XCTAssertEqual(newPages.cacheEpoch, 0)
    }

    func testSyncingAppHostAndSiteDeallocateWithoutExplicitDetach() async throws {
        weak var weakApp: AppHost?
        weak var weakSite: HybridSite?
        weak var weakLocal: LocalPages?
        weak var weakLender: DatabaseLender?
        let engineThread: EngineThread

        do {
            let engine = SequencedRoutesEngine(responses: ["GET /orders"])
            XCTAssertTrue(engine.syncs)
            let app = AppHost(
                engine: engine,
                root: Route("mailbox"),
                store: { _ in AppHost.Store(database: "d", endpoint: "e") },
                exchange: { _ in "0\n" },
                clock: ManualClock(),
                reachability: ManualReachability()
            )
            app.start()
            app.settle()

            let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
            app.site = site
            site.draw(with: app)
            let local = try XCTUnwrap(site.local)
            try await wait("initial routes learned") {
                local.routes == LocalRoute.all("GET /orders")
            }
            if let learnTask = site.learnTask {
                await learnTask.value
            }
            XCTAssertTrue(local.app === app)
            XCTAssertTrue(local.lender === app.lender)

            weakApp = app
            weakSite = site
            weakLocal = local
            weakLender = app.lender
            engineThread = app.thread
        }

        try await wait("syncing AppHost, HybridSite, LocalPages, and DatabaseLender deallocate without site.draw(with: nil)") {
            weakApp == nil && weakSite == nil && weakLocal == nil && weakLender == nil
        }
        engineThread.wait()
        XCTAssertTrue(engineThread.hasFinished, "EngineThread must stop cleanly when syncing AppHost deallocates")
    }
}
