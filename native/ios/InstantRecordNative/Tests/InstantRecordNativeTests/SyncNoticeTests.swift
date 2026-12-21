import XCTest
@testable import InstantRecordNative

final class SyncNoticeTests: XCTestCase {
    private let mailbox = Route("mailbox", ["member": "maya", "inbox": "support"])
    private let billing = Route("mailbox", ["member": "maya", "inbox": "billing"])
    private let support = "http://example.test/maya-support"
    private let sampleNoticeJSON = """
    {"id":"n-1","mutation_id":"m-1","kind":"conflict","record_type":"MailEntry","record_id":"e-1","operation":"update","reason":"Overwritten by a newer server change","attempted_changes":{"id":"e-1","subject":"My draft","server_version":2},"server_attributes":{"id":"e-1","subject":"Teammate edit","server_version":3},"server_version":3,"created_at":"2026-11-21T12:00:00.000000Z"}
    """

    func testNoticeSignalParsesRecordsChangedAndSyncNoticeLines() {
        XCTAssertEqual(NoticeSignal.Parsed(recordsChanged: false, syncNotices: []), NoticeSignal.parse(""))
        XCTAssertEqual(NoticeSignal.Parsed(recordsChanged: true, syncNotices: []), NoticeSignal.parse("records_changed\nMailEntry:e-1"))

        let parsed = NoticeSignal.parse("records_changed\nMailEntry:e-1\nsync_notice:\(sampleNoticeJSON)\nsync_notice:not-json")
        XCTAssertTrue(parsed.recordsChanged)
        XCTAssertEqual(1, parsed.syncNotices.count)
        let notice = parsed.syncNotices[0]
        XCTAssertEqual("n-1", notice.id)
        XCTAssertTrue(notice.isConflict)
        XCTAssertEqual("MailEntry", notice.recordType)
        XCTAssertEqual("Overwritten by a newer server change", notice.reason)
        XCTAssertEqual(3, notice.serverVersion)
        XCTAssertEqual([SyncNotice.FieldDiff(field: "subject", localValue: "My draft", serverValue: "Teammate edit")], notice.fieldDiffs)
    }

    @MainActor
    func testAppHostSurfacesSyncNoticesFromSyncAndStream() async {
        let engine = FakeEngine()
        let clock = ManualClock()
        let network = ManualReachability()
        let host = AppHost(engine: engine, root: mailbox, store: { _ in
            AppHost.Store(database: "/tmp/maya-support.sqlite3", endpoint: self.support)
        }, exchange: { _ in "200\n" }, clock: clock, reachability: network)

        engine.noticeAfter["sync"] = "records_changed\nsync_notice:\(sampleNoticeJSON)"
        host.start()
        await settle(host)
        clock.fire()
        await settle(host)

        XCTAssertEqual(1, host.notices.count)
        XCTAssertEqual("n-1", host.notices.first?.id)

        let rejectedJSON = """
        {"id":"n-2","mutation_id":"m-2","kind":"rejected","record_type":"Issue","record_id":"i-9","operation":"create","reason":"Title is not allowed","attempted_changes":{"title":"reject me"},"server_attributes":{},"server_version":0}
        """
        engine.noticeAfter["stream"] = "records_changed\nsync_notice:\(rejectedJSON)"
        await host.feed("id: 9\ndata: {}\n\n", from: AppHost.Store(database: "/tmp/maya-support.sqlite3", endpoint: support))
        await settle(host)

        XCTAssertEqual(["n-2", "n-1"], host.notices.map(\.id))
    }

    func testAppHostHydratesPersistedNoticesOnBootAndClearsOnDatabaseSwitch() {
        let engine = FakeEngine()
        let clock = ManualClock()
        let network = ManualReachability()
        engine.noticesCount = 1
        engine.noticesResponses["list"] = "{\"ok\":true,\"notices\":[\(sampleNoticeJSON)]}"

        let host = AppHost(engine: engine, root: mailbox, store: { route in
            let inbox = route.params["inbox"] ?? "support"
            return AppHost.Store(database: "/tmp/maya-\(inbox).sqlite3", endpoint: "http://example.test/maya-\(inbox)")
        }, exchange: { _ in "200\n" }, clock: clock, reachability: network)

        host.start()
        host.settle()

        XCTAssertEqual(["n-1"], host.notices.map(\.id))
        XCTAssertTrue(engine.calls.contains("notices list"))

        engine.noticesCount = 0
        host.replace(with: billing)
        host.settle()

        XCTAssertTrue(host.notices.isEmpty)
    }

