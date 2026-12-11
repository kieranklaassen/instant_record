@testable import InstantRecordNative
import WebKit
import XCTest

/// Pages in memory, which say when they are used out of turn.
private final class MemoryPages: EnginePages {
    var pages = [Data(repeating: 1, count: 16), Data(repeating: 2, count: 16)]
    var open = false, begun = 0, rolled = 0, closed = false, version = 1, refuses = false
    func begin() -> (size: Int, count: Int, version: Int)? {
        guard !open, !closed, !refuses else { return nil }
        open = true
        begun += 1
        return (16, pages.count, version)
    }
    func read(first: Int, count: Int) -> Data? {
        guard open, first >= 1, first + count - 1 <= pages.count else { return nil }
        return pages[(first - 1)..<(first - 1 + count)].reduce(Data(), +)
    }
    func commit(_ numbers: [UInt32], _ data: Data, count: Int) -> Bool {
        guard open, numbers.allSatisfy({ $0 >= 1 && $0 <= count }) else { return false }
        for (n, number) in numbers.enumerated() { pages[Int(number) - 1] = data.subdata(in: n * 16..<(n + 1) * 16) }
        open = false
        return true
    }
    func rollback() {
        if open { rolled += 1 }
        open = false
    }
    func copy(to path: String) -> Bool { (try? Data("copy".utf8).write(to: URL(fileURLWithPath: path))) != nil }
    func close() { closed = true }
}

final class DatabaseLenderTests: XCTestCase {
    private let thread = EngineThread()
    private var made: [MemoryPages] = []
    private var path = ""
    private var lender: DatabaseLender!

    override func setUp() {
        path = file()
        lender = DatabaseLender(run: thread.run, path: { [unowned self] in self.path }, open: { [unowned self] _ in
            self.made.append(MemoryPages())
            return self.made.last
        }, idle: 0.3, most: 0.9)
    }

    private func file() -> String {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try? Data("x".utf8).write(to: url)
        return url.path
    }

    private func wait(_ ask: (@escaping DatabaseLender.Reply) -> Void) -> DatabaseLender.Answer {
        let done = expectation(description: "answered")
        let box = Box()
        ask { answer in
            box.answer = answer
            done.fulfill()
        }
        wait(for: [done], timeout: 3)
        return box.answer
    }
    private final class Box: @unchecked Sendable { var answer = DatabaseLender.Answer(status: -1) }

    private func fields(_ answer: DatabaseLender.Answer) -> [String: Any] { (try? JSONSerialization.jsonObject(with: answer.body)) as? [String: Any] ?? [:] }
    private func opened() -> String { fields(wait { lender.open($0) })["database"] as? String ?? "" }
    private func lease(_ id: String) -> String { fields(wait { lender.lease(id, $0) })["token"] as? String ?? "" }

    func testTheSameFileTakenUpAgainIsAnotherVersion() {
        let id = opened()
        func version() -> String {
            let said = fields(wait { lender.lease(id, $0) })
            XCTAssertEqual(200, wait { lender.ask(said["token"] as? String ?? "", .end, $0) }.status)
            return said["version"] as? String ?? ""
        }
        let first = version()
        XCTAssertEqual(first, version())
        thread.run { self.lender.letGo() }
        XCTAssertNotEqual(first, version(), "a page may not keep what it read before")
        XCTAssertEqual(id, opened())
    }

    func testWhatIsCommittedIsThereAndTheLeaseIsOver() {
        var wrote = 0
        lender.wrote = { _ in wrote += 1 }
        let id = opened(), token = lease(id)
        XCTAssertEqual(wait { lender.ask(token, .read(first: 2, count: 1), $0) }.body, Data(repeating: 2, count: 16))
        XCTAssertEqual(wait { lender.ask(token, .commit([1], Data(repeating: 9, count: 16), count: 2), $0) }.status, 200)
        XCTAssertEqual(wait { lender.ask(token, .read(first: 1, count: 1), $0) }.status, 409)
        thread.wait()
        XCTAssertEqual(wrote, 1)
        XCTAssertEqual(made[0].pages[0], Data(repeating: 9, count: 16))
    }

