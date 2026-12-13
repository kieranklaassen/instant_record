#if os(macOS)
import AppKit
#endif
import SwiftUI
import XCTest
@testable import InstantRecordNative

final class TabsTests: XCTestCase {
    private final class TabsEngine: Engine {
        private let base = FakeEngine()
        private let lock = NSLock()
        private var screens: [String: String] = [:]

        var calls: [String] {
            get { base.calls }
            set { base.calls = newValue }
        }

        func serve(_ screen: String, json: String) {
            lock.withLock { screens[screen] = json }
        }

        func boot(database: String) -> Bool { base.boot(database: database) }
        func open(database: String) -> Bool { base.open(database: database) }
        func notice() -> String { base.notice() }
        func error() -> String { base.error() }
        func onExchange(_ answer: @escaping (String) -> String) { base.onExchange(answer) }

        func call(_ entry: String, _ input: String) -> String? {
            let fallback = base.call(entry, input)
            guard entry == "render",
                  let object = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any],
                  let screen = object["screen"] as? String,
                  let custom = lock.withLock({ screens[screen] }) else {
                return fallback
            }
            return custom
        }
    }

    private static func jsonNode(
        _ kind: String,
        text: String = "",
        props: [String: String] = [:],
        _ children: [String] = []
    ) -> String {
        let encodedProps = String(decoding: (try? JSONSerialization.data(withJSONObject: props, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
        let quoted = [kind, text].map {
            String(decoding: (try? JSONSerialization.data(withJSONObject: [$0])) ?? Data(), as: UTF8.self).dropFirst().dropLast()
        }
        return "{\"kind\":\(quoted[0]),\"id\":\"\",\"text\":\(quoted[1]),\"action\":\"\",\"params\":{},\"args\":{},\"props\":\(encodedProps),\"children\":[\(children.joined(separator: ","))]}"
    }

    private static func tabsScreenJSON(initialTab: String = "inbox", inboxProbe: String? = nil, sentProbe: String? = nil) -> String {
        let inboxBody = inboxProbe.map { [jsonNode("swift", text: $0)] } ?? [jsonNode("text", text: "Inbox body")]
        let sentBody = sentProbe.map { [jsonNode("swift", text: $0)] } ?? [jsonNode("text", text: "Sent body")]
        return jsonNode("screen", props: ["local": "tab \(initialTab)"], [
            jsonNode("tabs", props: ["name": "tab"], [
                jsonNode("tab", text: "Inbox", props: ["value": "inbox", "image": "inbox"], [
                    jsonNode("navigation", props: ["title": "Inbox"], inboxBody),
                ]),
                jsonNode("tab", text: "Sent", props: ["value": "sent", "image": "paperplane"], [
                    jsonNode("navigation", props: ["title": "Sent"], sentBody),
                ]),
            ]),
        ])
    }

    private func makeNode(_ kind: String, id: String = "", text: String = "", props: [String: String] = [:], children: [Node] = []) -> Node {
        Node(kind: kind, id: id, text: text, action: "", params: [:], args: [:], props: props, children: children)
    }

    private func makeHost(engine: TabsEngine = TabsEngine(), root: Route = Route("home"), views: Screens = Screens()) -> AppHost {
        AppHost(
            engine: engine,
            root: root,
            views: views,
            store: { route in AppHost.Store(database: "/tmp/\(route.screen).sqlite3", endpoint: "http://example.test/\(route.screen)") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
    }

    @MainActor
    func testRootTabsOfDetectsOnlyAScreenWhoseFirstChildIsTabs() {
        let tabs = makeNode("tabs", props: ["name": "tab"], children: [
            makeNode("tab", text: "Inbox", props: ["value": "inbox", "image": "inbox"]),
            makeNode("tab", text: "Sent", props: ["value": "sent"]),
        ])
        let tabsScreen = makeNode("screen", children: [tabs])
        let navScreen = makeNode("screen", children: [makeNode("navigation", props: ["title": "Inbox"])])
        let emptyScreen = makeNode("screen")
        let nonFirstTabsScreen = makeNode("screen", children: [makeNode("text", text: "Banner"), tabs])

        XCTAssertEqual(tabs, RootTabs.of(tabsScreen))
        XCTAssertNil(RootTabs.of(navScreen))
        XCTAssertNil(RootTabs.of(emptyScreen))
        XCTAssertNil(RootTabs.of(nil))
        XCTAssertNil(RootTabs.of(nonFirstTabsScreen))
    }

    @MainActor
    func testRootTabsKeyedPrefersIdThenValueThenPositionAndDisambiguatesDuplicates() {
        let nodes = [
            makeNode("tab", id: "primary", text: "Primary", props: ["value": "inbox"]),
            makeNode("tab", text: "Inbox", props: ["value": "inbox"]),
            makeNode("tab", text: "Inbox Duplicate", props: ["value": "inbox"]),
            makeNode("tab", text: "Colliding Suffix", props: ["value": "inbox#2"]),
            makeNode("tab", text: "Nameless"),
        ]

        let keys = RootTabs.keyed(nodes).map(\.key)
        XCTAssertEqual(["primary", "inbox", "inbox#2", "inbox#2#2", "#4"], keys)
        XCTAssertEqual(keys.count, Set(keys).count)
    }

    @MainActor
    func testRootTabsAndAppViewRenderTabViewAndBindSelectionToLocalState() throws {
        let engine = TabsEngine()
        engine.serve("home", json: Self.tabsScreenJSON(initialTab: "inbox"))
        let host = makeHost(engine: engine)
        host.start()
        host.settle()

        let screen = try XCTUnwrap(host.screens[host.root])
        let tabs = try XCTUnwrap(RootTabs.of(screen))
        XCTAssertEqual("tab", tabs.prop("name"))
        XCTAssertEqual(["Inbox", "Sent"], tabs.children(of: "tab").map(\.text))
        XCTAssertEqual(["tray", "paperplane"], tabs.children(of: "tab").map { Icons.symbol($0.prop("image")) })
        XCTAssertEqual("inbox", host.local("tab", on: host.root))

        #if os(macOS)
        let (rootWindow, rootHosting) = hostWindow(RootTabs(host: host, tabs: tabs))
        defer { rootWindow.orderOut(nil) }
        pump(host, rounds: 2)
        XCTAssertGreaterThan(rootHosting.fittingSize.width, 0)

        let (appWindow, appHosting) = hostWindow(AppView(host: host))
        defer { appWindow.orderOut(nil) }
        pump(host, rounds: 2)
        XCTAssertGreaterThan(appHosting.fittingSize.width, 0)
        #endif

        host.write("sent", to: "tab", on: host.root, moving: false)
        XCTAssertEqual("sent", host.local("tab", on: host.root))

        engine.calls = []
        host.perform("local:set tab inbox", on: host.root)
        host.settle()
        XCTAssertEqual("inbox", host.local("tab", on: host.root))
        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("action") })
    }

    #if os(macOS)
    private struct OpensProbe: View {
        @Environment(\.opens) private var opens
        let capture: (Opens) -> Void

        var body: some View {
            Color.clear
                .frame(width: 10, height: 10)
                .onAppear { capture(opens) }
                .task { capture(opens) }
        }
    }

    @MainActor
    private func hostWindow<V: View>(_ view: V, width: CGFloat = 390, height: CGFloat = 700) -> (window: NSWindow, hosting: NSHostingView<V>) {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        return (window, hosting)
    }

    @MainActor
    private func pump(_ host: AppHost, rounds: Int = 5) {
        for _ in 0..<rounds {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            host.settle()
        }
    }

    @MainActor
    func testEachTabTracksVisitedRoutesIndependentlyAndPreservesStackAcrossTabSwitches() throws {
        let engine = TabsEngine()
        engine.serve("home", json: Self.tabsScreenJSON(initialTab: "inbox", inboxProbe: "InboxProbe", sentProbe: "SentProbe"))

        var inboxOpens: Opens?
        var sentOpens: Opens?
        var views = Screens()
        views.register("InboxProbe") { _, _ in OpensProbe { inboxOpens = $0 } }
        views.register("SentProbe") { _, _ in OpensProbe { sentOpens = $0 } }

        let host = makeHost(engine: engine, views: views)
        host.start()
        host.settle()

        let (window, _) = hostWindow(AppView(host: host))
        defer { window.orderOut(nil) }
        pump(host)

        let firstOpens = try XCTUnwrap(inboxOpens, "initial tab should render and provide Opens")
        let thread1 = Route("thread", ["id": "1"])
        let compose = Route("compose")

        engine.calls = []
        try XCTUnwrap(firstOpens.push)(thread1)
        pump(host)

        XCTAssertNotNil(host.screens[thread1], "pushed route in tab 1 should be tracked and drawn")
        XCTAssertTrue(engine.calls.contains("action thread id=1 open"), "\(engine.calls)")

        try XCTUnwrap(firstOpens.sheet)(compose)
        pump(host)
        XCTAssertEqual(compose, host.sheet)
        host.sheet = nil
        pump(host)

        host.write("sent", to: "tab", on: host.root, moving: false)
        pump(host)

        XCTAssertEqual("sent", host.local("tab", on: host.root))
        XCTAssertNotNil(host.screens[thread1], "switching tabs must keep tab 1's pushed stack alive")

        let secondOpens = try XCTUnwrap(sentOpens, "selected second tab should render and provide Opens")
        let thread2 = Route("thread", ["id": "2"])
        try XCTUnwrap(secondOpens.push)(thread2)
        pump(host)

        XCTAssertNotNil(host.screens[thread1], "tab 1's route stays tracked while tab 2 pushes")
        XCTAssertNotNil(host.screens[thread2], "tab 2's pushed route is tracked independently")
    }

    @MainActor
    func testDeepLinkForwardsHostPathToSelectedTabAndClearsHostPath() throws {
        let engine = TabsEngine()
        engine.serve("home", json: Self.tabsScreenJSON(initialTab: "inbox", inboxProbe: "InboxProbe", sentProbe: "SentProbe"))

        var inboxOpens: Opens?
        var views = Screens()
        views.register("InboxProbe") { _, _ in OpensProbe { inboxOpens = $0 } }
        views.register("SentProbe") { _, _ in Text("Sent") }

        let host = makeHost(engine: engine, views: views)
        host.start()
        host.settle()

        let (window, _) = hostWindow(AppView(host: host))
        defer { window.orderOut(nil) }
        pump(host)

        let thread1 = Route("thread", ["id": "1"])
        try XCTUnwrap(inboxOpens?.push)(thread1)
        pump(host)
        XCTAssertNotNil(host.screens[thread1])

        host.write("sent", to: "tab", on: host.root, moving: false)
        pump(host)

        let linked = Route("thread", ["id": "99"])
        engine.calls = []
        host.go(to: linked)
        pump(host)

        XCTAssertEqual([], host.path, "the selected tab should absorb host.path and clear it")
        XCTAssertNotNil(host.screens[linked], "deep-linked route should remain tracked in the selected tab")
        XCTAssertNotNil(host.screens[thread1], "unselected tab's stack should stay intact")
        XCTAssertTrue(engine.calls.contains("action thread id=99 open from=link"), "\(engine.calls)")
    }

    @MainActor
    func testInitialHostPathIsAbsorbedWhenRootTabsAppears() {
        let engine = TabsEngine()
        engine.serve("home", json: Self.tabsScreenJSON(initialTab: "inbox"))

        let host = makeHost(engine: engine)
        host.start()
        host.settle()

        let linked = Route("thread", ["id": "42"])
        host.go(to: linked)
        XCTAssertEqual([linked], host.path)

        let (window, _) = hostWindow(AppView(host: host))
        defer { window.orderOut(nil) }
        pump(host)

        XCTAssertEqual([], host.path, "initial non-empty host.path should be forwarded into the selected tab")
        XCTAssertNotNil(host.screens[linked])
    }

    @MainActor
    func testReplacingRootTabsCleansUpOldTabVisitedRoutes() throws {
        let engine = TabsEngine()
        engine.serve("home", json: Self.tabsScreenJSON(initialTab: "inbox", inboxProbe: "InboxProbe"))
        engine.serve("other", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Other"], [Self.jsonNode("text", text: "Plain screen")]),
        ]))

        var inboxOpens: Opens?
        var views = Screens()
        views.register("InboxProbe") { _, _ in OpensProbe { inboxOpens = $0 } }

        let host = makeHost(engine: engine, views: views)
        host.start()
        host.settle()

        let (window, _) = hostWindow(AppView(host: host))
        defer { window.orderOut(nil) }
        pump(host)

        let thread1 = Route("thread", ["id": "1"])
        try XCTUnwrap(inboxOpens?.push)(thread1)
        pump(host)
        XCTAssertNotNil(host.screens[thread1])

        host.replace(with: Route("other"))
        pump(host, rounds: 8)

        engine.calls = []
        host.perform("ping", on: host.root)
        pump(host)

        XCTAssertNil(host.screens[thread1], "old tab's pushed route must not linger after RootTabs is replaced")
        XCTAssertFalse(engine.calls.contains("render thread id=1"), "engine should stop rendering evicted tab routes: \(engine.calls)")
    }

    @MainActor
    func testSwitchingRootScreenAwayFromTabsCleansUpTabVisitedRoutes() throws {
        let engine = TabsEngine()
        engine.serve("home", json: Self.tabsScreenJSON(initialTab: "inbox", inboxProbe: "InboxProbe"))

        var inboxOpens: Opens?
        var views = Screens()
        views.register("InboxProbe") { _, _ in OpensProbe { inboxOpens = $0 } }

        let host = makeHost(engine: engine, views: views)
        host.start()
        host.settle()

        let (window, _) = hostWindow(AppView(host: host))
        defer { window.orderOut(nil) }
        pump(host)

        let thread1 = Route("thread", ["id": "1"])
        try XCTUnwrap(inboxOpens?.push)(thread1)
        pump(host)
        XCTAssertNotNil(host.screens[thread1])

        engine.serve("home", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Home"], [Self.jsonNode("text", text: "No tabs")]),
        ]))
        host.perform("reload", on: host.root)
        pump(host, rounds: 8)

        engine.calls = []
        host.perform("ping", on: host.root)
        pump(host)

        XCTAssertNil(host.screens[thread1], "tab's pushed route must be evicted when root screen stops being a tab_view")
        XCTAssertFalse(engine.calls.contains("render thread id=1"), "engine should stop rendering evicted tab routes: \(engine.calls)")
    }

    @MainActor
    func testRemovingATabEvictsItsVisitedRoutesWhileKeepingSurvivingTabs() throws {
        let engine = TabsEngine()
        engine.serve("home", json: Self.tabsScreenJSON(initialTab: "inbox", inboxProbe: "InboxProbe", sentProbe: "SentProbe"))

        var inboxOpens: Opens?
        var sentOpens: Opens?
        var views = Screens()
        views.register("InboxProbe") { _, _ in OpensProbe { inboxOpens = $0 } }
        views.register("SentProbe") { _, _ in OpensProbe { sentOpens = $0 } }

        let host = makeHost(engine: engine, views: views)
        host.start()
        host.settle()

        let (window, _) = hostWindow(AppView(host: host))
        defer { window.orderOut(nil) }
        pump(host)

        let thread1 = Route("thread", ["id": "1"])
        let thread2 = Route("thread", ["id": "2"])
        try XCTUnwrap(inboxOpens?.push)(thread1)
        pump(host)

        host.write("sent", to: "tab", on: host.root, moving: false)
        pump(host)
        try XCTUnwrap(sentOpens?.push)(thread2)
        pump(host)

        XCTAssertNotNil(host.screens[thread1])
        XCTAssertNotNil(host.screens[thread2])

        engine.serve("home", json: Self.jsonNode("screen", props: ["local": "tab inbox"], [
            Self.jsonNode("tabs", props: ["name": "tab"], [
                Self.jsonNode("tab", text: "Inbox", props: ["value": "inbox", "image": "inbox"], [
                    Self.jsonNode("navigation", props: ["title": "Inbox"], [Self.jsonNode("swift", text: "InboxProbe")]),
                ]),
            ]),
        ]))
        host.write("inbox", to: "tab", on: host.root, moving: false)
        host.perform("reload", on: host.root)
        pump(host, rounds: 8)

        XCTAssertNotNil(host.screens[thread1], "surviving tab's pushed route must stay tracked")
        XCTAssertNil(host.screens[thread2], "removed tab's pushed route must be evicted")
    }

    @MainActor
    func testRemovingLeadingTabEvictsFirstTabRoutesWhileKeepingSecondTab() throws {
        let engine = TabsEngine()
        engine.serve("home", json: Self.tabsScreenJSON(initialTab: "inbox", inboxProbe: "InboxProbe", sentProbe: "SentProbe"))

        var inboxOpens: Opens?
        var sentOpens: Opens?
        var views = Screens()
        views.register("InboxProbe") { _, _ in OpensProbe { inboxOpens = $0 } }
        views.register("SentProbe") { _, _ in OpensProbe { sentOpens = $0 } }

        let host = makeHost(engine: engine, views: views)
        host.start()
        host.settle()

        let (window, _) = hostWindow(AppView(host: host))
        defer { window.orderOut(nil) }
        pump(host)

        let thread1 = Route("thread", ["id": "1"])
        let thread2 = Route("thread", ["id": "2"])
        try XCTUnwrap(inboxOpens?.push)(thread1)
        pump(host)

        host.write("sent", to: "tab", on: host.root, moving: false)
        pump(host)
        try XCTUnwrap(sentOpens?.push)(thread2)
        pump(host)

        XCTAssertNotNil(host.screens[thread1])
        XCTAssertNotNil(host.screens[thread2])

        engine.serve("home", json: Self.jsonNode("screen", props: ["local": "tab sent"], [
            Self.jsonNode("tabs", props: ["name": "tab"], [
                Self.jsonNode("tab", text: "Sent", props: ["value": "sent", "image": "paperplane"], [
                    Self.jsonNode("navigation", props: ["title": "Sent"], [Self.jsonNode("swift", text: "SentProbe")]),
                ]),
            ]),
        ]))
        host.perform("reload", on: host.root)
        pump(host, rounds: 8)

        engine.calls = []
        host.perform("ping", on: host.root)
        pump(host)

        XCTAssertNil(host.screens[thread1], "removed leading tab's pushed route must be evicted")
        XCTAssertNotNil(host.screens[thread2], "surviving second tab's pushed route must remain tracked")
        XCTAssertFalse(engine.calls.contains("render thread id=1"), "engine should stop rendering evicted leading tab route: \(engine.calls)")
        XCTAssertTrue(engine.calls.contains("render thread id=2"), "engine should keep rendering surviving second tab route: \(engine.calls)")
    }
    #endif

    func testTabChromeExtractFindsNonEmptySlotsAndIgnoresEmptyOrMissingOnes() {
        let emptyTabs = makeNode("tabs", props: ["name": "tab"], children: [
            makeNode("tab-sidebar-header"),
            makeNode("tab-sidebar-footer"),
            makeNode("tab-sidebar-bottom-bar"),
            makeNode("tab-bottom-accessory"),
            makeNode("tab", text: "Inbox", props: ["value": "inbox"]),
        ])
        let emptyChrome = TabChrome.extract(from: emptyTabs)
        XCTAssertNil(emptyChrome.sidebarHeader)
        XCTAssertNil(emptyChrome.sidebarFooter)
        XCTAssertNil(emptyChrome.sidebarBottomBar)
        XCTAssertNil(emptyChrome.bottomAccessory)

        let firstHeader = makeNode("tab-sidebar-header", children: [makeNode("text", text: "Old")])
        let finalHeader = makeNode("tab-sidebar-header", children: [makeNode("text", text: "Workspace")])
        let footer = makeNode("tab-sidebar-footer", children: [makeNode("text", text: "Synced")])
        let bottomBar = makeNode("tab-sidebar-bottom-bar", children: [makeNode("text", text: "Settings")])
        let accessory = makeNode("tab-bottom-accessory", children: [makeNode("text", text: "Now Playing")])
        let trailingEmptyHeader = makeNode("tab-sidebar-header")

        let populated = makeNode("tabs", props: ["name": "tab"], children: [
            firstHeader,
            finalHeader,
            trailingEmptyHeader,
            footer,
            bottomBar,
            accessory,
            makeNode("tab", text: "Inbox", props: ["value": "inbox"]),
        ])
        let chrome = TabChrome.extract(from: populated)
        XCTAssertEqual(chrome.sidebarHeader, finalHeader)
        XCTAssertEqual(chrome.sidebarFooter, footer)
        XCTAssertEqual(chrome.sidebarBottomBar, bottomBar)
        XCTAssertEqual(chrome.bottomAccessory, accessory)
    }

    #if os(macOS)
    private final class TabStateBox {
        var tokens: [UUID] = []
        var opens: Opens?
    }

    private struct StatefulTabProbe: View {
        @State private var token = UUID()
        @Environment(\.opens) private var opens
        let box: TabStateBox

        var body: some View {
            let _ = record()
            Color.clear
                .frame(width: 10, height: 10)
                .onAppear { box.opens = opens }
                .task { box.opens = opens }
        }

        private func record() {
            if box.tokens.last != token {
                box.tokens.append(token)
            }
        }
    }

    @MainActor
    func testRootTabsRendersWithSidebarChromeAndBottomAccessoryWithoutBreakingTabSelection() throws {
        let engine = TabsEngine()
        var headerDraws = 0
        var footerDraws = 0
        var bottomBarDraws = 0
        var views = Screens()
        views.register("SidebarHeaderProbe") { _, _ -> Text in
            headerDraws += 1
            return Text("Mailboxes")
        }
        views.register("SidebarFooterProbe") { _, _ -> Text in
            footerDraws += 1
            return Text("Up to date")
        }
        views.register("SidebarBottomBarProbe") { _, _ -> Text in
            bottomBarDraws += 1
            return Text("Account")
        }

        let json = Self.jsonNode("screen", props: ["local": "tab inbox"], [
            Self.jsonNode("tabs", props: ["name": "tab"], [
                Self.jsonNode("tab-sidebar-header", [Self.jsonNode("swift", text: "SidebarHeaderProbe")]),
                Self.jsonNode("tab-sidebar-footer", [Self.jsonNode("swift", text: "SidebarFooterProbe")]),
                Self.jsonNode("tab-sidebar-bottom-bar", [Self.jsonNode("swift", text: "SidebarBottomBarProbe")]),
                Self.jsonNode("tab-bottom-accessory", [Self.jsonNode("text", text: "Now Playing")]),
                Self.jsonNode("tab", text: "Inbox", props: ["value": "inbox", "image": "inbox"], [
                    Self.jsonNode("navigation", props: ["title": "Inbox"], [Self.jsonNode("text", text: "Inbox body")]),
                ]),
                Self.jsonNode("tab", text: "Sent", props: ["value": "sent", "image": "paperplane"], [
                    Self.jsonNode("navigation", props: ["title": "Sent"], [Self.jsonNode("text", text: "Sent body")]),
                ]),
            ]),
        ])
        engine.serve("home", json: json)
        let host = makeHost(engine: engine, views: views)
        host.start()
        host.settle()
        pump(host, rounds: 2)

        let screen = try XCTUnwrap(host.screens[host.root])
        let tabs = try XCTUnwrap(RootTabs.of(screen))
        XCTAssertEqual(["Inbox", "Sent"], tabs.children(of: "tab").map(\.text))

        let (window, hosting) = hostWindow(AppView(host: host), width: 900, height: 700)
        defer { window.orderOut(nil) }
        pump(host, rounds: 5)
        XCTAssertGreaterThan(hosting.fittingSize.width, 0)
        XCTAssertGreaterThan(headerDraws, 0, "sidebarAdaptable TabView must render tabViewSidebarHeader at runtime")
        XCTAssertGreaterThan(footerDraws, 0, "sidebarAdaptable TabView must render tabViewSidebarFooter at runtime")
        XCTAssertGreaterThan(bottomBarDraws, 0, "sidebarAdaptable TabView must render tabViewSidebarBottomBar at runtime")

        host.write("sent", to: "tab", on: host.root, moving: false)
        pump(host, rounds: 2)
        XCTAssertEqual("sent", host.local("tab", on: host.root))
    }

    @MainActor
    func testTogglingTabChromePreservesTabViewIdentityStackPathAndVisitedRoutes() throws {
        func screenJSON(withChrome: Bool) -> String {
            var children: [String] = []
            if withChrome {
                children += [
                    Self.jsonNode("tab-sidebar-header", [Self.jsonNode("text", text: "Mailboxes")]),
                    Self.jsonNode("tab-sidebar-footer", [Self.jsonNode("text", text: "Up to date")]),
                    Self.jsonNode("tab-sidebar-bottom-bar", [Self.jsonNode("text", text: "Account")]),
                    Self.jsonNode("tab-bottom-accessory", [Self.jsonNode("text", text: "Now Playing")]),
                ]
            }
            children += [
                Self.jsonNode("tab", text: "Inbox", props: ["value": "inbox", "image": "inbox"], [
                    Self.jsonNode("navigation", props: ["title": "Inbox"], [Self.jsonNode("swift", text: "InboxStateProbe")]),
                ]),
                Self.jsonNode("tab", text: "Sent", props: ["value": "sent", "image": "paperplane"], [
                    Self.jsonNode("navigation", props: ["title": "Sent"], [Self.jsonNode("text", text: "Sent body")]),
                ]),
            ]
            return Self.jsonNode("screen", props: ["local": "tab inbox"], [
                Self.jsonNode("tabs", props: ["name": "tab"], children),
            ])
        }

        let engine = TabsEngine()
        engine.serve("home", json: screenJSON(withChrome: false))
        engine.serve("other", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Other"], [Self.jsonNode("text", text: "Plain screen")]),
        ]))

        let inboxBox = TabStateBox()
        var views = Screens()
        views.register("InboxStateProbe") { _, _ in StatefulTabProbe(box: inboxBox) }

        let host = makeHost(engine: engine, views: views)
        host.start()
        host.settle()
        pump(host, rounds: 2)

        let (window, _) = hostWindow(AppView(host: host), width: 900, height: 700)
        defer { window.orderOut(nil) }
        pump(host, rounds: 5)

        let settledTokens = inboxBox.tokens
        XCTAssertFalse(settledTokens.isEmpty, "tab probe should mount")
        let initialOpens = try XCTUnwrap(inboxBox.opens, "tab probe should expose Opens")

        let thread1 = Route("thread", ["id": "1"])
        try XCTUnwrap(initialOpens.push)(thread1)
        pump(host, rounds: 5)
        XCTAssertEqual(inboxBox.tokens, settledTokens, "pushing a route must keep TabStack identity stable")
        XCTAssertNotNil(host.screens[thread1], "initial pushed route must be tracked")

        // Toggle chrome slots from absent to populated.
        engine.serve("home", json: screenJSON(withChrome: true))
        host.perform("reload", on: host.root)
        pump(host, rounds: 8)

        XCTAssertEqual(inboxBox.tokens, settledTokens, "enabling tab chrome must preserve TabView/TabStack identity")
        XCTAssertNotNil(host.screens[thread1], "pushed route must stay tracked after enabling tab chrome")

        // Push a second route onto the same TabStack: if TabStack's path had reset to [],
        // recording [thread2] would evict thread1 instead of keeping [thread1, thread2].
        let thread2 = Route("thread", ["id": "2"])
        try XCTUnwrap(inboxBox.opens?.push)(thread2)
        pump(host, rounds: 5)
        XCTAssertNotNil(host.screens[thread1], "TabStack path must still contain thread1 after chrome appeared")
        XCTAssertNotNil(host.screens[thread2], "new push must append onto surviving TabStack path")

        // Toggle chrome slots back from populated to absent.
        engine.serve("home", json: screenJSON(withChrome: false))
        host.perform("reload", on: host.root)
        pump(host, rounds: 8)

        XCTAssertEqual(inboxBox.tokens, settledTokens, "removing tab chrome must preserve TabView/TabStack identity")

        let thread3 = Route("thread", ["id": "3"])
        try XCTUnwrap(inboxBox.opens?.push)(thread3)
        pump(host, rounds: 5)

        engine.calls = []
        host.perform("ping", on: host.root)
        pump(host, rounds: 4)

        XCTAssertNotNil(host.screens[thread1])
        XCTAssertNotNil(host.screens[thread2])
        XCTAssertNotNil(host.screens[thread3])
        XCTAssertTrue(engine.calls.contains("render thread id=1"), "\(engine.calls)")
        XCTAssertTrue(engine.calls.contains("render thread id=2"), "\(engine.calls)")
        XCTAssertTrue(engine.calls.contains("render thread id=3"), "\(engine.calls)")

        // Leaving RootTabs must evict all pushed routes cleanly with no orphaned TabTokens entries.
        host.replace(with: Route("other"))
        pump(host, rounds: 8)
        engine.calls = []
        host.perform("ping", on: host.root)
        pump(host, rounds: 4)

        XCTAssertNil(host.screens[thread1])
        XCTAssertNil(host.screens[thread2])
        XCTAssertNil(host.screens[thread3])
        XCTAssertFalse(engine.calls.contains("render thread id=1"), "\(engine.calls)")
        XCTAssertFalse(engine.calls.contains("render thread id=2"), "\(engine.calls)")
        XCTAssertFalse(engine.calls.contains("render thread id=3"), "\(engine.calls)")
    }
    #endif
}