    func testRetryForkAndDismissResolveNoticesAndScheduleSyncWhenWriting() {
        let engine = FakeEngine()
        let clock = ManualClock()
        let network = ManualReachability()
        engine.noticesCount = 1
        engine.noticesResponses["list"] = "{\"ok\":true,\"notices\":[\(sampleNoticeJSON)]}"
        engine.noticesResponses["retry"] = "{\"ok\":true,\"record_id\":\"e-1\",\"notices\":[]}"
        engine.noticesResponses["fork"] = "{\"ok\":true,\"record_id\":\"e-fork\",\"notices\":[]}"
        engine.noticesResponses["dismiss"] = "{\"ok\":true,\"notices\":[]}"

        let host = AppHost(engine: engine, root: mailbox, store: { _ in
            AppHost.Store(database: "/tmp/maya-support.sqlite3", endpoint: self.support)
        }, exchange: { _ in "200\n" }, clock: clock, reachability: network)

        host.start()
        host.settle()
        clock.fire()
        host.settle()
        engine.calls = []

        host.retryNotice("n-1")
        host.settle()
        XCTAssertTrue(host.notices.isEmpty)
        XCTAssertTrue(engine.calls.contains("notices retry n-1"))
        XCTAssertTrue(clock.waiting, "retry must schedule a sync pass")
        clock.fire()
        host.settle()

        engine.calls = []
        host.forkNotice("n-1")
        host.settle()
        XCTAssertTrue(engine.calls.contains("notices fork n-1"))
        XCTAssertTrue(clock.waiting, "fork must schedule a sync pass")
        clock.fire()
        host.settle()

        engine.calls = []
        host.dismissNotice("n-1")
        host.settle()
        XCTAssertTrue(engine.calls.contains("notices dismiss n-1"))
        XCTAssertFalse(clock.waiting, "dismiss does not need to schedule a sync pass")
    }

    @MainActor
    func testDrawParsesAndMergesSyncNoticesFromActionAndPageWrites() async {
        let engine = FakeEngine()
        let clock = ManualClock()
        let network = ManualReachability()
        let host = AppHost(engine: engine, root: mailbox, store: { _ in
            AppHost.Store(database: "/tmp/maya-support.sqlite3", endpoint: self.support)
        }, exchange: { _ in "200\n" }, clock: clock, reachability: network)

        var changedCount = 0
        host.changed = { changedCount += 1 }

        host.start()
        await settle(host)
        clock.fire()
        await settle(host)
        changedCount = 0

        engine.noticeAfter["action"] = "records_changed\nsync_notice:\(sampleNoticeJSON)"
        host.perform("archive", args: ["id": "m2"], on: mailbox)
        await settle(host)

        XCTAssertEqual(["n-1"], host.notices.map(\.id))
        XCTAssertEqual(1, changedCount)

        let pageNoticeJSON = """
        {"id":"n-page","mutation_id":"m-page","kind":"rejected","record_type":"Order","record_id":"o-1","operation":"update","reason":"Rejected during page write","attempted_changes":{"state":"closed"},"server_attributes":{},"server_version":1}
        """
        engine.pageBody = "ok"
        engine.noticeAfter["request"] = "records_changed\nsync_notice:\(pageNoticeJSON)"
        _ = await host.page("POST /orders HTTP/1.1\r\n\r\n")
        await settle(host)

        XCTAssertEqual(["n-page", "n-1"], host.notices.map(\.id))
        XCTAssertEqual(2, changedCount)
    }

    @MainActor
    private func settle(_ host: AppHost) async {
        host.settle()
        await withCheckedContinuation { done in
            DispatchQueue.main.async { done.resume() }
        }
    }

