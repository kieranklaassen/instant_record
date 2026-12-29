@testable import InstantRecordNative
import os
import WebKit
import XCTest

/// An engine that answers pages as the compiled app does, and keeps what it
/// was asked.
private final class PageEngine: Engine {
    private let lock = NSLock()
    private var kept: [String] = []
    private var note = ""
    var asked: [String] { lock.withLock { kept } }
    func boot(database: String) -> Bool { true }
    func open(database: String) -> Bool { true }
    func notice() -> String { lock.withLock { note } }
    func error() -> String { "" }
    func onExchange(_ answer: @escaping (String) -> String) {}
    func call(_ entry: String, _ input: String) -> String? {
        if entry == "routes" {
            return [
                "GET /orders",
                "PATCH /orders",
                "GET /orders/:id",
                "POST /pay",
                "POST /out",
                "POST /redirect-file",
                "POST /redirect-js",
                "POST /redirect-blank",
                "POST /redirect-307-server",
                "POST /redirect-308-server",
                "POST /redirect-307-get-only",
                "POST /redirect-308-get-only",
                "POST /redirect-307-local",
                "POST /redirect-308-local",
                "POST /redirect-307-chain",
                "POST /step2",
                "POST /step2-303",
                "GET /redirect-307-server",
                "GET /redirect-308-local",
                "GET /compiled-only",
                "POST /ota-to-compiled",
                "POST /ota-to-release",
                "GET /head-rack",
                "GET /head-body",
                "GET /cookies/set",
                "GET /cookies/clear-space",
                "GET /cookies/clear-neg",
                "GET /cookies/echo",
            ].joined(separator: "\n")
        }
        if entry == "notices" {
            lock.withLock { kept.append("notices " + input) }
            return input.contains("blank") ? "{\"ok\":false,\"error\":\"Title can't be blank\"}" : "{\"ok\":true,\"notices\":[]}"
        }
        guard entry == "request" else { return "" }
        lock.withLock { kept.append(input) }
        let line = input.components(separatedBy: "\r\n")[0]
        let body = input.components(separatedBy: "\r\n\r\n").dropFirst().joined(separator: "\r\n\r\n")
        switch line {
        case "GET /orders HTTP/1.1": return "200\nContent-Type: text/html\n\n<title>Orders</title><body><h1>two orders</h1><div data-native='{\"navbar\":{\"title\":\"Orders\",\"pullToRefresh\":true,\"buttons\":[],\"segments\":[]}}'></div><form method=\"post\" action=\"/orders\"><input name=\"name\" value=\"tea &amp; milk\"><input type=\"hidden\" name=\"_method\" value=\"patch\"><button id=\"go\">Go</button></form></body>"
        case "PATCH /orders HTTP/1.1": lock.withLock { note = "records_changed" }; return "302\nLocation: /orders/1\nSet-Cookie: s=1; path=/\n\n"
        case "POST /pay HTTP/1.1": return "303\nLocation: https://pay.test/x\n\n"
        case "POST /out HTTP/1.1": return "303\nLocation: /account\n\n"
        case "POST /redirect-file HTTP/1.1": return "303\nLocation: file:///orders\n\n"
        case "POST /redirect-js HTTP/1.1": return "303\nLocation: javascript:alert(1)\n\n"
        case "POST /redirect-blank HTTP/1.1": return "303\nLocation: about:blank\n\n"
        case "POST /redirect-307-server HTTP/1.1": return "307\nLocation: /account\n\n"
        case "POST /redirect-308-server HTTP/1.1": return "308\nLocation: /account\n\n"
        case "POST /redirect-307-get-only HTTP/1.1": return "307\nLocation: /orders/1\n\n"
        case "POST /redirect-308-get-only HTTP/1.1": return "308\nLocation: /orders/1\n\n"
        case "POST /redirect-307-local HTTP/1.1": return "307\nLocation: /step2\n\n"
        case "POST /redirect-308-local HTTP/1.1": return "308\nLocation: /step2\n\n"
        case "POST /redirect-307-chain HTTP/1.1": return "307\nLocation: /step2-303\n\n"
        case "POST /step2 HTTP/1.1": return "200\nContent-Type: text/plain\n\nstep2:\(body)"
        case "POST /step2-303 HTTP/1.1": return "303\nLocation: /orders/1\n\n"
        case "GET /redirect-307-server HTTP/1.1": return "307\nLocation: /account\n\n"
        case "GET /redirect-308-local HTTP/1.1": return "308\nLocation: /orders/1\n\n"
        case "GET /compiled-only HTTP/1.1": return "200\nContent-Type: text/html\n\n<h1>compiled only</h1>"
        case "POST /ota-to-compiled HTTP/1.1": return "303\nLocation: /compiled-only\n\n"
        case "POST /ota-to-release HTTP/1.1": return "303\nLocation: /release-only\n\n"
        case "HEAD /head-rack HTTP/1.1": return "200\nContent-Type: text/html; charset=utf-8\nContent-Length: 42\n\n"
        case "HEAD /head-body HTTP/1.1": return "200\nContent-Type: text/html\n\n<p>hello</p>"
        case "GET /orders/1 HTTP/1.1": return "200\n\n<title>One</title><h1>order one</h1>"
        case "GET /cookies/set HTTP/1.1": return "200\r\nSet-Cookie:  sess = a=b ; HttpOnly; Secure; Path=/\r\nSet-Cookie: keep=yes; Max-Age=abc\r\nSet-Cookie:  =ignored\r\nSet-Cookie: ; Path=/\r\n\r\nset"
        case "GET /cookies/clear-space HTTP/1.1": return "200\r\nSet-Cookie: sess=gone; max-age = 0\r\n\r\ncleared"
        case "GET /cookies/clear-neg HTTP/1.1": return "200\r\nSet-Cookie: keep=gone; Max-Age=-10\r\n\r\ncleared"
        case "GET /cookies/echo HTTP/1.1": return "200\r\n\r\necho"
        default: return "404\n\nnothing"
        }
    }
}

private final class StubURLProtocol: URLProtocol {
    enum Action {
        case respond(HTTPURLResponse, Data, URLCache.StoragePolicy)
        case respondRaw(URLResponse, Data)
        case finishWithoutResponse(Data)
        case deferred(@Sendable () -> (HTTPURLResponse, Data, URLCache.StoragePolicy), afterDeliver: (@Sendable () -> Void)? = nil)
        case redirect(URLRequest, HTTPURLResponse)
        case fail(Error)
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var handler: ((URLRequest) -> Action)?
    private nonisolated(unsafe) static var stopHandler: (@Sendable (URLRequest) -> Void)?

    static func use(_ block: ((URLRequest) -> (HTTPURLResponse, Data)?)?) {
        lock.withLock {
            stopHandler = nil
            handler = block.map { fn in
                { request in
                    if let result = fn(request) { return .respond(result.0, result.1, .notAllowed) }
                    return .fail(URLError(.cannotConnectToHost))
                }
            }
        }
    }

    static func useAction(_ block: ((URLRequest) -> Action)?) {
        lock.withLock {
            stopHandler = nil
            handler = block
        }
    }

    static func onStop(_ block: (@Sendable (URLRequest) -> Void)?) {
        lock.withLock { stopHandler = block }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let block = Self.lock.withLock { Self.handler }
        guard let action = block?(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        switch action {
        case let .respond(response, data, policy):
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: policy)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case let .respondRaw(response, data):
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
            client?.urlProtocolDidFinishLoading(self)
        case let .finishWithoutResponse(data):
            if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
            client?.urlProtocolDidFinishLoading(self)
        case let .deferred(produce, afterDeliver):
            nonisolated(unsafe) let proto = self
            DispatchQueue.global().async {
                let (response, data, policy) = produce()
                proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: policy)
                proto.client?.urlProtocol(proto, didLoad: data)
                proto.client?.urlProtocolDidFinishLoading(proto)
                afterDeliver?()
            }
        case let .redirect(next, response):
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        case let .fail(error):
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {
        let block = Self.lock.withLock { Self.stopHandler }
        block?(request)
    }
}

@MainActor
final class LocalPagesTests: XCTestCase {
    // Nothing answers here: whatever is drawn was drawn on the device.
    private let server = URL(string: "http://localhost:1")!
    private var engine: PageEngine!
    private var app: AppHost!
    private var site: HybridSite!
    private var pages: LocalPages!
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        engine = PageEngine()
        app = AppHost(engine: engine, root: Route("mailbox"), store: { _ in AppHost.Store(database: "d", endpoint: "e") }, exchange: { _ in "0\n" }, reachability: ManualReachability())
        app.start()
        site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        try? FileManager.default.createDirectory(at: folder.appending(path: "Pages/assets"), withIntermediateDirectories: true)
        try? Data("body{}".utf8).write(to: folder.appending(path: "Pages/assets/a.css"))
        try? Data("secret".utf8).write(to: folder.appending(path: "secret.css"))
        pages = LocalPages(app: app, server: server, bundled: folder.appending(path: "Pages"), copies: folder.appending(path: "copies"))
        site.draw(with: app, pages: pages)
    }

    override func tearDown() async throws {
        StubURLProtocol.use(nil)
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func post(_ path: String, _ body: String, origin: String = "instant-record://app", turbo: Bool = false) async -> LocalPages.Answer {
        var request = URLRequest(url: URL(string: "instant-record://app" + path)!)
        request.httpMethod = "POST"
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        if turbo { request.setValue("1", forHTTPHeaderField: "X-Turbo-Request-Id") }
        request.httpBody = Data(body.utf8)
        return await pages.answer(request)
    }

    // The gem's engine is not compiled, so the host takes these.
    func testAFormThatChangesAWriteReachesTheLibraryAndGoesBackToItsPage() async {
        let fields = "record_type=Order&record_id=o-1&return_to=%2Forders"
        let answer = await post("/instant_record/sync_notices/writes/amend", fields + "&overrides%5Btitle%5D=tea+%26+milk")
        XCTAssertEqual(200, answer.status)
        XCTAssertTrue(String(decoding: answer.body, as: UTF8.self).contains("two orders"))
        let told = engine.asked.first { $0.hasPrefix("notices ") } ?? ""
        XCTAssertTrue(told.contains("\"action\":\"write_amend\"") && told.contains("\"type\":\"Order\"") && told.contains("\"id\":\"o-1\"") && told.contains("tea & milk"), told)

        let refused = await post("/instant_record/sync_notices/writes/amend", fields + "&overrides%5Btitle%5D=blank")
        XCTAssertEqual(422, refused.status)
        XCTAssertTrue(String(decoding: refused.body, as: UTF8.self).contains("Title can&#39;t be blank"))
        XCTAssertTrue(refused.headers["Content-Type"]?.hasPrefix("text/html") ?? false)

        let beside = await post("/instant_record/sync_notices/writes/amend", fields + "&overrides%5Btitle%5D=blank", turbo: true)
        XCTAssertEqual(422, beside.status)
        XCTAssertTrue(beside.headers["Content-Type"]?.hasPrefix("text/vnd.turbo-stream.html") ?? false)

        let foreign = await post("/instant_record/sync_notices/writes/let_go", fields, origin: "null")
        XCTAssertEqual(403, foreign.status)
        let unknown = await post("/instant_record/sync_notices/writes/destroy", fields)
        XCTAssertEqual(404, unknown.status)
    }

    func testAFormOfAnotherAccountsPageIsWrittenToNeither() async {
        var request = URLRequest(url: URL(string: "instant-record://app/orders")!)
        request.httpMethod = "POST"
        request.setValue("instant-record://app", forHTTPHeaderField: "Origin")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("_method=patch&title=mayas".utf8)
        let before = engine.asked.count
        let other = await pages.answer(request, of: "/another/account.sqlite3")
        XCTAssertEqual(500, other.status)
        XCTAssertFalse(engine.asked.dropFirst(before).contains { $0.contains("mayas") })
        let own = await pages.answer(request, of: app.shownDatabase)
        XCTAssertTrue(own.status < 500)
        XCTAssertTrue(engine.asked.dropFirst(before).contains { $0.contains("mayas") })
    }

    private func wait(_ what: String, _ until: () async throws -> Bool) async throws {
        for _ in 0..<200 {
            if try await until() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Waited in vain: \(what)")
    }

    private func text(_ tab: HybridTab) async throws -> String { try await tab.web.callAsyncJavaScript("return document.body?.innerText ?? ''", contentWorld: .page) as? String ?? "" }

    func testAPageIsDrawnAndItsFormIsSentWithNoServer() async throws {
        let tab = HybridTab(site: site, path: "/orders")
        tab.load()
        try await wait("the page") { tab.signals?.navbar?.title == "Orders" }
        XCTAssertEqual(tab.web.url?.absoluteString, "instant-record://app/orders")
        _ = try await tab.web.callAsyncJavaScript("document.querySelector('#go').click()", contentWorld: .page)
        try await wait("where the form led") { try await self.text(tab).contains("order one") }
        let sent = try XCTUnwrap(engine.asked.first { $0.hasPrefix("PATCH") })
        XCTAssertTrue(sent.hasSuffix("name=tea+%26+milk&_method=patch"), sent)
        XCTAssertTrue(try XCTUnwrap(engine.asked.last { $0.hasPrefix("GET /orders/1") }).contains("Cookie: s=1\r\n"))
    }

    func testAnAddressTheAppLacksIsTheServers() async throws {
        let tab = HybridTab(site: site, path: "/elsewhere")
        tab.load()
        try await wait("the failure of a server that is not there") { tab.failure != nil }
        XCTAssertEqual(engine.asked, [], "no page is drawn to learn whether there is one")
    }

    func testFilesComeFromTheBundleAndNotFromOutsideIt() async {
        func get(_ path: String) async -> LocalPages.Answer { await site.local!.answer(URLRequest(url: URL(string: "instant-record://app" + path)!)) }
        let style = await get("/assets/a.css"), outside = await get("/assets/%2e%2e/%2e%2e/secret.css")
        XCTAssertEqual(String(decoding: style.body, as: UTF8.self), "body{}")
        XCTAssertEqual(style.headers["Content-Type"], "text/css; charset=utf-8")
        XCTAssertFalse(String(decoding: outside.body, as: UTF8.self).contains("secret"))
    }

    func testAHeaderCannotAddAnother() {
        let text = HTTPText.request(method: "GET", path: "/", headers: ["X-A": "1\r\nX-B: 2", "Host": "evil"], body: Data(), host: "app", cookies: [:])
        XCTAssertFalse(text.contains("\nX-B"))
        XCTAssertFalse(text.contains("evil"))
    }

    /// With Turbo itself, when TURBO_JS names turbo.min.js.
    func testTurboTakesAFormsAnswerAndALinkFindsItsWay() async throws {
        guard let path = ProcessInfo.processInfo.environment["TURBO_JS"] else { throw XCTSkip("Set TURBO_JS to run this.") }
        try FileManager.default.copyItem(atPath: path, toPath: folder.appending(path: "Pages/assets/turbo.min.js").path)
        let tab = HybridTab(site: site, path: "/orders")
        tab.load()
        try await wait("the page") { tab.signals != nil }
        func js(_ script: String) async throws -> Any? { try await tab.web.callAsyncJavaScript(script, contentWorld: .page) }
        _ = try await js("await new Promise((done, fail) => { const tag = document.createElement('script'); tag.type = 'module'; tag.src = '/assets/turbo.min.js'; tag.onload = done; tag.onerror = fail; document.head.append(tag) }); window.errors = []; window.addEventListener('unhandledrejection', event => errors.push(String(event.reason)))")
        try await wait("Turbo") { try await js("return !!window.Turbo") as? Bool == true }
        _ = try await js("document.querySelector('form').requestSubmit(document.querySelector('#go'))")
        try await wait("where the form led") { try await self.text(tab).contains("order one") }
        XCTAssertEqual(tab.web.url?.absoluteString, "instant-record://app/orders/1")
        XCTAssertEqual(engine.asked.filter { $0.hasPrefix("PATCH") }.count, 1)
        let errors = try await js("return window.errors") as? [String]
        XCTAssertEqual(errors, [], "Turbo stayed, and saw nothing wrong")
        _ = try await js("const link = document.createElement('a'); link.href = '/account'; document.body.append(link); link.click()")
        try await wait("the server, which is not there") { tab.failure != nil }
        XCTAssertFalse(engine.asked.contains { $0.contains("/account") })
    }

    func testAnArrivingChangeLeavesAHalfFilledFormAlone() async throws {
        let tab = HybridTab(site: site, path: "/orders")
        tab.load()
        try await wait("the page") { tab.signals != nil }
        func js(_ script: String) async throws -> Any? { try await tab.web.callAsyncJavaScript(script, contentWorld: .page) }
        _ = try await js("window.times = 0; window.Turbo = { session: { refresh: () => window.times++ } }")
        tab.recordsChanged()
        try await wait("a redraw") { try await js("return window.times") as? Int == 1 }
        _ = try await js("document.querySelector('input[name=name]').value = 'half'")
        tab.recordsChanged()
        try await Task.sleep(nanoseconds: 200_000_000)
        let times = try await js("return window.times") as? Int
        XCTAssertEqual(times, 1)
    }

    private func send(_ path: String, origin: String? = "instant-record://app", referer: String? = nil, turbo: Bool = false, type: String = "application/x-www-form-urlencoded", body: Data = Data("a=1".utf8)) async -> LocalPages.Answer {
        var request = URLRequest(url: URL(string: "instant-record://app" + path)!)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        if turbo { request.setValue("1", forHTTPHeaderField: "X-Turbo-Request-Id") }
        return await site.local!.answer(request)
    }

    func testOnlyTheAppsOwnPagesWrite() async {
        for (origin, referer) in [(nil, nil), ("null", nil), ("https://srv.test", nil), (nil, "about:srcdoc"), (nil, "https://ads.test/"), (nil, "instant-record://app.evil/"), ("https://srv.test", "instant-record://app/")] as [(String?, String?)] {
            let said = await send("/orders?_method=patch", origin: origin, referer: referer)
            XCTAssertEqual(said.status, 403, "\(origin ?? "-") \(referer ?? "-")")
        }
        XCTAssertEqual(engine.asked, [])
        let own = await send("/pay", origin: nil, referer: "instant-record://app/orders")
        XCTAssertEqual(own.status, 200)
    }

    func testAFrameCannotWrite() async throws {
        let tab = HybridTab(site: site, path: "/orders")
        tab.load()
        try await wait("the page") { tab.signals != nil }
        _ = try await tab.web.callAsyncJavaScript("""
        const frame = document.createElement("iframe")
        frame.sandbox = "allow-scripts allow-forms allow-top-navigation"
        frame.srcdoc = `<form id=f method=post target=_top action="instant-record://app/pay"></form><script>fetch("instant-record://app/pay", { mode: "no-cors", method: "POST", body: "a" }); setTimeout(() => f.submit(), 200)<\\/script>`
        document.body.append(frame)
        """, contentWorld: .page)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertFalse(engine.asked.contains { $0.hasPrefix("POST /pay") }, "\(engine.asked)")
        XCTAssertEqual(tab.web.url?.path, "/orders")
    }

    func testWhereAFormLeadsIsSaidAndNotFollowedWhenItIsNotDrawnHere() async {
        let pay = await send("/pay"), out = await send("/out"), turbo = await send("/orders", turbo: true, body: Data("_method=patch".utf8))
        XCTAssertEqual(pay.headers[LocalPages.elsewhere], "https://pay.test/x")
        XCTAssertEqual(out.headers[LocalPages.elsewhere], "http://localhost:1/account")
        XCTAssertEqual(turbo.headers[LocalPages.elsewhere], "instant-record://app/orders/1")
        XCTAssertEqual(engine.asked.filter { $0.hasPrefix("GET") }, [], "each is the page's to visit")
    }

    func testAFileIsRefusedAndAMethodInPartsIsRead() async {
        let file = await send("/orders", body: Data([0xFF, 0xD8, 0x00]))
        XCTAssertEqual(file.status, 415)
        let parts = "--b\r\nContent-Disposition: form-data; name=\"_method\"\r\n\r\npatch\r\n--b--\r\n"
        let sent = await send("/orders", type: "multipart/form-data; boundary=b", body: Data(parts.utf8))
        XCTAssertEqual(sent.status, 200)
        XCTAssertTrue(engine.asked.contains { $0.hasPrefix("PATCH /orders") })
    }

    func testADayIsTheDayThatWasChosen() {
        let zone = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertEqual(Day.written(Day.date("2026-11-28", zone: zone)!, zone: zone), "2026-11-28")
        XCTAssertNil(Day.date("", zone: zone))
    }

    func testAnAnswerThatIsNotJSONIsLeftOut() {
        XCTAssertEqual(Capabilities.strings(["a": Date(), "b": NSNull(), "c": ["x": Date()], "d": 1]), ["d": "1"])
    }

    func testAnAddressIsTheSameHereAndThere() {
        let there = URL(string: "http://localhost:1/a%20b?c=d")!
        XCTAssertEqual(LocalPages.local(there).absoluteString, "instant-record://app/a%20b?c=d")
        XCTAssertEqual(LocalPages.remote(LocalPages.local(there), server: server), there)
        XCTAssertFalse(site.owns(URL(string: "instant-record://other/")!))
    }

    func testHTTPTextReplyHandlesCRLFAndLFDelimiters() throws {
        let crlf = try XCTUnwrap(HTTPText.reply("200\r\nContent-Type: text/html; charset=utf-8\r\nSet-Cookie: s=1; Path=/\r\n\r\n<h1>héllo</h1>\n\nmore"))
        XCTAssertEqual(crlf.status, 200)
        XCTAssertEqual(crlf.headers["content-type"], "text/html; charset=utf-8")
        XCTAssertEqual(crlf.cookies, ["s=1; Path=/"])
        XCTAssertEqual(String(decoding: crlf.body, as: UTF8.self), "<h1>héllo</h1>\n\nmore")

        let lf = try XCTUnwrap(HTTPText.reply("201\nX-One:a\n\nbody\r\n\r\nkeep"))
        XCTAssertEqual(lf.status, 201)
        XCTAssertEqual(lf.headers["x-one"], "a")
        XCTAssertEqual(String(decoding: lf.body, as: UTF8.self), "body\r\n\r\nkeep")

        let emptyCRLF = try XCTUnwrap(HTTPText.reply("204\r\n\r\n"))
        XCTAssertEqual(emptyCRLF.status, 204)
        XCTAssertTrue(emptyCRLF.body.isEmpty)

        let noBody = try XCTUnwrap(HTTPText.reply("200\r\nX-A: 1\r\n: ignored"))
        XCTAssertEqual(noBody.status, 200)
        XCTAssertEqual(noBody.headers, ["x-a": "1"])
        XCTAssertTrue(noBody.body.isEmpty)

        XCTAssertNil(HTTPText.reply(""))
        XCTAssertNil(HTTPText.reply("not-a-status\r\n\r\n"))
    }

    func testHTTPTextMethodDecodesFormBodiesWithRawHashAndMalformedPercent() {
        let form = "application/x-www-form-urlencoded"
        XCTAssertEqual(HTTPText.method("POST", type: form, text: "note=a#b&_method=patch"), "PATCH")
        XCTAssertEqual(HTTPText.method("POST", type: form, text: "broken=%ZZ&_method=delete"), "DELETE")
        XCTAssertEqual(HTTPText.method("POST", type: "", text: "title=hello+world#frag&_method=put"), "PUT")
        XCTAssertEqual(HTTPText.method("POST", type: form, text: "_method=trace"), "POST")
        XCTAssertEqual(HTTPText.method("GET", type: form, text: "_method=delete"), "GET")
    }

    func testCookiesTrimWhitespaceAndHonorZeroOrNegativeMaxAge() async throws {
        func get(_ path: String) async -> LocalPages.Answer {
            await pages.answer(URLRequest(url: URL(string: "instant-record://app" + path)!))
        }

        _ = await get("/cookies/set")
        _ = await get("/cookies/echo")
        let first = try XCTUnwrap(engine.asked.last { $0.hasPrefix("GET /cookies/echo") })
        XCTAssertTrue(first.contains("Cookie: keep=yes; sess=a=b\r\n"), first)

        _ = await get("/cookies/clear-space")
        _ = await get("/cookies/echo")
        let second = try XCTUnwrap(engine.asked.last { $0.hasPrefix("GET /cookies/echo") })
        XCTAssertTrue(second.contains("Cookie: keep=yes\r\n"), second)
        XCTAssertFalse(second.contains("sess="), second)

        _ = await get("/cookies/clear-neg")
        _ = await get("/cookies/echo")
        let third = try XCTUnwrap(engine.asked.last { $0.hasPrefix("GET /cookies/echo") })
        XCTAssertFalse(third.contains("Cookie:"), third)
    }

    func testProxyResponseHeadersStripsBlockedHeadersCaseInsensitively() {
        let fields: [AnyHashable: Any] = [
            "content-encoding": "gzip",
            "Content-Length": "42",
            "SET-COOKIE": "sid=secret; HttpOnly",
            "Content-Type": "application/json",
            "x-request-id": "req-1",
            123: "ignored",
        ]
        let filtered = LocalPages.proxyResponseHeaders(fields)
        XCTAssertEqual(filtered, ["Content-Type": "application/json", "x-request-id": "req-1"])
    }

    func testAssetFetchRunsPrepareWritesCacheAndFallsBackWhenOffline() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let state = OSAllocatedUnfairLock(initialState: (seenAuth: [String](), mode: "ok"))
        StubURLProtocol.use { request in
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            let mode = state.withLock { current -> String in
                current.seenAuth.append(auth)
                return current.mode
            }
            if mode == "offline" { return nil }
            if mode == "500" {
                return (HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("err".utf8))
            }
            if mode == "401" || auth != "Bearer tok" {
                return (HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
            }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("h1{color:red}".utf8))
        }

        let copies = folder.appending(path: "auth-copies")
        let authed = LocalPages(app: app, server: server, prepare: { $0.setValue("Bearer tok", forHTTPHeaderField: "Authorization") }, bundled: nil, copies: copies, session: session)

        let fingerprinted = URLRequest(url: URL(string: "instant-record://app/assets/app-1234abcd.css")!)
        let first = await authed.answer(fingerprinted)
        XCTAssertEqual(first.status, 200)
        XCTAssertEqual(String(decoding: first.body, as: UTF8.self), "h1{color:red}")

        let cached = await authed.answer(fingerprinted)
        XCTAssertEqual(cached.status, 200)
        XCTAssertEqual(String(decoding: cached.body, as: UTF8.self), "h1{color:red}")
        XCTAssertEqual(state.withLock { $0.seenAuth }, ["Bearer tok"], "fingerprinted cache hit skips a second fetch")

        let plain = URLRequest(url: URL(string: "instant-record://app/assets/plain.css")!)
        let fetched = await authed.answer(plain)
        XCTAssertEqual(fetched.status, 200)

        state.withLock { $0.mode = "offline" }
        let offline = await authed.answer(plain)
        XCTAssertEqual(offline.status, 200)
        XCTAssertEqual(String(decoding: offline.body, as: UTF8.self), "h1{color:red}")

        state.withLock { $0.mode = "500" }
        let serverError = await authed.answer(plain)
        XCTAssertEqual(serverError.status, 200)
        XCTAssertEqual(String(decoding: serverError.body, as: UTF8.self), "h1{color:red}")

        state.withLock { $0.mode = "401" }
        let denied = await authed.answer(plain)
        XCTAssertEqual(denied.status, 401, "auth denial must not fall back to stale cached asset")
        XCTAssertTrue(denied.body.isEmpty)

        state.withLock { $0.mode = "offline" }
        let afterDenial = await authed.answer(plain)
        XCTAssertEqual(afterDenial.status, 404, "stale cached asset must be removed after 401")

        authed.forget()
        let afterForget = await authed.answer(fingerprinted)
        XCTAssertEqual(afterForget.status, 404, "forget must clear cached copies across account switches")

        let missing = await authed.answer(URLRequest(url: URL(string: "instant-record://app/assets/never.css")!))
        XCTAssertEqual(missing.status, 404)
    }

    func testServerStreamCompletesAndReleasesSessionAndSuppressesCallbacksAfterCancel() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        StubURLProtocol.use { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!, Data("ok".utf8))
        }

