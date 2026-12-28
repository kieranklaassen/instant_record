@testable import InstantRecordNative
import Combine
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

        // Part 3: Remote page clears UI state, failure, and forms tracking, fences committedURL,
        // reloads from the server for Account B, and resumes JS visits once Account B commits.
        let remoteServer = try LoopbackHTTPServer { path, hit in
            switch path {
            case "/orders/1":
                return "<title>List</title><body><p>list</p></body>"
            case "/done":
                return hit == 1
                    ? "<title>Done B</title><div data-native='{\"navbar\":{\"title\":\"Done B\",\"pullToRefresh\":true,\"buttons\":[],\"segments\":[]}}'></div><p>done b</p>"
                    : "<title>Done B Again</title><div data-native='{\"navbar\":{\"title\":\"Done B Again\",\"pullToRefresh\":true,\"buttons\":[],\"segments\":[]}}'></div>"
            default:
                return "<title>Page</title><body><p>\(path)</p></body>"
            }
        }
        defer { remoteServer.stop() }
        let remoteSite = HybridSite(server: remoteServer.url, data: .nonPersistent(), outside: { _ in })
        let remoteTab = HybridTab(site: remoteSite, path: "/orders/1")
        remoteTab.load()
        try await wait("remote list signals") { remoteTab.web.url?.path == "/orders/1" && remoteTab.signals != nil }
        _ = try await js(remoteTab, ##"history.pushState({}, '', '/new'); document.body.innerHTML = '<div data-native="{&quot;form&quot;:true}"></div><div data-native="{&quot;toast&quot;:{&quot;message&quot;:&quot;Draft&quot;}}"></div>'"##)
        try await wait("remote form recorded") { remoteTab.signals?.form == true && remoteTab.toast?.message == "Draft" }
        _ = try await js(remoteTab, "history.pushState({}, '', '/done'); document.body.innerHTML = '<p>done</p>'")
        try await wait("remote done ready") { remoteTab.signals?.url.hasSuffix("/done") == true && remoteTab.canGoBack }
        remoteTab.sharing = remoteServer.url.appending(path: "done")

        remoteTab.accountChanged()

        XCTAssertNil(remoteTab.signals)
        XCTAssertNil(remoteTab.toast)
        XCTAssertNil(remoteTab.sharing)
        XCTAssertNil(remoteTab.failure)
        XCTAssertFalse(remoteTab.canGoBack)

        try await wait("remote tab reloaded /done for account B") {
            remoteTab.signals?.navbar?.title == "Done B" && remoteTab.failure == nil
        }

        // Because forms was cleared, back() goes to /new instead of skipping over the previous account's form.
        remoteTab.back()
        try await wait("back landed on /new instead of skipping cleared form") { remoteTab.web.url?.path == "/new" }

        // Once Account B committed, same-origin visit uses JS visit again.
        _ = try await js(remoteTab, "window.recordedVisit = null; window.instantRecordHybrid.visit = (u, r) => { window.recordedVisit = [u, r] }")
        remoteTab.visit("/orders/9", replace: true)
        try await wait("remote JS visit works after Account B commits") {
            let visit = try await self.js(remoteTab, "return window.recordedVisit") as? [Any]
            return visit?.first as? String == remoteServer.url.appending(path: "orders/9").absoluteString && visit?.last as? Bool == true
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

    func testAccountChangedOnRemotePageFencesLateMessagesReloadsAndCommitsAccountB() async throws {
        // Part 1: drawsPages == false app (wired via site.watchSwitch) with a committed remote HTTP page
        // and an auxiliary PagePlace-held tab.
        let reloadGate = DispatchSemaphore(value: 0)
        defer { reloadGate.signal() }
        let remoteServer = try LoopbackHTTPServer { path, hit in
            switch path {
            case "/orders":
                return #"<title>Account A</title><div data-native='{"tabs":true,"badges":{"orders":"7"},"navbar":{"title":"Account A","pullToRefresh":true,"buttons":[],"segments":[]}}'></div><p>account a</p>"#
            case "/orders/2":
                if hit == 1 {
                    reloadGate.wait()
                }
                return #"<title>Account B</title><div data-native='{"tabs":true,"badges":{"orders":"1"},"navbar":{"title":"Account B","pullToRefresh":true,"buttons":[],"segments":[]}}'></div><p>account b</p>"#
            default:
                return "<title>Other</title><p>\(path)</p>"
            }
        }
        defer { remoteServer.stop() }

        let engine = FakeEngine()
        engine.syncs = false
        let app = AppHost(
            engine: engine,
            root: Route("mailbox", ["account": "1"]),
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
        app.settle()

        let suite = "hybrid-tab-remote-account-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let defaults = UserDefaults(suiteName: suite)!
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
        _ = HybridConfigStore(server: remoteServer.url, defaults: defaults, exchange: { _ in "200\n" + configJSON }).fetch()

        let remoteSite = HybridSite(server: remoteServer.url, data: .nonPersistent(), outside: { _ in })
        let capabilities = Capabilities(standard: false)
        var pingCalls = 0
        capabilities.add("ping") { _ in
            pingCalls += 1
            return ["ok": true]
        }
        remoteSite.capabilities = capabilities
        let host = HybridHost(
            site: remoteSite,
            app: app,
            screens: ["thread"],
            views: Screens(),
            defaults: defaults,
            exchange: { _ in "0\n" }
        )
        XCTAssertNil(host.site.local)
        XCTAssertNil(host.site.app)

        let tab = try XCTUnwrap(host.shown.first?.page)
        try await wait("Account A remote /orders committed") {
            tab.web.url?.path == "/orders" && tab.signals?.navbar?.title == "Account A" && !tab.web.isLoading
        }

        // Also register an auxiliary tab (as PagePlace does) with a guest screen on app.
        let auxiliaryTab = HybridTab(site: host.site, path: "/orders")
        let auxiliaryRoute = Route("thread", ["id": "aux-1"])
        auxiliaryTab.path = [auxiliaryRoute]
        app.visited([auxiliaryRoute], in: ObjectIdentifier(auxiliaryTab))
        try await wait("auxiliary guest screen drawn") { app.screens[auxiliaryRoute] != nil }

        _ = try await js(tab, ##"""
        history.pushState({}, '', '/orders/2')
        document.body.insertAdjacentHTML('beforeend', '<div data-native="{&quot;toast&quot;:{&quot;message&quot;:&quot;Account A Toast&quot;}}"></div>')
        """##)
        try await wait("Account A pushed /orders/2 with toast and canGoBack") {
            tab.web.url?.path == "/orders/2" && tab.toast?.message == "Account A Toast" && tab.canGoBack
        }
        tab.sharing = remoteServer.url.appending(path: "orders/2")

        // Switch to Account B while the remote reload of /orders/2 is blocked on the server.
        app.replace(with: Route("mailbox", ["account": "2"]))
        try await wait("Account B remote reload requested") {
            host.accountGeneration == 1 && remoteServer.requestedPaths.contains("/orders/2")
        }

        XCTAssertNil(tab.signals)
        XCTAssertNil(tab.toast)
        XCTAssertNil(tab.sharing)
        XCTAssertFalse(tab.canGoBack)
        XCTAssertEqual(tab.path, [])
        XCTAssertEqual(auxiliaryTab.path, [])
        try await wait("auxiliary tab guest route cleared even when drawsPages == false") {
            app.screens[auxiliaryRoute] == nil
        }

        // Fire late Account A JS messages and stale delegate callbacks while Account B has not committed.
        _ = try await js(tab, ##"""
        document.body.insertAdjacentHTML('beforeend', '<div data-native="{&quot;tabs&quot;:true,&quot;badges&quot;:{&quot;orders&quot;:&quot;99&quot;}}"></div><div data-native="{&quot;toast&quot;:{&quot;message&quot;:&quot;Late A&quot;}}"></div>')
        window.instantRecordHybrid.gather()
        window.InstantRecord.share('/secret')
        window.InstantRecord.visit('/inbox/42')
        window.InstantRecord.back()
        """##)
        tab.webView(tab.web, didFinish: nil)
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertNil(tab.signals, "late Account A remote signals must be fenced before Account B commits")
        XCTAssertNil(tab.toast, "late Account A remote toast must be fenced before Account B commits")
        XCTAssertNil(tab.sharing, "late Account A remote share must be fenced before Account B commits")
        XCTAssertFalse(tab.canGoBack, "late Account A callbacks must not restore canGoBack before Account B commits")
        XCTAssertEqual(tab.path, [], "late Account A remote visit must be fenced before Account B commits")

        let fencedCallResult = try await js(tab, """
        try {
            return JSON.stringify(await window.InstantRecord.call('ping', {}))
        } catch (error) {
            return 'refused:' + error.message
        }
        """) as? String
        XCTAssertEqual(fencedCallResult, "refused:Not allowed", "InstantRecord.call must be rejected while Account B reload is uncommitted")
        XCTAssertEqual(pingCalls, 0, "fenced capability handler must not run before Account B commits")

        // Release Account B's response and verify clean commit.
        reloadGate.signal()
        try await wait("Account B remote page committed") {
            tab.signals?.navbar?.title == "Account B" && tab.signals?.badges["orders"] == "1"
        }
        XCTAssertNil(tab.toast)
        XCTAssertNil(tab.sharing)
        XCTAssertNil(tab.failure)

        let committedCallResult = try await js(tab, """
        try {
            return JSON.stringify(await window.InstantRecord.call('ping', {}))
        } catch (error) {
            return 'refused:' + error.message
        }
        """) as? String
        XCTAssertEqual(committedCallResult, #"{"ok":true}"#, "InstantRecord.call must succeed once Account B commits")
        XCTAssertEqual(pingCalls, 1)

        // Part 2: Remote-only route in a compiled app (drawsPages == true, site.local != nil)
        // also reloads and fences cleanly on accountChanged().
        let compiledGate = DispatchSemaphore(value: 0)
        defer { compiledGate.signal() }
        let compiledRemoteServer = try LoopbackHTTPServer { path, hit in
            guard path == "/remote-only" else { return "<title>Other</title>" }
            if hit == 1 {
                return #"<title>Remote A</title><div data-native='{"navbar":{"title":"Remote A","pullToRefresh":true,"buttons":[],"segments":[]}}'></div>"#
            }
            compiledGate.wait()
            return #"<title>Remote B</title><div data-native='{"navbar":{"title":"Remote B","pullToRefresh":true,"buttons":[],"segments":[]}}'></div>"#
        }
        defer { compiledRemoteServer.stop() }

        let localEngine = LocalTestEngine()
        let folder = FileManager.default.temporaryDirectory.appending(path: "hybrid-tab-remote-only-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder.appending(path: "Pages"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let compiledApp = AppHost(engine: localEngine, root: Route("orders"), store: { _ in AppHost.Store(database: "d", endpoint: "e") }, exchange: { _ in "0\n" }, reachability: ManualReachability())
        compiledApp.start()
        let compiledSite = HybridSite(server: compiledRemoteServer.url, data: .nonPersistent(), outside: { _ in })
        compiledSite.draw(with: compiledApp, pages: LocalPages(app: compiledApp, server: compiledRemoteServer.url, bundled: folder.appending(path: "Pages"), copies: folder.appending(path: "copies")))
        try await waitForLocalRoutes(compiledSite)

        let compiledTab = HybridTab(site: compiledSite, path: "/remote-only")
        compiledTab.load()
        try await wait("remote-only route committed in compiled app") {
            compiledTab.web.url?.scheme == "http" && compiledTab.signals?.navbar?.title == "Remote A"
        }

        compiledTab.accountChanged()
        try await wait("compiled app remote-only reload requested") {
            compiledRemoteServer.requestedPaths.filter { $0 == "/remote-only" }.count >= 2
        }
        XCTAssertNil(compiledTab.signals)
        _ = try await js(compiledTab, "window.instantRecordHybrid.gather()")
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertNil(compiledTab.signals, "late signals from remote-only route in compiled app must be fenced")

        compiledGate.signal()
        try await wait("compiled app remote-only Account B committed") {
            compiledTab.signals?.navbar?.title == "Remote B"
        }
    }

    func testAccountChangedDuringInFlightAndFailedRemoteLoadsStopsStaleAndReloadsAccountB() async throws {
        // Part 1: Account switch during an initial in-flight remote load stops Account A's load and loads Account B.
        let inFlightGate = DispatchSemaphore(value: 0)
        defer { inFlightGate.signal() }
        let inFlightServer = try LoopbackHTTPServer { path, hit in
            guard path == "/slow" else { return "<title>Other</title>" }
            if hit == 1 {
                inFlightGate.wait()
                return #"<title>Stale A</title><div data-native='{"navbar":{"title":"Stale A","pullToRefresh":true,"buttons":[],"segments":[]}}'></div>"#
            }
            return #"<title>Fresh B</title><div data-native='{"navbar":{"title":"Fresh B","pullToRefresh":true,"buttons":[],"segments":[]}}'></div>"#
        }
        defer { inFlightServer.stop() }

        let inFlightSite = HybridSite(server: inFlightServer.url, data: .nonPersistent(), outside: { _ in })
        let inFlightTab = HybridTab(site: inFlightSite, path: "/slow")
        inFlightTab.load()
        try await wait("initial remote load in flight") {
            inFlightServer.requestedPaths.contains("/slow") && inFlightTab.web.isLoading
        }

        inFlightTab.accountChanged()
        try await wait("Account B reload started and committed") {
            inFlightTab.signals?.navbar?.title == "Fresh B" && inFlightTab.failure == nil
        }
        inFlightGate.signal()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(inFlightTab.signals?.navbar?.title, "Fresh B")
        XCTAssertGreaterThanOrEqual(inFlightServer.requestedPaths.filter { $0 == "/slow" }.count, 2)

        // Part 2: Account switch during a failed remote load clears failure and reloads Account B cleanly.
        let failFlag = SendableFlag(true)
        let flakyServer = try LoopbackHTTPServer { path, _ in
            guard path == "/flaky" else { return "<title>Other</title>" }
            if failFlag.on {
                return nil // Drop connections until Account B switch so automatic HTTP retries also fail.
            }
            return #"<title>Recovered B</title><div data-native='{"navbar":{"title":"Recovered B","pullToRefresh":true,"buttons":[],"segments":[]}}'></div>"#
        }
        defer { flakyServer.stop() }

        let flakySite = HybridSite(server: flakyServer.url, data: .nonPersistent(), outside: { _ in })
        let flakyTab = HybridTab(site: flakySite, path: "/flaky")
        flakyTab.load()
        try await wait("initial remote load failed") { flakyTab.failure != nil }

        let failedHits = flakyServer.requestedPaths.filter { $0 == "/flaky" }.count
        failFlag.on = false
        flakyTab.accountChanged()
        XCTAssertNil(flakyTab.failure, "accountChanged must clear stale failure overlay immediately")
        try await wait("failed remote tab recovered for Account B") {
            flakyTab.signals?.navbar?.title == "Recovered B" && flakyTab.failure == nil
        }
        XCTAssertGreaterThan(flakyServer.requestedPaths.filter { $0 == "/flaky" }.count, failedHits)

        // Part 3: Account switch during an in-flight provisional navigation over an already-committed remote page
        // fences late JS from the committed Account A page and loads Account B's target.
        let slowNextA = DispatchSemaphore(value: 0)
        let slowNextB = DispatchSemaphore(value: 0)
        defer {
            slowNextA.signal()
            slowNextB.signal()
        }
        let committedInFlightServer = try LoopbackHTTPServer { path, hit in
            switch path {
            case "/first":
                return #"<title>First A</title><div data-native='{"navbar":{"title":"First A","pullToRefresh":true,"buttons":[],"segments":[]}}'></div>"#
            case "/next":
                if hit == 1 {
                    _ = slowNextA.wait(timeout: .now() + 10)
                    return #"<title>Next A</title><div data-native='{"navbar":{"title":"Next A","pullToRefresh":true,"buttons":[],"segments":[]}}'></div>"#
                }
                if hit == 2 {
                    _ = slowNextB.wait(timeout: .now() + 10)
                }
                return #"<title>Next B</title><div data-native='{"navbar":{"title":"Next B","pullToRefresh":true,"buttons":[],"segments":[]}}'></div>"#
            default:
                return "<title>Other</title>"
            }
        }
        defer { committedInFlightServer.stop() }

        let committedInFlightSite = HybridSite(server: committedInFlightServer.url, data: .nonPersistent(), outside: { _ in })
        let committedInFlightTab = HybridTab(site: committedInFlightSite, path: "/first")
        committedInFlightTab.load()
        try await wait("first remote page committed") {
            committedInFlightTab.signals?.navbar?.title == "First A" && !committedInFlightTab.web.isLoading
        }

        // Start provisional navigation to /next (which stays in flight while /first remains displayed).
        _ = committedInFlightTab.web.load(URLRequest(url: committedInFlightServer.url.appending(path: "next")))
        try await wait("provisional /next hit 1 in flight") {
            committedInFlightServer.requestedPaths.contains("/next") && committedInFlightTab.web.isLoading
        }

        committedInFlightTab.accountChanged()
        try await wait("Account B /next reload started") {
            committedInFlightServer.requestedPaths.filter { $0 == "/next" }.count >= 2
        }
        XCTAssertNil(committedInFlightTab.signals)

        // Late JS from the still-visible /first page must be fenced while Account B's /next has not committed.
        _ = try await js(committedInFlightTab, "window.instantRecordHybrid.gather()")
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertNil(committedInFlightTab.signals)

        slowNextA.signal()
        slowNextB.signal()
        try await wait("Account B /next committed") {
            committedInFlightTab.signals?.navbar?.title == "Next B" && committedInFlightTab.failure == nil
        }
    }

    // MARK: - Task teardown and cancellation

    func testDeinitCancelsPendingNavigationAwaitingSettledPromptly() async throws {
        let engine = LocalTestEngine()
        let harness = makeLocalHarness(engine: engine)
        defer { try? FileManager.default.removeItem(at: harness.folder) }
        await harness.site.learnTask?.value

        let gate = makeGate()
        defer { gate.open() }
        harness.site.hold(until: gate.task)

        weak var weakTab: HybridTab?
        let pending: Task<Void, Never>
        do {
            let tab = HybridTab(site: harness.site, path: "/orders")
            weakTab = tab
            tab.load()
            pending = try XCTUnwrap(tab.pendingNavigation)
            await Task.yield()
        }

        XCTAssertNil(weakTab, "HybridTab must deallocate immediately while pendingNavigation awaits site.settled()")
        XCTAssertTrue(pending.isCancelled, "HybridTab.deinit must cancel pendingNavigation synchronously")
        await pending.value
        XCTAssertFalse(gate.task.isCancelled, "cancelling one tab must not cancel the site's shared ready task")
        XCTAssertTrue(engine.requestedPaths.isEmpty, "cancelled pendingNavigation must not request a page")
    }

    func testDeinitCancelsPendingNavigationAwaitingLocalLearnPromptly() async throws {
        let engine = LocalTestEngine()
        engine.returnNilRoutesOnce()
        let harness = makeLocalHarness(engine: engine)
        defer { try? FileManager.default.removeItem(at: harness.folder) }
        await harness.site.learnTask?.value
        XCTAssertTrue(harness.site.local?.routes.isEmpty == true)

        let routesGate = DispatchSemaphore(value: 0)
        var released = false
        defer { if !released { routesGate.signal() } }
        let routesEntered = AppHost.OneShotWaiter<Void>()
        engine.blockRoutes(on: routesGate, entered: routesEntered)

        weak var weakTab: HybridTab?
        let pending: Task<Void, Never>
        do {
            let tab = HybridTab(site: harness.site, path: "/orders")
            weakTab = tab
            tab.visit("/first")
            pending = try XCTUnwrap(tab.pendingNavigation)
            await withCheckedContinuation { routesEntered.attach($0) }
        }

        XCTAssertNil(weakTab, "HybridTab must deallocate immediately while pendingNavigation awaits local.learn()")
        XCTAssertTrue(pending.isCancelled, "HybridTab.deinit must cancel pendingNavigation while local.learn() is in flight")
        released = true
        routesGate.signal()
        await pending.value

        XCTAssertTrue(harness.site.local?.routes.isEmpty == true, "cancelled local.learn() must not populate routes")
        XCTAssertTrue(engine.requestedPaths.isEmpty, "cancelled pendingNavigation must not navigate after learn()")
    }

    func testBeginNavigationAndSupersededVisitCancelPreviousPendingNavigationPromptly() async throws {
        let engine = LocalTestEngine()
        let harness = makeLocalHarness(engine: engine)
        defer { try? FileManager.default.removeItem(at: harness.folder) }
        await harness.site.learnTask?.value

        let gate = makeGate()
        defer { gate.open() }
        harness.site.hold(until: gate.task)

        let tab = HybridTab(site: harness.site, path: "/orders")
        tab.visit("/first")
        let firstTask = try XCTUnwrap(tab.pendingNavigation)
        await Task.yield()

        tab.beginNavigation()
        XCTAssertTrue(firstTask.isCancelled)
        XCTAssertNil(tab.pendingNavigation)
        await firstTask.value

        tab.visit("/first")
        let secondTask = try XCTUnwrap(tab.pendingNavigation)
        await Task.yield()

        tab.visit("/second")
        let thirdTask = try XCTUnwrap(tab.pendingNavigation)
        XCTAssertTrue(secondTask.isCancelled)
        XCTAssertFalse(thirdTask.isCancelled)
        await secondTask.value
        XCTAssertNotNil(tab.pendingNavigation)
    }

    #if DEBUG
    private func loadLocalOrdersDeterministically(_ tab: HybridTab) async {
        let finished = AppHost.OneShotWaiter<Void>()
        let spy = FinishNotifyingNavigationSpy(forwardingTo: tab) {
            finished.resolve(())
        }
        tab.web.navigationDelegate = spy
        tab.load()
        await withCheckedContinuation { finished.attach($0) }
        tab.web.navigationDelegate = tab
    }

    func testRedrawnTracksReplacementBeginNavigationCancellationAndDeinitCancellationDeterministically() async throws {
        // Part 1: Replacement cancels previous in-flight redrawn() without clearing the newer slot
        // and skips JS evaluation for the cancelled task even when LocalPages.answer returns 499 (< 500).
        let engine = LocalTestEngine()
        let harness = makeLocalHarness(engine: engine)
        defer { try? FileManager.default.removeItem(at: harness.folder) }
        await harness.site.learnTask?.value

        let tab = HybridTab(site: harness.site, path: "/orders")
        await loadLocalOrdersDeterministically(tab)
        XCTAssertTrue(tab.hasCommittedScheme(LocalPages.scheme))

        _ = try await js(tab, "window.turboVisits = 0; window.Turbo = { visit: () => { window.turboVisits += 1 } }")

        let firstGate = DispatchSemaphore(value: 0)
        var releasedFirst = false
        defer { if !releasedFirst { firstGate.signal() } }
        let firstEntered = AppHost.OneShotWaiter<Void>()
        engine.blockPath("/orders", on: firstGate, entered: firstEntered)

        tab.redrawn()
        let firstTask = try XCTUnwrap(tab.redrawnTask)
        await withCheckedContinuation { firstEntered.attach($0) }

        let secondGate = DispatchSemaphore(value: 0)
        var releasedSecond = false
        defer { if !releasedSecond { secondGate.signal() } }
        let secondEntered = AppHost.OneShotWaiter<Void>()
        engine.blockPath("/orders", on: secondGate, entered: secondEntered)

        tab.redrawn()
        let secondTask = try XCTUnwrap(tab.redrawnTask)
        XCTAssertTrue(firstTask.isCancelled, "subsequent redrawn() must cancel the previous in-flight redrawn() task")
        XCTAssertFalse(secondTask.isCancelled)
        XCTAssertNotEqual(secondTask, firstTask)

        releasedFirst = true
        firstGate.signal()
        await firstTask.value
        await withCheckedContinuation { secondEntered.attach($0) }

        XCTAssertEqual(tab.redrawnTask, secondTask, "cancelled first redrawn() completion must not clear the newer redrawn() slot")
        let visitsBeforeSecond = try await js(tab, "return window.turboVisits") as? Int
        XCTAssertEqual(visitsBeforeSecond, 0, "cancelled redrawn() must not evaluate JS")

        releasedSecond = true
        secondGate.signal()
        await secondTask.value
        XCTAssertNil(tab.redrawnTask, "completed redrawn() must clear its tracking slot")
        let visitsAfterSecond = try await js(tab, "return window.turboVisits") as? Int
        XCTAssertEqual(visitsAfterSecond, 1, "active redrawn() must evaluate JS once upon completion")

        // Part 2: beginNavigation() cancels any in-flight redrawn() task and suppresses JS evaluation.
        _ = try await js(tab, "window.turboVisits = 0")
        let navGate = DispatchSemaphore(value: 0)
        var releasedNav = false
        defer { if !releasedNav { navGate.signal() } }
        let navEntered = AppHost.OneShotWaiter<Void>()
        engine.blockPath("/orders", on: navGate, entered: navEntered)

        tab.redrawn()
        let navCancelledTask = try XCTUnwrap(tab.redrawnTask)
        await withCheckedContinuation { navEntered.attach($0) }

        tab.beginNavigation()
        XCTAssertTrue(navCancelledTask.isCancelled, "beginNavigation() must cancel in-flight redrawn() task")
        XCTAssertNil(tab.redrawnTask, "beginNavigation() must clear redrawnTask slot")

        releasedNav = true
        navGate.signal()
        await navCancelledTask.value
        let visitsAfterBeginNavigation = try await js(tab, "return window.turboVisits") as? Int
        XCTAssertEqual(visitsAfterBeginNavigation, 0, "redrawn() cancelled by beginNavigation() must not evaluate JS")

        // Part 3: HybridTab.deinit cancels any in-flight redrawn() task synchronously without retaining the tab.
        let deinitEngine = LocalTestEngine()
        let deinitHarness = makeLocalHarness(engine: deinitEngine)
        defer { try? FileManager.default.removeItem(at: deinitHarness.folder) }
        await deinitHarness.site.learnTask?.value

        let deinitGate = DispatchSemaphore(value: 0)
        var releasedDeinit = false
        defer { if !releasedDeinit { deinitGate.signal() } }
        let deinitEntered = AppHost.OneShotWaiter<Void>()

        weak var weakTab: HybridTab?
        let deinitTask: Task<Void, Never>
        do {
            let ephemeralTab = HybridTab(site: deinitHarness.site, path: "/orders")
            weakTab = ephemeralTab
            await loadLocalOrdersDeterministically(ephemeralTab)
            XCTAssertTrue(ephemeralTab.hasCommittedScheme(LocalPages.scheme))
            deinitEngine.blockPath("/orders", on: deinitGate, entered: deinitEntered)
            ephemeralTab.redrawn()
            deinitTask = try XCTUnwrap(ephemeralTab.redrawnTask)
            await withCheckedContinuation { deinitEntered.attach($0) }
        }

        XCTAssertNil(weakTab, "HybridTab must deallocate immediately while redrawn() is in flight")
        XCTAssertTrue(deinitTask.isCancelled, "HybridTab.deinit must cancel in-flight redrawn() task synchronously")
        releasedDeinit = true
        deinitGate.signal()
        await deinitTask.value
    }
    #endif

    // MARK: - New-window parity, OnceAnswer synchronization, and blank href guards

    func testCreateWebViewRoutesNativePlacesUpdatesAskedAndEnforcesLocalOriginGuard() async throws {
        // Part 1: GET createWebViewWith for native places routes via visit() (push and sheet)
        // without loading in WebKit or overwriting asked.
        site.use([
            HybridConfig.Place(path: "/inbox/:thread", screen: "thread", view: nil, sheet: false),
            HybridConfig.Place(path: "/map", screen: nil, view: "Map", sheet: true),
        ])
        let tab = page(#"<body><a id="ext" href="https://elsewhere.test/blank" target="_blank">out</a></body>"#)
        try await wait("initial signals") { tab.signals != nil }
        tab.web.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        let initialAsked = URL(string: "http://localhost:3999/orders/1")!
        tab.asked = initialAsked

        _ = try await js(tab, "window.open('/inbox/42')")
        try await wait("createWebViewWith pushed native place") {
            tab.path == [Route("thread", ["thread": "42"])]
        }
        XCTAssertEqual(tab.web.url?.path, "/orders/1")
        XCTAssertEqual(tab.asked, initialAsked, "native-place createWebViewWith must not overwrite asked")

        _ = try await js(tab, "window.open('/map?at=7')")
        try await wait("createWebViewWith presented native sheet") {
            tab.sheet == .view("Map", ["at": "7"])
        }
        XCTAssertEqual(tab.web.url?.path, "/orders/1")
        XCTAssertEqual(tab.asked, initialAsked)

        // Part 2: External target="_blank" link opens outside once (not doubled).
        _ = try await js(tab, "document.querySelector('#ext').click()")
        try await wait("external link opened once") { !self.opened.isEmpty }
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(opened.map(\.absoluteString), ["https://elsewhere.test/blank"])

        // Part 3: Web GET in createWebViewWith updates asked synchronously even before
        // the subsequent load reaches decidePolicyFor, and POST to a native-place path
        // is NOT swallowed as a native place.
        let webTab = page(#"""
        <body>
          <form id="post-native" method="post" target="_blank" action="/inbox/42">
            <button id="submit-post" type="submit">Send</button>
          </form>
        </body>
        """#)
        try await wait("webTab signals") { webTab.signals != nil }
        webTab.web.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        let blockingNav = CreateWebViewTestNavigationSpy(allowTargetlessOnly: true)
        webTab.web.navigationDelegate = blockingNav
        webTab.asked = initialAsked

        _ = try await js(webTab, "window.open('/orders/2')")
        try await wait("createWebViewWith updated asked for web GET") {
            webTab.asked?.path == "/orders/2"
        }
        try await wait("createWebViewWith requested main-frame load for web GET") {
            blockingNav.mainFrameRequestedURLs.contains(where: { $0.path == "/orders/2" })
        }
        XCTAssertEqual(webTab.path, [])

        _ = try await js(webTab, "document.querySelector('#submit-post').click()")
        try await wait("createWebViewWith updated asked for POST matching native-place path") {
            webTab.asked?.path == "/inbox/42"
        }
        try await wait("createWebViewWith requested main-frame load for POST matching native-place path") {
            blockingNav.mainFrameRequestedURLs.contains(where: { $0.path == "/inbox/42" })
        }
        XCTAssertEqual(webTab.path, [], "POST request in createWebViewWith must not route as a GET native place")

        // Part 4: LocalPages.scheme non-GET requests in createWebViewWith are blocked from
        // remote origins and from local subframes, and allowed from the local main frame.
        let engine = LocalTestEngine()
        let harness = makeLocalHarness(engine: engine)
        defer { try? FileManager.default.removeItem(at: harness.folder) }
        try await waitForLocalRoutes(harness.site)

        // 4a. Remote page submitting POST target="_blank" to instant-record://app/second is blocked.
        let remoteOriginTab = HybridTab(site: harness.site, path: "/")
        remoteOriginTab.web.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        let remoteBypassSpy = CreateWebViewTestNavigationSpy(allowTargetlessOnly: false)
        remoteOriginTab.web.loadSimulatedRequest(
            URLRequest(url: URL(string: "http://localhost:3999/orders/1")!),
            responseHTML: #"""
            <body>
              <form id="attack" method="post" target="_blank" action="instant-record://app/second">
                <button id="go" type="submit">Attack</button>
              </form>
            </body>
            """#
        )
        try await wait("remoteOriginTab signals") { remoteOriginTab.signals != nil }
        remoteOriginTab.web.navigationDelegate = remoteBypassSpy
        let remoteInitialAsked = URL(string: "http://localhost:3999/orders/1")!
        remoteOriginTab.asked = remoteInitialAsked
        _ = try await js(remoteOriginTab, "document.querySelector('#go').click()")
        try await wait("remote POST target=_blank reached navigation spy") {
            remoteBypassSpy.targetlessActions.contains(where: { $0.request.url?.path == "/second" })
        }
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(remoteBypassSpy.mainFrameRequestedURLs, [], "cross-origin POST to local scheme must not trigger webView.load in createWebViewWith")
        XCTAssertEqual(remoteOriginTab.asked, remoteInitialAsked, "cross-origin POST to local scheme must be blocked in createWebViewWith")
        XCTAssertFalse(engine.requestedPaths.contains("/second"), "blocked cross-origin POST must not hit local engine")

        // 4b. Subframe inside a local page submitting POST target="_blank" to instant-record://app/second is blocked.
        let localTab = HybridTab(site: harness.site, path: "/orders")
        localTab.web.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        localTab.load()
        try await wait("local /orders committed") {
            localTab.web.url?.path == "/orders" && localTab.signals?.navbar?.title == "Orders"
        }
        let subframeSpy = CreateWebViewTestNavigationSpy(allowTargetlessOnly: false)
        localTab.web.navigationDelegate = subframeSpy
        let localInitialAsked = try XCTUnwrap(localTab.asked)
        _ = try await js(localTab, #"""
        const f = document.createElement('iframe');
        f.srcdoc = '<form id="sub" method="post" target="_blank" action="instant-record://app/second"><button id="subgo" type="submit">Go</button></form><script>document.querySelector("#subgo").click()</script>';
        document.body.append(f);
        """#)
        try await wait("subframe POST target=_blank reached navigation spy") {
            subframeSpy.targetlessActions.contains(where: { $0.request.url?.path == "/second" })
        }
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(subframeSpy.mainFrameRequestedURLs, [], "subframe POST to local scheme must not trigger webView.load in createWebViewWith")
        XCTAssertEqual(localTab.asked, localInitialAsked, "subframe POST to local scheme must be blocked in createWebViewWith")
        XCTAssertFalse(engine.requestedPaths.contains("/second"), "blocked subframe POST must not hit local engine")

        // 4c. Local main frame submitting POST target="_blank" to instant-record://app/second is allowed.
        localTab.web.navigationDelegate = localTab
        _ = try await js(localTab, #"""
        const form = document.createElement('form');
        form.method = 'post';
        form.target = '_blank';
        form.action = 'instant-record://app/second';
        document.body.append(form);
        form.submit();
        """#)
        try await wait("local main-frame POST loaded /second") {
            localTab.web.url?.path == "/second" && localTab.signals?.navbar?.title == "Second"
        }
        XCTAssertEqual(localTab.asked?.path, "/second")
        XCTAssertTrue(engine.requestedPaths.contains("/second"))
    }

    func testOnceAnswerSynchronizesMainActorAnswerAndOffMainDeinit() async throws {
        // 1. Unanswered OnceAnswer released off the main thread fires fallback once on MainActor.
        let offMainFired = expectation(description: "off-main deinit fires fallback once on MainActor")
        var offMainFallbacks = 0
        do {
            let released = AppHost.OneShotWaiter<Void>()
            let handoff: () -> Task<Void, Never> = {
                let once = HybridTab.OnceAnswer(otherwise: {
                    XCTAssertTrue(Thread.isMainThread)
                    offMainFallbacks += 1
                    offMainFired.fulfill()
                })
                return Task.detached {
                    await withCheckedContinuation { released.attach($0) }
                    withExtendedLifetime(once) {}
                }
            }
            let backgroundTask = handoff()
            released.resolve(())
            await backgroundTask.value
        }
        await fulfillment(of: [offMainFired], timeout: 2)
        XCTAssertEqual(offMainFallbacks, 1)

        // 2. Answered on MainActor then released off the main thread never fires fallback.
        var answered = 0
        var fallbacks = 0
        do {
            let released = AppHost.OneShotWaiter<Void>()
            let handoff: () -> Task<Void, Never> = {
                let once = HybridTab.OnceAnswer(otherwise: {
                    fallbacks += 1
                })
                let task = Task.detached {
                    await withCheckedContinuation { released.attach($0) }
                    withExtendedLifetime(once) {}
                }
                once.answer { answered += 1 }
                return task
            }
            let backgroundTask = handoff()
            released.resolve(())
            await backgroundTask.value
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(answered, 1)
        XCTAssertEqual(fallbacks, 0)
    }

    func testBlankAndMissingVisitHrefsDoNotNavigateOrReload() async throws {
        let tab = page("<body><p>stay</p></body>")
        try await wait("initial signals") { tab.signals != nil }
        // Even if the current URL matches a native place, blank visit must not resolve to it.
        site.use([HybridConfig.Place(path: "/orders/:id", screen: "order", view: nil, sheet: false)])
        _ = try await js(tab, "window.recordedVisit = null; window.instantRecordHybrid.visit = (u, r) => { window.recordedVisit = [u, r] }")
        let initialGeneration = tab.navigationGeneration
        let initialAsked = tab.asked

        // Direct API calls with empty/whitespace hrefs.
        tab.visit("")
        tab.visit("   \t\n  ")
        tab.go("")
        tab.go("   \n\t ")

        // Bridge messages with missing, empty, whitespace-only, or non-string urls.
        _ = try await js(tab, """
        window.webkit.messageHandlers.instantRecordHybrid.postMessage({ type: 'visit' })
        window.webkit.messageHandlers.instantRecordHybrid.postMessage({ type: 'visit', url: '' })
        window.webkit.messageHandlers.instantRecordHybrid.postMessage({ type: 'visit', url: '   \\t\\n ' })
        window.webkit.messageHandlers.instantRecordHybrid.postMessage({ type: 'visit', url: 42 })
        """)
        try await Task.sleep(nanoseconds: 200_000_000)

        let recordedVisit = try await js(tab, "return window.recordedVisit")
        XCTAssertTrue(recordedVisit == nil || recordedVisit is NSNull, "blank visit must not trigger JS visit/reload")
        XCTAssertEqual(tab.navigationGeneration, initialGeneration, "blank visit/go must not start a navigation")
        XCTAssertEqual(tab.asked, initialAsked, "blank visit/go must not overwrite asked")
        XCTAssertEqual(tab.path, [], "blank visit must not resolve to current URL's native place")
        XCTAssertNil(tab.sheet)

        // Uncommitted tab: blank visit/go must not trigger web.load.
        let freshTab = HybridTab(site: site, path: "/")
        let spy = CancellingNavigationSpy(forwardingTo: freshTab)
        freshTab.web.navigationDelegate = spy
        freshTab.visit("")
        freshTab.visit("   ")
        freshTab.go("")
        freshTab.go(" \n ")
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(spy.allowedURLs, [])
        XCTAssertNil(freshTab.asked)

        // Non-blank href with surrounding whitespace still navigates cleanly.
        tab.visit("  /other  ")
        try await wait("trimmed valid href navigated") {
            let visit = try await self.js(tab, "return window.recordedVisit") as? [Any]
            return visit?.first as? String == "http://localhost:3999/other"
        }
    }

    func testDeepLinkNonASCIIPagesWithPercentEscapesResolveWithoutDoubleEncoding() async throws {
        let cases: [(raw: String, expected: String)] = [
            ("/orders/1?q=café%26tea", "http://localhost:3999/orders/1?q=caf%C3%A9%26tea"),
            ("/orders/café/1%202", "http://localhost:3999/orders/caf%C3%A9/1%202"),
            ("/orders/1#café%20top", "http://localhost:3999/orders/1#caf%C3%A9%20top"),
        ]

        let committedTab = page("<body><p>ready</p></body>")
        try await wait("committed tab signals") { committedTab.signals != nil }
        _ = try await js(committedTab, "window.recordedVisit = null; window.instantRecordHybrid.visit = (u, r) => { window.recordedVisit = [u, r] }")

        for item in cases {
            let deepLink = try XCTUnwrap(DeepLink.url(.page(item.raw), scheme: "com.example.shop"), item.raw)
            let routed = try XCTUnwrap(
                DeepLink.route(deepLink, scheme: "com.example.shop", opens: ["page:/orders"], views: Screens(), server: server),
                item.raw
            )
            XCTAssertEqual(routed, .page(item.raw), item.raw)
            let pagePath = try XCTUnwrap(routed.pagePath)

            let freshTab = HybridTab(site: site, path: pagePath)
            let spy = CancellingNavigationSpy(forwardingTo: freshTab)
            freshTab.web.navigationDelegate = spy
            freshTab.load()
            XCTAssertEqual(freshTab.asked?.absoluteString, item.expected, item.raw)

            _ = try await js(committedTab, "window.recordedVisit = null")
            committedTab.visit(pagePath)
            try await wait("JS visit for \(item.raw)") {
                let visit = try await self.js(committedTab, "return window.recordedVisit") as? [Any]
                return visit?.first as? String == item.expected
            }
        }

        // Spaces and square brackets in non-authority components are pre-encoded before strict parsing, and IDN hosts still punycode-encode.
        let fallbackTab = HybridTab(site: site, path: "/orders/1?q=café 2")
        let fallbackSpy = CancellingNavigationSpy(forwardingTo: fallbackTab)
        fallbackTab.web.navigationDelegate = fallbackSpy
        fallbackTab.load()
        XCTAssertEqual(fallbackTab.asked?.absoluteString, "http://localhost:3999/orders/1?q=caf%C3%A9%202")

        fallbackTab.visit("/orders/a[1]")
        XCTAssertEqual(fallbackTab.asked?.absoluteString, "http://localhost:3999/orders/a%5B1%5D")

        opened = []
        fallbackTab.visit("https://café.test/orders/1")
        XCTAssertEqual(opened.map(\.absoluteString), ["https://xn--caf-dma.test/orders/1"])

        // Native place parameter matching also decodes %26 cleanly instead of %2526.
        site.use([HybridConfig.Place(path: "/orders/:id", screen: "order", view: nil, sheet: false)])
        committedTab.visit("/orders/1?q=café%26tea")
        XCTAssertEqual(committedTab.path, [Route("order", ["id": "1", "q": "café&tea"])])
    }

    private func makeShareItem(_ shareURL: String?) throws -> PageSignals.Item {
        let payload: [String: Any] = shareURL.map { ["title": "Share", "share": true, "shareURL": $0] }
            ?? ["title": "Share", "share": true]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(PageSignals.Item.self, from: data)
    }

    func testResolveRejectsUnsafeSchemesMalformedAddressesControlsAndNonASCIIWhitespace() async throws {
        let tab = HybridTab(site: site, path: "/")
        let spy = CancellingNavigationSpy(forwardingTo: tab)
        tab.web.navigationDelegate = spy
        opened = []

        // Representative integration set verifying HybridTab.visit/go wiring; full parser matrix lives in HybridTabURLValidationTests.
        let rejected = [
            "javascript:alert(1)",
            "file:///etc/hosts",
            "instant-record://app/orders",
            "http://user:pass@localhost:3999/orders",
            "http://%6cocalhost:3999/orders",
            "/orders/1\n2",
            "/orders\u{00A0}",
            "/orders/%ZZ",
            "//\u{0301}evil.test",
            "mailto:?",
            "facetime://user:pass@example.test",
        ]

        for candidate in rejected {
            tab.visit(candidate)
            tab.go(candidate)
            XCTAssertNil(tab.asked, "visit/go must reject \(candidate.debugDescription)")
            XCTAssertEqual(tab.navigationGeneration, 0, "visit/go must not start navigation for \(candidate.debugDescription)")
            XCTAssertEqual(opened, [], "visit/go must not open outside for \(candidate.debugDescription)")
        }

        // Valid same-origin, foreign-origin, scheme-relative IDN, and external navigation URLs wire to ask/outside cleanly.
        tab.visit(" \t\n\r/orders/2?tab=open#top\r\n ")
        XCTAssertEqual(tab.asked?.absoluteString, "http://localhost:3999/orders/2?tab=open#top")

        tab.visit("/orders?filter[status]=open&q=café 2%26tea")
        XCTAssertEqual(tab.asked?.absoluteString, "http://localhost:3999/orders?filter%5Bstatus%5D=open&q=caf%C3%A9%202%26tea")

        tab.visit("https://elsewhere.test/docs")
        tab.visit("//café.test/orders/1?q=café%26tea")
        tab.visit("mailto:a@b.c?subject=hello world&body=a%26b")
        tab.visit("tel:+1 555 123 4567")
        tab.visit("facetime://test@example.test")
        XCTAssertEqual(opened.map(\.absoluteString), [
            "https://elsewhere.test/docs",
            "http://xn--caf-dma.test/orders/1?q=caf%C3%A9%26tea",
            "mailto:a@b.c?subject=hello%20world&body=a%26b",
            "tel:+1%20555%20123%204567",
            "facetime://test@example.test",
        ])

        // Relative query strings and fragments resolve cleanly against the committed page URL.
        let committedTab = page("<body><p>ready</p></body>")
        try await wait("committed tab signals") { committedTab.signals != nil }
        _ = try await js(committedTab, "window.recordedVisit = null; window.instantRecordHybrid.visit = (u, r) => { window.recordedVisit = u }")

        committedTab.visit("?page=4")
        try await wait("relative query visit") {
            try await self.js(committedTab, "return window.recordedVisit") as? String == "http://localhost:3999/orders/1?page=4"
        }

        _ = try await js(committedTab, "window.recordedVisit = null")
        committedTab.visit("#details")
        try await wait("relative fragment visit") {
            try await self.js(committedTab, "return window.recordedVisit") as? String == "http://localhost:3999/orders/1#details"
        }
    }

    func testSharedGuardsAgainstUnsafeSchemesForeignOriginsMalformedURLsAndLocalSchemeRelative() async throws {
        // 1. Committed remote page at http://localhost:3999/orders/1
        let remoteTab = page("<body><p>orders</p></body>")
        try await wait("remote page signals") { remoteTab.signals != nil }

        XCTAssertEqual(remoteTab.shared(try makeShareItem("/orders/2")).absoluteString, "http://localhost:3999/orders/2")
        XCTAssertEqual(
            remoteTab.shared(try makeShareItem("  /orders/2?q=café%26tea#top  ")).absoluteString,
            "http://localhost:3999/orders/2?q=caf%C3%A9%26tea#top"
        )
        XCTAssertEqual(remoteTab.shared(try makeShareItem("http://localhost:3999/orders/3")).absoluteString, "http://localhost:3999/orders/3")
        let uppercaseHostShared = remoteTab.shared(try makeShareItem("http://LOCALHOST:3999/orders/4"))
        XCTAssertEqual(uppercaseHostShared.scheme?.lowercased(), "http")
        XCTAssertEqual(uppercaseHostShared.host?.lowercased(), "localhost")
        XCTAssertEqual(uppercaseHostShared.port, 3999)
        XCTAssertEqual(uppercaseHostShared.path, "/orders/4")
        XCTAssertEqual(remoteTab.shared(try makeShareItem("//localhost:3999/orders/5")).absoluteString, "http://localhost:3999/orders/5")
        XCTAssertEqual(remoteTab.shared(try makeShareItem(nil)).absoluteString, "http://localhost:3999/orders/1")
        XCTAssertEqual(remoteTab.shared(try makeShareItem("")).absoluteString, "http://localhost:3999/orders/1")
        XCTAssertEqual(remoteTab.shared(try makeShareItem("   \t\n ")).absoluteString, "http://localhost:3999/orders/1")

        let rejectedRemoteShareURLs = [
            "file:///etc/hosts",
            "javascript:alert(1)",
            "data:text/html,hi",
            "mailto:a@b.c",
            "tel:123",
            "facetime://test@example.test",
            "https://evil.test/phish",
            "http://evil.test/phish",
            "http://localhost:4000/orders",
            "https://localhost:3999/orders",
            "//evil.test/phish",
            "instant-record://app/orders",
            "instant-record://evil.test/orders",
            "http://user:pass@localhost:3999/orders",
            "http://%6cocalhost:3999/orders",
            "http://localhost:0/orders",
            "/orders\u{0085}",
            "/orders\u{00A0}",
            "/orders\u{2028}",
            "/orders/a%C2%A0b",
            "/orders/%ZZ",
            "/orders/%FF",
            "/\\evil.test",
            "/orders/1\n2",
            "/orders#a#b",
        ]
        for candidate in rejectedRemoteShareURLs {
            XCTAssertEqual(
                remoteTab.shared(try makeShareItem(candidate)).absoluteString,
                "http://localhost:3999/orders/1",
                "shared() must fall back to page URL for \(candidate.debugDescription)"
            )
        }

        // 2. Uncommitted tab and tabs on untrusted foreign/file pages fall back to server.
        let uncommittedTab = HybridTab(site: site, path: "/")
        for candidate in ["file:///etc/hosts", "javascript:alert(1)", "https://evil.test/phish", "//evil.test/phish"] {
            XCTAssertEqual(
                uncommittedTab.shared(try makeShareItem(candidate)).absoluteString,
                server.absoluteString,
                "uncommitted shared() must fall back to server for \(candidate.debugDescription)"
            )
        }

        let foreignTab = page("<body></body>", at: "http://evil.test/", guarded: false)
        try await wait("foreign page loaded") { foreignTab.web.url?.host == "evil.test" }
        XCTAssertEqual(foreignTab.shared(try makeShareItem("/orders/2")).absoluteString, "http://localhost:3999/orders/2")
        XCTAssertEqual(foreignTab.shared(try makeShareItem(nil)).absoluteString, server.absoluteString)
        XCTAssertEqual(foreignTab.shared(try makeShareItem("file:///etc/hosts")).absoluteString, server.absoluteString)
        let foreignSpy = CancellingNavigationSpy(forwardingTo: foreignTab)
        foreignTab.web.navigationDelegate = foreignSpy
        opened = []
        foreignTab.visit("/orders/2")
        XCTAssertEqual(foreignTab.asked?.absoluteString, "http://localhost:3999/orders/2")
        XCTAssertEqual(opened, [], "relative visit on foreign web.url must resolve against server, not foreign origin")

        let fileTab = page("<body></body>", at: "file:///tmp/page.html", guarded: false)
        try await wait("file page loaded") { fileTab.web.url?.scheme == "file" }
        XCTAssertEqual(fileTab.shared(try makeShareItem("/orders/2")).absoluteString, "http://localhost:3999/orders/2")
        XCTAssertEqual(fileTab.shared(try makeShareItem(nil)).absoluteString, server.absoluteString)
        XCTAssertEqual(fileTab.shared(try makeShareItem("javascript:alert(1)")).absoluteString, server.absoluteString)

        let blankTab = page("<body></body>", at: "about:blank", guarded: false)
        try await wait("about:blank loaded") { blankTab.web.url?.absoluteString == "about:blank" }
        XCTAssertEqual(blankTab.shared(try makeShareItem("/orders/2")).absoluteString, "http://localhost:3999/orders/2")
        XCTAssertEqual(blankTab.shared(try makeShareItem(nil)).absoluteString, server.absoluteString)
        let blankSpy = CancellingNavigationSpy(forwardingTo: blankTab)
        blankTab.web.navigationDelegate = blankSpy
        blankTab.visit("/orders/2")
        XCTAssertEqual(blankTab.asked?.absoluteString, "http://localhost:3999/orders/2")

        let credentialedTab = page("<body></body>", at: "http://user:pass@localhost:3999/orders/1", guarded: false)
        try await wait("credentialed page loaded") { credentialedTab.web.url?.user == "user" }
        XCTAssertEqual(credentialedTab.shared(try makeShareItem(nil)).absoluteString, server.absoluteString)
        XCTAssertEqual(credentialedTab.shared(try makeShareItem("file:///etc/hosts")).absoluteString, server.absoluteString)
        XCTAssertEqual(credentialedTab.shared(try makeShareItem("/orders/2")).absoluteString, "http://localhost:3999/orders/2")
        let credentialedSpy = CancellingNavigationSpy(forwardingTo: credentialedTab)
        credentialedTab.web.navigationDelegate = credentialedSpy
        opened = []
        credentialedTab.visit("/orders/2")
        XCTAssertEqual(credentialedTab.asked?.absoluteString, "http://localhost:3999/orders/2")
        XCTAssertEqual(opened, [], "relative visit on credentialed web.url must resolve against server without credentials")

        let usernameOnlyTab = page("<body></body>", at: "http://user@localhost:3999/orders/1", guarded: false)
        try await wait("username-only credentialed page loaded") {
            usernameOnlyTab.web.url?.user == "user" && usernameOnlyTab.web.url?.password == nil
        }
        XCTAssertEqual(usernameOnlyTab.shared(try makeShareItem(nil)).absoluteString, server.absoluteString)
        XCTAssertEqual(usernameOnlyTab.shared(try makeShareItem("/orders/2")).absoluteString, "http://localhost:3999/orders/2")
        let usernameOnlySpy = CancellingNavigationSpy(forwardingTo: usernameOnlyTab)
        usernameOnlyTab.web.navigationDelegate = usernameOnlySpy
        opened = []
        usernameOnlyTab.visit("/orders/2")
        XCTAssertEqual(usernameOnlyTab.asked?.absoluteString, "http://localhost:3999/orders/2")
        XCTAssertEqual(opened, [], "relative visit on username-only credentialed web.url must resolve against server without credentials")

        for tainted in [
            "http://localhost:3999/orders/%00",
            "http://localhost:3999/orders/a%C2%A0b",
            "http://localhost:3999/orders/%FF",
        ] {
            let taintedTab = page("<body></body>", at: tainted, guarded: false)
            try await wait("tainted page loaded: \(tainted)") { taintedTab.web.url?.absoluteString == tainted }
            XCTAssertEqual(taintedTab.shared(try makeShareItem(nil)).absoluteString, server.absoluteString, tainted)
            XCTAssertEqual(taintedTab.shared(try makeShareItem("?page=2")).absoluteString, "http://localhost:3999?page=2", tainted)
            let taintedSpy = CancellingNavigationSpy(forwardingTo: taintedTab)
            taintedTab.web.navigationDelegate = taintedSpy
            opened = []
            taintedTab.visit("?page=2")
            XCTAssertEqual(taintedTab.asked?.absoluteString, "http://localhost:3999?page=2", tainted)
            XCTAssertEqual(opened, [], "relative visit on tainted web.url must resolve against server: \(tainted)")
        }

        // 3. Local page at instant-record://app/orders rewrites owned URLs to server and rejects foreign/local-scheme-relative URLs.
        let engine = LocalTestEngine()
        let harness = makeLocalHarness(engine: engine)
        defer { try? FileManager.default.removeItem(at: harness.folder) }
        try await waitForLocalRoutes(harness.site)

        let localTab = HybridTab(site: harness.site, path: "/orders")
        localTab.load()
        try await wait("local orders committed") {
            localTab.web.url?.path == "/orders" && localTab.signals?.navbar?.title == "Orders"
        }

        XCTAssertEqual(localTab.shared(try makeShareItem(nil)).absoluteString, "http://localhost:3999/orders")
        XCTAssertEqual(localTab.shared(try makeShareItem("/orders/2")).absoluteString, "http://localhost:3999/orders/2")
        XCTAssertEqual(localTab.shared(try makeShareItem("//app/orders/3")).absoluteString, "http://localhost:3999/orders/3")
        XCTAssertEqual(localTab.shared(try makeShareItem("instant-record://app/orders/4")).absoluteString, "http://localhost:3999/orders/4")
        XCTAssertEqual(localTab.shared(try makeShareItem("http://localhost:3999/orders/5")).absoluteString, "http://localhost:3999/orders/5")

        let rejectedLocalShareURLs = [
            "//evil.test/phish",
            "instant-record://evil.test/phish",
            "INSTANT-RECORD://app/orders/9",
            "instant-record://app:80/orders/9",
            "instant-record://app:/orders/9",
            "instant-record://user@app/orders/9",
            "https://evil.test/phish",
            "file:///etc/hosts",
            "javascript:alert(1)",
            "/orders/9\u{00A0}",
            "/orders/9\u{0085}",
        ]
        for candidate in rejectedLocalShareURLs {
            XCTAssertEqual(
                localTab.shared(try makeShareItem(candidate)).absoluteString,
                "http://localhost:3999/orders",
                "local shared() must fall back to server page URL for \(candidate.debugDescription)"
            )
        }
    }

    func testShareBridgeActionEnforcesSameValidationAsSharedAndResolve() async throws {
        // 1. Remote page bridge share messages
        let remoteTab = page("<body><p>orders</p></body>")
        try await wait("remote page signals") { remoteTab.signals != nil }

        var remoteObserved: [URL] = []
        let remoteSub = remoteTab.$sharing.compactMap { $0 }.sink { remoteObserved.append($0) }
        defer { remoteSub.cancel() }

        _ = try await js(remoteTab, #"""
        const bad = [
          "",
          "   ",
          "file:///etc/hosts",
          "javascript:alert(1)",
          "mailto:a@b.c",
          "https://evil.test/phish",
          "//evil.test/phish",
          "http://user@localhost:3999/orders",
          "http://%6cocalhost:3999/orders",
          "/orders\u0085",
          "/orders\u00A0",
          "/orders\u2028",
          "/orders/%ZZ",
          "/orders/%FF",
          "/\\evil.test",
          "instant-record://app/orders"
        ]
        for (const url of bad) {
          window.webkit.messageHandlers.instantRecordHybrid.postMessage({ type: "share", url })
        }
        window.InstantRecord.share('/orders/2?q=café%26tea')
        """#)
        try await wait("remote share set") { remoteTab.sharing != nil }
        XCTAssertEqual(
            remoteObserved.map(\.absoluteString),
            ["http://localhost:3999/orders/2?q=caf%C3%A9%26tea"],
            "share() must ignore unsafe, foreign, malformed, and non-ASCII-whitespace URLs before accepting the valid sentinel"
        )

        // 2. Local page bridge share messages
        let engine = LocalTestEngine()
        let harness = makeLocalHarness(engine: engine)
        defer { try? FileManager.default.removeItem(at: harness.folder) }
        try await waitForLocalRoutes(harness.site)

        let localTab = HybridTab(site: harness.site, path: "/orders")
        localTab.load()
        try await wait("local orders committed") {
            localTab.web.url?.path == "/orders" && localTab.signals?.navbar?.title == "Orders"
        }

        var localObserved: [URL] = []
        let localSub = localTab.$sharing.compactMap { $0 }.sink { localObserved.append($0) }
        defer { localSub.cancel() }

        _ = try await js(localTab, #"""
        const bad = [
          "//evil.test/phish",
          "//\uFF21pp/orders",
          "//\u200Bapp/orders",
          "instant-record://evil.test/phish",
          "https://evil.test/phish",
          "file:///etc/hosts",
          "javascript:alert(1)",
          "/orders\u00A0"
        ]
        for (const url of bad) {
          window.webkit.messageHandlers.instantRecordHybrid.postMessage({ type: "share", url })
        }
        window.InstantRecord.share('/orders/7')
        """#)
        try await wait("local share set") { localTab.sharing != nil }
        XCTAssertEqual(
            localObserved.map(\.absoluteString),
            ["http://localhost:3999/orders/7"],
            "local share() must ignore unsafe, foreign, and local scheme-relative URLs before accepting the valid sentinel"
        )
    }

    func testWHATWGURLsPassThroughWebKitBridgeResolveShareAndSharedWithoutDoubleEncoding() async throws {
        let rawRelative = "/orders/a|b?pipe=1|2&braces={x}&caret=1^2&tick=`x`&keep=%26#sec|1{a}^b"
        let expectedURL = "http://localhost:3999/orders/a%7Cb?pipe=1%7C2&braces=%7Bx%7D&caret=1%5E2&tick=%60x%60&keep=%26#sec%7C1%7Ba%7D%5Eb"
        let html = #"""
        <title>Orders</title>
        <div data-native='{"navbar":{"title":"Orders","pullToRefresh":true,"buttons":[{"title":"Share","share":true,"shareURL":"/orders/a|b?pipe=1|2&braces={x}&caret=1^2&tick=`x`&keep=%26#sec|1{a}^b"}],"segments":[]}}' hidden></div>
        <body><a id="whatwg-link" href="/orders/a|b?pipe=1|2&braces={x}&caret=1^2&tick=`x`&keep=%26#sec|1{a}^b">open</a></body>
        """#
        let tab = page(html)
        try await wait("initial signals") { tab.signals?.navbar?.buttons.count == 1 }

        // Confirm WebKit's live WHATWG serialization keeps | in path, |{}^` in query, and |{}^ in fragment unencoded.
        let rawWhatwgHref = try await js(tab, "return new URL(\"/orders/a|b?pipe=1|2&braces={x}&caret=1^2&tick=`x`&keep=%26#sec|1{a}^b\", location.href).href") as? String
        let whatwgHref = try XCTUnwrap(rawWhatwgHref)
        XCTAssertEqual(whatwgHref, "http://localhost:3999\(rawRelative)")

        // 1. data-native shareURL and direct shared() accept WHATWG URLs without double-encoding.
        let shareButton = try XCTUnwrap(tab.signals?.navbar?.buttons.first)
        XCTAssertEqual(tab.shared(shareButton).absoluteString, expectedURL)
        XCTAssertEqual(tab.shared(try makeShareItem(whatwgHref)).absoluteString, expectedURL)

        // 2. HybridBridge InstantRecord.visit(new URL(...).href) resolves and visits without double-encoding.
        _ = try await js(tab, "window.recordedVisit = null; window.instantRecordHybrid.visit = (u, r) => { window.recordedVisit = u }")
        _ = try await js(tab, "window.InstantRecord.visit(new URL(\"/orders/a|b?pipe=1|2&braces={x}&caret=1^2&tick=`x`&keep=%26#sec|1{a}^b\", location.href).href)")
        try await wait("bridge visit recorded") {
            try await self.js(tab, "return window.recordedVisit") as? String == expectedURL
        }

        // 3. HybridBridge InstantRecord.share(new URL(...).href) publishes sharing URL without double-encoding.
        var sharedObserved: [URL] = []
        let sub = tab.$sharing.compactMap { $0 }.sink { sharedObserved.append($0) }
        defer { sub.cancel() }

        _ = try await js(tab, "window.InstantRecord.share(new URL(\"/orders/a|b?pipe=1|2&braces={x}&caret=1^2&tick=`x`&keep=%26#sec|1{a}^b\", location.href).href)")
        try await wait("bridge explicit share") { sharedObserved.count == 1 }
        XCTAssertEqual(sharedObserved.last?.absoluteString, expectedURL)

        // 4. Live location.href after history.pushState passes through InstantRecord.share() and shared(nil) cleanly.
        let rawPushedHref = try await js(tab, """
                history.pushState({}, "", "/orders/a|b?pipe=1|2&braces={x}&caret=1^2&tick=`x`&keep=%26#sec|1{a}^b");
                window.InstantRecord.share();
                return location.href;
            """) as? String
        let pushedHref = try XCTUnwrap(rawPushedHref)
        XCTAssertEqual(pushedHref, "http://localhost:3999\(rawRelative)")
        try await wait("bridge location.href share") { sharedObserved.count == 2 }
        XCTAssertEqual(sharedObserved.last?.absoluteString, expectedURL)
        XCTAssertEqual(tab.shared(try makeShareItem(nil)).absoluteString, expectedURL)

        // 5. Clicking a real <a href> matching a native place routes through HybridBridge url.href and decodes params cleanly.
        site.use([HybridConfig.Place(path: "/orders/:slug", screen: "order", view: nil, sheet: false)])
        try await Task.sleep(nanoseconds: 100_000_000)
        _ = try await js(tab, "document.querySelector('#whatwg-link').click()")
        try await wait("native place opened from WHATWG link") { !tab.path.isEmpty }
        XCTAssertEqual(
            tab.path,
            [Route("order", ["slug": "a|b", "pipe": "1|2", "braces": "{x}", "caret": "1^2", "tick": "`x`", "keep": "&"])]
        )

        // 6. Genuinely malformed URLs (raw {}/^/` in path, raw ` in fragment, raw <> in query) remain rejected.
        let pathBeforeBad = tab.path
        let countBeforeBad = sharedObserved.count
        let sentinelURL = "http://localhost:3999/sentinel"
        _ = try await js(tab, """
            window.recordedVisits = [];
            window.instantRecordHybrid.visit = (u, r) => { window.recordedVisits.push(u) };
            for (const bad of ["/orders/{id}", "/orders/a`b", "/orders/a^b", "/orders#a`b", "/orders?q=<script>"]) {
                window.InstantRecord.visit(bad);
                window.InstantRecord.share(bad);
            }
            window.InstantRecord.visit("/sentinel");
            window.InstantRecord.share("/sentinel");
        """)
        try await wait("sentinel bridge visit and share") {
            let visits = try await self.js(tab, "return window.recordedVisits") as? [String] ?? []
            return visits.contains(sentinelURL) && sharedObserved.contains { $0.absoluteString == sentinelURL }
        }
        let visitsAfterBad = try await js(tab, "return window.recordedVisits") as? [String] ?? []
        XCTAssertEqual(visitsAfterBad, [sentinelURL], "malformed bridge visits must be rejected before the sentinel")
        XCTAssertEqual(tab.path, pathBeforeBad, "malformed bridge visits must not route to a registered native place")
        XCTAssertEqual(sharedObserved.count, countBeforeBad + 1, "malformed bridge shares must be rejected before the sentinel")
        XCTAssertEqual(sharedObserved.suffix(1).map(\.absoluteString), [sentinelURL])
        XCTAssertEqual(tab.shared(try makeShareItem("/orders/{id}")).absoluteString, expectedURL)
    }

    func testPageSignalsUpdateOnRailsBracketedAndWHATWGURLsWhileRejectingStaleOrRelativeSnapshots() async throws {
        let loopback = try LoopbackHTTPServer { path, _ in
            switch path {
            case "/":
                return #"""
                <title>Home</title>
                <div data-native='{"navbar":{"title":"Home","pullToRefresh":true,"buttons":[],"segments":[]}}' hidden></div>
                <body><a id="rails-filter" href="/orders?filter[status]=open">Open orders</a></body>
                """#
            case "/orders":
                return #"""
                <title>Open Orders</title>
                <div data-native='{"tabs":true,"form":true,"navbar":{"title":"Open Orders","pullToRefresh":true,"buttons":[{"title":"Share","share":true,"shareURL":"/orders?filter[status]=open"}],"segments":[]},"fab":{"title":"New","icon":"plus","href":"/orders/new"}}' hidden></div>
                <div data-native='{"toast":{"message":"Filtered"}}' hidden></div>
                <body><p>Filtered</p></body>
                """#
            default:
                return #"<title>Other</title><body><p>Other</p></body>"#
            }
        }
        defer { loopback.stop() }

        let loopbackSite = HybridSite(server: loopback.url, data: .nonPersistent()) { [weak self] in self?.opened.append($0) }
        let tab = HybridTab(site: loopbackSite, path: "/")
        tab.load()
        try await wait("initial home signals") { tab.signals?.navbar?.title == "Home" }

        // 1. Direct full-document navigation to a Rails bracketed query URL (/orders?filter[status]=open).
        _ = try await js(tab, "document.querySelector('#rails-filter').click()")
        try await wait("rails bracketed navigation signals") {
            tab.signals?.navbar?.title == "Open Orders"
                && tab.toast?.message == "Filtered"
                && tab.canGoBack
        }

        let railsLocationHref = try await js(tab, "return location.href") as? String
        XCTAssertEqual(railsLocationHref, "\(loopback.url.absoluteString)/orders?filter[status]=open")
        XCTAssertEqual(tab.web.url?.absoluteString, "\(loopback.url.absoluteString)/orders?filter%5Bstatus%5D=open")
        XCTAssertEqual(tab.signals?.tabs, true)
        XCTAssertEqual(tab.signals?.form, true)
        XCTAssertEqual(tab.signals?.fab?.href, "/orders/new")
        let shareButton = try XCTUnwrap(tab.signals?.navbar?.buttons.first)
        XCTAssertEqual(tab.shared(shareButton).absoluteString, "\(loopback.url.absoluteString)/orders?filter%5Bstatus%5D=open")

        // 2. history.pushState to a WHATWG URL with | in path, |{}^` in query, %26 preserved, and |{}^ in fragment.
        let whatwgRelative = "/orders/a|b?pipe=1|2&braces={x}&caret=1^2&tick=`x`&keep=%26#sec|1{a}^b"
        let expectedEncoded = "\(loopback.url.absoluteString)/orders/a%7Cb?pipe=1%7C2&braces=%7Bx%7D&caret=1%5E2&tick=%60x%60&keep=%26#sec%7C1%7Ba%7D%5Eb"
        tab.dismissToast()
        let pushedHref = try await js(tab, #"""
            history.pushState({}, "", "/orders/a|b?pipe=1|2&braces={x}&caret=1^2&tick=`x`&keep=%26#sec|1{a}^b");
            document.querySelector('[data-native]').setAttribute(
                'data-native',
                JSON.stringify({
                    tabs: true,
                    form: false,
                    navbar: { title: "WHATWG Pushed", pullToRefresh: true, buttons: [{ title: "Export", click: "#export" }], segments: [] }
                })
            );
            const toastEl = document.createElement('div');
            toastEl.setAttribute('data-native', JSON.stringify({ toast: { message: "Pushed" } }));
            toastEl.hidden = true;
            document.body.appendChild(toastEl);
            window.instantRecordHybrid.gather();
            return location.href;
        """#) as? String
        XCTAssertEqual(pushedHref, "\(loopback.url.absoluteString)\(whatwgRelative)")
        try await wait("WHATWG pushState signals") {
            tab.signals?.navbar?.title == "WHATWG Pushed"
                && tab.toast?.message == "Pushed"
                && tab.signals?.form == false
        }
        XCTAssertEqual(tab.web.url?.absoluteString, expectedEncoded)
        XCTAssertEqual(tab.signals?.navbar?.buttons.map(\.title), ["Export"])

        // 2b. history.pushState with bracketed query + percent-encoded Unicode whitespace (%C2%A0, %E3%80%80, %E2%80%AF) and non-UTF-8 %FF.
        let unicodeSpaceRelative = "/orders?filter[status]=open&nbsp=a%C2%A0b&wide=c%E3%80%80d&narrow=e%E2%80%AFf&raw=%FF"
        let expectedUnicodeSpace = "\(loopback.url.absoluteString)/orders?filter%5Bstatus%5D=open&nbsp=a%C2%A0b&wide=c%E3%80%80d&narrow=e%E2%80%AFf&raw=%FF"
        let unicodeSpaceHref = try await js(tab, #"""
            history.pushState({}, "", "/orders?filter[status]=open&nbsp=a%C2%A0b&wide=c%E3%80%80d&narrow=e%E2%80%AFf&raw=%FF");
            document.querySelector('[data-native]').setAttribute(
                'data-native',
                JSON.stringify({
                    navbar: { title: "Unicode Space Filtered", pullToRefresh: true, buttons: [], segments: [] }
                })
            );
            window.instantRecordHybrid.gather();
            return location.href;
        """#) as? String
        XCTAssertEqual(unicodeSpaceHref, "\(loopback.url.absoluteString)\(unicodeSpaceRelative)")
        try await wait("unicode space and non-UTF-8 percent-encoded pushState signals") {
            tab.signals?.navbar?.title == "Unicode Space Filtered"
        }
        XCTAssertEqual(tab.web.url?.absoluteString, expectedUnicodeSpace)

        // 2c. history.pushState with raw backslashes in query/fragment and double '#' in fragment.
        let backslashRelative = #"/orders?q=C:\Users\docs#a\b#section#2"#
        let expectedBackslash = "\(loopback.url.absoluteString)/orders?q=C:%5CUsers%5Cdocs#a%5Cb%23section%232"
        let backslashHref = try await js(tab, #"""
            history.pushState({}, "", "/orders?q=C:\\Users\\docs#a\\b#section#2");
            document.querySelector('[data-native]').setAttribute(
                'data-native',
                JSON.stringify({
                    navbar: { title: "Backslash And Double Hash", pullToRefresh: true, buttons: [], segments: [] }
                })
            );
            window.instantRecordHybrid.gather();
            return location.href;
        """#) as? String
        XCTAssertEqual(backslashHref, "\(loopback.url.absoluteString)\(backslashRelative)")
        try await wait("backslash and double-hash pushState signals") {
            tab.signals?.navbar?.title == "Backslash And Double Hash"
        }
        XCTAssertEqual(tab.web.url?.absoluteString, expectedBackslash)

        // 2d. history.pushState with bare '%' in path, query, and fragment on http.
        let barePercentCases: [(relative: String, encoded: String, title: String)] = [
            ("/orders?q=50%off", "/orders?q=50%25off", "Bare Percent Query"),
            ("/orders?filter[status]=open&q=100%", "/orders?filter%5Bstatus%5D=open&q=100%25", "Bare Percent Trailing"),
            ("/orders?a=%%20", "/orders?a=%25%20", "Bare Percent Before Valid Escape"),
            ("/orders/100%", "/orders/100%25", "Bare Percent Path"),
            ("/orders#50%off", "/orders#50%25off", "Bare Percent Fragment"),
        ]
        for item in barePercentCases {
            let bareHref = try await tab.web.callAsyncJavaScript(
                #"""
                history.pushState({}, "", nextPath);
                document.querySelector('[data-native]').setAttribute(
                    'data-native',
                    JSON.stringify({
                        navbar: { title: nextTitle, pullToRefresh: true, buttons: [], segments: [] }
                    })
                );
                window.instantRecordHybrid.gather();
                return location.href;
                """#,
                arguments: ["nextPath": item.relative, "nextTitle": item.title],
                contentWorld: .page
            ) as? String
            XCTAssertEqual(bareHref, "\(loopback.url.absoluteString)\(item.relative)")
            try await wait("bare percent pushState signals for \(item.relative)") {
                tab.signals?.navbar?.title == item.title
            }
            XCTAssertEqual(tab.web.url?.absoluteString, "\(loopback.url.absoluteString)\(item.encoded)")
        }

        // 3. Stale, empty, relative, scheme-relative, edge-whitespace, foreign, and malformed signals.url values remain rejected.
        var observedTitles: [String] = []
        let sub = tab.$signals.compactMap { $0?.navbar?.title }.sink { observedTitles.append($0) }
        defer { sub.cancel() }

        _ = try await js(tab, #"""
            const postSignals = (url, title) => {
                const payload = {
                    url,
                    drawn: false,
                    tabs: false,
                    form: false,
                    navbar: { title, pullToRefresh: true, buttons: [], segments: [] },
                    fab: null,
                    badges: {},
                    toast: null
                };
                window.webkit.messageHandlers.instantRecordHybrid.postMessage({
                    type: "signals",
                    signals: JSON.stringify(payload)
                });
            };
            const invalidURLs = [
                "",
                ".",
                "/",
                location.pathname + location.search + location.hash,
                location.search + location.hash,
                location.hash,
                "//" + location.host + location.pathname + location.search + location.hash,
                " " + location.href,
                location.href + " ",
                location.origin + "/orders?filter[status]=open",
                location.origin + "/orders/a|b?pipe=1|2#other",
                "https://evil.test/orders?filter[status]=open",
                location.origin + "/orders/{id}",
                location.origin + "/orders\\1?q=C:\\Users\\docs",
                location.href + "%",
                location.href + "%2",
                location.href + "%ZZ",
                location.href + "\u0000",
                "mailto:a@b.c"
            ];
            invalidURLs.forEach((url, index) => postSignals(url, "Poisoned " + index));
            postSignals(location.href, "Sentinel");
        """#)
        try await wait("sentinel signals accepted") { tab.signals?.navbar?.title == "Sentinel" }
        XCTAssertFalse(
            observedTitles.contains(where: { $0.hasPrefix("Poisoned ") }),
            "invalid signals.url messages must be ignored before the sentinel, saw: \(observedTitles)"
        )
        XCTAssertEqual(observedTitles.last, "Sentinel")

        // 4. Local instant-record://app page with WHATWG URL still updates signals and reports drawn=true.
        let engine = LocalTestEngine()
        let harness = makeLocalHarness(engine: engine)
        defer { try? FileManager.default.removeItem(at: harness.folder) }
        try await waitForLocalRoutes(harness.site)

        let localTab = HybridTab(site: harness.site, path: "/orders")
        localTab.load()
        try await wait("local orders initial signals") { localTab.signals?.navbar?.title == "Orders" }
        let localPushedHref = try await js(localTab, #"""
            history.pushState({}, "", "/orders?filter[status]=open&pipe=1|2#sec|1{a}^b");
            window.__spinel = { marks: { firstResponse: 1, firstStatus: 200 } };
            document.querySelector('[data-native]').setAttribute(
                'data-native',
                JSON.stringify({
                    navbar: { title: "Local Filtered", pullToRefresh: true, buttons: [], segments: [] }
                })
            );
            window.instantRecordHybrid.gather();
            return location.href;
        """#) as? String
        XCTAssertEqual(localPushedHref, "instant-record://app/orders?filter[status]=open&pipe=1|2#sec|1{a}^b")
        try await wait("local WHATWG signals and drawn flag") {
            localTab.signals?.navbar?.title == "Local Filtered" && localTab.signals?.drawn == true
        }
        XCTAssertEqual(localTab.web.url?.absoluteString, "instant-record://app/orders?filter%5Bstatus%5D=open&pipe=1%7C2#sec%7C1%7Ba%7D%5Eb")

        // 4b. Local instant-record://app page with raw backslash in path/query/fragment and double '#' in fragment.
        let localBackslashHref = try await js(localTab, #"""
            history.pushState({}, "", "/orders/a\\b?q=C:\\Users\\docs#a\\b#section#2");
            document.querySelector('[data-native]').setAttribute(
                'data-native',
                JSON.stringify({
                    navbar: { title: "Local Backslash Path", pullToRefresh: true, buttons: [], segments: [] }
                })
            );
            window.instantRecordHybrid.gather();
            return location.href;
        """#) as? String
        XCTAssertEqual(localBackslashHref, #"instant-record://app/orders/a\b?q=C:\Users\docs#a\b#section#2"#)
        try await wait("local backslash path signals and drawn flag") {
            localTab.signals?.navbar?.title == "Local Backslash Path" && localTab.signals?.drawn == true
        }
        XCTAssertEqual(
            localTab.web.url?.absoluteString,
            "instant-record://app/orders/a%5Cb?q=C:%5CUsers%5Cdocs#a%5Cb%23section%232"
        )

        // 4c. Local instant-record://app page with bare '%' in path, query, and fragment.
        for item in barePercentCases {
            let localBareTitle = "Local \(item.title)"
            let localBareHref = try await localTab.web.callAsyncJavaScript(
                #"""
                history.pushState({}, "", nextPath);
                document.querySelector('[data-native]').setAttribute(
                    'data-native',
                    JSON.stringify({
                        navbar: { title: nextTitle, pullToRefresh: true, buttons: [], segments: [] }
                    })
                );
                window.instantRecordHybrid.gather();
                return location.href;
                """#,
                arguments: ["nextPath": item.relative, "nextTitle": localBareTitle],
                contentWorld: .page
            ) as? String
            XCTAssertEqual(localBareHref, "instant-record://app\(item.relative)")
            try await wait("local bare percent pushState signals for \(item.relative)") {
                localTab.signals?.navbar?.title == localBareTitle && localTab.signals?.drawn == true
            }
            XCTAssertEqual(localTab.web.url?.absoluteString, "instant-record://app\(item.encoded)")
        }
    }
}

private final class SendableFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(_ initial: Bool) {
        value = initial
    }

    var on: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Minimal concurrent loopback HTTP/1.1 test server on an ephemeral 127.0.0.1 port.
final class LoopbackHTTPServer: @unchecked Sendable {
    let port: UInt16
    var url: URL { URL(string: "http://127.0.0.1:\(port)")! }

    private let listening: Int32
    private let wakeRead: Int32
    private var wakeWrite: Int32
    private let lock = NSLock()
    private let acceptGroup = DispatchGroup()
    private let queue = DispatchQueue(label: "instant-record.test-loopback", attributes: .concurrent)
    private var paths: [String] = []
    private var hitsByPath: [String: Int] = [:]
    private var stopped = false
    private let raw: Bool
    private let handler: @Sendable (String, Int) -> String?

    var requestedPaths: [String] { lock.withLock { paths } }
    var requestCount: Int { lock.withLock { paths.count } }
    private var isStopped: Bool { lock.withLock { stopped } }

    init(raw: Bool = false, _ handler: @escaping @Sendable (String, Int) -> String?) throws {
        self.raw = raw
        self.handler = handler
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw URLError(.cannotConnectToHost) }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let boundPort = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { ptr -> Bool in
                bind(fd, ptr, length) == 0 && listen(fd, 64) == 0 && getsockname(fd, ptr, &length) == 0
            }
        } ? UInt16(bigEndian: address.sin_port) : 0
        guard boundPort != 0 else {
            close(fd)
            throw URLError(.cannotConnectToHost)
        }
        let listenFlags = fcntl(fd, F_GETFL, 0)
        if listenFlags >= 0 {
            _ = fcntl(fd, F_SETFL, listenFlags | O_NONBLOCK)
        }
        var wakePipe: [Int32] = [-1, -1]
        guard pipe(&wakePipe) == 0 else {
            close(fd)
            throw URLError(.cannotConnectToHost)
        }
        self.listening = fd
        self.wakeRead = wakePipe[0]
        self.wakeWrite = wakePipe[1]
        self.port = boundPort

        acceptGroup.enter()
        let listeningFD = self.listening
        let wakeReadFD = self.wakeRead
        let group = self.acceptGroup
        Thread.detachNewThread { [weak self] in
            defer {
                close(listeningFD)
                close(wakeReadFD)
                group.leave()
            }
            Self.acceptLoop(listening: listeningFD, wakeRead: wakeReadFD) { [weak self] in self }
        }
    }

    deinit {
        stop()
    }

    func stop() {
        let wakeFD: Int32 = lock.withLock {
            if stopped { return -1 }
            stopped = true
            let fd = wakeWrite
            wakeWrite = -1
            return fd
        }
        if wakeFD >= 0 {
            var byte: UInt8 = 1
            _ = write(wakeFD, &byte, 1)
            close(wakeFD)
        }
        acceptGroup.wait()
    }

    private static func acceptLoop(
        listening: Int32,
        wakeRead: Int32,
        server: @escaping @Sendable () -> LoopbackHTTPServer?
    ) {
        while server()?.isStopped == false {
            var fds = [
                pollfd(fd: listening, events: Int16(POLLIN), revents: 0),
                pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0),
            ]
            let ready = poll(&fds, nfds_t(fds.count), -1)
            if ready < 0 {
                if errno == EINTR { continue }
                return
            }
            if (fds[1].revents & Int16(POLLIN | POLLHUP | POLLERR | POLLNVAL)) != 0 {
                return
            }
            guard (fds[0].revents & Int16(POLLIN)) != 0 else {
                if (fds[0].revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 { return }
                continue
            }
            while true {
                let client = accept(listening, nil, nil)
                if client < 0 {
                    if errno == EINTR {
                        if server()?.isStopped == false { continue }
                        return
                    }
                    if errno == EAGAIN || errno == EWOULDBLOCK { break }
                    return
                }
                let clientFlags = fcntl(client, F_GETFL, 0)
                if clientFlags >= 0, (clientFlags & O_NONBLOCK) != 0 {
                    _ = fcntl(client, F_SETFL, clientFlags & ~O_NONBLOCK)
                }
                guard let current = server(), !current.isStopped else {
                    close(client)
                    return
                }
                current.enqueue(client)
            }
        }
    }

    private func enqueue(_ client: Int32) {
        queue.async { [weak self] in
            guard let self else {
                close(client)
                return
            }
            self.serve(client)
        }
    }

    private func serve(_ client: Int32) {
        defer {
            shutdown(client, SHUT_WR)
            close(client)
        }
        var off: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &off, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var buffer = [UInt8](repeating: 0, count: 4096)
        var received: Int
        repeat {
            received = recv(client, &buffer, buffer.count, 0)
        } while received < 0 && errno == EINTR
        guard received > 0 else { return }
        let request = String(decoding: buffer[..<received], as: UTF8.self)
        let firstLine = request.split(separator: "\r\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        let rawTarget = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let path = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget

        let hit: Int = lock.withLock {
            paths.append(path)
            let next = hitsByPath[path, default: 0] + 1
            hitsByPath[path] = next
            return next
        }

        guard let body = handler(path, hit) else { return }
        let response: String
        if raw {
            response = body
        } else {
            let bodyData = Data(body.utf8)
            response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n" + body
        }
        let payload = Array(response.utf8)
        payload.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let sent = send(client, base.advanced(by: offset), bytes.count - offset, 0)
                if sent > 0 {
                    offset += sent
                } else if sent < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }
}

@MainActor
private final class FinishNotifyingNavigationSpy: NSObject, WKNavigationDelegate {
    private unowned let target: HybridTab
    private let onFinish: @MainActor () -> Void

    init(forwardingTo target: HybridTab, onFinish: @escaping @MainActor () -> Void) {
        self.target = target
        self.onFinish = onFinish
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        target.webView(webView, decidePolicyFor: navigationAction, decisionHandler: decisionHandler)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        target.webView(webView, didStartProvisionalNavigation: navigation)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        target.webView(webView, didCommit: navigation)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        target.webView(webView, didFinish: navigation)
        onFinish()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        target.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
        onFinish()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        target.webView(webView, didFail: navigation, withError: error)
        onFinish()
    }
}

@MainActor
private final class CreateWebViewTestNavigationSpy: NSObject, WKNavigationDelegate {
    private let allowTargetlessOnly: Bool
    private(set) var targetlessActions: [WKNavigationAction] = []
    private(set) var mainFrameRequestedURLs: [URL] = []

    init(allowTargetlessOnly: Bool) {
        self.allowTargetlessOnly = allowTargetlessOnly
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.targetFrame == nil {
            targetlessActions.append(navigationAction)
            decisionHandler(.allow)
            return
        }
        if navigationAction.targetFrame?.isMainFrame == true, let url = navigationAction.request.url {
            mainFrameRequestedURLs.append(url)
        }
        decisionHandler(allowTargetlessOnly && navigationAction.targetFrame?.isMainFrame == true ? .cancel : .allow)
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

private final class LocalTestEngine: Engine, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [String] = []
    private var nilRoutesOnce = false
    private var routesGate: DispatchSemaphore?
    private var routesEntered: AppHost.OneShotWaiter<Void>?
    private var blocks: [String: (semaphore: DispatchSemaphore, entered: AppHost.OneShotWaiter<Void>?, firstBody: String?, subsequentBody: String?, hitCount: Int)] = [:]

    var requestedPaths: [String] { lock.withLock { requests } }

    func returnNilRoutesOnce() {
        lock.withLock { nilRoutesOnce = true }
    }

    func blockRoutes(on semaphore: DispatchSemaphore, entered: AppHost.OneShotWaiter<Void>? = nil) {
        lock.withLock {
            routesGate = semaphore
            routesEntered = entered
        }
    }

    func blockPath(_ path: String, on semaphore: DispatchSemaphore, entered: AppHost.OneShotWaiter<Void>? = nil, firstBody: String? = nil, subsequentBody: String? = nil) {
        lock.withLock { blocks[path] = (semaphore, entered, firstBody, subsequentBody, 0) }
    }

    func boot(database: String) -> Bool { true }
    func open(database: String) -> Bool { true }
    func notice() -> String { "" }
    func error() -> String { "" }
    func onExchange(_ answer: @escaping (String) -> String) {}

    func call(_ entry: String, _ input: String) -> String? {
        if entry == "routes" {
            let (returnNil, gate, entered): (Bool, DispatchSemaphore?, AppHost.OneShotWaiter<Void>?) = lock.withLock {
                if nilRoutesOnce {
                    nilRoutesOnce = false
                    return (true, nil, nil)
                }
                let pending = routesGate
                let waiter = routesEntered
                routesGate = nil
                routesEntered = nil
                return (false, pending, waiter)
            }
            if returnNil { return nil }
            entered?.resolve(())
            gate?.wait()
            return [
                "GET /orders",
                "GET /first",
                "GET /second",
                "POST /second",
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

        let blockAction: (semaphore: DispatchSemaphore?, entered: AppHost.OneShotWaiter<Void>?, bodyOverride: String?) = lock.withLock {
            requests.append(path)
            guard var entry = blocks[path] else { return (nil, nil, nil) }
            entry.hitCount += 1
            blocks[path] = entry
            if entry.hitCount == 1 {
                return (entry.semaphore, entry.entered, entry.firstBody)
            }
            return (nil, nil, entry.subsequentBody)
        }

        blockAction.entered?.resolve(())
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
