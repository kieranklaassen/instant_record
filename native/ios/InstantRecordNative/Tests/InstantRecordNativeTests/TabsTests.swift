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
        XCTAssertFalse(emptyChrome.hasSidebarChrome)

        let accessoryOnlyTabs = makeNode("tabs", props: ["name": "tab"], children: [
            makeNode("tab-bottom-accessory", children: [makeNode("text", text: "Now Playing")]),
            makeNode("tab", text: "Inbox", props: ["value": "inbox"]),
        ])
        XCTAssertFalse(TabChrome.extract(from: accessoryOnlyTabs).hasSidebarChrome, "bottom accessory alone must not opt into sidebarAdaptable")

        let headerOnly = makeNode("tabs", props: ["name": "tab"], children: [
            makeNode("tab-sidebar-header", children: [makeNode("text", text: "Workspace")]),
            makeNode("tab", text: "Inbox", props: ["value": "inbox"]),
        ])
        let footerOnly = makeNode("tabs", props: ["name": "tab"], children: [
            makeNode("tab-sidebar-footer", children: [makeNode("text", text: "Synced")]),
            makeNode("tab", text: "Inbox", props: ["value": "inbox"]),
        ])
        let bottomBarOnly = makeNode("tabs", props: ["name": "tab"], children: [
            makeNode("tab-sidebar-bottom-bar", children: [makeNode("text", text: "Settings")]),
            makeNode("tab", text: "Inbox", props: ["value": "inbox"]),
        ])
        let contentToolbarOnly = makeNode("tabs", props: ["name": "tab"], children: [
            makeNode("content-toolbar", children: [makeNode("button", text: "Filter")]),
            makeNode("tab", text: "Inbox", props: ["value": "inbox"]),
        ])
        let customizationOnly = makeNode("tabs", props: ["name": "tab", "customization": "workspace"], children: [
            makeNode("tab", text: "Inbox", props: ["value": "inbox"]),
        ])
        let invalidCustomization = makeNode("tabs", props: ["name": "tab", "customization": "bad key"], children: [
            makeNode("tab", text: "Inbox", props: ["value": "inbox"]),
        ])
        XCTAssertTrue(TabChrome.extract(from: headerOnly).hasSidebarChrome)
        XCTAssertTrue(TabChrome.extract(from: footerOnly).hasSidebarChrome)
        XCTAssertTrue(TabChrome.extract(from: bottomBarOnly).hasSidebarChrome)
        XCTAssertTrue(TabChrome.extract(from: contentToolbarOnly).hasSidebarChrome)
        XCTAssertTrue(TabChrome.extract(from: customizationOnly).hasSidebarChrome)
        XCTAssertEqual(TabChrome.extract(from: customizationOnly).customizationStorageKey, "instant_record.tab_customization.workspace")
        XCTAssertFalse(TabChrome.extract(from: invalidCustomization).hasSidebarChrome)
        XCTAssertNil(TabChrome.extract(from: invalidCustomization).customizationStorageKey)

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
        XCTAssertNil(chrome.bar)
    }

    func testABarOfTheAppsOwnAsksForRoomAndNeedsSomethingInIt() {
        let bar = makeNode("tab-bar", props: ["room": "64"], children: [makeNode("button", text: "Menu")])
        let inbox = makeNode("tab", text: "Inbox", props: ["value": "inbox"])
        let chrome = TabChrome.extract(from: makeNode("tabs", props: ["name": "tab"], children: [bar, inbox]))
        XCTAssertEqual(chrome.bar, bar)
        XCTAssertFalse(chrome.hasSidebarChrome)
        XCTAssertNil(TabChrome.extract(from: makeNode("tabs", props: ["name": "tab"], children: [makeNode("tab-bar"), inbox])).bar, "an empty bar leaves the system's")

        XCTAssertEqual(TabBarRoom(points: "64").height, 64)
        for nothing in ["", "0", "-8", "nan", "inf", "wide"] { XCTAssertEqual(TabBarRoom(points: nothing).height, 0, nothing) }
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
    func testTogglingTabChromePreservesStackPathAndIdentityWithinStyle() throws {
        func screenJSON(sidebarHeader: Bool, extraSidebarChrome: Bool, bottomAccessory: Bool) -> String {
            var children: [String] = []
            if sidebarHeader {
                children.append(Self.jsonNode("tab-sidebar-header", [Self.jsonNode("text", text: "Mailboxes")]))
            }
            if extraSidebarChrome {
                children += [
                    Self.jsonNode("tab-sidebar-footer", [Self.jsonNode("text", text: "Up to date")]),
                    Self.jsonNode("tab-sidebar-bottom-bar", [Self.jsonNode("text", text: "Account")]),
                ]
            }
            if bottomAccessory {
                children.append(Self.jsonNode("tab-bottom-accessory", [Self.jsonNode("text", text: "Now Playing")]))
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
        engine.serve("home", json: screenJSON(sidebarHeader: false, extraSidebarChrome: false, bottomAccessory: false))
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

        let defaultStyleTokens = inboxBox.tokens
        XCTAssertFalse(defaultStyleTokens.isEmpty, "tab probe should mount")
        let initialOpens = try XCTUnwrap(inboxBox.opens, "tab probe should expose Opens")

        let thread1 = Route("thread", ["id": "1"])
        try XCTUnwrap(initialOpens.push)(thread1)
        pump(host, rounds: 5)
        XCTAssertEqual(inboxBox.tokens, defaultStyleTokens, "pushing a route must keep TabStack identity stable")
        XCTAssertNotNil(host.screens[thread1], "initial pushed route must be tracked")

        // Toggling bottom accessory on an ordinary tab_view keeps default style and preserves TabView/TabStack identity.
        engine.serve("home", json: screenJSON(sidebarHeader: false, extraSidebarChrome: false, bottomAccessory: true))
        host.perform("reload", on: host.root)
        pump(host, rounds: 6)
        XCTAssertEqual(inboxBox.tokens, defaultStyleTokens, "toggling bottom accessory without sidebar chrome must preserve TabView/TabStack identity")

        // Enabling sidebar chrome switches from default style to sidebarAdaptable while preserving pushed stack path & visited routes.
        engine.serve("home", json: screenJSON(sidebarHeader: true, extraSidebarChrome: false, bottomAccessory: true))
        host.perform("reload", on: host.root)
        pump(host, rounds: 8)
        XCTAssertNotNil(host.screens[thread1], "pushed route must stay tracked after enabling sidebar chrome")

        // Toggling additional sidebar slots while sidebarAdaptable stays active preserves TabView/TabStack identity.
        let sidebarStyleTokens = inboxBox.tokens
        engine.serve("home", json: screenJSON(sidebarHeader: true, extraSidebarChrome: true, bottomAccessory: true))
        host.perform("reload", on: host.root)
        pump(host, rounds: 6)
        XCTAssertEqual(inboxBox.tokens, sidebarStyleTokens, "toggling sidebar slots while sidebar style stays active must preserve TabView/TabStack identity")

        // Push a second route onto the same TabStack: if TabStack's path had reset to [],
        // recording [thread2] would evict thread1 instead of keeping [thread1, thread2].
        let thread2 = Route("thread", ["id": "2"])
        try XCTUnwrap(inboxBox.opens?.push)(thread2)
        pump(host, rounds: 5)
        XCTAssertNotNil(host.screens[thread1], "TabStack path must still contain thread1 after sidebar chrome appeared")
        XCTAssertNotNil(host.screens[thread2], "new push must append onto surviving TabStack path")

        // Removing all sidebar chrome switches back to default tab bar style while preserving TabStack path & visited routes.
        engine.serve("home", json: screenJSON(sidebarHeader: false, extraSidebarChrome: false, bottomAccessory: false))
        host.perform("reload", on: host.root)
        pump(host, rounds: 8)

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

    private struct MotionSpaceProbe: View {
        @Environment(\.motionSpace) private var motionSpace
        let capture: (Namespace.ID?) -> Void

        var body: some View {
            Color.clear
                .frame(width: 10, height: 10)
                .onAppear { capture(motionSpace) }
                .task { capture(motionSpace) }
        }
    }

    @MainActor
    func testTabStackSupportsInPlaceReplaceAndFiresOpenActionOnce() throws {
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

        let opens = try XCTUnwrap(inboxOpens, "initial tab should expose Opens")
        let canReplace = try XCTUnwrap(opens.canReplace, "TabStack must expose canReplace")
        let replace = try XCTUnwrap(opens.replace, "TabStack must expose replace")

        // Empty tab stack cannot replace in place.
        XCTAssertFalse(canReplace())
        let thread0 = Route("thread", ["id": "0"])
        engine.calls = []
        replace(thread0)
        pump(host)
        XCTAssertNil(host.screens[thread0], "replace on empty tab stack must be a no-op")
        XCTAssertEqual(engine.calls.filter { $0.contains(" open") }, [])

        // Push two routes, then replace the top route in place.
        let thread1 = Route("thread", ["id": "1"])
        let thread2 = Route("thread", ["id": "2"])
        let thread3 = Route("thread", ["id": "3"])
        try XCTUnwrap(opens.push)(thread1)
        pump(host)
        try XCTUnwrap(opens.push)(thread2)
        pump(host)
        XCTAssertTrue(canReplace())
        XCTAssertNotNil(host.screens[thread1])
        XCTAssertNotNil(host.screens[thread2])

        engine.calls = []
        replace(thread3)
        pump(host)
        XCTAssertEqual([], host.path, "tab replace must stay inside TabStack")
        XCTAssertNotNil(host.screens[thread1], "lower route in tab stack must remain tracked")
        XCTAssertNil(host.screens[thread2], "replaced top route must be evicted")
        XCTAssertNotNil(host.screens[thread3], "replacement top route must be registered and drawn")
        XCTAssertEqual(engine.calls.filter { $0 == "action thread id=3 open" }.count, 1, "\(engine.calls)")

        // Replacing with the same top route is a no-op and does not re-fire open.
        engine.calls = []
        replace(thread3)
        pump(host)
        XCTAssertEqual(engine.calls.filter { $0.contains(" open") }, [], "\(engine.calls)")

        // Deep-linking into a tab that already has pushed routes fires open with from=link exactly once.
        let linked = Route("thread", ["id": "77"])
        engine.calls = []
        host.go(to: linked)
        pump(host)
        XCTAssertEqual([], host.path)
        XCTAssertNotNil(host.screens[linked])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action thread id=77 open") }, ["action thread id=77 open from=link"], "\(engine.calls)")
    }

    @MainActor
    func testRootTabViewPopulatesMotionSpaceNamespacePerTab() throws {
        let engine = TabsEngine()
        let json = Self.jsonNode("screen", props: ["local": "tab inbox"], [
            Self.jsonNode("tabs", props: ["name": "tab"], [
                Self.jsonNode("tab", text: "Inbox", props: ["value": "inbox", "image": "inbox"], [
                    Self.jsonNode("navigation", props: ["title": "Inbox"], [
                        Self.jsonNode("swift", text: "InboxMotionProbe"),
                        Self.jsonNode("text", text: "Linked", props: ["with": "accessibility-linked-group group-a\naccessibility-rotor-entry item-1\naccessibility-rotor Items; item-1: First"]),
                    ]),
                ]),
                Self.jsonNode("tab", text: "Sent", props: ["value": "sent", "image": "paperplane"], [
                    Self.jsonNode("navigation", props: ["title": "Sent"], [
                        Self.jsonNode("swift", text: "SentMotionProbe"),
                    ]),
                ]),
            ]),
        ])
        engine.serve("home", json: json)

        var inboxSpace: Namespace.ID?
        var sentSpace: Namespace.ID?
        var views = Screens()
        views.register("InboxMotionProbe") { _, _ in MotionSpaceProbe { inboxSpace = $0 } }
        views.register("SentMotionProbe") { _, _ in MotionSpaceProbe { sentSpace = $0 } }

        let host = makeHost(engine: engine, views: views)
        host.start()
        host.settle()

        let (window, _) = hostWindow(AppView(host: host))
        defer { window.orderOut(nil) }
        pump(host)

        let firstNamespace = try XCTUnwrap(inboxSpace, "root tab_view screen must provide EnvironmentValues.motionSpace via MotionScreen")

        host.write("sent", to: "tab", on: host.root, moving: false)
        pump(host)

        let secondNamespace = try XCTUnwrap(sentSpace, "second root tab must also provide EnvironmentValues.motionSpace")
        XCTAssertNotEqual(firstNamespace, secondNamespace, "each tab root should own its own MotionScreen namespace")
    }

    @MainActor
    func testRootTabsWithCustomizationRendersAndPreservesIdentityWhenTogglingCustomizationWithinSidebarStyle() throws {
        let keyA = "test-custom-\(UUID().uuidString)"
        let keyB = "test-custom-\(UUID().uuidString)"
        defer {
            UserDefaults.standard.removeObject(forKey: TabCustomizationSpec.storagePrefix + keyA)
            UserDefaults.standard.removeObject(forKey: TabCustomizationSpec.storagePrefix + keyB)
        }

        func screenJSON(customization: String?) -> String {
            var props = ["name": "tab"]
            if let customization { props["customization"] = customization }
            return Self.jsonNode("screen", props: ["local": "tab inbox"], [
                Self.jsonNode("tabs", props: props, [
                    Self.jsonNode("tab-sidebar-header", [Self.jsonNode("text", text: "Mailboxes")]),
                    Self.jsonNode("tab", text: "Inbox", props: ["value": "inbox", "image": "inbox"], [
                        Self.jsonNode("navigation", props: ["title": "Inbox"], [Self.jsonNode("swift", text: "CustomInboxProbe")]),
                    ]),
                    Self.jsonNode("tab", text: "Sent", props: ["value": "sent", "image": "paperplane"], [
                        Self.jsonNode("navigation", props: ["title": "Sent"], [Self.jsonNode("text", text: "Sent body")]),
                    ]),
                ]),
            ])
        }

        let engine = TabsEngine()
        engine.serve("home", json: screenJSON(customization: keyA))

        let inboxBox = TabStateBox()
        var views = Screens()
        views.register("CustomInboxProbe") { _, _ in StatefulTabProbe(box: inboxBox) }

        let host = makeHost(engine: engine, views: views)
        host.start()
        host.settle()

        let (window, hosting) = hostWindow(AppView(host: host), width: 900, height: 700)
        defer { window.orderOut(nil) }
        pump(host, rounds: 5)

        XCTAssertGreaterThan(hosting.fittingSize.width, 0)
        let initialTokens = inboxBox.tokens
        XCTAssertFalse(initialTokens.isEmpty)

        // Switching customization key or disabling it while sidebar chrome stays active must preserve TabStack identity.
        engine.serve("home", json: screenJSON(customization: keyB))
        host.perform("reload", on: host.root)
        pump(host, rounds: 5)
        XCTAssertEqual(inboxBox.tokens, initialTokens)

        engine.serve("home", json: screenJSON(customization: nil))
        host.perform("reload", on: host.root)
        pump(host, rounds: 5)
        XCTAssertEqual(inboxBox.tokens, initialTokens)

        host.write("sent", to: "tab", on: host.root, moving: false)
        pump(host, rounds: 2)
        XCTAssertEqual("sent", host.local("tab", on: host.root))
    }

    @available(macOS 15.4, *)
    private final class DynamicCustomizationModel: ObservableObject {
        @Published var storageKey: String?
        init(storageKey: String?) {
            self.storageKey = storageKey
        }
    }

    @available(macOS 15.4, *)
    private struct DynamicCustomizationHarness: View {
        @ObservedObject var model: DynamicCustomizationModel
        let store: UserDefaults
        let observe: @MainActor (Binding<TabViewCustomization>?) -> Void

        var body: some View {
            TabView {
                Tab("Inbox", systemImage: "tray") {
                    Text("Inbox")
                }
                .customizationID("inbox")

                Tab("Sent", systemImage: "paperplane") {
                    Text("Sent")
                }
                .customizationID("sent")
            }
            .tabViewStyle(.sidebarAdaptable)
            .modifier(TabViewCustomizationModifier(storageKey: model.storageKey, store: store, observe: observe))
        }
    }

    @MainActor
    func testTabViewCustomizationModifierSwitchesStorageKeysDynamicallyInIsolatedStore() throws {
        guard #available(macOS 15.4, *) else {
            throw XCTSkip("Requires macOS 15.4+")
        }

        let suiteName = "instant_record.tests.tab_customization_switch.\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { store.removePersistentDomain(forName: suiteName) }

        let keyA = try XCTUnwrap(TabCustomizationSpec.storageKey("workspace-a"))
        let keyB = try XCTUnwrap(TabCustomizationSpec.storageKey("workspace-b"))

        var seedA = TabViewCustomization()
        seedA[tab: "inbox"].sidebarVisibility = .hidden
        var seedB = TabViewCustomization()
        seedB[tab: "sent"].sidebarVisibility = .hidden

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        store.set(try encoder.encode(seedA), forKey: keyA)
        store.set(try encoder.encode(seedB), forKey: keyB)

        let model = DynamicCustomizationModel(storageKey: keyA)
        var activeBinding: Binding<TabViewCustomization>?
        let harness = DynamicCustomizationHarness(model: model, store: store) { binding in
            activeBinding = binding
        }

        let (window, _) = hostWindow(harness, width: 640, height: 480)
        defer { window.orderOut(nil) }
        for _ in 0..<4 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }

        // 1. Active keyA reads seedA and writes only to keyA.
        let bindingA = try XCTUnwrap(activeBinding, "expected non-nil binding for keyA")
        XCTAssertEqual(bindingA.wrappedValue, seedA, "active keyA must read seedA from isolated store")

        var updatedA = seedA
        updatedA[tab: "sent"].sidebarVisibility = .hidden
        bindingA.wrappedValue = updatedA
        for _ in 0..<3 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }

        let storedA1 = try decoder.decode(TabViewCustomization.self, from: try XCTUnwrap(store.data(forKey: keyA)))
        let storedB1 = try decoder.decode(TabViewCustomization.self, from: try XCTUnwrap(store.data(forKey: keyB)))
        XCTAssertEqual(storedA1, updatedA, "write while keyA is active must persist to keyA")
        XCTAssertEqual(storedB1, seedB, "write while keyA is active must not modify keyB")

        // 2. Switching dynamically to keyB reads seedB and writes only to keyB.
        model.storageKey = keyB
        for _ in 0..<4 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }

        let bindingB = try XCTUnwrap(activeBinding, "expected non-nil binding for keyB")
        XCTAssertEqual(bindingB.wrappedValue, seedB, "switching to keyB must read seedB, not keyA's value")

        var updatedB = TabViewCustomization()
        updatedB[tab: "inbox"].sidebarVisibility = .visible
        bindingB.wrappedValue = updatedB
        for _ in 0..<3 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }

        let storedA2 = try decoder.decode(TabViewCustomization.self, from: try XCTUnwrap(store.data(forKey: keyA)))
        let storedB2 = try decoder.decode(TabViewCustomization.self, from: try XCTUnwrap(store.data(forKey: keyB)))
        XCTAssertEqual(storedA2, updatedA, "write while keyB is active must not modify keyA")
        XCTAssertEqual(storedB2, updatedB, "write while keyB is active must persist to keyB")

        // 3. Disabling customization (nil) exposes nil binding and never touches sentinel or active keys.
        model.storageKey = nil
        for _ in 0..<4 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertNil(activeBinding, "disabled storageKey must pass nil binding")
        XCTAssertNil(store.object(forKey: TabCustomizationSpec.disabledSentinelKey), "disabled sentinel key must remain unwritten")

        // 4. Switching back to keyA reads updatedA.
        model.storageKey = keyA
        for _ in 0..<4 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let bindingARevisited = try XCTUnwrap(activeBinding, "expected non-nil binding when switching back to keyA")
        XCTAssertEqual(bindingARevisited.wrappedValue, updatedA, "switching back to keyA must read updatedA")
    }
    #endif
}
