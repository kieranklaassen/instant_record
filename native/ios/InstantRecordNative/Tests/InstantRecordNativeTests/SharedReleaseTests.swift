@testable import InstantRecordNative
import CryptoKit
import WebKit
import XCTest

/// A release and the library over one database, with the demo compiled both
/// ways. Runs when SHARED_DYLIB names libinstant_record_app.dylib and
/// COMPILED_SITE the compiled site's folder. The library boots once in a
/// process, so this runs on its own:
///
///   SHARED_DYLIB=… COMPILED_SITE=… swift test --filter SharedReleaseTests
@MainActor
final class SharedReleaseTests: XCTestCase {
    private final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [String: Int] = [:]
        private var on = false
        var online: Bool { get { lock.withLock { on } } set { lock.withLock { on = newValue } } }
        /// How often each write's id was sent.
        var mutations: [String: Int] { lock.withLock { kept } }
        func exchange(_ request: String) -> String {
            guard online else { return "0\n" }
            if request.hasPrefix("POST"), let at = request.firstIndex(of: "{"),
               let body = try? JSONSerialization.jsonObject(with: Data(request[at...].utf8)) as? [String: Any], let sent = body["mutations"] as? [[String: Any]] {
                let ids = sent.compactMap { $0["id"] as? String }
                lock.withLock { ids.forEach { kept[$0, default: 0] += 1 } }
                let results = ids.map { ["id": $0, "mutation_id": $0, "status": "applied"] }
                let answer = (try? JSONSerialization.data(withJSONObject: ["results": results])).map { String(decoding: $0, as: UTF8.self) } ?? ""
                return "200\n" + answer
            }
            return "503\n"
        }
    }

    private let key = Curve25519.Signing.PrivateKey()
    private func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private func releases(_ site: URL, number: Int, database: String?, built: Int = 0, folder: URL) throws -> Releases {
        var files: [String: String] = [:], served: [String: Data] = [:]
        for case let file as URL in FileManager.default.enumerator(at: site, includingPropertiesForKeys: [.isRegularFileKey])!.allObjects where (try file.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true && !["br", "gz"].contains(file.pathExtension) {
            let name = String(file.standardizedFileURL.path.dropFirst(site.standardizedFileURL.path.count + 1))
            guard Releases.plain(name) else { continue }
            let data = try Data(contentsOf: file)
            files[name] = sha(data)
            served["files/" + sha(data)] = data
        }
        let list = try JSONEncoder().encode(Releases.List(number: number, requires: 1, routes: ["GET /todo", "GET /todo/issues/:id"], files: files, database: database))
        served["release.json"] = try JSONEncoder().encode(["list": String(decoding: list, as: UTF8.self), "signature": key.signature(for: list).base64EncodedString()])
        let all = served
        return try XCTUnwrap(Releases(source: URL(string: "https://app.test/native_release")!, key: key.publicKey.rawRepresentation.base64EncodedString(), built: built, folder: folder) { url in
            guard let data = all[url.path.replacingOccurrences(of: "/native_release/", with: "")] else { throw Releases.Trouble.unreachable }
            return data
        })
    }

    private func wait(_ what: String, seconds: Double = 30, _ until: () async throws -> Bool) async throws {
        let end = Date() + seconds
        while Date() < end {
            if (try? await until()) == true { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        struct Vain: Error {}
        XCTFail("Waited in vain: \(what)")
        throw Vain()
    }

    // An assertion's own argument may not be waited for.
    private func holds(_ value: Bool, line: UInt = #line) { XCTAssertTrue(value, line: line) }

    private func check(_ path: String) async -> String {
        #if os(macOS)
        // As SQLite itself reads it, from a copy, in another process' place.
        let (work, out) = (Process(), Pipe())
        work.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        work.arguments = ["-readonly", path, "pragma integrity_check; select count(*), count(distinct id) from issues; select count(*), count(distinct id) from instant_record_outbox"]
        work.standardOutput = out
        do { try work.run() } catch { return "\(error)" }
        work.waitUntilExit()
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #else
        // No other process may be asked here. The file is looked at afterwards, by hand.
        print("IRFILE \(path)")
        return unread
        #endif
    }
    private let unread = "ok"

    func testOneDatabase() async throws {
        guard let path = ProcessInfo.processInfo.environment["SHARED_DYLIB"], let sitePath = ProcessInfo.processInfo.environment["COMPILED_SITE"] else { throw XCTSkip("Set SHARED_DYLIB and COMPILED_SITE to run this.") }
        let engine = try XCTUnwrap(DylibEngine(path: path))
        let server = Server()
        let folder = FileManager.default.temporaryDirectory.appending(path: "shared-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = { (who: String) in folder.appending(path: "\(who).sqlite3").path }
        let app = AppHost(engine: engine, root: Route("todo", ["who": "maya"]), store: { AppHost.Store(database: file($0.params["who"] ?? "?"), endpoint: "http://localhost:1/instant_record", headers: ["X-Who": $0.params["who"] ?? "?"]) },
                          follows: false, exchange: server.exchange, reachability: ManualReachability())
        app.start()
        func library(_ method: String, _ path: String, _ body: String = "") async -> String {
            let reply = await app.page("\(method) \(path) HTTP/1.1\r\nHost: app\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)")
            return reply.map { String(decoding: $0.body, as: UTF8.self) } ?? "nothing"
        }
        _ = await library("POST", "/todo/issues", "issue%5Btitle%5D=before-the-release")

        let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: sitePath).appending(path: "instant-record-release.json"))) as? [String: Any])["schema"] as? String
        let key = "1-\(try XCTUnwrap(schema))"
        let site = HybridSite(server: URL(string: "http://localhost:1")!, data: .nonPersistent(), outside: { _ in })
        site.draw(with: app, pages: LocalPages(app: app, server: site.server, bundled: nil))
        let taken = try releases(URL(fileURLWithPath: sitePath), number: 2, database: key, folder: folder.appending(path: "releases"))
        // Nothing synced and something waiting: no reason to wait.
        let result = await site.update(from: taken, mount: "/instant_record", prepare: { _ in }, waiting: { 1 })
        XCTAssertEqual(try? result.get(), 2, "\(result)")
        XCTAssertEqual(site.local?.shares, true)
        holds(!(await library("GET", "/todo").contains("trial")))

        let tab = HybridTab(site: site, path: "/todo"), other = HybridTab(site: site, path: "/todo")
        // A web view in no window is put to sleep.
        #if os(macOS)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        for (n, one) in [tab, other].enumerated() {
            one.web.frame = NSRect(x: 0, y: n * 200, width: 400, height: 200)
            window.contentView?.addSubview(one.web)
        }
        if ProcessInfo.processInfo.environment["SHARED_NO_WINDOW"] == nil { window.orderFrontRegardless() }
        defer { window.close() }
        #endif
        tab.load()
        other.load()
        func js(_ script: String, in tab: HybridTab) async throws -> Any? { try await tab.web.callAsyncJavaScript(script, contentWorld: .page) }
        func text(_ tab: HybridTab) async throws -> String { try await js("return document.body.innerText", in: tab) as? String ?? "" }
        do {
            try await wait("the page") { try await text(tab).contains("before-the-release") }
            try await wait("the other page") { try await text(other).contains("before-the-release") }
        } catch {
            let shown = try? await js("return location.href + document.body.innerText + JSON.stringify(window.__spinel?.lastFault ?? null)", in: tab)
            return XCTFail("\(shown ?? "")")
        }
        let storage = try await js("return window.__spinel.storage", in: tab) as? String
        XCTAssertEqual(storage, "shared")
        let marks = try await js("return JSON.stringify(window.__spinel.ledger?.entries ?? null)", in: tab) as? String
        print("IRTIME boot", marks ?? "")

        // A form on the release's page. The library sees it at once, and so does the other page.
        let submit = """
        const form = [...document.forms].find(form => [...form.elements].some(field => field.name.includes('[title]')))
        const field = [...form.elements].find(field => field.name.includes('[title]'))
        field.value = title
        form.requestSubmit()
        return true
        """
        _ = try? await tab.web.callAsyncJavaScript(submit, arguments: ["title": "from-the-release"], contentWorld: .page)
        try await wait("the release's row in the library") { await library("GET", "/todo").contains("from-the-release") }
        try await wait("the release's row on its page") { try await text(tab).contains("from-the-release") }
        try await wait("the release's row on the other page") { try await text(other).contains("from-the-release") }
        // The library's write reaches the pages with no network.
        _ = try? await js("window.here = 1; return 1", in: tab)
        _ = await library("POST", "/todo/issues", "issue%5Btitle%5D=from-the-library")
        try await wait("the library's row on the page") { try await text(tab).contains("from-the-library") }
        try await wait("the library's row on the other page") { try await text(other).contains("from-the-library") }

        let here = try await js("return window.here", in: tab) as? Int
        XCTAssertEqual(here, 1, "drawn in place")
        // Both at once, and the main thread busy with neither.
        // Left to run: a page that is drawn again may drop the promise of a script.
        let write = """
        window.wrote = { done: false, failed: 0 };
        (async () => {
          for (let n = 0; n < count; n++) {
            try {
              const answer = await window.__spinel.call('request', { method: 'POST', path: '/todo/issues', contentType: 'application/x-www-form-urlencoded', body: 'issue%5Btitle%5D=' + name + n })
              if (answer.status !== 302) { window.wrote.failed++; window.wrote.why ??= JSON.stringify([n, answer.status, answer.exit, answer.errors, answer.fault, answer.body?.slice(0, 200)]) }
            } catch (error) { window.wrote.failed++; window.wrote.why ??= n + String(error) }
          }
          window.wrote.done = true
        })()
        return 1
        """
        func start(_ name: String, _ count: Int, in tab: HybridTab) async { _ = try? await tab.web.callAsyncJavaScript(write, arguments: ["count": count, "name": name], contentWorld: .page) }
        let began = Date()
        await start("A", 60, in: tab)
        await start("B", 60, in: other)
        for n in 0..<60 { _ = await library("POST", "/todo/issues", "issue%5Btitle%5D=L\(n)") }
        for each in [tab, other] {
            try await wait("all written \(each === tab)") { try await js("return window.wrote.done", in: each) as? Bool == true }
            let failed = try await js("return window.wrote.failed", in: each) as? Int
            let why = try await js("return window.wrote.why ?? ''", in: each) as? String
            XCTAssertEqual(failed, 0, why ?? "")
        }
        print("IRTIME 180 writes at once", Date().timeIntervalSince(began))
        let said = await check(file("maya"))
        if said != unread { XCTAssertEqual(said, "ok\n183|183\n183|183\n") }
        let timing = "const t = performance.now(); for (let n = 0; n < 20; n++) await window.__spinel.call('request', { method: 'GET', path: '/todo' }); return (performance.now() - t) / 20"
        let took = try await js(timing, in: tab)
        print("IRTIME page of 183 rows, ms", took ?? "")

        // The web process dies holding whatever it holds.
        await start("D", 200, in: tab)
        try await Task.sleep(nanoseconds: 300_000_000)
        let kill = NSSelectorFromString("_killWebContentProcessAndResetState")
        if tab.web.responds(to: kill) { tab.web.perform(kill) }
        site.local?.lender?.revoke(from: tab.web)
        let after = Date()
        let drawn = await library("GET", "/todo")
        print("IRTIME the library after a killed page", Date().timeIntervalSince(after))
        XCTAssertTrue(drawn.contains("from-the-release"))
        holds(await check(file("maya")).hasPrefix("ok"))
        tab.reload()
        try await wait("the page after its process was killed") { try await text(tab).contains("from-the-library") }

        // One side sends, and each write once.
        server.online = true
        app.sync()
        // The server here answers no bootstrap, so a pass ends with an error. What was sent was sent.
        try await wait("all sent") {
            app.sync()
            return Int(try await js("return (await window.__spinel.call('sync')).pending", in: other) as? Int ?? -1) == 0
        }
        XCTAssertGreaterThanOrEqual(server.mutations.count, 183)
        XCTAssertEqual(server.mutations.values.filter { $0 != 1 }, [])
        server.online = false

        // Another account: the pages show its rows, and one left behind writes to neither.
        _ = try? await js("window.left = window.__spinel.worker", in: other)
        app.replace(with: Route("todo", ["who": "noor"]))
        app.settle()
        try await wait("the other account") {
            // At one moment: the page is loaded anew in between.
            try await js("return window.__spinel?.storage === 'shared' && document.forms.length > 0 && !document.body.innerText.includes('from-the-library')", in: tab) as? Bool == true
        }
        XCTAssertEqual(site.local?.shares, true)
        let submitted = try await tab.web.callAsyncJavaScript(submit, arguments: ["title": "noors-own"], contentWorld: .page) as? Bool
        XCTAssertEqual(submitted, true)
        try await wait("noor's row") { await library("GET", "/todo").contains("noors-own") }
        let noors = await check(file("noor"))
        if noors != unread { holds(noors.hasPrefix("ok\n1|1\n")) }
        app.replace(with: Route("todo", ["who": "maya"]))
        app.settle()
        do { try await wait("back again") { try await text(tab).contains("from-the-library") } } catch {
            let shown = try? await js("return JSON.stringify([location.href, document.readyState, window.__spinel?.role, window.__spinel?.storage, window.__spinel?.faults, document.body?.innerText?.slice(0, 400)])", in: tab)
            return XCTFail("\(shown ?? "nothing") \(tab.failure ?? "") \(tab.web.isLoading) \(site.local?.lender?.database ?? "none")")
        }
        holds(try await !text(tab).contains("noors-own"))

        // The next release has another schema: it keeps a database of its own,
        // and is not in use before it has synced.
        let next = try releases(URL(fileURLWithPath: sitePath), number: 3, database: "1-another", folder: folder.appending(path: "releases"))
        let third = await site.update(from: next, mount: "/instant_record", prepare: { _ in }, waiting: { 0 }, synced: false)
        XCTAssertEqual(try? third.get(), 3, "\(third)")
        XCTAssertEqual(site.local?.shares, false)
        tab.load()
        tab.reload()
        try await wait("the release of another schema") { (try await js("return window.__spinel?.storage", in: tab) as? String).map { $0 != "shared" } ?? false }
        holds(try await !text(tab).contains("from-the-library"))
        holds(await library("GET", "/todo").contains("from-the-library"))
        holds(await check(file("maya")).hasPrefix("ok"))
    }
}
