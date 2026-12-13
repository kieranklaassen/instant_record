import Foundation
import SwiftUI
import WebKit
import XCTest
@testable import InstantRecordNative

@MainActor
final class HybridViewTests: XCTestCase {
    private let server = URL(string: "http://localhost:3999")!

    private func makeDefaults() -> UserDefaults {
        let name = "hybrid-view-tests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    private func makeSite() -> HybridSite {
        HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
    }

    private func makeApp(
        engine: FakeEngine = FakeEngine(),
        root: Route = Route("mailbox"),
        views: Screens = Screens()
    ) -> AppHost {
        let app = AppHost(
            engine: engine,
            root: root,
            views: views,
            store: { _ in AppHost.Store(database: "d", endpoint: "e") },
            exchange: { _ in "0\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        app.start()
        app.settle()
        return app
    }

    private func makeHost(
        json: String,
        app: AppHost? = nil,
        screens: Set<String> = [],
        views: Screens = Screens(),
        server: URL? = nil
    ) -> HybridHost {
        let server = server ?? self.server
        let defaults = makeDefaults()
        _ = HybridConfigStore(server: server, defaults: defaults, exchange: { _ in "200\n" + json }).fetch()
        return HybridHost(
            site: HybridSite(server: server, data: .nonPersistent(), outside: { _ in }),
            app: app,
            screens: screens,
            views: views,
            defaults: defaults,
            exchange: { _ in "0\n" }
        )
    }

    private func render<V: View>(_ view: V, width: CGFloat = 390, height: CGFloat = 640) -> CGImage? {
        ImageRenderer(content: view.frame(width: width, height: height)).cgImage
    }

    private func wait(_ what: String, _ until: () async throws -> Bool) async throws {
        for _ in 0..<200 {
            if try await until() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Waited in vain: \(what)")
    }

    private func loadHTML(_ html: String, into tab: HybridTab, at url: String = "http://localhost:3999/orders") async throws {
        tab.web.loadSimulatedRequest(URLRequest(url: URL(string: url)!), responseHTML: html)
        try await wait("signals for \(url)") { tab.signals != nil }
    }

    private struct OpensProbe: View {
        @Environment(\.opens) private var opens
        let capture: @MainActor (Opens) -> Void

        var body: some View {
            Color.clear
                .frame(width: 20, height: 20)
                .onAppear { capture(opens) }
                .task { capture(opens) }
        }
    }

    // MARK: - Rendering across tab kinds & custom tint

    func testHybridViewRendersAcrossPageViewScreenTabsAndCustomTints() throws {
        var views = Screens()
        views.register("Profile") { _, _ in Text("Profile View") }

        let app = makeApp(views: views)
        let mixedJSON = #"""
        {
          "tint": {"light": "#2563EB", "dark": "#60A5FA"},
          "tabs": [
            {"title": "Web", "path": "/web", "icon": "globe"},
            {"title": "Profile", "path": "/profile", "icon": "person", "view": "Profile"},
            {"title": "Mail", "path": "/mail", "icon": "tray", "screen": "mailbox"}
          ]
        }
        """#
        let mixedHost = makeHost(json: mixedJSON, app: app, screens: ["thread"], views: views)
        XCTAssertEqual(mixedHost.shown.count, 3)
        XCTAssertNotNil(mixedHost.shown[0].page)
        XCTAssertEqual(mixedHost.shown[1].view?.name, "Profile")

        // Render with each tab kind selected.
        for shown in mixedHost.shown {
            mixedHost.selected = shown.id
            XCTAssertNotNil(render(HybridView(host: mixedHost)), "Failed to render selected tab \(shown.id)")
        }

        // Single-hex tint and default theme tint (no config.tint) both render cleanly.
        let singleTintHost = makeHost(json: ##"{"tint":"#0F766E","tabs":[{"title":"Home","path":"/","icon":"house"}]}"##)
        XCTAssertNotNil(render(HybridView(host: singleTintHost)))

        let defaultTintHost = makeHost(json: #"{"tabs":[{"title":"Home","path":"/","icon":"house"}]}"#)
        XCTAssertNil(defaultTintHost.config.tint)
        XCTAssertNotNil(render(HybridView(host: defaultTintHost, theme: .system)))

        #if os(macOS)
        let (window, hosting) = hostInWindow(HybridView(host: mixedHost), height: 640)
        defer { window.orderOut(nil) }
        XCTAssertGreaterThan(hosting.fittingSize.width, 0)
        XCTAssertGreaterThan(hosting.fittingSize.height, 0)
        #endif
    }

    #if os(macOS)
    @MainActor
    private func pump(_ hosting: NSView, app: AppHost? = nil, rounds: Int = 5) {
        for _ in 0..<rounds {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            app?.settle()
            hosting.layoutSubtreeIfNeeded()
        }
    }

    // MARK: - Tab-switch PageSignals sync

    func testTabSwitchSyncsLatestPageSignalsForBadgesAndTabBarVisibility() async throws {
        var views = Screens()
        views.register("Map") { _, _ in Text("Map") }

        let json = #"""
        {
          "tabs": [
            {"title": "Inbox", "path": "/inbox", "icon": "tray", "key": "inbox"},
            {"title": "Activity", "path": "/activity", "icon": "bell", "key": "activity"},
            {"title": "Lazy", "path": "/lazy", "icon": "clock"},
            {"title": "Map", "path": "/map", "icon": "map", "view": "Map"}
          ]
        }
        """#
        let host = makeHost(json: json, views: views)
        let inboxTab = try XCTUnwrap(host.shown[0].page)
        let activityTab = try XCTUnwrap(host.shown[1].page)
        let lazyTab = try XCTUnwrap(host.shown[2].page)

        var observedLatest: PageSignals?
        let (window, hosting) = hostInWindow(
            HybridView(host: host)
                .onPreferenceChange(HybridLatestSignalsKey.self) { observedLatest = $0 },
            height: 600
        )
        defer { window.orderOut(nil) }
        pump(hosting)

        // Load Tab A (selected) with tabs: true and inbox badge "3".
        try await loadHTML(
            #"<div data-native='{"tabs":true,"badges":{"inbox":"3","activity":"true"}}' hidden></div>"#,
            into: inboxTab,
            at: "http://localhost:3999/inbox"
        )
        pump(hosting)
        XCTAssertEqual(observedLatest, inboxTab.signals)
        XCTAssertEqual(observedLatest?.badge(for: host.shown[0].tab), "3")
        XCTAssertEqual(observedLatest?.badge(for: host.shown[1].tab), " ")
        XCTAssertTrue(tabBarShows(tabs: host.shown.count, screen: false, signals: observedLatest))

        // Load Tab B while unselected with tabs: false and inbox badge "9": latest must remain Tab A's signals.
        try await loadHTML(
            #"<div data-native='{"tabs":false,"badges":{"inbox":"9","activity":"0"}}' hidden></div>"#,
            into: activityTab,
            at: "http://localhost:3999/activity"
        )
        pump(hosting)
        XCTAssertEqual(observedLatest, inboxTab.signals, "unselected tab load must not overwrite latest")

        // Switch to already-loaded Tab B: latest immediately syncs to Tab B's signals.
        host.selected = host.shown[1].id
        pump(hosting)
        XCTAssertEqual(observedLatest, activityTab.signals)
        XCTAssertEqual(observedLatest?.badge(for: host.shown[0].tab), "9")
        XCTAssertNil(observedLatest?.badge(for: host.shown[1].tab))
        XCTAssertFalse(tabBarShows(tabs: host.shown.count, screen: false, signals: observedLatest))

        // Switch to unloaded Tab C (signals == nil): latest keeps Tab B's signals during load.
        XCTAssertNil(lazyTab.signals)
        host.selected = host.shown[2].id
        pump(hosting)
        XCTAssertEqual(observedLatest, activityTab.signals)

        // Switch to .view Tab D: latest keeps Tab B's signals.
        host.selected = host.shown[3].id
        pump(hosting)
        XCTAssertEqual(observedLatest, activityTab.signals)

        // Switch back to Tab A: latest immediately syncs back to Tab A's signals.
        host.selected = host.shown[0].id
        pump(hosting)
        XCTAssertEqual(observedLatest, inboxTab.signals)
        XCTAssertEqual(observedLatest?.badge(for: host.shown[0].tab), "3")
        XCTAssertTrue(tabBarShows(tabs: host.shown.count, screen: false, signals: observedLatest))
    }

    func testAccountSwitchClearsLatestSignalsWhilePreservingSameAccountTabSwitchAntiFlicker() async throws {
        let engine = FakeEngine()
        var views = Screens()
        views.register("Map") { _, _ in Text("Map") }

        let app = AppHost(
            engine: engine,
            root: Route("mailbox", ["account": "1"]),
            views: views,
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

        let json = #"""
        {
          "tabs": [
            {"title": "Inbox", "path": "/inbox", "icon": "tray", "key": "inbox"},
            {"title": "Lazy", "path": "/lazy", "icon": "clock"},
            {"title": "Map", "path": "/map", "icon": "map", "view": "Map"}
          ]
        }
        """#
        let refusedServer = URL(string: "http://127.0.0.1:9")!
        let host = makeHost(json: json, app: app, screens: ["thread"], views: views, server: refusedServer)
        let inboxTab = try XCTUnwrap(host.shown[0].page)
        let lazyTab = try XCTUnwrap(host.shown[1].page)
        let mapTab = try XCTUnwrap(host.shown[2].view)

        var observedLatest: PageSignals?
        let (window, hosting) = hostInWindow(
            HybridView(host: host)
                .onPreferenceChange(HybridLatestSignalsKey.self) { observedLatest = $0 },
            height: 600
        )
        defer { window.orderOut(nil) }
        // Let HybridHost's initial async local-route learn and inboxTab.load() settle before loading simulated HTML.
        try await wait("initial inbox load settled") { !inboxTab.web.isLoading && inboxTab.failure != nil }
        pump(hosting)

        // Account A loads Inbox with badge "3".
        try await loadHTML(
            #"<div data-native='{"tabs":true,"badges":{"inbox":"3"}}' hidden></div>"#,
            into: inboxTab,
            at: "http://127.0.0.1:9/inbox"
        )
        pump(hosting)
        XCTAssertEqual(observedLatest, inboxTab.signals)
        XCTAssertEqual(observedLatest?.badge(for: host.shown[0].tab), "3")

        // Same-account switch to unloaded Lazy tab preserves latest to prevent tab bar flicker.
        XCTAssertNil(lazyTab.signals)
        host.selected = host.shown[1].id
        pump(hosting)
        XCTAssertEqual(observedLatest, inboxTab.signals)
        XCTAssertEqual(observedLatest?.badge(for: host.shown[0].tab), "3")

        // Push state onto ViewTab before switching accounts.
        mapTab.path = [Route("thread", ["id": "1"])]
        mapTab.sheet = Route("thread", ["id": "2"])
        pump(hosting)

        // Switching to Account B clears latest (no Account A badges leaked) and resets ViewTab.
        host.selected = host.shown[0].id
        pump(hosting)
        app.replace(with: Route("mailbox", ["account": "2"]))
        try await wait("account B switched") { host.accountGeneration == 1 }
        pump(hosting)

        XCTAssertNil(inboxTab.signals)
        XCTAssertNil(observedLatest, "account switch must clear HybridView latest signals and tab badges")
        XCTAssertEqual(mapTab.path, [])
        XCTAssertNil(mapTab.sheet)

        // Account B loads Inbox with badge "1", and same-account tab switch anti-flicker still works.
        try await loadHTML(
            #"<div data-native='{"tabs":true,"badges":{"inbox":"1"}}' hidden></div>"#,
            into: inboxTab,
            at: "http://127.0.0.1:9/inbox"
        )
        pump(hosting)
        XCTAssertEqual(observedLatest, inboxTab.signals)
        XCTAssertEqual(observedLatest?.badge(for: host.shown[0].tab), "1")

        host.selected = host.shown[1].id
        pump(hosting)
        XCTAssertEqual(observedLatest, inboxTab.signals)
        XCTAssertEqual(observedLatest?.badge(for: host.shown[0].tab), "1")

        // Switching to Account C while on a .view tab also clears latest to nil.
        host.selected = host.shown[2].id
        pump(hosting)
        XCTAssertEqual(observedLatest, inboxTab.signals)

        app.replace(with: Route("mailbox", ["account": "3"]))
        try await wait("account C switched") { host.accountGeneration == 2 }
        pump(hosting)
        XCTAssertNil(observedLatest, "account switch while on a view tab must also clear latest signals")
    }

    // MARK: - ViewStack navigation, sheets, replace, visited, AppBanners

    func testViewStackWiresOpensPushReplaceSheetVisitedAndAppBanners() throws {
        let engine = FakeEngine()
        var capturedOpens: Opens?
        var renderedDetailID: String?
        var views = Screens()
        views.register("RootView") { _, _ in
            OpensProbe { capturedOpens = $0 }
        }
        views.register("DetailView") { props, _ in
            Text("Detail \(props["id"])")
                .onAppear { renderedDetailID = props["id"] }
        }

        let app = makeApp(engine: engine, views: views)
        let json = #"{"tabs":[{"title":"Root","path":"/root","icon":"star","view":"RootView"}]}"#
        let host = makeHost(json: json, app: app, screens: ["thread", "compose"], views: views)
        let viewTab = try XCTUnwrap(host.shown[0].view)

        let (window, hosting) = hostInWindow(HybridView(host: host), height: 600)
        defer { window.orderOut(nil) }
        pump(hosting, app: app)

        let opens = try XCTUnwrap(capturedOpens, "ViewStack must provide Opens to its root view")

        // Replace on an empty path is a no-op.
        try XCTUnwrap(opens.replace)(Route("thread", ["id": "0"]))
        pump(hosting, app: app)
        XCTAssertEqual(viewTab.path, [])

        // Push a Ruby screen via opens.push: tracks visited, notifies Ruby, and activates AppBanners branch.
        let thread1 = Route("thread", ["id": "1"])
        engine.calls = []
        try XCTUnwrap(opens.push)(thread1)
        pump(hosting, app: app)

        XCTAssertEqual(viewTab.path, [thread1])
        XCTAssertNotNil(app.screens[thread1])
        XCTAssertTrue(engine.calls.contains("action thread id=1 open"), "\(engine.calls)")

        // Trigger a status error so AppBanners renders over the pushed Ruby screen without crashing.
        engine.raises = ["action"]
        app.perform("fail", on: thread1)
        pump(hosting, app: app)
        XCTAssertNotNil(app.status.message)
        engine.raises = []
        app.dismissError()

        // Replace top route via opens.replace: swaps path top and updates visited screens.
        let thread2 = Route("thread", ["id": "2"])
        try XCTUnwrap(opens.replace)(thread2)
        pump(hosting, app: app)

        XCTAssertEqual(viewTab.path, [thread2])
        XCTAssertNil(app.screens[thread1])
        XCTAssertNotNil(app.screens[thread2])

        // Push a SwiftUI view route via opens.push and render destination.
        let detail = Route.view("DetailView", ["id": "77"])
        try XCTUnwrap(opens.push)(detail)
        pump(hosting, app: app)
        XCTAssertEqual(viewTab.path, [thread2, detail])
        XCTAssertNotNil(render(HybridView(host: host)))
        XCTAssertEqual(renderedDetailID, "77")

        // Present and dismiss a sheet via opens.sheet: tracks and clears sheet screen in app.visited.
        let compose = Route("compose")
        try XCTUnwrap(opens.sheet)(compose)
        pump(hosting, app: app)

        XCTAssertEqual(viewTab.sheet, compose)
        XCTAssertNotNil(app.screens[compose])

        viewTab.sheet = nil
        pump(hosting, app: app)
        XCTAssertNil(app.screens[compose])
        XCTAssertNotNil(app.screens[thread2], "dismissing sheet must keep pushed path screens visited")

        // Popping path clears remaining visited screens.
        viewTab.path = []
        pump(hosting, app: app)
        XCTAssertNil(app.screens[thread2])
    }

    // MARK: - HybridPage UI elements (navbar, segments, buttons, menus, titleMenu, fab, toast, failure/retry)

    func testHybridPageRendersNavbarSegmentsButtonsMenusTitleMenuFabToastAndFailureRetry() async throws {
        let json = #"{"tabs":[{"title":"Orders","path":"/orders","icon":"bag"}]}"#
        let host = makeHost(json: json)
        let tab = try XCTUnwrap(host.shown[0].page)

        let fullHTML = #"""
        <!doctype html>
        <html>
        <head><title>Orders</title></head>
        <body>
        <div data-native='{"tabs":true}' hidden></div>
        <div data-native='{
          "navbar": {
            "title": "Orders",
            "pullToRefresh": true,
            "buttons": [
              {"title": "Close", "icon": "xmark", "href": "/close", "leading": true},
              {"title": "Filter", "icon": "line.3.horizontal.decrease", "inTitle": true, "items": [
                {"title": "Open", "href": "/orders?state=open", "selected": true},
                {"title": "Delete All", "click": "#delete-all", "destructive": true},
                {"title": "Share List", "icon": "square.and.arrow.up", "share": true, "shareURL": "/orders"}
              ]},
              {"title": "Sort", "icon": "arrow.up.arrow.down", "selected": true, "click": "#sort"},
              {"title": "More", "icon": "ellipsis.circle", "items": [
                {"title": "Archive", "click": "#archive", "destructive": true},
                {"title": "Pinned", "href": "/pinned", "selected": true},
                {"title": "Copy", "share": true}
              ]},
              {"title": "Share", "icon": "square.and.arrow.up", "share": true, "shareURL": "/orders/1"}
            ],
            "segments": [
              {"title": "All", "href": "/orders", "selected": true},
              {"title": "Mine", "href": "/orders?mine=1"}
            ],
            "submit": {"title": "Publish", "click": "#save"}
          }
        }' hidden></div>
        <div data-native='{"fab":{"title":"New","icon":"plus","href":"/orders/new","color":"#2563EB"}}' hidden></div>
        <div data-native='{"toast":{"message":"Saved","icon":"checkmark.circle"}}' hidden></div>
        <button id="save" hidden></button>
        </body>
        </html>
        """#
        try await loadHTML(fullHTML, into: tab, at: "http://localhost:3999/orders")
        XCTAssertNotNil(tab.signals?.navbar)
        XCTAssertEqual(tab.signals?.navbar?.segments.count, 2)
        XCTAssertEqual(tab.signals?.fab?.color, "#2563EB")
        XCTAssertEqual(tab.toast?.message, "Saved")

        // Push a second history state so canGoBack becomes true and renders the back toolbar item.
        _ = try await tab.web.callAsyncJavaScript("history.pushState({}, '', '/orders/2')", contentWorld: .page)
        try await wait("canGoBack") { tab.canGoBack }

        let (window, hosting) = hostInWindow(HybridView(host: host), height: 640)
        defer { window.orderOut(nil) }
        pump(hosting)
        XCTAssertNotNil(render(HybridView(host: host)))

        // Exercise icon-only FAB (empty title, no custom color), empty submit title ("Save" fallback),
        // default toast icon (icon: nil), and sharing sheet presentation.
        let minimalHTML = #"""
        <!doctype html>
        <html>
        <body>
        <div data-native='{
          "tabs": false,
          "navbar": {
            "title": "Edit",
            "pullToRefresh": false,
            "buttons": [{"title": "Plain", "click": "#plain"}],
            "segments": [],
            "submit": {"title": "", "click": "#save"}
          },
          "fab": {"title": "", "icon": "plus", "href": "/new"}
        }' hidden></div>
        <div data-native='{"toast":{"message":"Done"}}' hidden></div>
        </body>
        </html>
        """#
        try await loadHTML(minimalHTML, into: tab, at: "http://localhost:3999/orders/edit")
        tab.sharing = URL(string: "http://localhost:3999/orders/edit")
        pump(hosting)
        XCTAssertNotNil(render(HybridView(host: host)))
        tab.sharing = nil
        tab.dismissToast()
        XCTAssertNil(tab.toast)

        // Simulate navigation failure: renders failure overlay and hides navbar/FAB until retry().
        tab.webView(tab.web, didFailProvisionalNavigation: nil, withError: URLError(.notConnectedToInternet))
        pump(hosting)
        XCTAssertNotNil(tab.failure)
        XCTAssertNotNil(render(HybridView(host: host)))

        tab.retry()
        XCTAssertNil(tab.failure, "retry() must immediately clear the failure overlay")
        tab.web.stopLoading()
        pump(hosting)
        XCTAssertNil(tab.failure)
    }

    // MARK: - PagePlace modes & multi-route / sheet forwarding

    func testPagePlaceEmbeddedPushedAndRootModesForwardMultiRoutePathAndSheetToOpens() throws {
        let site = makeSite()

        // Autoclosure initializer stays lazy until mounted (no eager WKWebView allocation per render).
        var evaluated = false
        let lazyPlace = PagePlace(page: {
            evaluated = true
            return HybridTab(site: site, path: "/lazy")
        }(), pushed: true)
        XCTAssertFalse(evaluated, "PagePlace init must not eagerly evaluate its StateObject wrappedValue")
        _ = lazyPlace

        // 1. Embedded mode (bar: .none) forwards multi-route push in exact order, clearing page.path before forwarding.
        let embeddedTab = HybridTab(site: site, path: "/embedded")
        var pushedRoutes: [Route] = []
        var pathWasEmptyDuringPush: [Bool] = []
        var sheetRoutes: [Route] = []
        let opens = Opens(
            push: { route in
                pathWasEmptyDuringPush.append(embeddedTab.path.isEmpty)
                pushedRoutes.append(route)
            },
            sheet: { sheetRoutes.append($0) }
        )

        let (embeddedWindow, embeddedHosting) = hostInWindow(
            PagePlace(page: embeddedTab, pushed: true)
                .environment(\.embedded, true)
                .environment(\.opens, opens),
            height: 400
        )
        defer { embeddedWindow.orderOut(nil) }
        pump(embeddedHosting)

        let first = Route("thread", ["id": "1"])
        let second = Route.view("Map", ["at": "2"])
        let third = Route.page("/orders/3")
        embeddedTab.path = [first, second, third]
        pump(embeddedHosting)

        XCTAssertEqual(pushedRoutes, [first, second, third], "PagePlace must forward every pushed route in order")
        XCTAssertEqual(pathWasEmptyDuringPush, [true, true, true], "PagePlace must clear page.path before forwarding")
        XCTAssertEqual(embeddedTab.path, [], "PagePlace must leave page.path empty after forwarding")

        let modal = Route("compose")
        embeddedTab.sheet = modal
        pump(embeddedHosting)

        XCTAssertEqual(sheetRoutes, [modal])
        XCTAssertNil(embeddedTab.sheet)

        // 2. Pushed mode (embedded: false, pushed: true -> bar: .always inside parent NavigationStack).
        let pushedTab = HybridTab(site: site, path: "/pushed")
        var pushedModeRoutes: [Route] = []
        let (pushedWindow, pushedHosting) = hostInWindow(
            NavigationStack {
                PagePlace(page: pushedTab, pushed: true)
            }
            .environment(\.opens, Opens(push: { pushedModeRoutes.append($0) })),
            height: 400
        )
        defer { pushedWindow.orderOut(nil) }
        pump(pushedHosting)

        pushedTab.path = [first, third]
        pump(pushedHosting)
        XCTAssertEqual(pushedModeRoutes, [first, third])
        XCTAssertEqual(pushedTab.path, [])

        // 3. Root mode (embedded: false, pushed: false -> wraps in its own NavigationStack with bar: .always).
        let rootTab = HybridTab(site: site, path: "/root")
        var rootModeSheets: [Route] = []
        let (rootWindow, rootHosting) = hostInWindow(
            PagePlace(page: rootTab, pushed: false)
                .environment(\.opens, Opens(sheet: { rootModeSheets.append($0) })),
            height: 400
        )
        defer { rootWindow.orderOut(nil) }
        pump(rootHosting)

        rootTab.sheet = second
        pump(rootHosting)
        XCTAssertEqual(rootModeSheets, [second])
        XCTAssertNil(rootTab.sheet)

        // Site + path initializer renders cleanly in all three modes.
        XCTAssertNotNil(render(PagePlace(site: site, path: "/a", pushed: true).environment(\.embedded, true)))
        XCTAssertNotNil(render(PagePlace(site: site, path: "/b", pushed: true)))
        XCTAssertNotNil(render(PagePlace(site: site, path: "/c", pushed: false)))
    }
    #endif
}
