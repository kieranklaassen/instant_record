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
        id: String = "",
        text: String = "",
        props: [String: String] = [:],
        _ children: [String] = []
    ) -> String {
        let encodedProps = String(decoding: (try? JSONSerialization.data(withJSONObject: props, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
        let quoted = [kind, id, text].map {
            String(decoding: (try? JSONSerialization.data(withJSONObject: [$0])) ?? Data(), as: UTF8.self).dropFirst().dropLast()
        }
        return "{\"kind\":\(quoted[0]),\"id\":\(quoted[1]),\"text\":\(quoted[2]),\"action\":\"\",\"params\":{},\"args\":{},\"props\":\(encodedProps),\"children\":[\(children.joined(separator: ","))]}"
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

    @MainActor
    func testRootTabsShownSelectsFirstMatchingTabOrFallsBackToFirst() {
        let items = RootTabs.keyed([
            makeNode("tab", id: "first-inbox", text: "Inbox", props: ["value": "inbox"]),
            makeNode("tab", id: "dup-inbox", text: "Inbox Copy", props: ["value": "inbox"]),
            makeNode("tab", text: "Sent", props: ["value": "sent"]),
        ])

        XCTAssertEqual(RootTabs.shown(in: items, selecting: "sent")?.key, "sent")
        XCTAssertEqual(RootTabs.shown(in: items, selecting: "")?.key, "first-inbox")
        XCTAssertEqual(RootTabs.shown(in: items, selecting: "removed")?.key, "first-inbox")
        XCTAssertEqual(RootTabs.shown(in: items, selecting: "inbox")?.key, "first-inbox")
        XCTAssertNil(RootTabs.shown(in: [], selecting: "inbox"))

        let withValuelessLaterTab = RootTabs.keyed([
            makeNode("tab", id: "first", text: "First", props: ["value": "first"]),
            makeNode("tab", id: "no-value", text: "Empty Value"),
        ])
        XCTAssertEqual(RootTabs.shown(in: withValuelessLaterTab, selecting: "")?.key, "first")
        XCTAssertEqual(RootTabs.slots(in: withValuelessLaterTab, selecting: "").map(\.shown), [true, false])
    }

    @MainActor
    func testRootTabsSlotsMarksOnlyResolvedShownTabKey() {
        let explicitDuplicates = RootTabs.keyed([
            makeNode("tab", id: "first-dup", text: "First", props: ["value": "dup"]),
            makeNode("tab", id: "second-dup", text: "Second", props: ["value": "dup"]),
            makeNode("tab", text: "Sent", props: ["value": "sent"]),
        ])
        XCTAssertEqual(RootTabs.slots(in: explicitDuplicates, selecting: "dup").map(\.shown), [true, false, false])
        XCTAssertEqual(RootTabs.slots(in: explicitDuplicates, selecting: "").map(\.shown), [true, false, false])
        XCTAssertEqual(RootTabs.slots(in: explicitDuplicates, selecting: "removed").map(\.shown), [true, false, false])
        XCTAssertEqual(RootTabs.slots(in: explicitDuplicates, selecting: "sent").map(\.shown), [false, false, true])

        let implicitDuplicates = RootTabs.keyed([
            makeNode("tab", text: "Dup 1", props: ["value": "dup"]),
            makeNode("tab", text: "Dup 2", props: ["value": "dup"]),
        ])
        XCTAssertEqual(RootTabs.slots(in: implicitDuplicates, selecting: "dup").map(\.shown), [true, false])
        XCTAssertEqual(RootTabs.slots(in: [], selecting: "dup").map(\.shown), [])
    }

    @MainActor
    func testRootTabsSelectionBindingTranslatesKeysToValuesAndIgnoresUnknownKeys() {
        let engine = TabsEngine()
        engine.serve("home", json: Self.jsonNode("screen", [Self.jsonNode("text", text: "Root")]))
        let host = makeHost(engine: engine)
        host.start()
        host.settle()

        let route = host.root
        let items = RootTabs.keyed([
            makeNode("tab", id: "tab-inbox", text: "Inbox", props: ["value": "inbox"]),
            makeNode("tab", id: "tab-sent", text: "Sent", props: ["value": "sent"]),
            makeNode("tab", text: "Dup 1", props: ["value": "dup"]),
            makeNode("tab", text: "Dup 2", props: ["value": "dup"]),
        ])

        let selection = RootTabs.selection(for: items, name: "tab", on: route, host: host)

        // Empty local selection falls back to the first tab's key without mutating host.local.
        XCTAssertEqual(selection.wrappedValue, "tab-inbox")
        XCTAssertEqual(host.local("tab", on: route), "")

        // Selecting a tab whose key differs from its value writes prop("value").
        selection.wrappedValue = "tab-sent"
        XCTAssertEqual(host.local("tab", on: route), "sent")
        XCTAssertEqual(selection.wrappedValue, "tab-sent")

        // Selecting a disambiguated duplicate-value key writes the underlying value.
        selection.wrappedValue = "dup#2"
        XCTAssertEqual(host.local("tab", on: route), "dup")
        XCTAssertEqual(selection.wrappedValue, "dup")

        // Selecting an unknown key is ignored and leaves host.local unchanged.
        selection.wrappedValue = "nonexistent-tab-key"
        XCTAssertEqual(host.local("tab", on: route), "dup")

        // Empty items list returns "" and ignores writes safely.
        let emptySelection = RootTabs.selection(for: [], name: "tab", on: route, host: host)
        XCTAssertEqual(emptySelection.wrappedValue, "")
        emptySelection.wrappedValue = "tab-inbox"
        XCTAssertEqual(host.local("tab", on: route), "dup")
    }

    func testABarOfTheAppsOwnAsksForRoomAndNeedsSomethingInIt() {
        let firstBar = makeNode("tab-bar", props: ["room": "48"], children: [makeNode("button", text: "Old")])
        let finalBar = makeNode("tab-bar", props: ["room": "72"], children: [makeNode("button", text: "New")])
        let emptyBarWithRoom = makeNode("tab-bar", props: ["room": "99"])
        let inbox = makeNode("tab", text: "Inbox", props: ["value": "inbox"])

        let omitted = TabChrome.extract(from: makeNode("tabs", props: ["name": "tab"], children: [inbox]))
        XCTAssertNil(omitted.bar)
        XCTAssertFalse(omitted.hasSidebarChrome)

        let proplessEmpty = TabChrome.extract(from: makeNode("tabs", props: ["name": "tab"], children: [makeNode("tab-bar"), inbox]))
        XCTAssertNil(proplessEmpty.bar, "an empty bar leaves the system's")
        XCTAssertFalse(proplessEmpty.hasSidebarChrome)

        let onlyEmpty = TabChrome.extract(from: makeNode("tabs", props: ["name": "tab"], children: [emptyBarWithRoom, inbox]))
        XCTAssertNil(onlyEmpty.bar)
        XCTAssertFalse(onlyEmpty.hasSidebarChrome)

        let multipleBars = TabChrome.extract(from: makeNode("tabs", props: ["name": "tab"], children: [firstBar, finalBar, emptyBarWithRoom, inbox]))
        XCTAssertEqual(multipleBars.bar, finalBar)
        XCTAssertFalse(multipleBars.hasSidebarChrome, "tab-bar alone must not opt into sidebarAdaptable")

        XCTAssertEqual(TabBarRoom(points: "64").height, 64)
        XCTAssertEqual(TabBarRoom(points: "48.5").height, 48.5)
        for nothing in ["", " ", "0", "-0", "-1", "-8", "-8.5", "nan", "NaN", "inf", "-inf", "infinity", "wide"] {
            XCTAssertEqual(TabBarRoom(points: nothing).height, 0, "expected 0 for \(nothing.debugDescription)")
        }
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

    @MainActor
    func testDeepLinkRoutesIntoFallbackFirstTabWhenLocalTabValueIsEmptyOrRemoved() throws {
        func screenJSON(local: String?, tabs: [(title: String, value: String)]) -> String {
            var screenProps: [String: String] = [:]
            if let local { screenProps["local"] = local }
            let tabNodes = tabs.map { tab in
                Self.jsonNode("tab", text: tab.title, props: ["value": tab.value, "image": "inbox"], [
                    Self.jsonNode("navigation", props: ["title": tab.title], [Self.jsonNode("text", text: "\(tab.title) body")]),
                ])
            }
            return Self.jsonNode("screen", props: screenProps, [
                Self.jsonNode("tabs", props: ["name": "tab"], tabNodes),
            ])
        }

        // Case 1: local tab value is empty (undeclared) — deep link must land in the fallback first tab, not the second.
        let emptyEngine = TabsEngine()
        emptyEngine.serve("home", json: screenJSON(local: nil, tabs: [
            ("Inbox", "inbox"),
            ("Sent", "sent"),
        ]))
        let emptyHost = makeHost(engine: emptyEngine)
        emptyHost.start()
        emptyHost.settle()
        XCTAssertEqual("", emptyHost.local("tab", on: emptyHost.root))

        let (emptyWindow, _) = hostWindow(AppView(host: emptyHost))
        defer { emptyWindow.orderOut(nil) }
        pump(emptyHost)

        let linkedFromEmpty = Route("thread", ["id": "201"])
        emptyEngine.calls = []
        emptyHost.go(to: linkedFromEmpty)
        pump(emptyHost)

        XCTAssertEqual([], emptyHost.path, "fallback first tab must absorb host.path when local value is empty")
        XCTAssertNotNil(emptyHost.screens[linkedFromEmpty], "deep-linked route must be tracked on fallback first tab")
        XCTAssertEqual(emptyEngine.calls.filter { $0.hasPrefix("action thread id=201 open") }, ["action thread id=201 open from=link"])

        // Removing the non-shown second tab must keep the deep-linked route alive (proving it landed in Inbox, not Sent).
        emptyEngine.serve("home", json: screenJSON(local: nil, tabs: [
            ("Inbox", "inbox"),
        ]))
        emptyHost.perform("reload", on: emptyHost.root)
        pump(emptyHost, rounds: 6)
        XCTAssertNotNil(emptyHost.screens[linkedFromEmpty], "route must live in the fallback first tab, not the non-shown second tab")

        // Case 2: local tab value names a removed/unknown tab — deep link must land in the fallback first tab.
        let staleEngine = TabsEngine()
        staleEngine.serve("home", json: screenJSON(local: "tab archive", tabs: [
            ("Inbox", "inbox"),
            ("Drafts", "drafts"),
        ]))
        let staleHost = makeHost(engine: staleEngine)
        staleHost.start()
        staleHost.settle()
        XCTAssertEqual("archive", staleHost.local("tab", on: staleHost.root))

        let (staleWindow, _) = hostWindow(AppView(host: staleHost))
        defer { staleWindow.orderOut(nil) }
        pump(staleHost)

        let linkedFromStale = Route("thread", ["id": "202"])
        staleEngine.calls = []
        staleHost.go(to: linkedFromStale)
        pump(staleHost)

        XCTAssertEqual([], staleHost.path, "fallback first tab must absorb host.path when local value names a removed tab")
        XCTAssertNotNil(staleHost.screens[linkedFromStale], "deep-linked route must be tracked on fallback first tab")
        XCTAssertEqual(staleEngine.calls.filter { $0.hasPrefix("action thread id=202 open") }, ["action thread id=202 open from=link"])

        // Removing the non-shown second tab preserves the route; removing the first tab evicts it.
        staleEngine.serve("home", json: screenJSON(local: "tab archive", tabs: [
            ("Inbox", "inbox"),
        ]))
        staleHost.perform("reload", on: staleHost.root)
        pump(staleHost, rounds: 6)
        XCTAssertNotNil(staleHost.screens[linkedFromStale], "removing non-shown tab must not evict fallback tab route")

        staleEngine.serve("home", json: screenJSON(local: "tab archive", tabs: [
            ("Drafts", "drafts"),
        ]))
        staleHost.perform("reload", on: staleHost.root)
        pump(staleHost, rounds: 6)
        XCTAssertNil(staleHost.screens[linkedFromStale], "removing fallback first tab must evict its deep-linked route")

        // Case 3: removing the currently selected tab at runtime falls back to the first surviving tab for deep links.
        let runtimeEngine = TabsEngine()
        runtimeEngine.serve("home", json: screenJSON(local: "tab sent", tabs: [
            ("Inbox", "inbox"),
            ("Sent", "sent"),
            ("Drafts", "drafts"),
        ]))
        let runtimeHost = makeHost(engine: runtimeEngine)
        runtimeHost.start()
        runtimeHost.settle()

        let (runtimeWindow, _) = hostWindow(AppView(host: runtimeHost))
        defer { runtimeWindow.orderOut(nil) }
        pump(runtimeHost)

        runtimeEngine.serve("home", json: screenJSON(local: "tab sent", tabs: [
            ("Inbox", "inbox"),
            ("Drafts", "drafts"),
        ]))
        runtimeHost.perform("reload", on: runtimeHost.root)
        pump(runtimeHost, rounds: 6)

        let linkedAfterRemoval = Route("thread", ["id": "203"])
        runtimeEngine.calls = []
        runtimeHost.go(to: linkedAfterRemoval)
        pump(runtimeHost)

        XCTAssertEqual([], runtimeHost.path, "removing the active tab must route subsequent deep links to the fallback first tab")
        XCTAssertNotNil(runtimeHost.screens[linkedAfterRemoval])
        XCTAssertEqual(runtimeEngine.calls.filter { $0.hasPrefix("action thread id=203 open") }, ["action thread id=203 open from=link"])

        // Confirm ownership belongs to the fallback Inbox tab rather than a lingering removed Sent tab.
        runtimeEngine.serve("home", json: screenJSON(local: "tab sent", tabs: [
            ("Inbox", "inbox"),
        ]))
        runtimeHost.perform("reload", on: runtimeHost.root)
        pump(runtimeHost, rounds: 6)
        XCTAssertNotNil(runtimeHost.screens[linkedAfterRemoval], "removing non-shown Drafts tab must not evict fallback Inbox route")

        runtimeEngine.serve("home", json: screenJSON(local: "tab sent", tabs: [
            ("Drafts", "drafts"),
        ]))
        runtimeHost.perform("reload", on: runtimeHost.root)
        pump(runtimeHost, rounds: 6)
        XCTAssertNil(runtimeHost.screens[linkedAfterRemoval], "removing fallback Inbox tab must evict its deep-linked route")
    }

    @MainActor
    func testDeepLinkWithDuplicateTabValuesRoutesOnlyToFirstMatchingTab() throws {
        // Sub-case A: mount both duplicate-value TabStacks simultaneously in
        // separate windows driven by RootTabs.slots(in:selecting:), mounting
        // second-dup first with an existing route. If both tabs were marked
        // shown, the live second-dup stack would steal host.path.
        do {
            let engine = TabsEngine()
            engine.serve("home", json: Self.jsonNode("screen", [Self.jsonNode("text", text: "Root")]))
            let host = makeHost(engine: engine)
            host.start()
            host.settle()

            let firstTab = makeNode("tab", id: "first-dup", text: "First", props: ["value": "dup", "image": "inbox"], children: [
                makeNode("navigation", props: ["title": "First"], children: [makeNode("text", text: "First body")]),
            ])
            let secondTab = makeNode("tab", id: "second-dup", text: "Second", props: ["value": "dup", "image": "paperplane"], children: [
                makeNode("navigation", props: ["title": "Second"], children: [makeNode("text", text: "Second body")]),
            ])
            let items = RootTabs.keyed([firstTab, secondTab])
            let slots = RootTabs.slots(in: items, selecting: "dup")
            let firstSlot = try XCTUnwrap(slots.first { $0.keyed.key == "first-dup" })
            let secondSlot = try XCTUnwrap(slots.first { $0.keyed.key == "second-dup" })

            let existing = Route("thread", ["id": "301"])
            let firstToken = TabTokens.Entry()
            let secondToken = TabTokens.Entry()
            secondToken.path = [existing]

            let (secondWindow, _) = hostWindow(TabStack(tab: secondSlot.keyed.node, host: host, token: secondToken, shown: secondSlot.shown))
            defer { secondWindow.orderOut(nil) }
            let (firstWindow, _) = hostWindow(TabStack(tab: firstSlot.keyed.node, host: host, token: firstToken, shown: firstSlot.shown))
            defer { firstWindow.orderOut(nil) }
            pump(host)

            let linked = Route("thread", ["id": "303"])
            engine.calls = []
            host.go(to: linked)
            pump(host)

            XCTAssertEqual(host.path, [])
            XCTAssertEqual(firstToken.path, [linked], "first matching duplicate-value tab must claim the deep link")
            XCTAssertEqual(secondToken.path, [existing], "simultaneously mounted second duplicate-value tab must not claim the deep link")
            XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action thread id=303 open") }, ["action thread id=303 open from=link"])
        }

        func dupTabsJSON(includeFirst: Bool, includeSecond: Bool) -> String {
            var tabs: [String] = []
            if includeFirst {
                tabs.append(Self.jsonNode("tab", id: "first-dup", text: "First", props: ["value": "dup", "image": "inbox"], [
                    Self.jsonNode("navigation", props: ["title": "First"], [Self.jsonNode("text", text: "First body")]),
                ]))
            }
            if includeSecond {
                tabs.append(Self.jsonNode("tab", id: "second-dup", text: "Second", props: ["value": "dup", "image": "paperplane"], [
                    Self.jsonNode("navigation", props: ["title": "Second"], [Self.jsonNode("text", text: "Second body")]),
                ]))
            }
            return Self.jsonNode("screen", props: ["local": "tab dup"], [
                Self.jsonNode("tabs", props: ["name": "tab"], tabs),
            ])
        }

        // Sub-case B: starting with both duplicate-value tabs in RootTabs, removing
        // the second tab keeps the deep-linked route owned by the first tab alive.
        do {
            let engine = TabsEngine()
            engine.serve("home", json: dupTabsJSON(includeFirst: true, includeSecond: true))
            let host = makeHost(engine: engine)
            host.start()
            host.settle()

            let (window, _) = hostWindow(AppView(host: host))
            defer { window.orderOut(nil) }
            pump(host)

            let linked = Route("thread", ["id": "304"])
            engine.calls = []
            host.go(to: linked)
            pump(host)

            XCTAssertEqual([], host.path)
            XCTAssertNotNil(host.screens[linked])

            engine.serve("home", json: dupTabsJSON(includeFirst: true, includeSecond: false))
            host.perform("reload", on: host.root)
            pump(host, rounds: 6)
            XCTAssertNotNil(host.screens[linked], "deep link must belong to the first matching tab")
        }
    }

    @MainActor
    private final class ShownToggle: ObservableObject {
        @Published var isShown = false
    }

    private struct ToggleableTabStackHost: View {
        let tab: Node
        let host: AppHost
        let token: TabTokens.Entry
        @ObservedObject var toggle: ShownToggle

        var body: some View {
            TabStack(tab: tab, host: host, token: token, shown: toggle.isShown)
        }
    }

    @MainActor
    func testTabStackAbsorbsPendingHostPathWhenShownBecomesTrue() throws {
        let engine = TabsEngine()
        engine.serve("home", json: Self.jsonNode("screen", [Self.jsonNode("text", text: "Root")]))
        let host = makeHost(engine: engine)
        host.start()
        host.settle()

        let tab = makeNode("tab", text: "Inbox", props: ["value": "inbox"], children: [
            makeNode("navigation", props: ["title": "Inbox"], children: [makeNode("text", text: "Inbox body")]),
        ])
        let token = TabTokens.Entry()
        let toggle = ShownToggle()

        let linked = Route("thread", ["id": "404"])
        host.go(to: linked)
        XCTAssertEqual(host.path, [linked])

        let (window, _) = hostWindow(ToggleableTabStackHost(tab: tab, host: host, token: token, toggle: toggle))
        defer { window.orderOut(nil) }
        pump(host)

        XCTAssertEqual(host.path, [linked], "unshown TabStack must leave pending host.path unconsumed")
        XCTAssertTrue(token.path.isEmpty)

        engine.calls = []
        toggle.isShown = true
        pump(host, rounds: 6)

        XCTAssertEqual(host.path, [], "becoming shown must absorb pending host.path")
        XCTAssertEqual(token.path, [linked])
        XCTAssertNotNil(host.screens[linked])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action thread id=404 open") }, [], "absorbing pending host.path on shown transition must not re-fire open")
    }

    private struct ShownTabBarProbe: View {
        @Environment(\.shownTab) private var shownTab
        let onAppear: (String) -> Void
        let onChange: (String) -> Void
        let onDisappear: () -> Void

        var body: some View {
            Color.clear
                .frame(width: 10, height: 10)
                .onAppear { onAppear(shownTab) }
                .onChange(of: shownTab) { _, now in onChange(now) }
                .onDisappear { onDisappear() }
        }
    }

    private struct OwnTabBarRoomProbe: View {
        @Environment(\.ownTabBar) private var ownTabBar
        let capture: (TabBarRoom?) -> Void

        var body: some View {
            Color.clear
                .frame(width: 10, height: 10)
                .onAppear { capture(ownTabBar) }
                .onChange(of: ownTabBar) { _, now in capture(now) }
        }
    }

    @MainActor
    private func pumpUntil(_ host: AppHost, maxRounds: Int = 40, condition: () -> Bool) {
        for _ in 0..<maxRounds {
            if condition() { return }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            host.settle()
        }
    }

    @MainActor
    func testOwnTabBarPropagatesEnvironmentAndHidesWhileActiveTabHasPushedRoute() throws {
        func screenJSON(local: String?, includeBar: Bool) -> String {
            var screenProps: [String: String] = [:]
            if let local { screenProps["local"] = local }
            var children: [String] = []
            if includeBar {
                children.append(Self.jsonNode("tab-bar", props: ["room": "64"], [
                    Self.jsonNode("swift", text: "ShownTabBarProbe"),
                ]))
            }
            children += [
                Self.jsonNode("tab", text: "Inbox", props: ["value": "inbox", "image": "inbox"], [
                    Self.jsonNode("navigation", props: ["title": "Inbox"], [
                        Self.jsonNode("swift", text: "InboxRoomProbe"),
                        Self.jsonNode("swift", text: "InboxOpensProbe"),
                    ]),
                ]),
                Self.jsonNode("tab", text: "Sent", props: ["value": "sent", "image": "paperplane"], [
                    Self.jsonNode("navigation", props: ["title": "Sent"], [
                        Self.jsonNode("swift", text: "SentOpensProbe"),
                    ]),
                ]),
            ]
            return Self.jsonNode("screen", props: screenProps, [
                Self.jsonNode("tabs", props: ["name": "tab"], children),
            ])
        }

        let engine = TabsEngine()
        engine.serve("home", json: screenJSON(local: nil, includeBar: true))

        var visibleCount = 0
        var observedShownTabs: [String] = []
        var observedRoom: TabBarRoom?
        var inboxOpens: Opens?
        var sentOpens: Opens?

        var views = Screens()
        views.register("ShownTabBarProbe") { _, _ in
            ShownTabBarProbe(
                onAppear: { tab in
                    visibleCount += 1
                    observedShownTabs.append(tab)
                },
                onChange: { tab in
                    observedShownTabs.append(tab)
                },
                onDisappear: {
                    visibleCount -= 1
                }
            )
        }
        views.register("InboxRoomProbe") { _, _ in
            OwnTabBarRoomProbe { observedRoom = $0 }
        }
        views.register("InboxOpensProbe") { _, _ in OpensProbe { inboxOpens = $0 } }
        views.register("SentOpensProbe") { _, _ in OpensProbe { sentOpens = $0 } }

        let host = makeHost(engine: engine, views: views)
        host.start()
        host.settle()

        let (window, _) = hostWindow(AppView(host: host))
        defer { window.orderOut(nil) }
        pumpUntil(host) { visibleCount > 0 && inboxOpens != nil && observedRoom != nil }

        // Empty local falls back to first tab ("inbox"); custom tab bar is visible and room is propagated.
        XCTAssertEqual(visibleCount, 1, "custom tab_bar should be visible when active tab path is empty")
        XCTAssertEqual(observedShownTabs.last, "inbox")
        XCTAssertEqual(observedRoom, TabBarRoom(points: "64"))

        // Switching to "sent" updates shownTab environment while keeping custom tab_bar visible.
        host.write("sent", to: "tab", on: host.root, moving: false)
        pumpUntil(host) { observedShownTabs.last == "sent" && sentOpens != nil }
        XCTAssertEqual(visibleCount, 1)
        XCTAssertEqual(observedShownTabs.last, "sent")

        // Pushing a route onto "sent" makes token.path non-empty and hides OwnTabBar.
        let thread1 = Route("thread", ["id": "401"])
        try XCTUnwrap(sentOpens?.push)(thread1)
        pumpUntil(host) { visibleCount == 0 }
        XCTAssertEqual(visibleCount, 0, "pushing a route onto the active tab must hide custom tab_bar")
        XCTAssertNotNil(host.screens[thread1])

        // Switching back to "inbox" (empty path) shows OwnTabBar again with shownTab == "inbox".
        host.write("inbox", to: "tab", on: host.root, moving: false)
        pumpUntil(host) { visibleCount == 1 && observedShownTabs.last == "inbox" }
        XCTAssertEqual(visibleCount, 1, "switching to a tab at its root page must show custom tab_bar")
        XCTAssertEqual(observedShownTabs.last, "inbox")

        // Switching back to "sent" (still has pushed route) hides OwnTabBar again.
        host.write("sent", to: "tab", on: host.root, moving: false)
        pumpUntil(host) { visibleCount == 0 }
        XCTAssertEqual(visibleCount, 0, "returning to a tab with a pushed route must keep custom tab_bar hidden")

        // Removing tab-bar clears ownTabBar environment back to nil.
        host.write("inbox", to: "tab", on: host.root, moving: false)
        engine.serve("home", json: screenJSON(local: "tab inbox", includeBar: false))
        host.perform("reload", on: host.root)
        pumpUntil(host) { observedRoom == nil }
        XCTAssertNil(observedRoom)
    }

    @MainActor
    func testEmptyTabsScreenRendersSafelyWithoutDroppingHostPath() {
        let engine = TabsEngine()
        engine.serve("home", json: Self.jsonNode("screen", [
            Self.jsonNode("tabs", props: ["name": "tab"], [
                Self.jsonNode("tab-bar", props: ["room": "64"], [
                    Self.jsonNode("swift", text: "EmptyTabsBarProbe"),
                ]),
            ]),
        ]))

        var barAppeared = false
        var views = Screens()
        views.register("EmptyTabsBarProbe") { _, _ -> AnyView in
            barAppeared = true
            return AnyView(Text("Bar"))
        }

        let host = makeHost(engine: engine, views: views)
        host.start()
        host.settle()

        let linked = Route("thread", ["id": "501"])
        host.go(to: linked)

        let (window, _) = hostWindow(AppView(host: host))
        defer { window.orderOut(nil) }
        pump(host)

        XCTAssertFalse(barAppeared, "custom tab_bar must not render when there are no tabs")
        XCTAssertEqual(host.path, [linked], "with no tabs present, host.path must remain unconsumed")
    }

    @MainActor
    func testRootTabsWithExplicitIDDiffersFromValueAlignsTabViewSelection() {
        let engine = TabsEngine()
        engine.serve("home", json: Self.jsonNode("screen", props: ["local": "tab sent"], [
            Self.jsonNode("tabs", props: ["name": "tab"], [
                Self.jsonNode("tab", id: "tab-inbox", text: "Inbox", props: ["value": "inbox", "image": "tray"], [
                    Self.jsonNode("swift", text: "ExplicitInboxProbe"),
                ]),
                Self.jsonNode("tab", id: "tab-sent", text: "Sent", props: ["value": "sent", "image": "paperplane"], [
                    Self.jsonNode("swift", text: "ExplicitSentProbe"),
                ]),
            ]),
        ]))

        var rendered: [String] = []
        var views = Screens()
        views.register("ExplicitInboxProbe") { _, _ -> AnyView in
            AnyView(Text("inbox").onAppear { rendered.append("inbox") })
        }
        views.register("ExplicitSentProbe") { _, _ -> AnyView in
            AnyView(Text("sent").onAppear { rendered.append("sent") })
        }

        let host = makeHost(engine: engine, views: views)
        host.start()
        host.settle()

        let (window, _) = hostWindow(AppView(host: host))
        defer { window.orderOut(nil) }
        pumpUntil(host) { rendered.contains("sent") }

        XCTAssertTrue(rendered.contains("sent"), "TabView must display the tab whose id differs from its value when selected")

        host.write("inbox", to: "tab", on: host.root, moving: false)
        pumpUntil(host) { rendered.contains("inbox") }

        XCTAssertTrue(rendered.contains("inbox"), "switching local value must display the matching explicit-id tab")
    }

    @MainActor
    func testTabStackOpensDoesNotRetainHostAcrossTeardown() async throws {
        let gate = ReplaceAnnouncementGate()
        defer { gate.reset() }
        gate.install()

        weak var weakHost: AppHost?
        var retainedOpens: Opens?
        let blockEntered = DispatchSemaphore(value: 0)
        let releaseBlock = DispatchSemaphore(value: 0)
        defer { releaseBlock.signal() }

        do {
            let engine = TabsEngine()
            engine.serve("home", json: Self.tabsScreenJSON(inboxProbe: "TabRetainProbe"))
            let box = TabStateBox()
            var views = Screens()
            views.register("TabRetainProbe") { _, _ in StatefulTabProbe(box: box) }

            let host = makeHost(engine: engine, views: views)
            weakHost = host
            host.start()
            await drainHost(host)

            let (window, hosting) = hostInWindow(AppView(host: host), width: 390, height: 700)
            if box.opens == nil { flushMainRunLoop() }
            let opens = try XCTUnwrap(box.opens, "TabStack must expose \\.opens environment")
            retainedOpens = opens

            opens.push?(Route("thread", ["id": "1"]))
            flushMainRunLoop()
            await drainHost(host)
            XCTAssertEqual(opens.canReplace?(), true, "live TabStack with pushed route must allow replace")

            tearDownHostedWindow(window, hosting: hosting)
            flushMainRunLoop()
            await drainHost(host)

            let replace = try XCTUnwrap(opens.replace)
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)
            host.ready(Route("tabstack_retain_target"), patience: 10) {
                replace(Route("thread", ["id": "99"]))
            }
        }

        flushMainRunLoop()
        await gate.drainMainActor()

        XCTAssertNil(weakHost, "TabStack Opens closures must not retain AppHost")

        let opens = try XCTUnwrap(retainedOpens)
        XCTAssertEqual(opens.canReplace?(), false, "TabStack canReplace must return false after teardown")
        opens.replace?(Route("thread", ["id": "100"]))
        await gate.drainMainActor()
        XCTAssertEqual(gate.waitCalls, 0, "deallocated TabStack replace must be a silent no-op")
    }

    @MainActor
    func testRootTabsLocalWriteAndOwnTabBarSwitchCancelInFlightReadyWithoutCancellingSameTabOrUnrelatedWrites() async throws {
        let gate = ReplaceAnnouncementGate()
        defer { gate.reset() }
        gate.install()

        let engine = TabsEngine()
        let json = Self.jsonNode("screen", props: ["local": "tab inbox"], [
            Self.jsonNode("tabs", props: ["name": "tab"], [
                Self.jsonNode("tab-bar", props: ["room": "56"], [
                    Self.jsonNode("button", text: "Inbox", props: ["action": "local:set tab inbox"]),
                    Self.jsonNode("button", text: "Sent", props: ["action": "local:set tab sent"]),
                ]),
                Self.jsonNode("tab", text: "Inbox", props: ["value": "inbox", "image": "inbox"], [
                    Self.jsonNode("navigation", props: ["title": "Inbox"], [Self.jsonNode("swift", text: "InboxProbe")]),
                ]),
                Self.jsonNode("tab", text: "Sent", props: ["value": "sent", "image": "paperplane"], [
                    Self.jsonNode("navigation", props: ["title": "Sent"], [Self.jsonNode("swift", text: "SentProbe")]),
                ]),
            ]),
        ])
        engine.serve("home", json: json)

        var inboxOpens: Opens?
        var sentOpens: Opens?
        var views = Screens()
        views.register("InboxProbe") { _, _ in OpensProbe { inboxOpens = $0 } }
        views.register("SentProbe") { _, _ in OpensProbe { sentOpens = $0 } }

        let host = makeHost(engine: engine, views: views)
        let readyClock = ManualReadyClock()
        readyClock.install(on: host)
        host.start()
        await drainHost(host)

        let (window, hosting) = hostInWindow(AppView(host: host), width: 390, height: 700, fixedHeight: true)
        defer { tearDownHostedWindow(window, hosting: hosting) }
        pumpUntil(host) { inboxOpens != nil }

        let firstOpens = try XCTUnwrap(inboxOpens, "initial tab should provide Opens")
        let thread1 = Route("thread", ["id": "1"])
        try XCTUnwrap(firstOpens.push)(thread1)
        flushMainRunLoop()
        await drainHost(host)
        XCTAssertNotNil(host.screens[thread1])

        // 1. Switching tabs via OwnTabBar / local:set cancels in-flight ready() so neither completion nor timeout
        //    mutates Tab A's background stack or posts a VoiceOver announcement.
        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            engine.calls = []
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let thread2 = Route("thread", ["id": "2"])
            let beforeTimers = readyClock.entries.count
            ItemNodeView.replace(thread2, opens: firstOpens, host: host)
            XCTAssertEqual(readyClock.entries.count, beforeTimers + 1)
            let timer = readyClock.entries[beforeTimers]

            // Unrelated local write and re-selecting the already shown tab must NOT cancel ready().
            host.perform("local:set filter unread", on: host.root)
            host.perform("local:set tab inbox", on: host.root)
            XCTAssertFalse(timer.cancelled, "unrelated local write and same-tab re-selection must not cancel ready()")
            XCTAssertEqual(host.coming.route, thread2)

            // Switch to Sent via OwnTabBar local action.
            host.perform("local:set tab sent", on: host.root)
            XCTAssertTrue(timer.cancelled, "switching tabs via OwnTabBar local write must cancel coming timer")
            XCTAssertNil(host.coming.route)

            timer.fireUnconditionally()
            releaseBlock.signal()
            pump(host)
            await drainHost(host)
            await gate.drainMainActor()

            XCTAssertNotNil(host.screens[thread1], "Tab A's stack must keep thread1")
            XCTAssertNil(host.screens[thread2], "cancelled replacement must not be cached or placed into background Tab A")
            XCTAssertEqual(gate.waitCalls, 0, "cancelled replacement must not post VoiceOver announcement")
            XCTAssertFalse(engine.calls.contains { $0.contains("thread id=2") }, "\(engine.calls)")
        }

        // 2. Starting a new ready() in Tab B right after switching (before SwiftUI pumps Tab A's shown=false)
        //    must survive Tab A's delayed TabStack shown flip.
        let secondOpens = try XCTUnwrap(sentOpens, "Sent tab should render and provide Opens")
        let sentThread1 = Route("thread", ["id": "20"])
        try XCTUnwrap(secondOpens.push)(sentThread1)
        pump(host)

        host.write("inbox", to: "tab", on: host.root, moving: false)
        pump(host)
        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            // Switch back to Sent and start a replacement in Sent before SwiftUI updates TabStack.shown.
            host.write("sent", to: "tab", on: host.root, moving: false)
            let sentThread2 = Route("thread", ["id": "21"])
            let beforeTimers = readyClock.entries.count
            ItemNodeView.replace(sentThread2, opens: secondOpens, host: host)
            XCTAssertEqual(readyClock.entries.count, beforeTimers + 1)

            // Let SwiftUI deliver Tab A's shown: true -> false while Sent's ready() is in flight.
            flushMainRunLoop(rounds: 3)
            XCTAssertFalse(readyClock.entries[beforeTimers].cancelled, "stale Tab A shown=false must not cancel Tab B's newer ready()")

            releaseBlock.signal()
            await drainHost(host)
            flushMainRunLoop(rounds: 3)
            await drainHost(host)

            XCTAssertNotNil(host.screens[sentThread2], "Tab B's replacement must complete")
            await gate.waitUntilParked(count: 1)
            await gate.releaseAndAwaitAnnouncement(target: 1)
            XCTAssertEqual(gate.announcedCount, 1)
        }
    }

    @MainActor
    func testTabStackShownFlipFromTrueToFalseCancelsInFlightReady() async throws {
        final class ShownBox: ObservableObject {
            @Published var shown = true
        }
        struct TabStackHarness: View {
            @ObservedObject var box: ShownBox
            let tab: Node
            let host: AppHost
            let token: TabTokens.Entry
            var body: some View {
                TabStack(tab: tab, host: host, token: token, shown: box.shown)
            }
        }

        let gate = ReplaceAnnouncementGate()
        defer { gate.reset() }
        gate.install()

        let engine = TabsEngine()
        var capturedOpens: Opens?
        var views = Screens()
        views.register("StandaloneTabProbe") { _, _ in OpensProbe { capturedOpens = $0 } }

        let host = makeHost(engine: engine, views: views)
        let readyClock = ManualReadyClock()
        readyClock.install(on: host)
        host.start()
        await drainHost(host)

        let tabNode = makeNode("tab", text: "Inbox", props: ["value": "inbox"], children: [
            makeNode("navigation", props: ["title": "Inbox"], children: [
                makeNode("swift", text: "StandaloneTabProbe"),
            ]),
        ])
        let token = TabTokens.Entry()
        let box = ShownBox()
        let (window, hosting) = hostInWindow(TabStackHarness(box: box, tab: tabNode, host: host, token: token), width: 390, height: 700)
        defer { tearDownHostedWindow(window, hosting: hosting) }
        pump(host)

        let opens = try XCTUnwrap(capturedOpens, "TabStack must expose Opens")
        let thread1 = Route("thread", ["id": "1"])
        try XCTUnwrap(opens.push)(thread1)
        pump(host)
        XCTAssertEqual(token.path, [thread1])

        let blockEntered = DispatchSemaphore(value: 0)
        let releaseBlock = DispatchSemaphore(value: 0)
        defer { releaseBlock.signal() }
        engine.calls = []
        host.thread.run {
            blockEntered.signal()
            _ = releaseBlock.wait(timeout: .now() + 5)
        }
        XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

        let thread2 = Route("thread", ["id": "2"])
        let beforeTimers = readyClock.entries.count
        ItemNodeView.replace(thread2, opens: opens, host: host)
        XCTAssertEqual(readyClock.entries.count, beforeTimers + 1)
        let timer = readyClock.entries[beforeTimers]

        // Flip TabStack.shown from true -> false directly.
        box.shown = false
        flushMainRunLoop(rounds: 4)

        XCTAssertTrue(timer.cancelled, "TabStack.shown flipping true -> false must cancel coming timer")
        XCTAssertNil(host.coming.route)

        timer.fireUnconditionally()
        releaseBlock.signal()
        await drainHost(host)
        flushMainRunLoop(rounds: 2)
        await gate.drainMainActor()

        XCTAssertEqual(token.path, [thread1], "background TabStack path must stay unchanged")
        XCTAssertNil(host.screens[thread2])
        XCTAssertEqual(gate.waitCalls, 0, "cancelled TabStack replacement must not post VoiceOver announcement")
        XCTAssertFalse(engine.calls.contains { $0.contains("thread id=2") }, "\(engine.calls)")
    }
    #endif

    @MainActor
    func testRootTabsSelectionSwitchCancelsInFlightReadyWhileReselectAndUnrelatedWritePreserveIt() async throws {
        let gate = ReplaceAnnouncementGate()
        defer { gate.reset() }
        gate.install()

        let engine = TabsEngine()
        engine.serve("home", json: Self.jsonNode("screen", [Self.jsonNode("text", text: "Root")]))
        let host = makeHost(engine: engine)
        let readyClock = ManualReadyClock()
        readyClock.install(on: host)
        host.start()
        await drainHost(host)

        let route = host.root
        let items = RootTabs.keyed([
            makeNode("tab", id: "tab-inbox", text: "Inbox", props: ["value": "inbox"]),
            makeNode("tab", id: "tab-sent", text: "Sent", props: ["value": "sent"]),
            makeNode("tab", text: "Dup 1", props: ["value": "dup"]),
            makeNode("tab", text: "Dup 2", props: ["value": "dup"]),
        ])
        let selection = RootTabs.selection(for: items, name: "tab", on: route, host: host)

        // 1. Re-selecting already shown fallback tab (local == "" -> "tab-inbox"), unknown key,
        //    and unrelated local write must NOT cancel in-flight ready().
        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let target = Route("thread", ["id": "reselect-1"])
            let beforeTimers = readyClock.entries.count
            var placed = 0
            host.ready(target, patience: 0.4) {
                placed += 1
                Opens.tellReplaced()
            }
            let timer = readyClock.entries[beforeTimers]

            selection.wrappedValue = "tab-inbox"
            selection.wrappedValue = "nonexistent-key"
            host.write("unread", to: "filter", on: route, moving: false)
            XCTAssertFalse(timer.cancelled, "re-selecting already shown tab, unknown key, or unrelated local write must not cancel ready()")
            XCTAssertEqual(host.coming.route, target)

            releaseBlock.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 1)
            await gate.waitUntilParked(count: 1)
            await gate.releaseAndAwaitAnnouncement(target: 1)
            XCTAssertEqual(gate.announcedCount, 1)
        }

        // 2. Switching to a different shown tab via RootTabs.selection cancels in-flight ready() immediately.
        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            engine.calls = []
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let target = Route("thread", ["id": "switch-2"])
            let beforeTimers = readyClock.entries.count
            let announcesBefore = gate.waitCalls
            var placed = 0
            host.ready(target, patience: 0.4) {
                placed += 1
                Opens.tellReplaced()
            }
            let timer = readyClock.entries[beforeTimers]

            selection.wrappedValue = "tab-sent"
            XCTAssertTrue(timer.cancelled, "switching to a different tab via RootTabs.selection must cancel coming timer")
            XCTAssertNil(host.coming.route)

            timer.fireUnconditionally()
            releaseBlock.signal()
            await drainHost(host)
            await gate.drainMainActor()

            XCTAssertEqual(placed, 0)
            XCTAssertNil(host.screens[target])
            XCTAssertEqual(gate.waitCalls, announcesBefore)
            XCTAssertFalse(engine.calls.contains { $0.contains("reselect") || $0.contains("switch-2") }, "\(engine.calls)")
        }

        // 3. Selecting a duplicate-value key whose resolved shown tab does not change preserves in-flight ready().
        selection.wrappedValue = "dup"
        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let target = Route("thread", ["id": "dup-3"])
            let beforeTimers = readyClock.entries.count
            var placed = 0
            host.ready(target, patience: 0.4) { placed += 1 }
            let timer = readyClock.entries[beforeTimers]

            selection.wrappedValue = "dup#2"
            XCTAssertFalse(timer.cancelled, "selecting a duplicate-value key that resolves to the same shown tab must not cancel ready()")

            releaseBlock.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 1)
        }
    }
}