    func testTheLibraryWaitsForALeaseAndGoesOnAfterIt() {
        let token = lease(opened())
        let ran = Flag()
        thread.run { ran.on = true }
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertFalse(ran.on)
        XCTAssertEqual(wait { lender.ask(token, .end, $0) }.status, 200)
        thread.wait()
        XCTAssertTrue(ran.on)
    }

    func testALeaseThatIsNotUsedIsTakenBackAndKeepsNothing() {
        let token = lease(opened())
        thread.wait()
        XCTAssertEqual(made[0].rolled, 1)
        XCTAssertEqual(wait { lender.ask(token, .commit([1], Data(repeating: 9, count: 16), count: 2), $0) }.status, 409)
        XCTAssertEqual(made[0].pages[0], Data(repeating: 1, count: 16))
    }

    func testALeaseThatIsUsedForTooLongIsTakenBack() {
        let token = lease(opened()), began = Date()
        while wait({ lender.ask(token, .read(first: 1, count: 1), $0) }).status == 200 { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertLessThan(Date().timeIntervalSince(began), 1.6)
        thread.wait()
        XCTAssertFalse(made[0].open)
    }

    func testADeadPagesLeaseIsTakenBackAtOnce() {
        let page = NSObject(), other = NSObject(), id = opened()
        let token = fields(wait { lender.lease(id, for: page, $0) })["token"] as? String
        let began = Date()
        lender.revoke(from: other)
        lender.revoke("another")
        lender.revoke(nil)
        XCTAssertEqual(wait { lender.ask(token ?? "", .read(first: 1, count: 1), $0) }.status, 200)
        lender.revoke(from: page)
        thread.wait()
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.25)
        XCTAssertEqual(made[0].rolled, 1)
    }

    func testAPageThatLeftBeforeItsTurnIsGivenNothing() {
        let id = opened(), token = lease(id)
        lender.lease(id, wanted: { false }) { _ in XCTFail("answered") }
        _ = wait { lender.ask(token, .end, $0) }
        thread.wait()
        XCTAssertEqual(made[0].begun, 1)
    }

    func testAPageOfAnotherDatabaseIsNotAnswered() {
        let id = opened(), old = lease(id)
        thread.run { self.lender.letGo() }
        _ = wait { lender.ask(old, .end, $0) }
        thread.wait()
        XCTAssertNil(lender.database)
        path = file()
        XCTAssertEqual(wait { lender.lease(id, $0) }.status, 410)
        let said = fields(wait { lender.open($0) })
        XCTAssertNotEqual(said["database"] as? String, id)
        XCTAssertTrue(made[0].closed)
    }

    func testAFileLetGoOfAndTakenUpAgainIsTheSameDatabase() {
        let id = opened()
        thread.run { self.lender.letGo() }
        XCTAssertFalse(lease(id).isEmpty)
        XCTAssertEqual(made.count, 2)
    }

    func testAFilePutInTheDatabasesPlaceIsAnotherDatabase() throws {
        let id = opened(), other = file()
        _ = try FileManager.default.replaceItemAt(URL(fileURLWithPath: path), withItemAt: URL(fileURLWithPath: other))
        XCTAssertEqual(wait { lender.lease(id, $0) }.status, 410)
    }

    func testABusyDatabaseAndOneThatIsNotThereAreSaidToBeBusy() {
        let id = opened()
        made[0].refuses = true
        XCTAssertEqual(wait { lender.lease(id, $0) }.status, 503)
        path = "/nowhere/at/all"
        XCTAssertEqual(wait { lender.open($0) }.status, 503)
    }

    func testWhatIsNotACommitEndsTheLease() {
        let token = lease(opened())
        let url = URL(string: "instant-record://app/instant_record_database/commit?token=\(token)")!
        XCTAssertEqual(wait { XCTAssertTrue(lender.answer(url, body: Data([1, 2, 3]), from: nil, wanted: { true }, $0)) }.status, 409)
        thread.wait()
        XCTAssertFalse(made[0].open)
        XCTAssertEqual(made[0].pages[0], Data(repeating: 1, count: 16))
    }

