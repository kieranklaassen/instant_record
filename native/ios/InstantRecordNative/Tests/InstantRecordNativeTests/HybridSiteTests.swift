import Foundation
import WebKit
import XCTest
@testable import InstantRecordNative

private final class SequencedRoutesEngine: Engine, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [String?]
    private var blockedIndex: Int?
    private var callCount = 0
    private var entered = false
    let releaseBlocked = DispatchSemaphore(value: 0)

    init(responses: [String?], blockOnCallIndex: Int? = nil) {
        self.responses = responses
        self.blockedIndex = blockOnCallIndex
    }

    var routeCallCount: Int { lock.withLock { callCount } }
    var didEnterBlocked: Bool { lock.withLock { entered } }

    func boot(database: String) -> Bool { true }
    func open(database: String) -> Bool { true }
    func notice() -> String { "" }
    func error() -> String { "" }
    func onExchange(_ answer: @escaping (String) -> String) {}

    func call(_ entry: String, _ input: String) -> String? {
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
            releaseBlocked.wait()
        }
        return reply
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
}