        var status = 0
        var received = Data()
        var done = false
        weak var completedStream: ServerStream?
        do {
            let stream = ServerStream(URLRequest(url: server.appending(path: "sync")), server: server, configuration: configuration, answered: { http in
                status = http.statusCode
            }, came: { data in
                received.append(data)
            }, ended: { error in
                XCTAssertNil(error)
                done = true
            })
            completedStream = stream
            stream.start()
            try await wait("stream finishes") { done }
        }
        XCTAssertEqual(status, 200)
        XCTAssertEqual(String(decoding: received, as: UTF8.self), "ok")
        try await wait("completed stream deallocates after session invalidation") { completedStream == nil }

        var lateCallbacks = 0
        weak var cancelledStream: ServerStream?
        var disposition: URLSession.ResponseDisposition?
        var sameOriginRedirect: URLRequest?
        var crossOriginRedirect: URLRequest?
        var cancelledRedirect: URLRequest?
        var reentrantDisposition: URLSession.ResponseDisposition?
        var reentrantAfterCancel = 0
        do {
            let dummySession = URLSession(configuration: .ephemeral)
            defer { dummySession.invalidateAndCancel() }
            let dummyTask = dummySession.dataTask(with: server)
            let response = HTTPURLResponse(url: server, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            let redirectResponse = HTTPURLResponse(url: server, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: nil)!

            var reentrantStream: ServerStream?
            let active = ServerStream(URLRequest(url: server.appending(path: "sync")), server: server, configuration: configuration, answered: { _ in
                reentrantStream?.cancel()
            }, came: { _ in
                reentrantAfterCancel += 1
            }, ended: { _ in
                reentrantAfterCancel += 1
            })
            reentrantStream = active
            active.urlSession(dummySession, task: dummyTask, willPerformHTTPRedirection: redirectResponse, newRequest: URLRequest(url: server.appending(path: "next"))) { sameOriginRedirect = $0 }
            active.urlSession(dummySession, task: dummyTask, willPerformHTTPRedirection: redirectResponse, newRequest: URLRequest(url: URL(string: "https://evil.test/steal")!)) { crossOriginRedirect = $0 }
            active.urlSession(dummySession, dataTask: dummyTask, didReceive: response) { reentrantDisposition = $0 }
            active.urlSession(dummySession, dataTask: dummyTask, didReceive: Data("after".utf8))
            active.urlSession(dummySession, task: dummyTask, didCompleteWithError: nil)
            reentrantStream = nil

            let cancelled = ServerStream(URLRequest(url: server.appending(path: "sync")), server: server, configuration: configuration, answered: { _ in
                lateCallbacks += 1
            }, came: { _ in
                lateCallbacks += 1
            }, ended: { _ in
                lateCallbacks += 1
            })
            cancelledStream = cancelled
            cancelled.start()
            cancelled.cancel()

            cancelled.urlSession(dummySession, task: dummyTask, willPerformHTTPRedirection: redirectResponse, newRequest: URLRequest(url: server.appending(path: "next"))) { cancelledRedirect = $0 }
            cancelled.urlSession(dummySession, dataTask: dummyTask, didReceive: response) { disposition = $0 }
            cancelled.urlSession(dummySession, dataTask: dummyTask, didReceive: Data("late".utf8))
            cancelled.urlSession(dummySession, task: dummyTask, didCompleteWithError: URLError(.cancelled))
        }
        try await wait("cancelled stream deallocates after session invalidation") { cancelledStream == nil }

        XCTAssertEqual(sameOriginRedirect?.url, server.appending(path: "next"))
        XCTAssertNil(crossOriginRedirect)
        XCTAssertNil(cancelledRedirect)
        XCTAssertEqual(reentrantDisposition, .cancel)
        XCTAssertEqual(reentrantAfterCancel, 0)
        XCTAssertEqual(disposition, .cancel)
        XCTAssertEqual(lateCallbacks, 0, "cancelled stream must not fire answered, came, or ended")
    }

    func testDefaultAssetSessionDisablesURLCacheAndAssetFetchIgnoresInMemoryCache() async {
        XCTAssertNil(LocalPages.defaultAssetSession.configuration.urlCache)
        XCTAssertEqual(LocalPages.defaultAssetSession.configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = URLCache(memoryCapacity: 1024 * 1024, diskCapacity: 0)
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let state = OSAllocatedUnfairLock(initialState: (calls: 0, mode: "accountA"))
        StubURLProtocol.useAction { request in
            let mode = state.withLock { current -> String in
                current.calls += 1
                return current.mode
            }
            if mode == "401" {
                return .respond(HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!, Data(), .notAllowed)
            }
            let body = mode == "accountA" ? "body{color:blue}" : "body{color:green}"
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Cache-Control": "private, max-age=300"])!
            return .respond(response, Data(body.utf8), .allowedInMemoryOnly)
        }

        let copies = folder.appending(path: "memcache-copies")
        let pages = LocalPages(app: app, server: server, bundled: nil, copies: copies, session: session)
        let request = URLRequest(url: URL(string: "instant-record://app/assets/avatar.png")!)

        let first = await pages.answer(request)
        XCTAssertEqual(first.status, 200)
        XCTAssertEqual(String(decoding: first.body, as: UTF8.self), "body{color:blue}")

        pages.forget()
        state.withLock { $0.mode = "accountB" }
        let second = await pages.answer(request)
        XCTAssertEqual(second.status, 200)
        XCTAssertEqual(String(decoding: second.body, as: UTF8.self), "body{color:green}", "forget() must not serve prior account response from URLCache")

        state.withLock { $0.mode = "401" }
        let denied = await pages.answer(request)
        XCTAssertEqual(denied.status, 401, "401 must bypass URLCache and fail closed")
        XCTAssertEqual(state.withLock { $0.calls }, 3)
    }

    func testInFlightAssetFetchRacingForgetDoesNotRepopulateOrEvictNextAccountsCache() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let releaseFirst = DispatchSemaphore(value: 0)
        let releaseLate401 = DispatchSemaphore(value: 0)
        let state = OSAllocatedUnfairLock(initialState: (step: 0, enteredFirst: false, enteredLate401: false))
        StubURLProtocol.useAction { request in
            let step = state.withLock { current -> Int in
                current.step += 1
                if current.step == 1 { current.enteredFirst = true }
                if current.step == 3 { current.enteredLate401 = true }
                return current.step
            }
            if step == 1 {
                let url = request.url!
                return .deferred {
                    _ = releaseFirst.wait(timeout: .now() + 5)
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("account-a".utf8), .notAllowed)
                }
            }
            if step == 2 {
                return .respond(HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("account-b".utf8), .notAllowed)
            }
            if step == 3 {
                let url = request.url!
                return .deferred {
                    _ = releaseLate401.wait(timeout: .now() + 5)
                    return (HTTPURLResponse(url: url, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!, Data(), .notAllowed)
                }
            }
            if step == 4 {
                return .respond(HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("account-c".utf8), .notAllowed)
            }
            return .fail(URLError(.cannotConnectToHost))
        }

        let copies = folder.appending(path: "race-copies")
        let pages = LocalPages(app: app, server: server, bundled: nil, copies: copies, session: session)
        let fingerprinted = URLRequest(url: URL(string: "instant-record://app/assets/theme-1234abcd.css")!)

        let staleTask = Task { await pages.answer(fingerprinted) }
        try await wait("first request enters network") { state.withLock { $0.enteredFirst } }
        pages.forget()
        releaseFirst.signal()

        let staleAnswer = await staleTask.value
        XCTAssertEqual(staleAnswer.status, 404, "in-flight fetch from prior epoch must not return or cache old bytes")
        XCTAssertFalse(FileManager.default.fileExists(atPath: copies.path), "prior epoch response must not recreate copies folder")

        let accountB = await pages.answer(fingerprinted)
        XCTAssertEqual(accountB.status, 200)
        XCTAssertEqual(String(decoding: accountB.body, as: UTF8.self), "account-b")

        // A late 401 from an earlier epoch must not evict the next account's freshly cached asset.
        let plain = URLRequest(url: URL(string: "instant-record://app/assets/shared.css")!)
        let late401Task = Task { await pages.answer(plain) }
        try await wait("late 401 request enters network") { state.withLock { $0.enteredLate401 } }
        pages.forget()
        let accountC = await pages.answer(plain)
        XCTAssertEqual(accountC.status, 200)
        XCTAssertEqual(String(decoding: accountC.body, as: UTF8.self), "account-c")
        releaseLate401.signal()

        let late401Answer = await late401Task.value
        XCTAssertEqual(late401Answer.status, 404)

        let offline = await pages.answer(plain)
        XCTAssertEqual(offline.status, 200, "late 401 from prior epoch must not delete the next account's cached file")
        XCTAssertEqual(String(decoding: offline.body, as: UTF8.self), "account-c")
    }

    func testAssetFetchBlocksCrossOriginRedirectWithoutStaleFallbackAndFollowsSameOriginRedirect() async {
        // Verify SameOriginRedirect accepts same-origin and blocks cross-origin redirects.
        let dummySession = URLSession(configuration: .ephemeral)
        defer { dummySession.invalidateAndCancel() }
        let sameTarget = URLRequest(url: server.appending(path: "assets/final.css"))
        let crossTarget = URLRequest(url: URL(string: "https://evil.test/login")!)
        let dummyTask = dummySession.dataTask(with: sameTarget)
        let redirectHTTP = HTTPURLResponse(url: server, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: nil)!
        let guardDelegate = SameOriginRedirect(server: server)
        var allowedSame: URLRequest?
        var allowedCross: URLRequest? = crossTarget
        guardDelegate.urlSession(dummySession, task: dummyTask, willPerformHTTPRedirection: redirectHTTP, newRequest: sameTarget) { allowedSame = $0 }
        guardDelegate.urlSession(dummySession, task: dummyTask, willPerformHTTPRedirection: redirectHTTP, newRequest: crossTarget) { allowedCross = $0 }
        XCTAssertEqual(allowedSame?.url, sameTarget.url)
        XCTAssertNil(allowedCross)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let state = OSAllocatedUnfairLock(initialState: (mode: "ok", hosts: [String]()))
        StubURLProtocol.useAction { request in
            let url = request.url!
            let mode = state.withLock { current -> String in
                current.hosts.append(url.host ?? "")
                return current.mode
            }
            if mode == "ok" {
                return .respond(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("cached-secret".utf8), .notAllowed)
            }
            if mode == "refused302" {
                let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": "https://evil.test/login"])!
                return .respond(response, Data(), .notAllowed)
            }
            if mode == "same", url.path == "/assets/moved.css" {
                let target = url.deletingLastPathComponent().appending(path: "final.css")
                let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
                return .redirect(URLRequest(url: target), response)
            }
            if mode == "same", url.path == "/assets/final.css" {
                return .respond(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("redirected-ok".utf8), .notAllowed)
            }
            return .fail(URLError(.cannotConnectToHost))
        }

        let copies = folder.appending(path: "redirect-copies")
        let pages = LocalPages(app: app, server: server, prepare: { $0.setValue("Bearer secret", forHTTPHeaderField: "Authorization") }, bundled: nil, copies: copies, session: session)
        let plain = URLRequest(url: URL(string: "instant-record://app/assets/plain.css")!)

        let seeded = await pages.answer(plain)
        XCTAssertEqual(seeded.status, 200)

        state.withLock { $0.mode = "refused302" }
        let blocked = await pages.answer(plain)
        XCTAssertEqual(blocked.status, 403, "blocked cross-origin redirect must fail closed instead of falling back to stale cache")
        XCTAssertTrue(blocked.body.isEmpty)
        XCTAssertFalse(state.withLock { $0.hosts.contains("evil.test") }, "cross-origin redirect target must never be requested")

        state.withLock { $0.mode = "offline" }
        let afterBlocked = await pages.answer(plain)
        XCTAssertEqual(afterBlocked.status, 404, "stale cached asset must be evicted after refused redirect")

        state.withLock { $0.mode = "same" }
        let followed = await pages.answer(URLRequest(url: URL(string: "instant-record://app/assets/moved.css")!))
        XCTAssertEqual(followed.status, 200)
        XCTAssertEqual(String(decoding: followed.body, as: UTF8.self), "redirected-ok")
    }

    func testRedirectGuardsRejectNonHTTPOriginsWhenServerOriginIsNil() {
        let nonHTTP = URL(string: "file:///tmp")!
        let target = URLRequest(url: URL(string: "file:///etc/passwd")!)
        let response = HTTPURLResponse(url: nonHTTP, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: nil)!
        let dummySession = URLSession(configuration: .ephemeral)
        defer { dummySession.invalidateAndCancel() }
        let dummyTask = dummySession.dataTask(with: target)

        let redirect = SameOriginRedirect(server: nonHTTP)
        var allowedAsset: URLRequest? = target
        redirect.urlSession(dummySession, task: dummyTask, willPerformHTTPRedirection: response, newRequest: target) { allowedAsset = $0 }
        XCTAssertNil(allowedAsset, "SameOriginRedirect must not treat nil == nil Origin as a match")

        let stream = ServerStream(URLRequest(url: server), server: nonHTTP, answered: { _ in }, came: { _ in }, ended: { _ in })
        defer { stream.cancel() }
        var allowedStream: URLRequest? = target
        stream.urlSession(dummySession, task: dummyTask, willPerformHTTPRedirection: response, newRequest: target) { allowedStream = $0 }
        XCTAssertNil(allowedStream, "ServerStream must not treat nil == nil Origin as a match")
    }

    func testAnswerRedirectDoesNotTreatNilOriginsAsOursWhenServerIsNonHTTP() async {
        let nonHTTPServer = URL(string: "file:///tmp/app")!
        let nonHTTPPages = LocalPages(app: app, server: nonHTTPServer, bundled: nil, copies: folder.appending(path: "non-http-copies"))
        await nonHTTPPages.learn()

        for (path, expectedLocation) in [
            ("/redirect-file", "file:///orders"),
            ("/redirect-js", "javascript:alert(1)"),
            ("/redirect-blank", "about:blank"),
        ] {
            var request = URLRequest(url: URL(string: "instant-record://app" + path)!)
            request.httpMethod = "POST"
            request.setValue("instant-record://app", forHTTPHeaderField: "Origin")
            let answer = await nonHTTPPages.answer(request)
            XCTAssertEqual(answer.headers[LocalPages.elsewhere], expectedLocation,
                           "Redirect to \(expectedLocation) must not be treated as same-origin or rewritten to server")
        }
    }

    func testLocalRoutePatternMatchesRootWithoutMatchingDoubleSlash() throws {
        let routes = LocalRoute.all("GET /\nGET /orders\nGET /orders/:id\nGET /v1.0/a+b")
        XCTAssertEqual(routes.count, 4)

        let root = routes[0]
        XCTAssertEqual(root.pattern, "^/$")
        let rootRegex = try NSRegularExpression(pattern: root.pattern)
        func matches(_ regex: NSRegularExpression, _ path: String) -> Bool {
            regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
        }
        XCTAssertTrue(matches(rootRegex, "/"))
        XCTAssertFalse(matches(rootRegex, "//"), "root pattern must not match double slash")
        XCTAssertFalse(matches(rootRegex, "/orders"))
        XCTAssertFalse(matches(rootRegex, ""))

        let orders = routes[1]
        XCTAssertEqual(orders.pattern, "^/orders/?$")
        let ordersRegex = try NSRegularExpression(pattern: orders.pattern)
        XCTAssertTrue(matches(ordersRegex, "/orders"))
        XCTAssertTrue(matches(ordersRegex, "/orders/"))
        XCTAssertFalse(matches(ordersRegex, "/orders/1"))

        let order = routes[2]
        XCTAssertEqual(order.pattern, "^/orders/[^/]+/?$")
        let orderRegex = try NSRegularExpression(pattern: order.pattern)
        XCTAssertTrue(matches(orderRegex, "/orders/42"))
        XCTAssertTrue(matches(orderRegex, "/orders/42/"))
        XCTAssertFalse(matches(orderRegex, "/orders/42/edit"))

        let escaped = routes[3]
        let escapedRegex = try NSRegularExpression(pattern: escaped.pattern)
        XCTAssertTrue(matches(escapedRegex, "/v1.0/a+b"))
        XCTAssertFalse(matches(escapedRegex, "/v1X0/aaab"))
    }

    func test307And308RedirectsToServerOnlyPathsSendAwayToRemoteServer() async {
        for path in ["/redirect-307-server", "/redirect-308-server"] {
            for turbo in [false, true] {
                let before = engine.asked.count
                let answer = await send(path, turbo: turbo, body: Data("k=v".utf8))
                XCTAssertEqual(answer.status, 200, "\(path) turbo=\(turbo)")
                XCTAssertEqual(answer.headers[LocalPages.elsewhere], "http://localhost:1/account", "\(path) turbo=\(turbo)")
                XCTAssertFalse(engine.asked.dropFirst(before).contains { $0.contains("/account") },
                               "server-only target must not be dispatched locally for \(path) turbo=\(turbo)")
            }
        }

        let beforeGet = engine.asked.count
        let getRedirect = await pages.answer(URLRequest(url: URL(string: "instant-record://app/redirect-307-server")!))
        XCTAssertEqual(getRedirect.status, 200)
        XCTAssertEqual(getRedirect.headers[LocalPages.elsewhere], "http://localhost:1/account")
        XCTAssertFalse(engine.asked.dropFirst(beforeGet).contains { $0.contains("/account") })
    }

    func test307And308RedirectsCheckRedirectedMethodAgainstLocalRoutes() async {
        // Target route accepts POST: follows locally and preserves method and body (both plain and Turbo).
        for path in ["/redirect-307-local", "/redirect-308-local"] {
            for turbo in [false, true] {
                let before = engine.asked.count
                let answer = await send(path, turbo: turbo, body: Data("item=tea".utf8))
                XCTAssertEqual(answer.status, 200, "\(path) turbo=\(turbo)")
                XCTAssertNil(answer.headers[LocalPages.elsewhere], "\(path) turbo=\(turbo) must follow locally")
                XCTAssertEqual(String(decoding: answer.body, as: UTF8.self), "step2:item=tea", "\(path) turbo=\(turbo)")
                XCTAssertTrue(engine.asked.dropFirst(before).contains { $0.hasPrefix("POST /step2 HTTP/1.1") && $0.hasSuffix("item=tea") })
            }
        }

        // Turbo POST -> 307 to matching POST route -> 303 to local GET route: follows 307 locally, hands off 303 to Turbo.
        let beforeChain = engine.asked.count
        let chain = await send("/redirect-307-chain", turbo: true, body: Data("item=coffee".utf8))
        XCTAssertEqual(chain.status, 200)
        XCTAssertEqual(chain.headers[LocalPages.elsewhere], "instant-record://app/orders/1")
        XCTAssertTrue(engine.asked.dropFirst(beforeChain).contains { $0.hasPrefix("POST /step2-303 HTTP/1.1") && $0.hasSuffix("item=coffee") })
        XCTAssertFalse(engine.asked.dropFirst(beforeChain).contains { $0.hasPrefix("GET /orders/1") })

        // GET -> 308 to local GET route: follows locally.
        let getLocal = await pages.answer(URLRequest(url: URL(string: "instant-record://app/redirect-308-local")!))
        XCTAssertEqual(getLocal.status, 200)
        XCTAssertNil(getLocal.headers[LocalPages.elsewhere])
        XCTAssertTrue(String(decoding: getLocal.body, as: UTF8.self).contains("order one"))

        // Target route only accepts GET, not POST: sends away to remote server instead of local 404 or local GET visit.
        for path in ["/redirect-307-get-only", "/redirect-308-get-only"] {
            for turbo in [false, true] {
                let before = engine.asked.count
                let answer = await send(path, turbo: turbo, body: Data("item=milk".utf8))
                XCTAssertEqual(answer.status, 200, "\(path) turbo=\(turbo)")
                XCTAssertEqual(answer.headers[LocalPages.elsewhere], "http://localhost:1/orders/1", "\(path) turbo=\(turbo)")
                XCTAssertFalse(engine.asked.dropFirst(before).contains { $0.contains("/orders/1") },
                               "GET-only local route must not receive POST after \(path) turbo=\(turbo)")
            }
        }
    }

    func testOTAFormRedirectsUseCompiledRoutesForLocalFollowAndReleaseRoutesForTurboHandoff() async throws {
        let releaseFolder = folder.appending(path: "release-ota")
        try FileManager.default.createDirectory(at: releaseFolder, withIntermediateDirectories: true)
        try Data("<!doctype html><h1>release shell</h1>".utf8).write(to: releaseFolder.appending(path: "index.html"))
        let list = Releases.List(number: 2, requires: 1, routes: ["GET /release-only"], files: [:])
        pages.turn(to: (folder: releaseFolder, list: list))

        // Non-Turbo form redirecting to a compiled-only route follows locally on the compiled library.
        let plainToCompiled = await post("/ota-to-compiled", "a=1")
        XCTAssertEqual(plainToCompiled.status, 200)
        XCTAssertNil(plainToCompiled.headers[LocalPages.elsewhere])
        XCTAssertEqual(String(decoding: plainToCompiled.body, as: UTF8.self), "<h1>compiled only</h1>")

        // Non-Turbo form redirecting to a release-only route must not dispatch to the compiled library (which would 404).
        let beforeRelease = engine.asked.count
        let plainToRelease = await post("/ota-to-release", "a=1")
        XCTAssertEqual(plainToRelease.status, 200)
        XCTAssertEqual(plainToRelease.headers[LocalPages.elsewhere], "http://localhost:1/release-only")
        XCTAssertFalse(engine.asked.dropFirst(beforeRelease).contains { $0.contains("/release-only") })

        // Turbo form GET-redirecting checks the release route table that the WebView will load next.
        let turboToRelease = await post("/ota-to-release", "a=1", turbo: true)
        XCTAssertEqual(turboToRelease.status, 200)
        XCTAssertEqual(turboToRelease.headers[LocalPages.elsewhere], "instant-record://app/release-only")

        let turboToCompiled = await post("/ota-to-compiled", "a=1", turbo: true)
        XCTAssertEqual(turboToCompiled.status, 200)
        XCTAssertEqual(turboToCompiled.headers[LocalPages.elsewhere], "http://localhost:1/compiled-only")

        // Turbo form 307-redirecting to a compiled POST route follows locally against the compiled library.
        let turbo307 = await post("/redirect-307-local", "k=ota", turbo: true)
        XCTAssertEqual(turbo307.status, 200)
        XCTAssertNil(turbo307.headers[LocalPages.elsewhere])
        XCTAssertEqual(String(decoding: turbo307.body, as: UTF8.self), "step2:k=ota")

        // WriteForm while OTA release is active: plain follows compiled routes; Turbo checks release routes.
        let plainWriteToCompiled = await post("/instant_record/sync_notices/writes/amend", "record_type=Order&record_id=o-1&return_to=%2Fcompiled-only")
        XCTAssertEqual(plainWriteToCompiled.status, 200)
        XCTAssertNil(plainWriteToCompiled.headers[LocalPages.elsewhere])
        XCTAssertEqual(String(decoding: plainWriteToCompiled.body, as: UTF8.self), "<h1>compiled only</h1>")

        let beforeWriteRelease = engine.asked.count
        let plainWriteToRelease = await post("/instant_record/sync_notices/writes/amend", "record_type=Order&record_id=o-1&return_to=%2Frelease-only")
        XCTAssertEqual(plainWriteToRelease.status, 200)
        XCTAssertEqual(plainWriteToRelease.headers[LocalPages.elsewhere], "http://localhost:1/release-only")
        XCTAssertFalse(engine.asked.dropFirst(beforeWriteRelease).contains { $0.contains("/release-only") })

        let turboWriteToRelease = await post("/instant_record/sync_notices/writes/amend", "record_type=Order&record_id=o-1&return_to=%2Frelease-only", turbo: true)
        XCTAssertEqual(turboWriteToRelease.status, 200)
        XCTAssertEqual(turboWriteToRelease.headers[LocalPages.elsewhere], "instant-record://app/release-only")

        let turboWriteToCompiled = await post("/instant_record/sync_notices/writes/amend", "record_type=Order&record_id=o-1&return_to=%2Fcompiled-only", turbo: true)
        XCTAssertEqual(turboWriteToCompiled.status, 200)
        XCTAssertEqual(turboWriteToCompiled.headers[LocalPages.elsewhere], "http://localhost:1/compiled-only")
    }

