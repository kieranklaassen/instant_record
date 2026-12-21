@testable import InstantRecordNative
import SwiftUI
import WebKit
import XCTest

final class HybridConfigTests: XCTestCase {
    private let server = URL(string: "http://localhost:3999")!
    private let json = ##"{"start":"/b","tint":{"light":"#112233","dark":"#AABBCC"},"later":1,"tabs":[{"title":"A","titles":{"nl":"Aa"},"path":"/a","icon":"star","key":"a","later":false},{"title":"No path"},{"title":"B","path":"/b","screen":"mailbox"},{"title":"C","path":"/c","screen":"notes"}]}"##

    private func config(_ languages: [String] = ["en"]) -> HybridConfig { HybridConfig(json: Data(json.utf8), languages: languages)! }
    private func defaults() -> UserDefaults {
        let name = "hybrid-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    func testReadsWhatItKnowsAndDropsATabWithNoPath() {
        let config = config()
        XCTAssertEqual(config.tabs.map(\.path), ["/a", "/b", "/c"])
        XCTAssertEqual(config.tabs[0].icon, "star")
        XCTAssertEqual(config.entryPath, "/b")
        XCTAssertEqual(config.tint?.dark, 0xAABBCC)
    }

    func testATitleInThePhonesLanguageWins() {
        XCTAssertEqual(config(["nl-BE"]).tabs[0].title, "Aa")
        XCTAssertEqual(config(["en"]).tabs[0].title, "A")
    }