    func testAPageOfAnotherSizeIsRefused() {
        let token = lease(opened())
        XCTAssertEqual(wait { lender.ask(token, .commit([1], Data(repeating: 9, count: 15), count: 2), $0) }.status, 409)
        thread.wait()
        XCTAssertFalse(made[0].open)
    }

    func testHostileNumbersStopNothing() {
        let token = lease(opened())
        for (first, count) in [(0, 1), (-1, 1), (1, 0), (1, 257), (Int.max, 1), (1, Int.max), (3, 1)] {
            XCTAssertNotEqual(wait { lender.ask(token, .read(first: first, count: count), $0) }.status, 200, "\(first) \(count)")
        }
        for length in [0, 7, 8, 9, 12] { XCTAssertNil(DatabaseLender.pages(Data(repeating: 0, count: length)), "\(length)") }
        XCTAssertNil(DatabaseLender.pages(Data(repeating: 255, count: 64)))
        let one = Data([0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0, 1]) + Data(repeating: 7, count: 16)
        XCTAssertEqual(DatabaseLender.pages(one)?.numbers, [1])
        XCTAssertEqual(DatabaseLender.pages(Data([9]) + one.dropFirst(0))?.numbers ?? [], [])
    }

    func testACopyIsMadeOutsideALease() async {
        let copy = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path
        let made = await lender.copy(to: copy)
        XCTAssertTrue(made)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy))
    }

    func testCommitRefusesNonPositiveSizeAndOverflowWithoutTrapping() {
        final class CustomSizePages: EnginePages {
            let size: Int
            var open = false, rolled = 0
            init(_ size: Int) { self.size = size }
            func begin() -> (size: Int, count: Int, version: Int)? { open = true; return (size, 2, 1) }
            func read(first: Int, count: Int) -> Data? { nil }
            func commit(_ numbers: [UInt32], _ data: Data, count: Int) -> Bool { XCTFail("should not commit"); return false }
            func rollback() { if open { rolled += 1 }; open = false }
            func copy(to path: String) -> Bool { false }
            func close() {}
        }

        for (size, numbers, data, count) in [
            (0, [UInt32(1)], Data(), 2),
            (-16, [UInt32(1)], Data(), 2),
            (Int.max / 2, [UInt32(1), UInt32(2), UInt32(3)], Data(), 3),
            (16, [], Data(), 2),
            (16, [UInt32(1)], Data(repeating: 9, count: 16), 0),
            (16, [UInt32(1)], Data(repeating: 9, count: 16), -1),
        ] {
            let pages = CustomSizePages(size)
            let custom = DatabaseLender(run: thread.run, path: { [unowned self] in self.path }, open: { _ in pages }, idle: 0.3, most: 0.9)
            let id = fields(wait { custom.open($0) })["database"] as? String ?? ""
            let token = fields(wait { custom.lease(id, $0) })["token"] as? String ?? ""
            XCTAssertEqual(wait { custom.ask(token, .commit(numbers, data, count: count), $0) }.status, 409, "size \(size) count \(count)")
            thread.wait()
            XCTAssertFalse(pages.open, "size \(size) count \(count)")
            XCTAssertEqual(pages.rolled, 1, "size \(size) count \(count)")
        }
    }

    func testSanitizedTimeoutsHandleInvalidValues() {
        for (idle, most) in [(-1.0, 0.2), (.nan, 0.2), (.infinity, 0.2), (10.0, 0.2), (0.0, 0.2)] {
            let pages = MemoryPages()
            let custom = DatabaseLender(run: thread.run, path: { [unowned self] in self.path }, open: { _ in pages }, idle: idle, most: most)
            let id = fields(wait { custom.open($0) })["database"] as? String ?? ""
            let began = Date()
            let token = fields(wait { custom.lease(id, $0) })["token"] as? String ?? ""
            XCTAssertEqual(wait { custom.ask(token, .read(first: 1, count: 1), $0) }.status, 200, "idle \(idle) most \(most)")
            thread.wait()
            XCTAssertLessThan(Date().timeIntervalSince(began), 1.0, "idle \(idle) most \(most)")
            XCTAssertEqual(pages.rolled, 1, "idle \(idle) most \(most)")
        }

        for badMost in [-1.0, 0.0, .nan, .infinity] {
            let pages = MemoryPages()
            let custom = DatabaseLender(run: thread.run, path: { [unowned self] in self.path }, open: { _ in pages }, idle: 0.15, most: badMost)
            let id = fields(wait { custom.open($0) })["database"] as? String ?? ""
            let began = Date()
            let token = fields(wait { custom.lease(id, $0) })["token"] as? String ?? ""
            XCTAssertEqual(wait { custom.ask(token, .read(first: 1, count: 1), $0) }.status, 200, "most \(badMost)")
            thread.wait()
            XCTAssertLessThan(Date().timeIntervalSince(began), 1.0, "most \(badMost)")
            XCTAssertEqual(pages.rolled, 1, "most \(badMost)")
        }
    }

    func testFinishedAndRevokedLeasesLeaveNoStaleHolder() {
        let first = NSObject(), second = NSObject(), id = opened()
        let firstToken = fields(wait { lender.lease(id, for: first, $0) })["token"] as? String ?? ""
        XCTAssertEqual(wait { lender.ask(firstToken, .end, $0) }.status, 200)
        thread.wait()

        // Revoking the old holder after its lease finished must not disturb a later lease.
        let secondToken = fields(wait { lender.lease(id, for: second, $0) })["token"] as? String ?? ""
        lender.revoke(from: first)
        XCTAssertEqual(wait { lender.ask(secondToken, .read(first: 1, count: 1), $0) }.status, 200)
        lender.revoke(secondToken)
        thread.wait()
        // Repeated revoke after token revocation is a clean no-op.
        lender.revoke(from: second)
        XCTAssertEqual(made[0].rolled, 2)
    }

    func testAnswerRejectsNonBridgePathAndInvalidReadBounds() {
        let foreign = URL(string: "instant-record://app/aaaaaaaaaaaaaaaaaaaaaaa/open")!
        XCTAssertFalse(lender.answer(foreign, body: Data(), from: nil, wanted: { true }) { _ in XCTFail("should not answer") })

        for query in [
            "token=any&first=0&count=1",
            "token=any&first=-1&count=1",
            "token=any&first=1&count=0",
            "token=any&first=1&count=257",
            "token=any&first=4294967296&count=1",
            "token=any&first=4294967295&count=2",
            "token=any&first=abc&count=1",
        ] {
            let url = URL(string: "instant-record://app/instant_record_database/read?\(query)")!
            XCTAssertEqual(wait { XCTAssertTrue(lender.answer(url, body: Data(), from: nil, wanted: { true }, $0)) }.status, 400, query)
        }
    }

    func testPagesRejectsZeroDatabaseCountZeroWrittenAndBadPageNumbers() {
        // count = 0, written = 1, page = 1, 16 bytes
        let zeroCount = Data([0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1]) + Data(repeating: 1, count: 16)
        XCTAssertNil(DatabaseLender.pages(zeroCount))
        // count = 2, written = 0
        let zeroWritten = Data([0, 0, 0, 2, 0, 0, 0, 0])
        XCTAssertNil(DatabaseLender.pages(zeroWritten))
        // count = 2, written = 1, page = 0, 16 bytes
        let zeroPage = Data([0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0, 0]) + Data(repeating: 1, count: 16)
        XCTAssertNil(DatabaseLender.pages(zeroPage))
        // count = 2, written = 1, page = 3 (> count), 16 bytes
        let outOfRange = Data([0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0, 3]) + Data(repeating: 1, count: 16)
        XCTAssertNil(DatabaseLender.pages(outOfRange))
        // count = 2, written = 1, page = 1, 0 page bytes (step == 4)
        let emptyPageData = Data([0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0, 1])
        XCTAssertNil(DatabaseLender.pages(emptyPageData))
    }
}