    @MainActor
    func testSyncAndStreamConsumeNoticeOnceWithoutDroppingCallbacksOrDuplicatingReads() async {
        let engine = NoticeTrackingEngine(consumeOnRead: true)
        let clock = ManualClock()
        let network = ManualReachability()
        let store = AppHost.Store(database: "/tmp/maya-support.sqlite3", endpoint: support)
        let host = AppHost(engine: engine, root: mailbox, store: { _ in store },
                           exchange: { _ in "200\n" }, clock: clock, reachability: network)

        var changedCount = 0
        host.changed = { changedCount += 1 }

        host.start()
        await settle(host)
        clock.fire()
        await settle(host)
        changedCount = 0
        engine.resetNoticeReads()

        engine.noticeAfter["sync"] = "records_changed\nsync_notice:\(sampleNoticeJSON)"
        host.sync()
        clock.fire()
        await settle(host)

        XCTAssertEqual(["n-1"], host.notices.map(\.id))
        XCTAssertEqual(1, changedCount, "sync with consume-on-read notice() must still fire changed callback")
        XCTAssertEqual(["sync"], engine.noticeReadEntries.filter { $0 == "sync" }, "sync must consume engine.notice() once")

        let streamNoticeJSON = """
        {"id":"n-stream","mutation_id":"m-stream","kind":"conflict","record_type":"MailEntry","record_id":"e-2","operation":"update","reason":"Stream conflict","attempted_changes":{"subject":"Mine"},"server_attributes":{"subject":"Theirs"},"server_version":4}
        """
        engine.resetNoticeReads()
        engine.noticeAfter["stream"] = "records_changed\nsync_notice:\(streamNoticeJSON)"
        await host.feed("id: 10\ndata: {}\n\n", from: store)
        await settle(host)

        XCTAssertEqual(["n-stream", "n-1"], host.notices.map(\.id))
        XCTAssertEqual(2, changedCount, "stream with consume-on-read notice() must still fire changed callback")
        XCTAssertEqual(["stream"], engine.noticeReadEntries, "stream must consume engine.notice() exactly once")
    }

    @MainActor
    func testSyncAndStreamWithRetainingNoticeEngineReadNoticeOncePerUpdate() async {
        let engine = NoticeTrackingEngine(consumeOnRead: false)
        let clock = ManualClock()
        let network = ManualReachability()
        let store = AppHost.Store(database: "/tmp/maya-support.sqlite3", endpoint: support)
        let host = AppHost(engine: engine, root: mailbox, store: { _ in store },
                           exchange: { _ in "200\n" }, clock: clock, reachability: network)

        var changedCount = 0
        host.changed = { changedCount += 1 }

        host.start()
        await settle(host)
        clock.fire()
        await settle(host)
        changedCount = 0
        engine.resetNoticeReads()

        engine.noticeAfter["sync"] = "records_changed\nsync_notice:\(sampleNoticeJSON)"
        host.sync()
        clock.fire()
        await settle(host)

        XCTAssertEqual(["n-1"], host.notices.map(\.id))
        XCTAssertEqual(1, changedCount)
        XCTAssertEqual(["sync"], engine.noticeReadEntries.filter { $0 == "sync" }, "sync must not double-read a retaining engine.notice()")

        let streamNoticeJSON = """
        {"id":"n-stream","mutation_id":"m-stream","kind":"conflict","record_type":"MailEntry","record_id":"e-2","operation":"update","reason":"Stream conflict","attempted_changes":{"subject":"Mine"},"server_attributes":{"subject":"Theirs"},"server_version":4}
        """
        engine.resetNoticeReads()
        engine.noticeAfter["stream"] = "records_changed\nsync_notice:\(streamNoticeJSON)"
        await host.feed("id: 11\ndata: {}\n\n", from: store)
        await settle(host)

        XCTAssertEqual(["n-stream", "n-1"], host.notices.map(\.id))
        XCTAssertEqual(2, changedCount)
        XCTAssertEqual(["stream"], engine.noticeReadEntries, "stream must not double-read a retaining engine.notice()")
    }

    func testSyncNoticeAndAppHostValueTypesConformToSendable() async {
        func requireSendable<T: Sendable>(_: T.Type) {}
        requireSendable(SyncNotice.self)
        requireSendable(SyncNotice.FieldDiff.self)
        requireSendable(NoticeSignal.Parsed.self)
        requireSendable(SyncNoticesResponse.self)
        requireSendable(AppHost.Store.self)
        requireSendable(AppHost.Status.self)
        requireSendable(AppHost.Paging.self)

        let parsed = NoticeSignal.parse("records_changed\nsync_notice:\(sampleNoticeJSON)")
        let store = AppHost.Store(database: "/tmp/sendable.sqlite3", endpoint: support)
        let status = AppHost.Status(pending: 1, offline: false, error: "", syncError: "")
        let paging = AppHost.Paging.loading
        let response = try? JSONDecoder().decode(
            SyncNoticesResponse.self,
            from: Data("{\"ok\":true,\"notices\":[\(sampleNoticeJSON)]}".utf8)
        )

        let summary = await Task.detached {
            (
                parsed.syncNotices.first?.fieldDiffs.first?.field,
                response?.ok,
                store.endpoint,
                status.pending,
                paging
            )
        }.value

        XCTAssertEqual("subject", summary.0)
        XCTAssertEqual(true, summary.1)
        XCTAssertEqual(support, summary.2)
        XCTAssertEqual(1, summary.3)
        XCTAssertEqual(.loading, summary.4)
    }

