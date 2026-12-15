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
}
