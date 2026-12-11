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
        if entry == "routes" { return "GET /orders\nPATCH /orders\nGET /orders/:id\nPOST /pay\nPOST /out\nPOST /redirect-file\nPOST /redirect-js\nPOST /redirect-blank\nGET /cookies/set\nGET /cookies/clear-space\nGET /cookies/clear-neg\nGET /cookies/echo" }
        if entry == "notices" {
            lock.withLock { kept.append("notices " + input) }
            return input.contains("blank") ? "{\"ok\":false,\"error\":\"Title can't be blank\"}" : "{\"ok\":true,\"notices\":[]}"
        }
        guard entry == "request" else { return "" }
        lock.withLock { kept.append(input) }
        let line = input.components(separatedBy: "\r\n")[0]
        switch line {
        case "GET /orders HTTP/1.1": return "200\nContent-Type: text/html\n\n<title>Orders</title><body><h1>two orders</h1><div data-native='{\"navbar\":{\"title\":\"Orders\",\"pullToRefresh\":true,\"buttons\":[],\"segments\":[]}}'></div><form method=\"post\" action=\"/orders\"><input name=\"name\" value=\"tea &amp; milk\"><input type=\"hidden\" name=\"_method\" value=\"patch\"><button id=\"go\">Go</button></form></body>"
        case "PATCH /orders HTTP/1.1": lock.withLock { note = "records_changed" }; return "302\nLocation: /orders/1\nSet-Cookie: s=1; path=/\n\n"
        case "POST /pay HTTP/1.1": return "303\nLocation: https://pay.test/x\n\n"
        case "POST /out HTTP/1.1": return "303\nLocation: /account\n\n"
        case "POST /redirect-file HTTP/1.1": return "303\nLocation: file:///orders\n\n"
        case "POST /redirect-js HTTP/1.1": return "303\nLocation: javascript:alert(1)\n\n"
        case "POST /redirect-blank HTTP/1.1": return "303\nLocation: about:blank\n\n"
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
        case deferred(@Sendable () -> (HTTPURLResponse, Data, URLCache.StoragePolicy))
        case redirect(URLRequest, HTTPURLResponse)
        case fail(Error)
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var handler: ((URLRequest) -> Action)?

    static func use(_ block: ((URLRequest) -> (HTTPURLResponse, Data)?)?) {
        lock.withLock {
            handler = block.map { fn in
                { request in
                    if let result = fn(request) { return .respond(result.0, result.1, .notAllowed) }
                    return .fail(URLError(.cannotConnectToHost))
                }
            }
        }
    }

    static func useAction(_ block: ((URLRequest) -> Action)?) {
        lock.withLock { handler = block }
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
        case let .deferred(produce):
            nonisolated(unsafe) let proto = self
            DispatchQueue.global().async {
                let (response, data, policy) = produce()
                proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: policy)
                proto.client?.urlProtocol(proto, didLoad: data)
                proto.client?.urlProtocolDidFinishLoading(proto)
            }
        case let .redirect(next, response):
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        case let .fail(error):
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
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
}
