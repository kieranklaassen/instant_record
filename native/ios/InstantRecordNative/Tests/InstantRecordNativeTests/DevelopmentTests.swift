import os
import XCTest
@testable import InstantRecordNative

private final class HarnessState: @unchecked Sendable {
    private let lock = NSLock()
    private var posts: [String] = []
    private var fails: [String: DevelopmentEngine.Sent] = [:]

    func append(_ entry: String) { lock.withLock { posts.append(entry) } }
    func allPosts() -> [String] { lock.withLock { posts } }
    func sent(_ entry: String) -> Int { lock.withLock { posts.filter { $0 == entry }.count } }
    func fail(_ entry: String, with result: DevelopmentEngine.Sent) { lock.withLock { fails[entry] = result } }
    func takeFail(_ entry: String) -> DevelopmentEngine.Sent? { lock.withLock { fails.removeValue(forKey: entry) } }
}

private final class DevTransportURLProtocol: URLProtocol {
    enum Action: @unchecked Sendable {
        case respond(status: Int, headers: [String: String] = [:], body: Data = Data())
        case redirect(to: URL, status: Int = 302)
        case fail(Error)
        case failAfterResponse(status: Int, partialBody: Data, error: Error)
        case stream(status: Int, chunks: [Data], keepOpen: Bool)
        case hang
    }

    private struct State: Sendable {
        var handler: (@Sendable (URLRequest) -> Action)?
        var stopHandler: (@Sendable (URLRequest) -> Void)?
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func use(_ handler: (@Sendable (URLRequest) -> Action)?, onStop: (@Sendable (URLRequest) -> Void)? = nil) {
        state.withLock {
            $0.handler = handler
            $0.stopHandler = onStop
        }
    }

    static func reset() {
        use(nil, onStop: nil)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.state.withLock { $0.handler }
        guard let action = handler?(request), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        switch action {
        case let .respond(status, headers, body):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty {
                client?.urlProtocol(self, didLoad: body)
            }
            client?.urlProtocolDidFinishLoading(self)
        case let .redirect(target, status):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            var redirected = request
            redirected.url = target
            if status == 302 || status == 303 {
                redirected.httpMethod = "GET"
                redirected.httpBody = nil
            }
            client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case let .fail(error):
            client?.urlProtocol(self, didFailWithError: error)
        case let .failAfterResponse(status, partialBody, error):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !partialBody.isEmpty {
                client?.urlProtocol(self, didLoad: partialBody)
            }
            client?.urlProtocol(self, didFailWithError: error)
        case let .stream(status, chunks, keepOpen):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks where !chunk.isEmpty {
                client?.urlProtocol(self, didLoad: chunk)
            }
            if !keepOpen {
                client?.urlProtocolDidFinishLoading(self)
            }
        case .hang:
            break
        }
    }

    override func stopLoading() {
        let stopHandler = Self.state.withLock { $0.stopHandler }
        stopHandler?(request)
    }
}

final class DevelopmentTests: XCTestCase {
    private let mailbox = Route("mailbox", ["inbox": "support"])
    private let thread = Route("thread", ["id": "m1"])
    private let library = FakeEngine()
    private let mac = FakeEngine()
    private let clock = ManualClock()
    private let network = ManualReachability()
    private var state = HarnessState()
    private var folder = ""

    override func setUp() {
        folder = NSTemporaryDirectory() + UUID().uuidString
        state = HarnessState()
        Development.offline = false
    }

    override func tearDown() {
        DevTransportURLProtocol.reset()
        Development.offline = false
        try? FileManager.default.removeItem(atPath: folder)
    }

    /// The Mac's side: `mac` answers, and `wants` are asked of the app in the
    /// middle of a sync.
    private func engine(server: String = "http://localhost:3000/instant_record", looks: Bool = true, found: Bool = true, wants: [String] = []) -> DevelopmentEngine {
        let state = self.state
        nonisolated(unsafe) let mac = self.mac
        let waiting = OSAllocatedUnfairLock(initialState: [String]())
        return DevelopmentEngine(server: server, library: library, looks: looks, find: { _ in found ? .init(url: "http://127.0.0.1:1", key: "k") : nil }, post: { _, path, data in
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let entry = body["entry"] as? String ?? path
            state.append(entry + (entry == "/answer" ? " " + (body["answer"] as? String ?? "").prefix(3).trimmingCharacters(in: .newlines) : ""))
            if let fail = state.takeFail(entry) { return fail }
            func say(_ object: [String: Any]) -> DevelopmentEngine.Sent { .answered(200, try! JSONSerialization.data(withJSONObject: object)) }
            if entry == "boot" || entry == "open" || entry == "/drawn" { return say(["ok": true, "out": "", "notice": "", "error": ""]) }
            if entry == "sync" { waiting.withLock { $0 = wants } }
            if entry == "sync" || entry == "/answer" {
                let next = waiting.withLock { $0.isEmpty ? nil : $0.removeFirst() }
                if let next { return say(["call": "c1", "wants": next]) }
                return say(["ok": true, "out": "changed", "notice": "records_changed", "error": ""])
            }
            guard let out = mac.call(entry, body["input"] as? String ?? "") else { return say(["ok": false, "error": "NameError: nope\napp/screens/mailbox_screen.rb:3"]) }
            return say(["ok": true, "out": out, "notice": "", "error": ""])
        }, listens: false)
    }

    private func host(_ engine: Engine) -> AppHost {
        let host = AppHost(engine: engine, root: mailbox, store: { _ in AppHost.Store(database: self.folder + "/app.sqlite3", endpoint: "http://example.test/ir") },
                           exchange: { Development.offline ? Transport.offline : $0.hasPrefix("GET") ? "200\n" : "500\n" }, clock: clock, reachability: network)
        host.start()
        host.settle()
        clock.fire()
        host.settle()
        return host
    }

    private func sent(_ entry: String) -> Int { state.sent(entry) }

    func testWithNoAnswerTheLibraryIsBootedAndHasEveryCall() {
        for engine in [engine(found: false), engine(looks: false), engine(server: "https://shop.example.com/instant_record")] {
            library.calls = []
            XCTAssertTrue(engine.boot(database: folder + "/app.sqlite3"))
            XCTAssertFalse(engine.developing)
            _ = engine.call("render", "{\"screen\":\"mailbox\",\"params\":{}}")
            XCTAssertTrue(engine.open(database: folder + "/other.sqlite3"))
            XCTAssertEqual(["boot", "render", "open"], library.calls.map { String($0.prefix { $0 != " " }) })
        }
        XCTAssertEqual([], state.allPosts())
    }

    func testTheLibrarysPagesAreLentWhileItDrawsAndTheEnginesNever() async throws {
        let database = folder + "/app.sqlite3"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: database, contents: Data("x".utf8))

        library.lends = FakePages()
        let drawn = host(engine(found: false))
        let lent = await ask(drawn)
        XCTAssertTrue(lent, "a debug build the library draws shares the phone's database, as a release build does")
        XCTAssertEqual([database], library.lent)

        library.lent = []
        let developed = host(engine())
        let kept = await ask(developed)
        XCTAssertFalse(kept, "the engine's rows are in a database on the Mac")
        XCTAssertEqual([], library.lent)

        state.fail("boot", with: .answered(403, Data()))
        let left = await ask(host(engine()))
        XCTAssertTrue(left, "one that could not be booted leaves the library")
    }

    private func ask(_ host: AppHost) async -> Bool {
        await withCheckedContinuation { done in host.lender.open { done.resume(returning: $0.status == 200) } }
    }

    private final class FakePages: EnginePages {
        func begin() -> (size: Int, count: Int, version: Int)? { (16, 1, 1) }
        func read(first: Int, count: Int) -> Data? { nil }
        func commit(_ numbers: [UInt32], _ data: Data, count: Int) -> Bool { false }
        func rollback() {}
        func copy(to path: String) -> Bool { false }
        func close() {}
    }

    func testOneThatCannotBeBootedLeavesTheLibrary() {
        state.fail("boot", with: .answered(403, Data()))
        let engine = engine()
        XCTAssertTrue(engine.boot(database: folder + "/app.sqlite3"))
        XCTAssertFalse(engine.developing)
        XCTAssertEqual(1, library.calls.count)
    }

    func testOneWithNoDatabaseForTheAppLeavesTheLibraryAndOneThatDoesNotLoadDoesNot() {
        for (reads, develops) in [("none", false), ("", true)] {
            state.fail("boot", with: .answered(200, try! JSONSerialization.data(withJSONObject: ["ok": false, "reads": reads, "error": "No db/schema.rb"])))
            let engine = engine()
            _ = engine.boot(database: folder + "/app.sqlite3")
            XCTAssertEqual(develops, engine.developing)
        }
    }

    func testItAnswersInTheLibrarysPlaceAndIsGivenWhatTheHostFetched() {
        let host = host(engine(wants: ["GET http://example.test/ir/events?after=7&window=0\n", "GET http://example.test/ir/unfetched\n"]))

        XCTAssertEqual(["m2", "m1"], host.screens[mailbox]?.children.map(\.id))
        XCTAssertEqual([], library.calls)
        XCTAssertEqual(["/answer 200", "/answer 0"], state.allPosts().filter { $0.hasPrefix("/answer") }, "only what was fetched is answered")
        XCTAssertNil(host.trouble)
    }

    func testASaveDrawsAgainAndKeepsThePlaceTheSheetAndWhatIsTyped() {
        let engine = engine()
        let host = host(engine)
        host.path = [thread]
        host.sheet = Route("compose")
        host.typed[thread] = ["body": "half"]
        host.settle()
        mac.rows = ["m9"]

        engine.heard(.redraw(4))
        host.settle()
        host.settle()

        XCTAssertEqual(["m9"], host.screens[mailbox]?.children.map(\.id))
        XCTAssertEqual([[thread], [Route("compose")]], [host.path, [host.sheet!]])
        XCTAssertEqual(["body": "half"], host.typed[thread])
        let drawn = expectation(description: "it says that it is on the screen")
        let state = self.state
        DispatchQueue.global().async { while state.sent("/drawn") == 0 { usleep(1000) }; drawn.fulfill() }
        wait(for: [drawn], timeout: 5)
    }

    func testAMistakeIsShownOverTheScreenAndGoesWithTheNextGoodSave() {
        let engine = engine()
        let host = host(engine)
        mac.raises = ["render"]
        engine.heard(.redraw(1))
        host.settle()
        host.settle()

        XCTAssertEqual("NameError: nope\napp/screens/mailbox_screen.rb:3", host.trouble)
        XCTAssertEqual(["m2", "m1"], host.screens[mailbox]?.children.map(\.id), "the screen that could be drawn is still there")
        XCTAssertEqual("", host.status.error)

        mac.raises = []
        engine.heard(.redraw(2))
        host.settle()
        host.settle()
        XCTAssertNil(host.trouble)
    }

    func testOfflineIsSaidAndEverythingFailsUntilItIsOver() {
        let engine = engine()
        let host = host(engine)
        engine.heard(.offline(true))
        host.settle()
        clock.fire()
        host.settle()

        XCTAssertTrue(host.status.offline)
        XCTAssertEqual(Transport.offline, Transport().exchange("GET http://127.0.0.1:9/x\n"))
        XCTAssertNil(Transport().request("GET http://127.0.0.1:9/events\n"), "the stream asks for nothing")
        XCTAssertNil(Transport().download("http://127.0.0.1:9/shell"))

        engine.heard(.offline(false))
        host.settle()
        clock.fire()
        host.settle()
        XCTAssertFalse(host.status.offline)
    }