/// Who may reach the database through the device's scheme.
@MainActor
final class LendingTests: XCTestCase {
    private final class Task: NSObject, WKURLSchemeTask {
        let request: URLRequest
        let done: XCTestExpectation
        var status = 0, body = Data(), error: Error?
        init(_ request: URLRequest, _ done: XCTestExpectation) {
            self.request = request
            self.done = done
        }
        func didReceive(_ response: URLResponse) { status = (response as? HTTPURLResponse)?.statusCode ?? 0 }
        func didReceive(_ data: Data) { body += data }
        func didFinish() { done.fulfill() }
        func didFailWithError(_ error: Error) {
            self.error = error
            done.fulfill()
        }
    }

    private let thread = EngineThread()
    private var pages: LocalPages!
    private let web = WKWebView()

    override func setUp() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try? Data("x".utf8).write(to: file)
        pages = LocalPages(app: nil, server: URL(string: "http://localhost:1")!, bundled: nil)
        pages.lender = DatabaseLender(run: thread.run, path: { file.path }, open: { _ in MemoryPages() }, idle: 0.3, most: 0.9)
        pages.turn(to: (file, .init(number: 1, requires: 1, routes: [], files: [:])), shares: true)
    }

    private func ask(_ path: String, method: String = "POST", _ headers: [String: String] = ["Origin": "instant-record://app"]) async -> Task {
        var request = URLRequest(url: URL(string: "instant-record://app\(path)")!)
        request.httpMethod = method
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let task = Task(request, expectation(description: path))
        pages.webView(web, start: task)
        await fulfillment(of: [task.done], timeout: 3)
        return task
    }

    private func opened() async -> String {
        let said = await ask("/instant_record_database/open")
        return ((try? JSONSerialization.jsonObject(with: said.body)) as? [String: Any])?["database"] as? String ?? ""
    }

    func testOnlyThisAppsOwnPagesAreLentTo() async {
        for headers in [[:], ["Origin": "https://evil.test"], ["Origin": "null"], ["Referer": "https://evil.test/"], ["Origin": "instant-record://app.evil"]] as [[String: String]] {
            for path in ["open", "lease?database=x", "read?token=x&first=1&count=1", "commit?token=x", "end?token=x", "sync"] {
                let said = await ask("/instant_record_database/\(path)", headers)
                XCTAssertEqual(said.status, 403, "\(path) \(headers)")
            }
        }
        let get = await ask("/instant_record_database/open", method: "GET")
        XCTAssertEqual(get.status, 403)
        let id = await opened()
        XCTAssertFalse(id.isEmpty)
        let lease = await ask("/instant_record_database/lease?database=\(id)")
        XCTAssertEqual(lease.status, 200)
        let none = await ask("/instant_record_database/else")
        XCTAssertEqual(none.status, 404)
    }

    func testAReleaseWithADatabaseOfItsOwnIsToldSo() async {
        pages.turn(to: pages.release, shares: false)
        let said = await ask("/instant_record_database/open")
        XCTAssertEqual(String(decoding: said.body, as: UTF8.self), #"{"shared":false}"#)
    }

    func testAPageLeftBehindByAnotherAccountAsksTheServerNothing() async {
        let id = await opened()
        let left = await ask("/instant_record/records?id=1", method: "GET", ["X-Instant-Record-Database": "another"])
        XCTAssertEqual((left.error as? URLError)?.code, .userAuthenticationRequired)
        let own = await ask("/instant_record/records?id=1", method: "GET", ["X-Instant-Record-Database": id])
        XCTAssertNotEqual((own.error as? URLError)?.code, .userAuthenticationRequired)
    }

    func testAnAppWithNoServerIsNotAskedToSendAnything() async {
        struct Box: @unchecked Sendable {
            let app: AppHost
            nonisolated func shares(_ list: Releases.List) async -> Bool { await app.shares(list) }
        }
        let app = AppHost(engine: FakeEngine(), root: Route("mailbox"), store: { _ in AppHost.Store(database: "d", endpoint: "e") }, syncs: false, exchange: { _ in
            XCTFail("asked")
            return "0\n"
        }, reachability: ManualReachability())
        app.start()
        let said = await app.passed()
        XCTAssertEqual(said["pending"] as? Int, 0)
        XCTAssertEqual(said["offline"] as? Bool, false)
        // An engine that has no pages to lend shares nothing.
        let shares = await Box(app: app).shares(.init(number: 1, requires: 1, routes: [], files: [:], database: "1-x"))
        XCTAssertFalse(shares)
    }
}
