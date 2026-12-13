@testable import InstantRecordNative
import SwiftUI
import WebKit
import XCTest

/// The page script in a real web view. The fixture is what the gem's
/// helpers render (test/native_helper_test.rb keeps it so).
@MainActor
final class HybridTabTests: XCTestCase {
    private let server = URL(string: "http://localhost:3999")!
    private var opened: [URL] = []
    private lazy var site = HybridSite(server: server, data: .nonPersistent()) { [weak self] in self?.opened.append($0) }

    private func page(_ html: String, at base: String = "http://localhost:3999/orders/1", guarded: Bool = true) -> HybridTab {
        let tab = HybridTab(site: site, path: "/")
        if !guarded { tab.web.navigationDelegate = nil }
        tab.web.loadSimulatedRequest(URLRequest(url: URL(string: base)!), responseHTML: html)
        return tab
    }

    private func fixture() throws -> String {
        try String(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "native_page", withExtension: "html", subdirectory: "Fixtures")), encoding: .utf8)
    }

    private func wait(_ what: String, _ until: () async throws -> Bool) async throws {
        for _ in 0..<200 {
            if try await until() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Waited in vain: \(what)")
    }

    private func js(_ tab: HybridTab, _ script: String) async throws -> Any? {
        try await tab.web.callAsyncJavaScript(script, contentWorld: .page)
    }

    func testReadsWhatTheHelpersRender() async throws {
        let tab = try page(fixture())
        try await wait("signals") { tab.signals != nil }
        let signals = try XCTUnwrap(tab.signals), bar = try XCTUnwrap(signals.navbar)
        XCTAssertTrue(signals.tabs)
        XCTAssertTrue(signals.form)
        XCTAssertEqual(signals.badges, ["inbox": "true", "cart": "new"])
        XCTAssertEqual(tab.toast?.message, "Saved")
        XCTAssertEqual(bar.title, "Orders")
        XCTAssertFalse(bar.pullToRefresh)
        XCTAssertEqual(bar.buttons.map(\.title), ["Close", "More", "Share"])
        XCTAssertEqual(bar.buttons.map(\.leading), [true, false, false])
        XCTAssertEqual(bar.buttons[1].items.map(\.title), ["Edit", "Delete", "Share"])
        XCTAssertTrue(bar.buttons[1].items[0].replace && bar.buttons[1].items[0].selected)
        XCTAssertTrue(bar.buttons[1].items[1].destructive)
        XCTAssertEqual(tab.shared(bar.buttons[2]).absoluteString, "http://localhost:3999/orders")
        XCTAssertEqual(signals.fab?.href, "/x")
        XCTAssertEqual(bar.segments.map(\.selected), [true, false])
        XCTAssertEqual(bar.submit?.click, "#save")
    }

    func testAClickReachesAnElementThePageHidesInTheApp() async throws {
        let tab = try page(fixture())
        try await wait("signals") { tab.signals != nil }
        let hidden = try await js(tab, "return getComputedStyle(document.querySelector('#delete')).display") as? String
        XCTAssertEqual(hidden, "none")
        tab.tap(try XCTUnwrap(tab.signals?.navbar?.buttons[1].items[1]))
        try await wait("the click") { try await js(tab, "return document.body.dataset.deleted") as? String == "1" }
    }

    func testFollowsThePageAsItChanges() async throws {
        let tab = page(#"<title>One</title><body><div data-native='{"navbar":{"title":"","pullToRefresh":true,"buttons":[],"segments":[]}}' hidden></div>"#)
        try await wait("signals") { tab.signals?.navbar?.title == "One" }
        _ = try await js(tab, "document.title = 'Two'")
        try await wait("the change") { tab.signals?.navbar?.title == "Two" }
        _ = try await js(tab, "document.body = document.createElement('body')")
        try await wait("the bar going") { tab.signals?.navbar == nil }
    }

    func testAToastIsShownOnce() async throws {
        let tab = try page(fixture())
        try await wait("the toast") { tab.toast != nil }
        tab.dismissToast()
        _ = try await js(tab, "window.instantRecordHybrid.gather()")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(tab.toast)
    }

    func testBackPassesOverAFormAmongPagesTheirScriptPushes() async throws {
        let tab = page("<title>List</title><body><p>list</p>")
        try await wait("signals") { tab.signals != nil }
        _ = try await js(tab, ##"history.pushState({}, '', '/new'); document.body.innerHTML = '<div data-native="{&quot;form&quot;:true}"></div>'"##)
        try await wait("the form") { tab.signals?.form == true }
        _ = try await js(tab, "history.pushState({}, '', '/done'); document.body.innerHTML = '<p>done</p>'")
        try await wait("the page after") { tab.signals?.url.hasSuffix("/done") == true && tab.canGoBack }
        tab.back()
        try await wait("the list") { tab.web.url?.path == "/orders/1" }
    }

    func testAnotherServersPageIsNotHeard() async throws {
        let tab = page(#"<title>Evil</title><div data-native='{"navbar":{"title":"","pullToRefresh":true,"buttons":[],"segments":[]}}' hidden></div>"#, at: "http://evil.test/", guarded: false)
        try await wait("the page") { try await js(tab, "return !!window.instantRecordHybrid && document.readyState === 'complete'") as? Bool == true }
        _ = try await js(tab, "window.InstantRecord.visit('https://elsewhere.test/'); window.InstantRecord.share('https://elsewhere.test/')")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(tab.signals)
        XCTAssertNil(tab.sharing)
        XCTAssertEqual(opened, [])
    }

    func testAFrameIsNotHeard() async throws {
        let tab = page(#"<body><iframe srcdoc="<script>window.webkit?.messageHandlers?.instantRecordHybrid?.postMessage({type:'share',url:'/x'}); parent.framed = true</script>"></iframe>"#)
        try await wait("the frame") { try await js(tab, "return window.framed === true") as? Bool == true }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(tab.sharing)
    }

    func testAPageCannotLeadTheWebViewAway() async throws {
        let tab = page("<body></body>")
        try await wait("signals") { tab.signals != nil }
        tab.visit("javascript:document.title='ran'")
        tab.visit("https://elsewhere.test/")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(opened.map(\.absoluteString), ["https://elsewhere.test/"])
        XCTAssertEqual(tab.web.url?.absoluteString, "http://localhost:3999/orders/1")
        XCTAssertNotEqual(tab.web.title, "ran")
    }

    func testALinkToANativePlaceOpensItAndOthersDoNot() async throws {
        site.use([HybridConfig.Place(path: "/inbox/:thread", screen: "thread", view: nil, sheet: false),
                  HybridConfig.Place(path: "/map", screen: nil, view: "Map", sheet: true)])
        let tab = page(#"""
        <body><a id="a" href="/inbox/a%20b?from=list">thread</a><a id="b" href="/map?at=1">map</a><a id="c" href="#x">x</a>
        <script>window.fetched = 0; document.addEventListener("click", () => window.fetched++)</script></body>
        """#)
        try await wait("signals") { tab.signals != nil }
        try await Task.sleep(nanoseconds: 100_000_000)
        _ = try await js(tab, "document.querySelector('#a').click()")
        try await wait("the screen") { tab.path == [Route("thread", ["thread": "a b", "from": "list"])] }
        _ = try await js(tab, "document.querySelector('#b').click()")
        try await wait("the sheet") { tab.sheet == .view("Map", ["at": "1"]) }
        let fetched = try await js(tab, "const before = window.fetched; document.querySelector('#c').click(); return [before, window.fetched]") as? [Int]
        XCTAssertEqual(fetched, [0, 1], "Turbo and Inertia never hear of a native place's link, and hear of every other")
        XCTAssertEqual(tab.path.count, 1)
    }

    func testARouteDeployedLaterIsKnownToAPageAlreadyOpen() async throws {
        let tab = page(#"<body><a id="a" href="/map">map</a></body>"#)
        try await wait("signals") { tab.signals != nil }
        site.use([HybridConfig.Place(path: "/map", screen: nil, view: "Map", sheet: false)])
        try await Task.sleep(nanoseconds: 100_000_000)
        _ = try await js(tab, "document.querySelector('#a').click()")
        try await wait("the view") { tab.path == [.view("Map")] }
    }

    func testALinkToAnotherServerLeavesTheApp() async throws {
        let tab = page(#"<body><a id="a" href="https://elsewhere.test/x">x</a></body>"#)
        try await wait("signals") { tab.signals != nil }
        _ = try await js(tab, "document.querySelector('#a').click()")
        try await wait("the browser") { self.opened.map(\.absoluteString) == ["https://elsewhere.test/x"] }
        XCTAssertEqual(tab.web.url?.path, "/orders/1")
    }

    func testBrokenJSONIsPassedOver() async throws {
        let tab = page(#"<div data-native="{"></div><div data-native='{"tabs":true}'></div>"#)
        try await wait("signals") { tab.signals != nil }
        XCTAssertEqual(tab.signals?.tabs, true)
    }

    func testNonHTTPServerDoesNotTrustOpaqueOrFileScriptMessages() async throws {
        var outside: [URL] = []
        let nonHTTPSite = HybridSite(server: URL(string: "file:///tmp")!, data: .nonPersistent()) { outside.append($0) }
        let capabilities = Capabilities(standard: false)
        capabilities.add("ping") { _ in ["ok": true] }
        nonHTTPSite.capabilities = capabilities

        for base in ["file:///tmp/page.html", "about:blank"] {
            let tab = HybridTab(site: nonHTTPSite, path: "/")
            tab.web.navigationDelegate = nil
            tab.web.loadSimulatedRequest(
                URLRequest(url: URL(string: base)!),
                responseHTML: #"<title>Untrusted</title><div data-native='{"navbar":{"title":"Fake","pullToRefresh":true,"buttons":[],"segments":[]}}' hidden></div>"#
            )
            try await wait("page loaded for \(base)") {
                try await self.js(tab, "return !!window.instantRecordHybrid && document.readyState === 'complete'") as? Bool == true
            }
            _ = try await js(tab, "window.InstantRecord.visit('https://elsewhere.test/'); window.InstantRecord.share('https://elsewhere.test/')")
            let callError = try await js(tab, """
                try {
                    await window.webkit.messageHandlers.instantRecordCall.postMessage({ name: 'ping', arguments: {} })
                    return 'allowed'
                } catch (e) {
                    return String(e)
                }
            """) as? String
            try await Task.sleep(nanoseconds: 250_000_000)
            XCTAssertNil(tab.signals, "signals must be rejected for \(base)")
            XCTAssertNil(tab.sharing, "sharing must be rejected for \(base)")
            XCTAssertEqual(outside, [], "visit must be rejected for \(base)")
            XCTAssertNotEqual(callError, "allowed", "capability call must be rejected for \(base)")
        }
    }

    func testDistinctWatchIDsIsolateWatchersAcrossUnwatch() {
        let localSite = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        let firstID = UUID()
        let secondID = UUID()
        var firstCalls = 0
        var secondCalls = 0
        localSite.watch(firstID) { firstCalls += 1 }
        localSite.watch(secondID) { secondCalls += 1 }
        localSite.unwatch(firstID)
        localSite.use([HybridConfig.Place(path: "/orders", screen: "orders", view: nil, sheet: false)])
        XCTAssertEqual(firstCalls, 0)
        XCTAssertEqual(secondCalls, 1)
    }

    // MARK: - Navigation superseding, committed state, and weak-self safety

    private func makeLocalHarness(engine: LocalTestEngine) -> (app: AppHost, site: HybridSite, folder: URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hybrid-tab-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder.appending(path: "Pages"), withIntermediateDirectories: true)
        let app = AppHost(engine: engine, root: Route("orders"), store: { _ in AppHost.Store(database: "d", endpoint: "e") }, exchange: { _ in "0\n" }, reachability: ManualReachability())
        app.start()
        let localSite = HybridSite(server: server, data: .nonPersistent()) { [weak self] in self?.opened.append($0) }
        let pages = LocalPages(app: app, server: server, bundled: folder.appending(path: "Pages"), copies: folder.appending(path: "copies"))
        localSite.draw(with: app, pages: pages)
        return (app, localSite, folder)
    }

    private func waitForLocalRoutes(_ site: HybridSite) async throws {
        try await wait("local routes learned") { site.local?.routes.isEmpty == false }
    }

    private func makeGate() -> AsyncGate {
        AsyncGate()
    }

    func testAsyncGoSupersededByNewerGoDoesNotOverwriteNewerNavigation() async throws {
        let engine = LocalTestEngine()
        let harness = makeLocalHarness(engine: engine)
        defer { try? FileManager.default.removeItem(at: harness.folder) }
        try await waitForLocalRoutes(harness.site)

        let tab = HybridTab(site: harness.site, path: "/orders")
        let firstGate = makeGate()
        defer { firstGate.open() }
        harness.site.hold(until: firstGate.task)
        tab.visit("/first")
        try await Task.sleep(nanoseconds: 50_000_000)

        let secondGate = makeGate()
        secondGate.open()
        harness.site.hold(until: secondGate.task)
        tab.visit("/second")

        try await wait("second page committed") {
            tab.web.url?.path == "/second" && tab.signals?.navbar?.title == "Second"
        }

        // Release the stale first go() after /second is already loaded.
        firstGate.open()
        try await Task.sleep(nanoseconds: 250_000_000)

        XCTAssertEqual(tab.web.url?.path, "/second")
        XCTAssertEqual(tab.signals?.navbar?.title, "Second")
        XCTAssertFalse(engine.requestedPaths.contains("/first"), "stale superseded go() must not load /first")
    }

    func testAsyncGoSupersededByReloadBackAndAccountChanged() async throws {
        let engine = LocalTestEngine()
        let harness = makeLocalHarness(engine: engine)
        defer { try? FileManager.default.removeItem(at: harness.folder) }
        try await waitForLocalRoutes(harness.site)

        let tab = HybridTab(site: harness.site, path: "/orders")
        tab.load()
        try await wait("orders committed") {
            tab.web.url?.path == "/orders" && tab.signals?.navbar?.title == "Orders"
        }

        // Push a history entry so back() has a target.
        _ = try await js(tab, "history.pushState({}, '', '/pushed')")
        try await wait("pushed entry") { tab.web.url?.path == "/pushed" && tab.canGoBack }

        // Supersede pending go() with back().
        let backGate = makeGate()
        defer { backGate.open() }
        harness.site.hold(until: backGate.task)
        tab.visit("/stale-back")
        try await Task.sleep(nanoseconds: 50_000_000)
        tab.back()
        try await wait("back to /orders") { tab.web.url?.path == "/orders" }
        backGate.open()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(tab.web.url?.path, "/orders")
        XCTAssertFalse(engine.requestedPaths.contains("/stale-back"))

        // Supersede pending go() with reload().
        let reloadGate = makeGate()
        defer { reloadGate.open() }
        harness.site.hold(until: reloadGate.task)
        tab.visit("/stale-reload")
        try await Task.sleep(nanoseconds: 50_000_000)
        tab.reload()
        reloadGate.open()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(tab.web.url?.path, "/orders")
        XCTAssertFalse(engine.requestedPaths.contains("/stale-reload"))

        // Supersede pending go() with accountChanged().
        let accountGate = makeGate()
        defer { accountGate.open() }
        harness.site.hold(until: accountGate.task)
        tab.visit("/stale-account")
        try await Task.sleep(nanoseconds: 50_000_000)
        tab.accountChanged()
        accountGate.open()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(tab.web.url?.path, "/orders")
        XCTAssertFalse(engine.requestedPaths.contains("/stale-account"))

        // Supersede pending go() with retry().
        let retryGate = makeGate()
        defer { retryGate.open() }
        harness.site.hold(until: retryGate.task)
        tab.visit("/stale-retry")
        try await Task.sleep(nanoseconds: 50_000_000)
        tab.retry()
        retryGate.open()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(tab.web.url?.path, "/orders")
        XCTAssertFalse(engine.requestedPaths.contains("/stale-retry"))
    }

    func testAsyncGoSupersededWhileAwaitingLocalLearnDoesNotOverwriteNewerNavigation() async throws {
        let routesGate = DispatchSemaphore(value: 0)
        defer { routesGate.signal() }
        let engine = LocalTestEngine()
        engine.blockRoutes(on: routesGate)

        let harness = makeLocalHarness(engine: engine)
        defer { try? FileManager.default.removeItem(at: harness.folder) }
        XCTAssertTrue(harness.site.local?.routes.isEmpty == true)

        let tab = HybridTab(site: harness.site, path: "/orders")
        tab.visit("/first")
        try await Task.sleep(nanoseconds: 50_000_000)
        tab.visit("/second")
        try await Task.sleep(nanoseconds: 50_000_000)

        routesGate.signal()
        try await wait("second page committed after learn()") {
            tab.web.url?.path == "/second" && tab.signals?.navbar?.title == "Second"
        }
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(tab.web.url?.path, "/second")
        XCTAssertFalse(engine.requestedPaths.contains("/first"))
    }

    func testSettledPageActiveFetchSurvivesNavigationWhileLoadingPageIsStopped() async throws {
        let engine = LocalTestEngine()
        let harness = makeLocalHarness(engine: engine)
        defer { try? FileManager.default.removeItem(at: harness.folder) }
        try await waitForLocalRoutes(harness.site)

        let tab = HybridTab(site: harness.site, path: "/orders")
        tab.load()
        try await wait("settled page") {
            tab.signals?.navbar?.title == "Orders" && !tab.web.isLoading
        }

        // Start an active fetch() on the settled page and hold its response.
        let fetchGate = DispatchSemaphore(value: 0)
        defer { fetchGate.signal() }
        engine.blockPath("/slow-fetch", on: fetchGate)

        _ = try await js(tab, """
            window.fetchResult = null
            fetch('/slow-fetch').then(r => r.text()).then(t => { window.fetchResult = 'ok:' + t }).catch(e => { window.fetchResult = 'err:' + String(e) })
        """)
        try await wait("fetch reached engine") { engine.requestedPaths.contains("/slow-fetch") }
        XCTAssertFalse(tab.web.isLoading, "a settled page with an active fetch() must not report web.isLoading")

        // Start a pending navigation; stopLoading() must NOT be called because !web.isLoading.
        let navGate = makeGate()
        defer { navGate.open() }
        harness.site.hold(until: navGate.task)
        tab.visit("/second")
        try await Task.sleep(nanoseconds: 150_000_000)

        // Release the fetch response and verify the active fetch completed without abort.
        fetchGate.signal()
        try await wait("fetch completed") { try await self.js(tab, "return window.fetchResult") as? String != nil }
        let fetchResult = try await js(tab, "return window.fetchResult") as? String
        XCTAssertEqual(fetchResult, "ok:alive", "stopLoading() must not abort active fetch() on a settled page")

        // Now complete /second so we can verify that an actively loading provisional page IS stopped.
        navGate.open()
        try await wait("second committed") { tab.web.url?.path == "/second" && !tab.web.isLoading }

        let slowPageGate = DispatchSemaphore(value: 0)
        defer { slowPageGate.signal() }
        engine.blockPath("/slow-page", on: slowPageGate)
        tab.visit("/slow-page")
        try await wait("slow provisional load active") {
            engine.requestedPaths.contains("/slow-page") && tab.web.isLoading
        }

        // Supersede while web.isLoading == true: stopLoading() should cancel the in-flight load.
        let holdNext = makeGate()
        defer { holdNext.open() }
        harness.site.hold(until: holdNext.task)
        tab.visit("/orders")
        try await wait("in-flight load stopped") { !tab.web.isLoading }

        slowPageGate.signal()
        holdNext.open()
        try await wait("orders loaded after superseded slow page") {
            tab.web.url?.path == "/orders" && tab.signals?.navbar?.title == "Orders"
        }
    }

    func testUncommittedProvisionalLoadUsesWebLoadInMoveAndReloadsInAccountChanged() async throws {
        // Part 0: On a committed page, same-scheme move(to:) uses JS window.instantRecordHybrid.visit;
        // on a synchronous uncommitted provisional load (web.url != nil, not committed), move(to:) uses web.load.
        let committedTab = page("<body><p>committed</p></body>")
        try await wait("committed page signals") { committedTab.signals != nil }
        _ = try await js(committedTab, "window.recordedVisit = null; window.instantRecordHybrid.visit = (u, r) => { window.recordedVisit = [u, r] }")
        committedTab.visit("/orders/2", replace: true)
        try await wait("JS visit invoked on committed page") {
            let visit = try await self.js(committedTab, "return window.recordedVisit") as? [Any]
            return visit?.first as? String == "http://localhost:3999/orders/2" && visit?.last as? Bool == true
        }

        let provisionalCommittedTab = HybridTab(site: site, path: "/")
        let simulatedNav = provisionalCommittedTab.web.loadSimulatedRequest(
            URLRequest(url: URL(string: "http://localhost:3999/orders/1")!),
            responseHTML: "<body><p>committed</p></body>"
        )
        try await wait("provisional committed page signals") { provisionalCommittedTab.signals != nil }
        _ = try await js(provisionalCommittedTab, "window.recordedVisit = null; window.instantRecordHybrid.visit = (u, r) => { window.recordedVisit = [u, r] }")
        let navSpy = CancellingNavigationSpy(forwardingTo: provisionalCommittedTab)
        provisionalCommittedTab.web.navigationDelegate = navSpy
        // Simulate an in-flight provisional navigation over a committed same-scheme page:
        // web.url is still http://localhost:3999/orders/1, but isCommitted is now false,
        // so synchronous move(to:) must call web.load instead of JS instantRecordHybrid.visit.
        provisionalCommittedTab.webView(provisionalCommittedTab.web, didStartProvisionalNavigation: simulatedNav)
        provisionalCommittedTab.visit("/provisional-two")
        try await wait("synchronous move(to:) on uncommitted provisional load used web.load") {
            navSpy.allowedURLs.contains(where: { $0.path == "/provisional-two" })
        }
        let provisionalRecordedVisit = try await js(provisionalCommittedTab, "return window.recordedVisit")
        XCTAssertTrue(provisionalRecordedVisit == nil || provisionalRecordedVisit is NSNull, "uncommitted provisional load must not use JS visit")

        let neverCommittedTab = HybridTab(site: site, path: "/")
        let neverCommittedSpy = CancellingNavigationSpy(forwardingTo: neverCommittedTab)
        neverCommittedTab.web.navigationDelegate = neverCommittedSpy
        neverCommittedTab.visit("/provisional-two")
        try await wait("synchronous move(to:) on never-committed tab used web.load") {
            neverCommittedSpy.allowedURLs.contains(where: { $0.path == "/provisional-two" })
        }

        // Part 1: move(to:) during an uncommitted provisional local load uses web.load, not JS visit.
        let moveEngine = LocalTestEngine()
        let moveHarness = makeLocalHarness(engine: moveEngine)
        defer { try? FileManager.default.removeItem(at: moveHarness.folder) }
        try await waitForLocalRoutes(moveHarness.site)

        let slowGate = DispatchSemaphore(value: 0)
        defer { slowGate.signal() }
        moveEngine.blockPath("/slow-page", on: slowGate)

        let moveTab = HybridTab(site: moveHarness.site, path: "/slow-page")
        moveTab.load()
        try await wait("provisional load started with web.url set") {
            moveEngine.requestedPaths.contains("/slow-page") && moveTab.web.url?.path == "/slow-page" && moveTab.web.isLoading
        }
        XCTAssertNil(moveTab.signals, "page has not committed yet")

        // Supersede with a same-scheme navigation while /slow-page is still provisional.
        moveTab.visit("/second")
        try await Task.sleep(nanoseconds: 100_000_000)
        slowGate.signal()

        try await wait("second page committed via web.load") {
            moveTab.web.url?.path == "/second" && moveTab.signals?.navbar?.title == "Second"
        }

        // Part 2: accountChanged() during an uncommitted provisional local load reloads instead of no-op web.reload().
        let accountEngine = LocalTestEngine()
        let accountHarness = makeLocalHarness(engine: accountEngine)
        defer { try? FileManager.default.removeItem(at: accountHarness.folder) }
        try await waitForLocalRoutes(accountHarness.site)

        let accountGate = DispatchSemaphore(value: 0)
        defer { accountGate.signal() }
        accountEngine.blockPath("/account-page", on: accountGate, firstBody: "<title>Old</title><div data-native='{\"navbar\":{\"title\":\"Old\",\"pullToRefresh\":true,\"buttons\":[],\"segments\":[]}}'></div><p>old</p>",
                                subsequentBody: "<title>New</title><div data-native='{\"navbar\":{\"title\":\"New\",\"pullToRefresh\":true,\"buttons\":[],\"segments\":[]}}'></div><p>new</p>")

        let accountTab = HybridTab(site: accountHarness.site, path: "/account-page")
        accountTab.load()
        try await wait("provisional account load started") {
            accountEngine.requestedPaths.contains("/account-page") && accountTab.web.url?.path == "/account-page" && accountTab.web.isLoading
        }

        accountTab.accountChanged()
        try await Task.sleep(nanoseconds: 100_000_000)
        accountGate.signal()

        try await wait("account page reloaded for new account") {
            accountTab.signals?.navbar?.title == "New"
        }
        XCTAssertGreaterThanOrEqual(accountEngine.requestedPaths.filter { $0 == "/account-page" }.count, 2)

        // Part 3: accountChanged() while tab.load() is still awaiting site.settled() cancels the stale load and reloads start.
        let pendingStartEngine = LocalTestEngine()
        let pendingStartHarness = makeLocalHarness(engine: pendingStartEngine)
        defer { try? FileManager.default.removeItem(at: pendingStartHarness.folder) }
        try await waitForLocalRoutes(pendingStartHarness.site)

        let startGate = makeGate()
        defer { startGate.open() }
        pendingStartHarness.site.hold(until: startGate.task)
        let pendingStartTab = HybridTab(site: pendingStartHarness.site, path: "/orders")
        pendingStartTab.load()
        try await Task.sleep(nanoseconds: 50_000_000)

        let freshGate = makeGate()
        freshGate.open()
        pendingStartHarness.site.hold(until: freshGate.task)
        pendingStartTab.accountChanged()
        try await wait("pending start tab loaded after accountChanged") {
            pendingStartTab.web.url?.path == "/orders" && pendingStartTab.signals?.navbar?.title == "Orders"
        }
        startGate.open()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(pendingStartEngine.requestedPaths.filter { $0 == "/orders" }.count, 1)

        // Part 4: reload() during an uncommitted provisional load retries instead of no-op web.reload().
        let reloadEngine = LocalTestEngine()
        let reloadHarness = makeLocalHarness(engine: reloadEngine)
        defer { try? FileManager.default.removeItem(at: reloadHarness.folder) }
        try await waitForLocalRoutes(reloadHarness.site)

        let reloadGate = DispatchSemaphore(value: 0)
        defer { reloadGate.signal() }
        reloadEngine.blockPath("/account-page", on: reloadGate, firstBody: "<title>Stale</title><div data-native='{\"navbar\":{\"title\":\"Stale\",\"pullToRefresh\":true,\"buttons\":[],\"segments\":[]}}'></div>",
                               subsequentBody: "<title>Fresh</title><div data-native='{\"navbar\":{\"title\":\"Fresh\",\"pullToRefresh\":true,\"buttons\":[],\"segments\":[]}}'></div>")

        let reloadTab = HybridTab(site: reloadHarness.site, path: "/account-page")
        reloadTab.load()
        try await wait("provisional reload load started") {
            reloadEngine.requestedPaths.contains("/account-page") && reloadTab.web.url?.path == "/account-page" && reloadTab.web.isLoading
        }

        reloadTab.reload()
        try await Task.sleep(nanoseconds: 100_000_000)
        reloadGate.signal()

        try await wait("provisional reload loaded fresh document") {
            reloadTab.signals?.navbar?.title == "Fresh"
        }
        XCTAssertGreaterThanOrEqual(reloadEngine.requestedPaths.filter { $0 == "/account-page" }.count, 2)

        // Part 5: webViewWebContentProcessDidTerminate clears committed state and reloads asked cleanly.
        let beforeTerminate = reloadEngine.requestedPaths.filter { $0 == "/account-page" }.count
        reloadTab.webViewWebContentProcessDidTerminate(reloadTab.web)
        try await wait("reloaded after content process termination") {
            reloadEngine.requestedPaths.filter { $0 == "/account-page" }.count > beforeTerminate
        }

        // Part 6: databaseReplaced() reloads uncommitted provisional local loads when sharing, and leaves settled pages untouched when not sharing.
        let dbEngine = LocalTestEngine()
        let dbHarness = makeLocalHarness(engine: dbEngine)
        defer { try? FileManager.default.removeItem(at: dbHarness.folder) }
        try await waitForLocalRoutes(dbHarness.site)

        // Non-sharing local site: databaseReplaced() must leave a settled local page alone.
        let settledLocalTab = HybridTab(site: dbHarness.site, path: "/orders")
        settledLocalTab.load()
        try await wait("settled local tab loaded") {
            settledLocalTab.signals?.navbar?.title == "Orders" && !settledLocalTab.web.isLoading
        }
        let ordersBefore = dbEngine.requestedPaths.filter { $0 == "/orders" }.count
        settledLocalTab.databaseReplaced()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(dbEngine.requestedPaths.filter { $0 == "/orders" }.count, ordersBefore)

        // Sharing release: databaseReplaced() on an uncommitted provisional local load reloads instead of no-op web.reload().
        let releaseFolder = dbHarness.folder.appending(path: "release")
        try FileManager.default.createDirectory(at: releaseFolder, withIntermediateDirectories: true)
        try Data("<title>Release</title><div data-native='{\"navbar\":{\"title\":\"Release\",\"pullToRefresh\":true,\"buttons\":[],\"segments\":[]}}'></div>".utf8)
            .write(to: releaseFolder.appending(path: "index.html"))
        let releaseList = Releases.List(number: 1, requires: 1, routes: ["GET /orders"], files: [:])
        let dbGate = makeGate()
        defer { dbGate.open() }
        dbHarness.site.turn(to: (releaseFolder, releaseList), shares: true)
        dbHarness.site.hold(until: dbGate.task)

        let dbTab = HybridTab(site: dbHarness.site, path: "/orders")
        dbTab.load()
        try await Task.sleep(nanoseconds: 50_000_000)

        let dbReady = makeGate()
        dbReady.open()
        dbHarness.site.hold(until: dbReady.task)
        dbTab.databaseReplaced()
        try await wait("sharing tab reloaded after databaseReplaced") {
            dbTab.web.url?.path == "/orders" && dbTab.signals?.navbar?.title == "Release"
        }
    }

    func testDecidePolicyCancelsStaleNonUserNavigationAndAllowsUserClickToSupersedePendingNavigation() async throws {
        let engine = LocalTestEngine()
        let harness = makeLocalHarness(engine: engine)
        defer { try? FileManager.default.removeItem(at: harness.folder) }
        try await waitForLocalRoutes(harness.site)

        let tab = HybridTab(site: harness.site, path: "/orders")
        tab.load()
        try await wait("orders committed") {
            tab.web.url?.path == "/orders" && tab.signals?.navbar?.title == "Orders"
        }
        let ordersRequestsBefore = engine.requestedPaths.filter { $0 == "/orders" }.count

        // Hold a pending async navigation.
        let gate = makeGate()
        defer { gate.open() }
        harness.site.hold(until: gate.task)
        tab.visit("/second")
        try await Task.sleep(nanoseconds: 50_000_000)

        // 1. Stale non-user-initiated (.other) main-frame navigation via JS location.assign is cancelled.
        _ = try await js(tab, "location.assign('/first')")
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertFalse(engine.requestedPaths.contains("/first"), "stale .other main-frame navigation must be cancelled while pendingNavigation is active")

        // 2. Stale .reload IPC while pendingNavigation is active is cancelled.
        tab.web.reload()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(engine.requestedPaths.filter { $0 == "/orders" }.count, ordersRequestsBefore, "stale .reload must be cancelled while pendingNavigation is active")

        // 3. Subframe navigation is still allowed and does NOT supersede pendingNavigation.
        _ = try await js(tab, #"const f = document.createElement('iframe'); f.srcdoc = '<script>parent.subframeRan = true</script>'; document.body.append(f)"#)
        try await wait("subframe ran") { try await self.js(tab, "return window.subframeRan === true") as? Bool == true }

        // 4. User-initiated link activation (.linkActivated) is allowed AND supersedes pendingNavigation.
        _ = try await js(tab, "document.querySelector('#go-first').click()")
        try await wait("user link click loaded /first") {
            tab.web.url?.path == "/first" && tab.signals?.navbar?.title == "First"
        }

        // Releasing the superseded pendingNavigation gate must NOT navigate to /second.
        gate.open()
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(tab.web.url?.path, "/first")
        XCTAssertFalse(engine.requestedPaths.contains("/second"), "user-initiated link click must supersede pendingNavigation")

        // 5. Stale .backForward IPC is cancelled while pendingNavigation is active, and .formSubmitted supersedes pendingNavigation.
        let formGate = makeGate()
        defer { formGate.open() }
        harness.site.hold(until: formGate.task)
        tab.visit("/second")
        try await Task.sleep(nanoseconds: 50_000_000)

        if let earlier = tab.web.backForwardList.backList.last {
            tab.web.go(to: earlier)
            try await Task.sleep(nanoseconds: 150_000_000)
            XCTAssertEqual(tab.web.url?.path, "/first", "stale .backForward must be cancelled while pendingNavigation is active")
        }

        _ = try await js(tab, "document.querySelector('#submit-orders').click()")
        try await wait("form submission loaded /orders") {
            tab.web.url?.path == "/orders" && tab.signals?.navbar?.title == "Orders"
        }

        formGate.open()
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(tab.web.url?.path, "/orders")
        XCTAssertFalse(engine.requestedPaths.contains("/second"), "user-initiated form submission must supersede pendingNavigation")
    }

    func testWebContentProcessTerminationRetriesFailedAskedURLOverErrorOverlayAndReloadsCommittedURLOtherwise() async throws {
        // Case 1: Normal committed page (with history.pushState changing web.url away from asked)
        // reloads the current committed webView.url when the WebContent process terminates.
        let normalEngine = LocalTestEngine()
        let normalHarness = makeLocalHarness(engine: normalEngine)
        defer { try? FileManager.default.removeItem(at: normalHarness.folder) }
        try await waitForLocalRoutes(normalHarness.site)

        let normalTab = HybridTab(site: normalHarness.site, path: "/orders")
        normalTab.load()
        try await wait("orders committed") {
            normalTab.web.url?.path == "/orders" && normalTab.signals?.navbar?.title == "Orders"
        }
        _ = try await js(normalTab, "history.pushState({}, '', '/second')")
        try await wait("history pushed to /second") { normalTab.web.url?.path == "/second" }
        XCTAssertNil(normalTab.failure)

        let ordersBeforeNormalCrash = normalEngine.requestedPaths.filter { $0 == "/orders" }.count
        normalTab.webViewWebContentProcessDidTerminate(normalTab.web)
        try await wait("normal crash reloaded current committed /second") {
            normalTab.web.url?.path == "/second" && normalTab.signals?.navbar?.title == "Second"
        }
        XCTAssertEqual(normalEngine.requestedPaths.filter { $0 == "/orders" }.count, ordersBeforeNormalCrash)
        XCTAssertEqual(normalEngine.requestedPaths.filter { $0 == "/second" }.count, 1)

        // Case 2: Provisional navigation error overlay (failure != nil) over an earlier committed page
        // must preserve and retry the failed asked URL instead of overwriting it with stale webView.url.
        let errorEngine = LocalTestEngine()
        let errorHarness = makeLocalHarness(engine: errorEngine)
        defer { try? FileManager.default.removeItem(at: errorHarness.folder) }
        try await waitForLocalRoutes(errorHarness.site)

        let errorTab = HybridTab(site: errorHarness.site, path: "/orders")
        errorTab.load()
        try await wait("initial /orders committed") {
            errorTab.web.url?.path == "/orders" && errorTab.signals?.navbar?.title == "Orders" && !errorTab.web.isLoading
        }

        let blockSecond = DispatchSemaphore(value: 0)
        defer { blockSecond.signal() }
        errorEngine.blockPath("/second", on: blockSecond)

        let failedNav = errorTab.web.load(URLRequest(url: URL(string: "instant-record://app/second")!))
        try await wait("provisional /second load reached engine") {
            errorEngine.requestedPaths.contains("/second") && errorTab.web.isLoading
        }

        // Stop the provisional load so WebKit reverts web.url back to /orders and clears provisionalNavigation,
        // then deliver the provisional failure to mirror an error overlay over the earlier committed page.
        errorTab.web.stopLoading()
        try await wait("provisional /second stopped and web.url reverted to /orders") {
            !errorTab.web.isLoading && errorTab.web.url?.path == "/orders"
        }
        errorTab.webView(errorTab.web, didFailProvisionalNavigation: failedNav, withError: URLError(.notConnectedToInternet))
        XCTAssertEqual(errorTab.web.url?.path, "/orders")
        XCTAssertNotNil(errorTab.failure)

        // Release the blocked first request so the retry of /second succeeds cleanly.
        blockSecond.signal()
        let ordersBeforeErrorCrash = errorEngine.requestedPaths.filter { $0 == "/orders" }.count
        let secondBeforeErrorCrash = errorEngine.requestedPaths.filter { $0 == "/second" }.count

        errorTab.webViewWebContentProcessDidTerminate(errorTab.web)
        try await wait("crash over error overlay retried failed asked /second") {
            errorTab.web.url?.path == "/second" && errorTab.signals?.navbar?.title == "Second" && errorTab.failure == nil
        }
        XCTAssertEqual(errorEngine.requestedPaths.filter { $0 == "/orders" }.count, ordersBeforeErrorCrash, "must not overwrite asked with stale committed /orders")
        XCTAssertGreaterThan(errorEngine.requestedPaths.filter { $0 == "/second" }.count, secondBeforeErrorCrash)
    }

    func testAsyncGoAndRedrawnDoNotRetainDeallocatedHybridTab() async throws {
        // Part 1: Async go() does not retain HybridTab across site.settled().
        let goEngine = LocalTestEngine()
        let goHarness = makeLocalHarness(engine: goEngine)
        defer { try? FileManager.default.removeItem(at: goHarness.folder) }
        try await waitForLocalRoutes(goHarness.site)

        let goGate = makeGate()
        defer { goGate.open() }
        goHarness.site.hold(until: goGate.task)

        weak var weakGoTab: HybridTab?
        autoreleasepool {
            let tab = HybridTab(site: goHarness.site, path: "/orders")
            weakGoTab = tab
            tab.load()
        }
        try await wait("go tab deallocated while site.settled() is suspended") { weakGoTab == nil }
        goGate.open()
        try await Task.sleep(nanoseconds: 50_000_000)

        // Part 2: #if DEBUG redrawn() does not retain HybridTab across local.answer().
        #if DEBUG
        let redrawnEngine = LocalTestEngine()
        let redrawnHarness = makeLocalHarness(engine: redrawnEngine)
        defer { try? FileManager.default.removeItem(at: redrawnHarness.folder) }
        try await waitForLocalRoutes(redrawnHarness.site)

        let redrawnGate = DispatchSemaphore(value: 0)
        defer { redrawnGate.signal() }

        weak var weakRedrawnTab: HybridTab?
        do {
            let tab = HybridTab(site: redrawnHarness.site, path: "/orders")
            weakRedrawnTab = tab
            tab.load()
            try await wait("orders committed before redrawn") {
                tab.web.url?.path == "/orders" && tab.signals?.navbar?.title == "Orders"
            }
            redrawnEngine.blockPath("/orders", on: redrawnGate)
            tab.redrawn()
            try await wait("redrawn request reached engine") {
                redrawnEngine.requestedPaths.filter { $0 == "/orders" }.count >= 2
            }
        }
        try await wait("redrawn tab deallocated while local.answer() is suspended") { weakRedrawnTab == nil }
        redrawnGate.signal()
        try await Task.sleep(nanoseconds: 50_000_000)
        #endif
    }

    func testRecordsChangedProtectsEditedSingleSelectAndMultiSelectWithoutBlockingUntouchedSelects() async throws {
        let engine = LocalTestEngine()
        let harness = makeLocalHarness(engine: engine)
        defer { try? FileManager.default.removeItem(at: harness.folder) }
        try await waitForLocalRoutes(harness.site)

        let tab = HybridTab(site: harness.site, path: "/selects")
        tab.load()
        try await wait("selects committed") {
            tab.web.url?.path == "/selects" && tab.signals?.navbar?.title == "Selects"
        }

        _ = try await js(tab, "window.refreshes = 0; window.Turbo = { session: { refresh: () => window.refreshes++ } }")

        // 1. Untouched selects (explicit selected, implicit first option, leading disabled option, and multiple)
        //    must NOT block background refresh.
        tab.recordsChanged()
        try await wait("untouched selects allow refresh") {
            try await self.js(tab, "return window.refreshes") as? Int == 1
        }

        // 2. Changing a single-select with explicit defaultSelected must block refresh even when not focused.
        _ = try await js(tab, "const s = document.querySelector('#explicit'); s.value = 'b'; s.blur()")
        tab.recordsChanged()
        try await Task.sleep(nanoseconds: 200_000_000)
        var refreshes = try await js(tab, "return window.refreshes") as? Int
        XCTAssertEqual(refreshes, 1, "edited explicit single-select must block background refresh")

        // Reverting to default allows refresh again.
        _ = try await js(tab, "document.querySelector('#explicit').value = 'a'")
        tab.recordsChanged()
        try await wait("reverted explicit single-select allows refresh") {
            try await self.js(tab, "return window.refreshes") as? Int == 2
        }

        // 3. Changing a single-select with no selected attribute (implicit default first option) must block refresh.
        _ = try await js(tab, "const s = document.querySelector('#implicit'); s.value = 'y'; s.blur()")
        tab.recordsChanged()
        try await Task.sleep(nanoseconds: 200_000_000)
        refreshes = try await js(tab, "return window.refreshes") as? Int
        XCTAssertEqual(refreshes, 2, "edited implicit-default single-select must block background refresh")

        _ = try await js(tab, "document.querySelector('#implicit').value = 'x'")
        tab.recordsChanged()
        try await wait("reverted implicit single-select allows refresh") {
            try await self.js(tab, "return window.refreshes") as? Int == 3
        }

        // 4. Changing a single-select with a leading disabled option must block refresh; reverting allows it.
        _ = try await js(tab, "const s = document.querySelector('#disabled-first'); s.value = 'n'; s.blur()")
        tab.recordsChanged()
        try await Task.sleep(nanoseconds: 200_000_000)
        refreshes = try await js(tab, "return window.refreshes") as? Int
        XCTAssertEqual(refreshes, 3, "edited single-select with leading disabled option must block background refresh")

        _ = try await js(tab, "document.querySelector('#disabled-first').value = 'm'")
        tab.recordsChanged()
        try await wait("reverted disabled-first single-select allows refresh") {
            try await self.js(tab, "return window.refreshes") as? Int == 4
        }

        // 5. Changing a multi-select must block refresh; reverting allows it.
        _ = try await js(tab, "const s = document.querySelector('#multi'); s.options[1].selected = true; s.blur()")
        tab.recordsChanged()
        try await Task.sleep(nanoseconds: 200_000_000)
        refreshes = try await js(tab, "return window.refreshes") as? Int
        XCTAssertEqual(refreshes, 4, "edited multi-select must block background refresh")

        _ = try await js(tab, "document.querySelector('#multi').options[1].selected = false")
        tab.recordsChanged()
        try await wait("reverted multi-select allows refresh") {
            try await self.js(tab, "return window.refreshes") as? Int == 5
        }
    }

    func testStaleNavigationCallbacksDoNotClobberActiveProvisionalNavigation() async throws {
        let tab = HybridTab(site: site, path: "/")
        let firstNav = try XCTUnwrap(tab.web.loadSimulatedRequest(
            URLRequest(url: URL(string: "http://localhost:3999/orders/1")!),
            responseHTML: "<body><p>one</p></body>"
        ))
        try await wait("first page loaded") { tab.signals != nil }

        let secondNav = try XCTUnwrap(tab.web.loadSimulatedRequest(
            URLRequest(url: URL(string: "http://localhost:3999/orders/2")!),
            responseHTML: "<body><p>two</p></body>"
        ))
        try await wait("second page loaded") { tab.web.url?.path == "/orders/2" && tab.failure == nil }
        XCTAssertFalse(firstNav === secondNav)

        // Simulate secondNav currently active as provisional navigation.
        tab.webView(tab.web, didStartProvisionalNavigation: secondNav)

        // Stale callbacks for firstNav must be ignored and must not set failure or clear secondNav.
        tab.webView(tab.web, didFailProvisionalNavigation: firstNav, withError: URLError(.timedOut))
        XCTAssertNil(tab.failure)

        tab.webView(tab.web, didFail: firstNav, withError: URLError(.networkConnectionLost))
        XCTAssertNil(tab.failure)

        tab.webView(tab.web, didFinish: firstNav)
        XCTAssertNil(tab.failure)

        // Now a failure for the active secondNav IS recorded.
        tab.webView(tab.web, didFailProvisionalNavigation: secondNav, withError: URLError(.notConnectedToInternet))
        XCTAssertNotNil(tab.failure)
    }

    func testOnceAnswerGuaranteesExactlyOnceFallbackAcrossAnswerAndDeinit() async throws {
        // 1. Explicit answer runs once and suppresses later answers and deinit fallback.
        var answered = 0
        var fallbacks = 0
        do {
            let once = HybridTab.OnceAnswer(otherwise: { fallbacks += 1 })
            once.answer { answered += 1 }
            once.answer { answered += 1 }
        }
        await Task.yield()
        XCTAssertEqual(answered, 1)
        XCTAssertEqual(fallbacks, 0)

        // 2. Deallocating unanswered fires fallback once via MainActor task.
        let deinitFired = expectation(description: "unanswered deinit fires fallback once")
        var deinitFallbacks = 0
        do {
            _ = HybridTab.OnceAnswer(otherwise: {
                deinitFallbacks += 1
                deinitFired.fulfill()
            })
        }
        await fulfillment(of: [deinitFired], timeout: 2)
        XCTAssertEqual(deinitFallbacks, 1)
    }

    func testAccountChangedClearsUIStateFormsAndUnmountedGuestRoutes() async throws {
        // Part 1: Healthy committed local-backed tab (failure == nil, after history.pushState)
        // takes the web.reload() branch, clears UI state, path/sheet, and unmounted guest routes,
        // clears committedURL, and updates asked to the pushed URL.
        let engine = LocalTestEngine()
        let harness = makeLocalHarness(engine: engine)
        defer { try? FileManager.default.removeItem(at: harness.folder) }
        try await waitForLocalRoutes(harness.site)

        let tab = HybridTab(site: harness.site, path: "/orders")
        tab.load()
        try await wait("local orders committed") {
            tab.web.url?.path == "/orders" && tab.signals?.navbar?.title == "Orders" && !tab.web.isLoading
        }

        // Populate toast, sharing, canGoBack, path, sheet, and unmounted AppHost guest routes
        // while keeping failure == nil so reloadLocal takes the primary web.reload() branch.
        _ = try await js(tab, ##"history.pushState({}, '', '/second'); document.body.insertAdjacentHTML('beforeend', '<div data-native="{&quot;toast&quot;:{&quot;message&quot;:&quot;Account A&quot;}}"></div>')"##)
        try await wait("toast and canGoBack set") {
            tab.web.url?.path == "/second" && tab.toast?.message == "Account A" && tab.canGoBack
        }
        XCTAssertNil(tab.failure)
        tab.sharing = URL(string: "http://localhost:3999/orders/1")
        let guestThread = Route("thread", ["id": "1"])
        let guestCompose = Route("compose")
        tab.path = [guestThread]
        tab.sheet = guestCompose
        harness.app.visited([guestThread, guestCompose], in: ObjectIdentifier(tab))
        try await wait("guest screens drawn") {
            harness.app.screens[guestThread] != nil && harness.app.screens[guestCompose] != nil
        }

        // Hold the post-switch web.reload() of /second so we can observe cleared state
        // and verify committedURL clearing and asked update before Account B commits.
        let ordersCountBeforeSwitch = engine.requestedPaths.filter { $0 == "/orders" }.count
        let reloadGate = DispatchSemaphore(value: 0)
        defer { reloadGate.signal() }
        engine.blockPath(
            "/second",
            on: reloadGate,
            firstBody: "<title>Account B</title><div data-native='{\"navbar\":{\"title\":\"Account B\",\"pullToRefresh\":true,\"buttons\":[],\"segments\":[]}}'></div>",
            subsequentBody: "<title>Account B Retry</title><div data-native='{\"navbar\":{\"title\":\"Account B Retry\",\"pullToRefresh\":true,\"buttons\":[],\"segments\":[]}}'></div>"
        )

        tab.accountChanged()
        try await wait("web.reload() requested pushed URL") {
            engine.requestedPaths.contains("/second")
        }

        XCTAssertEqual(tab.path, [])
        XCTAssertNil(tab.sheet)
        XCTAssertNil(tab.signals)
        XCTAssertNil(tab.toast)
        XCTAssertNil(tab.sharing)
        XCTAssertNil(tab.failure)
        XCTAssertFalse(tab.canGoBack)
        XCTAssertEqual(engine.requestedPaths.filter { $0 == "/orders" }.count, ordersCountBeforeSwitch,
                       "healthy committed tab must reload pushed URL via web.reload() instead of initial /orders")

        try await wait("unmounted guest screens cleared") {
            harness.app.screens[guestThread] == nil && harness.app.screens[guestCompose] == nil
        }

        // While the reload is uncommitted (committedURL == nil), retry() loads asked — verifying
        // asked was updated to /second rather than still pointing at /orders.
        tab.retry()
        reloadGate.signal()
        try await wait("retry loaded updated asked /second for account B") {
            tab.web.url?.path == "/second" && tab.signals?.navbar?.title == "Account B Retry"
        }
        XCTAssertGreaterThanOrEqual(engine.requestedPaths.filter { $0 == "/second" }.count, 2)
        XCTAssertEqual(engine.requestedPaths.filter { $0 == "/orders" }.count, ordersCountBeforeSwitch)

        // Part 2: Local-backed tab with a failure overlay clears failure and reloads via web.load.
        let failedEngine = LocalTestEngine()
        let failedHarness = makeLocalHarness(engine: failedEngine)
        defer { try? FileManager.default.removeItem(at: failedHarness.folder) }
        try await waitForLocalRoutes(failedHarness.site)

        let failedTab = HybridTab(site: failedHarness.site, path: "/orders")
        failedTab.load()
        try await wait("failed-case /orders committed") {
            failedTab.web.url?.path == "/orders" && failedTab.signals?.navbar?.title == "Orders" && !failedTab.web.isLoading
        }
        failedTab.webView(failedTab.web, didFailProvisionalNavigation: nil, withError: URLError(.notConnectedToInternet))
        XCTAssertNotNil(failedTab.failure)

        let failedGate = DispatchSemaphore(value: 0)
        defer { failedGate.signal() }
        failedEngine.blockPath(
            "/orders",
            on: failedGate,
            firstBody: "<title>Recovered B</title><div data-native='{\"navbar\":{\"title\":\"Recovered B\",\"pullToRefresh\":true,\"buttons\":[],\"segments\":[]}}'></div>"
        )

        failedTab.accountChanged()
        XCTAssertNil(failedTab.failure)
        XCTAssertNil(failedTab.signals)
        failedGate.signal()
        try await wait("failed local tab recovered for account B") {
            failedTab.signals?.navbar?.title == "Recovered B" && failedTab.failure == nil
        }

        // Part 3: Remote page clears UI state, failure, and forms tracking while preserving committed state.
        let remoteTab = page("<title>List</title><body><p>list</p>")
        try await wait("remote list signals") { remoteTab.signals != nil }
        _ = try await js(remoteTab, ##"history.pushState({}, '', '/new'); document.body.innerHTML = '<div data-native="{&quot;form&quot;:true}"></div><div data-native="{&quot;toast&quot;:{&quot;message&quot;:&quot;Draft&quot;}}"></div>'"##)
        try await wait("remote form recorded") { remoteTab.signals?.form == true && remoteTab.toast?.message == "Draft" }
        _ = try await js(remoteTab, "history.pushState({}, '', '/done'); document.body.innerHTML = '<p>done</p>'")
        try await wait("remote done ready") { remoteTab.signals?.url.hasSuffix("/done") == true && remoteTab.canGoBack }
        remoteTab.sharing = URL(string: "http://localhost:3999/done")
        remoteTab.webView(remoteTab.web, didFailProvisionalNavigation: nil, withError: URLError(.notConnectedToInternet))
        XCTAssertNotNil(remoteTab.failure)

        remoteTab.accountChanged()

        XCTAssertNil(remoteTab.signals)
        XCTAssertNil(remoteTab.toast)
        XCTAssertNil(remoteTab.sharing)
        XCTAssertNil(remoteTab.failure)
        XCTAssertFalse(remoteTab.canGoBack)

        // Because forms was cleared, back() goes to /new instead of skipping over the previous account's form.
        remoteTab.back()
        try await wait("back landed on /new instead of skipping cleared form") { remoteTab.web.url?.path == "/new" }

        // Remote tab stayed committed (not reloaded), so same-origin visit still uses JS visit.
        _ = try await js(remoteTab, "window.recordedVisit = null; window.instantRecordHybrid.visit = (u, r) => { window.recordedVisit = [u, r] }")
        remoteTab.visit("/orders/9", replace: true)
        try await wait("remote JS visit still works after accountChanged") {
            let visit = try await self.js(remoteTab, "return window.recordedVisit") as? [Any]
            return visit?.first as? String == "http://localhost:3999/orders/9" && visit?.last as? Bool == true
        }
    }

    func testAccountChangedFencesLateAccountAMessagesAndCallbacksBeforeAccountBCommits() async throws {
        let engine = LocalTestEngine()
        let app = AppHost(
            engine: engine,
            root: Route("orders", ["account": "1"]),
            store: { route in
                let account = route.params["account"] ?? "1"
                return AppHost.Store(database: "db-\(account)", endpoint: "https://example.test/\(account)")
            },
            follows: false,
            exchange: { _ in "0\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        app.start()
        try await Task.sleep(nanoseconds: 20_000_000)
        app.settle()

        let suite = "hybrid-tab-account-fence-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let defaults = UserDefaults(suiteName: suite)!
        let refusedServer = URL(string: "http://127.0.0.1:9")!
        let configJSON = #"""
        {
          "tabs": [
            {"title": "Orders", "path": "/orders", "icon": "bag", "key": "orders"}
          ],
          "routes": [
            {"path": "/inbox/:thread", "screen": "thread"}
          ]
        }
        """#
        _ = HybridConfigStore(server: refusedServer, defaults: defaults, exchange: { _ in "200\n" + configJSON }).fetch()

        let host = HybridHost(
            site: HybridSite(server: refusedServer, data: .nonPersistent(), outside: { _ in }),
            app: app,
            screens: ["thread"],
            views: Screens(),
            defaults: defaults,
            exchange: { _ in "0\n" }
        )
        let tab = try XCTUnwrap(host.shown.first?.page)
        try await wait("initial local /orders committed") {
            tab.web.url?.path == "/orders" && tab.signals?.navbar?.title == "Orders" && !tab.web.isLoading
        }

        #if os(macOS)
        var observedLatest: PageSignals?
        let (window, hosting) = hostInWindow(
            HybridView(host: host)
                .onPreferenceChange(HybridLatestSignalsKey.self) { observedLatest = $0 },
            height: 600
        )
        defer { window.orderOut(nil) }
        func pump() {
            for _ in 0..<5 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                hosting.layoutSubtreeIfNeeded()
            }
        }
        pump()
        #endif

        // Populate Account A state on a healthy committed local tab (failure == nil) after history.pushState.
        _ = try await js(tab, ##"""
        history.pushState({}, '', '/second')
        document.body.insertAdjacentHTML('beforeend', '<div data-native="{&quot;tabs&quot;:true,&quot;badges&quot;:{&quot;orders&quot;:&quot;7&quot;}}"></div><div data-native="{&quot;toast&quot;:{&quot;message&quot;:&quot;Account A&quot;}}"></div>')
        """##)
        try await wait("Account A signals, toast, badge, and canGoBack set") {
            tab.web.url?.path == "/second"
                && tab.signals?.badges["orders"] == "7"
                && tab.toast?.message == "Account A"
                && tab.canGoBack
        }
        XCTAssertNil(tab.failure)
        #if os(macOS)
        pump()
        XCTAssertEqual(observedLatest, tab.signals)
        XCTAssertEqual(observedLatest?.badge(for: host.shown[0].tab), "7")
        #endif

        // Hold Account B's reload so Account A's document remains live at the same URL while uncommitted.
        let reloadGate = DispatchSemaphore(value: 0)
        defer { reloadGate.signal() }
        engine.blockPath(
            "/second",
            on: reloadGate,
            firstBody: #"<title>Account B</title><div data-native='{"tabs":true,"badges":{"orders":"1"},"navbar":{"title":"Account B","pullToRefresh":true,"buttons":[],"segments":[]}}'></div>"#
        )

        app.replace(with: Route("orders", ["account": "2"]))
        try await wait("Account B reload started and blocked on gate") {
            host.accountGeneration == 1 && engine.requestedPaths.contains("/second")
        }
        #if os(macOS)
        pump()
        #endif

        XCTAssertNil(tab.signals)
        XCTAssertNil(tab.toast)
        XCTAssertNil(tab.sharing)
        XCTAssertFalse(tab.canGoBack)
        XCTAssertEqual(tab.path, [])
        #if os(macOS)
        XCTAssertNil(observedLatest)
        #endif

        // While Account B has not committed yet, fire late Account A JS messages and stale delegate callbacks.
        _ = try await js(tab, ##"""
        document.body.insertAdjacentHTML('beforeend', '<div data-native="{&quot;tabs&quot;:true,&quot;badges&quot;:{&quot;orders&quot;:&quot;99&quot;}}"></div><div data-native="{&quot;toast&quot;:{&quot;message&quot;:&quot;Late A&quot;}}"></div>')
        window.instantRecordHybrid.gather()
        window.InstantRecord.share('/secret')
        window.InstantRecord.visit('/inbox/42')
        window.InstantRecord.back()
        """##)
        tab.webView(tab.web, didFinish: nil)
        try await Task.sleep(nanoseconds: 200_000_000)
        #if os(macOS)
        pump()
        #endif

        XCTAssertNil(tab.signals, "late Account A signals must not repopulate cleared state before Account B commits")
        XCTAssertNil(tab.toast, "late Account A toast must not reappear before Account B commits")
        XCTAssertNil(tab.sharing, "late Account A share must be ignored before Account B commits")
        XCTAssertFalse(tab.canGoBack, "late callbacks must not restore canGoBack before Account B commits")
        XCTAssertEqual(tab.path, [], "late Account A visit must be ignored before Account B commits")
        #if os(macOS)
        XCTAssertNil(observedLatest, "late Account A signals must not repopulate HybridView.latest before Account B commits")
        #endif

        // Releasing the gate commits Account B cleanly.
        reloadGate.signal()
        try await wait("Account B committed") {
            tab.signals?.navbar?.title == "Account B" && tab.signals?.badges["orders"] == "1"
        }
        #if os(macOS)
        pump()
        XCTAssertEqual(observedLatest, tab.signals)
        XCTAssertEqual(observedLatest?.badge(for: host.shown[0].tab), "1")
        #endif
        XCTAssertNil(tab.toast)
        XCTAssertNil(tab.sharing)
        XCTAssertEqual(tab.path, [])
    }

    func testVisitHonorsReplaceForNonSheetNativePlacesAndPreservesSheetAndAppendBehavior() async throws {
        site.use([
            HybridConfig.Place(path: "/inbox/:thread", screen: "thread", view: nil, sheet: false),
            HybridConfig.Place(path: "/map", screen: nil, view: "Map", sheet: false),
            HybridConfig.Place(path: "/compose", screen: "compose", view: nil, sheet: true),
        ])
        let tab = page("<body><p>home</p></body>")
        try await wait("home signals") { tab.signals != nil }

        // replace: true on an empty path appends the route.
        tab.visit("/inbox/1", replace: true)
        XCTAssertEqual(tab.path, [Route("thread", ["thread": "1"])])

        // replace: false continues to append normally.
        tab.visit("/inbox/2", replace: false)
        XCTAssertEqual(tab.path, [Route("thread", ["thread": "1"]), Route("thread", ["thread": "2"])])

        // replace: true on a non-empty path replaces only the top route.
        tab.visit("/map?at=9", replace: true)
        XCTAssertEqual(tab.path, [Route("thread", ["thread": "1"]), .view("Map", ["at": "9"])])

        // Sheet places still present as sheet without altering path.
        tab.visit("/compose", replace: true)
        XCTAssertEqual(tab.sheet, Route("compose"))
        XCTAssertEqual(tab.path, [Route("thread", ["thread": "1"]), .view("Map", ["at": "9"])])

        // Bridge message and tap(item) with replace: true also replace top native place.
        _ = try await js(tab, "window.InstantRecord.visit('/inbox/3', { replace: true })")
        try await wait("bridge replace updated top route") {
            tab.path == [Route("thread", ["thread": "1"]), Route("thread", ["thread": "3"])]
        }

        let segment = try JSONDecoder().decode(
            PageSignals.Item.self,
            from: Data(#"{"title":"Map","href":"/map?at=10","replace":true}"#.utf8)
        )
        tab.tap(segment)
        XCTAssertEqual(tab.path, [Route("thread", ["thread": "1"]), .view("Map", ["at": "10"])])
    }
}

@MainActor
private final class CancellingNavigationSpy: NSObject, WKNavigationDelegate {
    private unowned let target: HybridTab
    private(set) var allowedURLs: [URL] = []

    init(forwardingTo target: HybridTab) {
        self.target = target
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        target.webView(webView, decidePolicyFor: navigationAction) { policy in
            if policy == .allow, let url = navigationAction.request.url {
                self.allowedURLs.append(url)
            }
            // Cancel before WebKit opens any real network socket.
            decisionHandler(.cancel)
        }
    }
}

@MainActor
private final class AsyncGate {
    private var isOpen = false
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private(set) lazy var task: Task<Void, Never> = Task { @MainActor [weak self] in
        await self?.wait()
    }

    private func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation in
            if isOpen {
                continuation.resume()
            } else {
                continuations.append(continuation)
            }
        }
    }

    func open() {
        guard !isOpen else { return }
        isOpen = true
        let pending = continuations
        continuations.removeAll()
        pending.forEach { $0.resume() }
    }
}

private final class LocalTestEngine: Engine {
    private let lock = NSLock()
    private var requests: [String] = []
    private var routesGate: DispatchSemaphore?
    private var blocks: [String: (semaphore: DispatchSemaphore, firstBody: String?, subsequentBody: String?, hitCount: Int)] = [:]

    var requestedPaths: [String] { lock.withLock { requests } }

    func blockRoutes(on semaphore: DispatchSemaphore) {
        lock.withLock { routesGate = semaphore }
    }

    func blockPath(_ path: String, on semaphore: DispatchSemaphore, firstBody: String? = nil, subsequentBody: String? = nil) {
        lock.withLock { blocks[path] = (semaphore, firstBody, subsequentBody, 0) }
    }

    func boot(database: String) -> Bool { true }
    func open(database: String) -> Bool { true }
    func notice() -> String { "" }
    func error() -> String { "" }
    func onExchange(_ answer: @escaping (String) -> String) {}

    func call(_ entry: String, _ input: String) -> String? {
        if entry == "routes" {
            let gate = lock.withLock { () -> DispatchSemaphore? in
                let pending = routesGate
                routesGate = nil
                return pending
            }
            gate?.wait()
            return [
                "GET /orders",
                "GET /first",
                "GET /second",
                "GET /stale-back",
                "GET /stale-reload",
                "GET /stale-account",
                "GET /stale-retry",
                "GET /slow-fetch",
                "GET /slow-page",
                "GET /account-page",
                "GET /selects",
            ].joined(separator: "\n")
        }
        if entry == "render" {
            return #"{"kind":"screen","id":"","text":"screen","action":"","params":{},"args":{},"props":{},"children":[]}"#
        }
        guard entry == "request" else { return "" }
        let firstLine = input.components(separatedBy: "\r\n")[0]
        let rawTarget = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let path = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget

        let blockAction: (semaphore: DispatchSemaphore?, bodyOverride: String?) = lock.withLock {
            requests.append(path)
            guard var entry = blocks[path] else { return (nil, nil) }
            entry.hitCount += 1
            blocks[path] = entry
            if entry.hitCount == 1 {
                return (entry.semaphore, entry.firstBody)
            }
            return (nil, entry.subsequentBody)
        }

        blockAction.semaphore?.wait()

        if let bodyOverride = blockAction.bodyOverride {
            return "200\nContent-Type: text/html; charset=utf-8\n\n" + bodyOverride
        }

        switch path {
        case "/orders":
            return "200\nContent-Type: text/html; charset=utf-8\n\n<title>Orders</title><div data-native='{\"navbar\":{\"title\":\"Orders\",\"pullToRefresh\":true,\"buttons\":[],\"segments\":[]}}'></div><a id=\"go-first\" href=\"/first\">First</a><p>orders</p>"
        case "/first":
            return "200\nContent-Type: text/html; charset=utf-8\n\n<title>First</title><div data-native='{\"navbar\":{\"title\":\"First\",\"pullToRefresh\":true,\"buttons\":[],\"segments\":[]}}'></div><form action=\"/orders\" method=\"get\"><button id=\"submit-orders\" type=\"submit\">Orders</button></form><p>first</p>"
        case "/second":
            return "200\nContent-Type: text/html; charset=utf-8\n\n<title>Second</title><div data-native='{\"navbar\":{\"title\":\"Second\",\"pullToRefresh\":true,\"buttons\":[],\"segments\":[]}}'></div><p>second</p>"
        case "/slow-fetch":
            return "200\nContent-Type: text/plain; charset=utf-8\n\nalive"
        case "/slow-page":
            return "200\nContent-Type: text/html; charset=utf-8\n\n<title>Slow</title><div data-native='{\"navbar\":{\"title\":\"Slow\",\"pullToRefresh\":true,\"buttons\":[],\"segments\":[]}}'></div><p>slow</p>"
        case "/selects":
            return """
            200
            Content-Type: text/html; charset=utf-8

            <title>Selects</title>
            <div data-native='{"navbar":{"title":"Selects","pullToRefresh":true,"buttons":[],"segments":[]}}'></div>
            <select id="explicit"><option value="a" selected>A</option><option value="b">B</option></select>
            <select id="implicit"><option value="x">X</option><option value="y">Y</option></select>
            <select id="disabled-first"><option value="" disabled>Pick</option><option value="m">M</option><option value="n">N</option></select>
            <select id="multi" multiple><option value="1" selected>1</option><option value="2">2</option></select>
            """
        default:
            return "200\nContent-Type: text/html; charset=utf-8\n\n<title>Page</title><p>\(path)</p>"
        }
    }
}