    func testATabLeadingToAnotherServerIsDropped() {
        XCTAssertNil(HybridConfig(json: Data(#"{"tabs":[{"title":"X","path":"//evil.test/"}]}"#.utf8)))
    }

    func testTheAppsFirstScreenDrawsItsTabAndNoOther() {
        XCTAssertEqual(config().screenTab(root: "mailbox"), 1)
        XCTAssertEqual(config().screenTab(root: "notes"), 2)
        XCTAssertNil(config().screenTab(root: "other"))
        XCTAssertNil(config().screenTab(root: nil))
    }

    func testWhatIsNotAGoodConfigKeepsTheOneThatWas() {
        var answer = "200\n" + json
        let store = HybridConfigStore(server: server, defaults: defaults(), exchange: { _ in answer })
        XCTAssertNotNil(store.fetch())
        for bad in ["0\n", "404\n{\"error\":\"missing\"}", "200\n<html>", "200\n{\"tabs\":[]}", "500\n" + json] {
            answer = bad
            XCTAssertNil(store.fetch(), bad)
            XCTAssertEqual(store.kept()?.tabs.count, 3, bad)
        }
    }

    func testOneServersConfigIsNotAnothers() {
        let shared = defaults()
        _ = HybridConfigStore(server: server, defaults: shared, exchange: { [json] _ in "200\n" + json }).fetch()
        XCTAssertNil(HybridConfigStore(server: URL(string: "http://other.test")!, defaults: shared, exchange: { _ in "0\n" }).kept())
    }

    @MainActor func testADeployedTabAppearsAndAKeptTabKeepsItsWebView() async {
        var answer = #"200\#n{"tabs":[{"title":"A","path":"/a"}]}"#
        let host = HybridHost(site: HybridSite(server: server, data: .nonPersistent(), outside: { _ in }), app: nil, screens: [], views: Screens(), defaults: defaults(), exchange: { _ in answer })
        await host.refresh()
        XCTAssertEqual(host.shown.map(\.tab.path), ["/a"])
        let page = host.shown[0].page
        answer = #"200\#n{"tabs":[{"title":"A2","path":"/a"},{"title":"N","path":"/n","screen":"unknown"}]}"#
        await host.refresh()
        XCTAssertEqual(host.shown.map(\.tab.title), ["A2", "N"])
        XCTAssertTrue(host.shown[0].page === page)
        XCTAssertNotNil(host.shown[1].page, "a screen this app lacks is its path")
    }

    @MainActor func testARegisteredScreenDrawsItsTab() async {
        let app = AppHost(engine: FakeEngine(), root: Route("mailbox"), store: { _ in AppHost.Store(database: "d", endpoint: "e") }, reachability: ManualReachability())
        let host = HybridHost(site: HybridSite(server: server, data: .nonPersistent(), outside: { _ in }), app: app, screens: [], views: Screens(), defaults: defaults(), exchange: { [json] _ in "200\n" + json })
        await host.refresh()
        guard case .screen(let drawn) = host.shown[1].kind else { return XCTFail("a page") }
        XCTAssertTrue(drawn === app)
        XCTAssertNil(host.shown[1].page)
        XCTAssertNotNil(host.shown[2].page)
    }

    private func places(_ routes: String) -> [HybridConfig.Place] {
        HybridConfig(json: Data((#"{"tabs":[{"title":"A","path":"/"}],"routes":"# + routes + "}").utf8))!.routes
    }

    func testARouteMatchesWholeAddresses() {
        let place = places(#"[{"path":"/inbox/:id","screen":"thread","sheet":true}]"#)[0]
        func route(_ path: String) -> Route? { place.route(for: URL(string: path, relativeTo: server)!) }
        XCTAssertTrue(place.sheet)
        XCTAssertEqual(route("/inbox/7/?a=1&id=9"), Route("thread", ["id": "7", "a": "1"]))
        XCTAssertNil(route("/inbox"))
        XCTAssertNil(route("/inbox/7/edit"))
        XCTAssertNil(route("/other/7"))
    }

    func testARouteMustSayWhatItOpensOnce() {
        XCTAssertEqual(places(#"[{"path":"/a"},{"path":"/b","screen":"s","view":"V"},{"path":"//evil","view":"V"},{"path":"/c","view":"V"}]"#).map(\.path), ["/c"])
    }

    func testAnOlderAppLeavesOutThePlacesItLacks() {
        var views = Screens()
        views.register("Map") { _, _ in EmptyView() }
        let config = HybridConfig(json: Data(#"{"tabs":[{"path":"/"}],"routes":[{"path":"/m","view":"Map"},{"path":"/n","view":"New"},{"path":"/t","screen":"thread"}]}"#.utf8))!
        XCTAssertEqual(config.places(screens: [], views: views).map(\.path), ["/m"])
        XCTAssertEqual(config.places(screens: ["thread"], views: Screens()).map(\.path), ["/t"])
    }

    @MainActor func testASwiftViewDrawsATabOnlyWhereItIsRegistered() async {
        let json = #"200\#n{"tabs":[{"title":"A","path":"/a","view":"Map"},{"title":"B","path":"/b","view":"New"}]}"#
        var views = Screens()
        views.register("Map") { _, _ in EmptyView() }
        let host = HybridHost(site: HybridSite(server: server, data: .nonPersistent(), outside: { _ in }), app: nil, screens: [], views: views, defaults: defaults(), exchange: { _ in json })
        await host.refresh()
        XCTAssertNil(host.shown[0].page)
        XCTAssertNotNil(host.shown[1].page)
    }

    @MainActor func testOnlyRubysOwnScreensAreAskedOfRuby() {
        let engine = FakeEngine()
        let app = AppHost(engine: engine, root: Route("mailbox"), store: { _ in AppHost.Store(database: "d", endpoint: "e") }, exchange: { _ in "0\n" }, reachability: ManualReachability())
        app.start()
        app.path = [.page("/orders"), .view("Map")]
        app.perform("tap", on: .view("Map"))
        app.visited([Route("thread", ["id": "7"]), .page("/x")], in: ObjectIdentifier(self))
        app.settle()
        XCTAssertFalse(engine.calls.contains { $0.contains("page:") || $0.contains("swift:") }, "\(engine.calls)")
        XCTAssertTrue(engine.calls.contains { $0.hasPrefix("render thread") }, "\(engine.calls)")
    }

    @MainActor func testAScreenAWebPageOpenedIsToldOnce() {
        let engine = FakeEngine()
        let app = AppHost(engine: engine, root: Route("mailbox"), store: { _ in AppHost.Store(database: "d", endpoint: "e") }, exchange: { _ in "0\n" }, reachability: ManualReachability())
        app.start()
        let thread = Route("thread", ["id": "7"])
        app.visited([thread], in: ObjectIdentifier(self))
        app.visited([thread], in: ObjectIdentifier(self))
        app.visited([], in: ObjectIdentifier(self))
        app.settle()
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action thread") }.count, 1, "\(engine.calls)")
        XCTAssertNil(app.screens[thread])
    }

    @MainActor func testTheFirstRouteThatMatchesDecidesAlsoThatItIsAPage() {
        let site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        site.use(places(#"[{"path":"/p/new","page":true},{"path":"/p/:id","screen":"p"}]"#))
        XCTAssertNil(site.place(at: URL(string: "/p/new", relativeTo: server)!))
        XCTAssertEqual(site.place(at: URL(string: "/p/7", relativeTo: server)!)?.route, Route("p", ["id": "7"]))
        XCTAssertNil(site.place(at: URL(string: "http://evil.test/p/7")!))
    }

    @MainActor func testATabThatGoesTakesItsOpenScreensAlong() async {
        let engine = FakeEngine()
        let app = AppHost(engine: engine, root: Route("mailbox"), store: { _ in AppHost.Store(database: "d", endpoint: "e") }, exchange: { _ in "0\n" }, reachability: ManualReachability())
        app.start()
        var answer = #"200\#n{"tabs":[{"title":"A","path":"/a"},{"title":"B","path":"/b"}]}"#
        let host = HybridHost(site: HybridSite(server: server, data: .nonPersistent(), outside: { _ in }), app: app, screens: [], views: Screens(), defaults: defaults(), exchange: { _ in answer })
        await host.refresh()
        app.visited([Route("thread")], in: ObjectIdentifier(host.shown[1].page!))
        answer = #"200\#n{"tabs":[{"title":"A","path":"/a"}]}"#
        await host.refresh()
        engine.calls = []
        app.perform("tap", on: Route("mailbox"))
        app.settle()
        XCTAssertFalse(engine.calls.contains { $0.hasPrefix("render thread") }, "\(engine.calls)")
    }

    @MainActor func testTheEntryOpensOnTheFirstLaunch() async {
        let json = #"200\#n{"start":"/welcome","tabs":[{"title":"A","path":"/"},{"title":"B","path":"/b"}]}"#
        let host = HybridHost(site: HybridSite(server: server, data: .nonPersistent(), outside: { _ in }), app: nil, screens: [], views: Screens(), defaults: defaults(), exchange: { _ in json })
        let bare = host.shown[0].page
        await host.refresh()
        XCTAssertFalse(host.shown[0].page === bare)
    }

    @MainActor func testConvenienceInitForwardsPrepareToConfigFetch() async {
        final class RecordedRequests: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [URLRequest] = []
            func append(_ request: URLRequest) { lock.withLock { items.append(request) } }
            var all: [URLRequest] { lock.withLock { items } }
        }

        let recorded = RecordedRequests()
        let host = HybridHost(
            server: URL(string: "http://127.0.0.1:9")!,
            mount: "/custom_mount",
            prepare: { request in
                request.setValue("Bearer config-token", forHTTPHeaderField: "Authorization")
                recorded.append(request)
            }
        )

        await host.refresh()

        let requests = recorded.all
        XCTAssertEqual(1, requests.count)
        XCTAssertEqual("/custom_mount/native/config", requests.first?.url?.path)
        XCTAssertEqual("GET", requests.first?.httpMethod)
        XCTAssertEqual("Bearer config-token", requests.first?.value(forHTTPHeaderField: "Authorization"))
    }

    @MainActor func testSelectionFollowsEntryPathAndFallsBackSafelyWhenTabsChange() async {
        var answer = #"200\#n{"start":"/b","tabs":[{"title":"A","path":"/a"},{"title":"B","path":"/b"},{"title":"C","path":"/c"}]}"#
        let host = HybridHost(site: HybridSite(server: server, data: .nonPersistent(), outside: { _ in }), app: nil, screens: [], views: Screens(), defaults: defaults(), exchange: { _ in answer })

        await host.refresh()
        XCTAssertEqual(host.selected, host.shown[1].id)

        // Keeping a user-selected tab preserves selection across refresh.
        host.selected = host.shown[2].id
        answer = #"200\#n{"start":"/b","tabs":[{"title":"A","path":"/a"},{"title":"B","path":"/b"},{"title":"C2","path":"/c"}]}"#
        await host.refresh()
        XCTAssertEqual(host.selected, host.shown[2].id)

        // Removing the selected tab falls back to entryPath when present.
        answer = #"200\#n{"start":"/b","tabs":[{"title":"A","path":"/a"},{"title":"B","path":"/b"}]}"#
        await host.refresh()
        XCTAssertEqual(host.selected, host.shown[1].id)

        // When selected tab is removed and entryPath matches no tab, fall back to the first tab.
        answer = #"200\#n{"start":"/welcome","tabs":[{"title":"D","path":"/d"},{"title":"E","path":"/e"}]}"#
        await host.refresh()
        XCTAssertEqual(host.selected, host.shown[0].id)
    }

    func testEntryPathRejectsUnsafePathsAndFallsBackToFirstTab() throws {
        let unsafeEntries = [
            "//evil.test/home",
            "/bad\\path",
            "/has space",
            "/a\nb",
            "/a\rb",
            "/a\tb",
            "/a\0b",
            "/a\u{7F}b",
            "https://evil.test/",
            "relative",
            "",
        ]
        for entry in unsafeEntries {
            let payload: [String: Any] = [
                "start": entry,
                "tabs": [["title": "First", "path": "/first"]],
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            let parsed = try XCTUnwrap(HybridConfig(json: data), "entry: \(entry.debugDescription)")
            XCTAssertEqual(parsed.entryPath, "/first", "unsafe start \(entry.debugDescription) must fall back")
        }

        for safe in ["/welcome", "/orders?state=open"] {
            let payload: [String: Any] = [
                "start": safe,
                "tabs": [["title": "First", "path": "/first"]],
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            let parsed = try XCTUnwrap(HybridConfig(json: data))
            XCTAssertEqual(parsed.entryPath, safe)
        }
    }

    func testTabDropsPathsWithBackslashesWhitespaceOrControlChars() throws {
        let payload: [String: Any] = [
            "tabs": [
                ["title": "Proto", "path": "//evil.test/x"],
                ["title": "Backslash", "path": "/bad\\path"],
                ["title": "Space", "path": "/has space"],
                ["title": "LF", "path": "/a\nb"],
                ["title": "CR", "path": "/a\rb"],
                ["title": "Tab", "path": "/a\tb"],
                ["title": "Null", "path": "/a\0b"],
                ["title": "Del", "path": "/a\u{7F}b"],
                ["title": "OK", "path": "/ok"],
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let parsed = try XCTUnwrap(HybridConfig(json: data))
        XCTAssertEqual(parsed.tabs.map(\.path), ["/ok"])
    }

    func testHybridConfigStoreNormalizesMountSafely() {
        let validResponse = "200\n" + json
        let cases: [(mount: String, expectedURL: String)] = [
            ("/", "http://localhost:3999/native/config"),
            ("", "http://localhost:3999/native/config"),
            ("///", "http://localhost:3999/native/config"),
            ("/instant_record", "http://localhost:3999/instant_record/native/config"),
            ("/instant_record/", "http://localhost:3999/instant_record/native/config"),
            ("instant_record", "http://localhost:3999/instant_record/native/config"),
            ("instant_record/", "http://localhost:3999/instant_record/native/config"),
            ("/nested/mount/", "http://localhost:3999/nested/mount/native/config"),
        ]
        for (mount, expectedURL) in cases {
            var requested: [String] = []
            let store = HybridConfigStore(server: server, mount: mount, defaults: defaults(), exchange: { request in
                requested.append(request)
                return validResponse
            })
            XCTAssertNotNil(store.fetch(), "mount=\(mount)")
            XCTAssertEqual(requested, ["GET \(expectedURL)\n"], "mount=\(mount)")
        }

        for unsafeMount in [
            "/bad\\mount",
            "/bad\nmount",
            "/bad mount",
            "/bad\0mount",
            "/instant_record?x=1",
            "/?x=1",
            "/instant_record#frag",
            "/#frag",
            "/a//b",
            "a//b",
            ".",
            "..",
            "/.",
            "/..",
            "/a/./b",
            "/a/../b",
            "/instant_record/..",
            "/a/../\u{0301}b",
            "/a?\u{0301}x=1",
            "/a#\u{0301}frag",
            "/a//\u{0301}b",
            "/a\\\u{0301}b",
        ] {
            var called = false
            let store = HybridConfigStore(server: server, mount: unsafeMount, defaults: defaults(), exchange: { _ in
                called = true
                return validResponse
            })
            XCTAssertNil(store.fetch(), "unsafe mount \(unsafeMount.debugDescription) must be rejected")
            XCTAssertFalse(called, "unsafe mount \(unsafeMount.debugDescription) must not call exchange")
        }
    }

    func testRootPlacePatternMatchesOnlySingleSlashAndAlignsWithParams() throws {
        let place = try XCTUnwrap(places(#"[{"path":"/","screen":"home"}]"#).first)
        XCTAssertEqual(place.pattern, "^/$")

        let regex = try NSRegularExpression(pattern: place.pattern)
        func regexMatches(_ candidate: String) -> Bool {
            regex.firstMatch(in: candidate, range: NSRange(candidate.startIndex..., in: candidate)) != nil
        }

        XCTAssertTrue(regexMatches("/"))
        XCTAssertFalse(regexMatches("//"))
        XCTAssertFalse(regexMatches("///"))
        XCTAssertFalse(regexMatches("/a"))
        XCTAssertFalse(regexMatches(""))

        XCTAssertEqual(place.params(for: URL(string: "http://localhost:3999/")!), [:])
        XCTAssertEqual(place.params(for: URL(string: "http://localhost:3999")!), [:])
        XCTAssertEqual(place.params(for: URL(string: "http://localhost:3999/?tab=1")!), ["tab": "1"])
        XCTAssertNil(place.params(for: URL(string: "http://localhost:3999//")!))
        XCTAssertNil(place.params(for: URL(string: "http://localhost:3999///")!))
        XCTAssertNil(place.params(for: URL(string: "http://localhost:3999/a")!))
    }

    func testMalformedRoutePathsAreRejected() throws {
        let payload: [String: Any] = [
            "tabs": [["title": "Home", "path": "/"]],
            "routes": [
                ["path": "/:", "screen": "bad1"],
                ["path": "/orders/:", "screen": "bad2"],
                ["path": "/orders/:/edit", "screen": "bad3"],
                ["path": "/orders/::id", "screen": "bad4"],
                ["path": "/orders/:id?foo=1", "screen": "bad5"],
                ["path": "/orders/:id#top", "screen": "bad6"],
                ["path": "/orders\\:id", "screen": "bad7"],
                ["path": "/orders/a b", "screen": "bad8"],
                ["path": "/orders/a\nb", "screen": "bad9"],
                ["path": "/orders//edit", "screen": "bad10"],
                ["path": "//evil.test/orders", "screen": "bad11"],
                ["path": "/.", "screen": "bad12"],
                ["path": "/..", "screen": "bad13"],
                ["path": "/orders/.", "screen": "bad14"],
                ["path": "/orders/..", "screen": "bad15"],
                ["path": "/orders/./edit", "screen": "bad16"],
                ["path": "/orders/../admin", "screen": "bad17"],
                ["path": "/orders/../\u{0301}admin", "screen": "bad18"],
                ["path": "/orders/.\u{0301}/../\u{0301}admin", "screen": "bad19"],
                ["path": "/orders?\u{0301}a=1", "screen": "bad20"],
                ["path": "/orders#\u{0301}top", "screen": "bad21"],
                ["path": "/orders//\u{0301}edit", "screen": "bad22"],
                ["path": "/orders/:a:\u{0301}b", "screen": "bad23"],
                ["path": "/", "screen": "home"],
                ["path": "/orders/:id", "screen": "order"],
                ["path": "/items/a:b", "screen": "item"],
                ["path": "/orders/:order_id/edit", "screen": "edit"],
                ["path": "/v1.0/orders", "screen": "versioned"],
                ["path": "/items/..draft", "screen": "dotted"],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let parsed = try XCTUnwrap(HybridConfig(json: data))
        XCTAssertEqual(parsed.routes.map(\.path), ["/", "/orders/:id", "/items/a:b", "/orders/:order_id/edit", "/v1.0/orders", "/items/..draft"])
        XCTAssertNil(HybridConfig.Place(path: "/orders/../admin", screen: "bad", view: nil, sheet: false).params(for: URL(string: "http://localhost:3999/orders/../admin")!))
        XCTAssertNil(HybridConfig.Place(path: "/orders/.", screen: "bad", view: nil, sheet: false).params(for: URL(string: "http://localhost:3999/orders/.")!))

        let combiningLiteral = HybridConfig.Place(path: "/\u{0301}orders", screen: "comb", view: nil, sheet: false)
        XCTAssertEqual(combiningLiteral.pattern, "^/\u{0301}orders/?$")
        XCTAssertEqual(combiningLiteral.params(for: URL(string: "http://localhost:3999/%CC%81orders")!), [:])

        let combiningParam = HybridConfig.Place(path: "/orders/:\u{0301}id", screen: "combParam", view: nil, sheet: false)
        XCTAssertEqual(combiningParam.pattern, "^/orders/[^/]+/?$")
        XCTAssertEqual(combiningParam.params(for: URL(string: "http://localhost:3999/orders/42")!), ["\u{0301}id": "42"])
    }

    func testPlaceParamsHandlesPercentDecodingInvalidEncodingAndPatternConsistency() throws {
        let place = try XCTUnwrap(places(#"[{"path":"/inbox/:id","screen":"thread"}]"#).first)
        let regex = try NSRegularExpression(pattern: place.pattern)
        func regexMatches(_ candidate: String) -> Bool {
            regex.firstMatch(in: candidate, range: NSRange(candidate.startIndex..., in: candidate)) != nil
        }

        XCTAssertEqual(place.params(for: URL(string: "http://localhost:3999/inbox/a%20b")!), ["id": "a b"])
        XCTAssertEqual(place.params(for: URL(string: "http://localhost:3999/inbox/caf%C3%A9")!), ["id": "café"])
        XCTAssertEqual(place.params(for: URL(string: "http://localhost:3999/inbox/a%2Fb")!), ["id": "a/b"])
        XCTAssertEqual(place.params(for: URL(string: "http://localhost:3999/inbox/7/")!), ["id": "7"])
        XCTAssertNil(place.params(for: URL(string: "http://localhost:3999/inbox/%FF")!))

        for rejected in ["//inbox/7", "/inbox//7", "/inbox/7//", "/inbox/", "/"] {
            XCTAssertFalse(regexMatches(rejected), "pattern should reject \(rejected)")
            XCTAssertNil(place.params(for: URL(string: "http://localhost:3999" + rejected)!), "params should reject \(rejected)")
        }

        let malformed = HybridConfig.Place(path: "/:", screen: "bad", view: nil, sheet: false)
        XCTAssertNil(malformed.params(for: URL(string: "http://localhost:3999/7")!))
    }

    func testTabTitleBCP47CaseInsensitiveAndMultiSubtagFallback() throws {
        let data = Data(#"""
        {
          "tabs": [{
            "title": "Home",
            "titles": {
              "zh-Hans": "简体中文",
              "zh": "中文",
              "pt-br": "Início",
              "FR": "Accueil",
              "es_MX": "Inicio MX"
            },
            "path": "/"
          }]
        }
        """#.utf8)

        func title(for languages: [String]) throws -> String {
            try XCTUnwrap(HybridConfig(json: data, languages: languages)).tabs[0].title
        }

        XCTAssertEqual(try title(for: ["zh-Hans-CN"]), "简体中文")
        XCTAssertEqual(try title(for: ["zh-Hant-TW"]), "中文")
        XCTAssertEqual(try title(for: ["zh-hans-sg"]), "简体中文")
        XCTAssertEqual(try title(for: ["zh_Hans_CN"]), "简体中文")
        XCTAssertEqual(try title(for: ["pt-BR"]), "Início")
        XCTAssertEqual(try title(for: ["fr-CA"]), "Accueil")
        XCTAssertEqual(try title(for: ["es-mx"]), "Inicio MX")
        XCTAssertEqual(try title(for: ["de-DE", "pt-BR", "fr-FR"]), "Início")
        XCTAssertEqual(try title(for: ["de-DE"]), "Home")
        XCTAssertEqual(try title(for: [""]), "Home")
    }

    func testHexRequiresStrictlySixASCIIHexDigits() throws {
        XCTAssertEqual(HybridConfig.hex("#000000"), 0x000000)
        XCTAssertEqual(HybridConfig.hex("#112233"), 0x112233)
        XCTAssertEqual(HybridConfig.hex("#aAbBcC"), 0xAABBCC)
        XCTAssertEqual(HybridConfig.hex("#ffffff"), 0xFFFFFF)

        for invalid in [
            "#+12345",
            "#-12345",
            "# 12345",
            "#12345",
            "#1234567",
            "112233",
            "#12345g",
            "#12345\u{0301}6",
            "#\u{FF10}\u{FF11}\u{FF12}\u{FF13}\u{FF14}\u{FF15}",
            "",
        ] {
            XCTAssertNil(HybridConfig.hex(invalid), "hex must reject \(invalid.debugDescription)")
        }

        let payload = Data(##"{"tint":"#+12345","tabs":[{"title":"Home","path":"/"}]}"##.utf8)
        let parsed = try XCTUnwrap(HybridConfig(json: payload))
        XCTAssertNil(parsed.tint)
    }
}