    func testNoticeSignalRequiresExactRecordsChangedHeaderAndHandlesCRLF() {
        for rejected in [
            "records_changed_other",
            "records_changed:foo",
            "records_changed ",
            "records_changed_other\nsync_notice:\(sampleNoticeJSON)",
            "\nrecords_changed",
            "records_changed\r\r\n",
        ] {
            XCTAssertEqual(
                NoticeSignal.Parsed(recordsChanged: false, syncNotices: []),
                NoticeSignal.parse(rejected),
                "unexpected match for \(rejected.debugDescription)"
            )
        }

        XCTAssertEqual(NoticeSignal.Parsed(recordsChanged: true, syncNotices: []), NoticeSignal.parse("records_changed"))
        XCTAssertEqual(NoticeSignal.Parsed(recordsChanged: true, syncNotices: []), NoticeSignal.parse("records_changed\r\n"))

        let secondJSON = """
        {"id":"n-2","kind":"rejected","record_type":"Issue","record_id":"i-2","operation":"create","reason":"Denied"}
        """
        let crlf = "records_changed\r\nMailEntry:e-1\r\nsync_notice:\(sampleNoticeJSON)\r\nsync_notice:\r\nsync_notice:not-json\r\nsync_notice:\(secondJSON)\r\n"
        let parsed = NoticeSignal.parse(crlf)
        XCTAssertTrue(parsed.recordsChanged)
        XCTAssertEqual(["n-1", "n-2"], parsed.syncNotices.map(\.id))
    }

    func testSyncNoticeDecodingAndFieldDiffsEdgeCases() throws {
        let mixedJSON = """
        {"id":"n-mix","kind":"rejected","record_type":"Issue","record_id":"i-1","operation":"update","attempted_changes":{"id":"i-1","title":"New","count":3,"score":1.5,"pinned":true,"empty":"","ignored":null,"nested":{"a":1},"list":[1,2],"same":"keep","updated_at":"2026-11-21"},"server_attributes":{"id":"i-1","title":"Old","same":"keep","server_version":4,"sync_state":"clean","created_at":"2026-11-20"}}
        """
        let decoded = try JSONDecoder().decode(SyncNotice.self, from: Data(mixedJSON.utf8))
        XCTAssertEqual("", decoded.mutationId)
        XCTAssertEqual("", decoded.reason)
        XCTAssertEqual(0, decoded.serverVersion)
        XCTAssertNil(decoded.createdAt)
        XCTAssertTrue(decoded.isRejected)
        XCTAssertFalse(decoded.isConflict)
        XCTAssertEqual("3", decoded.attemptedChanges["count"])
        XCTAssertEqual("1.5", decoded.attemptedChanges["score"])
        XCTAssertEqual("true", decoded.attemptedChanges["pinned"])
        XCTAssertEqual("", decoded.attemptedChanges["empty"])
        XCTAssertNil(decoded.attemptedChanges["ignored"])
        XCTAssertEqual("{\"a\":1}", decoded.attemptedChanges["nested"])
        XCTAssertEqual("[1,2]", decoded.attemptedChanges["list"])
        XCTAssertEqual(
            [
                SyncNotice.FieldDiff(field: "count", localValue: "3", serverValue: nil),
                SyncNotice.FieldDiff(field: "empty", localValue: "", serverValue: nil),
                SyncNotice.FieldDiff(field: "list", localValue: "[1,2]", serverValue: nil),
                SyncNotice.FieldDiff(field: "nested", localValue: "{\"a\":1}", serverValue: nil),
                SyncNotice.FieldDiff(field: "pinned", localValue: "true", serverValue: nil),
                SyncNotice.FieldDiff(field: "score", localValue: "1.5", serverValue: nil),
                SyncNotice.FieldDiff(field: "title", localValue: "New", serverValue: "Old"),
            ],
            decoded.fieldDiffs
        )

        let created = SyncNotice(
            id: "n-create",
            kind: "unknown",
            recordType: "Issue",
            recordId: "i-2",
            operation: "create",
            reason: "Rejected",
            attemptedChanges: ["id": "i-2", "title": "Draft"],
            serverAttributes: [:]
        )
        XCTAssertFalse(created.isConflict)
        XCTAssertFalse(created.isRejected)
        XCTAssertEqual([SyncNotice.FieldDiff(field: "title", localValue: "Draft", serverValue: nil)], created.fieldDiffs)

        let destroyed = SyncNotice(
            id: "n-destroy",
            kind: "conflict",
            recordType: "Issue",
            recordId: "i-3",
            operation: "destroy",
            reason: "Updated on server",
            attemptedChanges: ["ignored": "yes"],
            serverAttributes: ["id": "i-3", "sync_state": "clean", "subject": "Kept", "body": "Hello"]
        )
        XCTAssertEqual(
            [
                SyncNotice.FieldDiff(field: "body", localValue: nil, serverValue: "Hello"),
                SyncNotice.FieldDiff(field: "subject", localValue: nil, serverValue: "Kept"),
            ],
            destroyed.fieldDiffs
        )

        let emptyDestroy = SyncNotice(
            id: "n-destroy-empty",
            kind: "conflict",
            recordType: "Issue",
            recordId: "i-4",
            operation: "destroy",
            reason: "Gone"
        )
        XCTAssertTrue(emptyDestroy.fieldDiffs.isEmpty)
    }

