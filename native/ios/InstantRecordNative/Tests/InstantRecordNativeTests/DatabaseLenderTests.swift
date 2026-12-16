@testable import InstantRecordNative
import os
import WebKit
import XCTest

/// Pages in memory, which say when they are used out of turn.
private final class MemoryPages: EnginePages, @unchecked Sendable {
    var pages = [Data(repeating: 1, count: 16), Data(repeating: 2, count: 16)]
    var open = false, begun = 0, rolled = 0, closed = false, version = 1, refuses = false
    var onBegin: (@Sendable () -> Void)?
    func begin() -> (size: Int, count: Int, version: Int)? {
        guard !open, !closed, !refuses else { return nil }
        open = true
        begun += 1
        onBegin?()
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
    private final class FixtureState: @unchecked Sendable {
        private let lock = NSLock()
        private var storedPath = ""
        private var storedMade: [MemoryPages] = []

        var path: String {
            get { lock.withLock { storedPath } }
            set { lock.withLock { storedPath = newValue } }
        }

        var made: [MemoryPages] {
            lock.withLock { storedMade }
        }

        func openPages() -> MemoryPages {
            let pages = MemoryPages()
            lock.withLock { storedMade.append(pages) }
            return pages
        }
    }

    private var thread: EngineThread!
    private var state = FixtureState()
    private var made: [MemoryPages] { state.made }
    private var path: String {
        get { state.path }
        set { state.path = newValue }
    }
    private var lender: DatabaseLender!

    override func setUp() {
        thread = EngineThread()
        state = FixtureState()
        path = file()
        let fixture = state
        lender = DatabaseLender(run: thread.run, path: { fixture.path }, open: { _ in fixture.openPages() }, idle: 0.3, most: 0.9)
    }

    override func tearDown() {
        lender?.close()
        lender = nil
        thread?.stop()
        thread?.wait()
        thread = nil
        super.tearDown()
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
        let target = self.lender!
        thread.run { target.letGo() }
        XCTAssertNotEqual(first, version(), "a page may not keep what it read before")
        XCTAssertEqual(id, opened())
    }

    func testWhatIsCommittedIsThereAndTheLeaseIsOver() {
        let wrote = OSAllocatedUnfairLock(initialState: 0)
        lender.wrote = { _ in wrote.withLock { $0 += 1 } }
        let id = opened(), token = lease(id)
        XCTAssertEqual(wait { lender.ask(token, .read(first: 2, count: 1), $0) }.body, Data(repeating: 2, count: 16))
        XCTAssertEqual(wait { lender.ask(token, .commit([1], Data(repeating: 9, count: 16), count: 2), $0) }.status, 200)
        XCTAssertEqual(wait { lender.ask(token, .read(first: 1, count: 1), $0) }.status, 409)
        thread.wait()
        XCTAssertEqual(wrote.withLock { $0 }, 1)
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
        let pageHandle = DatabaseLender.ClientHandle(page)
        let token = fields(wait { lender.lease(id, for: pageHandle, $0) })["token"] as? String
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
        let target = self.lender!
        thread.run { target.letGo() }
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
        let target = self.lender!
        thread.run { target.letGo() }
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
        final class CustomSizePages: EnginePages, @unchecked Sendable {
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

        let fixture = state
        for (size, numbers, data, count) in [
            (0, [UInt32(1)], Data(), 2),
            (-16, [UInt32(1)], Data(), 2),
            (Int.max / 2, [UInt32(1), UInt32(2), UInt32(3)], Data(), 3),
            (16, [], Data(), 2),
            (16, [UInt32(1)], Data(repeating: 9, count: 16), 0),
            (16, [UInt32(1)], Data(repeating: 9, count: 16), -1),
        ] {
            let pages = CustomSizePages(size)
            let custom = DatabaseLender(run: thread.run, path: { fixture.path }, open: { _ in pages }, idle: 0.3, most: 0.9)
            let id = fields(wait { custom.open($0) })["database"] as? String ?? ""
            let token = fields(wait { custom.lease(id, $0) })["token"] as? String ?? ""
            XCTAssertEqual(wait { custom.ask(token, .commit(numbers, data, count: count), $0) }.status, 409, "size \(size) count \(count)")
            thread.wait()
            XCTAssertFalse(pages.open, "size \(size) count \(count)")
            XCTAssertEqual(pages.rolled, 1, "size \(size) count \(count)")
        }
    }

    func testSanitizedTimeoutsHandleInvalidValues() {
        let fixture = state
        for (idle, most) in [(-1.0, 0.2), (.nan, 0.2), (.infinity, 0.2), (10.0, 0.2), (0.0, 0.2)] {
            let pages = MemoryPages()
            let custom = DatabaseLender(run: thread.run, path: { fixture.path }, open: { _ in pages }, idle: idle, most: most)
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
            let custom = DatabaseLender(run: thread.run, path: { fixture.path }, open: { _ in pages }, idle: 0.15, most: badMost)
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
        let firstHandle = DatabaseLender.ClientHandle(first), secondHandle = DatabaseLender.ClientHandle(second)
        let firstToken = fields(wait { lender.lease(id, for: firstHandle, $0) })["token"] as? String ?? ""
        XCTAssertEqual(wait { lender.ask(firstToken, .end, $0) }.status, 200)
        thread.wait()

        // Revoking the old holder after its lease finished must not disturb a later lease.
        let secondToken = fields(wait { lender.lease(id, for: secondHandle, $0) })["token"] as? String ?? ""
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

        func commitBody(count: UInt32, pages: [(UInt32, Data)]) -> Data {
            var body = Data()
            var bigCount = count.bigEndian
            var bigWritten = UInt32(pages.count).bigEndian
            withUnsafeBytes(of: &bigCount) { body.append(contentsOf: $0) }
            withUnsafeBytes(of: &bigWritten) { body.append(contentsOf: $0) }
            for (number, bytes) in pages {
                var bigNumber = number.bigEndian
                withUnsafeBytes(of: &bigNumber) { body.append(contentsOf: $0) }
                body.append(bytes)
            }
            return body
        }

        let duplicatePages = commitBody(count: 2, pages: [(1, Data(repeating: 1, count: 16)), (1, Data(repeating: 2, count: 16))])
        XCTAssertNil(DatabaseLender.pages(duplicatePages))
        let writtenExceedsCount = commitBody(count: 1, pages: [(1, Data(repeating: 1, count: 16)), (2, Data(repeating: 2, count: 16))])
        XCTAssertNil(DatabaseLender.pages(writtenExceedsCount))
        let validMulti = commitBody(count: 2, pages: [(2, Data(repeating: 2, count: 16)), (1, Data(repeating: 1, count: 16))])
        let parsed = DatabaseLender.pages(validMulti)
        XCTAssertEqual(parsed?.numbers, [2, 1])
        XCTAssertEqual(parsed?.count, 2)
    }

    func testCommitDirectlyRejectsDuplicateAndExcessPages() {
        final class RejectingCommitPages: EnginePages, @unchecked Sendable {
            var open = false, rolled = 0
            func begin() -> (size: Int, count: Int, version: Int)? { open = true; return (16, 2, 1) }
            func read(first: Int, count: Int) -> Data? { nil }
            func commit(_ numbers: [UInt32], _ data: Data, count: Int) -> Bool { XCTFail("invalid commit must be rejected before EnginePages.commit"); return false }
            func rollback() { if open { rolled += 1 }; open = false }
            func copy(to path: String) -> Bool { false }
            func close() {}
        }

        let path = self.path
        for (numbers, data, count) in [
            ([UInt32(1), UInt32(1)], Data(repeating: 9, count: 32), 2),
            ([UInt32(1), UInt32(2)], Data(repeating: 9, count: 32), 1),
            ([UInt32(0)], Data(repeating: 9, count: 16), 2),
            ([UInt32(3)], Data(repeating: 9, count: 16), 2),
            ([UInt32(1)], Data(repeating: 9, count: 16), Int(UInt32.max) + 1),
        ] {
            let pages = RejectingCommitPages()
            let custom = DatabaseLender(run: thread.run, path: { path }, open: { _ in pages }, idle: 0.3, most: 0.9)
            let id = fields(wait { custom.open($0) })["database"] as? String ?? ""
            let token = fields(wait { custom.lease(id, $0) })["token"] as? String ?? ""
            let answer = wait { custom.ask(token, .commit(numbers, data, count: count), $0) }
            XCTAssertEqual(answer.status, 409, "\(numbers) / \(count)")
            thread.wait()
            XCTAssertFalse(pages.open)
            XCTAssertEqual(pages.rolled, 1)
        }
    }

    func testDeinitClosesOpenPages() {
        final class ThreadCheckingPages: EnginePages, @unchecked Sendable {
            private let lock = NSLock()
            private var openedThreadValue: ObjectIdentifier?
            private var closedThreadValue: ObjectIdentifier?
            var openedThread: ObjectIdentifier? { lock.withLock { openedThreadValue } }
            var closedThread: ObjectIdentifier? { lock.withLock { closedThreadValue } }
            func recordOpen() { lock.withLock { openedThreadValue = ObjectIdentifier(Thread.current) } }
            func begin() -> (size: Int, count: Int, version: Int)? { nil }
            func read(first: Int, count: Int) -> Data? { nil }
            func commit(_ numbers: [UInt32], _ data: Data, count: Int) -> Bool { false }
            func rollback() {}
            func copy(to path: String) -> Bool { false }
            func close() { lock.withLock { closedThreadValue = ObjectIdentifier(Thread.current) } }
        }

        let pages = ThreadCheckingPages()
        let path = self.path
        let callerThread = ObjectIdentifier(Thread.current)
        do {
            let local = DatabaseLender(run: thread.run, path: { path }, open: { _ in
                pages.recordOpen()
                return pages
            }, idle: 0.3, most: 0.9)
            XCTAssertEqual(wait { local.open($0) }.status, 200)
            thread.wait()
            XCTAssertNil(pages.closedThread)
        }
        thread.wait()
        XCTAssertNotNil(pages.openedThread)
        XCTAssertNotEqual(pages.openedThread, callerThread)
        XCTAssertEqual(pages.closedThread, pages.openedThread, "deallocating DatabaseLender must close open EnginePages on the engine thread")
        XCTAssertNotEqual(pages.closedThread, callerThread, "deinit must not close EnginePages synchronously on the deallocating caller thread")
    }

    func testServeRollbackDoesNotHoldLockAndRefusesQueuedReplies() {
        final class ReentrantRollbackPages: EnginePages, @unchecked Sendable {
            weak var lender: DatabaseLender?
            var open = false, rolled = 0, readDatabaseDuringRollback = false
            var rollbackEntered: DispatchSemaphore?
            var rollbackRelease: DispatchSemaphore?
            func begin() -> (size: Int, count: Int, version: Int)? { open = true; return (16, 2, 1) }
            func read(first: Int, count: Int) -> Data? { Data(repeating: 1, count: 16) }
            func commit(_ numbers: [UInt32], _ data: Data, count: Int) -> Bool { false }
            func rollback() {
                if open { rolled += 1 }
                open = false
                _ = lender?.database
                lender?.revoke("nonexistent")
                readDatabaseDuringRollback = true
                rollbackEntered?.signal()
                _ = rollbackRelease?.wait(timeout: .now() + 2)
            }
            func copy(to path: String) -> Bool { false }
            func close() {}
        }

        let pages = ReentrantRollbackPages()
        let path = self.path
        let custom = DatabaseLender(run: thread.run, path: { path }, open: { _ in pages }, idle: 0.08, most: 0.3)
        pages.lender = custom
        let id = fields(wait { custom.open($0) })["database"] as? String ?? ""
        _ = fields(wait { custom.lease(id, $0) })["token"] as? String ?? ""
        thread.wait()
        XCTAssertEqual(pages.rolled, 1)
        XCTAssertTrue(pages.readDatabaseDuringRollback)

        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let endPages = ReentrantRollbackPages()
        endPages.rollbackEntered = entered
        endPages.rollbackRelease = release
        let endLender = DatabaseLender(run: thread.run, path: { path }, open: { _ in endPages }, idle: 3, most: 15)
        endPages.lender = endLender
        let endId = fields(wait { endLender.open($0) })["database"] as? String ?? ""
        let token = fields(wait { endLender.lease(endId, $0) })["token"] as? String ?? ""
        let ended = expectation(description: "end answered")
        let queued = expectation(description: "queued read refused")
        let queuedStatus = Box()
        endLender.ask(token, .end) { answer in
            XCTAssertEqual(answer.status, 200)
            ended.fulfill()
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
        endLender.ask(token, .read(first: 1, count: 1)) { answer in
            queuedStatus.answer = answer
            queued.fulfill()
        }
        release.signal()
        wait(for: [ended, queued], timeout: 3)
        XCTAssertEqual(queuedStatus.answer.status, 409)
        thread.wait()
    }

    func testAnswerRejectsPercentEncodedPathsAndAmbiguousOrMissingQueries() {
        XCTAssertNil(DatabaseLender.route(for: URL(string: "instant-record://app/%69nstant_record_database/open")!))
        XCTAssertEqual(DatabaseLender.route(for: URL(string: "instant-record://app/instant_record_database/open")!), "open")
        XCTAssertEqual(DatabaseLender.route(for: URL(string: "instant-record://app/instant_record_database/open/")!), "open/")
        XCTAssertEqual(DatabaseLender.route(for: URL(string: "instant-record://app/instant_record_database/%6Fpen")!), "%6Fpen")

        for raw in [
            "instant-record://app/%69nstant_record_database/open",
            "instant-record://app/instant_record_database/%6Fpen",
            "instant-record://app/instant_record_database/open/",
            "instant-record://app/instant_record_database/lease/extra",
        ] {
            let url = URL(string: raw)!
            XCTAssertFalse(lender.answer(url, body: Data(), from: nil, wanted: { true }) { _ in XCTFail("should not answer \(raw)") }, raw)
        }

        for raw in [
            "instant-record://app/instant_record_database/lease",
            "instant-record://app/instant_record_database/lease?database=",
            "instant-record://app/instant_record_database/lease?database=a&database=b",
            "instant-record://app/instant_record_database/read?token=any&first=1&first=2&count=1",
            "instant-record://app/instant_record_database/read?token=any&first=1&count=1&count=2",
        ] {
            let url = URL(string: raw)!
            XCTAssertEqual(wait { XCTAssertTrue(lender.answer(url, body: Data(), from: nil, wanted: { true }, $0)) }.status, 400, raw)
        }

        let live = lease(opened())
        let validCommit = Data([0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0, 1]) + Data(repeating: 9, count: 16)
        for (raw, body) in [
            ("instant-record://app/instant_record_database/read?first=1&count=1", Data()),
            ("instant-record://app/instant_record_database/read?token=&first=1&count=1", Data()),
            ("instant-record://app/instant_record_database/read?token=\(live)&token=other&first=1&count=1", Data()),
            ("instant-record://app/instant_record_database/read?token=other&token=\(live)&first=1&count=1", Data()),
            ("instant-record://app/instant_record_database/commit", validCommit),
            ("instant-record://app/instant_record_database/commit?token=\(live)&token=other", validCommit),
            ("instant-record://app/instant_record_database/end", Data()),
            ("instant-record://app/instant_record_database/end?token=\(live)&token=other", Data()),
        ] {
            let url = URL(string: raw)!
            XCTAssertEqual(wait { XCTAssertTrue(lender.answer(url, body: body, from: nil, wanted: { true }, $0)) }.status, 409, raw)
        }
        XCTAssertEqual(wait { lender.ask(live, .read(first: 1, count: 1), $0) }.status, 200, "rejected duplicate-token calls must not end the live lease")
        let commitURL = URL(string: "instant-record://app/instant_record_database/commit?token=\(live)")!
        XCTAssertEqual(wait { XCTAssertTrue(lender.answer(commitURL, body: validCommit, from: nil, wanted: { true }, $0)) }.status, 200)
        thread.wait()
        XCTAssertEqual(made[0].pages[0], Data(repeating: 9, count: 16))

        let wrongSizeToken = lease(opened())
        let wrongSizeCommit = Data([0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0, 1]) + Data(repeating: 8, count: 15)
        let wrongSizeURL = URL(string: "instant-record://app/instant_record_database/commit?token=\(wrongSizeToken)")!
        XCTAssertEqual(wait { XCTAssertTrue(lender.answer(wrongSizeURL, body: wrongSizeCommit, from: nil, wanted: { true }, $0)) }.status, 409)
        thread.wait()
        XCTAssertFalse(made[0].open)
    }

    func testWroteCallbackDoesNotRetainOrDeallocateClientOffMain() {
        final class DeinitProbe {
            private let onDeinit: @Sendable (Bool) -> Void
            init(_ onDeinit: @escaping @Sendable (Bool) -> Void) { self.onDeinit = onDeinit }
            deinit { onDeinit(Thread.isMainThread) }
        }

        let deinitOnMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let deallocated = DispatchSemaphore(value: 0)
        let enteredWrote = DispatchSemaphore(value: 0)
        let clientReleased = DispatchSemaphore(value: 0)
        let wroteRanOffMain = OSAllocatedUnfairLock(initialState: false)
        let receivedMatchesID = OSAllocatedUnfairLock(initialState: false)

        var client: DeinitProbe? = DeinitProbe { onMain in
            deinitOnMain.withLock { $0 = onMain }
            deallocated.signal()
        }
        let expectedID = ObjectIdentifier(client!)
        let handle = DatabaseLender.ClientHandle(client!)

        lender.wrote = { received in
            wroteRanOffMain.withLock { $0 = !Thread.isMainThread }
            receivedMatchesID.withLock { $0 = (received?.id == expectedID) }
            enteredWrote.signal()
            _ = clientReleased.wait(timeout: .now() + 2)
        }

        let id = opened()
        let token = fields(wait { lender.lease(id, for: handle, $0) })["token"] as? String ?? ""
        XCTAssertEqual(wait { lender.ask(token, .commit([1], Data(repeating: 9, count: 16), count: 2), $0) }.status, 200)
        XCTAssertEqual(enteredWrote.wait(timeout: .now() + 2), .success)

        // Drop the only strong reference on the main thread while `wrote` is still active on EngineThread.
        client = nil
        XCTAssertEqual(deallocated.wait(timeout: .now() + 2), .success, "client must deallocate immediately on main without being retained by EngineThread")
        XCTAssertEqual(deinitOnMain.withLock { $0 }, true, "client deinit must run on the main thread")

        clientReleased.signal()
        thread.wait()

        XCTAssertTrue(wroteRanOffMain.withLock { $0 })
        XCTAssertTrue(receivedMatchesID.withLock { $0 })
        XCTAssertNil(handle.resolve(), "weak client handle must resolve to nil once client deallocated on main")
    }

    private func asyncAnswer(_ ask: (@escaping DatabaseLender.Reply) -> Void) async -> DatabaseLender.Answer {
        await withCheckedContinuation { done in
            ask { answer in
                done.resume(returning: answer)
            }
        }
    }

    func testOperationsAfterThreadStopCompleteImmediatelyWithoutHanging() async {
        let openAnswer = await asyncAnswer { lender.open($0) }
        let id = fields(openAnswer)["database"] as? String ?? ""
        XCTAssertFalse(id.isEmpty)

        thread.stop()
        thread.wait()

        // open -> .busy (503)
        let postStopOpen = await asyncAnswer { lender.open($0) }
        XCTAssertEqual(postStopOpen, .busy)

        // lease with wanted == true -> .gone (410)
        let postStopLease = await asyncAnswer { lender.lease(id, $0) }
        XCTAssertEqual(postStopLease, .gone)

        // lease with wanted == false -> does not reply
        let unwantedReplied = Flag()
        lender.lease(id, wanted: { false }) { _ in unwantedReplied.on = true }
        XCTAssertFalse(unwantedReplied.on)

        // copy -> false (no leaked continuation)
        let copyPath = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path
        let copied = await lender.copy(to: copyPath)
        XCTAssertFalse(copied)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copyPath))
    }

    func testCloseDuringInFlightLeaseBeginRollsBackAndRepliesGoneWithoutServing() {
        let id = opened()
        XCTAssertFalse(id.isEmpty)
        guard let pages = made.last else { return XCTFail("expected opened pages") }

        let enteredBegin = DispatchSemaphore(value: 0)
        let releaseBegin = DispatchSemaphore(value: 0)
        pages.onBegin = {
            enteredBegin.signal()
            _ = releaseBegin.wait(timeout: .now() + 2)
        }

        let leaseDone = expectation(description: "lease answered .gone")
        let answerBox = Box()
        lender.lease(id) { answer in
            answerBox.answer = answer
            leaseDone.fulfill()
        }

        XCTAssertEqual(enteredBegin.wait(timeout: .now() + 2), .success)
        lender.close()
        releaseBegin.signal()

        wait(for: [leaseDone], timeout: 2)
        thread.wait()

        XCTAssertEqual(answerBox.answer, .gone, "closing during begin() must reject the in-flight lease with .gone instead of entering serve()")
        XCTAssertEqual(pages.rolled, 1, "in-flight begin() must roll back when closed before token publication")
        XCTAssertFalse(pages.open)
        XCTAssertEqual(wait { lender.open($0) }, .busy)
    }

    func testDeinitAfterThreadStopStillClosesOpenPages() {
        let localThread = EngineThread()
        let pages = MemoryPages()
        let path = self.path
        do {
            let local = DatabaseLender(run: localThread.run, path: { path }, open: { _ in pages }, idle: 0.3, most: 0.9)
            XCTAssertEqual(wait { local.open($0) }.status, 200)
            localThread.stop()
            localThread.wait()
            XCTAssertFalse(pages.closed)
        }
        XCTAssertTrue(pages.closed, "deallocating DatabaseLender after EngineThread.stop() must still close open EnginePages")
    }

    func testCloseClearsDatabaseAndDrainsQueuedAsksWithoutDoubleReply() {
        // 1. close() clears lender.database immediately.
        let id = opened()
        XCTAssertEqual(lender.database, id)
        lender.close()
        XCTAssertNil(lender.database, "close() must clear database so callers do not observe a stale UUID")

        // 2. close() drains asks queued before serve() starts and never double-replies when serve() exits or close() repeats.
        let pages = MemoryPages()
        let path = self.path
        let firstReplies = OSAllocatedUnfairLock<[Int]>(initialState: [])
        let secondReplies = OSAllocatedUnfairLock<[Int]>(initialState: [])
        let observedBeforeServe = OSAllocatedUnfairLock<(first: [Int], second: [Int], dbAfterClose: String?)>(
            initialState: ([], [], "unset")
        )
        do {
            let target = DatabaseLender(run: thread.run, path: { path }, open: { _ in pages }, idle: 3, most: 15)
            let activeId = fields(wait { target.open($0) })["database"] as? String ?? ""
            XCTAssertEqual(target.database, activeId)

            let leaseFinished = expectation(description: "lease callback completed")
            target.lease(activeId) { answer in
                // Runs synchronously on the engine thread BEFORE serve() starts.
                guard let token = answer.token else {
                    XCTFail("expected lease token")
                    leaseFinished.fulfill()
                    return
                }
                target.ask(token, .read(first: 1, count: 1)) { reply in
                    firstReplies.withLock { $0.append(reply.status) }
                }
                target.ask(token, .read(first: 2, count: 1)) { reply in
                    secondReplies.withLock { $0.append(reply.status) }
                }
                target.close()
                observedBeforeServe.withLock {
                    $0 = (firstReplies.withLock { $0 }, secondReplies.withLock { $0 }, target.database)
                }
                leaseFinished.fulfill()
            }

            wait(for: [leaseFinished], timeout: 3)
            thread.wait()

            // Idempotent second close must not double-reply.
            target.close()
        }
        thread.wait()

        let snapshot = observedBeforeServe.withLock { $0 }
        XCTAssertNil(snapshot.dbAfterClose, "close() must clear database synchronously")
        XCTAssertEqual(snapshot.first, [409], "close() must drain and refuse queued asks even before serve() runs")
        XCTAssertEqual(snapshot.second, [409], "close() must drain and refuse every queued ask")
        XCTAssertEqual(firstReplies.withLock { $0 }, [409], "serve() and deinit must not double-reply drained asks")
        XCTAssertEqual(secondReplies.withLock { $0 }, [409], "serve() and deinit must not double-reply drained asks")
        XCTAssertEqual(pages.rolled, 1)
        XCTAssertFalse(pages.open)
        XCTAssertTrue(pages.closed)

        // 3. close() during in-flight ensure()/open() does not leave a stale database UUID or leaked pages.
        let enteredOpen = DispatchSemaphore(value: 0)
        let releaseOpen = DispatchSemaphore(value: 0)
        let latePages = MemoryPages()
        let racingLender = DatabaseLender(run: thread.run, path: { path }, open: { _ in
            enteredOpen.signal()
            _ = releaseOpen.wait(timeout: .now() + 2)
            return latePages
        }, idle: 0.3, most: 0.9)

        let openDone = expectation(description: "racing open answered")
        let openAnswer = Box()
        racingLender.open { answer in
            openAnswer.answer = answer
            openDone.fulfill()
        }
        XCTAssertEqual(enteredOpen.wait(timeout: .now() + 2), .success)
        racingLender.close()
        XCTAssertNil(racingLender.database)
        releaseOpen.signal()
        wait(for: [openDone], timeout: 3)
        thread.wait()

        XCTAssertEqual(openAnswer.answer, .busy)
        XCTAssertNil(racingLender.database, "in-flight ensure() must not republish database after close()")
        XCTAssertTrue(latePages.closed, "in-flight ensure() must close newly opened pages when closed concurrently")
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

    private var thread: EngineThread!
    private var pages: LocalPages!
    private let web = WKWebView()

    override func setUp() async throws {
        thread = EngineThread()
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try? Data("x".utf8).write(to: file)
        pages = LocalPages(app: nil, server: URL(string: "http://localhost:1")!, bundled: nil)
        pages.lender = DatabaseLender(run: thread.run, path: { file.path }, open: { _ in MemoryPages() }, idle: 0.3, most: 0.9)
        pages.turn(to: (file, .init(number: 1, requires: 1, routes: [], files: [:])), shares: true)
    }

    override func tearDown() async throws {
        pages?.lender?.close()
        pages = nil
        thread?.stop()
        thread?.wait()
        thread = nil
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

    func testBridgeRejectsPercentEncodedAndTrailingSlashRoutesConsistently() async {
        let invalidPaths = [
            "/instant_record_database/%6Fpen",
            "/instant_record_database/open/",
            "/%69nstant_record_database/open",
            "/instant_record_database/%73ync",
            "/instant_record_database/sync/",
            "/%69nstant_record_database/sync",
        ]

        for shares in [true, false] {
            pages.turn(to: pages.release, shares: shares)
            let open = await ask("/instant_record_database/open")
            XCTAssertEqual(open.status, 200, "literal open must succeed when shares == \(shares)")
            let sync = await ask("/instant_record_database/sync")
            XCTAssertEqual(sync.status, 200, "literal sync must succeed when shares == \(shares)")

            for path in invalidPaths {
                let said = await ask(path)
                XCTAssertEqual(said.status, 404, "\(path) must be rejected when shares == \(shares)")
            }
        }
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
