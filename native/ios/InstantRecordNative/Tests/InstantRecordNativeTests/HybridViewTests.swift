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

        // Replace top route via opens.replace: swaps path top, updates visited screens, and fires open once.
        let thread2 = Route("thread", ["id": "2"])
        engine.calls = []
        try XCTUnwrap(opens.replace)(thread2)
        pump(hosting, app: app)

        XCTAssertEqual(viewTab.path, [thread2])
        XCTAssertNil(app.screens[thread1])
        XCTAssertNotNil(app.screens[thread2])
        XCTAssertEqual(engine.calls.filter { $0 == "action thread id=2 open" }.count, 1, "\(engine.calls)")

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

    // MARK: - In-place route and sheet replacement open lifecycle

    func testPageStackAndViewStackInPlacePathAndSheetReplacementFireOpenWithoutPopOrDismissMisfire() throws {
        let engine = FakeEngine()
        var viewOpens: Opens?
        var pageOpens: Opens?
        var views = Screens()
        views.register("RootView") { _, _ in
            OpensProbe { viewOpens = $0 }
        }
        views.register("PageChildProbe") { _, _ in
            OpensProbe { pageOpens = $0 }
        }

        let app = makeApp(engine: engine, views: views)
        let group = "hybrid-view-replace-widgets-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: group) }
        app.widgets = Widgets(group: group, scheme: "com.example.app", kinds: [:], opens: ["thread"])

        let json = #"""
        {
          "tabs": [
            {"title": "Orders", "path": "/orders", "icon": "bag"},
            {"title": "Root", "path": "/root", "icon": "star", "view": "RootView"}
          ],
          "routes": [
            {"path": "/inbox/:thread", "screen": "thread"},
            {"path": "/compose", "screen": "compose", "sheet": true},
            {"path": "/probe", "view": "PageChildProbe"}
          ]
        }
        """#
        let host = makeHost(json: json, app: app, screens: ["thread", "compose"], views: views)
        let pageTab = try XCTUnwrap(host.shown[0].page)
        let viewTab = try XCTUnwrap(host.shown[1].view)

        let (window, hosting) = hostInWindow(HybridView(host: host), height: 600)
        defer { window.orderOut(nil) }
        pump(hosting, app: app)

        // 1. PageStack: HybridTab.visit(..., replace: true) and Opens.replace fire open once on replacement,
        //    skip identical replacement, and stay silent on pop.
        let pThread1 = Route("thread", ["thread": "10"])
        let pThread2 = Route("thread", ["thread": "11"])
        let pThread3 = Route("thread", ["thread": "12"])

        engine.calls = []
        pageTab.visit("/inbox/10")
        pump(hosting, app: app)
        XCTAssertEqual(pageTab.path, [pThread1])
        XCTAssertNotNil(app.screens[pThread1])
        XCTAssertEqual(engine.calls.filter { $0 == "action thread thread=10 open" }.count, 1, "\(engine.calls)")

        engine.calls = []
        pageTab.visit("/inbox/11", replace: true)
        pump(hosting, app: app)
        XCTAssertEqual(pageTab.path, [pThread2])
        XCTAssertNil(app.screens[pThread1])
        XCTAssertNotNil(app.screens[pThread2])
        XCTAssertEqual(engine.calls.filter { $0 == "action thread thread=11 open" }.count, 1, "\(engine.calls)")

        // Identical replacement must not misfire open.
        engine.calls = []
        pageTab.visit("/inbox/11", replace: true)
        pump(hosting, app: app)
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [])

        // Push a SwiftUI probe on PageStack so we can exercise PageStack's Opens.replace directly.
        pageTab.visit("/probe")
        pump(hosting, app: app)
        let capturedPageOpens = try XCTUnwrap(pageOpens, "PageStack must provide Opens to pushed destinations")

        engine.calls = []
        try XCTUnwrap(capturedPageOpens.replace)(pThread3)
        pump(hosting, app: app)
        XCTAssertEqual(pageTab.path, [pThread2, pThread3])
        XCTAssertNotNil(app.screens[pThread3])
        XCTAssertEqual(engine.calls.filter { $0 == "action thread thread=12 open" }.count, 1, "\(engine.calls)")

        // Popping must NOT fire open on the revealed earlier route or the popped route.
        engine.calls = []
        pageTab.path = [pThread2]
        pump(hosting, app: app)
        XCTAssertNil(app.screens[pThread3])
        XCTAssertNotNil(app.screens[pThread2])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [], "pop must not fire open: \(engine.calls)")

        engine.calls = []
        pageTab.path = []
        pump(hosting, app: app)
        XCTAssertNil(app.screens[pThread2])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [], "popping to root must not fire open: \(engine.calls)")

        // 2. PageStack sheet presentation, in-place replacement, identical replacement, and dismissal.
        let pSheet1 = Route("compose", ["from": "a"])
        let pSheet2 = Route("compose", ["from": "b"])

        engine.calls = []
        pageTab.visit("/compose?from=a")
        pump(hosting, app: app)
        XCTAssertEqual(pageTab.sheet, pSheet1)
        XCTAssertNotNil(app.screens[pSheet1])
        XCTAssertEqual(engine.calls.filter { $0 == "action compose from=a open" }.count, 1, "\(engine.calls)")

        engine.calls = []
        pageTab.visit("/compose?from=b")
        pump(hosting, app: app)
        XCTAssertEqual(pageTab.sheet, pSheet2)
        XCTAssertNil(app.screens[pSheet1])
        XCTAssertNotNil(app.screens[pSheet2])
        XCTAssertEqual(engine.calls.filter { $0 == "action compose from=b open" }.count, 1, "\(engine.calls)")

        engine.calls = []
        pageTab.visit("/compose?from=b")
        pump(hosting, app: app)
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [], "identical sheet replacement must not re-fire open")

        engine.calls = []
        pageTab.sheet = nil
        pump(hosting, app: app)
        XCTAssertNil(app.screens[pSheet2])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [], "sheet dismissal must not fire open")

        // 3. Deep link push while PageStack is mounted must open exactly once (no double open from onChange).
        engine.calls = []
        XCTAssertTrue(host.open(URL(string: "com.example.app://open?to=thread&p.id=55")!))
        pump(hosting, app: app)
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action thread id=55 open") }, ["action thread id=55 open from=link"])
        pageTab.path = []
        pump(hosting, app: app)

        // 4. ViewStack: Opens.replace, identical replace, pop, and sheet in-place replacement + dismissal.
        host.selected = host.shown[1].id
        pump(hosting, app: app)
        let capturedViewOpens = try XCTUnwrap(viewOpens, "ViewStack must provide Opens to its root view")

        let vThread1 = Route("thread", ["id": "1"])
        let vThread2 = Route("thread", ["id": "2"])
        let vSheet1 = Route("compose", ["draft": "1"])
        let vSheet2 = Route("compose", ["draft": "2"])

        engine.calls = []
        try XCTUnwrap(capturedViewOpens.push)(vThread1)
        pump(hosting, app: app)
        XCTAssertEqual(engine.calls.filter { $0 == "action thread id=1 open" }.count, 1, "\(engine.calls)")

        engine.calls = []
        try XCTUnwrap(capturedViewOpens.replace)(vThread2)
        pump(hosting, app: app)
        XCTAssertEqual(viewTab.path, [vThread2])
        XCTAssertNil(app.screens[vThread1])
        XCTAssertNotNil(app.screens[vThread2])
        XCTAssertEqual(engine.calls.filter { $0 == "action thread id=2 open" }.count, 1, "\(engine.calls)")

        engine.calls = []
        try XCTUnwrap(capturedViewOpens.replace)(vThread2)
        pump(hosting, app: app)
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [], "identical path replacement must not re-fire open")

        engine.calls = []
        try XCTUnwrap(capturedViewOpens.sheet)(vSheet1)
        pump(hosting, app: app)
        XCTAssertEqual(engine.calls.filter { $0 == "action compose draft=1 open" }.count, 1, "\(engine.calls)")

        engine.calls = []
        try XCTUnwrap(capturedViewOpens.sheet)(vSheet2)
        pump(hosting, app: app)
        XCTAssertEqual(viewTab.sheet, vSheet2)
        XCTAssertNil(app.screens[vSheet1])
        XCTAssertNotNil(app.screens[vSheet2])
        XCTAssertEqual(engine.calls.filter { $0 == "action compose draft=2 open" }.count, 1, "\(engine.calls)")

        engine.calls = []
        try XCTUnwrap(capturedViewOpens.sheet)(vSheet2)
        pump(hosting, app: app)
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [], "identical sheet replacement must not re-fire open")

        engine.calls = []
        viewTab.sheet = nil
        pump(hosting, app: app)
        XCTAssertNil(app.screens[vSheet2])
        XCTAssertNotNil(app.screens[vThread2])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [], "sheet dismissal must not fire open")

        engine.calls = []
        viewTab.path = []
        pump(hosting, app: app)
        XCTAssertNil(app.screens[vThread2])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [], "pop must not fire open")
    }

    func testPagePlaceForwardsReplaceToOpensReplaceAndFallsBackToPushWhenReplaceUnavailable() throws {
        let site = makeSite()
        site.use([
            HybridConfig.Place(path: "/inbox/:thread", screen: "thread", view: nil, sheet: false),
            HybridConfig.Place(path: "/compose", screen: "compose", view: nil, sheet: true),
        ])

        // 1. With opens.replace available, visit(..., replace: true) on an empty PagePlace path
        //    forwards to opens.replace instead of opens.push, while replace: false still uses opens.push.
        let tabWithReplace = HybridTab(site: site, path: "/orders")
        var pushed: [Route] = []
        var replaced: [Route] = []
        var sheets: [Route] = []
        let opensWithReplace = Opens(
            push: { pushed.append($0) },
            sheet: { sheets.append($0) },
            replace: { replaced.append($0) }
        )
        let (window1, hosting1) = hostInWindow(
            PagePlace(page: tabWithReplace, pushed: true)
                .environment(\.opens, opensWithReplace),
            height: 400
        )
        defer { window1.orderOut(nil) }
        pump(hosting1)

        tabWithReplace.visit("/inbox/1", replace: true)
        pump(hosting1)
        XCTAssertEqual(replaced, [Route("thread", ["thread": "1"])])
        XCTAssertEqual(pushed, [])
        XCTAssertEqual(tabWithReplace.path, [])
        XCTAssertNil(tabWithReplace.pendingReplace)

        tabWithReplace.visit("/inbox/2", replace: false)
        pump(hosting1)
        XCTAssertEqual(pushed, [Route("thread", ["thread": "2"])])
        XCTAssertEqual(replaced, [Route("thread", ["thread": "1"])])

        tabWithReplace.visit("/compose", replace: true)
        pump(hosting1)
        XCTAssertEqual(sheets, [Route("compose")])
        XCTAssertNil(tabWithReplace.sheet)

        // 2. When opens.replace is nil (e.g. AppView or TabStack), visit(..., replace: true) falls back to opens.push.
        let tabWithoutReplace = HybridTab(site: site, path: "/orders")
        var fallbackPushed: [Route] = []
        let (window2, hosting2) = hostInWindow(
            PagePlace(page: tabWithoutReplace, pushed: true)
                .environment(\.opens, Opens(push: { fallbackPushed.append($0) })),
            height: 400
        )
        defer { window2.orderOut(nil) }
        pump(hosting2)

        tabWithoutReplace.visit("/inbox/3", replace: true)
        pump(hosting2)
        XCTAssertEqual(fallbackPushed, [Route("thread", ["thread": "3"])])
        XCTAssertEqual(tabWithoutReplace.path, [])
        XCTAssertNil(tabWithoutReplace.pendingReplace)

        // 3. End-to-end inside a ViewStack: PagePlace replacing itself on the parent stack fires open on the replacement screen.
        let engine = FakeEngine()
        let e2eSite = makeSite()
        let e2eTab = HybridTab(site: e2eSite, path: "/orders")
        var e2eViews = Screens()
        e2eViews.register("Root") { _, _ in Text("Root") }
        e2eViews.register("E2EPage") { _, _ in PagePlace(page: e2eTab, pushed: true) }
        let e2eApp = makeApp(engine: engine, views: e2eViews)
        let e2eDefaults = makeDefaults()
        _ = HybridConfigStore(
            server: server,
            defaults: e2eDefaults,
            exchange: { _ in
                "200\n" + #"{"tabs":[{"title":"Root","path":"/root","icon":"star","view":"Root"}],"routes":[{"path":"/inbox/:thread","screen":"thread"}]}"#
            }
        ).fetch()
        let e2eHost = HybridHost(
            site: e2eSite,
            app: e2eApp,
            screens: ["thread"],
            views: e2eViews,
            defaults: e2eDefaults,
            exchange: { _ in "0\n" }
        )
        let e2eViewTab = try XCTUnwrap(e2eHost.shown[0].view)
        let (window3, hosting3) = hostInWindow(HybridView(host: e2eHost), height: 500)
        defer { window3.orderOut(nil) }
        pump(hosting3, app: e2eApp)

        e2eViewTab.path = [.view("E2EPage")]
        pump(hosting3, app: e2eApp)

        engine.calls = []
        e2eTab.visit("/inbox/99", replace: true)
        pump(hosting3, app: e2eApp)

        let replacement = Route("thread", ["thread": "99"])
        XCTAssertEqual(e2eViewTab.path, [replacement])
        XCTAssertNotNil(e2eApp.screens[replacement])
        XCTAssertEqual(engine.calls.filter { $0 == "action thread thread=99 open" }.count, 1, "\(engine.calls)")
    }

    func testPagePlaceInViewStackRootWithEmptyPathFallsBackToPushOnReplaceAndFiresOpen() throws {
        let engine = FakeEngine()
        let rootSite = makeSite()
        let rootPageTab = HybridTab(site: rootSite, path: "/orders")
        var views = Screens()
        views.register("RootWithPage") { _, _ in
            PagePlace(page: rootPageTab, pushed: true)
                .environment(\.embedded, true)
        }
        let app = makeApp(engine: engine, views: views)
        let defaults = makeDefaults()
        _ = HybridConfigStore(
            server: server,
            defaults: defaults,
            exchange: { _ in
                "200\n" + #"{"tabs":[{"title":"Root","path":"/root","icon":"star","view":"RootWithPage"}],"routes":[{"path":"/inbox/:thread","screen":"thread"}]}"#
            }
        ).fetch()
        let host = HybridHost(
            site: rootSite,
            app: app,
            screens: ["thread"],
            views: views,
            defaults: defaults,
            exchange: { _ in "0\n" }
        )
        let viewTab = try XCTUnwrap(host.shown[0].view)
        let (window, hosting) = hostInWindow(HybridView(host: host), height: 500)
        defer { window.orderOut(nil) }
        pump(hosting, app: app)

        XCTAssertTrue(viewTab.path.isEmpty)
        XCTAssertTrue(rootPageTab.forwardsReplace)

        // When ViewStack's path is empty, canReplace() is false so PagePlace must fall back to opens.push
        // instead of dropping the replace visit.
        engine.calls = []
        rootPageTab.visit("/inbox/77", replace: true)
        pump(hosting, app: app)

        let pushed = Route("thread", ["thread": "77"])
        XCTAssertEqual(viewTab.path, [pushed])
        XCTAssertEqual(rootPageTab.path, [])
        XCTAssertNil(rootPageTab.pendingReplace)
        XCTAssertNotNil(app.screens[pushed])
        XCTAssertEqual(engine.calls.filter { $0 == "action thread thread=77 open" }.count, 1, "\(engine.calls)")

        // Once ViewStack's path is non-empty, canReplace() becomes true and a subsequent replace updates top in place.
        engine.calls = []
        rootPageTab.visit("/inbox/78", replace: true)
        pump(hosting, app: app)

        let replaced = Route("thread", ["thread": "78"])
        XCTAssertEqual(viewTab.path, [replaced])
        XCTAssertNil(app.screens[pushed])
        XCTAssertNotNil(app.screens[replaced])
        XCTAssertEqual(engine.calls.filter { $0 == "action thread thread=78 open" }.count, 1, "\(engine.calls)")
    }

    @MainActor
    func testHybridViewAndTabInPlaceReplacementsAnnounceAndCoalesceVoiceOver() async throws {
        let gate = ReplaceAnnouncementGate()
        defer { gate.reset() }
        gate.install()

        let engine = FakeEngine()
        var pageOpens: Opens?
        var pageOpensWaiter: CheckedContinuation<Opens, Never>?
        var viewOpens: Opens?
        var viewOpensWaiter: CheckedContinuation<Opens, Never>?
        var views = Screens()
        views.register("PageProbe") { _, _ in
            OpensProbe { opens in
                pageOpens = opens
                if let waiter = pageOpensWaiter {
                    pageOpensWaiter = nil
                    waiter.resume(returning: opens)
                }
            }
        }
        views.register("ViewRoot") { _, _ in
            OpensProbe { opens in
                viewOpens = opens
                if let waiter = viewOpensWaiter {
                    viewOpensWaiter = nil
                    waiter.resume(returning: opens)
                }
            }
        }

        let app = makeApp(engine: engine, views: views)
        let defaults = makeDefaults()
        _ = HybridConfigStore(
            server: server,
            defaults: defaults,
            exchange: { _ in
                "200\n" + #"{"tabs":[{"title":"Orders","path":"/orders","icon":"bag"},{"title":"Desk","path":"/desk","icon":"star","view":"ViewRoot"}],"routes":[{"path":"/inbox/:thread","screen":"thread"},{"path":"/probe","view":"PageProbe"}]}"#
            }
        ).fetch()
        let host = HybridHost(
            site: makeSite(),
            app: app,
            screens: ["thread"],
            views: views,
            defaults: defaults,
            exchange: { _ in "0\n" }
        )
        let pageTab = try XCTUnwrap(host.shown[0].page)
        let (window, hosting) = hostInWindow(HybridView(host: host), height: 500)
        defer { tearDownHostedWindow(window, hosting: hosting) }
        pump(hosting, app: app)

        // 1. HybridTab.visit(..., replace: true) on non-empty path announces and coalesces;
        //    identical replacement does not schedule an announcement.
        pageTab.visit("/inbox/10")
        pageTab.visit("/inbox/11", replace: true)
        await gate.waitUntilParked(count: 1)
        pageTab.visit("/inbox/12", replace: true)
        await gate.waitUntilParked(count: 2)
        XCTAssertEqual(gate.cancelledCount, 1, "second replace must cancel pending first announcement")
        XCTAssertEqual(gate.announcedCount, 0, "announcement must wait for delay")
        await gate.releaseAndAwaitAnnouncement(target: 1)
        await gate.drainMainActor()
        XCTAssertEqual(gate.announcedCount, 1, "rapid HybridTab.visit replace calls must coalesce into one announcement")

        let waitsAfterVisit = gate.waitCalls
        pageTab.visit("/inbox/12", replace: true)
        await gate.drainMainActor()
        XCTAssertEqual(gate.waitCalls, waitsAfterVisit, "identical HybridTab.visit replace must not schedule tellReplaced")
        XCTAssertEqual(gate.announcedCount, 1)

        // 2. PageStack Opens.replace announces and coalesces; empty-path and same-route no-ops stay silent.
        pageTab.visit("/probe")
        hosting.layoutSubtreeIfNeeded()
        let capturedPageOpens: Opens = if let existing = pageOpens {
            existing
        } else {
            await withCheckedContinuation { continuation in
                pageOpensWaiter = continuation
            }
        }
        let pageReplace = try XCTUnwrap(capturedPageOpens.replace)
        pageReplace(Route("thread", ["thread": "13"]))
        await gate.waitUntilParked(count: 3)
        pageReplace(Route("thread", ["thread": "14"]))
        await gate.waitUntilParked(count: 4)
        XCTAssertEqual(gate.cancelledCount, 2)
        await gate.releaseAndAwaitAnnouncement(target: 2)
        await gate.drainMainActor()
        XCTAssertEqual(gate.announcedCount, 2, "rapid PageStack Opens.replace calls must coalesce into one announcement")

        let waitsAfterPageReplace = gate.waitCalls
        pageReplace(Route("thread", ["thread": "14"]))
        pageTab.path = []
        pageReplace(Route("thread", ["thread": "15"]))
        await gate.drainMainActor()
        XCTAssertEqual(gate.waitCalls, waitsAfterPageReplace, "PageStack same-route and empty-path replace must not schedule tellReplaced")
        XCTAssertEqual(gate.announcedCount, 2)

        // 3. ViewStack Opens.replace announces and coalesces; empty-path and same-route no-ops stay silent.
        host.selected = host.shown[1].id
        hosting.layoutSubtreeIfNeeded()
        let capturedViewOpens: Opens = if let existing = viewOpens {
            existing
        } else {
            await withCheckedContinuation { continuation in
                viewOpensWaiter = continuation
            }
        }
        let viewReplace = try XCTUnwrap(capturedViewOpens.replace)

        let waitsBeforeEmptyView = gate.waitCalls
        viewReplace(Route("thread", ["id": "1"]))
        await gate.drainMainActor()
        XCTAssertEqual(gate.waitCalls, waitsBeforeEmptyView, "ViewStack empty-path replace must not schedule tellReplaced")

        try XCTUnwrap(capturedViewOpens.push)(Route("thread", ["id": "1"]))
        viewReplace(Route("thread", ["id": "2"]))
        await gate.waitUntilParked(count: 5)
        viewReplace(Route("thread", ["id": "3"]))
        await gate.waitUntilParked(count: 6)
        XCTAssertEqual(gate.cancelledCount, 3)
        await gate.releaseAndAwaitAnnouncement(target: 3)
        await gate.drainMainActor()
        XCTAssertEqual(gate.announcedCount, 3, "rapid ViewStack Opens.replace calls must coalesce into one announcement")

        let waitsAfterViewReplace = gate.waitCalls
        viewReplace(Route("thread", ["id": "3"]))
        await gate.drainMainActor()
        XCTAssertEqual(gate.waitCalls, waitsAfterViewReplace, "ViewStack same-route replace must not schedule tellReplaced")
        XCTAssertEqual(gate.announcedCount, 3)
    }

    @MainActor
    func testViewStackAndPageStackOpensDoNotRetainHostOrTabsAcrossTeardown() async throws {
        let gate = ReplaceAnnouncementGate()
        defer { gate.reset() }
        gate.install()

        weak var weakApp: AppHost?
        weak var weakViewTab: ViewTab?
        weak var weakPageTab: HybridTab?
        var retainedPageOpens: Opens?
        var retainedViewOpens: Opens?

        let blockEntered = DispatchSemaphore(value: 0)
        let releaseBlock = DispatchSemaphore(value: 0)
        defer { releaseBlock.signal() }

        do {
            var pageOpensWaiter: CheckedContinuation<Opens, Never>?
            var viewOpensWaiter: CheckedContinuation<Opens, Never>?
            var views = Screens()
            views.register("PageRetainProbe") { _, _ in
                OpensProbe { opens in
                    retainedPageOpens = opens
                    if let waiter = pageOpensWaiter {
                        pageOpensWaiter = nil
                        waiter.resume(returning: opens)
                    }
                }
            }
            views.register("ViewRetainProbe") { _, _ in
                OpensProbe { opens in
                    retainedViewOpens = opens
                    if let waiter = viewOpensWaiter {
                        viewOpensWaiter = nil
                        waiter.resume(returning: opens)
                    }
                }
            }

            let engine = FakeEngine()
            // Isolate ViewStack/PageStack Opens capture retention from LocalPages.
            engine.syncs = false
            let app = makeApp(engine: engine, views: views)
            weakApp = app
            let defaults = makeDefaults()
            _ = HybridConfigStore(
                server: server,
                defaults: defaults,
                exchange: { _ in
                    "200\n" + #"{"tabs":[{"title":"Orders","path":"/orders","icon":"bag"},{"title":"Desk","path":"/desk","icon":"star","view":"ViewRetainProbe"}],"routes":[{"path":"/inbox/:thread","screen":"thread"},{"path":"/probe","view":"PageRetainProbe"}]}"#
                }
            ).fetch()
            let host = HybridHost(
                site: makeSite(),
                app: app,
                screens: ["thread"],
                views: views,
                defaults: defaults,
                exchange: { _ in "0\n" }
            )
            let pageTab = try XCTUnwrap(host.shown[0].page)
            let viewTab = try XCTUnwrap(host.shown[1].view)
            weakPageTab = pageTab
            weakViewTab = viewTab

            let (window, hosting) = hostInWindow(HybridView(host: host), height: 500)
            await drainHost(app)
            pump(hosting, app: app)

            pageTab.visit("/probe")
            hosting.layoutSubtreeIfNeeded()
            let capturedPageOpens: Opens = if let existing = retainedPageOpens {
                existing
            } else {
                await withCheckedContinuation { continuation in
                    pageOpensWaiter = continuation
                }
            }
            retainedPageOpens = capturedPageOpens

            host.selected = host.shown[1].id
            hosting.layoutSubtreeIfNeeded()
            let capturedViewOpens: Opens = if let existing = retainedViewOpens {
                existing
            } else {
                await withCheckedContinuation { continuation in
                    viewOpensWaiter = continuation
                }
            }
            retainedViewOpens = capturedViewOpens

            // Tear down the hosted view and drain any onDisappear engine work before
            // blocking EngineThread for the pending ready() cycle check.
            tearDownHostedWindow(window, hosting: hosting)
            flushMainRunLoop()
            await drainHost(app)

            // Feed both ViewStack and PageStack replace closures into an in-flight AppHost.ready timer
            // to ensure neither closure forms a retain cycle with AppHost.coming.
            let pageReplace = try XCTUnwrap(capturedPageOpens.replace)
            let viewReplace = try XCTUnwrap(capturedViewOpens.replace)
            app.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)
            app.ready(Route("hybrid_retain_target"), patience: 10) {
                pageReplace(Route("thread", ["thread": "99"]))
                viewReplace(Route("thread", ["thread": "99"]))
            }
        }

        flushMainRunLoop()
        await gate.drainMainActor()

        XCTAssertNil(weakApp, "ViewStack and PageStack Opens closures must not retain AppHost")
        XCTAssertNil(weakViewTab, "ViewStack Opens closures must not retain ViewTab")
        XCTAssertNil(weakPageTab, "PageStack Opens closures must not retain HybridTab")

        let pageOpens = try XCTUnwrap(retainedPageOpens)
        let viewOpens = try XCTUnwrap(retainedViewOpens)
        XCTAssertEqual(pageOpens.canReplace?(), false, "PageStack canReplace must return false after HybridTab deallocation")
        XCTAssertEqual(viewOpens.canReplace?(), false, "ViewStack canReplace must return false after ViewTab deallocation")
        pageOpens.replace?(Route("thread", ["thread": "100"]))
        viewOpens.replace?(Route("thread", ["thread": "100"]))
        await gate.drainMainActor()
        XCTAssertEqual(gate.waitCalls, 0, "deallocated PageStack/ViewStack replace must be a silent no-op")
    }

    func testHybridViewTabSwitchCancelsInFlightReadyAcrossRubyAndViewTabsWhileReselectPreservesIt() async throws {
        let gate = ReplaceAnnouncementGate()
        defer { gate.reset() }
        gate.install()

        let engine = FakeEngine()
        var viewOpens: Opens?
        var views = Screens()
        views.register("RootView") { _, _ in OpensProbe { viewOpens = $0 } }

        let app = makeApp(engine: engine, views: views)
        let readyClock = ManualReadyClock()
        readyClock.install(on: app)

        let json = #"""
        {
          "tabs": [
            {"title": "Mail", "path": "/mail", "icon": "tray", "screen": "mailbox"},
            {"title": "Orders", "path": "/orders", "icon": "bag"},
            {"title": "Root", "path": "/root", "icon": "star", "view": "RootView"}
          ]
        }
        """#
        let host = makeHost(json: json, app: app, screens: ["thread"], views: views)
        let screenTabID = host.shown[0].id
        let pageTabID = host.shown[1].id
        let viewTabID = host.shown[2].id
        let viewTab = try XCTUnwrap(host.shown[2].view)

        let (window, hosting) = hostInWindow(HybridView(host: host), height: 600)
        defer { tearDownHostedWindow(window, hosting: hosting) }
        pump(hosting, app: app)

        // 1. In-flight ready() inside the SwiftUI ViewTab (with a pushed Ruby screen) is cancelled when switching to Mail tab.
        host.selected = viewTabID
        pump(hosting, app: app)
        let capturedViewOpens = try XCTUnwrap(viewOpens, "ViewStack must expose Opens")
        let viewThread1 = Route("thread", ["id": "10"])
        try XCTUnwrap(capturedViewOpens.push)(viewThread1)
        pump(hosting, app: app)
        XCTAssertEqual(viewTab.path, [viewThread1])

        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            engine.calls = []
            app.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let viewThread2 = Route("thread", ["id": "11"])
            let beforeTimers = readyClock.entries.count
            ItemNodeView.replace(viewThread2, opens: capturedViewOpens, host: app)
            XCTAssertEqual(readyClock.entries.count, beforeTimers + 1)
            let timer = readyClock.entries[beforeTimers]

            host.selected = screenTabID
            XCTAssertTrue(timer.cancelled, "switching tabs in HybridView must cancel coming timer")
            XCTAssertNil(app.coming.route)

            timer.fireUnconditionally()
            XCTAssertEqual(viewTab.path, [viewThread1], "cancelled patience timeout must not mutate background ViewTab stack")
            releaseBlock.signal()
            pump(hosting, app: app)
            await drainHost(app)
            await gate.drainMainActor()

            XCTAssertFalse(viewTab.path.contains(viewThread2), "cancelled replacement must not place into background ViewTab")
            XCTAssertNil(app.screens[viewThread2])
            XCTAssertEqual(gate.waitCalls, 0, "cancelled HybridView replacement must not post VoiceOver announcement")
            XCTAssertFalse(engine.calls.contains { $0.contains("thread id=11") }, "\(engine.calls)")
        }

        // 2. Re-selecting the active Mail tab preserves in-flight ready(), while switching to Orders cancels another.
        let mailThread1 = Route("thread", ["id": "20"])
        app.path = [mailThread1]
        pump(hosting, app: app)

        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            app.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let mailThread2 = Route("thread", ["id": "21"])
            let beforeTimers = readyClock.entries.count
            app.ready(mailThread2, patience: 0.4) {
                app.path[app.path.count - 1] = mailThread2
                Opens.tellReplaced()
            }
            host.selected = screenTabID
            XCTAssertFalse(readyClock.entries[beforeTimers].cancelled)

            releaseBlock.signal()
            await drainHost(app)
            XCTAssertEqual(app.path, [mailThread2])
            await gate.waitUntilParked(count: 1)
            await gate.releaseAndAwaitAnnouncement(target: 1)
            XCTAssertEqual(gate.announcedCount, 1)
        }

        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            app.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let mailThread3 = Route("thread", ["id": "22"])
            let beforeTimers = readyClock.entries.count
            let announcesBefore = gate.waitCalls
            app.ready(mailThread3, patience: 0.4) {
                app.path[app.path.count - 1] = mailThread3
                Opens.tellReplaced()
            }
            let timer = readyClock.entries[beforeTimers]
            host.selected = pageTabID
            XCTAssertTrue(timer.cancelled)

            timer.fireUnconditionally()
            releaseBlock.signal()
            pump(hosting, app: app)
            await drainHost(app)
            await gate.drainMainActor()

            XCTAssertEqual(app.path, [Route("thread", ["id": "21"])])
            XCTAssertNil(app.screens[mailThread3])
            XCTAssertEqual(gate.waitCalls, announcesBefore)
        }
    }
    #endif
}