    func testSyncNoticeStructuredJSONColumnsFormatDeterministicallyAndCompareAccurately() throws {
        let json = """
        {
          "id": "n-json",
          "mutation_id": "m-json",
          "kind": "conflict",
          "record_type": "Document",
          "record_id": "d-1",
          "operation": "update",
          "reason": "Structured column conflict",
          "attempted_changes": {
            "id": "d-1",
            "same_meta": {"z": 2, "a": {"d": true, "c": "https://example.test/a/b"}},
            "changed_meta": {"b": [1, null, {"y": false, "x": 0}], "a": {}},
            "tags": ["urgent", "vip"],
            "empty_list": [],
            "empty_obj": {},
            "cleared": null
          },
          "server_attributes": {
            "id": "d-1",
            "same_meta": {"a": {"c": "https://example.test/a/b", "d": true}, "z": 2},
            "changed_meta": {"a": {}, "b": [1, null, {"x": 1, "y": false}]},
            "tags": ["vip", "urgent"],
            "empty_list": ["old"],
            "empty_obj": {"k": "v"}
          },
          "server_version": 5
        }
        """

        let decoded = try JSONDecoder().decode(SyncNotice.self, from: Data(json.utf8))
        XCTAssertEqual("{\"a\":{\"c\":\"https://example.test/a/b\",\"d\":true},\"z\":2}", decoded.attemptedChanges["same_meta"])
        XCTAssertEqual(decoded.attemptedChanges["same_meta"], decoded.serverAttributes["same_meta"])
        XCTAssertEqual("{\"a\":{},\"b\":[1,null,{\"x\":0,\"y\":false}]}", decoded.attemptedChanges["changed_meta"])
        XCTAssertEqual("{\"a\":{},\"b\":[1,null,{\"x\":1,\"y\":false}]}", decoded.serverAttributes["changed_meta"])
        XCTAssertEqual("[\"urgent\",\"vip\"]", decoded.attemptedChanges["tags"])
        XCTAssertEqual("[\"vip\",\"urgent\"]", decoded.serverAttributes["tags"])
        XCTAssertEqual("[]", decoded.attemptedChanges["empty_list"])
        XCTAssertEqual("{}", decoded.attemptedChanges["empty_obj"])
        XCTAssertNil(decoded.attemptedChanges["cleared"])

        XCTAssertEqual(
            [
                SyncNotice.FieldDiff(
                    field: "changed_meta",
                    localValue: "{\"a\":{},\"b\":[1,null,{\"x\":0,\"y\":false}]}",
                    serverValue: "{\"a\":{},\"b\":[1,null,{\"x\":1,\"y\":false}]}"
                ),
                SyncNotice.FieldDiff(field: "empty_list", localValue: "[]", serverValue: "[\"old\"]"),
                SyncNotice.FieldDiff(field: "empty_obj", localValue: "{}", serverValue: "{\"k\":\"v\"}"),
                SyncNotice.FieldDiff(field: "tags", localValue: "[\"urgent\",\"vip\"]", serverValue: "[\"vip\",\"urgent\"]"),
            ],
            decoded.fieldDiffs
        )
    }