    func testHeadRequestsServeBundledFilesAssetsReleasePagesAndCompiledPagesWithEmptyBodies() async throws {
        func headRequest(_ path: String, method: String = "HEAD") -> URLRequest {
            var request = URLRequest(url: URL(string: "instant-record://app" + path)!)
            request.httpMethod = method
            return request
        }

        // 1. Bundled file (including lowercase method).
        for method in ["HEAD", "head"] {
            let bundled = await pages.answer(headRequest("/assets/a.css", method: method))
            XCTAssertEqual(bundled.status, 200, method)
            XCTAssertEqual(bundled.headers["Content-Type"], "text/css; charset=utf-8", method)
            XCTAssertEqual(bundled.headers["Content-Length"], String("body{}".utf8.count), method)
            XCTAssertTrue(bundled.body.isEmpty, method)
        }

        // 2. Remote/cached asset: accurate headers, empty body, and full body still cached for GET.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        StubURLProtocol.use { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("h1{color:red}".utf8))
        }
        let assetPages = LocalPages(app: app, server: server, bundled: nil, copies: folder.appending(path: "head-asset-copies"), session: session)
        let headAsset = await assetPages.answer(headRequest("/assets/app-1234abcd.css"))
        XCTAssertEqual(headAsset.status, 200)
        XCTAssertEqual(headAsset.headers["Content-Type"], "text/css; charset=utf-8")
        XCTAssertEqual(headAsset.headers["Content-Length"], String("h1{color:red}".utf8.count))
        XCTAssertTrue(headAsset.body.isEmpty)

        let getAsset = await assetPages.answer(URLRequest(url: URL(string: "instant-record://app/assets/app-1234abcd.css")!))
        XCTAssertEqual(getAsset.status, 200)
        XCTAssertEqual(String(decoding: getAsset.body, as: UTF8.self), "h1{color:red}")

        // 3. Compiled pages: preserves Content-Length when engine strips body (Rack::Head), and computes it & strips body otherwise.
        let headRack = await pages.answer(headRequest("/head-rack"))
        XCTAssertEqual(headRack.status, 200)
        XCTAssertEqual(headRack.headers["content-type"], "text/html; charset=utf-8")
        XCTAssertEqual(headRack.headers["content-length"], "42")
        XCTAssertTrue(headRack.body.isEmpty)

        let headWithBody = await pages.answer(headRequest("/head-body", method: "head"))
        XCTAssertEqual(headWithBody.status, 200)
        XCTAssertEqual(headWithBody.headers["content-type"], "text/html")
        XCTAssertEqual(headWithBody.headers["content-length"], String("<p>hello</p>".utf8.count))
        XCTAssertTrue(headWithBody.body.isEmpty)

        // Un-drawn route on HEAD goes away to server with empty body, not 404.
        let headMissing = await pages.answer(headRequest("/elsewhere"))
        XCTAssertEqual(headMissing.status, 200)
        XCTAssertEqual(headMissing.headers[LocalPages.elsewhere], "http://localhost:1/elsewhere")
        XCTAssertTrue(headMissing.body.isEmpty)

        // 4. Release pages and release bundled files.
        let releaseFolder = folder.appending(path: "release-head")
        try FileManager.default.createDirectory(at: releaseFolder, withIntermediateDirectories: true)
        let shell = "<!doctype html><main>release</main>"
        let script = "console.log('hi')"
        try Data(shell.utf8).write(to: releaseFolder.appending(path: "index.html"))
        try Data(script.utf8).write(to: releaseFolder.appending(path: "app.js"))
        let list = Releases.List(number: 3, requires: 1, routes: ["GET /release-page"], files: [:])
        pages.turn(to: (folder: releaseFolder, list: list))

        let headReleasePage = await pages.answer(headRequest("/release-page"))
        XCTAssertEqual(headReleasePage.status, 200)
        XCTAssertEqual(headReleasePage.headers["Content-Type"], "text/html; charset=utf-8")
        XCTAssertEqual(headReleasePage.headers["Content-Length"], String(shell.utf8.count))
        XCTAssertTrue(headReleasePage.body.isEmpty)

        let headReleaseFile = await pages.answer(headRequest("/app.js"))
        XCTAssertEqual(headReleaseFile.status, 200)
        XCTAssertEqual(headReleaseFile.headers["Content-Type"], "text/javascript; charset=utf-8")
        XCTAssertEqual(headReleaseFile.headers["Content-Length"], String(script.utf8.count))
        XCTAssertTrue(headReleaseFile.body.isEmpty)

        let headReleaseMissing = await pages.answer(headRequest("/not-in-release"))
        XCTAssertEqual(headReleaseMissing.status, 200)
        XCTAssertEqual(headReleaseMissing.headers[LocalPages.elsewhere], "http://localhost:1/not-in-release")
        XCTAssertTrue(headReleaseMissing.body.isEmpty)
    }

    private final class GatedEngine: Engine, @unchecked Sendable {
        private struct Gate {
            let match: @Sendable (String, String) -> Bool
            let onEnter: @Sendable () -> Void
            let release: DispatchSemaphore
        }

        private let lock = NSLock()
        private var kept: [String] = []
        private var gate: Gate?
        var asked: [String] { lock.withLock { kept } }

        func arm(matching match: @escaping @Sendable (String, String) -> Bool, onEnter: @escaping @Sendable () -> Void, release: DispatchSemaphore) {
            lock.withLock { gate = Gate(match: match, onEnter: onEnter, release: release) }
        }

        func boot(database: String) -> Bool { true }
        func open(database: String) -> Bool { true }
        func notice() -> String { "" }
        func error() -> String { "" }
        func onExchange(_ answer: @escaping (String) -> String) {}

        func call(_ entry: String, _ input: String) -> String? {
            let activeGate: Gate? = lock.withLock {
                if let current = gate, current.match(entry, input) {
                    gate = nil
                    return current
                }
                return nil
            }
            if let activeGate {
                activeGate.onEnter()
                _ = activeGate.release.wait(timeout: .now() + 5)
            }
            if entry == "routes" {
                lock.withLock { kept.append("routes") }
                return [
                    "GET /orders",
                    "PATCH /orders",
                    "GET /orders/1",
                    "GET /secret",
                    "GET /cookies/echo",
                ].joined(separator: "\n")
            }
            if entry == "notices" {
                lock.withLock { kept.append("notices " + input) }
                return "{\"ok\":true,\"notices\":[]}"
            }
            guard entry == "request" else { return "" }
            lock.withLock { kept.append(input) }
            let line = input.components(separatedBy: "\r\n")[0]
            switch line {
            case "PATCH /orders HTTP/1.1":
                return "302\r\nLocation: /orders/1\r\nSet-Cookie: acct=A; Path=/\r\n\r\n"
            case "GET /orders/1 HTTP/1.1":
                return "200\r\nContent-Type: text/html\r\n\r\n<h1>order one</h1>"
            case "GET /orders HTTP/1.1":
                return "200\r\nContent-Type: text/html\r\n\r\n<h1>two orders</h1>"
            case "GET /secret HTTP/1.1":
                return "200\r\nContent-Type: text/html\r\nSet-Cookie: sid=accountA; Path=/\r\n\r\n<h1>Account A Secret</h1>"
            case "GET /cookies/echo HTTP/1.1":
                return "200\r\nContent-Type: text/plain\r\n\r\necho"
            default:
                return "404\r\n\r\nnothing"
            }
        }
    }

    private final class SchemeTaskStub: NSObject, WKURLSchemeTask {
        let request: URLRequest
        private let onTerminal: (() -> Void)?
        var responses: [URLResponse] = []
        var body = Data()
        var finishCount = 0
        var errors: [Error] = []

        init(_ request: URLRequest, onTerminal: (() -> Void)? = nil) {
            self.request = request
            self.onTerminal = onTerminal
        }

        func didReceive(_ response: URLResponse) { responses.append(response) }
        func didReceive(_ data: Data) { body.append(data) }
        func didFinish() {
            finishCount += 1
            onTerminal?()
        }
        func didFailWithError(_ error: Error) {
            errors.append(error)
            onTerminal?()
        }
    }

    private final class CountingEnginePages: EnginePages, @unchecked Sendable {
        private let lock = NSLock()
        private var begins = 0
        private var rollbacks = 0
        private var beginHandler: (@Sendable () -> Void)?
        private var rollbackHandler: (@Sendable () -> Void)?

        var beginCount: Int { lock.withLock { begins } }
        var rollbackCount: Int { lock.withLock { rollbacks } }

        func onBegin(_ handler: (@Sendable () -> Void)?) { lock.withLock { beginHandler = handler } }
        func onRollback(_ handler: (@Sendable () -> Void)?) { lock.withLock { rollbackHandler = handler } }

        func begin() -> (size: Int, count: Int, version: Int)? {
            let handler: (@Sendable () -> Void)? = lock.withLock {
                begins += 1
                return beginHandler
            }
            handler?()
            return (size: 4096, count: 1, version: 1)
        }

        func read(first: Int, count: Int) -> Data? { Data(repeating: 0, count: count * 4096) }
        func commit(_ numbers: [UInt32], _ data: Data, count: Int) -> Bool { true }
        func rollback() {
            let handler: (@Sendable () -> Void)? = lock.withLock {
                rollbacks += 1
                return rollbackHandler
            }
            handler?()
        }
        func copy(to path: String) -> Bool { true }
        func close() {}
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { done in
            DispatchQueue.main.async { done.resume() }
        }
    }

    func testForgetDuringInFlightFetchPageDropsCookiesSkipsRedirectsAndHidesBody() async throws {
        let gatedEngine = GatedEngine()
        let gatedApp = AppHost(engine: gatedEngine, root: Route("mailbox"), store: { _ in AppHost.Store(database: "d", endpoint: "e") }, exchange: { _ in "0\n" }, reachability: ManualReachability())
        gatedApp.start()
        let gatedPages = LocalPages(app: gatedApp, server: server, bundled: nil, copies: folder.appending(path: "gated-fetch-copies"))
        await gatedPages.learn()

        // 1. In-flight redirect with Set-Cookie racing forget(): must not store cookies or follow the redirect.
        let enteredRedirect = expectation(description: "entered PATCH /orders")
        let releaseRedirect = DispatchSemaphore(value: 0)
        gatedEngine.arm(matching: { entry, input in entry == "request" && input.hasPrefix("PATCH /orders ") }, onEnter: { enteredRedirect.fulfill() }, release: releaseRedirect)

        var patch = URLRequest(url: URL(string: "instant-record://app/orders")!)
        patch.httpMethod = "POST"
        patch.setValue("instant-record://app", forHTTPHeaderField: "Origin")
        patch.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        patch.httpBody = Data("_method=patch".utf8)

        let redirectTask = Task { await gatedPages.answer(patch) }
        await fulfillment(of: [enteredRedirect], timeout: 5)
        gatedPages.forget()
        releaseRedirect.signal()

        let redirectAnswer = await redirectTask.value
        XCTAssertEqual(redirectAnswer.status, 503)
        XCTAssertNil(redirectAnswer.headers[LocalPages.elsewhere])
        XCTAssertFalse(String(decoding: redirectAnswer.body, as: UTF8.self).contains("order one"))
        XCTAssertFalse(gatedEngine.asked.contains { $0.hasPrefix("GET /orders/1 ") }, "redirect target must not be fetched after forget()")

        // Account B's request must not inherit Account A's Set-Cookie header.
        let echoAfterRedirect = await gatedPages.answer(URLRequest(url: URL(string: "instant-record://app/cookies/echo")!))
        XCTAssertEqual(echoAfterRedirect.status, 200)
        let firstEcho = try XCTUnwrap(gatedEngine.asked.last { $0.hasPrefix("GET /cookies/echo ") })
        XCTAssertFalse(firstEcho.contains("Cookie:"), firstEcho)
        XCTAssertFalse(firstEcho.contains("acct=A"), firstEcho)

        // 2. In-flight 200 response with body + Set-Cookie racing forget(): must not leak body or cookies.
        let enteredBody = expectation(description: "entered GET /secret")
        let releaseBody = DispatchSemaphore(value: 0)
        gatedEngine.arm(matching: { entry, input in entry == "request" && input.hasPrefix("GET /secret ") }, onEnter: { enteredBody.fulfill() }, release: releaseBody)

        let bodyTask = Task { await gatedPages.answer(URLRequest(url: URL(string: "instant-record://app/secret")!)) }
        await fulfillment(of: [enteredBody], timeout: 5)
        gatedPages.forget()
        releaseBody.signal()

        let bodyAnswer = await bodyTask.value
        XCTAssertEqual(bodyAnswer.status, 503)
        XCTAssertFalse(String(decoding: bodyAnswer.body, as: UTF8.self).contains("Account A Secret"))

        let echoAfterBody = await gatedPages.answer(URLRequest(url: URL(string: "instant-record://app/cookies/echo")!))
        XCTAssertEqual(echoAfterBody.status, 200)
        let secondEcho = try XCTUnwrap(gatedEngine.asked.last { $0.hasPrefix("GET /cookies/echo ") })
        XCTAssertFalse(secondEcho.contains("Cookie:"), secondEcho)
        XCTAssertFalse(secondEcho.contains("sid=accountA"), secondEcho)
    }

    func testForgetDuringInFlightTakeFormAbortsWithoutFollowingPostFormPage() async {
        let gatedEngine = GatedEngine()
        let gatedApp = AppHost(engine: gatedEngine, root: Route("mailbox"), store: { _ in AppHost.Store(database: "d", endpoint: "e") }, exchange: { _ in "0\n" }, reachability: ManualReachability())
        gatedApp.start()
        let gatedPages = LocalPages(app: gatedApp, server: server, bundled: nil, copies: folder.appending(path: "gated-form-copies"))
        await gatedPages.learn()

        let enteredForm = expectation(description: "entered takeForm notices")
        let releaseForm = DispatchSemaphore(value: 0)
        gatedEngine.arm(matching: { entry, _ in entry == "notices" }, onEnter: { enteredForm.fulfill() }, release: releaseForm)

        var request = URLRequest(url: URL(string: "instant-record://app/instant_record/sync_notices/writes/amend")!)
        request.httpMethod = "POST"
        request.setValue("instant-record://app", forHTTPHeaderField: "Origin")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("record_type=Order&record_id=o-1&return_to=%2Forders&overrides%5Btitle%5D=tea".utf8)

        let formTask = Task { await gatedPages.answer(request) }
        await fulfillment(of: [enteredForm], timeout: 5)
        gatedPages.forget()
        releaseForm.signal()

        let answer = await formTask.value
        XCTAssertEqual(answer.status, 503)
        XCTAssertNil(answer.headers[LocalPages.elsewhere])
        XCTAssertFalse(String(decoding: answer.body, as: UTF8.self).contains("two orders"))
        XCTAssertFalse(gatedEngine.asked.contains { $0.hasPrefix("GET /orders ") }, "must not follow through to return_to page after forget()")
    }

    func testForgetDuringInFlightLearnAndReleaseRouteFetchAbortsCleanly() async throws {
        let gatedEngine = GatedEngine()
        let gatedApp = AppHost(engine: gatedEngine, root: Route("mailbox"), store: { _ in AppHost.Store(database: "d", endpoint: "e") }, exchange: { _ in "0\n" }, reachability: ManualReachability())
        gatedApp.start()
        let gatedPages = LocalPages(app: gatedApp, server: server, bundled: nil, copies: folder.appending(path: "gated-routes-copies"))

        // 1. Routes empty -> answer() awaits learn() -> forget() runs mid-flight.
        let enteredLearn = expectation(description: "entered learn routes")
        let releaseLearn = DispatchSemaphore(value: 0)
        gatedEngine.arm(matching: { entry, _ in entry == "routes" }, onEnter: { enteredLearn.fulfill() }, release: releaseLearn)

        let learnTask = Task { await gatedPages.answer(URLRequest(url: URL(string: "instant-record://app/orders")!)) }
        await fulfillment(of: [enteredLearn], timeout: 5)
        gatedPages.forget()
        releaseLearn.signal()

        let learnAnswer = await learnTask.value
        XCTAssertEqual(learnAnswer.status, 503, "forget() during learn() must abort instead of sending away() with empty routes")
        XCTAssertNil(learnAnswer.headers[LocalPages.elsewhere])
        XCTAssertFalse(gatedEngine.asked.contains { $0.hasPrefix("GET /orders ") })

        // 2. Active OTA release + POST form -> answer() awaits fetchRoutes() -> forget() runs mid-flight.
        let releaseFolder = folder.appending(path: "gated-release")
        try FileManager.default.createDirectory(at: releaseFolder, withIntermediateDirectories: true)
        gatedPages.turn(to: (folder: releaseFolder, list: Releases.List(number: 1, requires: 1, routes: ["GET /orders"], files: [:])))

        let enteredReleaseRoutes = expectation(description: "entered fetchRoutes for OTA POST")
        let releaseRoutesSem = DispatchSemaphore(value: 0)
        gatedEngine.arm(matching: { entry, _ in entry == "routes" }, onEnter: { enteredReleaseRoutes.fulfill() }, release: releaseRoutesSem)

        var post = URLRequest(url: URL(string: "instant-record://app/orders")!)
        post.httpMethod = "POST"
        post.setValue("instant-record://app", forHTTPHeaderField: "Origin")
        post.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        post.httpBody = Data("_method=patch".utf8)

        let releasePostTask = Task { await gatedPages.answer(post) }
        await fulfillment(of: [enteredReleaseRoutes], timeout: 5)
        gatedPages.forget()
        releaseRoutesSem.signal()

        let releasePostAnswer = await releasePostTask.value
        XCTAssertEqual(releasePostAnswer.status, 503)
        XCTAssertFalse(gatedEngine.asked.contains { $0.hasPrefix("PATCH /orders ") })
    }