    func testFilesAreNotSentWhileOffline() async {
        Development.offline = true
        do {
            _ = try await TransportFileHTTPClient().send( URLRequest(url: URL(string: "http://127.0.0.1:9/x")!))
            XCTFail("it was sent")
        } catch { XCTAssertEqual(.notConnectedToInternet, (error as? URLError)?.code) }
    }

    func testAnEngineStartedAgainIsFoundAgainAndACallThatMayHaveRunIsNotRunTwice() {
        let engine = engine()
        XCTAssertTrue(engine.boot(database: folder + "/app.sqlite3"))
        let action = "{\"screen\":\"mailbox\",\"params\":{},\"action\":\"archive\",\"args\":{}}"

        // Nothing was there to take it: it was not run.
        state.fail("action", with: .refused)
        XCTAssertNotNil(engine.call("action", action))
        XCTAssertEqual([2, 2], [sent("action"), sent("boot")])
        // It was taken, and no answer came.
        state.fail("action", with: .lost)
        XCTAssertNil(engine.call("action", action))
        XCTAssertEqual(3, sent("action"))
        XCTAssertEqual(DevelopmentEngine.gone, engine.error())
        state.fail("render", with: .lost)
        XCTAssertNotNil(engine.call("render", "{\"screen\":\"mailbox\",\"params\":{}}"))

        XCTAssertFalse(DevelopmentEngine.repeatable("request", "POST /x HTTP/1.1\r\n\r\n"))
        XCTAssertFalse(DevelopmentEngine.repeatable("request", "PATCH /x HTTP/1.1\r\n\r\n"))
        XCTAssertFalse(DevelopmentEngine.repeatable("request", "DELETE /x HTTP/1.1\r\n\r\n"))
        XCTAssertTrue(DevelopmentEngine.repeatable("request", "GET /x HTTP/1.1\r\n\r\n"))
        XCTAssertTrue(DevelopmentEngine.repeatable("request", "HEAD /x HTTP/1.1\r\n\r\n"))
        XCTAssertFalse(DevelopmentEngine.repeatable("notices", "{\"action\":\"fork\",\"id\":\"1\"}"))
        XCTAssertFalse(DevelopmentEngine.repeatable("notices", "not-json"))
        XCTAssertTrue(DevelopmentEngine.repeatable("notices", "{\"action\":\"list\"}"))
    }

    func testAReplicaIsNamedByTheFileItStandsFor() throws {
        let path = folder + "/deep/app.sqlite3"
        let name = DevelopmentEngine.replica(of: path)

        XCTAssertEqual(name, DevelopmentEngine.replica(of: path))
        XCTAssertEqual(0, try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int, "an empty file is a new database to the library")
        XCTAssertNotEqual(name, DevelopmentEngine.replica(of: folder + "/other.sqlite3"))
        try FileManager.default.removeItem(atPath: path)
        XCTAssertNotEqual(name, DevelopmentEngine.replica(of: path), "what was deleted is another's")
        XCTAssertNotNil(name.range(of: "^[A-Za-z0-9-]{1,120}$", options: .regularExpression))
    }

    func testNewsAreReadAndABeatIsNone() {
        XCTAssertEqual(.redraw(3), DevelopmentEngine.news("data: {\"type\":\"redraw\",\"number\":3}"))
        XCTAssertEqual(.redraw(4), DevelopmentEngine.news("data:{\"type\":\"redraw\",\"number\":4}\r"))
        XCTAssertEqual(.offline(true), DevelopmentEngine.news("data: {\"type\":\"hello\",\"offline\":true}"))
        XCTAssertEqual(.offline(false), DevelopmentEngine.news("data: {\"type\":\"offline\",\"on\":false}"))
        XCTAssertNil(DevelopmentEngine.news("data: {\"type\":\"redraw\",\"number\":true}"))
        XCTAssertNil(DevelopmentEngine.news(":"))
        XCTAssertNil(DevelopmentEngine.news("data: {"))
        XCTAssertTrue(DevelopmentEngine.loopback("http://[::1]:3000/x"))
        XCTAssertTrue(DevelopmentEngine.loopback("https://localhost:3000/x"))
        XCTAssertFalse(DevelopmentEngine.loopback("http://localhost.evil.test/x"))
        XCTAssertFalse(DevelopmentEngine.loopback("file://localhost/etc/passwd"))
        XCTAssertFalse(DevelopmentEngine.loopback("ftp://127.0.0.1/x"))
        XCTAssertTrue(DevelopmentEngine.localEngine("http://127.0.0.1:4567"))
        XCTAssertFalse(DevelopmentEngine.localEngine("http://127.0.0.1:80@evil.test"))
        XCTAssertFalse(DevelopmentEngine.localEngine("http://user@127.0.0.1:4567"))
        XCTAssertFalse(DevelopmentEngine.localEngine("http://user:pass@127.0.0.1:4567"))
        XCTAssertFalse(DevelopmentEngine.localEngine("http://:pass@127.0.0.1:4567"))
        XCTAssertFalse(DevelopmentEngine.localEngine("https://127.0.0.1:4567"))
        XCTAssertFalse(DevelopmentEngine.localEngine("http://127.0.0.1"))
        XCTAssertFalse(DevelopmentEngine.localEngine("http://evil.test:4567"))
    }

    func testStoppingListenerPreventsReconnectFindAfterCancellation() async throws {
        let delay: UInt64 = 150_000_000
        let state = OSAllocatedUnfairLock(initialState: (finds: 0, lost: 0, allowFind: true))
        let engine = DevelopmentEngine(
            server: "http://localhost:3000/instant_record",
            library: library,
            looks: true,
            find: { _ in
                let shouldReturn = state.withLock { current -> Bool in
                    current.finds += 1
                    return current.allowFind
                }
                return shouldReturn ? .init(url: "http://127.0.0.1:1", key: "k") : nil
            },
            post: { _, _, _ in
                .answered(200, try! JSONSerialization.data(withJSONObject: ["ok": true, "out": "", "notice": "", "error": ""]))
            },
            listens: true,
            reconnectDelay: delay
        )
        engine.heard = { news in
            if news == .lost { state.withLock { $0.lost += 1 } }
        }

        XCTAssertTrue(engine.boot(database: folder + "/listen.sqlite3"))
        XCTAssertTrue(engine.developing)
        for _ in 0..<80 {
            if state.withLock({ $0.lost }) > 0 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertGreaterThan(state.withLock { $0.lost }, 0, "listener should enter reconnect backoff after initial disconnect")
        XCTAssertEqual(state.withLock { $0.finds }, 1)

        state.withLock { $0.allowFind = false }
        XCTAssertTrue(engine.boot(database: folder + "/listen.sqlite3"))
        XCTAssertFalse(engine.developing, "fallback boot must clear stale link")
        let findsAfterFallback = state.withLock { $0.finds }
        try await Task.sleep(nanoseconds: delay + 150_000_000)
        XCTAssertEqual(state.withLock { $0.finds }, findsAfterFallback, "cancelled listener must not invoke findAgain")

        let deinitState = OSAllocatedUnfairLock(initialState: (finds: 0, lost: 0))
        weak var weakEngine: DevelopmentEngine?
        do {
            let transient = DevelopmentEngine(
                server: "http://localhost:3000/instant_record",
                library: library,
                looks: true,
                find: { _ in
                    deinitState.withLock { $0.finds += 1 }
                    return .init(url: "http://127.0.0.1:1", key: "k")
                },
                post: { _, _, _ in
                    .answered(200, try! JSONSerialization.data(withJSONObject: ["ok": true, "out": "", "notice": "", "error": ""]))
                },
                listens: true,
                reconnectDelay: delay
            )
            transient.heard = { news in
                if news == .lost { deinitState.withLock { $0.lost += 1 } }
            }
            weakEngine = transient
            XCTAssertTrue(transient.boot(database: folder + "/deinit.sqlite3"))
            for _ in 0..<80 {
                if deinitState.withLock({ $0.lost }) > 0 { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertGreaterThan(deinitState.withLock { $0.lost }, 0)
        }
        XCTAssertNil(weakEngine, "listener task must not retain DevelopmentEngine")
        try await Task.sleep(nanoseconds: delay + 150_000_000)
        XCTAssertEqual(deinitState.withLock { $0.finds }, 1, "deallocated engine must cancel listener before reconnect")
    }

    func testCarryTransfersReplicaMarkerAndSkipsMissingOrInvalidSource() throws {
        let old = folder + "/old.sqlite3"
        let replacement = folder + "/new.sqlite3"
        let name = DevelopmentEngine.replica(of: old)
        FileManager.default.createFile(atPath: replacement, contents: nil)
        DevelopmentEngine.carry(from: old, to: replacement)
        XCTAssertEqual(name, DevelopmentEngine.replica(of: replacement))

        let untouched = folder + "/untouched.sqlite3"
        FileManager.default.createFile(atPath: untouched, contents: nil)
        DevelopmentEngine.carry(from: folder + "/missing.sqlite3", to: untouched)
        var room = [UInt8](repeating: 0, count: 64)
        XCTAssertEqual(getxattr(untouched, DevelopmentEngine.marker, &room, room.count, 0, 0), -1)

        let corrupt = folder + "/corrupt.sqlite3"
        let dest = folder + "/dest.sqlite3"
        let payload = Data("existing-sqlite-bytes".utf8)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: corrupt, contents: payload)
        FileManager.default.createFile(atPath: dest, contents: nil)
        let bad = "not-a-uuid"
        _ = bad.withCString { setxattr(corrupt, DevelopmentEngine.marker, $0, strlen($0), 0, 0) }
        DevelopmentEngine.carry(from: corrupt, to: dest)
        XCTAssertEqual(getxattr(dest, DevelopmentEngine.marker, &room, room.count, 0, 0), -1)

        let recovered = DevelopmentEngine.replica(of: corrupt)
        XCTAssertEqual(recovered, DevelopmentEngine.replica(of: corrupt))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: corrupt)), payload)