    func testSyncNoticePreserves64BitIntegersAndNumericTypes() throws {
        let json = """
        {
          "id": "n-nums",
          "kind": "conflict",
          "record_type": "Metric",
          "record_id": "m-1",
          "operation": "update",
          "reason": "Numeric conflict",
          "attempted_changes": {
            "exact_53_plus_1": 9007199254740993,
            "int64_max": 9223372036854775807,
            "int64_min": -9223372036854775808,
            "uint64_max": 18446744073709551615,
            "flag_true": true,
            "flag_false": false,
            "zero": 0,
            "one": 1,
            "fraction": -0.25,
            "nested_nums": {"b": [true, false, 1, 0, 9007199254740993], "a": 18446744073709551615}
          },
          "server_attributes": {}
        }
        """

        let decoded = try JSONDecoder().decode(SyncNotice.self, from: Data(json.utf8))
        XCTAssertEqual("9007199254740993", decoded.attemptedChanges["exact_53_plus_1"])
        XCTAssertEqual("9223372036854775807", decoded.attemptedChanges["int64_max"])
        XCTAssertEqual("-9223372036854775808", decoded.attemptedChanges["int64_min"])
        XCTAssertEqual("18446744073709551615", decoded.attemptedChanges["uint64_max"])
        XCTAssertEqual("true", decoded.attemptedChanges["flag_true"])
        XCTAssertEqual("false", decoded.attemptedChanges["flag_false"])
        XCTAssertEqual("0", decoded.attemptedChanges["zero"])
        XCTAssertEqual("1", decoded.attemptedChanges["one"])
        XCTAssertEqual("-0.25", decoded.attemptedChanges["fraction"])
        XCTAssertEqual(
            "{\"a\":18446744073709551615,\"b\":[true,false,1,0,9007199254740993]}",
            decoded.attemptedChanges["nested_nums"]
        )

        let signal = NoticeSignal.parse("records_changed\nsync_notice:{\"id\":\"n-utf8\",\"kind\":\"conflict\",\"record_type\":\"Note\",\"record_id\":\"n-9\",\"operation\":\"update\",\"reason\":\"Café\",\"attempted_changes\":{\"meta\":{\"b\":\"✓\",\"a\":[\"héllo\"]}},\"server_attributes\":{\"meta\":{\"a\":[\"héllo\"],\"b\":\"✗\"}}}\n")
        XCTAssertTrue(signal.recordsChanged)
        XCTAssertEqual(1, signal.syncNotices.count)
        XCTAssertEqual(
            [SyncNotice.FieldDiff(field: "meta", localValue: "{\"a\":[\"héllo\"],\"b\":\"✓\"}", serverValue: "{\"a\":[\"héllo\"],\"b\":\"✗\"}")],
            signal.syncNotices[0].fieldDiffs
        )
    }
}

private final class NoticeTrackingEngine: Engine {
    private let base = FakeEngine()
    private let lock = NSLock()
    private let consumeOnRead: Bool
    private var lastEntry = ""
    private var pendingNotice = ""
    private var reads: [String] = []

    init(consumeOnRead: Bool) {
        self.consumeOnRead = consumeOnRead
    }

    var noticeAfter: [String: String] {
        get { base.noticeAfter }
        set { base.noticeAfter = newValue }
    }

    var noticeReadEntries: [String] {
        lock.withLock { reads }
    }

    func resetNoticeReads() {
        lock.withLock { reads = [] }
    }

    func boot(database: String) -> Bool { base.boot(database: database) }
    func open(database: String) -> Bool { base.open(database: database) }
    func error() -> String { base.error() }
    func onExchange(_ answer: @escaping (String) -> String) { base.onExchange(answer) }

    func call(_ entry: String, _ input: String) -> String? {
        let result = base.call(entry, input)
        let notice = base.notice()
        lock.withLock {
            lastEntry = entry
            pendingNotice = notice
        }
        return result
    }

    func notice() -> String {
        lock.withLock {
            reads.append(lastEntry)
            let value = pendingNotice
            if consumeOnRead { pendingNotice = "" }
            return value
        }
    }
}
