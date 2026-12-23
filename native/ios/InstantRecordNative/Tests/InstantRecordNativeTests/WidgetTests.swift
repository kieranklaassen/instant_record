import Darwin
@testable import InstantRecordNative
import SwiftUI
import WidgetKit
import XCTest

final class WidgetTests: XCTestCase {
    private var folder: URL!
    private let screen = #"{"kind":"screen","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":[]}"#

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appending(path: "widgets-\(UUID().uuidString)")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func node(_ kind: String, text: String = "", props: String = "{}", params: String = "{}", children: [String] = []) -> String {
        #"{"kind":"\#(kind)","id":"","text":"\#(text)","action":"","params":\#(params),"args":{},"props":\#(props),"children":[\#(children.joined(separator: ","))]}"#
    }

    // Snapshots

    func testWhatIsWrittenIsReadAndTheSameAgainIsNoChange() throws {
        let app = WidgetSnapshots(folder: folder), extensionSide = WidgetSnapshots(folder: folder)
        let json = node("screen", children: [node("text", text: "café \\\"☕\\\"")])

        XCTAssertEqual(app.write(json, widget: "stock", size: .small), .changed)
        XCTAssertEqual(app.write(json, widget: "stock", size: .small), .same)
        XCTAssertEqual(extensionSide.read(widget: "stock", size: .small), try Node(json: json))
        XCTAssertNil(extensionSide.read(widget: "stock", size: .large), "one size was read for another")
        XCTAssertNil(extensionSide.read(widget: "orders", size: .small))
        app.clear()
        XCTAssertNil(extensionSide.read(widget: "stock", size: .small))
    }

    func testWhatIsTooLargeTooDeepOrNoScreenIsRefusedAndTheLastGoodOneStays() {
        let snapshots = WidgetSnapshots(folder: folder)
        snapshots.write(screen, widget: "stock", size: .small)
        let large = node("screen", children: [node("text", text: String(repeating: "x", count: WidgetSnapshots.limit))])
        let deep = node("screen", children: [(0..<WidgetSnapshots.depth).reduce(node("text")) { inner, _ in node("stack", children: [inner]) }])

        for bad in [large, deep, node("text"), "{", "", "null", "[]"] {
            XCTAssertEqual(snapshots.write(bad, widget: "stock", size: .small), .refused, String(bad.prefix(40)))
        }
        XCTAssertEqual(snapshots.read(widget: "stock", size: .small)?.kind, "screen")
    }

