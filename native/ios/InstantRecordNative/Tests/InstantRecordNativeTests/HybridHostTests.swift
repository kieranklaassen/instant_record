import Combine
import CryptoKit
import Foundation
import SwiftUI
import XCTest
@testable import InstantRecordNative

@MainActor
final class HybridHostTests: XCTestCase {
    private let server = URL(string: "http://127.0.0.1:9")!

    private func makeDefaults() -> UserDefaults {
        let name = "hybrid-host-tests-\(UUID().uuidString)"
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

    private func settle(_ app: AppHost) async throws {
        app.settle()
        try await Task.sleep(nanoseconds: 20_000_000)
        app.settle()
    }

    private func makeWidgets(scheme: String = "com.example.app", opens: Set<String>) -> Widgets {
        let group = "hybrid-host-widgets-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: group) }
        return Widgets(group: group, scheme: scheme, kinds: [:], opens: opens)
    }

    // MARK: - Init

    func testInitUsesBareConfigWhenStoreIsEmptyAndCachedConfigWhenPresent() {
        let defaults = makeDefaults()
        var exchangeCalls = 0
        let bareHost = HybridHost(
            site: makeSite(),
            app: nil,
            screens: [],
            views: Screens(),
            defaults: defaults,
            exchange: { _ in
                exchangeCalls += 1
                return "0\n"
            }
        )
        XCTAssertEqual(bareHost.config, .bare)
        XCTAssertEqual(bareHost.shown.count, 1)
        XCTAssertNotNil(bareHost.shown[0].page)
        XCTAssertEqual(bareHost.selected, bareHost.shown[0].id)
        XCTAssertEqual(exchangeCalls, 0)

        let cachedJSON = #"{"start":"/orders","tabs":[{"title":"Home","path":"/"},{"title":"Orders","path":"/orders"}],"routes":[{"path":"/map","view":"Map"}]}"#
        let store = HybridConfigStore(server: server, defaults: defaults, exchange: { _ in "200\n" + cachedJSON })
        XCTAssertNotNil(store.fetch())

        var views = Screens()
        views.register("Map") { _, _ in EmptyView() }

        let cachedHost = HybridHost(
            site: makeSite(),
            app: nil,
            screens: [],
            views: views,
            defaults: defaults,
            exchange: { _ in
                exchangeCalls += 1
                return "0\n"
            }
        )
        XCTAssertEqual(cachedHost.config.entryPath, "/orders")
        XCTAssertEqual(cachedHost.shown.map(\.tab.path), ["/", "/orders"])
        XCTAssertEqual(cachedHost.selected, cachedHost.shown[1].id)
        XCTAssertEqual(cachedHost.site.routes.map(\.path), ["/map"])
        XCTAssertEqual(exchangeCalls, 0)
    }

    func testInitEmptiesScreensWhenAppIsNilAndUsesAppViewsWhenAppIsPresent() {
        let defaults = makeDefaults()
        let cachedJSON = #"{"tabs":[{"title":"A","path":"/a","view":"AppOnly"},{"title":"B","path":"/b","view":"FallbackOnly"}],"routes":[{"path":"/threads/:id","screen":"thread"},{"path":"/app-view","view":"AppOnly"}]}"#
        _ = HybridConfigStore(server: server, defaults: defaults, exchange: { _ in "200\n" + cachedJSON }).fetch()

        var fallbackViews = Screens()
        fallbackViews.register("FallbackOnly") { _, _ in EmptyView() }

        let noAppHost = HybridHost(
            site: makeSite(),
            app: nil,
            screens: ["thread"],
            views: fallbackViews,
            defaults: defaults,
            exchange: { _ in "0\n" }
        )
        XCTAssertTrue(noAppHost.site.routes.isEmpty, "screens must be cleared when app is nil")
        XCTAssertNotNil(noAppHost.shown[0].page)
        XCTAssertEqual(noAppHost.shown[1].view?.name, "FallbackOnly")

        var appViews = Screens()
        appViews.register("AppOnly") { _, _ in EmptyView() }
        let app = makeApp(views: appViews)

        let withAppHost = HybridHost(
            site: makeSite(),
            app: app,
            screens: ["thread"],
            views: fallbackViews,
            defaults: defaults,
            exchange: { _ in "0\n" }
        )
        XCTAssertEqual(withAppHost.site.routes.map(\.path), ["/threads/:id", "/app-view"])
        XCTAssertEqual(withAppHost.shown[0].view?.name, "AppOnly")
        XCTAssertNotNil(withAppHost.shown[1].page, "app.views takes precedence over passed views")
    }

    func testWidgetsFallsBackToAppWidgetsAndRespectsOverride() {
        let app = makeApp()
        let appWidgets = makeWidgets(scheme: "com.example.app", opens: ["thread"])
        let ownWidgets = makeWidgets(scheme: "com.example.own", opens: ["page:/orders"])
        app.widgets = appWidgets

        let host = HybridHost(
            site: makeSite(),
            app: app,
            screens: ["thread"],
            views: Screens(),
            defaults: makeDefaults(),
            exchange: { _ in "0\n" }
        )
        XCTAssertEqual(host.widgets?.scheme, appWidgets.scheme)
        XCTAssertEqual(host.widgets?.opens, appWidgets.opens)

        host.widgets = ownWidgets
        XCTAssertEqual(host.widgets?.scheme, ownWidgets.scheme)
        XCTAssertEqual(host.widgets?.opens, ownWidgets.opens)

        host.widgets = nil
        XCTAssertEqual(host.widgets?.scheme, appWidgets.scheme)
        XCTAssertEqual(host.widgets?.opens, appWidgets.opens)
    }

    func testLocalPagesWiringFollowsAppDrawsPages() {
        let compiledEngine = FakeEngine()
        compiledEngine.syncs = true
        let compiledApp = makeApp(engine: compiledEngine)
        let compiledSite = makeSite()
        let compiledHost = HybridHost(
            site: compiledSite,
            app: compiledApp,
            screens: [],
            views: Screens(),
            defaults: makeDefaults(),
            exchange: { _ in "0\n" }
        )
        XCTAssertTrue(compiledApp.site === compiledHost.site)
        XCTAssertNotNil(compiledSite.local, "app with drawsPages == true wires LocalPages")

        let remoteEngine = FakeEngine()
        remoteEngine.syncs = false
        let remoteApp = makeApp(engine: remoteEngine)
        let remoteSite = makeSite()
        let remoteHost = HybridHost(
            site: remoteSite,
            app: remoteApp,
            screens: [],
            views: Screens(),
            defaults: makeDefaults(),
            exchange: { _ in "0\n" }
        )
        XCTAssertTrue(remoteApp.site === remoteHost.site)
        XCTAssertNil(remoteSite.local, "app with drawsPages == false and no releases leaves local nil")
    }

    func testConvenienceInitWiresDefaultAndExplicitCapabilitiesWithoutOverwritingAppCapabilities() {
        let appWithoutCaps = makeApp()
        XCTAssertNil(appWithoutCaps.capabilities)
        let defaultHost = HybridHost(server: server, app: appWithoutCaps)
        XCTAssertNotNil(defaultHost.site.capabilities)
        XCTAssertTrue(appWithoutCaps.capabilities === defaultHost.site.capabilities)

        let existing = Capabilities(standard: false)
        let appWithCaps = makeApp()
        appWithCaps.capabilities = existing
        let explicit = Capabilities(standard: false)
        let customHost = HybridHost(server: server, app: appWithCaps, capabilities: explicit)
        XCTAssertTrue(customHost.site.capabilities === explicit)
        XCTAssertTrue(appWithCaps.capabilities === existing, "existing app.capabilities must not be overwritten")
    }

    // MARK: - show(_:) tab preservation, cleanup, entryPath, duplicates, eager loading

    func testShowPreservesPageAndViewTabsAcrossConfigRefresh() async {
        var views = Screens()
        views.register("Map") { _, _ in EmptyView() }
        views.register("Settings") { _, _ in EmptyView() }

        var answer = #"200\#n{"tabs":[{"title":"Home","path":"/home"},{"title":"Map","path":"/map","view":"Map"},{"title":"Settings","path":"/settings","view":"Settings"}]}"#
        let host = HybridHost(
            site: makeSite(),
            app: nil,
            screens: [],
            views: views,
            defaults: makeDefaults(),
            exchange: { _ in answer }
        )

        await host.refresh()
        let originalPage = host.shown[0].page
        let originalMap = host.shown[1].view
        let originalSettings = host.shown[2].view
        XCTAssertNotNil(originalPage)
        XCTAssertNotNil(originalMap)
        XCTAssertNotNil(originalSettings)

        originalPage?.path = [.view("Map")]
        originalMap?.path = [.page("/orders/1")]
        originalMap?.sheet = .view("Settings")

        // Reorder and rename titles while keeping the same tab identities.
        answer = #"200\#n{"tabs":[{"title":"Explore","path":"/map","view":"Map"},{"title":"Feed","path":"/home"},{"title":"Prefs","path":"/settings","view":"Settings"}]}"#
        await host.refresh()

        XCTAssertTrue(host.shown[0].view === originalMap)
        XCTAssertEqual(host.shown[0].view?.path, [.page("/orders/1")])
        XCTAssertEqual(host.shown[0].view?.sheet, .view("Settings"))
        XCTAssertTrue(host.shown[1].page === originalPage)
        XCTAssertEqual(host.shown[1].page?.path, [.view("Map")])
        XCTAssertTrue(host.shown[2].view === originalSettings)
    }

    func testShowCleansUpVisitedScreensForDroppedPageAndViewTabs() async throws {
        let engine = FakeEngine()
        var views = Screens()
        views.register("Map") { _, _ in EmptyView() }
        let app = makeApp(engine: engine, views: views)

        var answer = #"200\#n{"tabs":[{"title":"Home","path":"/home"},{"title":"Orders","path":"/orders"},{"title":"Map","path":"/map","view":"Map"}]}"#
        let host = HybridHost(
            site: makeSite(),
            app: app,
            screens: ["thread", "detail"],
            views: views,
            defaults: makeDefaults(),
            exchange: { _ in answer }
        )

        await host.refresh()
        let ordersPage = try XCTUnwrap(host.shown[1].page)
        let mapView = try XCTUnwrap(host.shown[2].view)

        let pageThread = Route("thread", ["id": "1"])
        let viewDetail = Route("detail", ["id": "2"])
        app.visited([pageThread], in: ObjectIdentifier(ordersPage))
        app.visited([viewDetail], in: ObjectIdentifier(mapView))
        try await settle(app)
        XCTAssertNotNil(app.screens[pageThread])
        XCTAssertNotNil(app.screens[viewDetail])

        // Drop both the Orders .page tab and the Map .view tab.
        answer = #"200\#n{"tabs":[{"title":"Home","path":"/home"}]}"#
        await host.refresh()
        try await settle(app)

        XCTAssertNil(app.screens[pageThread], "dropped .page tab must clear its visited screens")
        XCTAssertNil(app.screens[viewDetail], "dropped .view tab must clear its visited screens")

        engine.calls = []
        app.perform("tap", on: Route("mailbox"))
        try await settle(app)
        XCTAssertFalse(engine.calls.contains { $0.hasPrefix("render thread") || $0.hasPrefix("render detail") })
    }

    func testShowEntryPathSelectionAndFirstPageFallbackWhenLeadingTabIsView() async {
        var views = Screens()
        views.register("Map") { _, _ in EmptyView() }
        views.register("Profile") { _, _ in EmptyView() }

        var answer = #"200\#n{"start":"/map","tabs":[{"title":"Map","path":"/map","view":"Map"},{"title":"Home","path":"/home"}]}"#
        let host = HybridHost(
            site: makeSite(),
            app: nil,
            screens: [],
            views: views,
            defaults: makeDefaults(),
            exchange: { _ in answer }
        )

        await host.refresh()
        XCTAssertEqual(host.selected, host.shown[0].id)
        XCTAssertEqual(host.shown[0].view?.name, "Map")

        // When entryPath matches no tab, first .page tab takes entryPath even after a leading .view tab,
        // and removing the previously selected tab falls back to shown.first.
        answer = #"200\#n{"start":"/welcome","tabs":[{"title":"Profile","path":"/profile","view":"Profile"},{"title":"Home","path":"/home"},{"title":"Orders","path":"/orders"}]}"#
        await host.refresh()
        XCTAssertEqual(host.selected, host.shown[0].id)
        XCTAssertEqual(host.shown[0].id, "view Profile 1")
        XCTAssertEqual(host.shown[1].id, "page /welcome 1")
        XCTAssertEqual(host.shown[2].id, "page /orders 1")
    }

    func testShowDisambiguatesDuplicateTabIDsForPagesAndViews() async throws {
        var views = Screens()
        views.register("Map") { _, _ in EmptyView() }

        var answer = #"200\#n{"tabs":[{"title":"A1","path":"/a"},{"title":"A2","path":"/a"},{"title":"M1","path":"/m1","view":"Map"},{"title":"M2","path":"/m2","view":"Map"}]}"#
        let host = HybridHost(
            site: makeSite(),
            app: nil,
            screens: [],
            views: views,
            defaults: makeDefaults(),
            exchange: { _ in answer }
        )

        await host.refresh()
        XCTAssertEqual(host.shown.map(\.id), ["page /a 1", "page /a 2", "view Map 1", "view Map 2"])
        let page1 = try XCTUnwrap(host.shown[0].page)
        let page2 = try XCTUnwrap(host.shown[1].page)
        let view1 = try XCTUnwrap(host.shown[2].view)
        let view2 = try XCTUnwrap(host.shown[3].view)
        XCTAssertFalse(page1 === page2)
        XCTAssertFalse(view1 === view2)

        answer = #"200\#n{"tabs":[{"title":"A1b","path":"/a"},{"title":"A2b","path":"/a"},{"title":"M1b","path":"/m1","view":"Map"},{"title":"M2b","path":"/m2","view":"Map"}]}"#
        await host.refresh()
        XCTAssertTrue(host.shown[0].page === page1)
        XCTAssertTrue(host.shown[1].page === page2)
        XCTAssertTrue(host.shown[2].view === view1)
        XCTAssertTrue(host.shown[3].view === view2)
    }

    func testShowLoadsSelectedAndEagerPageTabsOnly() async throws {
        let json = #"200\#n{"start":"/selected","tabs":[{"title":"Lazy","path":"/lazy"},{"title":"Selected","path":"/selected"},{"title":"Eager","path":"/eager","eager":true}]}"#
        let host = HybridHost(
            site: makeSite(),
            app: nil,
            screens: [],
            views: Screens(),
            defaults: makeDefaults(),
            exchange: { _ in json }
        )

        await host.refresh()
        let lazyTab = try XCTUnwrap(host.shown[0].page)
        let selectedTab = try XCTUnwrap(host.shown[1].page)
        let eagerTab = try XCTUnwrap(host.shown[2].page)

        XCTAssertEqual(host.selected, host.shown[1].id)
        XCTAssertNil(lazyTab.web.url, "unselected non-eager tab must not load immediately")
        XCTAssertFalse(lazyTab.web.isLoading)
        XCTAssertTrue(selectedTab.web.isLoading || selectedTab.web.url != nil, "selected tab must start loading")
        XCTAssertTrue(eagerTab.web.isLoading || eagerTab.web.url != nil, "eager tab must start loading")
    }

    // MARK: - refresh()

    func testRefreshReentrancyGuardAndNoOpOnUnchangedOrFailedConfig() async throws {
        final class FetchGate: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            private var didEnter = false
            private var shouldBlock = true
            let release = DispatchSemaphore(value: 0)
            private var payload: String

            init(payload: String) {
                self.payload = payload
            }

            var calls: Int { lock.withLock { count } }
            var entered: Bool { lock.withLock { didEnter } }

            func set(payload: String, block: Bool) {
                lock.withLock {
                    self.payload = payload
                    self.shouldBlock = block
                }
            }

            func exchange(_: String) -> String {
                let (block, reply): (Bool, String) = lock.withLock {
                    count += 1
                    didEnter = true
                    return (shouldBlock, payload)
                }
                if block {
                    release.wait()
                }
                return reply
            }
        }

        let initialJSON = #"200\#n{"tabs":[{"title":"Home","path":"/home"},{"title":"Orders","path":"/orders"}]}"#
        let gate = FetchGate(payload: initialJSON)
        let host = HybridHost(
            site: makeSite(),
            app: nil,
            screens: [],
            views: Screens(),
            defaults: makeDefaults(),
            exchange: { gate.exchange($0) }
        )

        var released = false
        defer { if !released { gate.release.signal() } }

        let first = Task { await host.refresh() }
        for _ in 0..<200 where !gate.entered {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(gate.entered)

        // Concurrent refresh while reading == true must return immediately without invoking exchange.
        await host.refresh()
        XCTAssertEqual(gate.calls, 1)

        released = true
        gate.release.signal()
        await first.value
        XCTAssertEqual(host.shown.map(\.tab.path), ["/home", "/orders"])

        // Unchanged config is a no-op (no objectWillChange emission, same HybridTab instances).
        gate.set(payload: initialJSON, block: false)
        var changes = 0
        let cancellable = host.objectWillChange.sink { changes += 1 }
        defer { cancellable.cancel() }
        let tabsBefore = host.shown.compactMap(\.page)

        await host.refresh()
        XCTAssertEqual(gate.calls, 2)
        XCTAssertEqual(changes, 0)
        XCTAssertTrue(zip(tabsBefore, host.shown.compactMap(\.page)).allSatisfy { $0 === $1 })

        // Failed/malformed config leaves existing config and tabs intact.
        gate.set(payload: "500\n{\"error\":\"boom\"}", block: false)
        await host.refresh()
        XCTAssertEqual(gate.calls, 3)
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(host.shown.map(\.tab.path), ["/home", "/orders"])
    }

    // MARK: - open(_ url:)

    func testOpenSelectsMatchingViewTabPopsToRootAndDismissesSheetsAcrossAllTabKinds() async throws {
        let engine = FakeEngine()
        var views = Screens()
        views.register("Map") { _, _ in EmptyView() }
        views.register("Settings") { _, _ in EmptyView() }
        let app = makeApp(engine: engine, views: views)
        app.widgets = makeWidgets(opens: ["thread", "swift:Map", "swift:Settings", "page:/orders"])

        let json = #"200\#n{"tabs":[{"title":"Home","path":"/home"},{"title":"Mail","path":"/mail","screen":"mailbox"},{"title":"Map","path":"/map","view":"Map"}]}"#
        let host = HybridHost(
            site: makeSite(),
            app: app,
            screens: ["thread", "compose"],
            views: views,
            defaults: makeDefaults(),
            exchange: { _ in json }
        )
        await host.refresh()

        let pageTab = try XCTUnwrap(host.shown[0].page)
        let mapTab = try XCTUnwrap(host.shown[2].view)

        let pageSheet = Route("compose", ["from": "page"])
        let mapSheet = Route("compose", ["from": "map"])
        let mapPushed = Route("thread", ["id": "9"])
        app.sheet = Route("compose", ["from": "app"])
        pageTab.sheet = pageSheet
        mapTab.path = [mapPushed]
        mapTab.sheet = mapSheet
        app.visited([pageSheet], in: ObjectIdentifier(pageTab))
        app.visited([mapPushed, mapSheet], in: ObjectIdentifier(mapTab))
        try await settle(app)
        XCTAssertNotNil(app.screens[pageSheet])
        XCTAssertNotNil(app.screens[mapSheet])
        XCTAssertNotNil(app.screens[mapPushed])

        // Deep link to swift:Map matches the Map .view tab directly instead of pushing onto the .page tab.
        XCTAssertTrue(host.open(URL(string: "com.example.app://open?to=swift:Map")!))
        try await settle(app)

        XCTAssertEqual(host.selected, host.shown[2].id)
        XCTAssertEqual(mapTab.path, [])
        XCTAssertNil(app.sheet)
        XCTAssertNil(pageTab.sheet)
        XCTAssertNil(mapTab.sheet)
        XCTAssertEqual(pageTab.path, [])
        XCTAssertNil(app.screens[pageSheet], "dismissed .page sheet must update app.visited")
        XCTAssertNil(app.screens[mapSheet], "dismissed .view sheet must update app.visited")
        XCTAssertNil(app.screens[mapPushed], "popped .view path must update app.visited")

        // Deep link to swift:Map with params selects Map tab and pushes with params preserved (deduping repeat).
        XCTAssertTrue(host.open(URL(string: "com.example.app://open?to=swift:Map&p.id=42")!))
        XCTAssertEqual(host.selected, host.shown[2].id)
        XCTAssertEqual(mapTab.path, [.view("Map", ["id": "42"])])

        XCTAssertTrue(host.open(URL(string: "com.example.app://open?to=swift:Map&p.id=42")!))
        XCTAssertEqual(mapTab.path, [.view("Map", ["id": "42"])], "repeating same top route must not duplicate")
    }

    func testOpenFallsBackToSelectedOrFirstViewTabInViewOnlyApps() async throws {
        let engine = FakeEngine()
        var views = Screens()
        views.register("Map") { _, _ in EmptyView() }
        views.register("Settings") { _, _ in EmptyView() }
        views.register("Detail") { _, _ in EmptyView() }
        let app = makeApp(engine: engine, views: views)
        app.widgets = makeWidgets(opens: ["thread", "swift:Map", "swift:Detail", "page:/orders"])

        let json = #"200\#n{"tabs":[{"title":"Map","path":"/map","view":"Map"},{"title":"Settings","path":"/settings","view":"Settings"}]}"#
        let host = HybridHost(
            site: makeSite(),
            app: app,
            screens: ["thread"],
            views: views,
            defaults: makeDefaults(),
            exchange: { _ in json }
        )
        await host.refresh()

        let mapTab = try XCTUnwrap(host.shown[0].view)
        let settingsTab = try XCTUnwrap(host.shown[1].view)

        // Select second .view tab: fallback push should target the selected .view tab.
        host.selected = host.shown[1].id
        engine.calls = []
        XCTAssertTrue(host.open(URL(string: "com.example.app://open?to=thread&p.id=7")!))
        try await settle(app)

        XCTAssertEqual(host.selected, host.shown[1].id)
        XCTAssertEqual(settingsTab.path, [Route("thread", ["id": "7"])])
        XCTAssertEqual(mapTab.path, [])
        XCTAssertTrue(engine.calls.contains("action thread id=7 open from=link"), "\(engine.calls)")

        // Duplicate push to same top route is a no-op.
        XCTAssertTrue(host.open(URL(string: "com.example.app://open?to=thread&p.id=7")!))
        XCTAssertEqual(settingsTab.path, [Route("thread", ["id": "7"])])

        // Push a page and an unmatched view onto the selected .view tab.
        XCTAssertTrue(host.open(URL(string: "com.example.app://open?to=page:/orders/99")!))
        XCTAssertEqual(settingsTab.path, [Route("thread", ["id": "7"]), .page("/orders/99")])

        XCTAssertTrue(host.open(URL(string: "com.example.app://open?to=swift:Detail")!))
        XCTAssertEqual(settingsTab.path, [Route("thread", ["id": "7"]), .page("/orders/99"), .view("Detail")])

        // When no matching tab is selected (e.g. selected is empty), fall back to the first .view tab.
        host.selected = ""
        XCTAssertTrue(host.open(URL(string: "com.example.app://open?to=page:/orders/5")!))
        XCTAssertEqual(host.selected, host.shown[0].id)
        XCTAssertEqual(mapTab.path, [.page("/orders/5")])
    }

    func testOpenPrefersScreenTabForScreensPageTabForPagesAndScreenFallbackInScreenOnlyApps() async throws {
        let engine = FakeEngine()
        var views = Screens()
        views.register("Detail") { _, _ in EmptyView() }
        let app = makeApp(engine: engine, views: views)
        app.widgets = makeWidgets(opens: ["thread", "swift:Detail", "page:/orders"])

        // Screen-only app: non-screen routes fall back to the screen tab when no page or view tab exists.
        var answer = #"200\#n{"tabs":[{"title":"Mail","path":"/mail","screen":"mailbox"}]}"#
        let host = HybridHost(
            site: makeSite(),
            app: app,
            screens: ["thread"],
            views: views,
            defaults: makeDefaults(),
            exchange: { _ in answer }
        )
        await host.refresh()

        XCTAssertTrue(host.open(URL(string: "com.example.app://open?to=page:/orders/1")!))
        XCTAssertEqual(host.selected, host.shown[0].id)
        XCTAssertEqual(app.path, [.page("/orders/1")])

        // Two page tabs + one screen tab: prefers the selected page tab over the first page tab.
        answer = #"200\#n{"tabs":[{"title":"A","path":"/a"},{"title":"B","path":"/b"},{"title":"Mail","path":"/mail","screen":"mailbox"}]}"#
        await host.refresh()

        host.selected = host.shown[1].id
        XCTAssertTrue(host.open(URL(string: "com.example.app://open?to=swift:Detail")!))
        XCTAssertEqual(host.selected, host.shown[1].id)
        XCTAssertEqual(host.shown[1].page?.path, [.view("Detail")])
        XCTAssertEqual(host.shown[0].page?.path, [])

        // Ruby screen routes go to the .screen tab.
        XCTAssertTrue(host.open(URL(string: "com.example.app://open?to=thread&p.id=3")!))
        XCTAssertEqual(host.selected, host.shown[2].id)
        XCTAssertEqual(app.path, [Route("thread", ["id": "3"])])
    }

    func testOpenRejectsUnauthorizedUnknownOrMissingWidgetURLsWithoutSideEffects() async throws {
        var views = Screens()
        views.register("Map") { _, _ in EmptyView() }
        let app = makeApp(views: views)

        let json = #"200\#n{"tabs":[{"title":"Home","path":"/home"},{"title":"Map","path":"/map","view":"Map"}]}"#
        let host = HybridHost(
            site: makeSite(),
            app: app,
            screens: ["thread"],
            views: views,
            defaults: makeDefaults(),
            exchange: { _ in json }
        )
        await host.refresh()

        let pageTab = try XCTUnwrap(host.shown[0].page)
        let mapTab = try XCTUnwrap(host.shown[1].view)
        pageTab.sheet = .page("/orders/1")
        mapTab.sheet = .view("Map")
        mapTab.path = [.page("/orders/2")]
        let initialSelected = host.selected

        // Without widgets, open returns false and leaves state untouched.
        XCTAssertFalse(host.open(URL(string: "com.example.app://open?to=swift:Map")!))
        XCTAssertEqual(host.selected, initialSelected)
        XCTAssertEqual(pageTab.sheet, .page("/orders/1"))
        XCTAssertEqual(mapTab.sheet, .view("Map"))
        XCTAssertEqual(mapTab.path, [.page("/orders/2")])

        // Configure widgets allowing only thread, swift:Map, and page:/orders.
        host.widgets = makeWidgets(opens: ["thread", "undrawn", "swift:Map", "swift:Missing", "page:/orders"])

        let rejected = [
            "other.scheme://open?to=swift:Map",
            "com.example.app://wrong?to=swift:Map",
            "com.example.app://open?to=undrawn",
            "com.example.app://open?to=swift:Missing",
            "com.example.app://open?to=page:/admin",
            "com.example.app://open?to=page://evil.test/orders",
            "com.example.app://open",
        ]
        for raw in rejected {
            XCTAssertFalse(host.open(URL(string: raw)!), "expected rejection for \(raw)")
        }
        XCTAssertEqual(host.selected, initialSelected)
        XCTAssertEqual(pageTab.sheet, .page("/orders/1"))
        XCTAssertEqual(mapTab.sheet, .view("Map"))
        XCTAssertEqual(mapTab.path, [.page("/orders/2")])
    }

    // MARK: - Account switch reset

    func testAccountSwitchResetsViewAndPageTabsClearsGuestRoutesAndBumpsGeneration() async throws {
        let engine = FakeEngine()
        var views = Screens()
        views.register("Map") { _, _ in EmptyView() }
        let app = AppHost(
            engine: engine,
            root: Route("mailbox", ["account": "1"]),
            views: views,
            store: { route in
                let account = route.params["account"] ?? "1"
                return AppHost.Store(database: "db-\(account)", endpoint: "https://example.test/\(account)")
            },
            exchange: { _ in "0\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        app.start()
        try await settle(app)

        let json = #"200\#n{"tabs":[{"title":"Home","path":"/home"},{"title":"Map","path":"/map","view":"Map"},{"title":"Mail","path":"/mail","screen":"mailbox"}]}"#
        let host = HybridHost(
            site: makeSite(),
            app: app,
            screens: ["thread", "compose", "detail"],
            views: views,
            defaults: makeDefaults(),
            exchange: { _ in json }
        )
        await host.refresh()

        let pageTab = try XCTUnwrap(host.shown[0].page)
        let viewTab = try XCTUnwrap(host.shown[1].view)

        let pageThread = Route("thread", ["id": "1"])
        let pageSheet = Route("compose", ["from": "page"])
        let viewDetail = Route("detail", ["id": "2"])
        let viewSheet = Route("compose", ["from": "view"])

        pageTab.path = [pageThread]
        pageTab.sheet = pageSheet
        pageTab.sharing = URL(string: "http://127.0.0.1:9/home")
        viewTab.path = [viewDetail]
        viewTab.sheet = viewSheet

        app.visited([pageThread, pageSheet], in: ObjectIdentifier(pageTab))
        app.visited([viewDetail, viewSheet], in: ObjectIdentifier(viewTab))
        try await settle(app)

        XCTAssertNotNil(app.screens[pageThread])
        XCTAssertNotNil(app.screens[pageSheet])
        XCTAssertNotNil(app.screens[viewDetail])
        XCTAssertNotNil(app.screens[viewSheet])
        XCTAssertEqual(host.accountGeneration, 0)

        engine.calls = []
        app.replace(with: Route("mailbox", ["account": "2"]))
        try await settle(app)

        XCTAssertEqual(host.accountGeneration, 1)
        XCTAssertEqual(viewTab.path, [])
        XCTAssertNil(viewTab.sheet)
        XCTAssertEqual(pageTab.path, [])
        XCTAssertNil(pageTab.sheet)
        XCTAssertNil(pageTab.sharing)
        XCTAssertNil(app.screens[pageThread], "page tab guest path must clear on account switch")
        XCTAssertNil(app.screens[pageSheet], "page tab guest sheet must clear on account switch")
        XCTAssertNil(app.screens[viewDetail], "view tab guest path must clear on account switch")
        XCTAssertNil(app.screens[viewSheet], "view tab guest sheet must clear on account switch")

        // Verify Account A's guest routes are not re-rendered after switching to Account B.
        engine.calls = []
        app.perform("tap", on: Route("mailbox", ["account": "2"]))
        try await settle(app)
        XCTAssertFalse(engine.calls.contains { $0.hasPrefix("render thread") || $0.hasPrefix("render detail") || $0.hasPrefix("render compose") }, "\(engine.calls)")
    }

    func testAccountSwitchAlsoResetsTabsWhenAppDoesNotDrawPages() async throws {
        let engine = FakeEngine()
        engine.syncs = false
        var views = Screens()
        views.register("Map") { _, _ in EmptyView() }
        let app = AppHost(
            engine: engine,
            root: Route("mailbox", ["account": "1"]),
            views: views,
            store: { route in
                let account = route.params["account"] ?? "1"
                return AppHost.Store(database: "db-\(account)", endpoint: "https://example.test/\(account)")
            },
            exchange: { _ in "0\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        app.start()
        try await settle(app)

        let json = #"200\#n{"tabs":[{"title":"Home","path":"/home"},{"title":"Map","path":"/map","view":"Map"}]}"#
        let host = HybridHost(
            site: makeSite(),
            app: app,
            screens: ["thread", "detail"],
            views: views,
            defaults: makeDefaults(),
            exchange: { _ in json }
        )
        await host.refresh()
        XCTAssertNil(host.site.local)

        let pageTab = try XCTUnwrap(host.shown[0].page)
        let viewTab = try XCTUnwrap(host.shown[1].view)
        let auxiliaryPageTab = HybridTab(site: host.site, path: "/detail")
        let pageThread = Route("thread", ["id": "10"])
        let viewDetail = Route("detail", ["id": "20"])
        let auxiliaryThread = Route("thread", ["id": "40"])
        pageTab.path = [pageThread]
        viewTab.path = [viewDetail]
        viewTab.sheet = Route("thread", ["id": "30"])
        auxiliaryPageTab.path = [auxiliaryThread]
        app.visited([pageThread], in: ObjectIdentifier(pageTab))
        app.visited([viewDetail, Route("thread", ["id": "30"])], in: ObjectIdentifier(viewTab))
        app.visited([auxiliaryThread], in: ObjectIdentifier(auxiliaryPageTab))
        try await settle(app)

        XCTAssertNil(host.site.app)
        XCTAssertNotNil(app.screens[auxiliaryThread])

        app.replace(with: Route("mailbox", ["account": "2"]))
        try await settle(app)

        XCTAssertEqual(host.accountGeneration, 1)
        XCTAssertEqual(pageTab.path, [])
        XCTAssertEqual(viewTab.path, [])
        XCTAssertNil(viewTab.sheet)
        XCTAssertEqual(auxiliaryPageTab.path, [])
        XCTAssertNil(app.screens[pageThread])
        XCTAssertNil(app.screens[viewDetail])
        XCTAssertNil(app.screens[Route("thread", ["id": "30"])])
        XCTAssertNil(app.screens[auxiliaryThread], "auxiliary PagePlace tab guest routes must clear on account switch even when drawsPages == false")
    }

    func testReattachingSiteDetachesPreviousNonDrawingAppSwitchHook() async throws {
        let oldEngine = FakeEngine()
        oldEngine.syncs = false
        let oldApp = AppHost(
            engine: oldEngine,
            root: Route("mailbox", ["account": "1"]),
            store: { route in
                let account = route.params["account"] ?? "1"
                return AppHost.Store(database: "old-\(account)", endpoint: "https://example.test/old/\(account)")
            },
            exchange: { _ in "0\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        oldApp.start()
        try await settle(oldApp)

        let host = HybridHost(
            site: makeSite(),
            app: oldApp,
            screens: [],
            views: Screens(),
            defaults: makeDefaults(),
            exchange: { _ in "0\n" }
        )
        XCTAssertNil(host.site.local)
        XCTAssertNotNil(oldApp.switched)

        let newEngine = FakeEngine()
        newEngine.syncs = true
        let newApp = AppHost(
            engine: newEngine,
            root: Route("mailbox", ["account": "1"]),
            store: { route in
                let account = route.params["account"] ?? "1"
                return AppHost.Store(database: "new-\(account)", endpoint: "https://example.test/new/\(account)")
            },
            exchange: { _ in "0\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        newApp.start()
        try await settle(newApp)

        host.site.draw(with: newApp, pages: LocalPages(app: newApp, server: server))
        XCTAssertNil(oldApp.switched, "old non-drawing AppHost.switched must be detached on reattachment")
        XCTAssertNotNil(newApp.switched)

        oldApp.replace(with: Route("mailbox", ["account": "2"]))
        try await settle(oldApp)
        XCTAssertEqual(host.accountGeneration, 0, "detached old AppHost must not trigger site.accountChanged()")

        newApp.replace(with: Route("mailbox", ["account": "2"]))
        try await settle(newApp)
        XCTAssertEqual(host.accountGeneration, 1)
    }

    // MARK: - Async config refresh & release update account-switch fencing

    func testRefreshDiscardsStaleAccountConfigAndRefetchesOnlyWhenRequestedAfterSwitch() async throws {
        final class SequencedFetchGate: @unchecked Sendable {
            private let lock = NSLock()
            private var replies: [String]
            private var blockIndex: Int?
            private var count = 0
            private var entered = false
            let release = DispatchSemaphore(value: 0)

            init(replies: [String], blockIndex: Int?) {
                self.replies = replies
                self.blockIndex = blockIndex
            }

            var calls: Int { lock.withLock { count } }
            var didEnterBlocked: Bool { lock.withLock { entered } }

            func reset(replies: [String], blockIndex: Int?) {
                lock.withLock {
                    self.replies = replies
                    self.blockIndex = blockIndex
                    self.count = 0
                    self.entered = false
                }
            }

            func exchange(_: String) -> String {
                let (shouldBlock, reply): (Bool, String) = lock.withLock {
                    let index = count
                    count += 1
                    let block = blockIndex == index
                    if block { entered = true }
                    let text = index < replies.count ? replies[index] : (replies.last ?? "0\n")
                    return (block, text)
                }
                if shouldBlock {
                    release.wait()
                }
                return reply
            }
        }

        let engine = FakeEngine()
        let app = AppHost(
            engine: engine,
            root: Route("mailbox", ["account": "1"]),
            store: { route in
                let account = route.params["account"] ?? "1"
                return AppHost.Store(database: "db-\(account)", endpoint: "https://example.test/\(account)")
            },
            exchange: { _ in "0\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        app.start()
        try await settle(app)

        let accountA = #"200\#n{"tabs":[{"title":"AccountA","path":"/account-a"}]}"#
        let accountB = #"200\#n{"tabs":[{"title":"AccountB","path":"/account-b"}]}"#
        let gate = SequencedFetchGate(replies: [accountA], blockIndex: 0)

        let site = makeSite()
        let defaults = makeDefaults()
        let configStore = HybridConfigStore(server: site.server, defaults: defaults, exchange: { _ in "0\n" })
        let host = HybridHost(
            site: site,
            app: app,
            screens: [],
            views: Screens(),
            defaults: defaults,
            exchange: { gate.exchange($0) }
        )

        // 1. Account switch mid-refresh with no subsequent refresh discards Account A's config cleanly.
        var released = false
        defer { if !released { gate.release.signal() } }

        let staleRefresh = Task { await host.refresh() }
        for _ in 0..<200 where !gate.didEnterBlocked {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(gate.didEnterBlocked)

        app.replace(with: Route("mailbox", ["account": "2"]))
        try await settle(app)
        XCTAssertEqual(host.accountGeneration, 1)

        released = true
        gate.release.signal()
        await staleRefresh.value

        XCTAssertEqual(host.config, .bare, "stale Account A config must not overwrite host.config after account switch")
        XCTAssertEqual(host.shown.map(\.tab.path), ["/"])
        XCTAssertNil(configStore.kept(), "superseded refresh must not persist stale Account A config to UserDefaults")
        XCTAssertEqual(gate.calls, 1, "superseded refresh without a new request must bail without unsolicited re-fetch")

        // 2. Account switch mid-refresh followed by a refresh() for the new account discards stale config and fetches the new account's config.
        gate.reset(replies: [accountA, accountB], blockIndex: 0)
        var releasedSecond = false
        defer { if !releasedSecond { gate.release.signal() } }

        let supersededRefresh = Task { await host.refresh() }
        for _ in 0..<200 where !gate.didEnterBlocked {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(gate.didEnterBlocked)

        app.replace(with: Route("mailbox", ["account": "3"]))
        try await settle(app)
        XCTAssertEqual(host.accountGeneration, 2)

        // Concurrent refresh for Account 3 returns immediately without blocking and coalesces onto the active refresh loop.
        await host.refresh()
        XCTAssertEqual(gate.calls, 1)

        releasedSecond = true
        gate.release.signal()
        await supersededRefresh.value

        XCTAssertEqual(gate.calls, 2)
        XCTAssertEqual(host.shown.map(\.tab.path), ["/account-b"], "new account's requested refresh must apply after discarding stale fetch")
        XCTAssertEqual(configStore.kept()?.tabs.map(\.path), ["/account-b"], "current account's refresh must persist to UserDefaults")
    }

    func testUpdateReleasesDoesNotPublishStaleResultAcrossAccountSwitch() async throws {
        final class GatedReleaseStore: @unchecked Sendable {
            private let lock = NSLock()
            private let key = Curve25519.Signing.PrivateKey()
            private var served: [String: Data] = [:]
            private var releaseFetches = 0
            private var blockCallIndex: Int? = 0
            private var entered = false
            let release = DispatchSemaphore(value: 0)

            var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }
            var didEnterBlocked: Bool { lock.withLock { entered } }

            func publish(_ number: Int, html: String) throws {
                let data = Data(html.utf8)
                let digest = Releases.sum(data)
                let list = try JSONEncoder().encode(Releases.List(number: number, requires: 1, routes: ["GET /todo"], files: ["index.html": digest]))
                let envelope = try JSONEncoder().encode([
                    "list": String(decoding: list, as: UTF8.self),
                    "signature": key.signature(for: list).base64EncodedString(),
                ])
                lock.withLock {
                    served["files/\(digest)"] = data
                    served["release.json"] = envelope
                }
            }

            func block(callIndex: Int?) {
                lock.withLock {
                    blockCallIndex = callIndex
                    entered = false
                }
            }

            func fetch(_ url: URL) async throws -> Data {
                let path = url.path.replacingOccurrences(of: "/r/", with: "")
                let block: Bool = lock.withLock {
                    guard path == "release.json" else { return false }
                    let current = releaseFetches
                    releaseFetches += 1
                    if blockCallIndex == current {
                        entered = true
                        return true
                    }
                    return false
                }
                if block {
                    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        DispatchQueue.global().async { [release] in
                            release.wait()
                            continuation.resume()
                        }
                    }
                }
                guard let data = lock.withLock({ served[path] }) else { throw Releases.Trouble.unreachable }
                return data
            }
        }

        let releaseStore = GatedReleaseStore()
        try releaseStore.publish(2, html: "<body><p>two</p><script>window.__spinel = { role: 'leader', marks: { firstResponse: 1 }, call: async () => ({ pending: 0 }) }</script></body>")

        let folder = FileManager.default.temporaryDirectory.appending(path: "hybrid-host-releases-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let releases = try XCTUnwrap(Releases(
            source: URL(string: "https://app.test/r")!,
            key: releaseStore.publicKey,
            built: 0,
            folder: folder,
            fetch: { try await releaseStore.fetch($0) }
        ))

        let engine = FakeEngine()
        let app = AppHost(
            engine: engine,
            root: Route("mailbox", ["account": "1"]),
            store: { route in
                let account = route.params["account"] ?? "1"
                return AppHost.Store(database: "db-\(account)", endpoint: "https://example.test/\(account)")
            },
            exchange: { _ in "0\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        app.start()
        try await settle(app)

        let host = HybridHost(
            site: makeSite(),
            releases: releases,
            app: app,
            screens: [],
            views: Screens(),
            defaults: makeDefaults(),
            exchange: { _ in "0\n" }
        )

        var updates: [Result<Int, Error>] = []
        let cancellable = host.$update.compactMap { $0 }.sink { updates.append($0) }
        defer { cancellable.cancel() }

        var releasedFirst = false
        var releasedSecond = false
        defer {
            if !releasedFirst { releaseStore.release.signal() }
            if !releasedSecond { releaseStore.release.signal() }
        }

        host.front()
        for _ in 0..<200 where !releaseStore.didEnterBlocked {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(releaseStore.didEnterBlocked)

        app.replace(with: Route("mailbox", ["account": "2"]))
        try await settle(app)
        XCTAssertEqual(host.accountGeneration, 1)

        // Block call #2 so entering it deterministically proves call #1's updateReleases() finished.
        releaseStore.block(callIndex: 1)
        releasedFirst = true
        releaseStore.release.signal()

        for _ in 0..<200 where !releaseStore.didEnterBlocked {
            host.front()
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(releaseStore.didEnterBlocked, "second front() should start once first updateReleases() exits")

        XCTAssertTrue(updates.isEmpty, "account switch mid-updateReleases() must not publish a stale update result: \(updates)")
        XCTAssertNil(host.update, "account switch mid-updateReleases() must leave host.update nil")
        XCTAssertNil(host.site.local?.release)
        let currentAfterSwitch = await releases.current()
        XCTAssertNil(currentAfterSwitch)

        // Let the second account's updateReleases() complete and confirm it succeeds cleanly.
        releasedSecond = true
        releaseStore.release.signal()
        for _ in 0..<200 where host.update == nil {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(try? host.update?.get(), 2)
    }

    // MARK: - Task teardown and tracking bag pruning

    func testDeinitCancelsInFlightFrontRefreshTaskAndCancelledRefreshStopsMutationAndLoop() async {
        final class BlockingExchangeGate: @unchecked Sendable {
            private let lock = NSLock()
            private var callCount = 0
            private var shouldBlock = true
            private var payload: String
            private var enteredWaiter = AppHost.OneShotWaiter<Void>()
            let release = DispatchSemaphore(value: 0)

            init(payload: String) {
                self.payload = payload
            }

            var calls: Int { lock.withLock { callCount } }

            func reset(payload: String, block: Bool) {
                lock.withLock {
                    self.payload = payload
                    self.shouldBlock = block
                    self.enteredWaiter = AppHost.OneShotWaiter<Void>()
                }
            }

            func waitUntilEntered() async {
                let waiter = lock.withLock { enteredWaiter }
                await withCheckedContinuation { waiter.attach($0) }
            }

            func exchange(_: String) -> String {
                let (block, reply, waiter): (Bool, String, AppHost.OneShotWaiter<Void>) = lock.withLock {
                    callCount += 1
                    return (shouldBlock, payload, enteredWaiter)
                }
                waiter.resolve(())
                if block {
                    release.wait()
                }
                return reply
            }
        }

        let updatedJSON = #"200\#n{"tabs":[{"title":"Orders","path":"/orders"}]}"#
        let gate = BlockingExchangeGate(payload: updatedJSON)
        let defaults = makeDefaults()
        let configStore = HybridConfigStore(server: server, defaults: defaults, exchange: { _ in "0\n" })

        // Part 1: HybridHost.deinit cancels in-flight front() refresh task promptly without retaining HybridHost.
        var releasedFirst = false
        defer { if !releasedFirst { gate.release.signal() } }

        weak var weakHost: HybridHost?
        let inFlightTasks: [Task<Void, Never>]
        do {
            let host = HybridHost(
                site: makeSite(),
                app: nil,
                screens: [],
                views: Screens(),
                defaults: defaults,
                exchange: { gate.exchange($0) }
            )
            weakHost = host
            host.front()
            XCTAssertEqual(host.activeFrontTaskCount, 1)
            await gate.waitUntilEntered()
            inFlightTasks = host.activeFrontTasks()
            XCTAssertEqual(inFlightTasks.count, 1)
        }

        XCTAssertNil(weakHost, "HybridHost must deallocate immediately while front() refresh is in flight")
        for task in inFlightTasks {
            XCTAssertTrue(task.isCancelled, "HybridHost.deinit must cancel all active front() tasks")
            await task.value
        }
        releasedFirst = true
        gate.release.signal()
        XCTAssertNil(configStore.kept(), "cancelled front() refresh must not persist config to UserDefaults")

        // Part 2: Cancelling refresh() mid-fetch prevents applying config and suppresses pendingRefreshGeneration looping.
        gate.reset(payload: updatedJSON, block: true)
        var releasedSecond = false
        defer { if !releasedSecond { gate.release.signal() } }

        let host = HybridHost(
            site: makeSite(),
            app: nil,
            screens: [],
            views: Screens(),
            defaults: defaults,
            exchange: { gate.exchange($0) }
        )
        let callsBefore = gate.calls
        let refreshTask = Task { await host.refresh() }
        await gate.waitUntilEntered()

        host.site.accountChanged()
        XCTAssertEqual(host.accountGeneration, 1)
        // Coalesce a second refresh for the new generation so pendingRefreshGeneration is armed.
        await host.refresh()
        XCTAssertEqual(gate.calls, callsBefore + 1)

        refreshTask.cancel()
        await refreshTask.value
        releasedSecond = true
        gate.release.signal()

        XCTAssertEqual(gate.calls, callsBefore + 1, "cancelled refresh must not loop on pendingRefreshGeneration")
        XCTAssertEqual(host.config, .bare, "cancelled refresh must not mutate host.config")
        XCTAssertNil(configStore.kept(), "cancelled refresh must not persist config")

        // Confirm readingGeneration was cleared so a subsequent refresh runs cleanly.
        gate.reset(payload: updatedJSON, block: false)
        await host.refresh()
        XCTAssertEqual(host.shown.map(\.tab.path), ["/orders"])
    }

    func testDeinitReleasesHostDuringFrontUpdateReleasesWithoutCancellingReleaseStages() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
        let html = Data("<body><p>two</p></body>".utf8)
        let digest = Releases.sum(html)

        let folder = FileManager.default.temporaryDirectory.appending(path: "hybrid-host-teardown-release-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

        let fetchEntered = AppHost.OneShotWaiter<Void>()
        let fetchRelease = AppHost.OneShotWaiter<Void>()
        let sawCancellation = AppHost.OneShotWaiter<Bool>()
        let releases = try XCTUnwrap(Releases(
            source: URL(string: "https://app.test/r")!,
            key: publicKey,
            built: 0,
            folder: folder,
            fetch: { url in
                let path = url.path.replacingOccurrences(of: "/r/", with: "")
                if path == "release.json" {
                    fetchEntered.resolve(())
                    await withCheckedContinuation { fetchRelease.attach($0) }
                    sawCancellation.resolve(Task.isCancelled)
                    throw Releases.Trouble.unreachable
                }
                if path == "files/\(digest)" {
                    return html
                }
                throw Releases.Trouble.unreachable
            }
        ))

        let site = makeSite()
        weak var weakHost: HybridHost?
        let releaseTask: Task<Void, Never>
        do {
            let host = HybridHost(
                site: site,
                releases: releases,
                app: nil,
                screens: [],
                views: Screens(),
                defaults: makeDefaults(),
                exchange: { _ in "0\n" }
            )
            weakHost = host
            await site.readyTask?.value
            host.front()
            releaseTask = try XCTUnwrap(host.currentReleaseTask)
            await withCheckedContinuation { fetchEntered.attach($0) }
        }

        XCTAssertNil(weakHost, "HybridHost must deallocate immediately while front() updateReleases is in flight")
        XCTAssertFalse(releaseTask.isCancelled, "HybridHost.deinit must not cancel updateReleases while ReleaseStages/ReleaseTrial remain non-cancellable")
        fetchRelease.resolve(())
        await releaseTask.value
        let wasCancelled = await withCheckedContinuation { sawCancellation.attach($0) }
        XCTAssertFalse(wasCancelled)
        let current = await releases.current()
        XCTAssertNil(current)
        XCTAssertNil(site.local?.release)
    }

    func testCompletedFrontTasksArePrunedFromTrackingBag() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let folder = FileManager.default.temporaryDirectory.appending(path: "hybrid-host-prune-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let releases = try XCTUnwrap(Releases(
            source: URL(string: "https://app.test/r")!,
            key: key.publicKey.rawRepresentation.base64EncodedString(),
            built: 0,
            folder: folder,
            fetch: { _ in throw Releases.Trouble.unreachable }
        ))

        let host = HybridHost(
            site: makeSite(),
            releases: releases,
            app: nil,
            screens: [],
            views: Screens(),
            defaults: makeDefaults(),
            exchange: { _ in "0\n" }
        )
        await host.site.readyTask?.value

        for _ in 0..<3 {
            host.front()
            let batch = host.activeFrontTasks()
            XCTAssertEqual(batch.count, 1)
            for task in batch {
                await task.value
            }
            if let releaseTask = host.currentReleaseTask {
                await releaseTask.value
            }
            XCTAssertEqual(host.activeFrontTaskCount, 0, "completed front() tasks must be pruned from the tracking bag")
            XCTAssertNil(host.currentReleaseTask)
        }
    }

    func testOverlappingFrontCallsKeepCurrentReleaseTaskPinnedUntilCompletion() async throws {
        final class ReleaseFetchGate: @unchecked Sendable {
            private let lock = NSLock()
            private var fetches = 0
            private var enteredWaiter = AppHost.OneShotWaiter<Void>()
            private var releaseWaiter = AppHost.OneShotWaiter<Void>()

            var fetchCount: Int { lock.withLock { fetches } }

            func waitUntilEntered() async {
                let waiter = lock.withLock { enteredWaiter }
                await withCheckedContinuation { waiter.attach($0) }
            }

            func open() {
                let waiter = lock.withLock { releaseWaiter }
                waiter.resolve(())
            }

            func rearm() {
                lock.withLock {
                    enteredWaiter = AppHost.OneShotWaiter<Void>()
                    releaseWaiter = AppHost.OneShotWaiter<Void>()
                }
            }

            func fetch(_ url: URL) async throws -> Data {
                let path = url.path.replacingOccurrences(of: "/r/", with: "")
                guard path == "release.json" else { throw Releases.Trouble.unreachable }
                let (entered, release): (AppHost.OneShotWaiter<Void>, AppHost.OneShotWaiter<Void>) = lock.withLock {
                    fetches += 1
                    return (enteredWaiter, releaseWaiter)
                }
                entered.resolve(())
                await withCheckedContinuation { release.attach($0) }
                throw Releases.Trouble.unreachable
            }
        }

        let key = Curve25519.Signing.PrivateKey()
        let folder = FileManager.default.temporaryDirectory.appending(path: "hybrid-host-overlap-release-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

        let gate = ReleaseFetchGate()
        defer { gate.open() }
        let releases = try XCTUnwrap(Releases(
            source: URL(string: "https://app.test/r")!,
            key: key.publicKey.rawRepresentation.base64EncodedString(),
            built: 0,
            folder: folder,
            fetch: { try await gate.fetch($0) }
        ))

        let host = HybridHost(
            site: makeSite(),
            releases: releases,
            app: nil,
            screens: [],
            views: Screens(),
            defaults: makeDefaults(),
            exchange: { _ in "0\n" }
        )
        await host.site.readyTask?.value

        // Synchronous back-to-back front() calls before the first task starts on MainActor
        // must keep currentReleaseTask pinned to the first task.
        host.front()
        let firstTask = try XCTUnwrap(host.currentReleaseTask)
        host.front()
        XCTAssertEqual(host.currentReleaseTask, firstTask, "synchronous overlapping front() must not overwrite currentReleaseTask")

        await gate.waitUntilEntered()
        XCTAssertEqual(gate.fetchCount, 1)
        XCTAssertEqual(host.currentReleaseTask, firstTask)

        // Overlapping front() while the first release check is suspended must not overwrite
        // or prematurely clear currentReleaseTask.
        host.front()
        for task in host.activeFrontTasks() {
            await task.value
        }
        await Task.yield()
        XCTAssertEqual(host.currentReleaseTask, firstTask, "overlapping front() during suspended release check must keep currentReleaseTask pinned to the first task")
        XCTAssertEqual(gate.fetchCount, 1)

        // Completing the first release task clears currentReleaseTask.
        gate.open()
        await firstTask.value
        XCTAssertNil(host.currentReleaseTask, "currentReleaseTask must clear once the first release task finishes")
        XCTAssertEqual(gate.fetchCount, 1)

        // A later front() after completion starts a new release task cleanly.
        gate.rearm()
        host.front()
        let secondTask = try XCTUnwrap(host.currentReleaseTask)
        XCTAssertNotEqual(secondTask, firstTask)
        await gate.waitUntilEntered()
        XCTAssertEqual(gate.fetchCount, 2)
        XCTAssertEqual(host.currentReleaseTask, secondTask)

        gate.open()
        await secondTask.value
        for task in host.activeFrontTasks() {
            await task.value
        }
        XCTAssertNil(host.currentReleaseTask)
        XCTAssertEqual(host.activeFrontTaskCount, 0)
    }

    func testFetchRawRunsOffCooperativePoolAndSkipsExchangeWhenPreCancelled() async {
        // Part 1: Pre-cancelled refresh skips exchange completely.
        let preCancelLock = NSLock()
        var preCancelCalls = 0
        let preCancelHost = HybridHost(
            site: makeSite(),
            app: nil,
            screens: [],
            views: Screens(),
            defaults: makeDefaults(),
            exchange: { _ in
                preCancelLock.withLock { preCancelCalls += 1 }
                return "0\n"
            }
        )
        let preCancelledTask = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await preCancelHost.refresh()
        }
        await preCancelledTask.value
        XCTAssertEqual(preCancelLock.withLock { preCancelCalls }, 0, "pre-cancelled refresh must not invoke blocking exchange")

        // Part 2: Blocking exchanges in fetchRaw must run off Swift's cooperative thread pool
        // so concurrent blocking refreshes do not starve unrelated Swift Tasks.
        final class PoolSaturationGate: @unchecked Sendable {
            private let lock = NSLock()
            private let target: Int
            private var enteredCount = 0
            private var sawMainThread = false
            private let allEntered = AppHost.OneShotWaiter<Void>()
            private let release = DispatchSemaphore(value: 0)

            init(target: Int) {
                self.target = target
            }

            var ranOnMainThread: Bool { lock.withLock { sawMainThread } }

            func waitForAllEntered() async {
                await withCheckedContinuation { allEntered.attach($0) }
            }

            func releaseAll() {
                for _ in 0..<target {
                    release.signal()
                }
            }

            func exchange(_: String) -> String {
                let isMain = Thread.isMainThread
                let reachedTarget = lock.withLock { () -> Bool in
                    if isMain { sawMainThread = true }
                    enteredCount += 1
                    return enteredCount == target
                }
                if reachedTarget {
                    allEntered.resolve(())
                }
                release.wait()
                return "0\n"
            }
        }

        let saturateCount = min(32, max(1, ProcessInfo.processInfo.activeProcessorCount))
        let gate = PoolSaturationGate(target: saturateCount)
        var hosts: [HybridHost] = []
        hosts.reserveCapacity(saturateCount)
        for _ in 0..<saturateCount {
            hosts.append(HybridHost(
                site: makeSite(),
                app: nil,
                screens: [],
                views: Screens(),
                defaults: makeDefaults(),
                exchange: { gate.exchange($0) }
            ))
        }

        let refreshTasks = hosts.map { host in
            Task { await host.refresh() }
        }
        var released = false
        defer {
            if !released {
                gate.releaseAll()
            }
        }

        await gate.waitForAllEntered()

        let probeWaiter = AppHost.OneShotWaiter<Bool>()
        Task.detached {
            probeWaiter.resolve(true)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.0) {
            probeWaiter.resolve(false)
        }
        let cooperativePoolAvailable = await withCheckedContinuation { probeWaiter.attach($0) }

        released = true
        gate.releaseAll()
        for task in refreshTasks {
            await task.value
        }

        XCTAssertFalse(gate.ranOnMainThread, "fetchRaw exchange must run off the main thread")
        XCTAssertTrue(cooperativePoolAvailable, "blocking HybridHost.fetchRaw exchanges must not block Swift's cooperative thread pool")
    }

    func testSyncingHybridHostDeallocatesAppSiteAndLocalPagesWithoutExplicitDetach() async throws {
        weak var weakHost: HybridHost?
        weak var weakApp: AppHost?
        weak var weakSite: HybridSite?
        weak var weakLocal: LocalPages?
        weak var weakLender: DatabaseLender?
        let engineThread: EngineThread

        do {
            let engine = FakeEngine()
            engine.syncs = true
            let app = makeApp(engine: engine)
            XCTAssertTrue(app.drawsPages)

            let site = makeSite()
            let host = HybridHost(
                site: site,
                app: app,
                screens: [],
                views: Screens(),
                defaults: makeDefaults(),
                exchange: { _ in "0\n" }
            )
            XCTAssertTrue(app.site === site)
            let local = try XCTUnwrap(site.local)
            XCTAssertTrue(local.app === app)
            XCTAssertTrue(local.lender === app.lender)
            if let learnTask = site.learnTask {
                await learnTask.value
            }
            if let navTask = host.shown.first?.page?.pendingNavigation {
                await navTask.value
            }

            weakHost = host
            weakApp = app
            weakSite = site
            weakLocal = local
            weakLender = app.lender
            engineThread = app.thread
        }

        for _ in 0..<200 {
            if weakHost == nil && weakApp == nil && weakSite == nil && weakLocal == nil && weakLender == nil {
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(weakHost, "HybridHost must deallocate without calling site.draw(with: nil)")
        XCTAssertNil(weakApp, "syncing AppHost wired through HybridHost must deallocate without strong cycle")
        XCTAssertNil(weakSite, "HybridSite wired through HybridHost must deallocate without strong cycle")
        XCTAssertNil(weakLocal, "LocalPages wired through HybridHost must deallocate without strong cycle")
        XCTAssertNil(weakLender, "DatabaseLender must deallocate with AppHost")
        engineThread.wait()
        XCTAssertTrue(engineThread.hasFinished, "EngineThread must stop cleanly when HybridHost tears down")
    }

    func testSwitchingSelectedTabCancelsInFlightAppReadyWhileReselectingSameTabPreservesIt() async throws {
        let gate = ReplaceAnnouncementGate()
        defer { gate.reset() }
        gate.install()

        let engine = FakeEngine()
        var views = Screens()
        views.register("Map") { _, _ in EmptyView() }
        let app = makeApp(engine: engine, views: views)
        let readyClock = ManualReadyClock()
        readyClock.install(on: app)

        var answer = #"200\#n{"tabs":[{"title":"Mail","path":"/mail","screen":"mailbox"},{"title":"Orders","path":"/orders"},{"title":"Map","path":"/map","view":"Map"}]}"#
        let host = HybridHost(
            site: makeSite(),
            app: app,
            screens: ["thread"],
            views: views,
            defaults: makeDefaults(),
            exchange: { _ in answer }
        )
        await host.refresh()

        let screenTabID = host.shown[0].id
        let pageTabID = host.shown[1].id
        let viewTabID = host.shown[2].id
        XCTAssertEqual(host.selected, screenTabID)

        let thread1 = Route("thread", ["id": "1"])
        app.path = [thread1]
        await drainHost(app)

        // 1. Switching from Ruby screen tab to Rails page tab cancels in-flight ready() (both timeout and completion).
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

            let thread2 = Route("thread", ["id": "2"])
            let beforeTimers = readyClock.entries.count
            app.ready(thread2, patience: 0.4) {
                app.path[app.path.count - 1] = thread2
                Opens.tellReplaced()
            }
            let timer = readyClock.entries[beforeTimers]

            // Re-selecting the same tab must NOT cancel ready().
            host.selected = screenTabID
            XCTAssertFalse(timer.cancelled, "re-selecting the active tab must not cancel ready()")
            XCTAssertEqual(app.coming.route, thread2)

            // Switching to the Rails page tab MUST cancel ready() immediately.
            host.selected = pageTabID
            XCTAssertTrue(timer.cancelled, "switching to a Rails web tab must cancel coming timer")
            XCTAssertNil(app.coming.route)

            timer.fireUnconditionally()
            releaseBlock.signal()
            await drainHost(app)
            await gate.drainMainActor()

            XCTAssertEqual(app.path, [thread1], "background Ruby tab stack must stay untouched")
            XCTAssertNil(app.screens[thread2])
            XCTAssertEqual(gate.waitCalls, 0, "cancelled ready() must not post VoiceOver announcement")
            XCTAssertFalse(engine.calls.contains { $0.contains("thread id=2") }, "\(engine.calls)")
        }

        // 2. Switching from Ruby screen tab to SwiftUI view tab cancels in-flight ready().
        host.selected = screenTabID
        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            app.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let thread3 = Route("thread", ["id": "3"])
            let beforeTimers = readyClock.entries.count
            app.ready(thread3, patience: 0.4) {
                app.path[app.path.count - 1] = thread3
                Opens.tellReplaced()
            }
            let timer = readyClock.entries[beforeTimers]

            host.selected = viewTabID
            XCTAssertTrue(timer.cancelled, "switching to a Swift tab must cancel coming timer")
            XCTAssertNil(app.coming.route)

            timer.fireUnconditionally()
            releaseBlock.signal()
            await drainHost(app)
            await gate.drainMainActor()

            XCTAssertEqual(app.path, [thread1])
            XCTAssertNil(app.screens[thread3])
            XCTAssertEqual(gate.waitCalls, 0)
        }

        // 3. Re-selecting the same tab (and config refresh keeping the same selected tab) preserves ready() to completion.
        host.selected = screenTabID
        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            app.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let thread4 = Route("thread", ["id": "4"])
            let beforeTimers = readyClock.entries.count
            app.ready(thread4, patience: 0.4) {
                app.path[app.path.count - 1] = thread4
                Opens.tellReplaced()
            }
            let timer = readyClock.entries[beforeTimers]

            host.selected = screenTabID
            answer = #"200\#n{"tabs":[{"title":"Mail Renamed","path":"/mail","screen":"mailbox"},{"title":"Orders","path":"/orders"},{"title":"Map","path":"/map","view":"Map"}]}"#
            await host.refresh()
            XCTAssertFalse(timer.cancelled, "re-selecting same tab and keeping selected tab on refresh must preserve ready()")

            releaseBlock.signal()
            await drainHost(app)
            XCTAssertEqual(app.path, [thread4])
            await gate.waitUntilParked(count: 1)
            await gate.releaseAndAwaitAnnouncement(target: 1)
            XCTAssertEqual(gate.announcedCount, 1)
        }
    }
}
