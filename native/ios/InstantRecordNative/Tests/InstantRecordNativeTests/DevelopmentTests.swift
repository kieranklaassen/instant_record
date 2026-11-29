import XCTest
@testable import InstantRecordNative

final class DevelopmentTests: XCTestCase {
    private let mailbox = Route("mailbox", ["inbox": "support"])
    private let thread = Route("thread", ["id": "m1"])
    private let library = FakeEngine()
    private let mac = FakeEngine()
    private let clock = ManualClock()
    private let network = ManualReachability()
    private let lock = NSLock()
    private var posts: [String] = []
    private var fails: [String: DevelopmentEngine.Sent] = [:]
    private var folder = ""

    override func setUp() {
        folder = NSTemporaryDirectory() + UUID().uuidString
        Development.offline = false
    }

    override func tearDown() {
        Development.offline = false
        try? FileManager.default.removeItem(atPath: folder)
    }

    /// The Mac's side: `mac` answers, and `wants` are asked of the app in the
    /// middle of a sync.
    private func engine(server: String = "http://localhost:3000/instant_record", looks: Bool = true, found: Bool = true, wants: [String] = []) -> DevelopmentEngine {
        var waiting: [String] = []
        return DevelopmentEngine(server: server, library: library, looks: looks, find: { _ in found ? .init(url: "http://127.0.0.1:1", key: "k") : nil }, post: { _, path, data in
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let entry = body["entry"] as? String ?? path
            self.lock.withLock { self.posts.append(entry + (entry == "/answer" ? " " + (body["answer"] as? String ?? "").prefix(3).trimmingCharacters(in: .newlines) : "")) }
            if let fail = self.lock.withLock({ self.fails.removeValue(forKey: entry) }) { return fail }
            func say(_ object: [String: Any]) -> DevelopmentEngine.Sent { .answered(200, try! JSONSerialization.data(withJSONObject: object)) }
            if entry == "boot" || entry == "open" || entry == "/drawn" { return say(["ok": true, "out": "", "notice": "", "error": ""]) }
            if entry == "sync" { waiting = wants }
            if entry == "sync" || entry == "/answer" {
                if !waiting.isEmpty { return say(["call": "c1", "wants": waiting.removeFirst()]) }
                return say(["ok": true, "out": "changed", "notice": "records_changed", "error": ""])
            }
            guard let out = self.mac.call(entry, body["input"] as? String ?? "") else { return say(["ok": false, "error": "NameError: nope\napp/screens/mailbox_screen.rb:3"]) }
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

    private func sent(_ entry: String) -> Int { lock.withLock { posts.filter { $0 == entry }.count } }

    func testWithNoAnswerTheLibraryIsBootedAndHasEveryCall() {
        for engine in [engine(found: false), engine(looks: false), engine(server: "https://shop.example.com/instant_record")] {
            library.calls = []
            XCTAssertTrue(engine.boot(database: folder + "/app.sqlite3"))
            XCTAssertFalse(engine.developing)
            _ = engine.call("render", "{\"screen\":\"mailbox\",\"params\":{}}")
            XCTAssertTrue(engine.open(database: folder + "/other.sqlite3"))
            XCTAssertEqual(["boot", "render", "open"], library.calls.map { String($0.prefix { $0 != " " }) })
        }
        XCTAssertEqual([], posts)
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

        fails["boot"] = .answered(403, Data())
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
        fails["boot"] = .answered(403, Data())
        let engine = engine()
        XCTAssertTrue(engine.boot(database: folder + "/app.sqlite3"))
        XCTAssertFalse(engine.developing)
        XCTAssertEqual(1, library.calls.count)
    }

    func testOneWithNoDatabaseForTheAppLeavesTheLibraryAndOneThatDoesNotLoadDoesNot() {
        for (reads, develops) in [("none", false), ("", true)] {
            fails["boot"] = .answered(200, try! JSONSerialization.data(withJSONObject: ["ok": false, "reads": reads, "error": "No db/schema.rb"]))
            let engine = engine()
            _ = engine.boot(database: folder + "/app.sqlite3")
            XCTAssertEqual(develops, engine.developing)
        }
    }

    func testItAnswersInTheLibrarysPlaceAndIsGivenWhatTheHostFetched() {
        let host = host(engine(wants: ["GET http://example.test/ir/events?after=7&window=0\n", "GET http://example.test/ir/unfetched\n"]))

        XCTAssertEqual(["m2", "m1"], host.screens[mailbox]?.children.map(\.id))
        XCTAssertEqual([], library.calls)
        XCTAssertEqual(["/answer 200", "/answer 0"], posts.filter { $0.hasPrefix("/answer") }, "only what was fetched is answered")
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
        DispatchQueue.global().async { while self.sent("/drawn") == 0 { usleep(1000) }; drawn.fulfill() }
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
        fails["action"] = .refused
        XCTAssertNotNil(engine.call("action", action))
        XCTAssertEqual([2, 2], [sent("action"), sent("boot")])
        // It was taken, and no answer came.
        fails["action"] = .lost
        XCTAssertNil(engine.call("action", action))
        XCTAssertEqual(3, sent("action"))
        XCTAssertEqual(DevelopmentEngine.gone, engine.error())
        fails["render"] = .lost
        XCTAssertNotNil(engine.call("render", "{\"screen\":\"mailbox\",\"params\":{}}"))

        XCTAssertFalse(DevelopmentEngine.repeatable("request", "POST /x HTTP/1.1\r\n\r\n"))
        XCTAssertTrue(DevelopmentEngine.repeatable("request", "GET /x HTTP/1.1\r\n\r\n"))
        XCTAssertFalse(DevelopmentEngine.repeatable("notices", "{\"action\":\"fork\",\"id\":\"1\"}"))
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
        XCTAssertEqual(.offline(true), DevelopmentEngine.news("data: {\"type\":\"hello\",\"offline\":true}"))
        XCTAssertNil(DevelopmentEngine.news(":"))
        XCTAssertNil(DevelopmentEngine.news("data: {"))
        XCTAssertTrue(DevelopmentEngine.loopback("http://[::1]:3000/x"))
        XCTAssertFalse(DevelopmentEngine.loopback("http://localhost.evil.test/x"))
    }
}
