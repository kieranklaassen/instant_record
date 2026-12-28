import Combine
import SwiftUI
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
        XCTAssertEqual(0, WriteStatus(["returned": "-3"]).returned)
    }

    func testAHeldWriteWaitsOnceItsTimeIsUpAndOffersNothing() throws {
        let status = WriteStatus([
            "state": "held", "id": "n-1", "type": "Note", "mutation": "m-9",
            "at": "2026-11-28T09:59:50.000000Z", "release_at": "2026-11-28T10:00:00.000000Z",
            "actions": "amend let_go", "wrote:title": "Draft",
        ])
        let release = try XCTUnwrap(status.releaseAt)
        XCTAssertEqual(status, status.after(release.addingTimeInterval(-1)))
        let later = status.after(release)
        XCTAssertEqual(.waiting, later.state)
        XCTAssertTrue(later.actions.isEmpty)
        XCTAssertNil(later.releaseAt)
        XCTAssertEqual(status.at, later.at)
        XCTAssertEqual("m-9", later.mutation)
        XCTAssertEqual(["title": "Draft"], later.wrote)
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
        XCTAssertTrue(stream.contains("&lt;b&gt;Title&lt;/b&gt; can&#39;t"))
        XCTAssertTrue(stream.contains("[data-write-id=&quot;a\\&quot;]&quot;]"), stream)
    }

    func testAFormGoesBackToAPageOfThisAppOnly() {
        func back(_ to: String) -> String? { WriteForm(path: "/ir/sync_notices/writes/retry", mount: "/ir", body: "record_type=A&record_id=1&return_to=" + to)?.returnTo }
        XCTAssertEqual("/notes", back("/notes"))
        XCTAssertEqual("/notes?page=2#top", back("/notes%3Fpage%3D2%23top"))
        XCTAssertEqual("/", back("//elsewhere.test"))
        XCTAssertEqual("/", back("/%5Celsewhere.test"))
        XCTAssertEqual("/", back("https://elsewhere.test"))
        XCTAssertEqual("/", back("/notes%0d%0aLocation:https://evil.test"))
        XCTAssertEqual("/", back("/notes%0a"))
        XCTAssertEqual("/", back("/notes%09"))
        XCTAssertEqual("/", back("/notes%20space"))
        XCTAssertEqual("/", back("/notes%7f"))
        XCTAssertEqual("/", back("/notes%00"))
        XCTAssertEqual("/", back("/notes%c2%85"))
        XCTAssertEqual("/", back("/notes%e2%80%a8"))
        XCTAssertNil(WriteForm(path: "/ir/sync_notices/writes/retry", mount: "/ir", body: ""))
        XCTAssertNil(WriteForm(path: "/ir/sync_notices/writes/retry", mount: "/ir", body: "record_type=&record_id=1"))
        XCTAssertNil(WriteForm(path: "/ir/sync_notices/writes/retry", mount: "/ir", body: "record_type=A&record_id="))
        let parsed = WriteForm(path: "/ir/sync_notices/writes/amend", mount: "/ir", body: "record_type=A&record_id=1&overrides%5B%5D=skip&overrides%5Btitle%5D=Hi")
        XCTAssertEqual(["title": "Hi"], parsed?.overrides)
    }

    func testFailureEscapesMarkupAndSelectorControlChars() throws {
        let form = try XCTUnwrap(WriteForm(path: "/ir/sync_notices/writes/amend", mount: "/ir", body: "record_type=Note%0aBad&record_id=id%0d%09%7f%00&return_to=/notes%3Fa%3D1%26b%3D'2'"))
        let html = form.failure("a & <b>'c'</b> \"d\"")
        XCTAssertTrue(html.contains("a &amp; &lt;b&gt;&#39;c&#39;&lt;/b&gt; &quot;d&quot;"), html)
        XCTAssertTrue(html.contains("href=\"/notes?a=1&amp;b=&#39;2&#39;\""), html)
        let stream = form.failureStream("bad")
        XCTAssertFalse(stream.contains("\n"), stream)
        XCTAssertFalse(stream.contains("\r"), stream)
        XCTAssertTrue(stream.contains("[data-write-type=&quot;Note\\a Bad&quot;]"), stream)
        XCTAssertTrue(stream.contains("[data-write-id=&quot;id\\d \\9 \\7f \\fffd &quot;]"), stream)
    }

    func testAmendFieldsDeduplicatesAndFiltersToWrittenColumns() {
        XCTAssertEqual(
            ["title", "body"],
            WriteStanding.amendFields("title\tbody\ntitle missing", wrote: ["title": "a", "body": "b"])
        )
    }

    func testWriteFormSurvivesMalformedPercentEscapesAndHashesInOtherFields() throws {
        let form = try XCTUnwrap(WriteForm(
            path: "/ir/sync_notices/writes/amend",
            mount: "/ir/",
            body: "record_type=Note&overrides[bad]=100%ZZ&overrides[trailing]=50%&overrides[short]=50%A&overrides[nonutf8]=%FF&overrides[empty]&hash=C#&record_id=n-1&overrides[title]=Hello+World#1&overrides[formula]=a=b&overrides[utf8]=%E2%9C%93"
        ))
        XCTAssertEqual(form.type, "Note")
        XCTAssertEqual(form.id, "n-1")
        XCTAssertEqual(form.overrides["bad"], "100%ZZ")
        XCTAssertEqual(form.overrides["trailing"], "50%")
        XCTAssertEqual(form.overrides["short"], "50%A")
        XCTAssertEqual(form.overrides["nonutf8"], "\u{FFFD}")
        XCTAssertEqual(form.overrides["empty"], "")
        XCTAssertEqual(form.overrides["title"], "Hello World#1")
        XCTAssertEqual(form.overrides["formula"], "a=b")
        XCTAssertEqual(form.overrides["utf8"], "✓")

        let combining = try XCTUnwrap(WriteForm(
            path: "/ir/sync_notices/writes/amend",
            mount: "/ir",
            body: "record_type=Note&\u{0301}ignored=1&record_id=n-2&overrides[title]=\u{0301}a"
        ))
        XCTAssertEqual(combining.type, "Note")
        XCTAssertEqual(combining.id, "n-2")
        XCTAssertEqual(combining.overrides["title"], "\u{0301}a")
    }

    func testWriteFormNormalizesMountSlashes() throws {
        let body = "record_type=Note&record_id=n-1"
        for mount in ["/instant_record", "/instant_record/", "/instant_record//", "/instant_record///", "instant_record", "instant_record//", "//instant_record//"] {
            let form = try XCTUnwrap(
                WriteForm(path: "/instant_record/sync_notices/writes/amend", mount: mount, body: body),
                "expected mount \(mount.debugDescription) to match"
            )
            XCTAssertEqual(form.action, .amend)
            XCTAssertEqual(form.id, "n-1")
        }

        for rootMount in ["", "/", "//", "///"] {
            let form = try XCTUnwrap(
                WriteForm(path: "/sync_notices/writes/retry", mount: rootMount, body: body),
                "expected root mount \(rootMount.debugDescription) to match"
            )
            XCTAssertEqual(form.action, .retry)
        }

        let nested = try XCTUnwrap(WriteForm(path: "/app/ir/sync_notices/writes/let_go", mount: "/app/ir//", body: body))
        XCTAssertEqual(nested.action, .letGo)

        XCTAssertNil(WriteForm(path: "/other/sync_notices/writes/amend", mount: "/instant_record//", body: body))
        XCTAssertNil(WriteForm(path: "/instant_record//sync_notices/writes/amend", mount: "/instant_record//", body: body))
    }

    func testWriteStatusEdgeCasesForEmptyWroteKeyAndAfter() {
        let withEmptyKey = WriteStatus(["state": "held", "id": "n-1", "type": "Note", "wrote:": "ignored", "wrote:title": "Draft", "actions": "amend\tlet_go"])
        XCTAssertEqual(withEmptyKey.wrote, ["title": "Draft"])
        XCTAssertEqual(withEmptyKey.actions, ["amend", "let_go"])
        XCTAssertEqual(withEmptyKey, withEmptyKey.after(Date.distantFuture))

        let returned = WriteStatus([
            "state": "returned", "id": "n-2", "type": "Note",
            "release_at": "2020-01-01T00:00:00.000000Z", "reason": "Rejected", "actions": "retry",
        ])
        XCTAssertEqual(returned, returned.after(Date.distantFuture))
    }

    func testAmendSheetOverridesIncludesOnlyChangedInScopeFields() {
        let original = ["title": "Old", "body": "Keep"]
        let fields = ["title", "body", "missing"]
        XCTAssertEqual([:], AmendSheet.overrides(edited: ["title": "Old", "missing": "", "extra": "New"], original: original, fields: fields))
        XCTAssertEqual(
            ["title": "", "missing": "Added"],
            AmendSheet.overrides(edited: ["title": "", "body": "Keep", "missing": "Added", "extra": "Ignored"], original: original, fields: fields)
        )
    }

    @MainActor
    func testWriteStandingDrawsPastHeldAndReturnedWrites() {
        let engine = FakeEngine()
        let app = host(engine)
        let pastHeld = Node(
            kind: "write", id: "", text: "", action: "", params: [:],
            args: [
                "state": "held", "label": "Held", "type": "Note", "id": "n-1",
                "release_at": "2020-01-01T00:00:00.000000Z", "actions": "amend let_go", "wrote:title": "Draft",
            ],
            props: ["amend": "title title"], children: []
        )
        let returned = Node(
            kind: "write", id: "", text: "", action: "", params: [:],
            args: [
                "state": "returned", "label": "Returned", "type": "Note", "id": "n-2",
                "reason": "Rejected", "actions": "amend retry let_go", "wrote:title": "Bad",
            ],
            props: ["amend": "title title"], children: []
        )
        XCTAssertNotNil(ImageRenderer(content: WriteStanding(node: pastHeld, host: app).frame(width: 300)).cgImage)
        XCTAssertNotNil(ImageRenderer(content: WriteStanding(node: returned, host: app).frame(width: 300)).cgImage)
    }

    @MainActor
    func testAmendSheetControllerSuccessErrorAndEmptyFallback() {
        let controller = AmendSheetController()
        var completions: [@Sendable (String?) -> Void] = []
        var sentPayloads: [[String: String]] = []
        var dismissCount = 0

        XCTAssertFalse(controller.submit([:], send: { payload, done in
            sentPayloads.append(payload)
            completions.append(done)
        }, dismiss: { dismissCount += 1 }))
        XCTAssertFalse(controller.sending)
        XCTAssertTrue(sentPayloads.isEmpty)

        XCTAssertTrue(controller.submit(["title": "New"], send: { payload, done in
            sentPayloads.append(payload)
            completions.append(done)
        }, dismiss: { dismissCount += 1 }))
        XCTAssertTrue(controller.sending)
        XCTAssertEqual("", controller.problem)

        XCTAssertFalse(controller.submit(["title": "Other"], send: { payload, done in
            sentPayloads.append(payload)
            completions.append(done)
        }, dismiss: { dismissCount += 1 }))
        XCTAssertEqual(1, sentPayloads.count)

        completions[0]("")
        XCTAssertFalse(controller.sending)
        XCTAssertEqual("The write could not be changed.", controller.problem)
        XCTAssertEqual(0, dismissCount)

        XCTAssertTrue(controller.submit(["title": "Retry"], send: { payload, done in
            sentPayloads.append(payload)
            completions.append(done)
        }, dismiss: { dismissCount += 1 }))
        XCTAssertTrue(controller.sending)
        XCTAssertEqual("", controller.problem)

        completions[1]("Title is invalid")
        XCTAssertFalse(controller.sending)
        XCTAssertEqual("Title is invalid", controller.problem)
        XCTAssertEqual(0, dismissCount)

        XCTAssertTrue(controller.submit(["title": "Fixed"], send: { payload, done in
            sentPayloads.append(payload)
            completions.append(done)
        }, dismiss: { dismissCount += 1 }))
        XCTAssertTrue(controller.sending)
        XCTAssertEqual("", controller.problem)

        completions[2](nil)
        XCTAssertFalse(controller.sending)
        XCTAssertEqual("", controller.problem)
        XCTAssertEqual(1, dismissCount)
    }

    @MainActor
    func testAmendSheetControllerIgnoresDuplicateAndStaleCallbacks() {
        let controller = AmendSheetController()
        var completions: [@Sendable (String?) -> Void] = []
        var dismissCount = 0

        XCTAssertTrue(controller.submit(["title": "First"], send: { _, done in
            completions.append(done)
        }, dismiss: { dismissCount += 1 }))

        completions[0]("First failed")
        XCTAssertEqual("First failed", controller.problem)
        XCTAssertFalse(controller.sending)

        XCTAssertTrue(controller.submit(["title": "Second"], send: { _, done in
            completions.append(done)
        }, dismiss: { dismissCount += 1 }))
        XCTAssertTrue(controller.sending)
        XCTAssertEqual("", controller.problem)

        completions[0](nil)
        completions[0]("Stale error")
        XCTAssertTrue(controller.sending)
        XCTAssertEqual("", controller.problem)
        XCTAssertEqual(0, dismissCount)

        completions[1](nil)
        completions[1](nil)
        completions[1]("Late error after dismiss")
        XCTAssertFalse(controller.sending)
        XCTAssertEqual("", controller.problem)
        XCTAssertEqual(1, dismissCount)
    }

    @MainActor
    func testAmendSheetControllerIgnoresLateCallbacksAfterInvalidateAndReactivate() {
        let controller = AmendSheetController()
        var firstCompletion: (@Sendable (String?) -> Void)?
        var secondCompletion: (@Sendable (String?) -> Void)?
        var dismissCount = 0

        XCTAssertTrue(controller.submit(["title": "Draft"], send: { _, done in
            firstCompletion = done
        }, dismiss: { dismissCount += 1 }))
        XCTAssertTrue(controller.sending)

        controller.invalidate()
        XCTAssertFalse(controller.sending)

        XCTAssertFalse(controller.submit(["title": "Blocked"], send: { _, _ in
            XCTFail("send must not run while invalidated")
        }, dismiss: { dismissCount += 1 }))

        firstCompletion?(nil)
        firstCompletion?("Late failure")
        XCTAssertEqual(0, dismissCount)
        XCTAssertEqual("", controller.problem)

        controller.activate()
        firstCompletion?(nil)
        XCTAssertEqual(0, dismissCount)

        XCTAssertTrue(controller.submit(["title": "Fresh"], send: { _, done in
            secondCompletion = done
        }, dismiss: { dismissCount += 1 }))
        XCTAssertTrue(controller.sending)
        firstCompletion?(nil)
        XCTAssertTrue(controller.sending)
        XCTAssertEqual(0, dismissCount)

        secondCompletion?(nil)
        XCTAssertFalse(controller.sending)
        XCTAssertEqual(1, dismissCount)
    }

    @MainActor
    func testAmendSheetControllerIgnoresLateCallbacksAfterDeinitAndSynchronousInvalidate() {
        var capturedCompletion: (@Sendable (String?) -> Void)?
        var dismissCount = 0
        weak var weakController: AmendSheetController?

        do {
            let controller = AmendSheetController()
            weakController = controller
            XCTAssertTrue(controller.submit(["title": "Ephemeral"], send: { _, done in
                capturedCompletion = done
            }, dismiss: { dismissCount += 1 }))
        }

        XCTAssertNil(weakController)
        capturedCompletion?(nil)
        XCTAssertEqual(0, dismissCount)

        let syncController = AmendSheetController()
        XCTAssertTrue(syncController.submit(["title": "Sync"], send: { _, done in
            syncController.invalidate()
            done(nil)
        }, dismiss: { dismissCount += 1 }))
        XCTAssertFalse(syncController.sending)
        XCTAssertEqual(0, dismissCount)
    }

    @MainActor
    func testAmendSheetControllerHandlesOffMainCompletionSafely() async {
        let controller = AmendSheetController()
        let dismissed = expectation(description: "dismiss called on main actor")
        var dismissCount = 0

        XCTAssertTrue(controller.submit(["title": "Async"], send: { _, done in
            DispatchQueue.global().async {
                done(nil)
                done("duplicate from background")
            }
        }, dismiss: {
            XCTAssertTrue(Thread.isMainThread)
            dismissCount += 1
            dismissed.fulfill()
        }))

        await fulfillment(of: [dismissed], timeout: 2.0)
        await withCheckedContinuation { resume in
            DispatchQueue.main.async { resume.resume() }
        }
        XCTAssertFalse(controller.sending)
        XCTAssertEqual("", controller.problem)
        XCTAssertEqual(1, dismissCount)
    }

    @MainActor
    func testAmendSheetControllerHandlesOffMainErrorAndEmptyCompletions() async throws {
        let controller = AmendSheetController()
        var dismissCount = 0
        var observedProblems: [String] = []
        var allUpdatesOnMain = true
        let changeCancellable = controller.objectWillChange.sink {
            if !Thread.isMainThread { allUpdatesOnMain = false }
        }
        let problemCancellable = controller.$problem.dropFirst().sink { value in
            if !Thread.isMainThread { allUpdatesOnMain = false }
            observedProblems.append(value)
        }
        defer {
            changeCancellable.cancel()
            problemCancellable.cancel()
        }

        // 1. Off-main error string updates UI state on MainActor and ignores duplicate completions.
        var errorDone: (@Sendable (String?) -> Void)?
        XCTAssertTrue(controller.submit(["title": "Bad"], send: { _, done in
            errorDone = done
        }, dismiss: {
            dismissCount += 1
        }))
        let sendError = try XCTUnwrap(errorDone)
        await withCheckedContinuation { (sent: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                sendError("Title is not allowed")
                sendError(nil)
                sendError("Duplicate error from background")
                sent.resume()
            }
        }
        await withCheckedContinuation { (drained: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { drained.resume() }
        }
        XCTAssertFalse(controller.sending)
        XCTAssertEqual("Title is not allowed", controller.problem)
        XCTAssertEqual(["Title is not allowed"], observedProblems)
        XCTAssertTrue(allUpdatesOnMain)
        XCTAssertEqual(0, dismissCount)

        // 2. Off-main empty-string completion uses the fallback message and ignores duplicate completions.
        var emptyDone: (@Sendable (String?) -> Void)?
        XCTAssertTrue(controller.submit(["title": "Retry"], send: { _, done in
            emptyDone = done
        }, dismiss: {
            dismissCount += 1
        }))
        let sendEmpty = try XCTUnwrap(emptyDone)
        await withCheckedContinuation { (sent: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                sendEmpty("")
                sendEmpty("Late duplicate after empty")
                sendEmpty(nil)
                sent.resume()
            }
        }
        await withCheckedContinuation { (drained: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { drained.resume() }
        }
        XCTAssertFalse(controller.sending)
        XCTAssertEqual("The write could not be changed.", controller.problem)
        XCTAssertEqual(["Title is not allowed", "", "The write could not be changed."], observedProblems)
        XCTAssertTrue(allUpdatesOnMain)
        XCTAssertEqual(0, dismissCount)

        // 3. Off-main completion after invalidate() is ignored via Gate.
        var canceledDone: (@Sendable (String?) -> Void)?
        XCTAssertTrue(controller.submit(["title": "Canceled"], send: { _, done in
            canceledDone = done
        }, dismiss: {
            dismissCount += 1
        }))
        controller.invalidate()
        let sendAfterInvalidate = try XCTUnwrap(canceledDone)
        await withCheckedContinuation { (sent: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                sendAfterInvalidate("Late error after invalidate")
                sendAfterInvalidate(nil)
                sent.resume()
            }
        }
        await withCheckedContinuation { (drained: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { drained.resume() }
        }
        XCTAssertFalse(controller.sending)
        XCTAssertEqual("", controller.problem)
        XCTAssertEqual(["Title is not allowed", "", "The write could not be changed.", ""], observedProblems)
        XCTAssertTrue(allUpdatesOnMain)
        XCTAssertEqual(0, dismissCount)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }

    private func pageChanges(_ body: String, later: String? = nil, pushing: String = "{\"mutations\":[1]}") async -> Int {
        let engine = FakeEngine()
        engine.pageBody = body
        let clock = ManualClock()
        let host = host(engine, clock)
        host.start()
        await Self.settled(host)
        clock.fire()
        await Self.settled(host)
        _ = await host.page("GET /notes HTTP/1.1\r\n\r\n")
        let changes = Counter()
        host.changed = { changes.increment() }
        for _ in 0..<2 {
            engine.push = pushing
            host.changeWrite(.retry, type: "Note", id: "n-1")
            await Self.settled(host)
            engine.push = pushing
            clock.fire()
            await Self.settled(host)
            if let later {
                engine.pageBody = later
                _ = await host.page("GET /notes HTTP/1.1\r\n\r\n")
            }
        }
        return changes.value
    }

    // What is left for the main queue runs while this waits.
    private static func settled(_ host: AppHost) async {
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
