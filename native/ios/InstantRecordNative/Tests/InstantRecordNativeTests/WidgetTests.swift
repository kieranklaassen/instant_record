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
        let kinds = ["row", "stack", "spacer", "text", "date", "image", "label", "labeled", "gauge", "progress", "divider", "grid", "layers", "fit", "card", "shape", "gradient", "chart", "countdown", "countup", "table", "avatar", "toggle", "web", "swift", "unheard"]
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
        XCTAssertFalse(WidgetNodeView.modifiers.contains("copyable"))
    }
}