    func testForgetCancelsActiveProxyStreamsAndFailsTasksOnce() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let entered = expectation(description: "proxy request entered network")
        let release = DispatchSemaphore(value: 0)
        StubURLProtocol.useAction { request in
            let url = request.url!
            return .deferred {
                entered.fulfill()
                _ = release.wait(timeout: .now() + 5)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!, Data("account-a-sync".utf8), .notAllowed)
            }
        }

        let releaseFolder = folder.appending(path: "proxy-release")
        try FileManager.default.createDirectory(at: releaseFolder, withIntermediateDirectories: true)
        let proxyPages = LocalPages(app: app, server: server, bundled: nil, copies: folder.appending(path: "proxy-copies"), session: session)
        proxyPages.turn(to: (folder: releaseFolder, list: Releases.List(number: 1, requires: 1, routes: [], files: [:])))

        let web = WKWebView()
        let task = SchemeTaskStub(URLRequest(url: URL(string: "instant-record://app/instant_record/records?id=1")!))
        proxyPages.webView(web, start: task)
        await fulfillment(of: [entered], timeout: 5)
        XCTAssertEqual(proxyPages.proxies.count, 1)

        proxyPages.forget()
        XCTAssertTrue(proxyPages.proxies.isEmpty, "forget() must cancel and clear active proxy streams")
        XCTAssertEqual(task.errors.count, 1)
        XCTAssertEqual((task.errors.first as? URLError)?.code, .userAuthenticationRequired)
        XCTAssertEqual(task.finishCount, 0)
        XCTAssertTrue(task.responses.isEmpty)
        XCTAssertTrue(task.body.isEmpty)

        // Late stop and network completion must not double-fail or deliver stale bytes.
        proxyPages.webView(web, stop: task)
        release.signal()
        await drainMainQueue()
        await drainMainQueue()
        XCTAssertEqual(task.errors.count, 1)
        XCTAssertEqual(task.finishCount, 0)
        XCTAssertTrue(task.responses.isEmpty)
        XCTAssertTrue(task.body.isEmpty)
    }

    func testForgetFencesActiveBorrowingRequestsAndRevokesLateLease() async throws {
        let dbFile = folder.appending(path: "lender.sqlite3")
        try Data("db".utf8).write(to: dbFile)
        let thread = EngineThread()
        defer {
            thread.stop()
            thread.wait()
        }
        let enginePages = CountingEnginePages()
        let lender = DatabaseLender(run: thread.run, path: { dbFile.path }, open: { _ in enginePages }, idle: 5, most: 10)

        let releaseFolder = folder.appending(path: "borrow-release")
        try FileManager.default.createDirectory(at: releaseFolder, withIntermediateDirectories: true)
        let borrowPages = LocalPages(app: nil, server: server, bundled: nil, copies: folder.appending(path: "borrow-copies"))
        borrowPages.lender = lender
        borrowPages.turn(to: (folder: releaseFolder, list: Releases.List(number: 1, requires: 1, routes: [], files: [:])), shares: true)

        let web = WKWebView()
        func postBridge(_ path: String, onTerminal: (() -> Void)? = nil) -> SchemeTaskStub {
            var request = URLRequest(url: URL(string: "instant-record://app/instant_record_database/\(path)")!)
            request.httpMethod = "POST"
            request.setValue("instant-record://app", forHTTPHeaderField: "Origin")
            return SchemeTaskStub(request, onTerminal: onTerminal)
        }

        // Open once to learn the active database id.
        let openedDone = expectation(description: "open database")
        let openTask = postBridge("open") { openedDone.fulfill() }
        borrowPages.webView(web, start: openTask)
        await fulfillment(of: [openedDone], timeout: 5)
        let databaseID = try XCTUnwrap(((try? JSONSerialization.jsonObject(with: openTask.body)) as? [String: Any])?["database"] as? String)

        // 1. Queued lease behind a blocked engine thread: forget() marks borrower left before wanted() runs.
        let blockerEntered = expectation(description: "engine thread blocked")
        let releaseBlocker = DispatchSemaphore(value: 0)
        thread.run {
            blockerEntered.fulfill()
            _ = releaseBlocker.wait(timeout: .now() + 5)
        }
        await fulfillment(of: [blockerEntered], timeout: 5)

        let queuedLease = postBridge("lease?database=\(databaseID)")
        borrowPages.webView(web, start: queuedLease)
        borrowPages.forget()

        XCTAssertEqual(queuedLease.errors.count, 1)
        XCTAssertEqual((queuedLease.errors.first as? URLError)?.code, .cancelled)
        XCTAssertEqual(queuedLease.finishCount, 0)
        XCTAssertTrue(queuedLease.responses.isEmpty)

        let flushed = expectation(description: "engine thread flushed after queued lease")
        releaseBlocker.signal()
        thread.run { flushed.fulfill() }
        await fulfillment(of: [flushed], timeout: 5)
        await drainMainQueue()
        XCTAssertEqual(enginePages.beginCount, 0, "queued lease whose borrower left during forget() must not begin a transaction")
        XCTAssertEqual(queuedLease.errors.count, 1)
        XCTAssertEqual(queuedLease.finishCount, 0)

        // 2. Lease already begun on engine thread whose reply races forget() on main: token must be revoked immediately.
        let leaseBegun = DispatchSemaphore(value: 0)
        let rolledBack = expectation(description: "late lease token revoked and rolled back")
        enginePages.onBegin { leaseBegun.signal() }
        enginePages.onRollback { rolledBack.fulfill() }

        let lateLease = postBridge("lease?database=\(databaseID)")
        borrowPages.webView(web, start: lateLease)
        XCTAssertEqual(leaseBegun.wait(timeout: .now() + 5), .success)
        // Main thread is still holding this turn, so reply's DispatchQueue.main.async has not executed yet.
        borrowPages.forget()
        XCTAssertEqual(lateLease.errors.count, 1)
        XCTAssertEqual((lateLease.errors.first as? URLError)?.code, .cancelled)
        XCTAssertTrue(lateLease.responses.isEmpty)

        // Yield main so reply runs, sees !borrower.there, revokes the token, and rolls back well before the 5s idle timeout.
        await fulfillment(of: [rolledBack], timeout: 2)
        await drainMainQueue()
        XCTAssertEqual(enginePages.beginCount, 1)
        XCTAssertEqual(enginePages.rollbackCount, 1)
        XCTAssertEqual(lateLease.errors.count, 1)
        XCTAssertEqual(lateLease.finishCount, 0)
        XCTAssertTrue(lateLease.responses.isEmpty)

        // 3. Sync request racing forget() before its Task executes: fails with cancelled and does not deliver a late reply.
        let syncTask = postBridge("sync")
        borrowPages.webView(web, start: syncTask)
        borrowPages.forget()
        await drainMainQueue()
        await drainMainQueue()
        XCTAssertEqual(syncTask.errors.count, 1)
        XCTAssertEqual((syncTask.errors.first as? URLError)?.code, .cancelled)
        XCTAssertEqual(syncTask.finishCount, 0)
        XCTAssertTrue(syncTask.responses.isEmpty)
    }

    func testForgetFailsInFlightSchemeTasksOnceAndNeverTouchesStoppedTasks() async {
        let gatedEngine = GatedEngine()
        let gatedApp = AppHost(engine: gatedEngine, root: Route("mailbox"), store: { _ in AppHost.Store(database: "d", endpoint: "e") }, exchange: { _ in "0\n" }, reachability: ManualReachability())
        gatedApp.start()
        let gatedPages = LocalPages(app: gatedApp, server: server, bundled: nil, copies: folder.appending(path: "scheme-task-copies"))
        await gatedPages.learn()
        let web = WKWebView()

        // 1. Running scheme task racing forget(): failed once with cancelled, never receives Account A's HTTP response.
        let enteredRunning = expectation(description: "scheme task entered GET /secret")
        let releaseRunning = DispatchSemaphore(value: 0)
        gatedEngine.arm(matching: { entry, input in entry == "request" && input.hasPrefix("GET /secret ") }, onEnter: { enteredRunning.fulfill() }, release: releaseRunning)

        let runningTask = SchemeTaskStub(URLRequest(url: URL(string: "instant-record://app/secret")!))
        gatedPages.webView(web, start: runningTask)
        await fulfillment(of: [enteredRunning], timeout: 5)
        gatedPages.forget()

        XCTAssertEqual(runningTask.errors.count, 1)
        XCTAssertEqual((runningTask.errors.first as? URLError)?.code, .cancelled)
        XCTAssertEqual(runningTask.finishCount, 0)
        XCTAssertTrue(runningTask.responses.isEmpty)

        gatedPages.webView(web, stop: runningTask)
        releaseRunning.signal()
        await drainMainQueue()
        await drainMainQueue()
        XCTAssertEqual(runningTask.errors.count, 1)
        XCTAssertEqual(runningTask.finishCount, 0)
        XCTAssertTrue(runningTask.responses.isEmpty)
        XCTAssertTrue(runningTask.body.isEmpty)

        // 2. Task stopped before forget(): forget() and late answer completion must never touch it.
        let enteredStopped = expectation(description: "stopped scheme task entered GET /secret")
        let releaseStopped = DispatchSemaphore(value: 0)
        gatedEngine.arm(matching: { entry, input in entry == "request" && input.hasPrefix("GET /secret ") }, onEnter: { enteredStopped.fulfill() }, release: releaseStopped)

        let stoppedTask = SchemeTaskStub(URLRequest(url: URL(string: "instant-record://app/secret")!))
        gatedPages.webView(web, start: stoppedTask)
        await fulfillment(of: [enteredStopped], timeout: 5)
        gatedPages.webView(web, stop: stoppedTask)
        gatedPages.forget()
        releaseStopped.signal()
        await drainMainQueue()
        await drainMainQueue()

        XCTAssertTrue(stoppedTask.errors.isEmpty, "stopped task must not be failed by forget()")
        XCTAssertEqual(stoppedTask.finishCount, 0)
        XCTAssertTrue(stoppedTask.responses.isEmpty)
    }

    func testForgetPreservesDocumentDatabaseFenceUntilNextAccountCommits() async throws {
        let dbEngine = GatedEngine()
        let docFolder = folder!
        let dbApp = AppHost(
            engine: dbEngine,
            root: Route("accountA"),
            store: { route in AppHost.Store(database: docFolder.appending(path: "\(route.screen).sqlite3").path, endpoint: "e") },
            exchange: { _ in "0\n" },
            reachability: ManualReachability()
        )
        dbApp.start()
        let switched = expectation(description: "switched to accountB")
        let dbPages = LocalPages(app: dbApp, server: server, bundled: nil, copies: folder.appending(path: "doc-fence-copies"))
        await dbPages.learn()
        let web = WKWebView()
        dbPages.committed(web)

        dbApp.switched = {
            dbPages.forget()
            switched.fulfill()
        }
        dbApp.replace(with: Route("accountB"))
        await fulfillment(of: [switched], timeout: 5)

        // Before Account B commits a new document in `web`, a POST from Account A's still-open DOM must still be rejected.
        var post = URLRequest(url: URL(string: "instant-record://app/orders")!)
        post.httpMethod = "POST"
        post.setValue("instant-record://app", forHTTPHeaderField: "Origin")
        post.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        post.httpBody = Data("_method=patch&title=stale".utf8)

        let staleDone = expectation(description: "stale POST answered")
        let staleTask = SchemeTaskStub(post) { staleDone.fulfill() }
        dbPages.webView(web, start: staleTask)
        await fulfillment(of: [staleDone], timeout: 5)
        XCTAssertEqual((staleTask.responses.first as? HTTPURLResponse)?.statusCode, 500)
        XCTAssertFalse(dbEngine.asked.contains { $0.contains("title=stale") }, "stale Account A document must not write to Account B after forget()")

        // Once Account B commits, writes from `web` target Account B normally.
        dbPages.committed(web)
        let freshDone = expectation(description: "fresh POST answered")
        let freshTask = SchemeTaskStub(post) { freshDone.fulfill() }
        dbPages.webView(web, start: freshTask)
        await fulfillment(of: [freshDone], timeout: 5)
        XCTAssertEqual((freshTask.responses.first as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(dbEngine.asked.contains { $0.contains("title=stale") })
    }

    private final class PausedClock: Timekeeper {
        private var scheduled: [() -> Void] = []
        var onSchedule: ((TimeInterval) -> Void)?

        func after(_ seconds: TimeInterval, _ block: @escaping () -> Void) -> () -> Void {
            var cancelled = false
            scheduled.append {
                if !cancelled { block() }
            }
            onSchedule?(seconds)
            return { cancelled = true }
        }

        func flush() {
            let pending = scheduled
            scheduled = []
            for block in pending { block() }
        }
    }

    func testStopCancelsInFlightAssetDownloadAndPreventsCaching() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let started = expectation(description: "asset download started")
        let stopped = expectation(description: "asset URLSession task stopped on webView(_:stop:)")
        let delivered = expectation(description: "late stub delivery finished")
        let release = DispatchSemaphore(value: 0)
        var released = false
        defer {
            if !released { release.signal() }
        }

        StubURLProtocol.useAction { request in
            let url = request.url!
            started.fulfill()
            return .deferred({
                _ = release.wait(timeout: .now() + 5)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("body{color:purple}".utf8), .notAllowed)
            }, afterDeliver: {
                delivered.fulfill()
            })
        }
        StubURLProtocol.onStop { _ in stopped.fulfill() }

        let copies = folder.appending(path: "stop-asset-copies")
        let assetPages = LocalPages(app: app, server: server, bundled: nil, copies: copies, session: session)
        let web = WKWebView()
        let task = SchemeTaskStub(URLRequest(url: URL(string: "instant-record://app/assets/hero-1234abcd.css")!))

        assetPages.webView(web, start: task)
        await fulfillment(of: [started], timeout: 5)
        XCTAssertEqual(assetPages.schemeTasks.count, 1)

        assetPages.webView(web, stop: task)
        XCTAssertTrue(assetPages.schemeTasks.isEmpty)
        await fulfillment(of: [stopped], timeout: 5)

        released = true
        release.signal()
        await fulfillment(of: [delivered], timeout: 5)
        await drainMainQueue()
        await drainMainQueue()

        XCTAssertFalse(FileManager.default.fileExists(atPath: copies.path), "stopped asset download must not write to copies")
        XCTAssertTrue(task.responses.isEmpty)
        XCTAssertTrue(task.body.isEmpty)
        XCTAssertEqual(task.finishCount, 0)
        XCTAssertTrue(task.errors.isEmpty)
    }

    func testForgetCancelsInFlightAssetDownloadFailsTaskAndPreventsCaching() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let started = expectation(description: "asset download started")
        let stopped = expectation(description: "asset URLSession task stopped on forget()")
        let delivered = expectation(description: "late stub delivery finished")
        let release = DispatchSemaphore(value: 0)
        var released = false
        defer {
            if !released { release.signal() }
        }

        StubURLProtocol.useAction { request in
            let url = request.url!
            started.fulfill()
            return .deferred({
                _ = release.wait(timeout: .now() + 5)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("body{color:orange}".utf8), .notAllowed)
            }, afterDeliver: {
                delivered.fulfill()
            })
        }
        StubURLProtocol.onStop { _ in stopped.fulfill() }

        let copies = folder.appending(path: "forget-asset-copies")
        let assetPages = LocalPages(app: app, server: server, bundled: nil, copies: copies, session: session)
        let web = WKWebView()
        let task = SchemeTaskStub(URLRequest(url: URL(string: "instant-record://app/assets/private-1234abcd.css")!))

        assetPages.webView(web, start: task)
        await fulfillment(of: [started], timeout: 5)
        XCTAssertEqual(assetPages.schemeTasks.count, 1)

        assetPages.forget()
        XCTAssertTrue(assetPages.schemeTasks.isEmpty)
        XCTAssertEqual(task.errors.count, 1)
        XCTAssertEqual((task.errors.first as? URLError)?.code, .cancelled)
        XCTAssertTrue(task.responses.isEmpty)
        XCTAssertEqual(task.finishCount, 0)

        await fulfillment(of: [stopped], timeout: 5)

        released = true
        release.signal()
        await fulfillment(of: [delivered], timeout: 5)
        await drainMainQueue()
        await drainMainQueue()

        XCTAssertFalse(FileManager.default.fileExists(atPath: copies.path), "forgotten asset download must not write stale file to copies")
        XCTAssertEqual(task.errors.count, 1)
        XCTAssertTrue(task.responses.isEmpty)
        XCTAssertTrue(task.body.isEmpty)
        XCTAssertEqual(task.finishCount, 0)
    }

    func testStopAndForgetCancelInFlightDatabaseSyncTaskAndReleaseRefreshWaiter() async throws {
        let clock = PausedClock()
        let syncApp = AppHost(
            engine: PageEngine(),
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: "d", endpoint: "e") },
            exchange: { _ in "0\n" },
            clock: clock,
            reachability: ManualReachability()
        )
        syncApp.start()

        let releaseFolder = folder.appending(path: "sync-cancel-release")
        try FileManager.default.createDirectory(at: releaseFolder, withIntermediateDirectories: true)
        let syncPages = LocalPages(app: syncApp, server: server, bundled: nil, copies: folder.appending(path: "sync-cancel-copies"))
        syncPages.turn(to: (folder: releaseFolder, list: Releases.List(number: 1, requires: 1, routes: [], files: [:])), shares: true)

        let web = WKWebView()
        func syncRequest() -> SchemeTaskStub {
            var request = URLRequest(url: URL(string: "instant-record://app/instant_record_database/sync")!)
            request.httpMethod = "POST"
            request.setValue("instant-record://app", forHTTPHeaderField: "Origin")
            return SchemeTaskStub(request)
        }

        // 1. webView(_:stop:) cancels an in-flight sync task and releases its RefreshWaiter immediately.
        let scheduledStop = expectation(description: "first sync scheduled refresh")
        clock.onSchedule = { delay in
            if delay == 0 {
                clock.onSchedule = nil
                scheduledStop.fulfill()
            }
        }
        let stoppedSync = syncRequest()
        syncPages.webView(web, start: stoppedSync)
        await fulfillment(of: [scheduledStop], timeout: 5)
        XCTAssertEqual(syncApp.refreshing.count, 1)
        XCTAssertEqual(syncPages.schemeTasks.count, 1)

        syncPages.webView(web, stop: stoppedSync)
        XCTAssertTrue(syncPages.schemeTasks.isEmpty)
        await Task.yield()
        await drainMainQueue()
        await drainMainQueue()

        XCTAssertTrue(syncApp.refreshing.isEmpty, "stopping sync task must release queued RefreshWaiter without waiting for a sync pass")
        XCTAssertTrue(syncApp.passing.isEmpty)
        XCTAssertTrue(stoppedSync.responses.isEmpty)
        XCTAssertTrue(stoppedSync.body.isEmpty)
        XCTAssertEqual(stoppedSync.finishCount, 0)
        XCTAssertTrue(stoppedSync.errors.isEmpty)

        // 2. forget() cancels an in-flight sync task, fails it with .cancelled, and releases its RefreshWaiter immediately.
        syncApp.front(true)
        syncApp.front(false)
        let scheduledForget = expectation(description: "second sync scheduled refresh")
        clock.onSchedule = { delay in
            if delay == 0 {
                clock.onSchedule = nil
                scheduledForget.fulfill()
            }
        }
        let forgottenSync = syncRequest()
        syncPages.webView(web, start: forgottenSync)
        await fulfillment(of: [scheduledForget], timeout: 5)
        XCTAssertEqual(syncApp.refreshing.count, 1)
        XCTAssertEqual(syncPages.schemeTasks.count, 1)

        syncPages.forget()
        XCTAssertTrue(syncPages.schemeTasks.isEmpty)
        XCTAssertEqual(forgottenSync.errors.count, 1)
        XCTAssertEqual((forgottenSync.errors.first as? URLError)?.code, .cancelled)
        XCTAssertTrue(forgottenSync.responses.isEmpty)
        XCTAssertEqual(forgottenSync.finishCount, 0)

        await Task.yield()
        await drainMainQueue()
        await drainMainQueue()

        XCTAssertTrue(syncApp.refreshing.isEmpty, "forget() must release queued RefreshWaiter without waiting for a sync pass")
        XCTAssertTrue(syncApp.passing.isEmpty)

        // Flushing the paused sync schedule afterwards must not deliver any late replies to either task.
        clock.flush()
        await drainMainQueue()
        await drainMainQueue()
        XCTAssertTrue(stoppedSync.responses.isEmpty)
        XCTAssertEqual(stoppedSync.finishCount, 0)
        XCTAssertTrue(stoppedSync.errors.isEmpty)
        XCTAssertTrue(forgottenSync.responses.isEmpty)
        XCTAssertEqual(forgottenSync.finishCount, 0)
        XCTAssertEqual(forgottenSync.errors.count, 1)
    }

    func testStopAbortsInFlightRedirectLoopAndTokenPreventsStaleCleanupOfReusedTask() async throws {
        let gatedEngine = GatedEngine()
        let gatedApp = AppHost(engine: gatedEngine, root: Route("mailbox"), store: { _ in AppHost.Store(database: "d", endpoint: "e") }, exchange: { _ in "0\n" }, reachability: ManualReachability())
        gatedApp.start()
        let gatedPages = LocalPages(app: gatedApp, server: server, bundled: nil, copies: folder.appending(path: "stop-redirect-copies"))
        await gatedPages.learn()
        let web = WKWebView()

        // 1. Stopping during a 302 redirect hop aborts before keeping cookies or fetching the redirect target.
        let enteredRedirect = expectation(description: "entered PATCH /orders")
        let releaseRedirect = DispatchSemaphore(value: 0)
        gatedEngine.arm(matching: { entry, input in entry == "request" && input.hasPrefix("PATCH /orders ") }, onEnter: { enteredRedirect.fulfill() }, release: releaseRedirect)

        var patch = URLRequest(url: URL(string: "instant-record://app/orders")!)
        patch.httpMethod = "POST"
        patch.setValue("instant-record://app", forHTTPHeaderField: "Origin")
        patch.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        patch.httpBody = Data("_method=patch".utf8)

        let patchTask = SchemeTaskStub(patch)
        gatedPages.webView(web, start: patchTask)
        await fulfillment(of: [enteredRedirect], timeout: 5)

        gatedPages.webView(web, stop: patchTask)
        XCTAssertTrue(gatedPages.schemeTasks.isEmpty)
        releaseRedirect.signal()
        let engineDrained = expectation(description: "engine thread finished PATCH /orders")
        gatedApp.afterwards { engineDrained.fulfill() }
        await fulfillment(of: [engineDrained], timeout: 5)
        await drainMainQueue()
        await drainMainQueue()

        XCTAssertFalse(gatedEngine.asked.contains { $0.hasPrefix("GET /orders/1 ") }, "stopped task must not follow redirect hop")
        XCTAssertTrue(patchTask.responses.isEmpty)
        XCTAssertEqual(patchTask.finishCount, 0)
        XCTAssertTrue(patchTask.errors.isEmpty)

        let echo = await gatedPages.answer(URLRequest(url: URL(string: "instant-record://app/cookies/echo")!))
        XCTAssertEqual(echo.status, 200)
        let lastEcho = try XCTUnwrap(gatedEngine.asked.last { $0.hasPrefix("GET /cookies/echo ") })
        XCTAssertFalse(lastEcho.contains("acct=A"), lastEcho)

        // 2. Reusing the same task ObjectIdentifier after stop: cancelled task's defer must not clear the newer task.
        let enteredFirst = expectation(description: "first GET /secret entered engine")
        let releaseFirst = DispatchSemaphore(value: 0)
        gatedEngine.arm(matching: { entry, input in entry == "request" && input.hasPrefix("GET /secret ") }, onEnter: { enteredFirst.fulfill() }, release: releaseFirst)

        let secondDone = expectation(description: "reused task completed on second start")
        let reusedTask = SchemeTaskStub(URLRequest(url: URL(string: "instant-record://app/secret")!)) { secondDone.fulfill() }
        gatedPages.webView(web, start: reusedTask)
        await fulfillment(of: [enteredFirst], timeout: 5)

        gatedPages.webView(web, stop: reusedTask)
        XCTAssertTrue(gatedPages.schemeTasks.isEmpty)

        let enteredSecond = expectation(description: "second GET /secret entered engine")
        let releaseSecond = DispatchSemaphore(value: 0)
        gatedEngine.arm(matching: { entry, input in entry == "request" && input.hasPrefix("GET /secret ") }, onEnter: { enteredSecond.fulfill() }, release: releaseSecond)

        gatedPages.webView(web, start: reusedTask)
        releaseFirst.signal()
        await fulfillment(of: [enteredSecond], timeout: 5)
        await drainMainQueue()
        await drainMainQueue()

        XCTAssertEqual(gatedPages.schemeTasks.count, 1, "cancelled task defer must not remove newer task with matching ObjectIdentifier")
        XCTAssertEqual(reusedTask.finishCount, 0)

        releaseSecond.signal()
        await fulfillment(of: [secondDone], timeout: 5)
        await drainMainQueue()
        XCTAssertEqual(reusedTask.finishCount, 1)
        XCTAssertEqual(reusedTask.responses.count, 1)
        XCTAssertTrue(reusedTask.errors.isEmpty)
        XCTAssertTrue(gatedPages.schemeTasks.isEmpty)
    }

    func testDeinitCancelsInFlightSyncTaskAndReleasesRefreshWaiter() async throws {
        let clock = PausedClock()
        let syncApp = AppHost(
            engine: PageEngine(),
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: "d", endpoint: "http://example.test") },
            exchange: { _ in "200\n{}" },
            clock: clock,
            reachability: ManualReachability()
        )
        syncApp.start()
        syncApp.settle()

        var syncRequest = URLRequest(url: URL(string: "instant-record://app/instant_record_database/sync")!)
        syncRequest.httpMethod = "POST"
        syncRequest.setValue("instant-record://app", forHTTPHeaderField: "Origin")

        let syncTask = SchemeTaskStub(syncRequest)
        let web = WKWebView()
        weak var weakPages: LocalPages?
        do {
            let syncPages = LocalPages(app: syncApp, server: server, bundled: nil, copies: folder.appending(path: "deinit-sync-copies"))
            weakPages = syncPages
            syncPages.webView(web, start: syncTask)
            await drainMainQueue()
            await drainMainQueue()
            XCTAssertEqual(syncApp.refreshing.count, 1, "in-flight sync task must queue a RefreshWaiter")
            XCTAssertEqual(syncPages.schemeTasks.count, 1)
        }

        XCTAssertNil(weakPages, "LocalPages must deallocate without a retain cycle through in-flight sync tasks")
        await Task.yield()
        await drainMainQueue()
        await drainMainQueue()

        XCTAssertTrue(syncApp.refreshing.isEmpty, "LocalPages.deinit must cancel in-flight sync task and release RefreshWaiter without waiting for a sync pass")
        XCTAssertTrue(syncApp.passing.isEmpty)
        XCTAssertTrue(syncTask.responses.isEmpty)
        XCTAssertEqual(syncTask.finishCount, 0)
        XCTAssertTrue(syncTask.errors.isEmpty)
    }

    private final class MutableRequestSchemeTaskStub: NSObject, WKURLSchemeTask {
        var request: URLRequest
        private let onTerminal: (() -> Void)?
        var responses: [URLResponse] = []
        var body = Data()
        var finishCount = 0
        var errors: [Error] = []

        init(_ request: URLRequest, onTerminal: (() -> Void)? = nil) {
            self.request = request
            self.onTerminal = onTerminal
        }

        func didReceive(_ response: URLResponse) { responses.append(response) }
        func didReceive(_ data: Data) { body.append(data) }
        func didFinish() {
            finishCount += 1
            onTerminal?()
        }
        func didFailWithError(_ error: Error) {
            errors.append(error)
            onTerminal?()
        }
    }

    func testBundledFileRejectsEscapingSymlinksAndDirectoriesWhileServingRegularFiles() throws {
        let fm = FileManager.default
        let pagesDir = folder.appending(path: "Pages")
        let assetsDir = pagesDir.appending(path: "assets")
        let outsideDir = folder.appending(path: "outside-dir")
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        try Data("outside-secret".utf8).write(to: outsideDir.appending(path: "leak.css"))
        try Data("/*base*/".utf8).write(to: assetsDir.appending(path: "base.css"))
        try Data().write(to: assetsDir.appending(path: "empty.css"))

        // 1. Direct file symlink pointing outside bundled root.
        try fm.createSymbolicLink(
            atPath: assetsDir.appending(path: "escape.css").path,
            withDestinationPath: folder.appending(path: "secret.css").path
        )
        // 2. Directory symlink pointing outside bundled root.
        try fm.createSymbolicLink(
            atPath: assetsDir.appending(path: "outside").path,
            withDestinationPath: outsideDir.path
        )
        // 3. Un-fingerprinted fallback symlink pointing outside bundled root.
        try fm.createSymbolicLink(
            atPath: assetsDir.appending(path: "plain-escape.css").path,
            withDestinationPath: folder.appending(path: "secret.css").path
        )
        // 4. Fingerprinted file symlink pointing outside bundled root when base.css exists inside root.
        try fm.createSymbolicLink(
            atPath: assetsDir.appending(path: "base-1a2b3c4d5e.css").path,
            withDestinationPath: folder.appending(path: "secret.css").path
        )
        // 5. Dangling symlink inside bundled root.
        try fm.createSymbolicLink(
            atPath: assetsDir.appending(path: "dangling.css").path,
            withDestinationPath: folder.appending(path: "does-not-exist.css").path
        )
        // 6. Regular symlink staying strictly inside bundled root.
        try fm.createSymbolicLink(
            atPath: assetsDir.appending(path: "alias.css").path,
            withDestinationPath: "a.css"
        )

        let trailingSlashRoot = URL(fileURLWithPath: pagesDir.path + "/", isDirectory: true)
        for root in [pagesDir, trailingSlashRoot] {
            // Regular files and valid fingerprinted fallback inside temp-dir root still work.
            let regular = try XCTUnwrap(pages.bundledFile("/assets/a.css", in: root))
            XCTAssertEqual(String(decoding: regular.data, as: UTF8.self), "body{}")
            let fingerprinted = try XCTUnwrap(pages.bundledFile("/assets/base-deadbeef01.css", in: root))
            XCTAssertEqual(String(decoding: fingerprinted.data, as: UTF8.self), "/*base*/")
            let internalAlias = try XCTUnwrap(pages.bundledFile("/assets/alias.css", in: root))
            XCTAssertEqual(String(decoding: internalAlias.data, as: UTF8.self), "body{}")
            let emptyFile = try XCTUnwrap(pages.bundledFile("/assets/empty.css", in: root))
            XCTAssertTrue(emptyFile.data.isEmpty)

            // Escaping symlinks (direct, directory, un-fingerprinted fallback, fingerprinted),
            // dangling symlinks, and directories are all rejected.
            XCTAssertNil(pages.bundledFile("/assets/escape.css", in: root))
            XCTAssertNil(pages.bundledFile("/assets/outside/leak.css", in: root))
            XCTAssertNil(pages.bundledFile("/assets/plain-escape-1a2b3c4d5e.css", in: root))
            XCTAssertNil(pages.bundledFile("/assets/base-1a2b3c4d5e.css", in: root))
            XCTAssertNil(pages.bundledFile("/assets/dangling.css", in: root))
            XCTAssertNil(pages.bundledFile("/assets", in: root))
        }
    }

    func testBundledFileRejectsFingerprintedDotfileFallbackBypass() throws {
        let pagesDir = folder.appending(path: "Pages")
        let assetsDir = pagesDir.appending(path: "assets")
        try Data("SECRET=1".utf8).write(to: pagesDir.appending(path: ".env"))
        try Data("ASSETS_SECRET=1".utf8).write(to: assetsDir.appending(path: ".env"))
        try Data("ds-store".utf8).write(to: assetsDir.appending(path: ".DS_Store"))
        try Data("/*hidden*/".utf8).write(to: pagesDir.appending(path: ".hidden.css"))
        try Data("/*base*/".utf8).write(to: assetsDir.appending(path: "base.css"))
        try Data("console.log(1)".utf8).write(to: pagesDir.appending(path: "app.js"))

        XCTAssertNil(pages.bundledFile("/-12345678.env", in: pagesDir))
        XCTAssertNil(pages.bundledFile("/assets/-12345678.env", in: pagesDir))
        XCTAssertNil(pages.bundledFile("/assets/-12345678.DS_Store", in: pagesDir))
        XCTAssertNil(pages.bundledFile("/.hidden-12345678.css", in: pagesDir))

        let base = try XCTUnwrap(pages.bundledFile("/assets/base-1a2b3c4d5e.css", in: pagesDir))
        XCTAssertEqual(String(decoding: base.data, as: UTF8.self), "/*base*/")
        let appJS = try XCTUnwrap(pages.bundledFile("/app-1a2b3c4d5e.js", in: pagesDir))
        XCTAssertEqual(String(decoding: appJS.data, as: UTF8.self), "console.log(1)")
    }

    func testLendRevokesLeaseTokenWhenTaskMissingFromRunningOrResponseInvalid() async throws {
        let dbFile = folder.appending(path: "lend-revoke.sqlite3")
        try Data("db".utf8).write(to: dbFile)
        let thread = EngineThread()
        let enginePages = CountingEnginePages()
        let lender = DatabaseLender(run: thread.run, path: { dbFile.path }, open: { _ in enginePages }, idle: 5, most: 10)
        defer {
            lender.close()
            thread.stop()
            thread.wait()
        }

        let releaseFolder = folder.appending(path: "lend-revoke-release")
        try FileManager.default.createDirectory(at: releaseFolder, withIntermediateDirectories: true)
        let borrowPages = LocalPages(app: nil, server: server, bundled: nil, copies: folder.appending(path: "lend-revoke-copies"))
        borrowPages.lender = lender
        borrowPages.turn(to: (folder: releaseFolder, list: Releases.List(number: 1, requires: 1, routes: [], files: [:])), shares: true)

        let web = WKWebView()
        func makeBridgeRequest(_ path: String) -> URLRequest {
            var request = URLRequest(url: URL(string: "instant-record://app/instant_record_database/\(path)")!)
            request.httpMethod = "POST"
            request.setValue("instant-record://app", forHTTPHeaderField: "Origin")
            return request
        }

        // Open once to learn the active database id.
        let openedDone = expectation(description: "open database")
        let openTask = MutableRequestSchemeTaskStub(makeBridgeRequest("open")) { openedDone.fulfill() }
        borrowPages.webView(web, start: openTask)
        await fulfillment(of: [openedDone], timeout: 5)
        let databaseID = try XCTUnwrap(((try? JSONSerialization.jsonObject(with: openTask.body)) as? [String: Any])?["database"] as? String)

        // 1. borrower.there stays true, but task is already absent from running when reply executes.
        let missingTaskLeaseBegun = DispatchSemaphore(value: 0)
        let missingTaskRolledBack = expectation(description: "lease revoked when task missing from running")
        enginePages.onBegin { missingTaskLeaseBegun.signal() }
        enginePages.onRollback { missingTaskRolledBack.fulfill() }

        let missingTask = MutableRequestSchemeTaskStub(makeBridgeRequest("lease?database=\(databaseID)"))
        borrowPages.webView(web, start: missingTask)
        XCTAssertEqual(missingTaskLeaseBegun.wait(timeout: .now() + 5), .success)

        // While the lease reply is still queued on main, remove `missingTask` from `running`
        // via a non-own proxy request on the same task identity without touching the borrower.
        var foreignProxy = URLRequest(url: URL(string: "instant-record://app/instant_record/sync")!)
        foreignProxy.httpMethod = "POST"
        missingTask.request = foreignProxy
        borrowPages.webView(web, start: missingTask)

        await fulfillment(of: [missingTaskRolledBack], timeout: 1.5)
        await drainMainQueue()
        XCTAssertEqual(enginePages.beginCount, 1)
        XCTAssertEqual(enginePages.rollbackCount, 1)
        XCTAssertTrue(missingTask.responses.isEmpty)

        // 2. borrower.there is true and task is in running, but task.request.url is nil
        //    so HTTPURLResponse cannot be constructed.
        let nilURLLeaseBegun = DispatchSemaphore(value: 0)
        let nilURLRolledBack = expectation(description: "lease revoked when HTTPURLResponse cannot be built")
        enginePages.onBegin { nilURLLeaseBegun.signal() }
        enginePages.onRollback { nilURLRolledBack.fulfill() }

        let nilURLTask = MutableRequestSchemeTaskStub(makeBridgeRequest("lease?database=\(databaseID)"))
        borrowPages.webView(web, start: nilURLTask)
        XCTAssertEqual(nilURLLeaseBegun.wait(timeout: .now() + 5), .success)
        nilURLTask.request.url = nil

        await fulfillment(of: [nilURLRolledBack], timeout: 1.5)
        await drainMainQueue()
        XCTAssertEqual(enginePages.beginCount, 2)
        XCTAssertEqual(enginePages.rollbackCount, 2)
        XCTAssertTrue(nilURLTask.responses.isEmpty)
        XCTAssertEqual(nilURLTask.errors.count, 1, "lend must fail task when HTTPURLResponse cannot be constructed")
        XCTAssertEqual((nilURLTask.errors.first as? URLError)?.code, .badURL)
        XCTAssertEqual(nilURLTask.finishCount, 0)

        // 3. A legitimately delivered lease must NOT be revoked on delivery.
        enginePages.onBegin(nil)
        enginePages.onRollback(nil)
        let deliveredDone = expectation(description: "valid lease delivered")
        let validLeaseTask = MutableRequestSchemeTaskStub(makeBridgeRequest("lease?database=\(databaseID)")) { deliveredDone.fulfill() }
        borrowPages.webView(web, start: validLeaseTask)
        await fulfillment(of: [deliveredDone], timeout: 5)
        let leaseJSON = try XCTUnwrap((try? JSONSerialization.jsonObject(with: validLeaseTask.body)) as? [String: Any])
        let token = try XCTUnwrap(leaseJSON["token"] as? String)
        XCTAssertEqual(enginePages.rollbackCount, 2, "delivered lease must remain active until ended")

        let endedDone = expectation(description: "valid lease ended")
        let endTask = MutableRequestSchemeTaskStub(makeBridgeRequest("end?token=\(token)")) { endedDone.fulfill() }
        borrowPages.webView(web, start: endTask)
        await fulfillment(of: [endedDone], timeout: 5)
        XCTAssertEqual((endTask.responses.first as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(enginePages.rollbackCount, 3)
    }

    func testProxyRejectsNonHTTPResponseMissingResponseAndCrossOriginRedirect() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let releaseFolder = folder.appending(path: "proxy-safety-release")
        try FileManager.default.createDirectory(at: releaseFolder, withIntermediateDirectories: true)
        let proxyPages = LocalPages(app: app, server: server, bundled: nil, copies: folder.appending(path: "proxy-safety-copies"), session: session)
        proxyPages.turn(to: (folder: releaseFolder, list: Releases.List(number: 1, requires: 1, routes: [], files: [:])))
        let web = WKWebView()

        // 1. Non-HTTP URLResponse must cancel and fail with .badServerResponse (never didReceive(data) or didFinish()).
        StubURLProtocol.useAction { request in
            let nonHTTP = URLResponse(url: request.url!, mimeType: "text/plain", expectedContentLength: 4, textEncodingName: "utf-8")
            return .respondRaw(nonHTTP, Data("body".utf8))
        }
        let nonHTTPDone = expectation(description: "non-HTTP proxy finished")
        let nonHTTPTask = SchemeTaskStub(URLRequest(url: URL(string: "instant-record://app/instant_record/records?case=non-http")!)) {
            nonHTTPDone.fulfill()
        }
        proxyPages.webView(web, start: nonHTTPTask)
        await fulfillment(of: [nonHTTPDone], timeout: 5)
        await drainMainQueue()
        XCTAssertTrue(nonHTTPTask.responses.isEmpty)
        XCTAssertTrue(nonHTTPTask.body.isEmpty)
        XCTAssertEqual(nonHTTPTask.finishCount, 0)
        XCTAssertEqual(nonHTTPTask.errors.count, 1)
        XCTAssertEqual((nonHTTPTask.errors.first as? URLError)?.code, .badServerResponse)
        XCTAssertTrue(proxyPages.proxies.isEmpty)

        // 2. Stream completing without a response must fail with .badServerResponse instead of calling didFinish().
        StubURLProtocol.useAction { _ in .finishWithoutResponse(Data("stray".utf8)) }
        let noResponseDone = expectation(description: "no-response proxy finished")
        let noResponseTask = SchemeTaskStub(URLRequest(url: URL(string: "instant-record://app/instant_record/records?case=no-response")!)) {
            noResponseDone.fulfill()
        }
        proxyPages.webView(web, start: noResponseTask)
        await fulfillment(of: [noResponseDone], timeout: 5)
        await drainMainQueue()
        XCTAssertTrue(noResponseTask.responses.isEmpty)
        XCTAssertTrue(noResponseTask.body.isEmpty)
        XCTAssertEqual(noResponseTask.finishCount, 0)
        XCTAssertEqual(noResponseTask.errors.count, 1)
        XCTAssertEqual((noResponseTask.errors.first as? URLError)?.code, .badServerResponse)
        XCTAssertTrue(proxyPages.proxies.isEmpty)

        // 3. Real cross-origin HTTP redirect (distinct loopback origin/port) must be blocked by
        //    ServerStream.willPerformHTTPRedirection AND fail closed in LocalPages.proxy without
        //    forwarding 302/Location or contacting the foreign server.
        let foreignServer = try LoopbackHTTPServer(raw: true) { _, _ in
            "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 6\r\nConnection: close\r\n\r\nstolen"
        }
        defer { foreignServer.stop() }
        let foreignTarget = foreignServer.url.appending(path: "steal").absoluteString
        let originServer = try LoopbackHTTPServer(raw: true) { _, _ in
            "HTTP/1.1 302 Found\r\nLocation: \(foreignTarget)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
        defer { originServer.stop() }

        let loopbackPages = LocalPages(app: nil, server: originServer.url, bundled: nil, copies: folder.appending(path: "proxy-cross-copies"))
        loopbackPages.turn(to: (folder: releaseFolder, list: Releases.List(number: 1, requires: 1, routes: [], files: [:])), shares: true)
        let crossDone = expectation(description: "cross-origin redirect proxy finished")
        let crossTask = SchemeTaskStub(URLRequest(url: URL(string: "instant-record://app/instant_record/cross")!)) {
            crossDone.fulfill()
        }
        loopbackPages.webView(web, start: crossTask)
        await fulfillment(of: [crossDone], timeout: 5)
        await drainMainQueue()
        XCTAssertTrue(crossTask.responses.isEmpty, "blocked cross-origin redirect must not forward 302 or Location header")
        XCTAssertTrue(crossTask.body.isEmpty)
        XCTAssertEqual(crossTask.finishCount, 0)
        XCTAssertEqual(crossTask.errors.count, 1)
        XCTAssertEqual((crossTask.errors.first as? URLError)?.code, .noPermissionsToReadFile)
        XCTAssertEqual(originServer.requestCount, 1)
        XCTAssertEqual(foreignServer.requestCount, 0, "ServerStream must not follow cross-origin redirect to foreign host")
        XCTAssertTrue(loopbackPages.proxies.isEmpty)

        // 4. Same-origin redirects and non-redirect 304 responses still work normally.
        StubURLProtocol.useAction { request in
            let url = request.url!
            if url.path == "/instant_record/not-modified" {
                let response = HTTPURLResponse(url: url, statusCode: 304, httpVersion: "HTTP/1.1", headerFields: ["ETag": "\"v1\""])!
                return .respond(response, Data(), .notAllowed)
            }
            if url.path == "/instant_record/same" {
                let target = self.server.appending(path: "instant_record/final")
                let redirect = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
                return .redirect(URLRequest(url: target), redirect)
            }
            return .respond(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!, Data("same-origin-ok".utf8), .notAllowed)
        }

        let notModifiedDone = expectation(description: "304 proxy finished")
        let notModifiedTask = SchemeTaskStub(URLRequest(url: URL(string: "instant-record://app/instant_record/not-modified")!)) {
            notModifiedDone.fulfill()
        }
        proxyPages.webView(web, start: notModifiedTask)
        await fulfillment(of: [notModifiedDone], timeout: 5)
        await drainMainQueue()
        XCTAssertEqual((notModifiedTask.responses.first as? HTTPURLResponse)?.statusCode, 304)
        XCTAssertEqual(notModifiedTask.finishCount, 1)
        XCTAssertTrue(notModifiedTask.errors.isEmpty)
        XCTAssertTrue(proxyPages.proxies.isEmpty)

        let sameDone = expectation(description: "same-origin redirect proxy finished")
        let sameTask = SchemeTaskStub(URLRequest(url: URL(string: "instant-record://app/instant_record/same")!)) {
            sameDone.fulfill()
        }
        proxyPages.webView(web, start: sameTask)
        await fulfillment(of: [sameDone], timeout: 5)
        await drainMainQueue()
        XCTAssertEqual((sameTask.responses.first as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(String(decoding: sameTask.body, as: UTF8.self), "same-origin-ok")
        XCTAssertEqual(sameTask.finishCount, 1)
        XCTAssertTrue(sameTask.errors.isEmpty)
        XCTAssertTrue(proxyPages.proxies.isEmpty)
    }

    func testServerStreamDefersStartUntilExplicitStartAndRejectsNonHTTPResponse() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let requests = OSAllocatedUnfairLock(initialState: 0)
        StubURLProtocol.use { request in
            requests.withLock { $0 += 1 }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("ok".utf8))
        }

        // 1. Constructing a stream does not start network I/O until start() is called; duplicate start() is a no-op.
        var doneCount = 0
        weak var startedStream: ServerStream?
        do {
            let stream = ServerStream(URLRequest(url: server.appending(path: "sync")), server: server, configuration: configuration, answered: { _ in }, came: { _ in }, ended: { error in
                XCTAssertNil(error)
                doneCount += 1
            })
            startedStream = stream
            await drainMainQueue()
            XCTAssertEqual(requests.withLock { $0 }, 0, "ServerStream.init must not start network task before start()")

            stream.start()
            stream.start()
            try await wait("explicitly started stream completes") { doneCount == 1 }
        }
        XCTAssertEqual(requests.withLock { $0 }, 1, "calling start() twice must not launch a second task")
        try await wait("started stream deallocates") { startedStream == nil }

        // 2. Cancelling before start() suppresses start() and deallocates without leaking a URLSession.
        var cancelledCallbacks = 0
        weak var preCancelledStream: ServerStream?
        do {
            let stream = ServerStream(URLRequest(url: server.appending(path: "sync")), server: server, configuration: configuration, answered: { _ in
                cancelledCallbacks += 1
            }, came: { _ in
                cancelledCallbacks += 1
            }, ended: { _ in
                cancelledCallbacks += 1
            })
            preCancelledStream = stream
            stream.cancel()
            stream.start()
        }
        await drainMainQueue()
        XCTAssertNil(preCancelledStream)
        XCTAssertEqual(requests.withLock { $0 }, 1)
        XCTAssertEqual(cancelledCallbacks, 0)

        // 3. Direct non-HTTP URLResponse cancels with .cancel, fires ended(.badServerResponse) once, and suppresses came/ended.
        let dummySession = URLSession(configuration: .ephemeral)
        defer { dummySession.invalidateAndCancel() }
        let dummyTask = dummySession.dataTask(with: server)
        let nonHTTP = URLResponse(url: server, mimeType: "text/plain", expectedContentLength: 3, textEncodingName: "utf-8")

        var answeredCalls = 0
        var cameCalls = 0
        var endedErrors: [Error?] = []
        var disposition: URLSession.ResponseDisposition?
        let stream = ServerStream(URLRequest(url: server), server: server, configuration: configuration, answered: { _ in
            answeredCalls += 1
        }, came: { _ in
            cameCalls += 1
        }, ended: { error in
            endedErrors.append(error)
        })
        stream.urlSession(dummySession, dataTask: dummyTask, didReceive: nonHTTP) { disposition = $0 }
        stream.urlSession(dummySession, dataTask: dummyTask, didReceive: Data("abc".utf8))
        stream.urlSession(dummySession, task: dummyTask, didCompleteWithError: URLError(.cancelled))

        XCTAssertEqual(disposition, .cancel)
        XCTAssertEqual(answeredCalls, 0)
        XCTAssertEqual(cameCalls, 0)
        XCTAssertEqual(endedErrors.count, 1)
        XCTAssertEqual((endedErrors.first as? URLError)?.code, .badServerResponse)
    }

    func testAssetDiskCacheFencesStaleEpochAndCancelledOperationsAcrossForget() async throws {
        let copies = folder.appending(path: "disk-cache-copies")
        let cachePages = LocalPages(app: app, server: server, bundled: nil, copies: copies)
        let assetCache = cachePages.assetCache
        let remote1 = server.appending(path: "assets/asset-1.js")
        let file1 = assetCache.fileURL(for: remote1)

        // 1. Write at current epoch succeeds and forget() clears synchronously.
        let initialEpoch = assetCache.currentEpoch
        await assetCache.write(Data("v1".utf8), for: remote1, epoch: initialEpoch)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file1.path))
        let readV1 = await assetCache.read(for: remote1, epoch: initialEpoch)
        XCTAssertEqual(readV1, Data("v1".utf8))

        cachePages.forget()
        XCTAssertFalse(FileManager.default.fileExists(atPath: copies.path), "forget() must clear copies synchronously")

        // 2. Stale-epoch write and read after forget() must be no-ops and never recreate copies.
        await assetCache.write(Data("stale".utf8), for: remote1, epoch: initialEpoch)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copies.path), "stale-epoch write must not recreate copies after forget()")
        let staleRead = await assetCache.read(for: remote1, epoch: initialEpoch)
        XCTAssertNil(staleRead)

        // 3. Stale-epoch remove must not evict the next epoch's cached file.
        let nextEpoch = assetCache.currentEpoch
        await assetCache.write(Data("v2".utf8), for: remote1, epoch: nextEpoch)
        await assetCache.remove(for: remote1, epoch: initialEpoch)
        let readV2 = await assetCache.read(for: remote1, epoch: nextEpoch)
        XCTAssertEqual(readV2, Data("v2".utf8), "stale-epoch remove must not evict next account's cached file")

        // 4. Pre-cancelled task must not write to disk.
        let cancelledRemote = server.appending(path: "assets/cancelled-asset.js")
        let cancelledFile = assetCache.fileURL(for: cancelledRemote)
        let alreadyCancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await assetCache.write(Data("nope".utf8), for: cancelledRemote, epoch: nextEpoch)
        }
        await alreadyCancelled.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelledFile.path), "cancelled write must not create cached file")

        // 5. Task cancelled while queued behind an active AssetDiskCache.queue operation must
        //    exercise withTaskCancellationHandler's onCancel and skip disk writes.
        let queuedCancelRemote = server.appending(path: "assets/queued-cancelled.js")
        let queuedCancelFile = assetCache.fileURL(for: queuedCancelRemote)
        let queueEntered = DispatchSemaphore(value: 0)
        let releaseQueue = DispatchSemaphore(value: 0)
        let blockerTask = Task.detached(priority: .userInitiated) {
            await assetCache.perform(epoch: nextEpoch, fallback: ()) {
                queueEntered.signal()
                _ = releaseQueue.wait(timeout: .now() + 5)
            }
        }
        XCTAssertEqual(queueEntered.wait(timeout: .now() + 2), .success, "expected blocker to hold AssetDiskCache.queue")
        let queuedWrite = Task.detached(priority: .userInitiated) {
            await assetCache.write(Data("must-not-write".utf8), for: queuedCancelRemote, epoch: nextEpoch)
        }
        // Let queuedWrite enter withTaskCancellationHandler and enqueue on the blocked serial queue,
        // then cancel it while blockerTask still holds the queue.
        try? await Task.sleep(for: .milliseconds(25))
        queuedWrite.cancel()
        try? await Task.sleep(for: .milliseconds(10))
        releaseQueue.signal()
        await blockerTask.value
        await queuedWrite.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: queuedCancelFile.path), "queued write cancelled while waiting on serial queue must not write to disk")

        // 6. Distinct LocalPages instances sharing the same canonical copies directory (e.g.
        //    HybridSite.local and a background ReleaseTrial) share one AssetDiskCache so
        //    forget() on one drains and fences concurrent writes from the other.
        let trialPages = LocalPages(app: nil, server: server, bundled: nil, copies: copies.appending(path: "."))
        XCTAssertTrue(cachePages.assetCache === trialPages.assetCache, "instances targeting the same canonical copies dir must share one AssetDiskCache")

        let raceRemote = server.appending(path: "assets/race-asset.js")
        let raceFile = trialPages.assetCache.fileURL(for: raceRemote)
        let raceEpoch = trialPages.assetCache.currentEpoch
        let trialCache = trialPages.assetCache
        let payload = Data(repeating: 0x41, count: 64 * 1024)
        let started = DispatchSemaphore(value: 0)
        let inFlightWrites = (0..<8).map { index in
            Task.detached(priority: .userInitiated) {
                if index == 0 { started.signal() }
                for _ in 0..<8 {
                    await trialCache.write(payload, for: raceRemote, epoch: raceEpoch)
                }
            }
        }
        XCTAssertEqual(started.wait(timeout: .now() + 2), .success)
        let deadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: raceFile.path), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: raceFile.path), "expected detached writer to enter disk I/O before forget()")
        cachePages.forget()
        XCTAssertFalse(FileManager.default.fileExists(atPath: copies.path), "forget() must drain cross-instance in-flight writes and delete copies synchronously")
        for task in inFlightWrites { await task.value }
        XCTAssertFalse(FileManager.default.fileExists(atPath: copies.path), "no pre-forget cross-instance write may land after forget() returns")
        await trialCache.write(Data("late-trial".utf8), for: raceRemote, epoch: raceEpoch)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copies.path), "late write from sibling instance at stale epoch must not recreate copies")
    }

    func testSiblingLocalPagesAssetFetchIsFencedByPrimaryForget() async throws {
        let copies = folder.appending(path: "sibling-asset-copies")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let primaryPages = LocalPages(app: app, server: server, bundled: nil, copies: copies, session: session)
        let trialPages = LocalPages(app: nil, server: server, bundled: nil, copies: copies, session: session)
        XCTAssertTrue(primaryPages.assetCache === trialPages.assetCache)

        // 1. In-flight HTTP 200 fetch on trialPages must be fenced when primaryPages.forget() runs
        //    mid-request (trialPages.cacheEpoch never changes, only shared AssetDiskCache.currentEpoch does).
        let fetchStarted = expectation(description: "sibling asset fetch started")
        let releaseFetch = DispatchSemaphore(value: 0)
        StubURLProtocol.useAction { request in
            let url = request.url!
            return .deferred({
                fetchStarted.fulfill()
                _ = releaseFetch.wait(timeout: .now() + 5)
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/css"])!
                return (response, Data("account-a-secret".utf8), .notAllowed)
            }, afterDeliver: nil)
        }

        let plainRequest = URLRequest(url: URL(string: "instant-record://app/assets/sibling.css")!)
        let trialEpochBefore = trialPages.cacheEpoch
        let trialFetch = Task { await trialPages.answer(plainRequest) }
        await fulfillment(of: [fetchStarted], timeout: 5)

        primaryPages.forget()
        XCTAssertEqual(trialPages.cacheEpoch, trialEpochBefore, "primary forget() does not bump sibling localEpoch")
        releaseFetch.signal()

        let fencedAnswer = await trialFetch.value
        XCTAssertEqual(fencedAnswer.status, 404, "sibling asset fetch must return 404 when primary forget() bumped shared diskEpoch")
        XCTAssertTrue(fencedAnswer.body.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copies.path), "fenced sibling fetch must not recreate copies after primary forget()")

        // 2. Cached fingerprinted read on trialPages suspended behind AssetDiskCache.queue must
        //    also be fenced when primaryPages.forget() runs before the read completes.
        #if DEBUG
        StubURLProtocol.useAction { request in
            XCTFail("fenced cached read must not fall through to network: \(request.url?.absoluteString ?? "")")
            return .fail(URLError(.cancelled))
        }
        let fingerprintedURL = URL(string: "instant-record://app/assets/app-1a2b3c4d.css")!
        let fingerprintedRemote = LocalPages.remote(fingerprintedURL, server: server)
        await trialPages.assetCache.write(Data("cached-account-a".utf8), for: fingerprintedRemote, epoch: trialPages.assetCache.currentEpoch)

        let queueEntered = DispatchSemaphore(value: 0)
        let releaseQueue = DispatchSemaphore(value: 0)
        let diskEpoch = trialPages.assetCache.currentEpoch
        let sharedCache = trialPages.assetCache
        defer {
            sharedCache.setTestHooks(.init())
            releaseQueue.signal()
        }
        let blocker = Task.detached(priority: .userInitiated) {
            await sharedCache.perform(epoch: diskEpoch, fallback: ()) {
                queueEntered.signal()
                _ = releaseQueue.wait(timeout: .now() + 5)
            }
        }
        XCTAssertEqual(queueEntered.wait(timeout: .now() + 2), .success)

        let readEnqueued = expectation(description: "sibling cached read enqueued behind AssetDiskCache.queue")
        sharedCache.setTestHooks(.init(
            onReadEnqueued: { readEnqueued.fulfill() },
            onResetEpochBumped: { releaseQueue.signal() }
        ))

        let fingerprintedRequest = URLRequest(url: fingerprintedURL)
        let cachedReadTask = Task { await trialPages.answer(fingerprintedRequest) }
        await fulfillment(of: [readEnqueued], timeout: 5)

        primaryPages.forget()
        await blocker.value

        let fencedCachedAnswer = await cachedReadTask.value
        XCTAssertEqual(fencedCachedAnswer.status, 404, "sibling fingerprinted cache read must be fenced by primary forget()")
        XCTAssertTrue(fencedCachedAnswer.body.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copies.path))
        #endif
    }

    func testLocalPagesAnswersWhileAppIsAliveAndDegradesGracefullyAfterAppDeallocates() async throws {
        let localEngine = PageEngine()
        weak var weakApp: AppHost?
        weak var weakLender: DatabaseLender?
        let engineThread: EngineThread
        let learnedPages: LocalPages
        let unlearnedPages: LocalPages

        do {
            let localApp = AppHost(
                engine: localEngine,
                root: Route("mailbox"),
                store: { _ in AppHost.Store(database: "d", endpoint: "e") },
                exchange: { _ in "0\n" },
                clock: ManualClock(),
                reachability: ManualReachability()
            )
            localApp.start()
            localApp.settle()
            weakApp = localApp
            weakLender = localApp.lender
            engineThread = localApp.thread

            learnedPages = LocalPages(
                app: localApp,
                server: server,
                bundled: nil,
                copies: folder.appending(path: "weak-app-learned-copies")
            )
            unlearnedPages = LocalPages(
                app: localApp,
                server: server,
                bundled: nil,
                copies: folder.appending(path: "weak-app-unlearned-copies")
            )

            XCTAssertTrue(learnedPages.app === localApp)
            XCTAssertTrue(learnedPages.lender === localApp.lender)

            // Explicitly clearing lender overrides app?.lender while app is alive.
            let explicitNilPages = LocalPages(
                app: localApp,
                server: server,
                bundled: nil,
                copies: folder.appending(path: "weak-app-explicit-nil-copies")
            )
            XCTAssertTrue(explicitNilPages.lender === localApp.lender)
            explicitNilPages.lender = nil
            XCTAssertNil(explicitNilPages.lender, "explicit nil lender must not fall back to app?.lender")

            // While app is alive, routes, pages, and form writes answer normally.
            await learnedPages.learn()
            XCTAssertTrue(learnedPages.has(URL(string: "instant-record://app/orders")!))

            let livePage = await learnedPages.answer(URLRequest(url: URL(string: "instant-record://app/orders")!))
            XCTAssertEqual(livePage.status, 200)
            XCTAssertTrue(String(decoding: livePage.body, as: UTF8.self).contains("two orders"))

            var liveForm = URLRequest(url: URL(string: "instant-record://app/instant_record/sync_notices/writes/amend")!)
            liveForm.httpMethod = "POST"
            liveForm.setValue("instant-record://app", forHTTPHeaderField: "Origin")
            liveForm.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            liveForm.httpBody = Data("record_type=Order&record_id=o-1&return_to=%2Forders&overrides%5Btitle%5D=tea".utf8)
            let formAnswer = await learnedPages.answer(liveForm)
            XCTAssertEqual(formAnswer.status, 200)
            XCTAssertTrue(String(decoding: formAnswer.body, as: UTF8.self).contains("two orders"))
            XCTAssertTrue(localEngine.asked.contains { $0.hasPrefix("notices ") })
        }

        // Keeping LocalPages alive must not retain AppHost or AppHost.lender.
        try await wait("AppHost and DatabaseLender deallocate while LocalPages remains alive") {
            weakApp == nil && weakLender == nil
        }
        engineThread.wait()
        XCTAssertTrue(engineThread.hasFinished)
        XCTAssertNil(learnedPages.app)
        XCTAssertNil(learnedPages.lender)
        XCTAssertNil(unlearnedPages.app)
        XCTAssertNil(unlearnedPages.lender)

        // Route fetching and learning degrade cleanly once app is gone.
        let fetchedRoutes = await learnedPages.fetchRoutes()
        XCTAssertNil(fetchedRoutes)
        let routesBefore = learnedPages.routes
        await learnedPages.learn()
        XCTAssertEqual(learnedPages.routes, routesBefore, "learn() after app deallocation must be a safe no-op")

        // Previously learned routes fail gracefully with 500 rather than crashing.
        let stalePage = await learnedPages.answer(URLRequest(url: URL(string: "instant-record://app/orders")!))
        XCTAssertEqual(stalePage.status, 500)
        XCTAssertEqual(String(decoding: stalePage.body, as: UTF8.self), "The app could not draw this page.")

        var stalePatch = URLRequest(url: URL(string: "instant-record://app/orders")!)
        stalePatch.httpMethod = "POST"
        stalePatch.setValue("instant-record://app", forHTTPHeaderField: "Origin")
        stalePatch.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        stalePatch.httpBody = Data("_method=patch&name=after".utf8)
        let stalePatchAnswer = await learnedPages.answer(stalePatch)
        XCTAssertEqual(stalePatchAnswer.status, 500)

        // Write forms degrade to 404 once app is gone.
        var staleForm = URLRequest(url: URL(string: "instant-record://app/instant_record/sync_notices/writes/amend")!)
        staleForm.httpMethod = "POST"
        staleForm.setValue("instant-record://app", forHTTPHeaderField: "Origin")
        staleForm.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        staleForm.httpBody = Data("record_type=Order&record_id=o-1&return_to=%2Forders&overrides%5Btitle%5D=late".utf8)
        let staleFormAnswer = await learnedPages.answer(staleForm)
        XCTAssertEqual(staleFormAnswer.status, 404)

        // Unlearned LocalPages falls back to remote redirect for GET and 404 for POST.
        let unlearnedGet = await unlearnedPages.answer(URLRequest(url: URL(string: "instant-record://app/orders")!))
        XCTAssertEqual(unlearnedGet.status, 200)
        XCTAssertEqual(unlearnedGet.headers[LocalPages.elsewhere], "http://localhost:1/orders")

        let unlearnedPost = await unlearnedPages.answer(stalePatch)
        XCTAssertEqual(unlearnedPost.status, 404)

        // Database lending and committed(_:) degrade cleanly once app and lender are gone.
        let web = WKWebView()
        learnedPages.committed(web)

        let openDone = expectation(description: "lend open after app deallocates")
        var openRequest = URLRequest(url: URL(string: "instant-record://app/instant_record_database/open")!)
        openRequest.httpMethod = "POST"
        openRequest.setValue("instant-record://app", forHTTPHeaderField: "Origin")
        let openTask = SchemeTaskStub(openRequest) { openDone.fulfill() }
        learnedPages.webView(web, start: openTask)
        await fulfillment(of: [openDone], timeout: 3)
        XCTAssertEqual((openTask.responses.first as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(String(decoding: openTask.body, as: UTF8.self), #"{"shared":false}"#)

        let syncDone = expectation(description: "lend sync after app deallocates")
        var syncRequest = URLRequest(url: URL(string: "instant-record://app/instant_record_database/sync")!)
        syncRequest.httpMethod = "POST"
        syncRequest.setValue("instant-record://app", forHTTPHeaderField: "Origin")
        let syncTask = SchemeTaskStub(syncRequest) { syncDone.fulfill() }
        learnedPages.webView(web, start: syncTask)
        await fulfillment(of: [syncDone], timeout: 3)
        XCTAssertEqual((syncTask.responses.first as? HTTPURLResponse)?.statusCode, 404)
    }

    func testReleaseIndexHTMLUsesConfinedFileReadAndRefusesSymlinksAndNonRegularFiles() async throws {
        let fm = FileManager.default
        let releaseDir = folder.appending(path: "release-confined")
        try fm.createDirectory(at: releaseDir, withIntermediateDirectories: true)
        let outsideFile = folder.appending(path: "outside-shell.html")
        try Data("<!doctype html><h1>outside-only-content</h1>".utf8).write(to: outsideFile)

        let list = Releases.List(number: 1, requires: 1, routes: ["GET /orders"], files: [:], patches: nil, database: nil)
        pages.turn(to: (releaseDir, list))
        let getRequest = URLRequest(url: URL(string: "instant-record://app/orders")!)

        // Escaping symlink for index.html must be refused and fall back via away().
        let indexPath = releaseDir.appending(path: "index.html")
        try fm.createSymbolicLink(atPath: indexPath.path, withDestinationPath: outsideFile.path)
        let symlinkAnswer = await pages.answer(getRequest)
        XCTAssertEqual(symlinkAnswer.headers[LocalPages.elsewhere], "http://localhost:1/orders")
        XCTAssertFalse(String(decoding: symlinkAnswer.body, as: UTF8.self).contains("outside-only-content"))

        // Non-regular files (directory and FIFO) must also be refused without blocking.
        try fm.removeItem(at: indexPath)
        try fm.createDirectory(at: indexPath, withIntermediateDirectories: true)
        let dirAnswer = await pages.answer(getRequest)
        XCTAssertEqual(dirAnswer.headers[LocalPages.elsewhere], "http://localhost:1/orders")

        try fm.removeItem(at: indexPath)
        XCTAssertEqual(mkfifo(indexPath.path, 0o600), 0)
        let fifoAnswer = await pages.answer(getRequest)
        XCTAssertEqual(fifoAnswer.headers[LocalPages.elsewhere], "http://localhost:1/orders")

        // Regular index.html serves 200 with no-store and empty body for HEAD.
        try fm.removeItem(at: indexPath)
        let shellHTML = "<!doctype html><h1>release-ok</h1>"
        try Data(shellHTML.utf8).write(to: indexPath)
        let regularAnswer = await pages.answer(getRequest)
        XCTAssertEqual(regularAnswer.status, 200)
        XCTAssertNil(regularAnswer.headers[LocalPages.elsewhere])
        XCTAssertEqual(regularAnswer.headers["Cache-Control"], "no-store")
        XCTAssertEqual(regularAnswer.headers["Content-Type"], "text/html; charset=utf-8")
        XCTAssertEqual(regularAnswer.headers["Content-Length"], String(shellHTML.utf8.count))
        XCTAssertEqual(String(decoding: regularAnswer.body, as: UTF8.self), shellHTML)

        var headRequest = getRequest
        headRequest.httpMethod = "HEAD"
        let headAnswer = await pages.answer(headRequest)
        XCTAssertEqual(headAnswer.status, 200)
        XCTAssertEqual(headAnswer.headers["Content-Length"], String(shellHTML.utf8.count))
        XCTAssertTrue(headAnswer.body.isEmpty)
    }

    func testHTTPTextRequestSanitizesCRLFAndControlsInRequestLineHostAndCookies() {
        let normal = HTTPText.request(
            method: "POST",
            path: "/orders?page=2",
            headers: ["X-Custom": "alpha", "Content-Type": "text/plain"],
            body: Data("hello".utf8),
            host: "app",
            cookies: ["theme": "warm", "pref": "a=b"]
        )
        XCTAssertEqual(
            normal,
            "POST /orders?page=2 HTTP/1.1\r\nHost: app\r\nCookie: pref=a=b; theme=warm\r\nX-Custom: alpha\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nhello"
        )

        let injected = HTTPText.request(
            method: "GET\r\nX-Verb: 1",
            path: "/orders\r\nX-Path: 2\0",
            headers: [
                "X-Good": "ok\0value",
                "Host\0": "evil.test",
                "Cookie\0": "spoof=1",
                "Content-Length\u{007F}": "999",
                "Cookie: admin=1": "smuggled",
                "\0": "empty-name",
                "X-Bad\r\nInjected": "drop-me",
            ],
            body: Data(),
            host: "app\r\nX-Host: 3",
            cookies: ["flag\r\nX-Key: 4": "val\r\nX-Val: 5\0"]
        )
        let lines = injected.components(separatedBy: "\r\n")
        XCTAssertFalse(injected.contains("\0"))
        XCTAssertFalse(injected.contains("\nX-Verb"))
        XCTAssertFalse(injected.contains("\nX-Path"))
        XCTAssertFalse(injected.contains("\nX-Host"))
        XCTAssertFalse(injected.contains("\nX-Key"))
        XCTAssertFalse(injected.contains("\nX-Val"))
        XCTAssertFalse(injected.contains("evil.test"))
        XCTAssertFalse(injected.contains("spoof=1"))
        XCTAssertFalse(injected.contains("999"))
        XCTAssertFalse(injected.contains("smuggled"))
        XCTAssertFalse(injected.contains("empty-name"))
        XCTAssertFalse(injected.contains("drop-me"))
        XCTAssertEqual(lines.count, 6, "expected request line, Host, Cookie, X-Good, and terminating CRLF: \(lines)")

        let withBadContentType = HTTPText.request(
            method: "POST",
            path: "/orders",
            headers: [
                "Content-Type\0": "text/evil",
                "Content-Type": "text/plain\r\nX-Split: 1\0",
            ],
            body: Data("abc".utf8),
            host: "app",
            cookies: [:]
        )
        XCTAssertFalse(withBadContentType.contains("text/evil"))
        XCTAssertFalse(withBadContentType.contains("\r\nX-Split:"))
        XCTAssertFalse(withBadContentType.contains("\0"))
        XCTAssertTrue(withBadContentType.contains("Content-Type: text/plain  X-Split: 1\r\nContent-Length: 3\r\n"))

        let controlOnlyCookieKey = HTTPText.request(
            method: "GET",
            path: "/",
            headers: [:],
            body: Data(),
            host: "app",
            cookies: ["\r\n\0": "dropped"]
        )
        XCTAssertFalse(controlOnlyCookieKey.contains("Cookie:"))
    }

    func testKeepRejectsMalformedCookiesAndExpiresPastDates() {
        let now = Date(timeIntervalSince1970: 1_700_000_000) // Tue, 14 Nov 2023 22:13:20 GMT
        let endOf2019 = Date(timeIntervalSince1970: 1_577_750_400) // Tue, 31 Dec 2019 00:00:00 GMT
        let year2070 = Date(timeIntervalSince1970: 3_155_760_000) // Wed, 01 Jan 2070 00:00:00 GMT

        pages.keep([
            "pref=dark",
            "theme=warm",
            "visit=1",
            "flag=on",
            "edge=now",
            "leap=ok",
            "past20=stay",
            "pivot69=stay",
            "pivot70=stay",
        ], now: now)
        XCTAssertEqual(pages.cookies["pref"], "dark")
        XCTAssertEqual(pages.cookies["theme"], "warm")
        XCTAssertEqual(pages.cookies["visit"], "1")
        XCTAssertEqual(pages.cookies["flag"], "on")
        XCTAssertEqual(pages.cookies["edge"], "now")
        XCTAssertEqual(pages.cookies["leap"], "ok")

        // Past and exact-now Expires across IMF-fixdate, hyphenated RFC 1123, RFC 850 (including <70 and 70 pivot), UTC zone, leap day, and asctime formats remove cookies.
        pages.keep([
            "pref=x; Expires=Thu, 01 Jan 1970 00:00:00 GMT",
            "flag=x; Expires=Thu, 01-Jan-1970 00:00:00 GMT",
            "theme=x; Expires=Sunday, 06-Nov-94 08:49:37 GMT",
            "visit=x; Expires=Thu Jan  1 00:00:00 1970",
            "edge=x; Expires=Tue, 14 Nov 2023 22:13:20 GMT",
            "leap=x; Expires=Sat, 29 Feb 2020 00:00:00 UTC",
            "pivot70=x; Expires=Thursday, 01-Jan-70 00:00:00 GMT",
        ], now: now)
        XCTAssertNil(pages.cookies["pref"])
        XCTAssertNil(pages.cookies["flag"])
        XCTAssertNil(pages.cookies["theme"])
        XCTAssertNil(pages.cookies["visit"])
        XCTAssertNil(pages.cookies["edge"])
        XCTAssertNil(pages.cookies["leap"])
        XCTAssertNil(pages.cookies["pivot70"])

        // RFC 850 two-digit year <70: "20" -> 2020 is kept in 2019 and expired in 2023; "69" -> 2069 is kept in 2023 and expired in 2070.
        pages.keep(["past20=kept19; Expires=Wednesday, 01-Jan-20 00:00:00 GMT"], now: endOf2019)
        XCTAssertEqual(pages.cookies["past20"], "kept19")
        pages.keep(["past20=gone23; Expires=Wednesday, 01-Jan-20 00:00:00 GMT"], now: now)
        XCTAssertNil(pages.cookies["past20"])

        pages.keep(["pivot69=kept23; Expires=Tuesday, 01-Jan-69 00:00:00 GMT"], now: now)
        XCTAssertEqual(pages.cookies["pivot69"], "kept23")
        pages.keep(["pivot69=gone70; Expires=Tuesday, 01-Jan-69 00:00:00 GMT"], now: year2070)
        XCTAssertNil(pages.cookies["pivot69"])

        // Future Expires across all three formats and invalid past-looking dates keep cookies (invalid dates are ignored).
        pages.keep([
            "future1=imf; Expires=Fri, 31 Dec 2099 23:59:59 GMT",
            "future2=rfc850; Expires=Monday, 01-Jan-35 00:00:00 GMT",
            "future3=asctime; Expires=Fri Dec 31 23:59:59 2099",
            "unparsed=kept; Expires=not-a-date",
            "bad_feb=kept; Expires=Wed, 29 Feb 2023 00:00:00 GMT",
            "bad_apr=kept; Expires=Sun, 31 Apr 2023 00:00:00 GMT",
            "bad_year=kept; Expires=Sat, 01 Jan 1600 00:00:00 GMT",
            "bad_hour=kept; Expires=Thu, 01 Jan 1970 24:00:00 GMT",
            "bad_zone=kept; Expires=Thu, 01 Jan 1970 00:00:00 PST",
            "bad_day=kept; Expires=Foo, 01 Jan 1970 00:00:00 GMT",
        ], now: now)
        XCTAssertEqual(pages.cookies["future1"], "imf")
        XCTAssertEqual(pages.cookies["future2"], "rfc850")
        XCTAssertEqual(pages.cookies["future3"], "asctime")
        XCTAssertEqual(pages.cookies["unparsed"], "kept")
        XCTAssertEqual(pages.cookies["bad_feb"], "kept")
        XCTAssertEqual(pages.cookies["bad_apr"], "kept")
        XCTAssertEqual(pages.cookies["bad_year"], "kept")
        XCTAssertEqual(pages.cookies["bad_hour"], "kept")
        XCTAssertEqual(pages.cookies["bad_zone"], "kept")
        XCTAssertEqual(pages.cookies["bad_day"], "kept")

        // RFC 6265 precedence & Max-Age edge cases (overflow, signs, zeros, empty/malformed fallback).
        pages.keep([
            "future1=gone; Max-Age=0; Expires=Fri, 31 Dec 2099 23:59:59 GMT",
            "override=kept; Max-Age=60; Expires=Thu, 01 Jan 1970 00:00:00 GMT",
            "future2=gone; Max-Age=abc; Expires=Thu, 01 Jan 1970 00:00:00 GMT",
            "huge_pos=kept; Max-Age=99999999999999999999999999; Expires=Thu, 01 Jan 1970 00:00:00 GMT",
            "future3=gone; Max-Age=-99999999999999999999999999; Expires=Fri, 31 Dec 2099 23:59:59 GMT",
            "bad_feb=gone; Max-Age=+60; Expires=Thu, 01 Jan 1970 00:00:00 GMT",
            "bad_apr=gone; Max-Age=; Expires=Thu, 01 Jan 1970 00:00:00 GMT",
            "bad_year=gone; Max-Age=-; Expires=Thu, 01 Jan 1970 00:00:00 GMT",
            "bad_hour=gone; Max-Age=00; Expires=Fri, 31 Dec 2099 23:59:59 GMT",
            "bad_zone=gone; Max-Age=-0; Expires=Fri, 31 Dec 2099 23:59:59 GMT",
        ], now: now)
        XCTAssertNil(pages.cookies["future1"])
        XCTAssertEqual(pages.cookies["override"], "kept")
        XCTAssertNil(pages.cookies["future2"])
        XCTAssertEqual(pages.cookies["huge_pos"], "kept")
        XCTAssertNil(pages.cookies["future3"])
        XCTAssertNil(pages.cookies["bad_feb"])
        XCTAssertNil(pages.cookies["bad_apr"])
        XCTAssertNil(pages.cookies["bad_year"])
        XCTAssertNil(pages.cookies["bad_hour"])
        XCTAssertNil(pages.cookies["bad_zone"])

        // Malformed names/values with CR, LF, NUL, controls, tabs, or whitespace in name are rejected.
        pages.forget()
        pages.keep(["marker=ok"], now: now)
        pages.keep([
            "bad\rname=1",
            "bad\nname=1",
            "bad\0name=1",
            "bad\u{0001}name=1",
            "bad\u{007F}name=1",
            "bad name=1",
            "bad\tname=1",
            "marker=bad\r\nX-Injected: 1",
            "marker=bad\nline",
            "marker=bad\0nul",
            "marker=bad\u{007F}del",
            "marker=bad\ttab",
        ], now: now)
        XCTAssertEqual(pages.cookies, ["marker": "ok"])
    }

    func testURLRequestReadBodyHandlesNormalExactOverLimitAndErroringStreams() {
        let baseURL = URL(string: "instant-record://app/orders")!

        let empty = URLRequest(url: baseURL)
        XCTAssertEqual(empty.readBody(maxBytes: 16), .success(Data()))

        var direct = URLRequest(url: baseURL)
        direct.httpBody = Data("direct-payload".utf8)
        XCTAssertEqual(direct.readBody(maxBytes: 64), .success(Data("direct-payload".utf8)))
        XCTAssertEqual(direct.readBody(maxBytes: 4), .failure(.tooLarge))

        var normal = URLRequest(url: baseURL)
        let normalBytes = Data("hello=world&count=2".utf8)
        normal.httpBodyStream = InputStream(data: normalBytes)
        XCTAssertEqual(normal.readBody(maxBytes: 64), .success(normalBytes))

        var chunked = URLRequest(url: baseURL)
        let chunkedBytes = Data("abcdefghij".utf8)
        chunked.httpBodyStream = ChunkedMemoryInputStream(data: chunkedBytes, chunkSize: 3)
        XCTAssertEqual(chunked.readBody(maxBytes: 16), .success(chunkedBytes))

        var exactSingle = URLRequest(url: baseURL)
        exactSingle.httpBodyStream = InputStream(data: chunkedBytes)
        XCTAssertEqual(exactSingle.readBody(maxBytes: chunkedBytes.count), .success(chunkedBytes))

        var exactMulti = URLRequest(url: baseURL)
        exactMulti.httpBodyStream = ChunkedMemoryInputStream(data: chunkedBytes, chunkSize: 4)
        XCTAssertEqual(exactMulti.readBody(maxBytes: chunkedBytes.count), .success(chunkedBytes))

        var exactZero = URLRequest(url: baseURL)
        exactZero.httpBodyStream = InputStream(data: Data())
        XCTAssertEqual(exactZero.readBody(maxBytes: 0), .success(Data()))

        var overSingle = URLRequest(url: baseURL)
        overSingle.httpBodyStream = InputStream(data: Data("0123456789!".utf8))
        XCTAssertEqual(overSingle.readBody(maxBytes: 10), .failure(.tooLarge))

        var overMulti = URLRequest(url: baseURL)
        let overMultiStream = ChunkedMemoryInputStream(data: Data(repeating: 0x61, count: 64), chunkSize: 4)
        overMulti.httpBodyStream = overMultiStream
        XCTAssertEqual(overMulti.readBody(maxBytes: 10), .failure(.tooLarge))
        XCTAssertEqual(overMultiStream.offset, 11, "readBody must abort immediately at maxBytes + 1 without draining the stream")
        XCTAssertEqual(overMultiStream.streamStatus, .closed, "readBody must close the stream on early overflow abort")

        var overZero = URLRequest(url: baseURL)
        overZero.httpBodyStream = InputStream(data: Data("x".utf8))
        XCTAssertEqual(overZero.readBody(maxBytes: 0), .failure(.tooLarge))

        var negativeLimit = URLRequest(url: baseURL)
        negativeLimit.httpBodyStream = InputStream(data: Data())
        XCTAssertEqual(negativeLimit.readBody(maxBytes: -1), .failure(.tooLarge))

        var immediateError = URLRequest(url: baseURL)
        immediateError.httpBodyStream = ErroringInputStream(prefix: Data())
        XCTAssertEqual(immediateError.readBody(maxBytes: 64), .failure(.streamError))

        var midStreamError = URLRequest(url: baseURL)
        midStreamError.httpBodyStream = ErroringInputStream(prefix: Data("partial".utf8))
        XCTAssertEqual(midStreamError.readBody(maxBytes: 64), .failure(.streamError))
    }

    func testLocalPagesAnswerAndProxyFailFastOnOversizedAndErroringBodyStreams() async throws {
        // LocalPages.answer must enforce HTTPText.maxStreamBodyBytes (413) and fail fast on stream errors (400) without invoking the engine.
        let askedBefore = engine.asked.count
        var oversizedAnswerReq = URLRequest(url: URL(string: "instant-record://app/orders")!)
        oversizedAnswerReq.httpMethod = "POST"
        oversizedAnswerReq.setValue("instant-record://app", forHTTPHeaderField: "Origin")
        oversizedAnswerReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let oversizedAnswerStream = RepeatingInputStream(totalBytes: HTTPText.maxStreamBodyBytes + 65_536)
        oversizedAnswerReq.httpBodyStream = oversizedAnswerStream
        let tooLargeAnswer = await pages.answer(oversizedAnswerReq)
        XCTAssertEqual(tooLargeAnswer.status, 413)
        XCTAssertEqual(oversizedAnswerStream.bytesRead, HTTPText.maxStreamBodyBytes + 1)
        XCTAssertEqual(oversizedAnswerStream.streamStatus, .closed)
        XCTAssertEqual(engine.asked.count, askedBefore, "oversized body stream must fail fast before hitting the local engine")

        var errorAnswerReq = URLRequest(url: URL(string: "instant-record://app/orders")!)
        errorAnswerReq.httpMethod = "POST"
        errorAnswerReq.setValue("instant-record://app", forHTTPHeaderField: "Origin")
        errorAnswerReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        errorAnswerReq.httpBodyStream = ErroringInputStream(prefix: Data("_method=patch".utf8))
        let errorAnswer = await pages.answer(errorAnswerReq)
        XCTAssertEqual(errorAnswer.status, 400)
        XCTAssertEqual(engine.asked.count, askedBefore, "erroring body stream must fail fast before hitting the local engine")

        // LocalPages.proxy routed through webView(_:start:) must fail immediately without starting a ServerStream.
        let releaseFolder = folder.appending(path: "proxy-body-release")
        try FileManager.default.createDirectory(at: releaseFolder, withIntermediateDirectories: true)
        let proxyPages = LocalPages(app: nil, server: server, bundled: nil, copies: folder.appending(path: "proxy-body-copies"))
        proxyPages.turn(to: (folder: releaseFolder, list: Releases.List(number: 1, requires: 1, routes: [], files: [:])), shares: false)
        let web = WKWebView()

        var oversizedProxyReq = URLRequest(url: URL(string: "instant-record://app/instant_record/mutations")!)
        oversizedProxyReq.httpMethod = "POST"
        oversizedProxyReq.setValue("instant-record://app", forHTTPHeaderField: "Origin")
        let oversizedProxyStream = RepeatingInputStream(totalBytes: HTTPText.maxStreamBodyBytes + 65_536)
        oversizedProxyReq.httpBodyStream = oversizedProxyStream
        let tooLargeTask = SchemeTaskStub(oversizedProxyReq)
        proxyPages.webView(web, start: tooLargeTask)
        XCTAssertTrue(proxyPages.running.isEmpty)
        XCTAssertTrue(proxyPages.proxies.isEmpty)
        XCTAssertEqual(oversizedProxyStream.bytesRead, HTTPText.maxStreamBodyBytes + 1)
        XCTAssertEqual(oversizedProxyStream.streamStatus, .closed)
        XCTAssertEqual((tooLargeTask.errors.first as? URLError)?.code, .dataLengthExceedsMaximum)

        var errorProxyReq = URLRequest(url: URL(string: "instant-record://app/instant_record/mutations")!)
        errorProxyReq.httpMethod = "POST"
        errorProxyReq.setValue("instant-record://app", forHTTPHeaderField: "Origin")
        errorProxyReq.httpBodyStream = ErroringInputStream(prefix: Data("part".utf8))
        let errorTask = SchemeTaskStub(errorProxyReq)
        proxyPages.webView(web, start: errorTask)
        XCTAssertTrue(proxyPages.running.isEmpty)
        XCTAssertTrue(proxyPages.proxies.isEmpty)
        XCTAssertEqual((errorTask.errors.first as? URLError)?.code, .cannotDecodeRawData)
    }

    func testLocalPagesLendFailsFastAndReleasesCommitLeaseOnBodyStreamErrors() async throws {
        let dbFile = folder.appending(path: "lend-body-errors.sqlite3")
        try Data("db".utf8).write(to: dbFile)
        let thread = EngineThread()
        let enginePages = CountingEnginePages()
        let lender = DatabaseLender(run: thread.run, path: { dbFile.path }, open: { _ in enginePages }, idle: 5, most: 10)
        defer {
            lender.close()
            thread.stop()
            thread.wait()
        }

        let releaseFolder = folder.appending(path: "lend-body-errors-release")
        try FileManager.default.createDirectory(at: releaseFolder, withIntermediateDirectories: true)
        let borrowPages = LocalPages(app: nil, server: server, bundled: nil, copies: folder.appending(path: "lend-body-errors-copies"))
        borrowPages.lender = lender
        borrowPages.turn(to: (folder: releaseFolder, list: Releases.List(number: 1, requires: 1, routes: [], files: [:])), shares: true)
        let web = WKWebView()

        func makeBridgeRequest(_ path: String, stream: InputStream? = nil) -> URLRequest {
            var request = URLRequest(url: URL(string: "instant-record://app/instant_record_database/\(path)")!)
            request.httpMethod = "POST"
            request.setValue("instant-record://app", forHTTPHeaderField: "Origin")
            request.httpBodyStream = stream
            return request
        }

        // 1. Non-commit routes fail fast with 413/400, leave running empty, and never touch CountingEnginePages.
        let openOversizedDone = expectation(description: "oversized open rejected")
        let openOversizedStream = RepeatingInputStream(totalBytes: HTTPText.maxStreamBodyBytes + 65_536)
        let openOversizedTask = MutableRequestSchemeTaskStub(makeBridgeRequest("open", stream: openOversizedStream)) { openOversizedDone.fulfill() }
        borrowPages.webView(web, start: openOversizedTask)
        await fulfillment(of: [openOversizedDone], timeout: 5)
        XCTAssertEqual((openOversizedTask.responses.first as? HTTPURLResponse)?.statusCode, 413)
        XCTAssertEqual(openOversizedStream.bytesRead, HTTPText.maxStreamBodyBytes + 1)
        XCTAssertEqual(openOversizedStream.streamStatus, .closed)
        XCTAssertTrue(borrowPages.running.isEmpty)
        XCTAssertEqual(enginePages.beginCount, 0)

        let openErrorDone = expectation(description: "erroring open rejected")
        let openErrorTask = MutableRequestSchemeTaskStub(makeBridgeRequest("open", stream: ErroringInputStream(prefix: Data("bad".utf8)))) { openErrorDone.fulfill() }
        borrowPages.webView(web, start: openErrorTask)
        await fulfillment(of: [openErrorDone], timeout: 5)
        XCTAssertEqual((openErrorTask.responses.first as? HTTPURLResponse)?.statusCode, 400)
        XCTAssertTrue(borrowPages.running.isEmpty)
        XCTAssertEqual(enginePages.beginCount, 0)

        // Open normally to learn database ID.
        let openedDone = expectation(description: "open database")
        let openTask = MutableRequestSchemeTaskStub(makeBridgeRequest("open")) { openedDone.fulfill() }
        borrowPages.webView(web, start: openTask)
        await fulfillment(of: [openedDone], timeout: 5)
        let databaseID = try XCTUnwrap(((try? JSONSerialization.jsonObject(with: openTask.body)) as? [String: Any])?["database"] as? String)

        let leaseOversizedDone = expectation(description: "oversized lease rejected")
        let leaseOversizedTask = MutableRequestSchemeTaskStub(
            makeBridgeRequest("lease?database=\(databaseID)", stream: RepeatingInputStream(totalBytes: HTTPText.maxStreamBodyBytes + 1))
        ) { leaseOversizedDone.fulfill() }
        borrowPages.webView(web, start: leaseOversizedTask)
        await fulfillment(of: [leaseOversizedDone], timeout: 5)
        XCTAssertEqual((leaseOversizedTask.responses.first as? HTTPURLResponse)?.statusCode, 413)
        XCTAssertTrue(borrowPages.running.isEmpty)
        XCTAssertEqual(enginePages.beginCount, 0)

        // 2. Oversized /commit stream rolls back and releases the active lease immediately and returns 413.
        let lease1Done = expectation(description: "acquire first lease")
        let lease1Task = MutableRequestSchemeTaskStub(makeBridgeRequest("lease?database=\(databaseID)")) { lease1Done.fulfill() }
        borrowPages.webView(web, start: lease1Task)
        await fulfillment(of: [lease1Done], timeout: 5)
        let lease1Token = try XCTUnwrap(((try? JSONSerialization.jsonObject(with: lease1Task.body)) as? [String: Any])?["token"] as? String)
        XCTAssertEqual(enginePages.beginCount, 1)
        XCTAssertEqual(enginePages.rollbackCount, 0)

        // Missing or duplicate token query params on a failing commit must return 409 (.refused) without releasing lease1.
        let dupTokenDone = expectation(description: "duplicate commit token rejected")
        let dupTokenTask = MutableRequestSchemeTaskStub(
            makeBridgeRequest("commit?token=\(lease1Token)&token=\(lease1Token)", stream: ErroringInputStream(prefix: Data()))
        ) { dupTokenDone.fulfill() }
        borrowPages.webView(web, start: dupTokenTask)
        await fulfillment(of: [dupTokenDone], timeout: 5)
        XCTAssertEqual((dupTokenTask.responses.first as? HTTPURLResponse)?.statusCode, 409)
        XCTAssertEqual(enginePages.rollbackCount, 0, "duplicate token must not release active lease")

        let commit1RolledBack = expectation(description: "oversized commit releases lease immediately")
        enginePages.onRollback { commit1RolledBack.fulfill() }
        let commit1Done = expectation(description: "oversized commit responds 413")
        let commit1Task = MutableRequestSchemeTaskStub(
            makeBridgeRequest("commit?token=\(lease1Token)", stream: RepeatingInputStream(totalBytes: HTTPText.maxStreamBodyBytes + 1))
        ) { commit1Done.fulfill() }
        borrowPages.webView(web, start: commit1Task)
        await fulfillment(of: [commit1RolledBack, commit1Done], timeout: 1.5)
        XCTAssertEqual((commit1Task.responses.first as? HTTPURLResponse)?.statusCode, 413)
        XCTAssertEqual(enginePages.rollbackCount, 1)
        XCTAssertTrue(borrowPages.running.isEmpty)

        // 3. Erroring /commit stream rolls back and releases the active lease immediately and returns 400.
        let lease2Done = expectation(description: "acquire second lease")
        let lease2Task = MutableRequestSchemeTaskStub(makeBridgeRequest("lease?database=\(databaseID)")) { lease2Done.fulfill() }
        borrowPages.webView(web, start: lease2Task)
        await fulfillment(of: [lease2Done], timeout: 5)
        let lease2Token = try XCTUnwrap(((try? JSONSerialization.jsonObject(with: lease2Task.body)) as? [String: Any])?["token"] as? String)
        XCTAssertEqual(enginePages.beginCount, 2)

        let commit2RolledBack = expectation(description: "erroring commit releases lease immediately")
        enginePages.onRollback { commit2RolledBack.fulfill() }
        let commit2Done = expectation(description: "erroring commit responds 400")
        let commit2Task = MutableRequestSchemeTaskStub(
            makeBridgeRequest("commit?token=\(lease2Token)", stream: ErroringInputStream(prefix: Data("broken".utf8)))
        ) { commit2Done.fulfill() }
        borrowPages.webView(web, start: commit2Task)
        await fulfillment(of: [commit2RolledBack, commit2Done], timeout: 1.5)
        XCTAssertEqual((commit2Task.responses.first as? HTTPURLResponse)?.statusCode, 400)
        XCTAssertEqual(enginePages.rollbackCount, 2)
        XCTAssertTrue(borrowPages.running.isEmpty)
    }

    func testRemoteStripsUserinfoAndKeepsEmptyPathValid() {
        let withUserinfo = URL(string: "instant-record://attacker:pw@app/orders?x=1")!
        XCTAssertEqual(LocalPages.remote(withUserinfo, server: server).absoluteString, "http://localhost:1/orders?x=1")

        let httpsUserinfo = URL(string: "https://attacker:pw@app/orders")!
        XCTAssertEqual(LocalPages.remote(httpsUserinfo, server: server).absoluteString, "http://localhost:1/orders")

        let rawPercentUserinfo = URL(string: "instant-record://%FF:%FE@app/orders")!
        XCTAssertEqual(LocalPages.remote(rawPercentUserinfo, server: server).absoluteString, "http://localhost:1/orders")

        let emptyPathWithUserinfo = URL(string: "instant-record://user@app")!
        XCTAssertEqual(LocalPages.remote(emptyPathWithUserinfo, server: server).absoluteString, "http://localhost:1/")

        let emptyPathWithQuery = URL(string: "instant-record://app?q=1")!
        XCTAssertEqual(LocalPages.remote(emptyPathWithQuery, server: server).absoluteString, "http://localhost:1/?q=1")

        let ipv6Server = URL(string: "http://[::1]:3000")!
        XCTAssertEqual(LocalPages.remote(withUserinfo, server: ipv6Server).absoluteString, "http://[::1]:3000/orders?x=1")

        let localWithRawPercentUserinfo = URL(string: "https://%FF:%FE@example.test/orders")!
        XCTAssertEqual(LocalPages.local(localWithRawPercentUserinfo).absoluteString, "instant-record://app/orders")
    }

    func testAnswerAndWebViewStartRejectNonAppSchemePortAndUserinfo() async throws {
        let rejectedURLs = [
            "https://app/orders",
            "http://app/orders",
            "instant-record://other/orders",
            "instant-record://app:8080/orders",
            "instant-record://app:/orders",
            "instant-record://app:999999999999999999999/orders",
            "instant-record://user:pass@app/orders",
            "instant-record://@app/orders",
            "instant-record://%FF@app/orders",
            "instant-record://:%FE@app/orders",
            "instant-record://%61pp/orders",
        ]

        let before = engine.asked.count
        for raw in rejectedURLs {
            let url = try XCTUnwrap(URL(string: raw), "expected URL for \(raw)")
            let answer = await pages.answer(URLRequest(url: url))
            XCTAssertEqual(answer.status, 400, "expected 400 for \(raw)")
        }
        XCTAssertEqual(engine.asked.count, before, "rejected URLs must never reach the local app engine")

        // Verify webView(_:start:) does not dispatch non-app URLs to proxy or lend.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let proxyHits = OSAllocatedUnfairLock(initialState: 0)
        StubURLProtocol.use { request in
            proxyHits.withLock { $0 += 1 }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("proxied".utf8))
        }

        let releaseFolder = folder.appending(path: "url-guard-release")
        try FileManager.default.createDirectory(at: releaseFolder, withIntermediateDirectories: true)
        try Data("<h1>release</h1>".utf8).write(to: releaseFolder.appending(path: "index.html"))
        let guardedPages = LocalPages(app: nil, server: server, bundled: nil, copies: folder.appending(path: "url-guard-copies"), session: session)
        guardedPages.turn(to: (folder: releaseFolder, list: Releases.List(number: 1, requires: 1, routes: ["GET /orders"], files: [:])), shares: true)
        let web = WKWebView()

        let blockedStartURLs = [
            "https://app/instant_record/records",
            "instant-record://user:pass@app/instant_record/records",
            "instant-record://app:8080/instant_record/records",
            "instant-record://app:/instant_record/records",
            "instant-record://%FF@app/instant_record/records",
            "instant-record://user:pass@app/instant_record_database/open",
            "instant-record://app:8080/instant_record_database/open",
        ]
        for raw in blockedStartURLs {
            let url = try XCTUnwrap(URL(string: raw))
            var req = URLRequest(url: url)
            req.httpMethod = raw.contains("instant_record_database") ? "POST" : "GET"
            req.setValue("instant-record://app", forHTTPHeaderField: "Origin")
            let done = expectation(description: "blocked start \(raw)")
            let task = SchemeTaskStub(req) { done.fulfill() }
            guardedPages.webView(web, start: task)
            await fulfillment(of: [done], timeout: 5)
            XCTAssertEqual((task.responses.first as? HTTPURLResponse)?.statusCode, 400, "expected 400 for \(raw)")
            XCTAssertTrue(guardedPages.proxies.isEmpty)
        }
        XCTAssertEqual(proxyHits.withLock { $0 }, 0, "blocked URLs must never hit the remote proxy")
    }

    func testWebViewStartNormalizesMountForProxyRouting() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let seenPaths = OSAllocatedUnfairLock(initialState: [String]())
        StubURLProtocol.use { request in
            seenPaths.withLock { $0.append(request.url?.path ?? "") }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!, Data("proxied".utf8))
        }

        let releaseFolder = folder.appending(path: "mount-release")
        try FileManager.default.createDirectory(at: releaseFolder, withIntermediateDirectories: true)
        try Data("<h1>release shell</h1>".utf8).write(to: releaseFolder.appending(path: "index.html"))
        let release = (folder: releaseFolder, list: Releases.List(number: 1, requires: 1, routes: ["GET /", "GET /orders"], files: [:]))
        let web = WKWebView()

        for rawMount in ["/instant_record/", "instant_record", "///instant_record///"] {
            seenPaths.withLock { $0.removeAll() }
            let mountPages = LocalPages(app: nil, server: server, mount: rawMount, bundled: nil, copies: folder.appending(path: "mount-copies"), session: session)
            mountPages.turn(to: release)

            for path in ["/instant_record", "/instant_record/records"] {
                let done = expectation(description: "proxy \(rawMount) \(path)")
                let task = SchemeTaskStub(URLRequest(url: URL(string: "instant-record://app" + path)!)) { done.fulfill() }
                mountPages.webView(web, start: task)
                await fulfillment(of: [done], timeout: 5)
                XCTAssertEqual((task.responses.first as? HTTPURLResponse)?.statusCode, 200, "\(rawMount) \(path)")
                XCTAssertEqual(String(decoding: task.body, as: UTF8.self), "proxied", "\(rawMount) \(path)")
            }
            XCTAssertEqual(seenPaths.withLock { $0 }, ["/instant_record", "/instant_record/records"], "expected proxy hits for mount \(rawMount)")

            // Sibling prefix and local release page must not be proxied.
            let siblingDone = expectation(description: "sibling \(rawMount)")
            let siblingTask = SchemeTaskStub(URLRequest(url: URL(string: "instant-record://app/instant_record_other/records")!)) { siblingDone.fulfill() }
            mountPages.webView(web, start: siblingTask)
            await fulfillment(of: [siblingDone], timeout: 5)
            XCTAssertEqual((siblingTask.responses.first as? HTTPURLResponse)?.value(forHTTPHeaderField: LocalPages.elsewhere), "http://localhost:1/instant_record_other/records")

            let pageDone = expectation(description: "page \(rawMount)")
            let pageTask = SchemeTaskStub(URLRequest(url: URL(string: "instant-record://app/orders")!)) { pageDone.fulfill() }
            mountPages.webView(web, start: pageTask)
            await fulfillment(of: [pageDone], timeout: 5)
            XCTAssertEqual(String(decoding: pageTask.body, as: UTF8.self), "<h1>release shell</h1>")
            XCTAssertEqual(seenPaths.withLock { $0 }.count, 2, "non-mount paths must not hit proxy for mount \(rawMount)")
        }

        // Root/empty mount must not hijack local release pages into proxying every path.
        for rootMount in ["/", "", "///"] {
            seenPaths.withLock { $0.removeAll() }
            let rootPages = LocalPages(app: nil, server: server, mount: rootMount, bundled: nil, copies: folder.appending(path: "root-mount-copies"), session: session)
            rootPages.turn(to: release)

            for path in ["/", "/orders"] {
                let done = expectation(description: "local release \(rootMount) \(path)")
                let task = SchemeTaskStub(URLRequest(url: URL(string: "instant-record://app" + path)!)) { done.fulfill() }
                rootPages.webView(web, start: task)
                await fulfillment(of: [done], timeout: 5)
                XCTAssertEqual((task.responses.first as? HTTPURLResponse)?.statusCode, 200)
                XCTAssertEqual(String(decoding: task.body, as: UTF8.self), "<h1>release shell</h1>", "mount \(rootMount) must not proxy \(path)")
            }
            XCTAssertTrue(seenPaths.withLock { $0 }.isEmpty, "mount \(rootMount) must not send release pages to proxy")
        }
    }

    func testProxyPathRejectsDotSegmentsAndEncodedTraversal() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let seenPaths = OSAllocatedUnfairLock(initialState: [String]())
        StubURLProtocol.use { request in
            seenPaths.withLock { $0.append(request.url?.path ?? "") }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!, Data("proxied".utf8))
        }

        let releaseFolder = folder.appending(path: "proxy-traversal-release")
        try FileManager.default.createDirectory(at: releaseFolder, withIntermediateDirectories: true)
        try Data("<h1>release shell</h1>".utf8).write(to: releaseFolder.appending(path: "index.html"))
        let release = (folder: releaseFolder, list: Releases.List(number: 1, requires: 1, routes: ["GET /orders"], files: [:]))
        let proxyPages = LocalPages(app: nil, server: server, mount: "/instant_record", bundled: nil, copies: folder.appending(path: "proxy-traversal-copies"), session: session)
        proxyPages.turn(to: release)
        let web = WKWebView()

        let blockedPaths = [
            "/instant_record/../admin/users",
            "/instant_record/..%2fadmin/users",
            "/instant_record/..%2Fadmin/users",
            "/instant_record/%2e%2e/admin/users",
            "/instant_record/.%2e/admin/users",
            "/instant_record/%2e./admin/users",
            "/instant_record/./sync",
            "/instant_record/%2e/sync",
            "/instant_record%2frecords",
            "/instant_record/%5cadmin",
            "/instant_record/%5Cadmin",
            "/instant_record//sync",
            "/instant_record/",
            "/instant_record/sync/",
            "/instant_record/%00sync",
            "/instant_record/%0async",
            "/instant_record/%7fsync",
            "/instant_record/%3Fadmin=1",
            "/instant_record/%3fadmin=1",
            "/instant_record/%23frag",
            "/instant_record/%C2%80sync",
            "/instant_record/%C2%85sync",
            "/instant_record/%C2%9Fsync",
            "/instant_record/%FFsync",
            "/instant_record/%80sync",
            "/instant_record/%C0%AFadmin",
            "/instant_record/%2e%2e/admin/users.js",
            "/instant_record/%3Fadmin=1.js",
            "/instant_record/files/Photo/evil.svg/",
        ]

        for rawPath in [
            "",
            "instant_record/sync",
            "/instant_record/",
            "/instant_record/sync/",
            "/instant_record/\\admin",
            "/instant_record/sync?x=1",
            "/instant_record/sync#frag",
            "/instant_record/%2",
            "/instant_record/%ZZ",
            "/instant_record/\u{0080}sync",
            "/instant_record/\u{0085}sync",
            "/instant_record/\u{009F}sync",
            "/instant_record/sync now",
            "/instant_record/\u{00A0}sync",
            "/instant_record/\tsync",
        ] {
            XCTAssertFalse(LocalPages.isValidProxyPath(rawPath, mount: "/instant_record"), "isValidProxyPath must reject \(rawPath.debugDescription)")
        }

        for unsafeMount in [
            "",
            "/",
            "instant_record",
            "/instant_record/",
            "/instant_record/%2e%2e",
            "/instant_record/%2f",
            "/instant_record//sub",
            "/instant_record/%3F",
            "/instant_record/%23",
            "/instant_record/\u{0080}",
            "/instant_record/ ",
            "/instant_record/%FF",
        ] {
            XCTAssertFalse(LocalPages.isValidProxyPath(unsafeMount, mount: unsafeMount), "isValidProxyPath must reject unsafe mount \(unsafeMount.debugDescription)")
            XCTAssertFalse(LocalPages.isValidProxyPath(unsafeMount + "/sync", mount: unsafeMount), "isValidProxyPath must reject sub-path under unsafe mount \(unsafeMount.debugDescription)")
        }

        let blockedAssetPaths: Set<String> = [
            "/instant_record/%2e%2e/admin/users.js",
            "/instant_record/%3Fadmin=1.js",
            "/instant_record/files/Photo/evil.svg/",
        ]

        for path in blockedPaths {
            let url = try XCTUnwrap(URL(string: "instant-record://app" + path), "expected URL for \(path)")
            XCTAssertFalse(proxyPages.matchesProxyPath(url), "matchesProxyPath must reject \(path)")

            let done = expectation(description: "blocked proxy \(path)")
            let task = SchemeTaskStub(URLRequest(url: url)) { done.fulfill() }
            proxyPages.webView(web, start: task)
            await fulfillment(of: [done], timeout: 5)
            XCTAssertTrue(proxyPages.proxies.isEmpty)
            if blockedAssetPaths.contains(path) {
                let response = task.responses.first as? HTTPURLResponse
                XCTAssertEqual(response?.statusCode, 404, "rejected asset path must return 404: \(path)")
                XCTAssertTrue(task.body.isEmpty, "rejected asset path must return empty body: \(path)")
                XCTAssertNil(response?.value(forHTTPHeaderField: LocalPages.elsewhere), "rejected asset path must not emit \(LocalPages.elsewhere): \(path)")
            }
        }
        XCTAssertTrue(seenPaths.withLock { $0 }.isEmpty, "traversal paths must never hit proxy: \(seenPaths.withLock { $0 })")

        let emptyMountPages = LocalPages(app: nil, server: server, mount: "/", bundled: nil, copies: folder.appending(path: "proxy-empty-mount-copies"), session: session)
        XCTAssertFalse(emptyMountPages.matchesProxyPath(URL(string: "instant-record://app/instant_record")!))
        XCTAssertFalse(emptyMountPages.matchesProxyPath(URL(string: "instant-record://app/instant_record/sync")!))

        for path in ["/instant_record", "/instant_record/sync", "/instant_record/files/caf%C3%A9"] {
            let url = try XCTUnwrap(URL(string: "instant-record://app" + path))
            XCTAssertTrue(proxyPages.matchesProxyPath(url), "matchesProxyPath must accept \(path)")

            let done = expectation(description: "valid proxy \(path)")
            let task = SchemeTaskStub(URLRequest(url: url)) { done.fulfill() }
            proxyPages.webView(web, start: task)
            await fulfillment(of: [done], timeout: 5)
            XCTAssertEqual((task.responses.first as? HTTPURLResponse)?.statusCode, 200)
            XCTAssertEqual(String(decoding: task.body, as: UTF8.self), "proxied")
        }
        XCTAssertEqual(seenPaths.withLock { $0 }, ["/instant_record", "/instant_record/sync", "/instant_record/files/café"])
    }

    func testAssetExcludesMountAndPercentEncodedMountPrefixes() async throws {
        // Unit assertions on targetsMount helper.
        XCTAssertFalse(LocalPages.targetsMount("/instant_record/files/Photo/evil.svg", mount: ""))
        XCTAssertFalse(LocalPages.targetsMount("/assets/app.js", mount: "/instant_record"))
        XCTAssertFalse(LocalPages.targetsMount("/instant_record_other/app.js", mount: "/instant_record"))
        XCTAssertFalse(LocalPages.targetsMount("/caf%c3%a9_other/app.js", mount: "/caf%C3%A9"))

        XCTAssertTrue(LocalPages.targetsMount("/instant_record", mount: "/instant_record"))
        XCTAssertTrue(LocalPages.targetsMount("/instant_record/files/Photo/evil.svg", mount: "/instant_record"))
        XCTAssertTrue(LocalPages.targetsMount("/instant_record/\u{0301}evil.svg", mount: "/instant_record"))
        XCTAssertTrue(LocalPages.targetsMount("/instant_record/%CC%81evil.svg", mount: "/instant_record"))
        XCTAssertTrue(LocalPages.targetsMount("/%69nstant_record/%CC%81evil.svg", mount: "/instant_record"))
        XCTAssertTrue(LocalPages.targetsMount("/%69nstant_record/files/Photo/evil.svg", mount: "/instant_record"))
        XCTAssertTrue(LocalPages.targetsMount("/instant%5Frecord/files/Photo/evil.js", mount: "/instant_record"))
        XCTAssertTrue(LocalPages.targetsMount("/caf%c3%a9/evil.js", mount: "/caf%C3%A9"))
        XCTAssertTrue(LocalPages.targetsMount("/%ZZ/app.js", mount: "/instant_record"))
        XCTAssertTrue(LocalPages.targetsMount("/assets/app.js", mount: "/bad%ZZ"))

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let seenPaths = OSAllocatedUnfairLock(initialState: [String]())
        StubURLProtocol.use { request in
            seenPaths.withLock { $0.append(request.url?.path ?? "") }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/svg+xml"])!, Data("<svg>secret</svg>".utf8))
        }

        let releaseFolder = folder.appending(path: "asset-mount-exclusion-release")
        try FileManager.default.createDirectory(at: releaseFolder, withIntermediateDirectories: true)
        try Data("<h1>release shell</h1>".utf8).write(to: releaseFolder.appending(path: "index.html"))
        let release = (folder: releaseFolder, list: Releases.List(number: 1, requires: 1, routes: ["GET /orders"], files: [:]))
        let web = WKWebView()

        func assertNoCacheFile(for url: URL, in pages: LocalPages, copiesDir: URL, context: String) {
            let remote = LocalPages.remote(url, server: server)
            XCTAssertFalse(FileManager.default.fileExists(atPath: pages.assetCache.fileURL(for: remote).path), "cache file must not exist for \(context)")
            let contents = (try? FileManager.default.contentsOfDirectory(atPath: copiesDir.path)) ?? []
            XCTAssertTrue(contents.isEmpty, "asset cache directory must remain empty for \(context)")
        }

        func assertRejected404(_ answer: LocalPages.Answer, context: String) {
            XCTAssertEqual(answer.status, 404, "expected 404 for \(context)")
            XCTAssertTrue(answer.body.isEmpty, "expected empty body for \(context)")
            XCTAssertNil(answer.headers[LocalPages.elsewhere], "must not emit \(LocalPages.elsewhere) for \(context)")
        }

        // Valid mount-prefixed asset URL must be rejected by asset(_:head:) and answer(_:of:)
        // both with an active release and with release == nil (and via webView(_:start:) when release == nil).
        let mountAssetURL = try XCTUnwrap(URL(string: "instant-record://app/instant_record/files/Photo/evil.svg"))

        let withReleaseCopies = folder.appending(path: "asset-mount-with-release-copies")
        let withReleasePages = LocalPages(app: nil, server: server, mount: "/instant_record", bundled: nil, copies: withReleaseCopies, session: session)
        withReleasePages.turn(to: release)

        let directWithRelease = await withReleasePages.asset(mountAssetURL)
        assertRejected404(directWithRelease, context: "asset() with release")
        let answerWithRelease = await withReleasePages.answer(URLRequest(url: mountAssetURL))
        assertRejected404(answerWithRelease, context: "answer() with release")
        XCTAssertTrue(seenPaths.withLock { $0 }.isEmpty, "mount asset with release must not hit server")
        assertNoCacheFile(for: mountAssetURL, in: withReleasePages, copiesDir: withReleaseCopies, context: "mount asset with release")

        let withoutReleaseCopies = folder.appending(path: "asset-mount-without-release-copies")
        let withoutReleasePages = LocalPages(app: nil, server: server, mount: "/instant_record", bundled: nil, copies: withoutReleaseCopies, session: session)

        let directWithoutRelease = await withoutReleasePages.asset(mountAssetURL)
        assertRejected404(directWithoutRelease, context: "asset() without release")
        let answerWithoutRelease = await withoutReleasePages.answer(URLRequest(url: mountAssetURL))
        assertRejected404(answerWithoutRelease, context: "answer() without release")

        let startDone = expectation(description: "webView start mount asset without release")
        let startTask = SchemeTaskStub(URLRequest(url: mountAssetURL)) { startDone.fulfill() }
        withoutReleasePages.webView(web, start: startTask)
        await fulfillment(of: [startDone], timeout: 5)
        let startResponse = startTask.responses.first as? HTTPURLResponse
        XCTAssertEqual(startResponse?.statusCode, 404, "webView start without release must return 404")
        XCTAssertTrue(startTask.body.isEmpty, "webView start without release must return empty body")
        XCTAssertNil(startResponse?.value(forHTTPHeaderField: LocalPages.elsewhere), "webView start without release must not emit \(LocalPages.elsewhere)")
        XCTAssertTrue(seenPaths.withLock { $0 }.isEmpty, "mount asset without release must not hit server")
        assertNoCacheFile(for: mountAssetURL, in: withoutReleasePages, copiesDir: withoutReleaseCopies, context: "mount asset without release")

        // Percent-encoded mount prefix bypasses (and hex-case differences on percent-encoded mounts)
        // must be rejected across asset(_:head:), answer(_:of:), and webView(_:start:) with and without a release.
        let encodedBypassCases: [(mount: String, path: String)] = [
            ("/instant_record", "/%69nstant_record/files/Photo/evil.svg"),
            ("/instant_record", "/instant%5Frecord/files/Photo/evil.js"),
            ("/caf%C3%A9", "/caf%c3%a9/evil.js"),
        ]

        for (index, testCase) in encodedBypassCases.enumerated() {
            let url = try XCTUnwrap(URL(string: "instant-record://app" + testCase.path))
            for withRelease in [false, true] {
                let copiesDir = folder.appending(path: "asset-encoded-bypass-\(index)-\(withRelease)-copies")
                let pages = LocalPages(app: nil, server: server, mount: testCase.mount, bundled: nil, copies: copiesDir, session: session)
                if withRelease {
                    pages.turn(to: release)
                }
                let label = "mount=\(testCase.mount) path=\(testCase.path) release=\(withRelease)"

                assertRejected404(await pages.asset(url), context: "asset() \(label)")
                assertRejected404(await pages.answer(URLRequest(url: url)), context: "answer() \(label)")

                let done = expectation(description: "webView start \(label)")
                let task = SchemeTaskStub(URLRequest(url: url)) { done.fulfill() }
                pages.webView(web, start: task)
                await fulfillment(of: [done], timeout: 5)
                let response = task.responses.first as? HTTPURLResponse
                XCTAssertEqual(response?.statusCode, 404, "webView start must return 404 for \(label)")
                XCTAssertTrue(task.body.isEmpty, "webView start must return empty body for \(label)")
                XCTAssertNil(response?.value(forHTTPHeaderField: LocalPages.elsewhere), "webView start must not emit \(LocalPages.elsewhere) for \(label)")
                XCTAssertTrue(pages.proxies.isEmpty)
                assertNoCacheFile(for: url, in: pages, copiesDir: copiesDir, context: label)
            }
        }
        XCTAssertTrue(seenPaths.withLock { $0 }.isEmpty, "encoded mount bypasses must never hit server: \(seenPaths.withLock { $0 })")

        // Pre-populated fingerprinted AssetDiskCache entries must not bypass the mount-targeted
        // or percent-encoded mount-prefix guard in asset(_:head:).
        let cachedMountCopies = folder.appending(path: "asset-prepopulated-mount-copies")
        let cachedMountPages = LocalPages(app: nil, server: server, mount: "/instant_record", bundled: nil, copies: cachedMountCopies, session: session)
        for blockedPath in [
            "/instant_record/files/Photo/evil-01234567.svg",
            "/%69nstant_record/files/Photo/evil-01234567.svg",
        ] {
            let url = try XCTUnwrap(URL(string: "instant-record://app" + blockedPath))
            let remote = LocalPages.remote(url, server: server)
            await cachedMountPages.assetCache.write(Data("cached-secret".utf8), for: remote, epoch: cachedMountPages.assetCache.currentEpoch)
            XCTAssertTrue(FileManager.default.fileExists(atPath: cachedMountPages.assetCache.fileURL(for: remote).path), "precondition: cache file must exist before calling asset() for \(blockedPath)")

            assertRejected404(await cachedMountPages.asset(url), context: "pre-populated asset() \(blockedPath)")
        }
        XCTAssertTrue(seenPaths.withLock { $0 }.isEmpty, "pre-populated blocked mount assets must never hit server: \(seenPaths.withLock { $0 })")

        // Legitimate non-mount and sibling-prefix assets still fetch normally.
        let allowedCopies = folder.appending(path: "asset-allowed-copies")
        let allowedPages = LocalPages(app: nil, server: server, mount: "/instant_record", bundled: nil, copies: allowedCopies, session: session)
        let siblingURL = try XCTUnwrap(URL(string: "instant-record://app/instant_record_other/app.js"))
        let siblingAnswer = await allowedPages.asset(siblingURL)
        XCTAssertEqual(siblingAnswer.status, 200)
        XCTAssertEqual(seenPaths.withLock { $0 }, ["/instant_record_other/app.js"])
    }

    func testAssetSameOriginRedirectBlocksMountAndUnsafeTargets() async throws {
        // Direct delegate checks including mount normalization for direct callers.
        let dummySession = URLSession(configuration: .ephemeral)
        defer { dummySession.invalidateAndCancel() }
        let redirectHTTP = HTTPURLResponse(url: server, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: nil)!
        let guardDelegate = SameOriginRedirect(server: server, mount: "instant_record/")

        for allowedPath in ["/assets/next.js", "/instant_record_other/app.js"] {
            let target = URLRequest(url: try XCTUnwrap(URL(string: server.absoluteString + allowedPath)))
            let dummyTask = dummySession.dataTask(with: target)
            var result: URLRequest?
            guardDelegate.urlSession(dummySession, task: dummyTask, willPerformHTTPRedirection: redirectHTTP, newRequest: target) { result = $0 }
            XCTAssertEqual(result?.url, target.url, "SameOriginRedirect must allow \(allowedPath)")
        }

        for blockedURLString in [
            server.absoluteString + "/instant_record/files/Photo/42",
            server.absoluteString + "/%69nstant_record/files/Photo/evil.svg",
            server.absoluteString + "/assets/%2e%2e/secret.js",
            server.absoluteString + "/assets/next.js/",
            "https://evil.test/assets/next.js",
        ] {
            let target = URLRequest(url: try XCTUnwrap(URL(string: blockedURLString)))
            let dummyTask = dummySession.dataTask(with: target)
            var result: URLRequest? = target
            guardDelegate.urlSession(dummySession, task: dummyTask, willPerformHTTPRedirection: redirectHTTP, newRequest: target) { result = $0 }
            XCTAssertNil(result, "SameOriginRedirect must reject \(blockedURLString)")
        }

        // End-to-end asset() redirect checks over a real loopback HTTP server.
        let blockedRedirects: [(source: String, target: String)] = [
            ("/assets/to-mount.js", "/instant_record/files/Photo/42"),
            ("/assets/to-encoded-mount.js", "/%69nstant_record/files/Photo/evil.svg"),
            ("/assets/to-dotdot.js", "/assets/%2e%2e/secret.js"),
            ("/assets/to-trailing-slash.js", "/assets/next.js/"),
        ]
        let blockedBySource = Dictionary(uniqueKeysWithValues: blockedRedirects.map { ($0.source, $0.target) })

        let loopback = try LoopbackHTTPServer(raw: true) { path, hit in
            if path == "/assets/valid-redirect.js" {
                return "HTTP/1.1 302 Found\r\nLocation: /assets/next.js\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            }
            if path == "/assets/next.js" {
                let body = "console.log('ok')"
                return "HTTP/1.1 200 OK\r\nContent-Type: text/javascript\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            }
            if let target = blockedBySource[path] {
                return "HTTP/1.1 302 Found\r\nLocation: \(target)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            }
            if path == "/assets/cached-then-mount.js" {
                if hit == 1 {
                    let body = "console.log('cached')"
                    return "HTTP/1.1 200 OK\r\nContent-Type: text/javascript\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                }
                return "HTTP/1.1 302 Found\r\nLocation: /instant_record/files/Photo/42\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            }
            if path == "/assets/cached-then-unsafe.js" {
                if hit == 1 {
                    let body = "console.log('cached-unsafe')"
                    return "HTTP/1.1 200 OK\r\nContent-Type: text/javascript\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                }
                return "HTTP/1.1 302 Found\r\nLocation: /assets/%2e%2e/secret.js\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            }
            let body = "secret"
            return "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        }
        defer { loopback.stop() }

        let validCopies = folder.appending(path: "asset-valid-redirect-copies")
        let validPages = LocalPages(app: nil, server: loopback.url, mount: "/instant_record", bundled: nil, copies: validCopies)
        let validURL = try XCTUnwrap(URL(string: "instant-record://app/assets/valid-redirect.js"))
        let validAnswer = await validPages.asset(validURL)
        XCTAssertEqual(validAnswer.status, 200)
        XCTAssertEqual(String(decoding: validAnswer.body, as: UTF8.self), "console.log('ok')")
        XCTAssertEqual(loopback.requestedPaths, ["/assets/valid-redirect.js", "/assets/next.js"])

        let blockedCopies = folder.appending(path: "asset-blocked-redirect-copies")
        let blockedPages = LocalPages(app: nil, server: loopback.url, mount: "/instant_record", bundled: nil, copies: blockedCopies)
        for entry in blockedRedirects {
            let sourceURL = try XCTUnwrap(URL(string: "instant-record://app" + entry.source))
            let answer = await blockedPages.asset(sourceURL)
            XCTAssertEqual(answer.status, 403, "redirect \(entry.source) -> \(entry.target) must return 403")
            XCTAssertTrue(answer.body.isEmpty, "redirect \(entry.source) -> \(entry.target) must return empty body")
            XCTAssertFalse(loopback.requestedPaths.contains(entry.target), "blocked redirect target must never be requested: \(entry.target)")
            let remote = LocalPages.remote(sourceURL, server: loopback.url)
            XCTAssertFalse(FileManager.default.fileExists(atPath: blockedPages.assetCache.fileURL(for: remote).path), "blocked redirect must not write cache file for \(entry.source)")
        }
        let blockedContents = (try? FileManager.default.contentsOfDirectory(atPath: blockedCopies.path)) ?? []
        XCTAssertTrue(blockedContents.isEmpty, "blocked redirects must leave assetCache empty")

        // Pre-existing cache entries for the initial URL must be evicted when a subsequent redirect is refused.
        for cachedPath in ["/assets/cached-then-mount.js", "/assets/cached-then-unsafe.js"] {
            let evictionCopies = folder.appending(path: "asset-evict-\(UUID().uuidString)")
            let evictionPages = LocalPages(app: nil, server: loopback.url, mount: "/instant_record", bundled: nil, copies: evictionCopies)
            let url = try XCTUnwrap(URL(string: "instant-record://app" + cachedPath))
            let remote = LocalPages.remote(url, server: loopback.url)

            let seeded = await evictionPages.asset(url)
            XCTAssertEqual(seeded.status, 200)
            XCTAssertTrue(FileManager.default.fileExists(atPath: evictionPages.assetCache.fileURL(for: remote).path), "initial fetch must populate assetCache for \(cachedPath)")

            let refused = await evictionPages.asset(url)
            XCTAssertEqual(refused.status, 403, "refused redirect must return 403 for \(cachedPath)")
            XCTAssertTrue(refused.body.isEmpty, "refused redirect must return empty body for \(cachedPath)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: evictionPages.assetCache.fileURL(for: remote).path), "refused redirect must evict pre-existing cache entry for \(cachedPath)")
            let remaining = (try? FileManager.default.contentsOfDirectory(atPath: evictionCopies.path)) ?? []
            XCTAssertTrue(remaining.isEmpty, "evicted cache directory must be empty for \(cachedPath)")
        }

        XCTAssertFalse(loopback.requestedPaths.contains("/instant_record/files/Photo/42"))
        XCTAssertFalse(loopback.requestedPaths.contains("/%69nstant_record/files/Photo/evil.svg"))
        XCTAssertFalse(loopback.requestedPaths.contains("/assets/%2e%2e/secret.js"))
        XCTAssertFalse(loopback.requestedPaths.contains("/assets/next.js/"))
    }

    func testAssetRejectsUnsafeNonMountPathsAndUnsafeMountPathsWithRootMount() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let seenPaths = OSAllocatedUnfairLock(initialState: [String]())
        StubURLProtocol.use { request in
            seenPaths.withLock { $0.append(request.url?.path ?? "") }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/javascript"])!, Data("console.log('bad')".utf8))
        }

        func assertRejected404(_ answer: LocalPages.Answer, context: String) {
            XCTAssertEqual(answer.status, 404, "expected 404 for \(context)")
            XCTAssertTrue(answer.body.isEmpty, "expected empty body for \(context)")
            XCTAssertNil(answer.headers[LocalPages.elsewhere], "must not emit \(LocalPages.elsewhere) for \(context)")
        }

        func assertNoCacheFile(for url: URL, in pages: LocalPages, copiesDir: URL, context: String) {
            let remote = LocalPages.remote(url, server: server)
            XCTAssertFalse(FileManager.default.fileExists(atPath: pages.assetCache.fileURL(for: remote).path), "cache file must not exist for \(context)")
            let contents = (try? FileManager.default.contentsOfDirectory(atPath: copiesDir.path)) ?? []
            XCTAssertTrue(contents.isEmpty, "asset cache directory must remain empty for \(context)")
        }

        // Non-mount unsafe asset URLs: for valid percent-encoding, targetsMount is false so only
        // Origin.hasSafePathSegments rejects them; %C2%80 is also verified under empty mount below.
        let unsafeNonMountPaths: [(path: String, decodableForTargetsMount: Bool)] = [
            ("/assets/%2e%2e/admin/users.js", true),
            ("/assets/%3Fadmin=1.js", true),
            ("/assets/%23frag.js", true),
            ("/assets/app.js/", true),
            ("/assets/%C2%80.js", false),
        ]
        let nonMountCopies = folder.appending(path: "asset-unsafe-non-mount-copies")
        let nonMountPages = LocalPages(app: nil, server: server, mount: "/instant_record", bundled: nil, copies: nonMountCopies, session: session)

        for entry in unsafeNonMountPaths {
            let url = try XCTUnwrap(URL(string: "instant-record://app" + entry.path))
            let encodedPath = try XCTUnwrap(URLComponents(url: url.absoluteURL, resolvingAgainstBaseURL: true)?.percentEncodedPath)
            if entry.decodableForTargetsMount {
                XCTAssertFalse(LocalPages.targetsMount(encodedPath, mount: nonMountPages.mount), "precondition: \(entry.path) must not match targetsMount")
            }

            assertRejected404(await nonMountPages.asset(url), context: "asset() \(entry.path)")
            assertRejected404(await nonMountPages.answer(URLRequest(url: url)), context: "answer() \(entry.path)")
            assertNoCacheFile(for: url, in: nonMountPages, copiesDir: nonMountCopies, context: entry.path)
        }

        // Unsafe mount-prefixed (and C1-control) asset URLs when mount is "/" (normalizes to "", disabling targetsMount).
        let rootMountCopies = folder.appending(path: "asset-unsafe-root-mount-copies")
        let rootMountPages = LocalPages(app: nil, server: server, mount: "/", bundled: nil, copies: rootMountCopies, session: session)
        XCTAssertEqual(rootMountPages.mount, "")

        let unsafeRootMountPaths = [
            "/assets/%C2%80.js",
            "/instant_record/%2e%2e/admin/users.js",
            "/instant_record/%3Fadmin=1.js",
            "/instant_record/files/Photo/evil.svg/",
        ]
        for path in unsafeRootMountPaths {
            let url = try XCTUnwrap(URL(string: "instant-record://app" + path))
            let encodedPath = try XCTUnwrap(URLComponents(url: url.absoluteURL, resolvingAgainstBaseURL: true)?.percentEncodedPath)
            XCTAssertFalse(LocalPages.targetsMount(encodedPath, mount: rootMountPages.mount), "precondition: empty mount must disable targetsMount for \(path)")

            assertRejected404(await rootMountPages.asset(url), context: "asset() root mount \(path)")
            assertRejected404(await rootMountPages.answer(URLRequest(url: url)), context: "answer() root mount \(path)")
            assertNoCacheFile(for: url, in: rootMountPages, copiesDir: rootMountCopies, context: "root mount \(path)")
        }

        // Pre-populated fingerprinted AssetDiskCache entry must not bypass the unsafe non-mount
        // path guard in asset(_:head:).
        let cachedUnsafeCopies = folder.appending(path: "asset-prepopulated-unsafe-copies")
        let cachedUnsafePages = LocalPages(app: nil, server: server, mount: "/instant_record", bundled: nil, copies: cachedUnsafeCopies, session: session)
        let cachedUnsafeURL = try XCTUnwrap(URL(string: "instant-record://app/assets/%2e%2e/secret-01234567.js"))
        let cachedUnsafeEncodedPath = try XCTUnwrap(URLComponents(url: cachedUnsafeURL.absoluteURL, resolvingAgainstBaseURL: true)?.percentEncodedPath)
        XCTAssertFalse(LocalPages.targetsMount(cachedUnsafeEncodedPath, mount: cachedUnsafePages.mount), "precondition: unsafe non-mount URL must not match targetsMount")
        let cachedUnsafeRemote = LocalPages.remote(cachedUnsafeURL, server: server)
        await cachedUnsafePages.assetCache.write(Data("cached-secret".utf8), for: cachedUnsafeRemote, epoch: cachedUnsafePages.assetCache.currentEpoch)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cachedUnsafePages.assetCache.fileURL(for: cachedUnsafeRemote).path), "precondition: cache file must exist before calling asset() for unsafe non-mount path")

        assertRejected404(await cachedUnsafePages.asset(cachedUnsafeURL), context: "pre-populated asset() /assets/%2e%2e/secret-01234567.js")

        XCTAssertTrue(seenPaths.withLock { $0 }.isEmpty, "unsafe asset paths must trigger zero remote requests: \(seenPaths.withLock { $0 })")
    }

    func testAnswerRedirectsRejectMalformedAppURLsAndSyntheticOrigins() async throws {
        final class RedirectEngine: Engine, @unchecked Sendable {
            private let lock = NSLock()
            private var location = ""
            private var askedList: [String] = []

            var asked: [String] { lock.withLock { askedList } }

            func setLocation(_ next: String) {
                lock.withLock { location = next }
            }

            func boot(database: String) -> Bool { true }
            func open(database: String) -> Bool { true }
            func notice() -> String { "" }
            func error() -> String { "" }
            func onExchange(_ answer: @escaping (String) -> String) {}

            func call(_ entry: String, _ input: String) -> String? {
                if entry == "routes" {
                    return "POST /go\nGET /orders"
                }
                guard entry == "request" else { return "" }
                let target = lock.withLock { () -> String in
                    askedList.append(input)
                    return location
                }
                let line = input.components(separatedBy: "\r\n")[0]
                if line == "POST /go HTTP/1.1" {
                    return "303\nLocation: \(target)\n\n"
                }
                if line == "GET /orders HTTP/1.1" {
                    return "200\nContent-Type: text/html\n\n<h1>local orders</h1>"
                }
                return "404\n\nnothing"
            }
        }

        XCTAssertTrue(LocalPages.isSyntheticAppOrigin(URL(string: "http://app/orders")!))
        XCTAssertTrue(LocalPages.isSyntheticAppOrigin(URL(string: "https://app/orders")!))
        XCTAssertTrue(LocalPages.isSyntheticAppOrigin(URL(string: "HTTP://APP/orders")!))
        XCTAssertTrue(LocalPages.isSyntheticAppOrigin(URL(string: "http://app")!))
        for invalidSynthetic in [
            "http://user:pass@app/orders",
            "http://@app/orders",
            "https://app:8443/orders",
            "http://app:80/orders",
            "http://app:/orders",
            "http://%61pp/orders",
            "instant-record://app/orders",
            "http://app.evil.test/orders",
        ] {
            let url = try XCTUnwrap(URL(string: invalidSynthetic))
            XCTAssertFalse(LocalPages.isSyntheticAppOrigin(url), "isSyntheticAppOrigin must reject \(invalidSynthetic)")
        }

        let redirectEngine = RedirectEngine()
        let redirectApp = AppHost(
            engine: redirectEngine,
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: "d", endpoint: "e") },
            exchange: { _ in "0\n" },
            reachability: ManualReachability()
        )
        redirectApp.start()
        let redirectPages = LocalPages(app: redirectApp, server: server, bundled: nil, copies: folder.appending(path: "redirect-guard-copies"))

        func postGo() async -> LocalPages.Answer {
            var request = URLRequest(url: URL(string: "instant-record://app/go")!)
            request.httpMethod = "POST"
            request.setValue("instant-record://app", forHTTPHeaderField: "Origin")
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("a=1".utf8)
            return await redirectPages.answer(request)
        }

        let malformedAppSchemeTargets = [
            "instant-record://app:/orders",
            "instant-record://@app/orders",
            "INSTANT-RECORD://app/orders",
            "instant-record://user:pass@app/orders",
            "instant-record://app:8080/orders",
            "instant-record://%61pp/orders",
        ]

        for target in malformedAppSchemeTargets {
            redirectEngine.setLocation(target)
            let answer = await postGo()
            XCTAssertEqual(answer.status, 400, "malformed app-scheme redirect \(target) must return 400")
            XCTAssertNil(answer.headers[LocalPages.elsewhere], "malformed app-scheme redirect \(target) must not emit \(LocalPages.elsewhere)")
            XCTAssertFalse(String(decoding: answer.body, as: UTF8.self).contains("local orders"), "malformed redirect \(target) must not follow locally")
        }

        let malformedSyntheticTargets = [
            "http://user:pass@app/orders",
            "https://app:8443/orders",
            "http://app:/orders",
            "http://%61pp/orders",
            "http://user:pass@app/account",
            "https://app:8443/account",
        ]

        for target in malformedSyntheticTargets {
            redirectEngine.setLocation(target)
            let answer = await postGo()
            XCTAssertEqual(answer.status, 200, "expected away response for \(target)")
            XCTAssertEqual(answer.headers[LocalPages.elsewhere], target, "malformed redirect \(target) must not be treated as internal or laundered")
            XCTAssertFalse(String(decoding: answer.body, as: UTF8.self).contains("local orders"), "malformed redirect \(target) must not follow locally")
        }
        XCTAssertFalse(redirectEngine.asked.contains { $0.hasPrefix("GET /orders") }, "malformed redirects must never invoke local GET /orders")

        for validLocalTarget in ["http://app/orders", "https://app/orders", "instant-record://app/orders"] {
            redirectEngine.setLocation(validLocalTarget)
            let answer = await postGo()
            XCTAssertEqual(answer.status, 200, "expected local render for \(validLocalTarget)")
            XCTAssertNil(answer.headers[LocalPages.elsewhere], "valid redirect \(validLocalTarget) should follow locally")
            XCTAssertTrue(String(decoding: answer.body, as: UTF8.self).contains("local orders"), "valid redirect \(validLocalTarget) should render local orders")
        }

        for validRemoteTarget in ["http://app/account", "instant-record://app/account"] {
            redirectEngine.setLocation(validRemoteTarget)
            let answer = await postGo()
            XCTAssertEqual(answer.headers[LocalPages.elsewhere], "http://localhost:1/account", "valid app redirect \(validRemoteTarget) for non-local route should map to server")
        }
    }

    func testHybridSiteOwnsMatchesLocalPagesAppURLValidation() throws {
        for valid in [
            "instant-record://app/orders",
            "instant-record://app",
            "instant-record://app?q=1",
            "http://localhost:1/orders",
        ] {
            let url = try XCTUnwrap(URL(string: valid))
            XCTAssertTrue(site.owns(url), "site with local pages must own \(valid)")
        }

        for rejected in [
            "instant-record://other/orders",
            "instant-record://user:pass@app/orders",
            "instant-record://@app/orders",
            "instant-record://app:8080/orders",
            "instant-record://app:/orders",
            "instant-record://%61pp/orders",
            "INSTANT-RECORD://app/orders",
            "instant-record://APP/orders",
            "https://evil.test/orders",
        ] {
            let url = try XCTUnwrap(URL(string: rejected))
            XCTAssertFalse(site.owns(url), "site.owns must reject \(rejected)")
        }

        let remoteOnlySite = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        XCTAssertFalse(remoteOnlySite.owns(URL(string: "instant-record://app/orders")!))
        XCTAssertTrue(remoteOnlySite.owns(URL(string: "http://localhost:1/orders")!))
    }
}

private final class ChunkedMemoryInputStream: InputStream {
    private let storage: [UInt8]
    private let chunkSize: Int
    private(set) var offset = 0
    private var currentStatus: Stream.Status = .notOpen

    init(data: Data, chunkSize: Int) {
        self.storage = Array(data)
        self.chunkSize = max(1, chunkSize)
        super.init(data: data)
    }

    override var streamStatus: Stream.Status { currentStatus }
    override var hasBytesAvailable: Bool { currentStatus == .open && offset < storage.count }

    override func open() { currentStatus = .open }
    override func close() { currentStatus = .closed }

    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        guard currentStatus == .open else { return -1 }
        let remaining = storage.count - offset
        guard remaining > 0 else {
            currentStatus = .atEnd
            return 0
        }
        let count = min(remaining, min(chunkSize, len))
        storage.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            buffer.initialize(from: base.advanced(by: offset).assumingMemoryBound(to: UInt8.self), count: count)
        }
        offset += count
        return count
    }
}

private final class RepeatingInputStream: InputStream {
    private let byte: UInt8
    private let totalBytes: Int
    private(set) var bytesRead = 0
    private var currentStatus: Stream.Status = .notOpen

    init(byte: UInt8 = 0x61, totalBytes: Int) {
        self.byte = byte
        self.totalBytes = max(0, totalBytes)
        super.init(data: Data())
    }

    override var streamStatus: Stream.Status { currentStatus }
    override var hasBytesAvailable: Bool { currentStatus == .open && bytesRead < totalBytes }

    override func open() { currentStatus = .open }
    override func close() { currentStatus = .closed }

    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        guard currentStatus == .open else { return -1 }
        let remaining = totalBytes - bytesRead
        guard remaining > 0 else {
            currentStatus = .atEnd
            return 0
        }
        let count = min(remaining, len)
        buffer.initialize(repeating: byte, count: count)
        bytesRead += count
        return count
    }
}

private final class ErroringInputStream: InputStream {
    private let prefix: [UInt8]
    private var deliveredPrefix = false
    private var currentStatus: Stream.Status = .notOpen

    init(prefix: Data) {
        self.prefix = Array(prefix)
        super.init(data: prefix)
    }

    override var streamStatus: Stream.Status { currentStatus }
    override var streamError: Error? { currentStatus == .error ? URLError(.cannotDecodeRawData) : nil }
    override var hasBytesAvailable: Bool { currentStatus == .open }

    override func open() { currentStatus = .open }
    override func close() { currentStatus = .closed }

    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        guard currentStatus == .open else { return -1 }
        if !deliveredPrefix, !prefix.isEmpty {
            deliveredPrefix = true
            let count = min(prefix.count, len)
            prefix.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                buffer.initialize(from: base.assumingMemoryBound(to: UInt8.self), count: count)
            }
            return count
        }
        currentStatus = .error
        return -1
    }
}