    func testAFileThatIsNotASnapshotIsNotDrawn() throws {
        let snapshots = WidgetSnapshots(folder: folder)
        snapshots.write(screen, widget: "stock", size: .small)
        let file = folder.appending(path: "InstantRecordWidgets/stock.small.json")
        let invalidUTF8 = Data(#"{"kind":"screen","id":"","text":""#.utf8) + Data([0xFF, 0xFE]) + Data(#"","action":"","params":{},"args":{},"props":{},"children":[]}"#.utf8)
        for bad in [Data("{".utf8), Data(), invalidUTF8, Data(repeating: 0x20, count: WidgetSnapshots.limit) + Data(screen.utf8)] {
            try bad.write(to: file)
            XCTAssertNil(snapshots.read(widget: "stock", size: .small))
        }
    }

    func testSnapshotEnforcesExactDepthAndByteLimitBoundaries() throws {
        let snapshots = WidgetSnapshots(folder: folder)

        // Exact depth limit (40 levels: root + 39 nested nodes) is accepted; 41 is refused.
        let depth39 = (0..<(WidgetSnapshots.depth - 2)).reduce(node("text")) { inner, _ in node("stack", children: [inner]) }
        let maxDepthScreen = node("screen", children: [depth39])
        let overDepthScreen = node("screen", children: [node("stack", children: [depth39])])

        XCTAssertEqual(snapshots.write(maxDepthScreen, widget: "depth", size: .small), .changed)
        XCTAssertNotNil(snapshots.read(widget: "depth", size: .small))
        XCTAssertEqual(snapshots.write(overDepthScreen, widget: "depth", size: .small), .refused)

        // Exact byte limit is accepted; 1 byte over limit is refused.
        let base = node("screen", text: "")
        let paddingNeeded = WidgetSnapshots.limit - base.utf8.count
        let exactLimitScreen = node("screen", text: String(repeating: "a", count: paddingNeeded))
        let overLimitScreen = node("screen", text: String(repeating: "a", count: paddingNeeded + 1))

        XCTAssertEqual(exactLimitScreen.utf8.count, WidgetSnapshots.limit)
        XCTAssertEqual(snapshots.write(exactLimitScreen, widget: "bytes", size: .small), .changed)
        XCTAssertEqual(snapshots.read(widget: "bytes", size: .small)?.text.count, paddingNeeded)
        XCTAssertEqual(snapshots.write(overLimitScreen, widget: "bytes", size: .small), .refused)
    }

    func testWithNoGroupNothingIsWrittenReadOrDrawn() {
        let none = WidgetSnapshots(folder: nil)
        XCTAssertFalse(none.available)
        XCTAssertEqual(none.write(screen, widget: "stock", size: .small), .refused)
        XCTAssertNil(none.read(widget: "stock", size: .small))
        none.clear()
        Widgets(snapshots: none, scheme: "s", kinds: ["stock": [.small]], opens: [], wait: 0) { _ in XCTFail("reloaded") }
            .draw(owner: "a") { _ in XCTFail("drawn with nowhere to put it"); return nil }
    }

    func testANameThatIsAPathIsRefused() {
        let snapshots = WidgetSnapshots(folder: folder)
        for name in ["", "../stock", "a/b", "A", "stock.small", "é", "1a", String(repeating: "a", count: 65)] {
            XCTAssertEqual(snapshots.write(screen, widget: name, size: .small), .refused, name)
        }
    }

    func testEverySizeRubyNamesIsAFamilysOwn() {
        XCTAssertEqual(WidgetSize.allCases.map(\.rawValue), ["small", "medium", "large", "extraLarge", "accessoryCircular", "accessoryRectangular", "accessoryInline"])
        for size in WidgetSize.allCases { if let family = size.family { XCTAssertEqual(WidgetSize(family), size) } }
        XCTAssertNotNil(WidgetSize.extraLarge.family)
    }

    // The app

    private let clock = ManualClock()
    private let engine = FakeEngine()
    private var reloaded: [String] = []

    private func widgets(wait: TimeInterval = 60, kinds: [String: [WidgetSize]] = ["stock": [.small, .accessoryInline]], opens: Set<String> = ["thread", "page:/orders"]) -> Widgets {
        Widgets(snapshots: WidgetSnapshots(folder: folder), scheme: "com.example.shop", kinds: kinds, opens: opens, wait: wait) { self.reloaded.append($0) }
    }

    private func host(_ widgets: Widgets?) -> AppHost {
        let host = AppHost(engine: engine, root: Route("mailbox"), views: views, store: { route in
            AppHost.Store(database: "/tmp/\(route.params["inbox"] ?? "support").sqlite3", endpoint: "http://example.test")
        }, exchange: { _ in "200\n" }, clock: clock, reachability: ManualReachability())
        host.widgets = widgets
        host.start()
        host.settle()
        return host
    }

    private var views: Screens {
        var views = Screens()
        views.register("MapView") { _, _ in EmptyView() }
        return views
    }

    private var drawn: [String] { engine.calls.filter { $0.contains("_widget") } }
    private let both = ["render stock_widget family=small", "render stock_widget family=accessoryInline"]

    func testChangesThatComeTogetherAreDrawnOnceAndIOSIsToldOnlyOfABytesChange() {
        engine.noticeAfter = ["action": "records_changed"]
        let host = host(widgets())
        for id in ["m1", "m2", "none"] { host.perform("archive", args: ["id": id], on: Route("mailbox")) }
        host.settle()
        XCTAssertEqual(drawn, [], "a change did not wait for those after it")

        host.drawWidgets()
        host.settle()
        XCTAssertEqual(drawn, both)
        XCTAssertEqual(reloaded, ["stock"])

        host.drawWidgets()
        host.settle()
        XCTAssertEqual(drawn, both, "drawn with nothing new")

        engine.calls = []
        host.perform("archive", on: Route("mailbox"))
        host.settle()
        host.drawWidgets()
        host.settle()
        XCTAssertEqual(drawn, both)
        // The fake's rows are gone already, so the same bytes are drawn.
        XCTAssertEqual(reloaded, ["stock"], "iOS was told of what did not change")
    }

    func testWhatWaitsIsDrawnWhenItsTimeComesAndWhenTheAppLeavesTheFront() {
        let first = host(widgets(wait: 0.05))
        let told = expectation(description: "drawn in time")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { told.fulfill() }
        wait(for: [told], timeout: 5)
        first.settle()
        XCTAssertEqual(drawn, both)

        engine.calls = []
        let second = host(widgets())
        second.front(true)
        second.front(false)
        second.settle()
        XCTAssertEqual(drawn, both)
    }

    func testATapThatChangesNothingAndAnAppWithNoWidgetsDrawNone() {
        let host = host(widgets())
        host.drawWidgets()
        host.settle()
        engine.calls = []
        host.perform("look", on: Route("mailbox"))
        host.settle()
        host.drawWidgets()
        host.settle()
        XCTAssertEqual(drawn, [])

        engine.noticeAfter = ["action": "records_changed"]
        let plain = self.host(nil)
        plain.perform("archive", on: Route("mailbox"))
        plain.front(true)
        plain.front(false)
        plain.settle()
        XCTAssertEqual(drawn, [])
    }

    func testAWidgetThatCannotBeDrawnKeepsTheLastOneAndOthersAreDrawn() {
        let widgets = widgets(kinds: ["broken": [.small], "stock": [.small]])
        widgets.snapshots.give(to: "a")
        widgets.snapshots.write(screen, widget: "broken", size: .small)
        widgets.draw(owner: "a") { $0.screen == "stock_widget" ? self.screen : nil }
        XCTAssertNotNil(widgets.snapshots.read(widget: "broken", size: .small))
        XCTAssertNotNil(widgets.snapshots.read(widget: "stock", size: .small))
        XCTAssertEqual(reloaded, ["stock"])
    }

    func testAnotherAccountsWidgetsAreForgottenAlsoWhenTheNewOnesFail() {
        let host = host(widgets())
        host.drawWidgets()
        host.settle()
        XCTAssertNotNil(widgets().snapshots.read(widget: "stock", size: .small))

        host.replace(with: Route("mailbox", ["inbox": "billing"]))
        host.settle()
        engine.raises = ["render"]
        host.drawWidgets()
        host.settle()

        XCTAssertNil(widgets().snapshots.read(widget: "stock", size: .small))
        XCTAssertEqual(reloaded, ["stock", "stock"])
    }

    func testAnotherFirstScreenOverTheSameDatabaseForgetsNothing() {
        let host = host(widgets())
        host.drawWidgets()
        host.settle()
        engine.calls = []
        host.replace(with: Route("mailbox", ["filter": "unread"]))
        host.settle()
        host.drawWidgets()
        host.settle()
        XCTAssertEqual(drawn, [])
    }

    // Links

    private let server = URL(string: "https://app.test")!
    private func route(_ url: String, server: URL? = URL(string: "https://app.test")) -> Route? {
        URL(string: url).flatMap { DeepLink.route($0, scheme: "com.example.shop", opens: ["product", "swift:MapView", "page:/orders", "page:/a", "page:/x"], views: views, server: server) }
    }

    func testARouteComesBackFromItsOwnLink() {
        for given in [Route("product"), Route("product", ["id": "7", "to": "a&b=c+d #é/\"?%41"]), .view("MapView", ["at": "1,2"]), .page("/orders/1?a=b&c=d"), .page("/")] {
            let url = DeepLink.url(given, scheme: "com.example.shop")
            XCTAssertEqual(url.flatMap { DeepLink.route($0, scheme: "COM.example.shop", opens: ["product", "swift:MapView", "swift:Map", "page:/orders", "page:/"], views: views, server: server) }, given)
        }
        XCTAssertNil(DeepLink.url(Route(""), scheme: "s"))
        XCTAssertNil(DeepLink.url(Route("product"), scheme: ""))
    }

    func testAHostileLinkOpensNothing() {
        let own = "com.example.shop://open?to="
        for url in [
            own, "com.example.shop://open", "com.example.shop:", "com.example.shop:open?to=product", "com.example.shop://", "https://open?to=product", "other://open?to=product",
            "com.example.shop://perform?to=product", "com.example.shop://open/x?to=product", "com.example.shop://me@open?to=product", "com.example.shop://me:pw@open?to=product", "com.example.shop://open:80?to=product", own + "product#x",
            own + "product&to=product", own + "product&action=delete", own + "product&id=7", own + "product&p.=1", own + "product&p.a=1&p.a=2",
            own + "product&" + (0..<21).map { "p.a\($0)=1" }.joined(separator: "&"), own + "product&p.a=" + String(repeating: "x", count: 2048),
            own + "secret", own + "Product", own + "product%00", own + "product/../secret", own + "native:haptics.play", own + "stock_widget",
            own + "swift:", own + "swift:Other", own + "swift:mapview", own + "swift:swift:MapView",
            own + "page:", own + "page:orders", own + "page://evil.test/", own + "page:%2F%2Fevil.test", own + "page:https://evil.test/", own + "page:/%5Cevil.test", own + "page:%5C%5Cevil.test",
            own + "page:/a%0D%0AX:1", own + "page:/%09/evil.test", own + "page:javascript:alert(1)", own + "page:/a&p.x=1", own + "page:/.//evil.test", own + "page:/x/..//evil.test", own + "file:///etc/hosts",
        ] { XCTAssertNil(route(url), url) }
        XCTAssertEqual(route(own + "product&p.id=7"), Route("product", ["id": "7"]))
        XCTAssertNil(route(own + "page:/orders", server: nil), "an app with no server opened a page")
        XCTAssertNil(DeepLink.route(URL(string: "://open?to=product") ?? server, scheme: "", opens: ["product", "swift:MapView", "swift:Map", "page:/orders", "page:/"], views: views, server: nil))
    }

    func testOnlyWhatIsListedIsOpened() {
        for url in ["page:/ordersx", "page:/orders/../account", "page:/orders/%252e%252e/account", "page:/account", "swift:Other"] { XCTAssertNil(route("com.example.shop://open?to=" + url), url) }
        XCTAssertEqual(route("com.example.shop://open?to=page:/orders/1"), .page("/orders/1"))
        XCTAssertNil(DeepLink.route(URL(string: "com.example.shop://open?to=swift:MapView")!, scheme: "com.example.shop", opens: [], views: views, server: server))
    }

    func testSigningOutLeavesNothingAndDrawsNothingThatWaited() {
        let host = host(widgets())
        host.drawWidgets()
        host.settle()
        XCTAssertNotNil(widgets().snapshots.read(widget: "stock", size: .small))
        reloaded = []
        host.perform("tap", on: Route("mailbox"))
        host.clearWidgets()
        host.drawWidgets()
        host.settle()
        XCTAssertNil(widgets().snapshots.read(widget: "stock", size: .small))
        XCTAssertEqual(reloaded, ["stock"])
    }

    func testAnotherAccountsFilesFromALaunchThatWasKilledAreNotKept() {
        let widgets = widgets()
        widgets.snapshots.give(to: "another")
        widgets.snapshots.write(screen, widget: "stock", size: .small)
        widgets.draw(owner: "mine") { _ in nil }
        XCTAssertNil(widgets.snapshots.read(widget: "stock", size: .small))
        XCTAssertEqual(reloaded, ["stock"])
    }

    @MainActor func testALinkOpensItsScreenOverTheFirstAndTellsIt() {
        let host = host(widgets())
        host.path = [Route("thread", ["id": "m1"])]
        host.sheet = Route("compose")
        host.settle()
        engine.calls = []

        XCTAssertTrue(host.open(URL(string: "com.example.shop://open?to=thread&p.id=m2")!))
        host.settle()
        XCTAssertEqual(host.path, [Route("thread", ["id": "m2"])])
        XCTAssertNil(host.sheet)
        XCTAssertTrue(engine.calls.contains("action thread id=m2 open from=link"))

        XCTAssertTrue(host.open(URL(string: "com.example.shop://open?to=mailbox")!))
        XCTAssertEqual(host.path, [])
        XCTAssertFalse(host.open(URL(string: "com.example.shop://open?to=compose")!))
        XCTAssertFalse(self.host(nil).open(URL(string: "com.example.shop://open?to=mailbox")!))
        XCTAssertEqual(host.path, [])
    }

    @MainActor func testAHybridAppOpensAScreenInItsTabAndAPageOverThePage() {
        let app = host(widgets())
        let name = "widgets-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        let defaults = UserDefaults(suiteName: name)!
        let json = #"{"tabs":[{"title":"A","path":"/a"},{"title":"B","path":"/b","screen":"mailbox"}]}"#
        _ = HybridConfigStore(server: server, defaults: defaults, exchange: { _ in "200\n" + json }).fetch()
        let host = HybridHost(site: HybridSite(server: server, data: .nonPersistent(), outside: { _ in }), app: app, screens: ["thread"], views: Screens(), defaults: defaults, exchange: { _ in "0\n" })

        XCTAssertTrue(host.open(URL(string: "com.example.shop://open?to=page:/orders/1")!))
        XCTAssertEqual(host.shown[0].page?.path, [.page("/orders/1")])
        XCTAssertEqual(host.selected, host.shown[0].id)

        XCTAssertTrue(host.open(URL(string: "com.example.shop://open?to=thread&p.id=m2")!))
        XCTAssertEqual(app.path, [Route("thread", ["id": "m2"])])
        XCTAssertEqual(host.selected, host.shown[1].id)

        XCTAssertFalse(host.open(URL(string: "com.example.shop://open?to=other")!))
        XCTAssertFalse(host.open(URL(string: "com.example.shop://open?to=page://evil.test/")!))
    }

    // Drawing

    @MainActor func testATapLeadsWhereTheWidgetSays() throws {
        let opens = node("opens", props: #"{"link":"product"}"#, params: #"{"id":"7"}"#)
        let widget = try Node(json: node("screen", children: [opens, node("text", text: "Tea")]))
        XCTAssertEqual(SnapshotView.tap(widget, scheme: "s")?.absoluteString, "s://open?to=product&p.id=7")
        XCTAssertNil(SnapshotView.tap(nil, scheme: "s"))
        XCTAssertNil(SnapshotView.tap(try Node(json: screen), scheme: "s"))
    }

    @MainActor func testEveryElementAndABadValueOfEachIsDrawnWithoutStoppingTheWidget() throws {
        let kinds = ["row", "stack", "spacer", "text", "date", "image", "label", "labeled", "gauge", "progress", "divider", "grid", "layers", "fit", "card", "shape", "gradient", "mesh", "chart", "countdown", "countup", "table", "avatar", "toggle", "web", "swift", "unheard"]
        for value in ["", "0.5", "-1", "nan", "inf", "1e999", "2020-01-01T00:00:00Z", "2999-01-01T00:00:00Z"] {
            let props = ["value", "total", "width", "height", "colors", "link"].map { "\"\($0)\":\"\(value)\"" }.joined(separator: ",")
            let inside = node("point", text: "a", props: "{\(props)}")
            let all = kinds.map { node($0, text: "a", props: "{\(props),\"with\":\"tap x\\nglass\\npadding \(value)\\nwidth \(value)\"}", children: [inside, inside]) }
            let widget = try Node(json: node("screen", children: all))
            for size in WidgetSize.allCases where size != .accessoryInline {
                let renderer = ImageRenderer(content: WidgetNodeView(node: widget, size: size, scheme: "s").frame(width: 158, height: 158))
                XCTAssertNotNil(renderer.cgImage, "\(size) \(value)")
            }
        }
        for illegal in ["tap", "long-press", "button", "keyboard", "list", "glass", "animate", "symbol"] { XCTAssertFalse(WidgetNodeView.modifiers.contains(illegal)) }
    }

    @MainActor func testHorizontalGridDrawsInWidget() throws {
        let grid = node("grid", props: #"{"width":"40","axis":"horizontal"}"#, children: [
            node("text", text: "One"),
            node("text", text: "Two"),
        ])
        let widget = try Node(json: node("screen", children: [grid]))
        let renderer = ImageRenderer(content: WidgetNodeView(node: widget, size: .medium, scheme: "s").frame(width: 240, height: 120))
        XCTAssertNotNil(renderer.cgImage)
    }

    @MainActor func testContainerShapeContainerRelativeShapeBorderAndLineHeightDrawInWidget() throws {
        let shape = node("shape", props: #"{"style":"container","color":"tint","width":"40","height":"40","with":"border rectangle red 2"}"#)
        let text = node("text", text: "Line one\\nLine two", props: #"{"with":"line-height loose"}"#)
        let stack = node("stack", props: #"{"with":"container-shape rounded 12"}"#, children: [shape, text])
        let widget = try Node(json: node("screen", children: [stack]))
        let renderer = ImageRenderer(content: WidgetNodeView(node: widget, size: .medium, scheme: "s").frame(width: 240, height: 120))
        XCTAssertNotNil(renderer.cgImage)

        func widgetShapePixels(style: String) throws -> Data? {
            let box = node("shape", props: "{\"style\":\"\(style)\",\"color\":\"blue\",\"width\":\"64\",\"height\":\"64\"}")
            let container = node("stack", props: #"{"with":"container-shape circle"}"#, children: [box])
            let tree = try Node(json: node("screen", children: [container]))
            return ImageRenderer(content: WidgetNodeView(node: tree, size: .small, scheme: "s").frame(width: 64, height: 64))
                .cgImage?.dataProvider?.data as Data?
        }

        let rectPixels = try widgetShapePixels(style: "rectangle")
        let containerPixels = try widgetShapePixels(style: "container")
        XCTAssertNotNil(rectPixels)
        XCTAssertNotNil(containerPixels)
        XCTAssertNotEqual(rectPixels, containerPixels)

        XCTAssertTrue(WidgetNodeView.modifiers.contains("container-shape"))
        XCTAssertTrue(WidgetNodeView.modifiers.contains("border"))
        XCTAssertTrue(WidgetNodeView.modifiers.contains("line-height"))
        XCTAssertTrue(WidgetNodeView.modifiers.contains("input-labels"))
        XCTAssertTrue(WidgetNodeView.modifiers.contains("custom-content"))
        XCTAssertTrue(WidgetNodeView.modifiers.contains("transform"))
        XCTAssertTrue(WidgetNodeView.modifiers.contains("projection"))
        XCTAssertTrue(WidgetNodeView.modifiers.contains("alignment-guide"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("copyable"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("cuttable"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("paste-destination"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("dialog-icon"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-appear"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-disappear"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-rename"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("navigation-document"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("user-activity"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-continue-user-activity"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-hover"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-key-press"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-task"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-change"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("focused"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("default-focus"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("drop-destination"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-continuous-hover"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-scroll-visibility"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-scroll-target-visibility"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-scroll-phase"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-scroll-geometry"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-geometry"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-pencil-double-tap"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-pencil-squeeze"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("glass-union"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("external-events"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("accessibility-scroll-action"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("find-navigator"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("search-focused"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("search-scopes"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("accessibility-focused"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("accessibility-default-focus"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("accessibility-linked-group"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("accessibility-rotor-entry"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("accessibility-rotor"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-interactive-resize"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-drag"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("on-drop"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("file-dialog-directory"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("dismissal-confirmation"))
        XCTAssertFalse(WidgetNodeView.modifiers.contains("coordinate-space"))
    }

    @MainActor func testInputLabelsDrawsAndInteractiveLifecycleModifiersAreIgnoredInWidget() throws {
        let labeled = node("text", text: "Inbox", props: #"{"with":"input-labels Inbox, Mail\ncustom-content Status: Ready\ntransform 1 0 0 1 4 0\nprojection 1 0 0 1 4 0\nalignment-guide leading 8\non-appear load\non-disappear close\non-rename rename\non-task load_task\non-change open changed\nfocused active=inbox\ndefault-focus active=inbox\naccessibility-focused a11y=inbox\naccessibility-default-focus a11y=inbox\naccessibility-linked-group inbox-group\naccessibility-rotor-entry inbox-entry\naccessibility-rotor Items; inbox-entry: Inbox\ndrop-destination dropped\non-drag Inbox\non-drop $drop_over; dropped_text\nfile-dialog-directory documents\ndismissal-confirmation Discard?; $dirty; Discard; discard_draft\npaste-destination pasted\ncuttable Inbox; cut_inbox\non-hover $hovered\non-continuous-hover pointer_moved\non-scroll-visibility 0.5 mark_seen\non-scroll-target-visibility 0.5 targets_seen\non-scroll-phase scroll_phase_changed\non-scroll-geometry scroll_moved\non-geometry measured\non-interactive-resize resize_changed\non-pencil-double-tap pencil_tapped\non-pencil-squeeze pencil_squeezed\nglass-union toolbar-glass\nexternal-events letters; *\naccessibility-scroll-action scroll_page\nfind-navigator finding\nsearch-focused search_active\nsearch-scopes scope; all=All, unread=Unread\ncoordinate-space letters-scroll\non-key-press return open\non-continue-user-activity com.example.inbox open_handoff\nnavigation-document https://example.com\nuser-activity com.example.inbox Inbox"}"#)
        let emptyLabels = node("text", text: "Draft", props: #"{"with":"input-labels  , , \ncustom-content invalid\ntransform 1 0 0 1 nan 0\nprojection 1 0 0 1 nan 0\nalignment-guide leading nan"}"#)
        let interactiveNodes = [
            node("split-navigation", children: [
                node("split-sidebar", children: [node("text", text: "Side")]),
                node("split-detail", children: [node("text", text: "Detail")]),
            ]),
            node("inspector", props: #"{"presented":"open"}"#, children: [
                node("text", text: "Main"),
                node("inspector-content", children: [node("text", text: "Panel")]),
            ]),
            node("full-screen", text: "Cover", props: #"{"link":"compose"}"#),
            node("canvas", props: #"{"width":"40","height":"20"}"#, children: [
                node("canvas-rect", props: #"{"x":"0","y":"0","width":"20","height":"10","fill":"tint"}"#),
            ]),
            node("path", text: "M 0 0 L 20 20", props: #"{"stroke":"tint"}"#),
            node("alert", text: "Erase", props: #"{"title":"Erase?","yes":"Erase","suppress":"skip_erase"}"#),
        ]
        let widget = try Node(json: node("screen", children: [labeled, emptyLabels] + interactiveNodes))

        let renderer = ImageRenderer(content: WidgetNodeView(node: widget, size: .medium, scheme: "s").frame(width: 240, height: 120))
        XCTAssertNotNil(renderer.cgImage)

        func widgetBoxPixels(with style: String) throws -> Data? {
            let box = node("shape", props: "{\"style\":\"rectangle\",\"color\":\"blue\",\"width\":\"24\",\"height\":\"24\",\"with\":\"\(style)\"}")
            let tree = try Node(json: node("screen", children: [box]))
            return ImageRenderer(
                content: WidgetNodeView(node: tree, size: .small, scheme: "s")
                    .frame(width: 80, height: 80, alignment: .topLeading)
                    .background(Color.white)
            ).cgImage?.dataProvider?.data as Data?
        }

        let plain = try widgetBoxPixels(with: "")
        let shifted = try widgetBoxPixels(with: "transform 1 0 0 1 20 10")
        let invalid = try widgetBoxPixels(with: "transform 1 0 0 1 nan 0")
        let projected = try widgetBoxPixels(with: "projection 1 0 0 0.005 0 1 0 0 0 0 1 0 16 10 0 1")
        let invalidProjection = try widgetBoxPixels(with: "projection 1 0 0 1 1E2 0")
        XCTAssertNotNil(plain)
        XCTAssertEqual(plain, invalid)
        XCTAssertEqual(plain, invalidProjection)
        XCTAssertNotEqual(plain, shifted)
        XCTAssertNotEqual(plain, projected)

        func widgetAlignedPixels(with style: String) throws -> Data? {
            let first = node("shape", props: #"{"style":"rectangle","color":"red","width":"16","height":"16"}"#)
            let second = node("shape", props: "{\"style\":\"rectangle\",\"color\":\"blue\",\"width\":\"16\",\"height\":\"16\",\"with\":\"\(style)\"}")
            let tree = try Node(json: node("screen", children: [first, second]))
            return ImageRenderer(
                content: WidgetNodeView(node: tree, size: .small, scheme: "s")
                    .frame(width: 80, height: 60, alignment: .topLeading)
                    .background(Color.white)
            ).cgImage?.dataProvider?.data as Data?
        }

        let plainAligned = try widgetAlignedPixels(with: "")
        let shiftedAligned = try widgetAlignedPixels(with: "alignment-guide leading -16")
        let invalidAligned = try widgetAlignedPixels(with: "alignment-guide leading nan")
        XCTAssertNotNil(plainAligned)
        XCTAssertEqual(plainAligned, invalidAligned)
        XCTAssertNotEqual(plainAligned, shiftedAligned)
    }

    @MainActor func testConcentricShapeAndMeshGradientDrawInWidget() throws {
        let concentric = node("shape", props: #"{"style":"concentric","color":"tint","width":"48","height":"48"}"#)
        let smoothMesh = node("mesh", props: #"{"colors":"red orange yellow blue","columns":"2","rows":"2","height":"48"}"#)
        let invalidMesh = node("mesh", props: #"{"colors":"mint teal","columns":"1","rows":"0","smooth":"false","height":"32"}"#)
        let widget = try Node(json: node("screen", children: [concentric, smoothMesh, invalidMesh]))

        let renderer = ImageRenderer(content: WidgetNodeView(node: widget, size: .medium, scheme: "s").frame(width: 240, height: 158))
        XCTAssertNotNil(renderer.cgImage)
    }

    @MainActor func testWidgetNodeViewClampsLayoutDimensionsAndProgressWidth() throws {
        // Adaptive grid minimum width clamps cleanly to [16, 1000].
        XCTAssertEqual(WidgetNodeView.gridMinimumWidth(""), 16)
        XCTAssertEqual(WidgetNodeView.gridMinimumWidth("-50"), 16)
        XCTAssertEqual(WidgetNodeView.gridMinimumWidth("0"), 16)
        XCTAssertEqual(WidgetNodeView.gridMinimumWidth("12"), 16)
        XCTAssertEqual(WidgetNodeView.gridMinimumWidth("64"), 64)
        XCTAssertEqual(WidgetNodeView.gridMinimumWidth(" 72 "), 72)
        XCTAssertEqual(WidgetNodeView.gridMinimumWidth("1000"), 1000)
        XCTAssertEqual(WidgetNodeView.gridMinimumWidth("1e20"), 1000)
        XCTAssertEqual(WidgetNodeView.gridMinimumWidth("nan"), 16)
        XCTAssertEqual(WidgetNodeView.gridMinimumWidth("inf"), 16)

        // Side dimensions clamp to (0, 1000] and reject non-positive or non-finite values.
        XCTAssertNil(WidgetNodeView.clampedSide(""))
        XCTAssertNil(WidgetNodeView.clampedSide("0"))
        XCTAssertNil(WidgetNodeView.clampedSide("-20"))
        XCTAssertNil(WidgetNodeView.clampedSide("nan"))
        XCTAssertNil(WidgetNodeView.clampedSide("inf"))
        XCTAssertEqual(WidgetNodeView.clampedSide("48"), 48)
        XCTAssertEqual(WidgetNodeView.clampedSide(" 48 "), 48)
        XCTAssertEqual(WidgetNodeView.clampedSide("1e20"), 1000)

        // Portion clamps cleanly to [0, 1] including overflow and non-finite inputs.
        XCTAssertEqual(WidgetNodeView.portion(value: "3", total: "4"), 0.75, accuracy: 0.0001)
        XCTAssertEqual(WidgetNodeView.portion(value: "-5", total: "10"), 0)
        XCTAssertEqual(WidgetNodeView.portion(value: "1e308", total: "1e-308"), 1)
        XCTAssertEqual(WidgetNodeView.portion(value: "-1e308", total: "1e-308"), 0)
        XCTAssertEqual(WidgetNodeView.portion(value: "nan", total: "10"), 0)
        XCTAssertEqual(WidgetNodeView.portion(value: "0.5", total: "0"), 0.5, accuracy: 0.0001)

        // Progress fill width guards non-finite and negative container widths and portions.
        XCTAssertEqual(WidgetNodeView.progressFillWidth(containerWidth: 200, portion: 0.25), 50)
        XCTAssertEqual(WidgetNodeView.progressFillWidth(containerWidth: 200, portion: 1.5), 200)
        XCTAssertEqual(WidgetNodeView.progressFillWidth(containerWidth: 200, portion: -0.5), 0)
        XCTAssertEqual(WidgetNodeView.progressFillWidth(containerWidth: -40, portion: 0.5), 0)
        XCTAssertEqual(WidgetNodeView.progressFillWidth(containerWidth: 0, portion: 0.5), 0)
        XCTAssertEqual(WidgetNodeView.progressFillWidth(containerWidth: .nan, portion: 0.5), 0)
        XCTAssertEqual(WidgetNodeView.progressFillWidth(containerWidth: .infinity, portion: 0.5), 0)
        XCTAssertEqual(WidgetNodeView.progressFillWidth(containerWidth: -.infinity, portion: 0.5), 0)
        XCTAssertEqual(WidgetNodeView.progressFillWidth(containerWidth: 200, portion: .nan), 0)
        XCTAssertEqual(WidgetNodeView.progressFillWidth(containerWidth: 200, portion: .infinity), 0)

        // Rendering extreme layout values in a widget succeeds cleanly without crashing.
        let extremeGrid = node("grid", props: #"{"width":"1e20"}"#, children: [node("text", text: "A"), node("text", text: "B")])
        let extremeProgress = node("progress", text: "Sync", props: #"{"value":"1e308","total":"1e-308"}"#)
        let extremeShape = node("shape", props: #"{"style":"circle","color":"blue","width":"1e20","height":"1e20"}"#)
        let extremeAvatar = node("avatar", text: "Ada Lovelace", props: #"{"width":"1e20"}"#)
        let extremeGradient = node("gradient", props: #"{"colors":"red blue","height":"1e20"}"#)
        let extremeMesh = node("mesh", props: #"{"colors":"red blue","columns":"99","rows":"99","height":"1e20"}"#)
        let widget = try Node(json: node("screen", children: [
            extremeGrid, extremeProgress, extremeShape, extremeAvatar, extremeGradient, extremeMesh,
        ]))

        let renderer = ImageRenderer(content: WidgetNodeView(node: widget, size: .large, scheme: "s").frame(width: 300, height: 300))
        XCTAssertNotNil(renderer.cgImage)
    }

    func testDrawAfreshNonSteadfastEarlyReturnStillReloadsAllKindsWithoutDuplicates() {
        let allFail = widgets(kinds: ["gamma": [.small], "alpha": [.small, .medium], "beta": [.small]])
        allFail.snapshots.give(to: "old-owner")
        allFail.snapshots.write(screen, widget: "alpha", size: .small)
        allFail.snapshots.write(screen, widget: "beta", size: .small)
        allFail.snapshots.write(screen, widget: "gamma", size: .small)

        var renderCalls: [String] = []
        allFail.draw(owner: "new-owner", steadfast: false) { route in
            renderCalls.append("\(route.screen):\(route.params["family"] ?? "")")
            return nil
        }

        XCTAssertEqual(renderCalls, ["alpha_widget:small"])
        XCTAssertNil(allFail.snapshots.read(widget: "alpha", size: .small))
        XCTAssertNil(allFail.snapshots.read(widget: "beta", size: .small))
        XCTAssertNil(allFail.snapshots.read(widget: "gamma", size: .small))
        XCTAssertEqual(reloaded, ["alpha", "beta", "gamma"])

        reloaded = []
        let midFail = widgets(kinds: ["gamma": [.small], "alpha": [.small], "beta": [.small, .medium]])
        midFail.draw(owner: "third-owner", steadfast: false) { route in
            if route.screen == "beta_widget", route.params["family"] == "medium" { return nil }
            return self.screen
        }
        XCTAssertEqual(reloaded, ["alpha", "beta", "gamma"])
        XCTAssertNotNil(midFail.snapshots.read(widget: "alpha", size: .small))
        XCTAssertNotNil(midFail.snapshots.read(widget: "beta", size: .small))
        XCTAssertNil(midFail.snapshots.read(widget: "gamma", size: .small))

        reloaded = []
        let updated = node("screen", children: [node("text", text: "Updated")])
        let partial = widgets(kinds: ["alpha": [.small, .medium], "beta": [.small]])
        partial.snapshots.give(to: "same-owner")
        partial.snapshots.write(screen, widget: "alpha", size: .small)
        partial.draw(owner: "same-owner", steadfast: false) { route in
            route.params["family"] == "small" ? updated : nil
        }
        XCTAssertEqual(reloaded, ["alpha"])

        reloaded = []
        partial.draw(owner: "same-owner", steadfast: false) { _ in nil }
        XCTAssertEqual(reloaded, [])
    }

    func testWidgetsWaitSanitizesNegativeAndNonFiniteIntervals() {
        for invalid: TimeInterval in [-10, -0.001, .nan, .infinity, -.infinity] {
            XCTAssertEqual(widgets(wait: invalid).wait, 2, "Expected default 2 for \(invalid)")
        }
        XCTAssertEqual(widgets(wait: 0).wait, 0)
        let negativeZero = widgets(wait: -0.0).wait
        XCTAssertEqual(negativeZero, 0)
        XCTAssertFalse(negativeZero.sign == .minus)
        XCTAssertEqual(widgets(wait: 0.25).wait, 0.25)
        XCTAssertEqual(widgets(wait: 15).wait, 15)
    }

    func testWidgetSnapshotsRejectsSymlinksNonRegularFilesAndSymlinkedFolder() throws {
        let snapshots = WidgetSnapshots(folder: folder)
        let widgetsDir = folder.appending(path: "InstantRecordWidgets", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: widgetsDir, withIntermediateDirectories: true)

        let outsideFile = folder.appending(path: "outside.json")
        try Data(screen.utf8).write(to: outsideFile)
        let symlinkSnapshot = widgetsDir.appending(path: "stock.small.json")
        try FileManager.default.createSymbolicLink(at: symlinkSnapshot, withDestinationURL: outsideFile)

        XCTAssertNil(snapshots.read(widget: "stock", size: .small))
        let replacement = node("screen", children: [node("text", text: "Replaced")])
        XCTAssertEqual(snapshots.write(replacement, widget: "stock", size: .small), .refused)
        XCTAssertEqual(try Data(contentsOf: outsideFile), Data(screen.utf8))

        let dirSnapshot = widgetsDir.appending(path: "orders.small.json")
        try FileManager.default.createDirectory(at: dirSnapshot, withIntermediateDirectories: true)
        XCTAssertNil(snapshots.read(widget: "orders", size: .small))
        XCTAssertEqual(snapshots.write(screen, widget: "orders", size: .small), .refused)

        let fifoSnapshot = widgetsDir.appending(path: "pipe.small.json")
        XCTAssertEqual(Darwin.mkfifo(fifoSnapshot.path(percentEncoded: false), 0o600), 0)
        XCTAssertNil(snapshots.read(widget: "pipe", size: .small))
        XCTAssertEqual(snapshots.write(screen, widget: "pipe", size: .small), .refused)

        let outsideOwner = folder.appending(path: "outside-owner")
        try Data("untouched".utf8).write(to: outsideOwner)
        let ownerPath = widgetsDir.appending(path: "owner")
        try FileManager.default.createSymbolicLink(at: ownerPath, withDestinationURL: outsideOwner)
        XCTAssertFalse(snapshots.belongs(to: "alice"))
        XCTAssertFalse(snapshots.give(to: "alice"))
        XCTAssertEqual(try Data(contentsOf: outsideOwner), Data("untouched".utf8))
        try FileManager.default.removeItem(at: ownerPath)
        try FileManager.default.createDirectory(at: ownerPath, withIntermediateDirectories: true)
        XCTAssertFalse(snapshots.belongs(to: "alice"))
        XCTAssertFalse(snapshots.give(to: "alice"))

        let linkedBase = FileManager.default.temporaryDirectory.appending(path: "widgets-link-base-\(UUID().uuidString)")
        let realTarget = FileManager.default.temporaryDirectory.appending(path: "widgets-link-target-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: linkedBase, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: realTarget, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: linkedBase)
            try? FileManager.default.removeItem(at: realTarget)
        }
        let targetFile = realTarget.appending(path: "stock.small.json")
        try Data(screen.utf8).write(to: targetFile)
        let symlinkFolder = linkedBase.appending(path: "InstantRecordWidgets")
        try FileManager.default.createSymbolicLink(at: symlinkFolder, withDestinationURL: realTarget)

        let linkedSnapshots = WidgetSnapshots(folder: linkedBase)
        XCTAssertNil(linkedSnapshots.read(widget: "stock", size: .small))
        XCTAssertEqual(linkedSnapshots.write(replacement, widget: "stock", size: .small), .refused)
        XCTAssertFalse(linkedSnapshots.belongs(to: "alice"))
        XCTAssertFalse(linkedSnapshots.give(to: "alice"))
        XCTAssertEqual(try Data(contentsOf: targetFile), Data(screen.utf8))

        XCTAssertTrue(linkedSnapshots.clear())
        var st = stat()
        XCTAssertEqual(Darwin.lstat(symlinkFolder.path(percentEncoded: false), &st), -1)
        XCTAssertEqual(errno, ENOENT)
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetFile.path), "clear() must unlink the symlink without deleting its target")
    }

    func testFailedClearDuringAccountSwitchDoesNotWriteNewOwnerOverSurvivingFiles() throws {
        let w = widgets()
        let host = host(w)
        host.front(true)
        host.drawWidgets()
        host.settle()
        XCTAssertTrue(w.snapshots.belongs(to: "/tmp/support.sqlite3"))
        XCTAssertNotNil(w.snapshots.read(widget: "stock", size: .small))

        // Lock one surviving snapshot with UF_IMMUTABLE so snapshots.clear() fails
        // while InstantRecordWidgets itself remains writable (so an ungated give(to:)
        // would have overwritten the owner marker with the new account).
        let stockFile = folder.appending(path: "InstantRecordWidgets/stock.small.json").path(percentEncoded: false)
        XCTAssertEqual(Darwin.chflags(stockFile, UInt32(UF_IMMUTABLE)), 0)
        defer { _ = Darwin.chflags(stockFile, 0) }

        reloaded = []
        host.replace(with: Route("mailbox", ["inbox": "billing"]))
        host.settle()

        XCTAssertEqual(reloaded, ["stock"], "forget() must still reload all widget kinds when clear() fails")
        XCTAssertNotNil(w.snapshots.read(widget: "stock", size: .small), "surviving file stays when clear() fails")
        XCTAssertFalse(
            w.snapshots.belongs(to: "/tmp/billing.sqlite3"),
            "Failed clear() during account switch must not stamp the new owner over surviving snapshots"
        )
        XCTAssertFalse(w.forget(), "forget() must report false when clear() fails")

        // While clear() still fails, Widgets.draw(owner:) must skip rendering and ownership
        // transfer and still reload all widget kinds via its defer guard.
        engine.calls = []
        reloaded = []
        host.drawWidgets()
        host.settle()
        XCTAssertEqual(drawn, [], "Widgets.draw(owner:) must not render widgets when clear() fails")
        XCTAssertFalse(w.snapshots.belongs(to: "/tmp/billing.sqlite3"))
        XCTAssertEqual(reloaded, ["stock"], "Widgets.draw(owner:) must still reload all widget kinds when clear() fails")

        // Unlocking and backgrounding (front(false)) must retry clearing/claiming
        // widget ownership automatically without waiting for another data mutation.
        XCTAssertEqual(Darwin.chflags(stockFile, 0), 0)
        engine.raises = ["render"]
        host.front(false)
        host.settle()
        XCTAssertNil(w.snapshots.read(widget: "stock", size: .small))
        XCTAssertTrue(w.snapshots.belongs(to: "/tmp/billing.sqlite3"))
    }

    func testDrawSkipsRenderAndStillReloadsAllKindsWhenGiveToFailsAfterClearSucceeds() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let parentPath = folder.path(percentEncoded: false)
        // Lock the empty parent folder so snapshots.clear() succeeds (ENOENT on InstantRecordWidgets)
        // while snapshots.give(to:) fails because InstantRecordWidgets cannot be created inside it.
        XCTAssertEqual(Darwin.chflags(parentPath, UInt32(UF_IMMUTABLE)), 0)
        defer { _ = Darwin.chflags(parentPath, 0) }

        let w = widgets(kinds: ["orders": [.small], "stock": [.small]])
        XCTAssertTrue(w.snapshots.clear(), "clear() must succeed when InstantRecordWidgets does not exist")
        XCTAssertFalse(w.snapshots.give(to: "alice"), "give(to:) must fail when parent folder is not writable")

        reloaded = []
        var rendered: [Route] = []
        let ok = w.draw(owner: "alice") { route in
            rendered.append(route)
            return self.screen
        }

        XCTAssertFalse(ok, "Widgets.draw(owner:) must return false when give(to:) fails")
        XCTAssertEqual(rendered, [], "Widgets.draw(owner:) must skip render when give(to:) fails")
        XCTAssertFalse(w.snapshots.belongs(to: "alice"))
        XCTAssertEqual(reloaded, ["orders", "stock"], "Widgets.draw(owner:) must still reload all widget kinds via defer when give(to:) fails")
    }

    func testEnsureClassCProtectionSkipsWhenAlreadyClassCToleratesUnsupportedAndFailsOnOtherErrors() {
        var setCalls: [Int32] = []
        XCTAssertTrue(
            WidgetSnapshots.ensureClassCProtection(
                getClass: { WidgetSnapshots.classCProtection },
                setClass: { setCalls.append($0); return 0 },
                lastError: { 0 }
            )
        )
        XCTAssertEqual(setCalls, [], "Must skip F_SETPROTECTIONCLASS when F_GETPROTECTIONCLASS already returns Class C")

        setCalls = []
        XCTAssertTrue(
            WidgetSnapshots.ensureClassCProtection(
                getClass: { 1 },
                setClass: { setCalls.append($0); return 0 },
                lastError: { 0 }
            )
        )
        XCTAssertEqual(setCalls, [WidgetSnapshots.classCProtection])

        for unsupported in [ENOTSUP, EOPNOTSUPP] {
            setCalls = []
            XCTAssertTrue(
                WidgetSnapshots.ensureClassCProtection(
                    getClass: { -1 },
                    setClass: { setCalls.append($0); return -1 },
                    lastError: { unsupported }
                ),
                "Expected getClass unsupported errno \(unsupported) to be tolerated"
            )
            XCTAssertEqual(setCalls, [])

            setCalls = []
            XCTAssertTrue(
                WidgetSnapshots.ensureClassCProtection(
                    getClass: { 1 },
                    setClass: { setCalls.append($0); return -1 },
                    lastError: { unsupported }
                ),
                "Expected setClass unsupported errno \(unsupported) to be tolerated"
            )
            XCTAssertEqual(setCalls, [WidgetSnapshots.classCProtection])
        }

        for fatal in [EPERM, EACCES, EIO] {
            setCalls = []
            XCTAssertFalse(
                WidgetSnapshots.ensureClassCProtection(
                    getClass: { 1 },
                    setClass: { setCalls.append($0); return -1 },
                    lastError: { fatal }
                ),
                "Expected setClass error \(fatal) to fail on supported volumes"
            )
            XCTAssertEqual(setCalls, [WidgetSnapshots.classCProtection])
        }
    }

    func testDrawDueWidgetsRetainsRetryWhenUnavailableAndRedrawsOnceSyncEnds() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "widgets-unavailable-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let supportDB = dir.appending(path: "support.sqlite3").path(percentEncoded: false)
        let sqliteBytes = Data("SQLite format 3\0payload".utf8)
        let fp = "fp-widget-unavailable"

        engine.bootstrapped = false
        engine.shellFingerprint = fp
        engine.cursorValue = 0
        engine.onOpen = { path in
            if path.contains(".shell.") {
                self.engine.bootstrapped = true
                self.engine.cursorValue = 999 // mismatches grant cursor 42 to force rollback
                return true
            }
            if path == supportDB {
                return false // fail reopen to transition AppHost into .unavailable
            }
            return true
        }

        let w = widgets(wait: 60)
        let host = AppHost(
            engine: engine,
            root: Route("mailbox"),
            views: views,
            store: { _ in AppHost.Store(database: supportDB, endpoint: "http://example.test") },
            exchange: { request in
                if request.contains("/shell?fingerprint=\(fp)") {
                    return "200\n{\"cursor\":42,\"path\":\"/shell/file?token=signed\"}"
                }
                return "200\n"
            },
            download: { _ in (200, sqliteBytes) },
            clock: clock,
            reachability: ManualReachability()
        )
        host.widgets = w
        host.start()
        host.settle()

        // First sync pass transitions AppHost into .unavailable while widgetsDue is still true.
        clock.fire()
        host.settle()
        XCTAssertTrue(host.status.error.contains("Could not reopen local database"), "expected unavailable state, got: \(host.status.error)")

        // drawDueWidgets() while unavailable must not render and must convert widgetsDue into widgetsRetryNeeded.
        engine.calls = []
        reloaded = []
        host.drawWidgets()
        host.settle()
        XCTAssertEqual(drawn, [], "must not render widgets while database is unavailable")
        XCTAssertNil(w.snapshots.read(widget: "stock", size: .small))

        // Another sync pass while still unavailable runs ended() -> drawDueWidgets() and must retain widgetsRetryNeeded.
        host.sync()
        clock.fire()
        host.settle()
        XCTAssertEqual(drawn, [], "ended() while unavailable must not render widgets")

        // Once the database is open again (without waiting for the 60s timer), the next sync completion
        // must immediately redraw widgets via the retained widgetsRetryNeeded flag.
        engine.bootstrapped = true
        engine.shellFingerprint = ""
        engine.cursorValue = 7
        engine.onOpen = nil
        host.start()
        host.settle()
        XCTAssertEqual(drawn, [], "start() schedules deferred draw without rendering immediately")

        clock.fire()
        host.settle()
        XCTAssertEqual(drawn, both, "retained widgetsRetryNeeded must redraw widgets once available and sync ends")
        XCTAssertEqual(reloaded, ["stock"])
        XCTAssertNotNil(w.snapshots.read(widget: "stock", size: .small))

        // After succeeding, widgetsRetryNeeded is cleared so a subsequent sync does not redraw redundantly.
        engine.calls = []
        reloaded = []
        host.sync()
        clock.fire()
        host.settle()
        XCTAssertEqual(drawn, [])
        XCTAssertEqual(reloaded, [])
    }

    func testClearWidgetsHandlesFailingAndSucceedingForgetWithoutRedrawingSignedOutWidgets() throws {
        let w = widgets(wait: 60)
        let host = host(w)
        host.front(true)
        host.drawWidgets()
        host.settle()
        XCTAssertTrue(w.snapshots.belongs(to: "/tmp/support.sqlite3"))
        XCTAssertNotNil(w.snapshots.read(widget: "stock", size: .small))

        // Queue a pending widget draw, then make forget() fail by locking a snapshot file.
        engine.noticeAfter = ["action": "records_changed"]
        host.perform("archive", on: Route("mailbox"))
        host.settle()

        let stockFile = folder.appending(path: "InstantRecordWidgets/stock.small.json").path(percentEncoded: false)
        XCTAssertEqual(Darwin.chflags(stockFile, UInt32(UF_IMMUTABLE)), 0)
        defer { _ = Darwin.chflags(stockFile, 0) }

        reloaded = []
        engine.calls = []
        host.clearWidgets()
        host.settle()
        XCTAssertEqual(reloaded, ["stock"], "clearWidgets() must still reload widget timelines when forget() returns false")
        XCTAssertEqual(drawn, [])

        // Pending draw flags were cleared, so neither drawWidgets() nor leaving the foreground redraws signed-out widgets.
        reloaded = []
        engine.calls = []
        host.drawWidgets()
        host.front(false)
        host.settle()
        XCTAssertEqual(drawn, [], "signed-out widgets must not be redrawn after a failing clearWidgets()")
        XCTAssertEqual(reloaded, [])

        // Unlocking and calling clearWidgets() again succeeds cleanly and still does not redraw.
        XCTAssertEqual(Darwin.chflags(stockFile, 0), 0)
        reloaded = []
        engine.calls = []
        host.clearWidgets()
        host.settle()
        XCTAssertEqual(reloaded, ["stock"])
        XCTAssertNil(w.snapshots.read(widget: "stock", size: .small))
        XCTAssertFalse(w.snapshots.belongs(to: "/tmp/support.sqlite3"))

        host.drawWidgets()
        host.settle()
        XCTAssertEqual(drawn, [])

        // Clearing with no widgets attached is a clean no-op.
        let plain = self.host(nil)
        plain.clearWidgets()
        plain.settle()
    }
}
