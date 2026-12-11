import XCTest
@testable import InstantRecordNative

final class WriteStatusTests: XCTestCase {
    private let mailbox = Route("mailbox", ["member": "maya", "inbox": "support"])

    private func host(_ engine: FakeEngine, _ clock: ManualClock = ManualClock(), offline: Bool = false) -> AppHost {
        AppHost(engine: engine, root: mailbox, store: { _ in AppHost.Store(database: "/tmp/support.sqlite3", endpoint: "http://example.test/support") },
                exchange: { _ in offline ? Transport.offline : "200\n{}" }, clock: clock, reachability: ManualReachability())
    }

    func testFactsAreRead() {
        let status = WriteStatus([
            "state": "returned", "label": "Not accepted.", "type": "Note", "id": "n-1", "at": "2026-11-28T10:00:00.123456Z", "release_at": "",
            "reason": "Title is not allowed", "returned": "2", "actions": "amend retry let_go", "wrote:title": "reject me", "wrote:state": "open",
        ])
        XCTAssertEqual(.returned, status.state)
        XCTAssertEqual("n-1", status.recordId)
        XCTAssertNotNil(status.at)
        XCTAssertNil(status.releaseAt)
        XCTAssertEqual(["amend", "retry", "let_go"], status.actions)
        XCTAssertEqual(["title": "reject me", "state": "open"], status.wrote)
        XCTAssertFalse(status.unsettled)
        XCTAssertEqual(.none, WriteStatus([:]).state)
        XCTAssertEqual(.none, WriteStatus(["state": "of a later version"]).state)
    }

    func testAHeldWriteWaitsOnceItsTimeIsUpAndOffersNothing() throws {
        let status = WriteStatus(["state": "held", "id": "n-1", "type": "Note", "release_at": "2026-11-28T10:00:00.000000Z", "actions": "amend let_go"])
        let release = try XCTUnwrap(status.releaseAt)
        XCTAssertEqual(status, status.after(release.addingTimeInterval(-1)))
        let later = status.after(release)
        XCTAssertEqual(.waiting, later.state)
        XCTAssertTrue(later.actions.isEmpty)
    }

    func testEachActionReachesTheEngineAndTheScreensAreDrawnAgain() {
        let engine = FakeEngine()
        let clock = ManualClock()
        let host = host(engine, clock)
        host.start()
        host.settle()
        engine.calls = []

        host.changeWrite(.letGo, type: "Note", id: "n-1")
        host.settle()
        XCTAssertEqual(["notices write_let_go n-1", "render mailbox inbox=support,member=maya"], engine.calls.filter { !$0.hasPrefix("sync") && !$0.hasPrefix("cursor") })

        engine.calls = []
        host.changeWrite(.amend, type: "Note", id: "n-1", overrides: ["title": "New"])
        host.changeWrite(.retry, type: "Note", id: "n-2")
        host.settle()
        XCTAssertTrue(engine.calls.contains("notices write_amend n-1"))
        XCTAssertTrue(engine.calls.contains("notices write_retry n-2"))
        XCTAssertTrue(clock.waiting, "what was sent again goes to the server soon")
    }

    func testAnActionTheLibraryRefusesSaysWhy() {
        let engine = FakeEngine()
        engine.noticesResponses["write_amend"] = "{\"ok\":false,\"error\":\"Title can't be blank\"}"
        let host = host(engine)
        host.start()
        host.settle()
        var said: String?
        host.changeWrite(.amend, type: "Note", id: "n-1", overrides: ["title": ""]) { said = $0 }
        host.settle()
        XCTAssertEqual("Title can't be blank", said)
        XCTAssertEqual("Title can't be blank", host.status.error)
    }

    // An accepted write changes no record. Screens are drawn after every pass.
    func testAPageThatShowsAWaitingWriteIsDrawnAgainAfterEachPassThatPushedUntilItDoesNot() async {
        let drawn = await pageChanges("<p data-write-state=\"waiting\">")
        XCTAssertEqual(2, drawn)
        let over = await pageChanges("<p data-write-state=\"waiting\">", later: "<p data-write-state=\"settled\">")
        XCTAssertEqual(1, over)
        let settled = await pageChanges("<p data-write-state=\"settled\">")
        XCTAssertEqual(0, settled)
        let idle = await pageChanges("<p data-write-state=\"waiting\">", pushing: "")
        XCTAssertEqual(0, idle)
    }

    func testAPageSaysWhetherItShowsAWriteStillToBeAnswered() {
        XCTAssertTrue(WriteForm.shown(in: "<div data-write-state=\"held\">"))
        XCTAssertFalse(WriteForm.shown(in: "<div data-write-state=\"settled\">"))
    }

    func testARefusalIsPutBesideItsFormAndHoldsNoMarkup() throws {
        let form = try XCTUnwrap(WriteForm(path: "/ir/sync_notices/writes/amend", mount: "/ir", body: "record_type=Note&record_id=a%22%5D&mutation_id=m1"))
        XCTAssertEqual("m1", form.mutation)
        let stream = form.failureStream("<b>Title</b> can't")
        XCTAssertTrue(stream.contains("&lt;b>Title&lt;/b> can&#39;t"))
        XCTAssertTrue(stream.contains("[data-write-id=&quot;a\\&quot;]&quot;]"), stream)
    }

    func testAFormGoesBackToAPageOfThisAppOnly() {
        func back(_ to: String) -> String? { WriteForm(path: "/ir/sync_notices/writes/retry", mount: "/ir", body: "record_type=A&record_id=1&return_to=" + to)?.returnTo }
        XCTAssertEqual("/notes", back("/notes"))
        XCTAssertEqual("/", back("//elsewhere.test"))
        XCTAssertEqual("/", back("/%5Celsewhere.test"))
        XCTAssertEqual("/", back("https://elsewhere.test"))
        XCTAssertNil(WriteForm(path: "/ir/sync_notices/writes/retry", mount: "/ir", body: ""))
    }

    @MainActor private func pageChanges(_ body: String, later: String? = nil, pushing: String = "{\"mutations\":[1]}") async -> Int {
        let engine = FakeEngine()
        engine.pageBody = body
        let clock = ManualClock()
        let host = host(engine, clock)
        host.start()
        await settled(host)
        clock.fire()
        await settled(host)
        _ = await host.page("GET /notes HTTP/1.1\r\n\r\n")
        var changes = 0
        host.changed = { changes += 1 }
        for _ in 0..<2 {
            engine.push = pushing
            host.changeWrite(.retry, type: "Note", id: "n-1")
            await settled(host)
            engine.push = pushing
            clock.fire()
            await settled(host)
            if let later {
                engine.pageBody = later
                _ = await host.page("GET /notes HTTP/1.1\r\n\r\n")
            }
        }
        return changes
    }

    // What is left for the main queue runs while this waits.
    private func settled(_ host: AppHost) async {
        struct Box: @unchecked Sendable { let host: AppHost }
        let box = Box(host: host)
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                box.host.settle()
                done.resume()
            }
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
}