        let existing = folder + "/existing.sqlite3"
        FileManager.default.createFile(atPath: existing, contents: payload)
        _ = setxattr(existing, DevelopmentEngine.marker, "", 0, 0, 0)
        let assigned = DevelopmentEngine.replica(of: existing)
        XCTAssertEqual(assigned, DevelopmentEngine.replica(of: existing))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: existing)), payload)
    }

    func testAskBoundsInfiniteAnswerExchangeLoopWithoutRestarting() {
        let counts = OSAllocatedUnfairLock(initialState: (boots: 0, answers: 0))
        let engine = DevelopmentEngine(
            server: "http://localhost:3000/instant_record",
            library: library,
            looks: true,
            find: { _ in .init(url: "http://127.0.0.1:1", key: "k") },
            post: { _, path, data in
                let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                let entry = body["entry"] as? String ?? path
                func say(_ object: [String: Any]) -> DevelopmentEngine.Sent { .answered(200, try! JSONSerialization.data(withJSONObject: object)) }
                if entry == "boot" {
                    counts.withLock { $0.boots += 1 }
                    return say(["ok": true, "out": "", "notice": "", "error": ""])
                }
                if entry == "/answer" {
                    counts.withLock { $0.answers += 1 }
                }
                return say(["call": "c-loop", "number": 1, "wants": "GET http://example.test/x\n"])
            },
            listens: false,
            maxExchanges: 3
        )
        engine.onExchange { _ in "200\n" }
        XCTAssertTrue(engine.boot(database: folder + "/loop.sqlite3"))
        XCTAssertNil(engine.call("sync", "{}"))
        let recorded = counts.withLock { $0 }
        XCTAssertEqual(recorded.answers, 3, "exchange loop must stop at maxExchanges")
        XCTAssertEqual(recorded.boots, 1, "exceeding exchange cap must not trigger restart")
        XCTAssertFalse(engine.error().isEmpty)
    }

    func testAskSnapshotsLinkAcrossAnswerExchangesDuringConcurrentReconnect() {
        let link1 = DevelopmentEngine.Link(url: "http://127.0.0.1:1", key: "k1")
        let link2 = DevelopmentEngine.Link(url: "http://127.0.0.1:2", key: "k2")
        let state = OSAllocatedUnfairLock(initialState: (finds: 0, callLinks: [DevelopmentEngine.Link](), answerLinks: [DevelopmentEngine.Link]()))
        let syncStarted = DispatchSemaphore(value: 0)
        let swapped = DispatchSemaphore(value: 0)
        let engine = DevelopmentEngine(
            server: "http://localhost:3000/instant_record",
            library: library,
            looks: true,
            find: { _ in
                let count = state.withLock { current -> Int in
                    current.finds += 1
                    return current.finds
                }
                if count == 1 { return link1 }
                if count == 2 {
                    _ = syncStarted.wait(timeout: .now() + 3)
                    return link2
                }
                if count == 3 { swapped.signal() }
                return link2
            },
            post: { link, path, data in
                let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                let entry = body["entry"] as? String ?? path
                func say(_ object: [String: Any]) -> DevelopmentEngine.Sent { .answered(200, try! JSONSerialization.data(withJSONObject: object)) }
                if entry == "boot" { return say(["ok": true, "out": "", "notice": "", "error": ""]) }
                if entry == "sync" {
                    state.withLock { $0.callLinks.append(link) }
                    syncStarted.signal()
                    return say(["call": "c-1", "number": 1, "wants": "GET http://example.test/x\n"])
                }
                if entry == "render" {
                    state.withLock { $0.callLinks.append(link) }
                    return say(["ok": true, "out": "rendered", "notice": "", "error": ""])
                }
                if path == "/answer" {
                    state.withLock { $0.answerLinks.append(link) }
                    return say(["ok": true, "out": "done", "notice": "", "error": ""])
                }
                return say(["ok": true, "out": "", "notice": "", "error": ""])
            },
            listens: true,
            reconnectDelay: 20_000_000
        )
        engine.onExchange { _ in
            XCTAssertEqual(swapped.wait(timeout: .now() + 3), .success, "listener must finish storing link2 before /answer")
            return "200\n"
        }
        XCTAssertTrue(engine.boot(database: folder + "/snapshot.sqlite3"))
        XCTAssertEqual(engine.call("sync", "{}"), "done")
        XCTAssertEqual(engine.call("render", "{}"), "rendered")
        let snapshot = state.withLock { $0 }
        XCTAssertGreaterThanOrEqual(snapshot.finds, 3, "listener should have reconnected and observed link2")
        XCTAssertEqual(snapshot.callLinks, [link1, link2], "subsequent call must use updated link2")
        XCTAssertEqual(snapshot.answerLinks, [link1], "/answer must use the same link snapshotted for /call")
    }

    func testAskDoesNotRestartNonRepeatableCallAfterExchangeBeganOnUnknownReads() {
        let counts = OSAllocatedUnfairLock(initialState: (boots: 0, actions: 0, answers: 0))
        let engine = DevelopmentEngine(
            server: "http://localhost:3000/instant_record",
            library: library,
            looks: true,
            find: { _ in .init(url: "http://127.0.0.1:1", key: "k") },
            post: { _, path, data in
                let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                let entry = body["entry"] as? String ?? path
                func say(_ object: [String: Any]) -> DevelopmentEngine.Sent { .answered(200, try! JSONSerialization.data(withJSONObject: object)) }
                if entry == "boot" {
                    counts.withLock { $0.boots += 1 }
                    return say(["ok": true, "out": "", "notice": "", "error": ""])
                }
                if entry == "action" {
                    counts.withLock { $0.actions += 1 }
                    return say(["call": "c-action", "number": 1, "wants": "GET http://example.test/x\n"])
                }
                if path == "/answer" {
                    counts.withLock { $0.answers += 1 }
                    return say(["ok": false, "reads": "unknown", "error": ""])
                }
                return say(["ok": true, "out": "", "notice": "", "error": ""])
            },
            listens: false
        )
        engine.onExchange { _ in "200\n" }
        XCTAssertTrue(engine.boot(database: folder + "/nonrepeatable.sqlite3"))
        XCTAssertNil(engine.call("action", "{}"))
        let recorded = counts.withLock { $0 }
        XCTAssertEqual(recorded.boots, 1, "non-repeatable call after /answer exchange must not restart")
        XCTAssertEqual(recorded.actions, 1)
        XCTAssertEqual(recorded.answers, 1)
        XCTAssertEqual(engine.error(), DevelopmentEngine.gone)
    }

    func testAskRestartsOnUnknownReadsBeforeExchangeAndForRepeatableCalls() {
        // 1. Non-repeatable "action" returning reads == "unknown" on initial /call (!began) restarts and succeeds.
        let initialCounts = OSAllocatedUnfairLock(initialState: (boots: 0, actions: 0))
        let initialEngine = DevelopmentEngine(
            server: "http://localhost:3000/instant_record",
            library: library,
            looks: true,
            find: { _ in .init(url: "http://127.0.0.1:1", key: "k") },
            post: { _, path, data in
                let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                let entry = body["entry"] as? String ?? path
                func say(_ object: [String: Any]) -> DevelopmentEngine.Sent { .answered(200, try! JSONSerialization.data(withJSONObject: object)) }
                if entry == "boot" {
                    initialCounts.withLock { $0.boots += 1 }
                    return say(["ok": true, "out": "", "notice": "", "error": ""])
                }
                if entry == "action" {
                    let attempt = initialCounts.withLock { state -> Int in
                        state.actions += 1
                        return state.actions
                    }
                    if attempt == 1 { return say(["ok": false, "reads": "unknown", "error": ""]) }
                    return say(["ok": true, "out": "action-ok", "notice": "", "error": ""])
                }
                return say(["ok": true, "out": "", "notice": "", "error": ""])
            },
            listens: false
        )
        XCTAssertTrue(initialEngine.boot(database: folder + "/unknown-initial.sqlite3"))
        XCTAssertEqual(initialEngine.call("action", "{}"), "action-ok")
        let initialRecorded = initialCounts.withLock { $0 }
        XCTAssertEqual(initialRecorded.boots, 2, "initial /call reads == unknown must trigger restart even for non-repeatable calls")
        XCTAssertEqual(initialRecorded.actions, 2)

        // 2. Repeatable "sync" returning reads == "unknown" on /answer (began && repeatable) restarts and succeeds.
        let repeatableCounts = OSAllocatedUnfairLock(initialState: (boots: 0, syncs: 0, answers: 0))
        let repeatableEngine = DevelopmentEngine(
            server: "http://localhost:3000/instant_record",
            library: library,
            looks: true,
            find: { _ in .init(url: "http://127.0.0.1:1", key: "k") },
            post: { _, path, data in
                let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                let entry = body["entry"] as? String ?? path
                func say(_ object: [String: Any]) -> DevelopmentEngine.Sent { .answered(200, try! JSONSerialization.data(withJSONObject: object)) }
                if entry == "boot" {
                    repeatableCounts.withLock { $0.boots += 1 }
                    return say(["ok": true, "out": "", "notice": "", "error": ""])
                }
                if entry == "sync" {
                    let attempt = repeatableCounts.withLock { state -> Int in
                        state.syncs += 1
                        return state.syncs
                    }
                    if attempt == 1 { return say(["call": "c-sync", "number": 1, "wants": "GET http://example.test/x\n"]) }
                    return say(["ok": true, "out": "sync-ok", "notice": "", "error": ""])
                }
                if path == "/answer" {
                    repeatableCounts.withLock { $0.answers += 1 }
                    return say(["ok": false, "reads": "unknown", "error": ""])
                }
                return say(["ok": true, "out": "", "notice": "", "error": ""])
            },
            listens: false
        )
        repeatableEngine.onExchange { _ in "200\n" }
        XCTAssertTrue(repeatableEngine.boot(database: folder + "/unknown-repeatable.sqlite3"))
        XCTAssertEqual(repeatableEngine.call("sync", "{}"), "sync-ok")
        let repeatableRecorded = repeatableCounts.withLock { $0 }
        XCTAssertEqual(repeatableRecorded.boots, 2, "repeatable /answer reads == unknown must trigger restart")
        XCTAssertEqual(repeatableRecorded.syncs, 2)
        XCTAssertEqual(repeatableRecorded.answers, 1)
    }

    func testDrewSerializesAndCoalescesBurstRedrawNotifications() {
        let firstStarted = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)
        let secondDone = DispatchSemaphore(value: 0)
        let thirdDone = DispatchSemaphore(value: 0)
        let tracker = OSAllocatedUnfairLock(initialState: (inFlight: 0, maxInFlight: 0, redraws: [Int]()))
        let engine = DevelopmentEngine(
            server: "http://localhost:3000/instant_record",
            library: library,
            looks: true,
            find: { _ in .init(url: "http://127.0.0.1:1", key: "k") },
            post: { _, path, data in
                let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                let ok = DevelopmentEngine.Sent.answered(200, try! JSONSerialization.data(withJSONObject: ["ok": true, "out": "", "notice": "", "error": ""]))
                guard path == "/drawn", let number = body["redraw"] as? Int else { return ok }
                let count = tracker.withLock { state -> Int in
                    state.inFlight += 1
                    state.maxInFlight = max(state.maxInFlight, state.inFlight)
                    state.redraws.append(number)
                    return state.redraws.count
                }
                if count == 1 {
                    firstStarted.signal()
                    _ = releaseFirst.wait(timeout: .now() + 3)
                }
                tracker.withLock { $0.inFlight -= 1 }
                if count == 2 { secondDone.signal() }
                if count == 3 { thirdDone.signal() }
                return ok
            },
            listens: false
        )
        XCTAssertTrue(engine.boot(database: folder + "/drew.sqlite3"))
        engine.drew(0)
        engine.drew(-1)
        engine.drew(1)
        XCTAssertEqual(firstStarted.wait(timeout: .now() + 2), .success)
        engine.drew(2)
        engine.drew(5)
        engine.drew(3)
        releaseFirst.signal()
        XCTAssertEqual(secondDone.wait(timeout: .now() + 2), .success)
        // Wait past post's return so drainDraws() exits its loop and resets drawing = false
        // before exercising worker restart with redraw 6.
        Thread.sleep(forTimeInterval: 0.05)
        engine.drew(6)
        XCTAssertEqual(thirdDone.wait(timeout: .now() + 2), .success)
        let finalState = tracker.withLock { $0 }
        XCTAssertEqual(finalState.maxInFlight, 1, "drawn notifications must be serialized")
        XCTAssertEqual(finalState.redraws, [1, 5, 6], "burst redraws must coalesce and worker must restart after draining")
    }

    func testDrewBootResetClearsPendingAndLinkChangeReplacesPending() {
        let link1 = DevelopmentEngine.Link(url: "http://127.0.0.1:11", key: "k1")
        let link2 = DevelopmentEngine.Link(url: "http://127.0.0.1:12", key: "k2")
        let ok = DevelopmentEngine.Sent.answered(200, try! JSONSerialization.data(withJSONObject: ["ok": true, "out": "ok", "notice": "", "error": ""]))

        // 1. boot(database:) falling back to library clears queued pendingDraw while a /drawn POST is in flight.
        let resetFirstStarted = DispatchSemaphore(value: 0)
        let resetReleaseFirst = DispatchSemaphore(value: 0)
        let resetFirstFinished = DispatchSemaphore(value: 0)
        let resetState = OSAllocatedUnfairLock(initialState: (allowDev: true, drawn: [(link: DevelopmentEngine.Link, redraw: Int)]()))
        let resetEngine = DevelopmentEngine(
            server: "http://localhost:3000/instant_record",
            library: library,
            looks: true,
            find: { _ in resetState.withLock { $0.allowDev ? link1 : nil } },
            post: { link, path, data in
                guard path == "/drawn",
                      let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let number = body["redraw"] as? Int else { return ok }
                let count = resetState.withLock { state -> Int in
                    state.drawn.append((link, number))
                    return state.drawn.count
                }
                if count == 1 {
                    resetFirstStarted.signal()
                    _ = resetReleaseFirst.wait(timeout: .now() + 3)
                    resetFirstFinished.signal()
                }
                return ok
            },
            listens: false
        )
        XCTAssertTrue(resetEngine.boot(database: folder + "/drew-reset.sqlite3"))
        XCTAssertTrue(resetEngine.developing)
        resetEngine.drew(1)
        XCTAssertEqual(resetFirstStarted.wait(timeout: .now() + 2), .success)
        resetEngine.drew(5)
        resetState.withLock { $0.allowDev = false }
        XCTAssertTrue(resetEngine.boot(database: folder + "/drew-reset.sqlite3"))
        XCTAssertFalse(resetEngine.developing)
        resetReleaseFirst.signal()
        XCTAssertEqual(resetFirstFinished.wait(timeout: .now() + 2), .success)
        Thread.sleep(forTimeInterval: 0.05)
        let resetDrawn = resetState.withLock { $0.drawn }
        XCTAssertEqual(resetDrawn.count, 1, "boot fallback must discard pendingDraw queued before fallback")
        XCTAssertEqual(resetDrawn.first?.link, link1)
        XCTAssertEqual(resetDrawn.first?.redraw, 1)

        // 2. Link change while a /drawn POST is in flight replaces pendingDraw instead of coalescing across links.
        let changeFirstStarted = DispatchSemaphore(value: 0)
        let changeReleaseFirst = DispatchSemaphore(value: 0)
        let changeSecondDone = DispatchSemaphore(value: 0)
        let changeState = OSAllocatedUnfairLock(initialState: (activeLink: link1, refuseLink1Call: false, drawn: [(link: DevelopmentEngine.Link, redraw: Int)]()))
        let changeEngine = DevelopmentEngine(
            server: "http://localhost:3000/instant_record",
            library: library,
            looks: true,
            find: { _ in changeState.withLock { $0.activeLink } },
            post: { link, path, data in
                if path == "/drawn",
                   let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let number = body["redraw"] as? Int {
                    let count = changeState.withLock { state -> Int in
                        state.drawn.append((link, number))
                        return state.drawn.count
                    }
                    if count == 1 {
                        changeFirstStarted.signal()
                        _ = changeReleaseFirst.wait(timeout: .now() + 3)
                    } else if count == 2 {
                        changeSecondDone.signal()
                    }
                    return ok
                }
                if path == "/call", link == link1, changeState.withLock({ $0.refuseLink1Call }) {
                    return .refused
                }
                return ok
            },
            listens: false
        )
        XCTAssertTrue(changeEngine.boot(database: folder + "/drew-change.sqlite3"))
        changeEngine.drew(1)
        XCTAssertEqual(changeFirstStarted.wait(timeout: .now() + 2), .success)
        changeEngine.drew(10)
        changeState.withLock {
            $0.activeLink = link2
            $0.refuseLink1Call = true
        }
        XCTAssertEqual(changeEngine.call("sync", "{}"), "ok", "restart should move kept to link2")
        changeEngine.drew(2)
        changeReleaseFirst.signal()
        XCTAssertEqual(changeSecondDone.wait(timeout: .now() + 2), .success)
        let changeDrawn = changeState.withLock { $0.drawn }
        XCTAssertEqual(changeDrawn.count, 2)
        XCTAssertEqual(changeDrawn.map(\.link), [link1, link2])
        XCTAssertEqual(changeDrawn.map(\.redraw), [1, 2], "new link redraw must replace old link's higher pending counter")

        // 3. Link change without a new drew() discards pendingDraw queued for the superseded link.
        let dropFirstStarted = DispatchSemaphore(value: 0)
        let dropReleaseFirst = DispatchSemaphore(value: 0)
        let dropFirstFinished = DispatchSemaphore(value: 0)
        let dropState = OSAllocatedUnfairLock(initialState: (activeLink: link1, refuseLink1Call: false, drawn: [(link: DevelopmentEngine.Link, redraw: Int)]()))
        let dropEngine = DevelopmentEngine(
            server: "http://localhost:3000/instant_record",
            library: library,
            looks: true,
            find: { _ in dropState.withLock { $0.activeLink } },
            post: { link, path, data in
                if path == "/drawn",
                   let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let number = body["redraw"] as? Int {
                    let count = dropState.withLock { state -> Int in
                        state.drawn.append((link, number))
                        return state.drawn.count
                    }
                    if count == 1 {
                        dropFirstStarted.signal()
                        _ = dropReleaseFirst.wait(timeout: .now() + 3)
                        dropFirstFinished.signal()
                    }
                    return ok
                }
                if path == "/call", link == link1, dropState.withLock({ $0.refuseLink1Call }) {
                    return .refused
                }
                return ok
            },
            listens: false
        )
        XCTAssertTrue(dropEngine.boot(database: folder + "/drew-drop.sqlite3"))
        dropEngine.drew(1)
        XCTAssertEqual(dropFirstStarted.wait(timeout: .now() + 2), .success)
        dropEngine.drew(10)
        dropState.withLock {
            $0.activeLink = link2
            $0.refuseLink1Call = true
        }
        XCTAssertEqual(dropEngine.call("sync", "{}"), "ok", "restart should move kept to link2")
        dropReleaseFirst.signal()
        XCTAssertEqual(dropFirstFinished.wait(timeout: .now() + 2), .success)
        Thread.sleep(forTimeInterval: 0.05)
        let dropDrawn = dropState.withLock { $0.drawn }
        XCTAssertEqual(dropDrawn.count, 1, "drainDraws must discard pendingDraw queued for a superseded link")
        XCTAssertEqual(dropDrawn.first?.link, link1)
        XCTAssertEqual(dropDrawn.first?.redraw, 1)
    }

    func testLocalEngineAndReadLinkRejectInvalidURLsAndUnsafeFiles() throws {
        XCTAssertTrue(DevelopmentEngine.localEngine("HTTP://127.0.0.1:4567"))
        XCTAssertTrue(DevelopmentEngine.localEngine("Http://127.0.0.1:1"))
        XCTAssertFalse(DevelopmentEngine.localEngine("http://127.0.0.1:0"))
        XCTAssertFalse(DevelopmentEngine.localEngine("http://127.0.0.1:65536"))
        XCTAssertFalse(DevelopmentEngine.localEngine("http://127.0.0.1:4567/"))
        XCTAssertFalse(DevelopmentEngine.localEngine("http://127.0.0.1:4567/extra"))
        XCTAssertFalse(DevelopmentEngine.localEngine("http://127.0.0.1:4567?a=1"))
        XCTAssertFalse(DevelopmentEngine.localEngine("http://127.0.0.1:4567?"))
        XCTAssertFalse(DevelopmentEngine.localEngine("http://127.0.0.1:4567#frag"))
        XCTAssertFalse(DevelopmentEngine.localEngine("http://127.0.0.1:4567#"))

        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

        let validPath = folder + "/engine.json"
        try Data(#"{"url":"HTTP://127.0.0.1:4567","key":"secret"}"#.utf8).write(to: URL(fileURLWithPath: validPath))
        XCTAssertEqual(DevelopmentEngine.readLink(at: validPath), .init(url: "HTTP://127.0.0.1:4567", key: "secret"))

        let multiChunkKey = String(repeating: "k", count: 6000)
        let multiChunkPath = folder + "/multi-chunk.json"
        try Data("{\"url\":\"HTTP://127.0.0.1:4567\",\"key\":\"\(multiChunkKey)\"}".utf8).write(to: URL(fileURLWithPath: multiChunkPath))
        XCTAssertEqual(DevelopmentEngine.readLink(at: multiChunkPath), .init(url: "HTTP://127.0.0.1:4567", key: multiChunkKey))

        let emptyKeyPath = folder + "/empty-key.json"
        try Data(#"{"url":"http://127.0.0.1:4567","key":""}"#.utf8).write(to: URL(fileURLWithPath: emptyKeyPath))
        XCTAssertNil(DevelopmentEngine.readLink(at: emptyKeyPath))

        let oversizedPath = folder + "/huge.json"
        let prefix = "{\"url\":\"http://127.0.0.1:4567\",\"key\":\""
        let suffix = "\"}"
        let padding = String(repeating: "a", count: DevelopmentEngine.maxLinkFileBytes - prefix.utf8.count - suffix.utf8.count + 1)
        let oversizedData = Data((prefix + padding + suffix).utf8)
        XCTAssertEqual(oversizedData.count, DevelopmentEngine.maxLinkFileBytes + 1)
        try oversizedData.write(to: URL(fileURLWithPath: oversizedPath))
        XCTAssertNil(DevelopmentEngine.readLink(at: oversizedPath))

        XCTAssertNil(DevelopmentEngine.readLink(at: folder))

        let symlinkPath = folder + "/link.json"
        try FileManager.default.createSymbolicLink(atPath: symlinkPath, withDestinationPath: validPath)
        XCTAssertNil(DevelopmentEngine.readLink(at: symlinkPath))

        let fifoPath = folder + "/dev.fifo"
        XCTAssertEqual(mkfifo(fifoPath, 0o600), 0)
        XCTAssertNil(DevelopmentEngine.readLink(at: fifoPath))
    }

    func testReplicaSerializesConcurrentCreationAndReportsPersistenceFailure() throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let dbPath = folder + "/concurrent.sqlite3"
        let results = OSAllocatedUnfairLock(initialState: [String]())
        DispatchQueue.concurrentPerform(iterations: 16) { _ in
            let name = DevelopmentEngine.replica(of: dbPath)
            results.withLock { $0.append(name) }
        }
        let names = results.withLock { $0 }
        XCTAssertEqual(names.count, 16)
        XCTAssertEqual(Set(names).count, 1, "concurrent replica(of:) calls must agree on one UUID")

        let firstFallback = DevelopmentEngine.replica(of: folder)
        let secondFallback = DevelopmentEngine.replica(of: folder)
        XCTAssertFalse(firstFallback.isEmpty)
        XCTAssertFalse(secondFallback.isEmpty)
        XCTAssertNotEqual(firstFallback, secondFallback, "unpersistable replica path must fall back to fresh UUIDs")
        XCTAssertEqual(getxattr(folder, DevelopmentEngine.marker, nil, 0, 0, 0), -1)
    }

    func testStaleFindAgainDoesNotOverwriteFallbackOrNewerBootLink() async throws {
        let initialLink = DevelopmentEngine.Link(url: "http://127.0.0.1:1", key: "k1")
        let staleLink = DevelopmentEngine.Link(url: "http://127.0.0.1:2", key: "stale")
        let newerLink = DevelopmentEngine.Link(url: "http://127.0.0.1:3", key: "newer")

        // 1. Stale findAgain returning after boot falls back to the compiled library.
        let fallbackFindEntered = DispatchSemaphore(value: 0)
        let fallbackFindRelease = DispatchSemaphore(value: 0)
        let fallbackState = OSAllocatedUnfairLock(initialState: (finds: 0, fallback: false))
        let fallbackEngine = DevelopmentEngine(
            server: "http://localhost:3000/instant_record",
            library: library,
            looks: true,
            find: { _ in
                let (callNumber, shouldFallback) = fallbackState.withLock { current -> (Int, Bool) in
                    current.finds += 1
                    return (current.finds, current.fallback)
                }
                if callNumber == 1 { return initialLink }
                if callNumber == 2 {
                    fallbackFindEntered.signal()
                    _ = fallbackFindRelease.wait(timeout: .now() + 3)
                    return staleLink
                }
                return shouldFallback ? nil : initialLink
            },
            post: { _, _, _ in
                .answered(200, try! JSONSerialization.data(withJSONObject: ["ok": true, "out": "dev", "notice": "", "error": ""]))
            },
            listens: true,
            reconnectDelay: 10_000_000
        )

        XCTAssertTrue(fallbackEngine.boot(database: folder + "/stale-fallback.sqlite3"))
        XCTAssertTrue(fallbackEngine.developing)
        XCTAssertEqual(fallbackFindEntered.wait(timeout: .now() + 3), .success, "listener must enter findAgain")

        library.calls = []
        fallbackState.withLock { $0.fallback = true }
        XCTAssertTrue(fallbackEngine.boot(database: folder + "/stale-fallback.sqlite3"))
        XCTAssertFalse(fallbackEngine.developing)

        fallbackFindRelease.signal()
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertFalse(fallbackEngine.developing, "stale findAgain must not restore developing after library fallback")
        _ = fallbackEngine.call("render", "{\"screen\":\"mailbox\",\"params\":{}}")
        XCTAssertEqual(["boot", "render"], library.calls.map { String($0.prefix { $0 != " " }) })

        // 2. Stale findAgain returning after boot switches onto a newer Link.
        let newerFindEntered = DispatchSemaphore(value: 0)
        let newerFindRelease = DispatchSemaphore(value: 0)
        let newerFindReturned = DispatchSemaphore(value: 0)
        let newerState = OSAllocatedUnfairLock(initialState: (finds: 0, renderLinks: [DevelopmentEngine.Link]()))
        let newerEngine = DevelopmentEngine(
            server: "http://localhost:3000/instant_record",
            library: library,
            looks: true,
            find: { _ in
                let callNumber = newerState.withLock { current -> Int in
                    current.finds += 1
                    return current.finds
                }
                if callNumber == 1 { return initialLink }
                if callNumber == 2 {
                    newerFindEntered.signal()
                    _ = newerFindRelease.wait(timeout: .now() + 3)
                    defer { newerFindReturned.signal() }
                    return staleLink
                }
                if callNumber == 3 { return newerLink }
                // Subsequent reconnect polls return nil so they cannot mask a stale overwrite.
                return nil
            },
            post: { link, path, data in
                let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                let entry = body["entry"] as? String ?? path
                if entry == "render" {
                    newerState.withLock { $0.renderLinks.append(link) }
                }
                return .answered(200, try! JSONSerialization.data(withJSONObject: ["ok": true, "out": "ok", "notice": "", "error": ""]))
            },
            listens: true,
            reconnectDelay: 10_000_000
        )

        XCTAssertTrue(newerEngine.boot(database: folder + "/stale-newer.sqlite3"))
        XCTAssertEqual(newerFindEntered.wait(timeout: .now() + 3), .success, "listener must enter findAgain")

        XCTAssertTrue(newerEngine.boot(database: folder + "/stale-newer.sqlite3"))
        XCTAssertTrue(newerEngine.developing)

        newerFindRelease.signal()
        XCTAssertEqual(newerFindReturned.wait(timeout: .now() + 3), .success, "stale findAgain closure must return")
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(newerEngine.call("render", "{}"), "ok")
        XCTAssertEqual(newerState.withLock { $0.renderLinks }, [newerLink], "subsequent calls must use only the newer Link")
    }

    func testFindAgainSkipsDispatchWhenAlreadyCancelled() async {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let task = Task<DevelopmentEngine.Link?, Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            return await DevelopmentEngine.findAgain(
                find: { _ in
                    calls.withLock { $0 += 1 }
                    return .init(url: "http://127.0.0.1:42", key: "k")
                },
                server: "http://localhost:3000/instant_record"
            )
        }
        let found = await task.value
        XCTAssertNil(found)
        XCTAssertEqual(calls.withLock { $0 }, 0)
    }

    func testCancellingListenerWhileFindAgainIsBlockedWakesPromptlyAndIgnoresLateLink() async throws {
        // Use a link URL whose `/events` endpoint is nil so `follow` returns without network I/O
        // and `listen()` enters `findAgain` immediately with `reconnectDelay: 0`.
        let initialLink = DevelopmentEngine.Link(url: "http://[invalid", key: "k1")
        let lateLink = DevelopmentEngine.Link(url: "http://127.0.0.1:99", key: "late")
        let ok = DevelopmentEngine.Sent.answered(200, try! JSONSerialization.data(withJSONObject: ["ok": true, "out": "ok", "notice": "", "error": ""]))

        // 1. replaceListener() cancels a blocked findAgain immediately and ignores its late Link.
        let findEntered = DispatchSemaphore(value: 0)
        let findRelease = DispatchSemaphore(value: 0)
        let findReturned = DispatchSemaphore(value: 0)
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let engine = DevelopmentEngine(
            server: "http://localhost:3000/instant_record",
            library: library,
            looks: true,
            find: { _ in
                let call = calls.withLock { count -> Int in
                    count += 1
                    return count
                }
                if call == 1 { return initialLink }
                findEntered.signal()
                _ = findRelease.wait(timeout: .now() + 5)
                defer { findReturned.signal() }
                return lateLink
            },
            post: { _, _, _ in ok },
            listens: true,
            reconnectDelay: 0
        )

        XCTAssertTrue(engine.boot(database: folder + "/cancel-find.sqlite3"))
        XCTAssertEqual(findEntered.wait(timeout: .now() + 3), .success, "listener must enter findAgain")

        let cancelledListener = try XCTUnwrap(engine.replaceListener())
        await cancelledListener.value
        XCTAssertEqual(findReturned.wait(timeout: .now()), .timedOut, "cancelled listener must exit before blocked find(server) unblocks")

        findRelease.signal()
        XCTAssertEqual(findReturned.wait(timeout: .now() + 3), .success, "blocked find(server) closure must finish cleanly")
        XCTAssertEqual(engine.link, initialLink, "late find(server) return must not overwrite kept")

        // 2. deinit cancels a blocked findAgain immediately without retaining DevelopmentEngine.
        let deinitFindEntered = DispatchSemaphore(value: 0)
        let deinitFindRelease = DispatchSemaphore(value: 0)
        let deinitFindReturned = DispatchSemaphore(value: 0)
        let deinitCalls = OSAllocatedUnfairLock(initialState: 0)
        weak var weakEngine: DevelopmentEngine?
        let listenerTask: Task<Void, Never>
        do {
            let transient = DevelopmentEngine(
                server: "http://localhost:3000/instant_record",
                library: library,
                looks: true,
                find: { _ in
                    let call = deinitCalls.withLock { count -> Int in
                        count += 1
                        return count
                    }
                    if call == 1 { return initialLink }
                    deinitFindEntered.signal()
                    _ = deinitFindRelease.wait(timeout: .now() + 5)
                    defer { deinitFindReturned.signal() }
                    return lateLink
                },
                post: { _, _, _ in ok },
                listens: true,
                reconnectDelay: 0
            )
            weakEngine = transient
            XCTAssertTrue(transient.boot(database: folder + "/deinit-find.sqlite3"))
            XCTAssertEqual(deinitFindEntered.wait(timeout: .now() + 3), .success, "transient listener must enter findAgain")
            listenerTask = try XCTUnwrap(transient.currentListener)
        }

        XCTAssertNil(weakEngine, "listener waiting in findAgain must not retain DevelopmentEngine")
        await listenerTask.value
        XCTAssertEqual(deinitFindReturned.wait(timeout: .now()), .timedOut, "deinit must wake findAgain before blocked find(server) unblocks")

        deinitFindRelease.signal()
        XCTAssertEqual(deinitFindReturned.wait(timeout: .now() + 3), .success, "blocked find(server) closure must finish cleanly")
    }

    func testHeardRedrawDoesNotRetainAppHostAcrossDispatchHopsOrAckTimer() {
        // 1. Releasing AppHost while heard(.redraw(_))'s outer main-queue hop is queued must not retain AppHost.
        let outerEngine = engine()
        weak var weakOuterHost: AppHost?
        do {
            let transient = host(outerEngine)
            weakOuterHost = transient
            outerEngine.heard(.redraw(4))
        }
        XCTAssertNil(weakOuterHost, "heard(_:) outer main-queue hop must not retain AppHost")

        // 2. Releasing AppHost while the delayed 1/30s redraw ack timer is armed must not retain AppHost
        //    and must not send a late /drawn acknowledgement after deallocation.
        let ackEngine = engine()
        weak var weakAckHost: AppHost?
        do {
            let transient = host(ackEngine)
            weakAckHost = transient
            let redrawn = expectation(description: "redraw reached inner main-queue completion")
            transient.redrawn = { redrawn.fulfill() }
            ackEngine.heard(.redraw(5))
            wait(for: [redrawn], timeout: 2)
            transient.thread.wait()
            XCTAssertEqual(sent("/drawn"), 0, "redraw ack timer should still be pending when AppHost is released")
        }
        XCTAssertNil(weakAckHost, "heard(_:) redraw ack timer must not retain AppHost")

        let timerElapsed = expectation(description: "delayed redraw ack timer window elapsed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            timerElapsed.fulfill()
        }
        wait(for: [timerElapsed], timeout: 2)
        XCTAssertEqual(sent("/drawn"), 0, "deallocated AppHost must not send a late /drawn acknowledgement")
    }

    private func stubConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DevTransportURLProtocol.self]
        return configuration
    }

    func testMakeSessionCopiesConfigurationAndEnforcesIsolation() {
        let original = URLSessionConfiguration.ephemeral
        original.httpShouldSetCookies = true
        original.httpCookieAcceptPolicy = .always
        original.urlCredentialStorage = .shared
        original.waitsForConnectivity = true
        original.protocolClasses = [DevTransportURLProtocol.self]

        let session = DevelopmentEngine.makeSession(configuration: original)
        defer { session.invalidateAndCancel() }

        XCTAssertFalse(session.configuration.httpShouldSetCookies)
        XCTAssertEqual(session.configuration.httpCookieAcceptPolicy, .never)
        XCTAssertNil(session.configuration.urlCredentialStorage)
        XCTAssertFalse(session.configuration.waitsForConnectivity)
        XCTAssertEqual(session.configuration.protocolClasses?.count, 1)
        XCTAssertTrue(session.configuration.protocolClasses?.first === DevTransportURLProtocol.self)

        XCTAssertTrue(original.httpShouldSetCookies)
        XCTAssertEqual(original.httpCookieAcceptPolicy, .always)
        XCTAssertNotNil(original.urlCredentialStorage)
        XCTAssertTrue(original.waitsForConnectivity)
    }

    func testPostAndSendRefuseRedirectsSoDevKeyNeverLeaksOffOrigin() {
        defer { DevTransportURLProtocol.reset() }
        let link = DevelopmentEngine.Link(url: "http://127.0.0.1:4567", key: "dev-secret-key")
        let redirectTarget = URL(string: "https://attacker.example/steal")!
        let seen = OSAllocatedUnfairLock(initialState: [(url: String, key: String?, dev: String?)]())

        DevTransportURLProtocol.use { request in
            let url = request.url?.absoluteString ?? ""
            seen.withLock {
                $0.append((url, request.value(forHTTPHeaderField: "X-Instant-Record-Key"), request.value(forHTTPHeaderField: "X-Instant-Record-Development")))
            }
            if url == "http://127.0.0.1:4567/call" {
                return .redirect(to: redirectTarget, status: 302)
            }
            return .respond(status: 200, body: Data("leaked".utf8))
        }

        let plainSession = URLSession(configuration: stubConfiguration())
        defer { plainSession.invalidateAndCancel() }
        let controlResult = DevelopmentEngine.post(link, "/call", Data("{}".utf8), session: plainSession)
        XCTAssertEqual(controlResult, .answered(200, Data("leaked".utf8)))
        let controlSeen = seen.withLock { $0 }
        XCTAssertEqual(controlSeen.map(\.url), ["http://127.0.0.1:4567/call", redirectTarget.absoluteString])
        XCTAssertEqual(controlSeen.last?.key, "dev-secret-key", "control must prove plain URLSession leaks X-Instant-Record-Key on 302")

        seen.withLock { $0.removeAll() }
        let hardenedSession = DevelopmentEngine.makeSession(configuration: stubConfiguration())
        defer { hardenedSession.invalidateAndCancel() }
        let hardenedResult = DevelopmentEngine.post(link, "/call", Data("{}".utf8), session: hardenedSession)
        XCTAssertEqual(hardenedResult, .answered(302, Data()))
        let hardenedSeen = seen.withLock { $0 }
        XCTAssertEqual(hardenedSeen.map(\.url), ["http://127.0.0.1:4567/call"])
        XCTAssertEqual(hardenedSeen.first?.key, "dev-secret-key")
        XCTAssertEqual(hardenedSeen.first?.dev, "1")
    }

    func testFollowRefusesRedirectsSoDevKeyNeverLeaksOffOrigin() async {
        defer { DevTransportURLProtocol.reset() }
        let link = DevelopmentEngine.Link(url: "http://127.0.0.1:4567", key: "sse-secret-key")
        let redirectTarget = URL(string: "https://attacker.example/events")!
        let seen = OSAllocatedUnfairLock(initialState: [(url: String, key: String?)]())

        DevTransportURLProtocol.use { request in
            let url = request.url?.absoluteString ?? ""
            seen.withLock {
                $0.append((url, request.value(forHTTPHeaderField: "X-Instant-Record-Key")))
            }
            if url == "http://127.0.0.1:4567/events" {
                return .redirect(to: redirectTarget, status: 302)
            }
            return .stream(status: 200, chunks: [Data("data: {\"type\":\"redraw\",\"number\":7}\n".utf8)], keepOpen: false)
        }

        let plainSession = URLSession(configuration: stubConfiguration())
        defer { plainSession.invalidateAndCancel() }
        let controlNews = OSAllocatedUnfairLock(initialState: [DevelopmentEngine.News]())
        await DevelopmentEngine.follow(link, session: plainSession) { news in
            controlNews.withLock { $0.append(news) }
        }
        let controlSeen = seen.withLock { $0 }
        XCTAssertEqual(controlSeen.map(\.url), ["http://127.0.0.1:4567/events", redirectTarget.absoluteString])
        XCTAssertEqual(controlSeen.last?.key, "sse-secret-key", "control must prove plain URLSession leaks X-Instant-Record-Key on SSE 302")
        XCTAssertEqual(controlNews.withLock { $0 }, [.redraw(7)])

        seen.withLock { $0.removeAll() }
        let hardenedSession = DevelopmentEngine.makeSession(configuration: stubConfiguration())
        defer { hardenedSession.invalidateAndCancel() }
        let hardenedNews = OSAllocatedUnfairLock(initialState: [DevelopmentEngine.News]())
        await DevelopmentEngine.follow(link, session: hardenedSession) { news in
            hardenedNews.withLock { $0.append(news) }
        }
        let hardenedSeen = seen.withLock { $0 }
        XCTAssertEqual(hardenedSeen.map(\.url), ["http://127.0.0.1:4567/events"])
        XCTAssertEqual(hardenedSeen.first?.key, "sse-secret-key")
        XCTAssertEqual(hardenedNews.withLock { $0 }, [])
    }

    func testFollowParsesSSEEventsHandlesNon200AndCancelsCleanly() async {
        defer { DevTransportURLProtocol.reset() }
        let link = DevelopmentEngine.Link(url: "http://127.0.0.1:4567/", key: "stream-key")

        let requestHeaders = OSAllocatedUnfairLock(initialState: (key: String?.none, dev: String?.none))
        DevTransportURLProtocol.use { request in
            requestHeaders.withLock {
                $0.key = request.value(forHTTPHeaderField: "X-Instant-Record-Key")
                $0.dev = request.value(forHTTPHeaderField: "X-Instant-Record-Development")
            }
            let payload = [
                ": heartbeat",
                "",
                "data: {\"type\":\"hello\",\"offline\":true}",
                "data: not-json",
                "data: {\"type\":\"offline\",\"on\":false}",
                "data:{\"type\":\"redraw\",\"number\":9}",
                "data: {\"type\":\"ignored\"}",
                ""
            ].joined(separator: "\n")
            return .stream(status: 200, chunks: [Data(payload.utf8)], keepOpen: false)
        }
        let sseSession = DevelopmentEngine.makeSession(configuration: stubConfiguration())
        defer { sseSession.invalidateAndCancel() }
        let received = OSAllocatedUnfairLock(initialState: [DevelopmentEngine.News]())
        await DevelopmentEngine.follow(link, session: sseSession) { news in
            received.withLock { $0.append(news) }
        }
        XCTAssertEqual(received.withLock { $0 }, [.offline(true), .offline(false), .redraw(9)])
        let headers = requestHeaders.withLock { $0 }
        XCTAssertEqual(headers.key, "stream-key")
        XCTAssertEqual(headers.dev, "1")

        let non200Stopped = DispatchSemaphore(value: 0)
        DevTransportURLProtocol.use(
            { _ in .stream(status: 503, chunks: [Data("data: {\"type\":\"redraw\",\"number\":1}\n".utf8)], keepOpen: true) },
            onStop: { _ in non200Stopped.signal() }
        )
        let non200Session = DevelopmentEngine.makeSession(configuration: stubConfiguration())
        defer { non200Session.invalidateAndCancel() }
        let non200News = OSAllocatedUnfairLock(initialState: [DevelopmentEngine.News]())
        await DevelopmentEngine.follow(link, session: non200Session) { news in
            non200News.withLock { $0.append(news) }
        }
        XCTAssertEqual(non200News.withLock { $0 }, [])
        XCTAssertEqual(non200Stopped.wait(timeout: .now() + 2), .success, "non-200 follow must cancel bytes.task")

        let preCancelledRequests = OSAllocatedUnfairLock(initialState: 0)
        DevTransportURLProtocol.use { _ in
            preCancelledRequests.withLock { $0 += 1 }
            return .stream(status: 200, chunks: [], keepOpen: false)
        }
        let preCancelledSession = DevelopmentEngine.makeSession(configuration: stubConfiguration())
        defer { preCancelledSession.invalidateAndCancel() }
        let preCancelledTask = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await DevelopmentEngine.follow(link, session: preCancelledSession) { _ in }
        }
        await preCancelledTask.value
        XCTAssertEqual(preCancelledRequests.withLock { $0 }, 0, "cancelled task must not start network I/O")

        let firstEventSeen = DispatchSemaphore(value: 0)
        let streamStopped = DispatchSemaphore(value: 0)
        DevTransportURLProtocol.use(
            { _ in .stream(status: 200, chunks: [Data("data: {\"type\":\"hello\",\"offline\":false}\n".utf8)], keepOpen: true) },
            onStop: { _ in streamStopped.signal() }
        )
        let cancelSession = DevelopmentEngine.makeSession(configuration: stubConfiguration())
        defer { cancelSession.invalidateAndCancel() }
        let streamedNews = OSAllocatedUnfairLock(initialState: [DevelopmentEngine.News]())
        let followTask = Task {
            await DevelopmentEngine.follow(link, session: cancelSession) { news in
                streamedNews.withLock { $0.append(news) }
                firstEventSeen.signal()
            }
        }
        XCTAssertEqual(firstEventSeen.wait(timeout: .now() + 2), .success, "stream should deliver initial hello event")
        followTask.cancel()
        await followTask.value
        XCTAssertEqual(streamStopped.wait(timeout: .now() + 2), .success, "cancelling follow must cancel bytes.task")
        XCTAssertEqual(streamedNews.withLock { $0 }, [.offline(false)])
    }

    func testEndpointValidationAndSendErrorClassification() {
        defer { DevTransportURLProtocol.reset() }

        XCTAssertEqual(DevelopmentEngine.endpoint("http://127.0.0.1:4567", "/events")?.absoluteString, "http://127.0.0.1:4567/events")
        XCTAssertEqual(DevelopmentEngine.endpoint("http://127.0.0.1:4567///", "/call")?.absoluteString, "http://127.0.0.1:4567/call")
        XCTAssertEqual(DevelopmentEngine.endpoint("https://localhost:3000/instant_record/", "/native/dev")?.absoluteString, "https://localhost:3000/instant_record/native/dev")
        XCTAssertEqual(DevelopmentEngine.endpoint("HTTP://[::1]:3000/", "/events")?.absoluteString, "HTTP://[::1]:3000/events")

        for bad in ["", "/", "///", "http://", "https://", "http:///events", "ftp://127.0.0.1:4567", "file:///tmp/dev", "javascript:alert(1)", "http://[invalid"] {
            XCTAssertNil(DevelopmentEngine.endpoint(bad, "/events"), "expected nil endpoint for \(bad)")
        }
        XCTAssertNil(DevelopmentEngine.endpoint("http://127.0.0.1:4567", "@evil.test/events"))
        XCTAssertNil(DevelopmentEngine.endpoint("http://127.0.0.1:4567", ".evil.test/events"))

        let requests = OSAllocatedUnfairLock(initialState: 0)
        DevTransportURLProtocol.use { _ in
            requests.withLock { $0 += 1 }
            return .respond(status: 200)
        }
        let session = DevelopmentEngine.makeSession(configuration: stubConfiguration())
        defer { session.invalidateAndCancel() }
        XCTAssertEqual(DevelopmentEngine.post(.init(url: "", key: "k"), "/call", Data(), session: session), .refused)
        XCTAssertEqual(DevelopmentEngine.post(.init(url: "file:///tmp", key: "k"), "/call", Data(), session: session), .refused)
        XCTAssertEqual(requests.withLock { $0 }, 0)

        let request = URLRequest(url: URL(string: "http://127.0.0.1:4567/call")!)

        DevTransportURLProtocol.use { _ in .fail(URLError(.cannotConnectToHost)) }
        XCTAssertEqual(DevelopmentEngine.send(request, session: session), .refused)

        DevTransportURLProtocol.use { _ in .fail(URLError(.timedOut)) }
        XCTAssertEqual(DevelopmentEngine.send(request, session: session), .lost)

        DevTransportURLProtocol.use { _ in
            .failAfterResponse(status: 200, partialBody: Data("{\"ok\":true}".utf8), error: URLError(.networkConnectionLost))
        }
        XCTAssertEqual(DevelopmentEngine.send(request, session: session), .lost)

        DevTransportURLProtocol.use { _ in .respond(status: 200, body: Data("ok".utf8)) }
        XCTAssertEqual(DevelopmentEngine.send(request, session: session), .answered(200, Data("ok".utf8)))

        DevTransportURLProtocol.use { _ in .respond(status: 403) }
        XCTAssertEqual(DevelopmentEngine.send(request, session: session), .answered(403, Data()))
    }

    func testFollowNormalizesLineEndingsAndRejectsOversizedEventLine() async {
        defer { DevTransportURLProtocol.reset() }
        let link = DevelopmentEngine.Link(url: "http://127.0.0.1:4567", key: "stream-token")
        let limit = DevelopmentEngine.maxEventLineBytes
        XCTAssertEqual(limit, 64 * 1024)

        // 1. Mixed \r\n, \r, \n (including CRLF split across chunks), exact-limit line, and trailing line without newline.
        let exactPrefix = "data: {\"type\":\"redraw\",\"number\":42,\"pad\":\""
        let exactSuffix = "\"}"
        let exactPadding = String(repeating: "a", count: limit - exactPrefix.utf8.count - exactSuffix.utf8.count)
        let exactLine = exactPrefix + exactPadding + exactSuffix
        XCTAssertEqual(exactLine.utf8.count, limit)

        let chunks = [
            Data("data: {\"type\":\"hello\",\"offline\":true}\r".utf8),
            Data("\ndata: {\"type\":\"offline\",\"on\":false}\rdata: {\"type\":\"redraw\",\"number\":1}\r\r".utf8),
            Data("\(exactLine)\n".utf8),
            Data("data: {\"type\":\"redraw\",\"number\":7}".utf8),
        ]
        DevTransportURLProtocol.use { _ in .stream(status: 200, chunks: chunks, keepOpen: false) }
        let validSession = DevelopmentEngine.makeSession(configuration: stubConfiguration())
        defer { validSession.invalidateAndCancel() }
        let received = OSAllocatedUnfairLock(initialState: [DevelopmentEngine.News]())
        await DevelopmentEngine.follow(link, session: validSession) { news in
            received.withLock { $0.append(news) }
        }
        XCTAssertEqual(received.withLock { $0 }, [.offline(true), .offline(false), .redraw(1), .redraw(42), .redraw(7)])

        // 2. Oversized line (> maxEventLineBytes) must cancel bytes.task and exit without delivering the event.
        let oversizedPrefix = "data: {\"type\":\"redraw\",\"number\":99,\"pad\":\""
        let oversizedSuffix = "\"}"
        let oversizedPadding = String(repeating: "b", count: limit - oversizedPrefix.utf8.count - oversizedSuffix.utf8.count + 1)
        let oversizedLine = oversizedPrefix + oversizedPadding + oversizedSuffix
        XCTAssertEqual(oversizedLine.utf8.count, limit + 1)

        let oversizedStopped = DispatchSemaphore(value: 0)
        DevTransportURLProtocol.use(
            { _ in .stream(status: 200, chunks: [Data("\(oversizedLine)\n".utf8)], keepOpen: false) },
            onStop: { _ in oversizedStopped.signal() }
        )
        let oversizedSession = DevelopmentEngine.makeSession(configuration: stubConfiguration())
        defer { oversizedSession.invalidateAndCancel() }
        let oversizedNews = OSAllocatedUnfairLock(initialState: [DevelopmentEngine.News]())
        await DevelopmentEngine.follow(link, session: oversizedSession) { news in
            oversizedNews.withLock { $0.append(news) }
        }
        XCTAssertEqual(oversizedNews.withLock { $0 }, [], "oversized SSE line must be rejected instead of delivered")
        XCTAssertEqual(oversizedStopped.wait(timeout: .now() + 2), .success, "oversized SSE line must cancel bytes.task")

        // 3. Unterminated oversized chunk on an open stream cancels bytes.task and exits promptly.
        let unterminatedStopped = DispatchSemaphore(value: 0)
        let unterminatedChunk = Data(repeating: UInt8(ascii: "x"), count: limit + 1)
        DevTransportURLProtocol.use(
            { _ in .stream(status: 200, chunks: [unterminatedChunk], keepOpen: true) },
            onStop: { _ in unterminatedStopped.signal() }
        )
        let unterminatedSession = DevelopmentEngine.makeSession(configuration: stubConfiguration())
        defer { unterminatedSession.invalidateAndCancel() }
        await DevelopmentEngine.follow(link, session: unterminatedSession) { _ in
            XCTFail("unterminated oversized stream must not emit events")
        }
        XCTAssertEqual(unterminatedStopped.wait(timeout: .now() + 2), .success, "unterminated oversized stream must cancel bytes.task")
    }

    func testPostUsesShortTimeoutForDrawnAndLongTimeoutForCallAndAnswer() {
        defer { DevTransportURLProtocol.reset() }
        let link = DevelopmentEngine.Link(url: "http://127.0.0.1:4567", key: "timeout-token")
        let timeouts = OSAllocatedUnfairLock(initialState: [String: TimeInterval]())
        DevTransportURLProtocol.use { request in
            if let path = request.url?.path {
                timeouts.withLock { $0[path] = request.timeoutInterval }
            }
            return .respond(status: 200, body: Data("{\"ok\":true}".utf8))
        }
        let session = DevelopmentEngine.makeSession(configuration: stubConfiguration())
        defer { session.invalidateAndCancel() }

        XCTAssertEqual(DevelopmentEngine.post(link, "/drawn", Data("{}".utf8), session: session), .answered(200, Data("{\"ok\":true}".utf8)))
        XCTAssertEqual(DevelopmentEngine.post(link, "/call", Data("{}".utf8), session: session), .answered(200, Data("{\"ok\":true}".utf8)))
        XCTAssertEqual(DevelopmentEngine.post(link, "/answer", Data("{}".utf8), session: session), .answered(200, Data("{\"ok\":true}".utf8)))

        let recorded = timeouts.withLock { $0 }
        XCTAssertEqual(recorded["/drawn"], 5, "/drawn heartbeat should use a short timeout")
        XCTAssertEqual(recorded["/call"], 120, "/call should preserve the 120s debugger timeout")
        XCTAssertEqual(recorded["/answer"], 120, "/answer should preserve the 120s debugger timeout")
    }

    func testStalledDrawnDoesNotPinDevelopmentEnginePastDeinit() {
        let drawnEntered = DispatchSemaphore(value: 0)
        let releaseDrawn = DispatchSemaphore(value: 0)
        let drawnFinished = DispatchSemaphore(value: 0)
        let drawnNumbers = OSAllocatedUnfairLock(initialState: [Int]())
        let ok = DevelopmentEngine.Sent.answered(200, try! JSONSerialization.data(withJSONObject: ["ok": true, "out": "", "notice": "", "error": ""]))

        weak var weakEngine: DevelopmentEngine?
        do {
            let transient = DevelopmentEngine(
                server: "http://localhost:3000/instant_record",
                library: library,
                looks: true,
                find: { _ in .init(url: "http://127.0.0.1:1", key: "k") },
                post: { _, path, data in
                    guard path == "/drawn",
                          let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let number = body["redraw"] as? Int else { return ok }
                    drawnNumbers.withLock { $0.append(number) }
                    drawnEntered.signal()
                    _ = releaseDrawn.wait(timeout: .now() + 5)
                    drawnFinished.signal()
                    return ok
                },
                listens: false
            )
            weakEngine = transient
            XCTAssertTrue(transient.boot(database: folder + "/stalled-drawn.sqlite3"))
            transient.drew(1)
            XCTAssertEqual(drawnEntered.wait(timeout: .now() + 2), .success, "first /drawn post must enter")
            transient.drew(2)
        }

        XCTAssertNil(weakEngine, "stalled /drawn post must not retain DevelopmentEngine past deinit")
        releaseDrawn.signal()
        XCTAssertEqual(drawnFinished.wait(timeout: .now() + 2), .success)
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(drawnNumbers.withLock { $0 }, [1], "pending draw queued before deinit must not be posted after deallocation")
    }

    func testBootClearsStaleStateAndResetsOfflineOnLibraryFallback() {
        let mode = OSAllocatedUnfairLock(initialState: (allowFind: true, bootOffline: true, bootReads: "", bootError: ""))
        let devEngine = DevelopmentEngine(
            server: "http://localhost:3000/instant_record",
            library: library,
            looks: true,
            find: { _ in mode.withLock { $0.allowFind } ? .init(url: "http://127.0.0.1:1", key: "k") : nil },
            post: { _, path, data in
                let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                let entry = body["entry"] as? String ?? path
                func reply(_ payload: [String: Any]) -> DevelopmentEngine.Sent {
                    .answered(200, try! JSONSerialization.data(withJSONObject: payload))
                }
                if entry == "boot" {
                    let cfg = mode.withLock { $0 }
                    return reply(["ok": cfg.bootError.isEmpty, "reads": cfg.bootReads, "error": cfg.bootError, "offline": cfg.bootOffline])
                }
                if entry == "sync" {
                    return reply(["ok": true, "out": "changed", "notice": "records_changed", "error": ""])
                }
                return reply(["ok": false, "error": "NameError: stale"])
            },
            listens: false
        )

        // 1. Initial dev boot sets offline = true; calls populate notice and problem.
        XCTAssertTrue(devEngine.boot(database: folder + "/stale-state.sqlite3"))
        XCTAssertTrue(devEngine.developing)
        XCTAssertTrue(Development.offline)
        XCTAssertEqual(devEngine.call("sync", "{}"), "changed")
        XCTAssertEqual(devEngine.notice(), "records_changed")

        // 2. Clean dev re-boot clears stale last.notice before any call is made.
        mode.withLock { $0.bootOffline = false }
        XCTAssertTrue(devEngine.boot(database: folder + "/stale-state.sqlite3"))
        XCTAssertTrue(devEngine.developing)
        XCTAssertEqual(devEngine.notice(), "", "boot must clear stale last Answer notice")
        XCTAssertEqual(devEngine.error(), "", "boot must clear stale problem")

        // 3. Populate problem and offline, then fall back to library via nil discovery.
        XCTAssertNil(devEngine.call("render", "{}"))
        XCTAssertEqual(devEngine.error(), "NameError: stale")
        Development.offline = true
        mode.withLock { $0.allowFind = false }
        XCTAssertTrue(devEngine.boot(database: folder + "/stale-state.sqlite3"))
        XCTAssertFalse(devEngine.developing)
        XCTAssertFalse(Development.offline, "falling back to compiled library must clear Development.offline")

        // 4. Boot response with reads == "none" and offline == true also clears Development.offline on fallback.
        mode.withLock {
            $0.allowFind = true
            $0.bootOffline = true
            $0.bootReads = "none"
            $0.bootError = "No db/schema.rb"
        }
        XCTAssertTrue(devEngine.boot(database: folder + "/stale-state.sqlite3"))
        XCTAssertFalse(devEngine.developing)
        XCTAssertFalse(Development.offline, "reads == none fallback must clear Development.offline even if server sent offline: true")
    }

    func testDefaultFindAgainIsCancellationAwareAndAbortsUnderlyingDiscoveryRequest() async throws {
        defer { DevTransportURLProtocol.reset() }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let linkPath = folder + "/dev-link.json"
        let expectedLink = DevelopmentEngine.Link(url: "http://127.0.0.1:4567", key: "dev-token")
        try Data("{\"url\":\"\(expectedLink.url)\",\"key\":\"\(expectedLink.key)\"}".utf8)
            .write(to: URL(fileURLWithPath: linkPath))
        let discoveryPayload = try JSONSerialization.data(withJSONObject: ["path": linkPath])

        // 1. Pre-cancelled task never starts a discovery request.
        let preCancelledRequests = OSAllocatedUnfairLock(initialState: 0)
        DevTransportURLProtocol.use { _ in
            preCancelledRequests.withLock { $0 += 1 }
            return .respond(status: 200, body: discoveryPayload)
        }
        let preCancelledSession = DevelopmentEngine.makeSession(configuration: stubConfiguration())
        defer { preCancelledSession.invalidateAndCancel() }
        let preCancelled = Task<DevelopmentEngine.Link?, Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            return await DevelopmentEngine.findAgain(server: "http://localhost:3000/instant_record", session: preCancelledSession)
        }
        let preCancelledResult = await preCancelled.value
        XCTAssertNil(preCancelledResult)
        XCTAssertEqual(preCancelledRequests.withLock { $0 }, 0, "pre-cancelled findAgain must not issue HTTP requests")

        // 2. Direct async findAgain decodes valid 200 response and rejects 302 redirects.
        DevTransportURLProtocol.use { request in
            XCTAssertEqual(request.url?.absoluteString, "http://localhost:3000/instant_record/native/dev")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Instant-Record-Development"), "1")
            return .respond(status: 200, body: discoveryPayload)
        }
        let okSession = DevelopmentEngine.makeSession(configuration: stubConfiguration())
        defer { okSession.invalidateAndCancel() }
        let discovered = await DevelopmentEngine.findAgain(server: "http://localhost:3000/instant_record", session: okSession)
        XCTAssertEqual(discovered, expectedLink)

        DevTransportURLProtocol.use { _ in
            .redirect(to: URL(string: "https://attacker.example/native/dev")!, status: 302)
        }
        let redirectSession = DevelopmentEngine.makeSession(configuration: stubConfiguration())
        defer { redirectSession.invalidateAndCancel() }
        let redirected = await DevelopmentEngine.findAgain(server: "http://localhost:3000/instant_record", session: redirectSession)
        XCTAssertNil(redirected, "findAgain must reject redirected /native/dev responses")

        // 3. Cancelling a listener running the default discovery path aborts the in-flight /native/dev HTTP request.
        let okBoot = try JSONSerialization.data(withJSONObject: ["ok": true, "out": "", "notice": "", "error": ""])
        let reconnectStarted = DispatchSemaphore(value: 0)
        let reconnectStopped = DispatchSemaphore(value: 0)
        let discoveryCalls = OSAllocatedUnfairLock(initialState: 0)

        DevTransportURLProtocol.use(
            { request in
                let path = request.url?.path ?? ""
                if path == "/instant_record/native/dev" {
                    let count = discoveryCalls.withLock { current -> Int in
                        current += 1
                        return current
                    }
                    if count == 1 {
                        return .respond(status: 200, body: discoveryPayload)
                    }
                    reconnectStarted.signal()
                    return .hang
                }
                if path == "/call" {
                    return .respond(status: 200, body: okBoot)
                }
                return .respond(status: 503)
            },
            onStop: { request in
                if request.url?.path == "/instant_record/native/dev" {
                    reconnectStopped.signal()
                }
            }
        )

        let listenSession = DevelopmentEngine.makeSession(configuration: stubConfiguration())
        defer { listenSession.invalidateAndCancel() }
        let engine = DevelopmentEngine(
            server: "http://localhost:3000/instant_record",
            library: library,
            looks: true,
            listens: true,
            reconnectDelay: 0,
            session: listenSession
        )
        XCTAssertTrue(engine.boot(database: folder + "/cancel-default-find.sqlite3"))
        XCTAssertTrue(engine.developing)
        XCTAssertEqual(reconnectStarted.wait(timeout: .now() + 3), .success, "listener must issue reconnect /native/dev request")

        let cancelledListener = try XCTUnwrap(engine.replaceListener())
        await cancelledListener.value
        XCTAssertEqual(reconnectStopped.wait(timeout: .now() + 2), .success, "cancelling listener must abort the underlying /native/dev URLSession task")

        // 4. Deallocating DevelopmentEngine during reconnect discovery aborts the in-flight /native/dev request without retaining self.
        let deinitReconnectStarted = DispatchSemaphore(value: 0)
        let deinitReconnectStopped = DispatchSemaphore(value: 0)
        let deinitDiscoveryCalls = OSAllocatedUnfairLock(initialState: 0)
        DevTransportURLProtocol.use(
            { request in
                let path = request.url?.path ?? ""
                if path == "/instant_record/native/dev" {
                    let count = deinitDiscoveryCalls.withLock { current -> Int in
                        current += 1
                        return current
                    }
                    if count == 1 {
                        return .respond(status: 200, body: discoveryPayload)
                    }
                    deinitReconnectStarted.signal()
                    return .hang
                }
                if path == "/call" {
                    return .respond(status: 200, body: okBoot)
                }
                return .respond(status: 503)
            },
            onStop: { request in
                if request.url?.path == "/instant_record/native/dev" {
                    deinitReconnectStopped.signal()
                }
            }
        )
        let deinitSession = DevelopmentEngine.makeSession(configuration: stubConfiguration())
        defer { deinitSession.invalidateAndCancel() }
        weak var weakEngine: DevelopmentEngine?
        let listenerTask: Task<Void, Never>
        do {
            let transient = DevelopmentEngine(
                server: "http://localhost:3000/instant_record",
                library: library,
                looks: true,
                listens: true,
                reconnectDelay: 0,
                session: deinitSession
            )
            weakEngine = transient
            XCTAssertTrue(transient.boot(database: folder + "/deinit-default-find.sqlite3"))
            XCTAssertEqual(deinitReconnectStarted.wait(timeout: .now() + 3), .success, "transient listener must enter reconnect /native/dev request")
            listenerTask = try XCTUnwrap(transient.currentListener)
        }
        XCTAssertNil(weakEngine, "in-flight default discovery must not retain DevelopmentEngine")
        await listenerTask.value
        XCTAssertEqual(deinitReconnectStopped.wait(timeout: .now() + 2), .success, "deinit must abort the underlying /native/dev URLSession task")
    }

    func testLoopbackLocalEngineAndEndpointHardenURLParsing() {
        // Loopback valid cases
        XCTAssertTrue(DevelopmentEngine.loopback("http://[::1]:3000/x"))
        XCTAssertTrue(DevelopmentEngine.loopback("https://localhost:3000/x"))
        XCTAssertTrue(DevelopmentEngine.loopback("http://127.0.0.1:3000"))
        XCTAssertTrue(DevelopmentEngine.loopback("HTTP://LOCALHOST:3000/instant_record"))

        // Loopback rejects auto-encoded invalid chars, userinfo, query, fragment, percent-encoded hosts, and invalid ports.
        for bad in [
            "http://localhost:3000/a b",
            "http://127.0.0.1:3000/\n",
            " http://localhost:3000",
            "http://localhost:3000 ",
            "http://user@localhost:3000/x",
            "http://user:pass@127.0.0.1:3000/x",
            "http://@localhost:3000/x",
            "http://%FF@localhost:3000/x",
            "http://:%FE@127.0.0.1:3000/x",
            "http://%6cocalhost:3000/x",
            "http://%3127.0.0.1:3000/x",
            "http://localhost:3000?a=1",
            "http://localhost:3000?",
            "http://localhost:3000#frag",
            "http://localhost:3000#",
            "http://localhost:0/x",
            "http://localhost:999999999999999999999/x",
        ] {
            XCTAssertFalse(DevelopmentEngine.loopback(bad), "expected loopback false for \(bad)")
        }

        // localEngine rejects auto-encoded invalid chars, percent-encoded host/user/password/query/fragment, and empty/overflowing ports.
        for bad in [
            "http://127.0.0.1:4567 ",
            " http://127.0.0.1:4567",
            "http://127.0.0.1:4567\t",
            "http://127.0.0.1:4567\n",
            "http://%3127.0.0.1:4567",
            "http://%FF@127.0.0.1:4567",
            "http://:%FE@127.0.0.1:4567",
            "http://@127.0.0.1:4567",
            "http://127.0.0.1:4567?%FF",
            "http://127.0.0.1:4567#%FF",
            "http://127.0.0.1:",
            "http://127.0.0.1:999999999999999999999",
        ] {
            XCTAssertFalse(DevelopmentEngine.localEngine(bad), "expected localEngine false for \(bad)")
        }

        // endpoint rejects userinfo, query/fragment injection, auto-encoded invalid chars, percent-encoded hosts, and bad paths while keeping valid IPv6/Punycode/trailing-slash cases.
        XCTAssertEqual(DevelopmentEngine.endpoint("http://127.0.0.1:4567///", "/events")?.absoluteString, "http://127.0.0.1:4567/events")
        XCTAssertEqual(DevelopmentEngine.endpoint("https://localhost:3000/instant_record/", "/native/dev")?.absoluteString, "https://localhost:3000/instant_record/native/dev")
        XCTAssertEqual(DevelopmentEngine.endpoint("HTTP://[::1]:3000/", "/events")?.absoluteString, "HTTP://[::1]:3000/events")
        XCTAssertEqual(DevelopmentEngine.endpoint("https://xn--caf-dma.test/instant_record", "/native/dev")?.absoluteString, "https://xn--caf-dma.test/instant_record/native/dev")
        XCTAssertNil(DevelopmentEngine.endpoint("http://%3127.0.0.1:4567", "/events"))
        XCTAssertNil(DevelopmentEngine.endpoint("http://%6cocalhost:3000", "/native/dev"))
        XCTAssertNil(DevelopmentEngine.endpoint("http://localhost%2f.evil.test:3000", "/native/dev"))
        XCTAssertFalse(DevelopmentEngine.loopback("http://localhost%2f.evil.test:3000/x"))

        for badBase in [
            "http://127.0.0.1:4567?a=1",
            "http://127.0.0.1:4567?",
            "http://127.0.0.1:4567#frag",
            "http://127.0.0.1:4567#",
            "http://user:pass@127.0.0.1:4567",
            "http://user@127.0.0.1:4567",
            "http://@127.0.0.1:4567",
            "http://%FF@127.0.0.1:4567",
            "http://:%FE@127.0.0.1:4567",
            "http://127.0.0.1:4567/a b",
            "http://127.0.0.1:4567\n",
            " http://127.0.0.1:4567",
            "http://127.0.0.1:0",
            "http://127.0.0.1:999999999999999999999",
        ] {
            XCTAssertNil(DevelopmentEngine.endpoint(badBase, "/events"), "expected nil endpoint for base \(badBase)")
        }

        for badPath in [
            "",
            "events",
            "@evil.test/events",
            ".evil.test/events",
            "//evil.test/events",
            "/\\evil.test/events",
            "/events?a=1",
            "/events?",
            "/events#frag",
            "/events#",
            "/events extra",
            "/events\r\nX-Injected: 1",
        ] {
            XCTAssertNil(DevelopmentEngine.endpoint("http://127.0.0.1:4567", badPath), "expected nil endpoint for path \(badPath)")
        }
    }
}
