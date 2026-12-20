import Combine
import os
import XCTest
@testable import InstantRecordNative

final class AppHostTests: XCTestCase {
    private let mailbox = Route("mailbox", ["member": "maya", "inbox": "support"])
    private let thread = Route("thread", ["member": "maya", "inbox": "support", "thread": "m2"])
    private let billing = Route("mailbox", ["member": "maya", "inbox": "billing"])
    private var engine = FakeEngine()
    private let clock = ManualClock()
    private let network = ManualReachability()
    private var fetched: [String] = []
    private let lock = NSLock()
    private let support = "http://example.test/maya-support"
    private let renderMailbox = "render mailbox inbox=support,member=maya"

    /// A host whose network is `answer`. Every request it makes is kept, as "METHOD path".
    private func host(leaveWithin: TimeInterval = 1, answer: @escaping (String) -> String = { _ in "200\n" }) -> AppHost {
        let host = AppHost(engine: engine, root: mailbox, store: { route in
            let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
            return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
        }, leaveWithin: leaveWithin, exchange: { request in
            self.lock.withLock { self.fetched.append(String(request.prefix { $0 != "\n" }).replacingOccurrences(of: "http://example.test", with: "")) }
            return answer(request)
        }, clock: clock, reachability: network)
        host.start()
        pass(host)
        return host
    }

    /// Let the planned sync pass run, and its results land.
    private func pass(_ host: AppHost) {
        host.settle()
        clock.fire()
        host.settle()
    }

    /// Async equivalent of `AppHost.settle()` for `@MainActor` async tests,
    /// where `DispatchQueue.main` only drains across suspension points.
    @MainActor
    private func drain(_ host: AppHost) async {
        for _ in 0..<3 {
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            host.thread.wait()
            host.network.sync(flags: .barrier) {}
        }
        host.thread.wait()
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    func testItDrawsFromTheDatabaseBeforeItSyncsAndFetchesOffTheAppsThread() {
        let host = host()

        XCTAssertEqual(["boot /tmp/maya-support.sqlite3", renderMailbox, "sync_plan", "sync " + support, renderMailbox], engine.calls)
        XCTAssertEqual(["GET /maya-support/events?after=7&window=0"], fetched)
        XCTAssertEqual(["GET \(support)/events?after=7&window=0 -> 200"], engine.answered, "the app was not answered from what was fetched")
        XCTAssertEqual(["m2", "m1"], host.screens[mailbox]?.children.map(\.id))
        XCTAssertNil(host.status.message)
    }

    func testADatabaseThatHasNeverSyncedIsFetchedInFullAndSaysSoMeanwhile() {
        engine.bootstrapped = false
        let host = AppHost(engine: engine, root: mailbox, store: { _ in AppHost.Store(database: "/tmp/new.sqlite3", endpoint: self.support) },
                           exchange: { _ in "200\n" }, clock: clock, reachability: network)
        host.start()
        host.settle()
        XCTAssertTrue(host.fetchingFirst)

        pass(host)

        XCTAssertFalse(host.fetchingFirst)
        XCTAssertEqual(["GET \(support)/bootstrap -> 200"], engine.answered)
    }

    func testATapIsPerformedWithItsArgumentsThenDrawnThenSynced() {
        let host = host()
        engine.calls = []
        fetched = []

        host.perform("archive", args: ["id": "m2"], on: mailbox)
        pass(host)

        XCTAssertEqual(["action mailbox inbox=support,member=maya archive id=m2", renderMailbox, "sync_plan", "sync " + support, renderMailbox], engine.calls)
        XCTAssertEqual(["POST /maya-support/mutations", "GET /maya-support/events?after=7&window=0"], fetched)
        XCTAssertEqual(["m1"], host.screens[mailbox]?.children.map(\.id))
        XCTAssertNil(host.status.message)
    }

    func testATapMadeWhileAPassIsFetchingIsPerformedAndDrawnBeforeThePassEnds() {
        let fetching = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let hold = Flag()
        let host = host(answer: { _ in
            if hold.on {
                fetching.signal()
                release.wait()
            }
            return "200\n"
        })
        engine.calls = []
        hold.on = true

        host.sync()
        clock.fire()
        fetching.wait()
        host.perform("archive", args: ["id": "m2"], on: mailbox)
        until(timeout: 5) { engine.calls.contains(renderMailbox) }
        XCTAssertTrue(engine.calls.contains(renderMailbox), "the row left while the network was still out")
        XCTAssertFalse(engine.calls.contains("sync " + support), "the tap waited for the network")
        hold.on = false
        release.signal()
        pass(host)

        XCTAssertEqual(["sync_plan", "action mailbox inbox=support,member=maya archive id=m2", renderMailbox, "sync " + support], Array(engine.calls.prefix(4)))
        XCTAssertEqual(0, host.status.pending, "the tap's write did not go out with a pass of its own")
    }

    func testDuringAPassTheAppIsAnsweredOnlyFromWhatWasFetched() {
        let fetching = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let hold = Flag()
        let host = host(answer: { _ in
            if hold.on {
                fetching.signal()
                release.wait()
            }
            return "200\n"
        })
        engine.answered = []
        fetched = []
        hold.on = true

        // The pass plans with nothing to send. A write is made while it fetches.
        host.sync()
        clock.fire()
        fetching.wait()
        host.perform("archive", args: ["id": "m2"], on: mailbox)
        hold.on = false
        release.signal()
        host.settle()

        XCTAssertEqual(["POST \(support)/mutations -> 0"], engine.answered, "the app was given an answer nobody fetched for that request")
        XCTAssertEqual(["GET /maya-support/events?after=7&window=0"], fetched)
        XCTAssertFalse(host.status.offline, "a request nobody fetched is not the network being down")

        pass(host)

        XCTAssertEqual(["POST /maya-support/mutations", "GET /maya-support/events?after=7&window=0"], Array(fetched.suffix(2)))
        XCTAssertEqual(0, host.status.pending)
    }

    func testAValueWithANewlineASlashAndAQuoteReachesTheAppAsItIs() {
        let odd = "a/b\n\"c\""
        let input = Route("thread", ["thread": odd]).input(action: "reply", args: ["id": odd], values: ["body": odd])
        let object = try? JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any]

        XCTAssertEqual(odd, (object?["params"] as? [String: String])?["thread"])
        XCTAssertEqual(odd, (object?["args"] as? [String: String])?["id"])
        XCTAssertEqual(odd, (object?["values"] as? [String: String])?["body"])
        XCTAssertEqual(["reply", "thread"], [object?["action"] as? String, object?["screen"] as? String])
        XCTAssertNil((try? JSONSerialization.jsonObject(with: Data(Route("thread").input().utf8)) as? [String: Any])?["action"])
    }

    func testTwoRoutesWithTheSameParamsAreTheSameRoute() {
        XCTAssertEqual(Route("mailbox", ["inbox": "support", "member": "maya"]), mailbox)
        XCTAssertNotEqual(Route("mailbox", ["inbox": "support", "member": "maya", "filter": "unread"]), mailbox)
        XCTAssertEqual(mailbox.input(), Route("mailbox", ["inbox": "support", "member": "maya"]).input())
    }

    func testWhatIsTypedGoesWithTheNextActionAsValuesAndIsThenForgotten() {
        let host = host()
        host.path = [thread]
        host.settle()
        engine.calls = []
        host.typed[thread] = ["body": "On it.\n\"Now\""]

        host.perform("reply", on: thread)
        host.settle()

        XCTAssertEqual("action thread inbox=support,member=maya,thread=m2 reply  values body=On it.\n\"Now\"", engine.calls.first)
        XCTAssertNil(host.typed[thread])
    }

    func testWhatIsTypedIsKeptWhenTheActionFailedAndWhenTheScreenIsRedrawn() {
        let host = host()
        host.path = [thread]
        host.settle()
        host.typed[thread] = ["body": "Draft"]
        engine.raises = ["action"]

        host.perform("reply", on: thread)
        host.sync()
        pass(host)

        XCTAssertEqual(["body": "Draft"], host.typed[thread])
    }

    func testSeveralTapsCloseTogetherSyncOnce() {
        let host = host()
        engine.calls = []

        host.perform("archive", args: ["id": "m2"], on: mailbox)
        host.perform("archive", args: ["id": "m1"], on: mailbox)
        host.sync()
        pass(host)

        XCTAssertEqual(1, engine.calls.filter { $0 == "sync " + support }.count)
        XCTAssertEqual(2, engine.calls.filter { $0.hasPrefix("action") }.count)
    }

    func testAPushedScreenIsToldItOpenedBeforeItIsDrawnAndASyncFollows() {
        let host = host()
        engine.calls = []

        host.path.append(thread)
        host.settle()

        XCTAssertEqual(["action thread inbox=support,member=maya,thread=m2 open", renderMailbox, "render thread inbox=support,member=maya,thread=m2"], engine.calls)
        XCTAssertEqual("thread", host.screens[thread]?.text)
        XCTAssertTrue(clock.waiting, "opening may write, and nothing was asked to carry it")
    }

    func testGoingBackTellsNobodyAndDropsTheScreenAndWhatWasTypedThere() {
        let host = host()
        host.path = [thread]
        host.settle()
        host.typed[thread] = ["body": "Draft"]
        engine.calls = []

        host.path = []
        host.settle()

        XCTAssertEqual([renderMailbox], engine.calls)
        XCTAssertNil(host.screens[thread])
        XCTAssertNil(host.typed[thread])
    }

    func testAScreenBroughtUpAsASheetIsToldItOpenedDrawnWithItsParamsAndForgottenWhenPutAway() {
        let host = host()
        let feedback = Route("feedback", ["member": "maya", "inbox": "support"])
        engine.calls = []

        host.sheet = feedback
        host.settle()

        XCTAssertEqual(["action feedback inbox=support,member=maya open", renderMailbox, "render feedback inbox=support,member=maya"], engine.calls)
        XCTAssertEqual("feedback", host.screens[feedback]?.text)
        XCTAssertEqual([], host.path, "a sheet is not pushed")
        XCTAssertNotNil(host.screens[mailbox], "the screen under the sheet is kept")

        host.typed[feedback] = ["note": "Draft"]
        engine.calls = []
        host.sheet = nil
        host.settle()

        XCTAssertEqual([renderMailbox], engine.calls)
        XCTAssertNil(host.screens[feedback])
        XCTAssertNil(host.typed[feedback])
    }

    func testAnotherInboxPutsTheSheetAway() {
        let host = host()
        host.sheet = Route("feedback", ["member": "maya", "inbox": "support"])
        host.settle()

        host.replace(with: billing)
        pass(host)

        XCTAssertNil(host.sheet)
        XCTAssertEqual([billing], Array(host.screens.keys))
    }

    /// Let the main queue run until `holds`, for at most a few seconds.
    private func until(timeout: TimeInterval = 3, _ holds: () -> Bool) {
        let limit = Date().addingTimeInterval(timeout)
        while !holds(), Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    }

    func testWithNothingWaitingAnotherInboxIsOpenedAndDrawnBeforeAnythingIsFetched() {
        let hold = Flag(), release = DispatchSemaphore(value: 0)
        let host = host(answer: { _ in
            if hold.on { release.wait() }
            return "200\n"
        })
        host.path = [thread]
        host.settle()
        engine.push = ""
        engine.calls = []
        fetched = []
        hold.on = true

        // Every fetch from here on hangs. The rows must not wait for one.
        host.replace(with: billing)
        until { host.screens[self.billing] != nil }

        XCTAssertEqual(billing, host.root)
        XCTAssertEqual([], host.path)
        XCTAssertEqual(["b1"], host.screens[billing]?.children.map(\.id))
        XCTAssertEqual(["open /tmp/maya-billing.sqlite3", "render mailbox inbox=billing,member=maya"], Array(engine.calls.prefix(2)))
        XCTAssertFalse(lock.withLock { fetched }.contains { $0.contains("maya-support") }, "the inbox being left was synced first")
        XCTAssertFalse(engine.calls.contains { $0.hasPrefix("sync ") }, "a sync ended before the rows were drawn")

        hold.on = false
        (0..<4).forEach { _ in release.signal() }
        pass(host)

        XCTAssertEqual("sync http://example.test/maya-billing", engine.calls.filter { $0.hasPrefix("sync ") }.last)
        XCTAssertEqual([billing], Array(host.screens.keys))
    }

    func testWritesWaitingGetOneShortPassAndTheSwitchHappensWhateverComesOfIt() {
        let hold = Flag(), release = DispatchSemaphore(value: 0)
        let host = host(leaveWithin: 0.2, answer: { _ in
            if hold.on { release.wait() }
            return "200\n"
        })
        hold.on = true
        host.perform("archive", args: ["id": "m2"], on: mailbox)
        until { self.engine.push != "" }
        engine.calls = []
        fetched = []

        // The server never answers. The switch must not wait for it.
        let asked = Date()
        host.replace(with: billing)
        until { host.root == self.billing && host.screens[self.billing] != nil }
        let took = Date().timeIntervalSince(asked)

        XCTAssertEqual(billing, host.root)
        XCTAssertEqual(["b1"], host.screens[billing]?.children.map(\.id))
        XCTAssertLessThan(took, 1, "leaving waited for the network")
        XCTAssertGreaterThan(took, 0.15, "the waiting writes were given no time at all")
        XCTAssertTrue(lock.withLock { fetched }.contains("POST /maya-support/mutations"), "the waiting write was not tried")
        XCTAssertTrue(engine.calls.contains("open /tmp/maya-billing.sqlite3"))
        XCTAssertFalse(engine.calls.contains("sync http://example.test/maya-support"), "answers for the inbox that was left were handed to the app")

        hold.on = false
        (0..<6).forEach { _ in release.signal() }
        host.settle()
    }

    func testWritesWaitingGoOutBeforeTheSwitchWhenTheServerAnswersInTime() {
        let host = host()
        host.perform("archive", args: ["id": "m2"], on: mailbox)
        host.settle()
        engine.calls = []
        fetched = []

        host.replace(with: billing)
        pass(host)

        XCTAssertEqual(["sync_plan", "sync " + support, "open /tmp/maya-billing.sqlite3"], Array(engine.calls.prefix(3)))
        XCTAssertEqual("POST /maya-support/mutations", lock.withLock { fetched }.first)
        XCTAssertEqual(billing, host.root)
    }

    func testADatabaseThatHasNeverSyncedSaysSoOnArrivalAndOneThatHasDoesNot() {
        let host = host()
        engine.bootstrapped = false

        host.replace(with: billing)
        host.settle()
        XCTAssertTrue(host.fetchingFirst)

        pass(host)
        XCTAssertFalse(host.fetchingFirst)

        host.replace(with: mailbox)
        host.settle()
        XCTAssertFalse(host.fetchingFirst, "a file that has synced before has its mail to show")
    }

    func testAnotherViewOfTheSameDataDoesNotOpenItAgain() {
        let host = host()
        engine.calls = []
        let unread = Route("mailbox", ["member": "maya", "inbox": "support", "filter": "unread"])

        host.replace(with: unread)
        pass(host)

        XCTAssertEqual(unread, host.root)
        XCTAssertFalse(engine.calls.contains { $0.hasPrefix("open") })
        XCTAssertEqual("render mailbox filter=unread,inbox=support,member=maya", engine.calls.first)
    }

    func testADatabaseThatWillNotOpenIsReportedAndTheScreenStaysWhereItWas() {
        let host = host()
        engine.calls = []

        host.replace(with: Route("mailbox", ["member": "maya", "inbox": "locked"]))
        pass(host)

        XCTAssertEqual("ArgumentError: No screen named nowhere", host.status.error)
        XCTAssertEqual(mailbox, host.root)
        XCTAssertEqual(["m2", "m1"], host.screens[mailbox]?.children.map(\.id))
    }

    func testAnAppThatDidNotComeUpStillSyncsOnceADatabaseOpens() {
        engine.boots = false
        let host = host()
        XCTAssertFalse(engine.calls.contains { $0.hasPrefix("sync ") })
        engine.calls = []

        host.replace(with: billing)
        pass(host)

        XCTAssertEqual("sync http://example.test/maya-billing", engine.calls.filter { $0.hasPrefix("sync ") }.last, "the schedule is still waiting for a pass that never ran")
    }

    @MainActor
    func testAPullSyncsAndReturnsOnceThePassHasEndedAndTheScreensAreDrawn() async {
        let host = self.host()
        engine.calls = []

        let pull = Task { await host.refresh() }
        // The pull plans a pass. Wait until it has, then let the time pass.
        for _ in 0..<400 where !clock.waiting { try? await Task.sleep(nanoseconds: 5_000_000) }
        clock.fire()
        let returned = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await pull.value; return true }
            group.addTask { try? await Task.sleep(nanoseconds: 5_000_000_000); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }

        XCTAssertTrue(returned, "the pull never came back")
        XCTAssertEqual(["sync_plan", "sync " + support, renderMailbox], engine.calls)
    }

    func testARefreshAskedForWhileAPassRunsReturnsAfterTheOneThatFollows() {
        let fetching = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let hold = Flag(), returned = Flag()
        let host = host(answer: { _ in
            if hold.on {
                fetching.signal()
                release.wait()
            }
            return "200\n"
        })
        hold.on = true
        host.sync()
        clock.fire()
        fetching.wait()

        Task { @MainActor in
            await host.refresh()
            returned.on = true
        }
        until(timeout: 0.2) { returned.on }
        hold.on = false
        release.signal()
        host.settle()
        XCTAssertEqual(0, clock.planned.last, "refresh() asked for while a pass runs must schedule the follow-up immediately")
        until(timeout: 0.2) { returned.on }
        XCTAssertFalse(returned.on, "it was answered by a pass that had left before it was asked for")

        pass(host)
        until { returned.on }
        XCTAssertTrue(returned.on)
    }

    func testWhatWasTypedGoesWhenSomeoneElseIsAsking() {
        let host = host()
        host.typed[mailbox] = ["note": "Mine alone"]

        host.askerChanged()

        XCTAssertEqual([:], host.typed)
    }

    func testOfflineWithAWriteWaitingIsSaidAndTriedAgainUntilItGoes() {
        var reachable = true
        let host = host(answer: { _ in reachable ? "200\n" : Transport.offline })
        reachable = false

        host.perform("archive", args: ["id": "m2"], on: mailbox)
        pass(host)

        XCTAssertEqual(AppHost.Status(pending: 1, offline: true, error: ""), host.status)
        XCTAssertEqual("Offline. Changes will send when you are back.", host.status.message)
        XCTAssertEqual(["m1"], host.screens[mailbox]?.children.map(\.id), "the row came back")
        XCTAssertEqual(5, clock.planned.last, "nothing is planned to try again")

        pass(host)
        XCTAssertEqual(10, clock.planned.last)

        reachable = true
        pass(host)

        XCTAssertEqual(AppHost.Status(), host.status)
        XCTAssertFalse(clock.waiting)
    }

    func testTheNetworkComingBackSyncsWithoutATouch() {
        var reachable = false
        let host = host(answer: { _ in reachable ? "200\n" : Transport.offline })
        engine.calls = []
        reachable = true

        network.comeBack()
        pass(host)

        XCTAssertTrue(engine.calls.contains("sync " + support))
        XCTAssertFalse(host.status.offline)
        XCTAssertEqual(0, clock.planned.last)
    }

    func testAppHostRetainsReachabilityForItsLifetimeAndReleasesBothCleanly() {
        var reachable = false
        weak var weakHost: AppHost?
        weak var weakReachability: ManualReachability?

        autoreleasepool {
            var host: AppHost? = {
                let localReachability = ManualReachability()
                weakReachability = localReachability
                let created = AppHost(
                    engine: engine,
                    root: mailbox,
                    store: { _ in AppHost.Store(database: "/tmp/maya-support.sqlite3", endpoint: self.support) },
                    exchange: { _ in reachable ? "200\n" : Transport.offline },
                    clock: clock,
                    reachability: localReachability
                )
                weakHost = created
                return created
            }()

            XCTAssertNotNil(weakHost)
            XCTAssertNotNil(weakReachability, "AppHost must retain its reachability monitor")

            if let activeHost = host {
                activeHost.start()
                pass(activeHost)
                XCTAssertTrue(activeHost.status.offline)
                XCTAssertEqual(5, clock.planned.last)

                engine.calls = []
                reachable = true
                weakReachability?.comeBack()
                XCTAssertEqual(0, clock.planned.last)
                pass(activeHost)

                XCTAssertTrue(engine.calls.contains("sync " + support))
                XCTAssertFalse(activeHost.status.offline)
            }

            host = nil
        }

        XCTAssertNil(weakHost, "AppHost must deallocate cleanly without a retain cycle")
        XCTAssertNil(weakReachability, "Reachability must deallocate with AppHost")
    }

    func testAServerThatAnswersAndRefusesIsNamedAndAskedLessOften() {
        var status = "401"
        let host = host(answer: { _ in status + "\nno" })
        XCTAssertEqual("Could not sync: GET /events?after=7&window=0 answered 401", host.status.message)

        host.perform("archive", args: ["id": "m2"], on: mailbox)
        pass(host)

        XCTAssertEqual("Could not sync: POST /mutations answered 401", host.status.syncError)
        XCTAssertEqual("", host.status.error)
        XCTAssertFalse(host.status.offline, "a server that answers is not offline")
        XCTAssertEqual(1, host.status.pending)
        XCTAssertEqual([0.3, 5, 0.3, 10], clock.planned)

        status = "200"
        pass(host)

        XCTAssertEqual(AppHost.Status(), host.status)
    }

    func testAnErrorCanBeDismissedAndComesFirstOnTheLine() {
        XCTAssertEqual("Boom", AppHost.Status(pending: 2, offline: true, error: "Boom", syncError: "Could not sync").message)
        XCTAssertEqual("Could not sync", AppHost.Status(pending: 2, offline: true, error: "", syncError: "Could not sync").message)
        XCTAssertEqual("Offline. Changes will send when you are back.", AppHost.Status(pending: 2, offline: true, error: "").message)
        XCTAssertEqual("2 changes waiting to send", AppHost.Status(pending: 2, offline: false, error: "").message)
        XCTAssertEqual("1 change waiting to send", AppHost.Status(pending: 1, offline: false, error: "").message)
        XCTAssertNil(AppHost.Status().message)

        let host = host()
        engine.raises = ["action"]
        host.perform("archive", args: ["id": "m2"], on: mailbox)
        host.settle()
        XCTAssertEqual("ArgumentError: No screen named nowhere", host.status.message)

        host.dismissError()

        XCTAssertNil(host.status.message)
    }

    func testWhatATapReportedIsStillShownAfterTheNextPassSucceeds() {
        let host = host()
        engine.raises = ["action"]

        host.perform("archive", args: ["id": "m2"], on: mailbox)
        host.settle()
        engine.raises = []
        pass(host)
        host.sync()
        pass(host)

        XCTAssertEqual("ArgumentError: No screen named nowhere", host.status.message, "a pass that went well took the tap's error away")
        XCTAssertEqual("", host.status.syncError)

        host.dismissError()

        XCTAssertNil(host.status.message)
    }

    func testASyncErrorIsClearedByThePassThatSucceedsAndAScreenErrorByTheDrawThatDoes() {
        var status = "500"
        let host = host(answer: { _ in status + "\n" })
        XCTAssertEqual("Could not sync: GET /events?after=7&window=0 answered 500", host.status.message)
        engine.raises = ["render"]
        host.sync()
        pass(host)
        XCTAssertEqual("ArgumentError: No screen named nowhere", host.status.message, "what is wrong with the screen comes first")

        engine.raises = []
        status = "200"
        host.sync()
        pass(host)

        XCTAssertNil(host.status.message)
    }

    func testAScreenThatCannotBeDrawnKeepsTheLastOneAndSaysWhy() {
        let host = host()
        engine.raises = ["render"]

        host.perform("archive", args: ["id": "m2"], on: mailbox)
        host.settle()

        XCTAssertEqual("ArgumentError: No screen named nowhere", host.status.error)
        XCTAssertEqual(["m2", "m1"], host.screens[mailbox]?.children.map(\.id))
    }

    func testATreeThatDoesNotDecodeKeepsTheLastOneAndSaysWhy() {
        let host = host()
        engine.unreadable = true

        host.perform("archive", args: ["id": "m2"], on: mailbox)
        host.settle()

        XCTAssertEqual("The screen mailbox could not be read.", host.status.error)
        XCTAssertEqual(["m2", "m1"], host.screens[mailbox]?.children.map(\.id))
    }

    func testTheNextPageIsFetchedOffTheAppsThreadAndHandedToItWithItsKey() {
        let host = host(answer: { request in request.contains("/records?") ? "200\n{\"records\":[],\"has_more\":false}" : "200\n" })
        engine.calls = []
        fetched = []

        host.loadMore("older:support", query: "type=MailEntry&before_id=m1")
        XCTAssertEqual(.loading, host.paging["older:support"])
        host.loadMore("older:support", query: "type=MailEntry&before_id=m1")
        host.settle()

        XCTAssertEqual(["GET /maya-support/records?type=MailEntry&before_id=m1"], fetched, "it was fetched twice")
        XCTAssertEqual("history", engine.calls.first?.prefix(7).description)
        let handed = try? JSONSerialization.jsonObject(with: Data((engine.calls.first ?? "").dropFirst(8).utf8)) as? [String: String]
        XCTAssertEqual(["key": "older:support", "response": "{\"records\":[],\"has_more\":false}"], handed)
        XCTAssertEqual(renderMailbox, engine.calls.last)
        XCTAssertNil(host.paging["older:support"])
    }

    func testAPageThatCouldNotBeFetchedSaysSoAndCanBeAskedForAgain() {
        var reachable = false
        let host = host(answer: { request in request.contains("/records?") && !reachable ? Transport.offline : "200\n{}" })
        engine.calls = []

        host.loadMore("older:support", query: "type=MailEntry")
        host.settle()
        XCTAssertEqual(.failed, host.paging["older:support"])
        XCTAssertFalse(engine.calls.contains { $0.hasPrefix("history") })

        host.sync()
        pass(host)
        XCTAssertNil(host.paging["older:support"], "the server answered, and the page still says it could not be had")

        host.loadMore("older:support", query: "type=MailEntry")
        host.settle()
        XCTAssertEqual(.failed, host.paging["older:support"])
        reachable = true
        host.loadMore("older:support", query: "type=MailEntry")
        host.settle()

        XCTAssertNil(host.paging["older:support"])
        XCTAssertTrue(engine.calls.contains { $0.hasPrefix("history") })
    }

    func testConsecutiveLoadMoreFromScreensObserverIsNotDroppedAndSuppressesDuplicates() {
        final class PagingEngine: Engine, @unchecked Sendable {
            private let lock = NSLock()
            private var phase = 0
            private var _raisesHistory = false
            var raisesHistory: Bool {
                get { lock.withLock { _raisesHistory } }
                set { lock.withLock { _raisesHistory = newValue } }
            }

            var syncs: Bool { true }
            func boot(database: String) -> Bool { true }
            func open(database: String) -> Bool { true }
            func onExchange(_ answer: @escaping (String) -> String) {}
            func notice() -> String { "" }
            func error() -> String { "HistoryError: failed" }

            func call(_ entry: String, _ input: String) -> String? {
                switch entry {
                case "cursor":
                    return "cursor=1 pending=0 bootstrap=ready identity= notices=0"
                case "sync_plan":
                    return "{\"push\":\"\",\"bootstrap\":false}"
                case "sync":
                    return "unchanged"
                case "history":
                    if raisesHistory { return nil }
                    lock.withLock { phase += 1 }
                    return ""
                case "render":
                    let currentPhase = lock.withLock { phase }
                    let children: String
                    switch currentPhase {
                    case 0:
                        children = """
                        {"kind":"more","id":"older:history","text":"","action":"","params":{},"args":{},"props":{"query":"type=Message&before_id=m50"},"children":[]},
                        {"kind":"row","id":"m50","text":"","action":"","params":{},"args":{},"props":{},"children":[]}
                        """
                    case 1:
                        // Page 1 held replies only: visible rows stay unchanged while `more` advances its query.
                        children = """
                        {"kind":"more","id":"older:history","text":"","action":"","params":{},"args":{},"props":{"query":"type=Message&before_id=r1"},"children":[]},
                        {"kind":"row","id":"m50","text":"","action":"","params":{},"args":{},"props":{},"children":[]}
                        """
                    default:
                        children = """
                        {"kind":"row","id":"history-parent","text":"","action":"","params":{},"args":{},"props":{},"children":[]},
                        {"kind":"row","id":"m50","text":"","action":"","params":{},"args":{},"props":{},"children":[]}
                        """
                    }
                    return "{\"kind\":\"screen\",\"id\":\"\",\"text\":\"channel\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(children)]}"
                default:
                    return ""
                }
            }
        }

        let pagingEngine = PagingEngine()
        let page1Fetching = DispatchSemaphore(value: 0)
        let releasePage1 = DispatchSemaphore(value: 0)
        let holdPage1 = Flag()
        holdPage1.on = true

        let host = AppHost(
            engine: pagingEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/paging-race.sqlite3", endpoint: self.support) },
            exchange: { request in
                let line = String(request.prefix { $0 != "\n" }).replacingOccurrences(of: "http://example.test", with: "")
                self.lock.withLock { self.fetched.append(line) }
                if line.contains("/records?type=Message&before_id=m50"), holdPage1.on {
                    page1Fetching.signal()
                    releasePage1.wait()
                }
                return "200\n{\"records\":[]}"
            },
            clock: clock,
            reachability: network
        )
        host.start()
        pass(host)
        lock.withLock { fetched.removeAll() }

        var observedPagingOnPage1Update: [AppHost.Paging?] = []
        var cancellables: Set<AnyCancellable> = []
        host.$screens
            .sink { screens in
                guard let more = screens[self.mailbox]?.children.first(where: { $0.kind == "more" }),
                      more.prop("query") == "type=Message&before_id=r1" else { return }
                observedPagingOnPage1Update.append(host.paging[more.id])
                // Immediately trigger page 2 in the same turn that `screens` publishes page 1's redraw.
                host.loadMore(more.id, query: more.prop("query"))
            }
            .store(in: &cancellables)

        host.loadMore("older:history", query: "type=Message&before_id=m50")
        XCTAssertEqual(.loading, host.paging["older:history"])
        XCTAssertEqual(page1Fetching.wait(timeout: .now() + 2), .success)

        // Duplicate in-flight call for the same page must still be suppressed.
        host.loadMore("older:history", query: "type=Message&before_id=m50")
        holdPage1.on = false
        releasePage1.signal()

        until(timeout: 5) {
            host.screens[self.mailbox]?.children.map(\.id) == ["history-parent", "m50"]
                && host.paging["older:history"] == nil
        }
        host.settle()

        XCTAssertEqual([nil], observedPagingOnPage1Update, "paging[key] must clear before updated screens publish so consecutive loadMore is not dropped")
        XCTAssertEqual(
            [
                "GET /maya-support/records?type=Message&before_id=m50",
                "GET /maya-support/records?type=Message&before_id=r1",
            ],
            lock.withLock { fetched }
        )
        XCTAssertEqual(["history-parent", "m50"], host.screens[mailbox]?.children.map(\.id))
        XCTAssertNil(host.paging["older:history"])

        // Engine `history` failure must still mark `.failed` and allow retry.
        pagingEngine.raisesHistory = true
        host.loadMore("older:history", query: "type=Message&before_id=retry")
        host.settle()
        XCTAssertEqual(.failed, host.paging["older:history"])
        XCTAssertEqual("HistoryError: failed", host.status.error)

        pagingEngine.raisesHistory = false
        host.loadMore("older:history", query: "type=Message&before_id=retry")
        host.settle()
        XCTAssertNil(host.paging["older:history"])
    }

    func testStaleLoadMoreAfterStoreSwitchIsDiscardedAndDoesNotClobberNewStorePaging() {
        let supportEntered = DispatchSemaphore(value: 0)
        let releaseSupport = DispatchSemaphore(value: 0)
        let supportReturned = DispatchSemaphore(value: 0)
        let billingEntered = DispatchSemaphore(value: 0)
        let releaseBilling = DispatchSemaphore(value: 0)
        let holdSupport = Flag()
        let holdBilling = Flag()
        holdSupport.on = true
        holdBilling.on = true

        let host = host(answer: { request in
            if request.contains("/maya-support/records?") {
                if holdSupport.on {
                    supportEntered.signal()
                    releaseSupport.wait()
                    defer { supportReturned.signal() }
                    return "200\n{\"records\":[\"from-support\"],\"has_more\":false}"
                }
                return "200\n{\"records\":[\"from-support\"],\"has_more\":false}"
            }
            if request.contains("/maya-billing/records?") {
                if holdBilling.on {
                    billingEntered.signal()
                    releaseBilling.wait()
                }
                return "200\n{\"records\":[\"from-billing\"],\"has_more\":false}"
            }
            return "200\n"
        })
        engine.calls = []

        // Start a paging request on the support store and pause it in flight.
        host.loadMore("older:inbox", query: "type=MailEntry&before_id=s1")
        XCTAssertEqual(.loading, host.paging["older:inbox"])
        XCTAssertEqual(supportEntered.wait(timeout: .now() + 2), .success)

        // Switch to the billing store while support's request is still in flight.
        host.replace(with: billing)
        until { host.root == self.billing && host.screens[self.billing] != nil }
        XCTAssertNil(host.paging["older:inbox"], "store switch must clear prior store's paging state")

        // Immediately start paging the same key on the billing store and pause it in flight.
        host.loadMore("older:inbox", query: "type=MailEntry&before_id=b1")
        XCTAssertEqual(.loading, host.paging["older:inbox"])
        XCTAssertEqual(billingEntered.wait(timeout: .now() + 2), .success)

        // Let the stale support response return while billing's request is still loading.
        holdSupport.on = false
        releaseSupport.signal()
        XCTAssertEqual(supportReturned.wait(timeout: .now() + 2), .success)
        host.thread.wait()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))

        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("history ") }, "stale support page must not be handed to billing's engine")
        XCTAssertEqual(.loading, host.paging["older:inbox"], "stale support completion must not overwrite billing's active loading state")

        // Now complete billing's request and verify only billing's payload is applied.
        holdBilling.on = false
        releaseBilling.signal()
        host.settle()

        let historyCalls = engine.calls.filter { $0.hasPrefix("history ") }
        XCTAssertEqual(1, historyCalls.count)
        let handed = try? JSONSerialization.jsonObject(with: Data((historyCalls.first ?? "").dropFirst(8).utf8)) as? [String: String]
        XCTAssertEqual(["key": "older:inbox", "response": "{\"records\":[\"from-billing\"],\"has_more\":false}"], handed)
        XCTAssertNil(host.paging["older:inbox"])
    }

    func testStaleFailedLoadMoreAfterStoreSwitchDoesNotMarkNewStoreFailedAndFailedOpenKeepsActiveStorePaging() {
        let supportEntered = DispatchSemaphore(value: 0)
        let releaseSupport = DispatchSemaphore(value: 0)
        let holdSupport = Flag()
        let failSupport = Flag()
        holdSupport.on = true
        failSupport.on = true

        let host = host(answer: { request in
            if request.contains("/maya-support/records?") {
                if holdSupport.on {
                    supportEntered.signal()
                    releaseSupport.wait()
                }
                return failSupport.on ? Transport.offline : "200\n{\"records\":[\"support-ok\"]}"
            }
            if request.contains("/maya-billing/records?") {
                return "200\n{\"records\":[\"billing-ok\"]}"
            }
            return "200\n"
        })
        engine.calls = []

        // A failed store switch (`locked` cannot open) must not break the active store's in-flight loadMore.
        failSupport.on = false
        host.loadMore("older:inbox", query: "type=MailEntry&before_id=stay")
        XCTAssertEqual(.loading, host.paging["older:inbox"])
        XCTAssertEqual(supportEntered.wait(timeout: .now() + 2), .success)

        host.replace(with: Route("mailbox", ["member": "maya", "inbox": "locked"]))
        until { !host.status.error.isEmpty }
        XCTAssertEqual(mailbox, host.root)
        XCTAssertEqual(.loading, host.paging["older:inbox"])

        holdSupport.on = false
        releaseSupport.signal()
        host.settle()
        XCTAssertNil(host.paging["older:inbox"])
        XCTAssertEqual(1, engine.calls.filter { $0.hasPrefix("history ") }.count, "active store paging must still complete after a failed open")

        // Leave a `.failed` entry on support, plus a second in-flight request that will fail after switching.
        engine.calls = []
        failSupport.on = true
        host.loadMore("older:failed", query: "type=MailEntry&before_id=f1")
        host.settle()
        XCTAssertEqual(.failed, host.paging["older:failed"])

        holdSupport.on = true
        host.loadMore("older:inbox", query: "type=MailEntry&before_id=s2")
        XCTAssertEqual(.loading, host.paging["older:inbox"])
        XCTAssertEqual(supportEntered.wait(timeout: .now() + 2), .success)

        // Switch to billing: both `.failed` and `.loading` must clear immediately.
        host.replace(with: billing)
        until { host.root == self.billing && host.screens[self.billing] != nil }
        XCTAssertEqual([:], host.paging)

        // Release the stale failed request from support: it must not mark billing `.failed`.
        holdSupport.on = false
        releaseSupport.signal()
        host.settle()

        XCTAssertEqual([:], host.paging, "stale failed loadMore must not leak .failed onto the new store")
        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("history ") })

        // New store can immediately page the same key.
        host.loadMore("older:inbox", query: "type=MailEntry&before_id=b2")
        host.settle()
        XCTAssertNil(host.paging["older:inbox"])
        XCTAssertEqual(1, engine.calls.filter { $0.hasPrefix("history ") }.count)
    }

    func testAskerChangedClearsPagingAndFencesInFlightLoadMoreOnSharedDatabase() {
        let userAEntered = DispatchSemaphore(value: 0)
        let releaseUserA = DispatchSemaphore(value: 0)
        let userAReturned = DispatchSemaphore(value: 0)
        let userBEntered = DispatchSemaphore(value: 0)
        let releaseUserB = DispatchSemaphore(value: 0)
        let holdUserA = Flag()
        let holdUserB = Flag()
        let failUserA = Flag()
        holdUserA.on = true
        holdUserB.on = true

        let host = AppHost(
            engine: engine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/shared.sqlite3", endpoint: self.support) },
            exchange: { request in
                let line = String(request.prefix { $0 != "\n" }).replacingOccurrences(of: "http://example.test", with: "")
                self.lock.withLock { self.fetched.append(line) }
                if line.contains("before_id=failed") {
                    return Transport.offline
                }
                if line.contains("before_id=userA") {
                    if holdUserA.on {
                        userAEntered.signal()
                        releaseUserA.wait()
                        defer { userAReturned.signal() }
                        return failUserA.on ? "401\n" : "200\n{\"records\":[\"userA-secret\"],\"has_more\":false}"
                    }
                    return failUserA.on ? "401\n" : "200\n{\"records\":[\"userA-secret\"],\"has_more\":false}"
                }
                if line.contains("before_id=userB") {
                    if holdUserB.on {
                        userBEntered.signal()
                        releaseUserB.wait()
                    }
                    return "200\n{\"records\":[\"userB-page\"],\"has_more\":false}"
                }
                return "200\n"
            },
            clock: clock,
            reachability: network
        )
        host.start()
        pass(host)
        engine.calls = []

        // Create a `.failed` entry and an in-flight `.loading` entry for User A.
        host.loadMore("older:other", query: "type=MailEntry&before_id=failed")
        host.settle()
        XCTAssertEqual(.failed, host.paging["older:other"])

        host.loadMore("older:inbox", query: "type=MailEntry&before_id=userA")
        XCTAssertEqual(.loading, host.paging["older:inbox"])
        XCTAssertEqual(userAEntered.wait(timeout: .now() + 2), .success)

        // User B signs in on the same shared database.
        host.askerChanged()
        XCTAssertEqual([:], host.paging, "askerChanged() must clear both .loading and .failed paging state")

        // User B immediately starts paging the same key.
        host.loadMore("older:inbox", query: "type=MailEntry&before_id=userB")
        XCTAssertEqual(.loading, host.paging["older:inbox"])
        XCTAssertEqual(userBEntered.wait(timeout: .now() + 2), .success)

        // User A's in-flight response returns on the shared database.
        holdUserA.on = false
        releaseUserA.signal()
        XCTAssertEqual(userAReturned.wait(timeout: .now() + 2), .success)
        host.thread.wait()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))

        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("history ") }, "User A's /records response must not be fed to history after askerChanged()")
        XCTAssertEqual(.loading, host.paging["older:inbox"], "User A's stale completion must not clobber User B's loading state")

        // User B's response completes cleanly.
        holdUserB.on = false
        releaseUserB.signal()
        host.settle()

        let historyCalls = engine.calls.filter { $0.hasPrefix("history ") }
        XCTAssertEqual(1, historyCalls.count)
        let handed = try? JSONSerialization.jsonObject(with: Data((historyCalls.first ?? "").dropFirst(8).utf8)) as? [String: String]
        XCTAssertEqual(["key": "older:inbox", "response": "{\"records\":[\"userB-page\"],\"has_more\":false}"], handed)
        XCTAssertNil(host.paging["older:inbox"])

        // A stale 401/error response returning after askerChanged() must not set `.failed` either.
        engine.calls = []
        failUserA.on = true
        holdUserA.on = true
        host.loadMore("older:inbox", query: "type=MailEntry&before_id=userA")
        XCTAssertEqual(userAEntered.wait(timeout: .now() + 2), .success)

        host.askerChanged()
        XCTAssertEqual([:], host.paging)

        holdUserA.on = false
        releaseUserA.signal()
        XCTAssertEqual(userAReturned.wait(timeout: .now() + 2), .success)
        host.settle()

        XCTAssertEqual([:], host.paging, "stale failed loadMore after askerChanged() must not mark paging .failed")
        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("history ") })
    }

    func testSharedDatabaseHeaderSwitchFencesInFlightLoadMore() {
        let supportEntered = DispatchSemaphore(value: 0)
        let releaseSupport = DispatchSemaphore(value: 0)
        let holdSupport = Flag()
        holdSupport.on = true

        let host = AppHost(
            engine: engine,
            root: mailbox,
            store: { route in
                let inbox = route.params["inbox"] ?? "support"
                return AppHost.Store(
                    database: "/tmp/shared-partition.sqlite3",
                    endpoint: self.support,
                    headers: ["X-Instant-Record-Partition": "inbox:\(inbox)"]
                )
            },
            exchange: { request in
                if request.contains("/records?type=MailEntry&before_id=partA"), holdSupport.on {
                    supportEntered.signal()
                    releaseSupport.wait()
                    return "200\n{\"records\":[\"partA\"]}"
                }
                if request.contains("/records?type=MailEntry&before_id=partB") {
                    return "200\n{\"records\":[\"partB\"]}"
                }
                return "200\n"
            },
            clock: clock,
            reachability: network
        )
        host.start()
        pass(host)
        engine.calls = []

        host.loadMore("older:inbox", query: "type=MailEntry&before_id=partA")
        XCTAssertEqual(.loading, host.paging["older:inbox"])
        XCTAssertEqual(supportEntered.wait(timeout: .now() + 2), .success)

        // Same database path, different partition headers.
        host.replace(with: billing)
        until { host.root == self.billing && host.screens[self.billing] != nil }
        XCTAssertNil(host.paging["older:inbox"])

        holdSupport.on = false
        releaseSupport.signal()
        host.settle()

        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("history ") }, "stale partition response must be discarded")
        XCTAssertNil(host.paging["older:inbox"])

        host.loadMore("older:inbox", query: "type=MailEntry&before_id=partB")
        host.settle()
        let historyCalls = engine.calls.filter { $0.hasPrefix("history ") }
        XCTAssertEqual(1, historyCalls.count)
        let handed = try? JSONSerialization.jsonObject(with: Data((historyCalls.first ?? "").dropFirst(8).utf8)) as? [String: String]
        XCTAssertEqual(["key": "older:inbox", "response": "{\"records\":[\"partB\"]}"], handed)
        XCTAssertNil(host.paging["older:inbox"])
    }

    @MainActor
    func testAnEventFromTheServerIsHandedToTheAppAndDrawnWhenItChangedSomething() async {
        let host = self.host()
        engine.calls = []
        engine.rows = ["m3", "m2", "m1"]
        engine.noticeAfter = ["stream": "records_changed\nMailEntry:m3"]

        await host.feed("id: 8\nevent: change\ndata: {}\n\n", from: AppHost.Store(database: "/tmp/maya-support.sqlite3", endpoint: support))
        host.settle()

        XCTAssertEqual(["stream id: 8\nevent: change\ndata: {}\n\n", renderMailbox], engine.calls)
        XCTAssertEqual(["m3", "m2", "m1"], host.screens[mailbox]?.children.map(\.id))
    }

    @MainActor
    func testAnEventReadForADatabaseThatWasLeftIsNotGivenToTheOneNowOpen() async {
        let host = self.host()
        host.replace(with: billing)
        pass(host)
        engine.calls = []

        await host.feed("id: 8\nevent: change\ndata: {}\n\n", from: AppHost.Store(database: "/tmp/maya-support.sqlite3", endpoint: support))
        await host.feed("id: 9\nevent: change\ndata: {}\n\n", from: AppHost.Store(database: "/tmp/maya-billing.sqlite3", endpoint: "http://example.test/maya-billing"))

        XCTAssertEqual(["stream id: 9\nevent: change\ndata: {}\n\n"], engine.calls.filter { $0.hasPrefix("stream") })
    }

    func testAnEngineThatKeepsNothingOnThePhoneIsNeverAskedToSync() {
        engine.syncs = false
        let host = host()
        engine.calls = []

        host.perform("archive", args: ["id": "m2"], on: mailbox)
        pass(host)

        XCTAssertEqual(["action mailbox inbox=support,member=maya archive id=m2", renderMailbox, renderMailbox], engine.calls)
        XCTAssertTrue(fetched.isEmpty)
        XCTAssertNil(host.status.message)
    }

    func testAHeldMutationPlansItsNextSyncPassAtNextReleaseMs() {
        engine.nextReleaseMs = 4500
        let host = host()

        XCTAssertEqual(4.5, clock.planned.last)
        XCTAssertTrue(clock.waiting)
        XCTAssertEqual(0, host.status.pending)
        XCTAssertNil(host.status.message)

        engine.nextReleaseMs = nil
        pass(host)
        XCTAssertFalse(clock.waiting)
    }

    func testColdStartHydratesFromPrebuiltShellViaIrOpenAndCatchesUpFromItsCursor() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ir-shell-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbPath = dir.appendingPathComponent("support.sqlite3").path
        let sqliteBytes = Data("SQLite format 3\0payload".utf8)
        let fp = "fp123456"
        engine.bootstrapped = false
        engine.shellFingerprint = fp
        engine.rows = []
        engine.onOpen = { path in
            if path.contains(".shell.") || FileManager.default.contents(atPath: path) == sqliteBytes {
                self.engine.bootstrapped = true
                self.engine.cursorValue = 42
                self.engine.identityValue = "id-ada"
                self.engine.rows = ["shell-1", "shell-2"]
            }
            return true
        }

        var downloaded: [String] = []
        let host = AppHost(
            engine: engine,
            root: mailbox,
            store: { _ in AppHost.Store(database: dbPath, endpoint: self.support) },
            exchange: { request in
                let line = String(request.prefix { $0 != "\n" }).replacingOccurrences(of: "http://example.test", with: "")
                self.lock.withLock { self.fetched.append(line) }
                if line.contains("/shell?fingerprint=\(fp)") {
                    return "200\n{\"cursor\":42,\"identity\":\"id-ada\",\"path\":\"/shell/file?token=signed\"}"
                }
                return "200\n"
            },
            download: { url in
                self.lock.withLock { downloaded.append(url) }
                return (200, sqliteBytes)
            },
            clock: clock,
            reachability: network
        )
        host.start()
        host.settle()
        XCTAssertTrue(host.fetchingFirst)

        // First pass hydrates via shell + ir_open, draws immediately, and schedules catch-up.
        pass(host)

        XCTAssertFalse(host.fetchingFirst)
        XCTAssertEqual(["shell-1", "shell-2"], host.screens[mailbox]?.children.map(\.id))
        XCTAssertEqual([support + "/shell/file?token=signed"], downloaded)
        XCTAssertEqual(sqliteBytes, FileManager.default.contents(atPath: dbPath))
        XCTAssertFalse(fetched.contains { $0.contains("/bootstrap") }, "bootstrap should not run when shell hydrated")

        // Follow-up pass catches up from the shell's cursor with its identity.
        pass(host)
        XCTAssertEqual(["GET /maya-support/shell?fingerprint=\(fp)", "GET /maya-support/events?after=42&window=0&identity=id-ada"], fetched)
    }

    func testAShellIsAskedForAndFetchedAsTheAccountTheStoreIsFor() {
        engine.bootstrapped = false
        engine.shellFingerprint = "fp1"
        var asked: [String] = []
        let host = AppHost(
            engine: engine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/nowhere/anna.sqlite3", endpoint: self.support, headers: ["X-Instant-Record-Scope": "anna"]) },
            exchange: { request in
                self.lock.withLock { asked.append(request) }
                return request.contains("/shell?") ? "200\n{\"cursor\":1,\"identity\":\"a\",\"path\":\"/shell/file?token=t\"}" : "200\n"
            },
            download: { address in
                self.lock.withLock { asked.append(address) }
                return nil
            },
            clock: clock,
            reachability: network
        )
        host.start()
        pass(host)

        XCTAssertEqual(["GET \(support)/shell?fingerprint=fp1", "\(support)/shell/file?token=t", "GET \(support)/bootstrap"], asked.map { String($0.prefix { $0 != "\n" }) })
        XCTAssertTrue(asked.allSatisfy { $0.contains("\nX-Instant-Record-Scope: anna\n\n") }, "\(asked)")
    }

    func testColdStartFallsBackToBootstrapWhenShellIsMissingOrInvalid() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ir-shell-fallback-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbPath = dir.appendingPathComponent("support.sqlite3").path
        let fp = "fp999"

        // Case 1: 204 No Content -> falls back directly to /bootstrap.
        engine.bootstrapped = false
        engine.shellFingerprint = fp
        let host204 = AppHost(
            engine: engine,
            root: mailbox,
            store: { _ in AppHost.Store(database: dbPath, endpoint: self.support) },
            exchange: { request in
                let line = String(request.prefix { $0 != "\n" }).replacingOccurrences(of: "http://example.test", with: "")
                self.lock.withLock { self.fetched.append(line) }
                return line.contains("/shell?") ? "204\n" : "200\n"
            },
            download: { _ in XCTFail("download should not be called on 204"); return nil },
            clock: clock,
            reachability: network
        )
        host204.start()
        pass(host204)
        XCTAssertEqual(["GET /maya-support/shell?fingerprint=\(fp)", "GET /maya-support/bootstrap"], fetched)

        // Case 2: cursor mismatch after ir_open -> rolls back to store.database and falls back to /bootstrap.
        fetched = []
        engine.bootstrapped = false
        engine.cursorValue = 7
        engine.onOpen = { path in
            if path.contains(".shell.") {
                self.engine.bootstrapped = true
                self.engine.cursorValue = 999 // mismatches grant cursor 42
            } else {
                self.engine.bootstrapped = false
                self.engine.cursorValue = 0
            }
            return true
        }
        let hostMismatch = AppHost(
            engine: engine,
            root: mailbox,
            store: { _ in AppHost.Store(database: dbPath, endpoint: self.support) },
            exchange: { request in
                let line = String(request.prefix { $0 != "\n" }).replacingOccurrences(of: "http://example.test", with: "")
                self.lock.withLock { self.fetched.append(line) }
                if line.contains("/shell?") {
                    return "200\n{\"cursor\":42,\"path\":\"/shell/file?token=signed\"}"
                }
                return "200\n"
            },
            download: { _ in (200, Data("SQLite format 3\0bad-cursor".utf8)) },
            clock: clock,
            reachability: network
        )
        hostMismatch.start()
        pass(hostMismatch)
        XCTAssertEqual(["GET /maya-support/shell?fingerprint=\(fp)", "GET /maya-support/bootstrap"], fetched)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertTrue(leftovers.filter { $0.contains(".shell.") }.isEmpty, "staging temp files must be cleaned up")
    }

    func testColdStartSkipsShellWhenPendingLocalWritesExist() {
        engine.bootstrapped = false
        engine.shellFingerprint = "fp-pending"
        engine.push = "{\"mutations\":[\"archive\"]}"
        let host = AppHost(
            engine: engine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/pending-shell.sqlite3", endpoint: self.support) },
            exchange: { request in
                let line = String(request.prefix { $0 != "\n" }).replacingOccurrences(of: "http://example.test", with: "")
                self.lock.withLock { self.fetched.append(line) }
                return "200\n"
            },
            download: { _ in XCTFail("shell must not overwrite pending local writes"); return nil },
            clock: clock,
            reachability: network
        )
        host.start()
        pass(host)
        XCTAssertFalse(fetched.contains { $0.contains("/shell?") })
        XCTAssertTrue(fetched.contains("POST /maya-support/mutations"))
        XCTAssertTrue(fetched.contains("GET /maya-support/bootstrap"))
    }

    func testVisitedOnlyTellsOpenedOnSingleStepPushAndRespectsOpeningFlag() {
        final class StackToken {}
        let host = host()
        let stack = ObjectIdentifier(StackToken())
        let sheetRoot = Route("feedback", ["member": "maya", "inbox": "support"])
        let child1 = Route("detail", ["id": "1"])
        let child2 = Route("detail", ["id": "2"])
        let child3 = Route("detail", ["id": "3"])
        let other = Route("other", ["id": "4"])
        let child4 = Route("detail", ["id": "5"])

        // Registering the initial route with opening: false tracks it without firing open.
        engine.calls = []
        host.visited([sheetRoot], in: stack, opening: false)
        host.settle()
        XCTAssertNotNil(host.screens[sheetRoot])
        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("action ") })

        // Pushing a single child over the registered route fires open once.
        engine.calls = []
        host.visited([sheetRoot, child1], in: stack)
        host.settle()
        XCTAssertNotNil(host.screens[child1])
        XCTAssertEqual(["action detail id=1 open"], engine.calls.filter { $0.hasPrefix("action ") })

        // Multi-step jump (+2 routes) draws them without firing open.
        engine.calls = []
        host.visited([sheetRoot, child1, child2, child3], in: stack)
        host.settle()
        XCTAssertNotNil(host.screens[child3])
        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("action ") })

        // Replacing the top route (same count) does not fire open.
        engine.calls = []
        host.visited([sheetRoot, child1, child2, other], in: stack)
        host.settle()
        XCTAssertNotNil(host.screens[other])
        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("action ") })

        // Increasing count by 1 while mutating the prefix is not a single-step push.
        engine.calls = []
        host.visited([sheetRoot, other, child2, other, child4], in: stack)
        host.settle()
        XCTAssertNotNil(host.screens[child4])
        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("action ") })

        // Popping removes popped screens without firing open.
        engine.calls = []
        host.visited([sheetRoot, child1], in: stack)
        host.settle()
        XCTAssertNil(host.screens[child4])
        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("action ") })

        // Clearing removes all guest routes without firing open.
        engine.calls = []
        host.visited([], in: stack)
        host.settle()
        XCTAssertNil(host.screens[sheetRoot])
        XCTAssertNil(host.screens[child1])
        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("action ") })
    }

    func testShowingDeduplicatesSheetAndGuestRoutesPerDraw() {
        final class StackToken {}
        let host = host()
        let stack = ObjectIdentifier(StackToken())
        let sheetRoot = Route("feedback", ["member": "maya", "inbox": "support"])

        host.sheet = sheetRoot
        host.settle()

        // Registering the same sheet root as a guest does not trigger an extra draw.
        engine.calls = []
        host.visited([sheetRoot], in: stack, opening: false)
        host.settle()
        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("render ") })

        // Subsequent draws render the sheet root once, not twice.
        engine.calls = []
        host.perform("archive", args: ["id": "1"], on: host.root)
        host.settle()
        XCTAssertEqual(1, engine.calls.filter { $0.hasPrefix("render feedback") }.count)
    }

    func testWithHeadersRejectsHeaderInjectionAndMalformedHeadersWhilePreservingValidHeaders() {
        XCTAssertEqual(
            "GET http://example.test/events\n",
            AppHost.withHeaders("GET http://example.test/events\n", [:])
        )
        XCTAssertEqual(
            "POST http://example.test/mutations\nX-Empty: \nX-Tab: a\tb\nX-UTF8: café-🚀\n\n{\"mutations\":[]}",
            AppHost.withHeaders(
                "POST http://example.test/mutations\n{\"mutations\":[]}",
                ["X-Empty": "", "X-Tab": "a\tb", "X-UTF8": "café-🚀"]
            )
        )

        let invalidHeaderSets: [[String: String]] = [
            ["X-Instant-Record-Scope": "alice\nX-Instant-Record-Partition: other"],
            ["X-Instant-Record-Scope": "alice\r\nX-Instant-Record-Partition: other"],
            ["X-Instant-Record-Scope": "alice\rbob"],
            ["X-Instant-Record-Scope": "alice\u{0000}bob"],
            ["X-Instant-Record-Scope": "alice\u{0001}bob"],
            ["X-Instant-Record-Scope": "alice\u{001F}bob"],
            ["X-Instant-Record-Scope": "alice\u{007F}bob"],
            ["Bad Name": "alice"],
            ["Bad@Name": "alice"],
            ["": "alice"],
        ]

        for badHeaders in invalidHeaderSets {
            XCTAssertNil(
                AppHost.withHeaders("GET http://example.test/events\n", badHeaders),
                "must fail closed for GET headers: \(badHeaders)"
            )
            XCTAssertNil(
                AppHost.withHeaders("POST http://example.test/mutations\n{}", badHeaders),
                "must fail closed for POST headers: \(badHeaders)"
            )
        }

        XCTAssertNil(
            AppHost.withHeaders("GET http://example.test/events", ["X-Scope": "anna"]),
            "must fail closed when non-empty headers cannot be attached to a line without newline"
        )
    }

    func testSyncLoadMoreAndShellHydrationFailClosedWithoutCallingExchangeOnInjectedStoreHeaders() {
        let injectedHeaders = ["X-Instant-Record-Scope": "alice\nX-Instant-Record-Partition: other"]
        var exchangeCalls: [String] = []
        var downloadCalls: [String] = []

        // 1. Sync pass (with pending mutation) and loadMore never invoke exchange.
        let syncHost = AppHost(
            engine: engine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/injected-sync.sqlite3", endpoint: self.support, headers: injectedHeaders) },
            exchange: { request in
                self.lock.withLock { exchangeCalls.append(request) }
                return "200\n"
            },
            download: { address in
                self.lock.withLock { downloadCalls.append(address) }
                return nil
            },
            clock: clock,
            reachability: network
        )
        syncHost.start()
        pass(syncHost)
        XCTAssertTrue(syncHost.status.offline, "invalid store headers must fail closed as offline")

        syncHost.perform("archive", args: ["id": "m2"], on: mailbox)
        pass(syncHost)
        XCTAssertTrue(syncHost.status.offline)

        syncHost.loadMore("older:support", query: "type=MailEntry&before_id=m1")
        syncHost.settle()
        XCTAssertEqual(.failed, syncHost.paging["older:support"])

        // 2. Shell hydration never invokes exchange or download.
        engine.bootstrapped = false
        engine.shellFingerprint = "fp-injected"
        engine.push = ""
        let shellHost = AppHost(
            engine: engine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/injected-shell.sqlite3", endpoint: self.support, headers: injectedHeaders) },
            exchange: { request in
                self.lock.withLock { exchangeCalls.append(request) }
                return "200\n{\"cursor\":1,\"identity\":\"a\",\"path\":\"/shell/file?token=t\"}"
            },
            download: { address in
                self.lock.withLock { downloadCalls.append(address) }
                return (200, Data("SQLite format 3\0".utf8))
            },
            clock: clock,
            reachability: network
        )
        shellHost.start()
        pass(shellHost)
        XCTAssertTrue(shellHost.status.offline)

        XCTAssertEqual([], lock.withLock { exchangeCalls }, "exchange must never be called with injected headers")
        XCTAssertEqual([], lock.withLock { downloadCalls }, "download must never be called with injected headers")
    }

    func testHydrateFromShellRejectsInjectedGrantPathWithAndWithoutStoreHeaders() {
        let badPaths = [
            "/shell/file?token=t\nX-Injected: evil\n\n",
            "/shell/file?token=t\r\nX-Injected: evil\r\n\r\n",
            "/shell/file?token=t\u{0000}x",
            "/shell/file?token=t extra",
        ]

        for headers in [[String: String](), ["X-Instant-Record-Partition": "mailbox_id:support"]] {
            for badPath in badPaths {
                let engine = FakeEngine()
                engine.bootstrapped = false
                engine.shellFingerprint = "fp-bad-path"
                engine.push = ""
                let localClock = ManualClock()
                let localNetwork = ManualReachability()
                var exchangeCalls: [String] = []
                var downloadCalls: [String] = []

                let escapedPath = badPath
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                    .replacingOccurrences(of: "\n", with: "\\n")
                    .replacingOccurrences(of: "\r", with: "\\r")
                    .replacingOccurrences(of: "\0", with: "\\u0000")

                let host = AppHost(
                    engine: engine,
                    root: mailbox,
                    store: { _ in AppHost.Store(database: "/tmp/bad-shell-path.sqlite3", endpoint: self.support, headers: headers) },
                    exchange: { request in
                        self.lock.withLock { exchangeCalls.append(request) }
                        if request.contains("/shell?fingerprint=") {
                            return "200\n{\"cursor\":1,\"identity\":\"a\",\"path\":\"\(escapedPath)\"}"
                        }
                        return "200\n{\"events\":[]}"
                    },
                    download: { address in
                        self.lock.withLock { downloadCalls.append(address) }
                        return (200, Data("SQLite format 3\0".utf8))
                    },
                    clock: localClock,
                    reachability: localNetwork
                )
                host.start()
                host.settle()
                localClock.fire()
                host.settle()

                let recordedExchanges = lock.withLock { exchangeCalls }
                XCTAssertTrue(
                    recordedExchanges.contains { $0.contains("/shell?fingerprint=fp-bad-path") },
                    "test must exercise hydrateFromShell grant request"
                )
                XCTAssertTrue(
                    recordedExchanges.contains { $0.contains("/bootstrap") },
                    "rejected shell download must fall back to normal bootstrap sync"
                )
                XCTAssertEqual(
                    [],
                    lock.withLock { downloadCalls },
                    "download must never run for malformed grant path \(badPath.debugDescription) with headers \(headers)"
                )
            }
        }
    }

    func testLoadMoreAndShellGrantRejectInjectedQueryAndFingerprint() {
        var exchangeCalls: [String] = []
        let localClock = ManualClock()
        let localNetwork = ManualReachability()
        let engine = FakeEngine()
        engine.bootstrapped = false
        engine.shellFingerprint = "fp\nX-Injected: evil\n\n"
        engine.push = ""

        let host = AppHost(
            engine: engine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/bad-query-fp.sqlite3", endpoint: self.support, headers: [:]) },
            exchange: { request in
                self.lock.withLock { exchangeCalls.append(request) }
                return "200\n{\"events\":[]}"
            },
            clock: localClock,
            reachability: localNetwork
        )
        host.start()
        host.settle()
        localClock.fire()
        host.settle()

        let afterBootstrap = lock.withLock { exchangeCalls }
        XCTAssertFalse(afterBootstrap.contains { $0.contains("/shell?fingerprint=") }, "injected shellFingerprint must skip grant request")
        XCTAssertTrue(afterBootstrap.contains { $0.contains("/bootstrap") }, "injected shellFingerprint must fall back to bootstrap sync")

        let countBeforeLoadMore = afterBootstrap.count
        host.loadMore("older:support", query: "type=MailEntry\nX-Injected: evil\n\n")
        host.settle()
        XCTAssertEqual(.failed, host.paging["older:support"])
        XCTAssertEqual(countBeforeLoadMore, lock.withLock { exchangeCalls.count }, "loadMore with injected query must not call exchange")
    }

    func testRunSyncFailsClosedWithoutCallingExchangeOnInjectedEndpointOrIdentity() {
        let injectedEndpoint = "http://example.test/api\nX-Injected: evil\n\n"
        for headers in [[String: String](), ["X-Instant-Record-Partition": "mailbox_id:support"]] {
            var exchangeCalls: [String] = []
            let localClock = ManualClock()
            let localNetwork = ManualReachability()
            let engine = FakeEngine()
            engine.push = "{\"mutations\":[\"archive\"]}"

            let host = AppHost(
                engine: engine,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/bad-endpoint.sqlite3", endpoint: injectedEndpoint, headers: headers) },
                exchange: { request in
                    self.lock.withLock { exchangeCalls.append(request) }
                    return "200\n"
                },
                clock: localClock,
                reachability: localNetwork
            )
            host.start()
            host.settle()
            localClock.fire()
            host.settle()

            XCTAssertTrue(host.status.offline, "injected store.endpoint must fail closed as offline (headers: \(headers))")
            XCTAssertEqual([], lock.withLock { exchangeCalls }, "exchange must never run for injected store.endpoint (headers: \(headers))")
        }

        // Control characters in cursor/identity from position() also fail closed without invoking exchange.
        var identityExchangeCalls: [String] = []
        let localClock = ManualClock()
        let localNetwork = ManualReachability()
        let engine = FakeEngine()
        engine.identityValue = "acct\u{0000}evil"

        let host = AppHost(
            engine: engine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/bad-identity.sqlite3", endpoint: self.support, headers: [:]) },
            exchange: { request in
                self.lock.withLock { identityExchangeCalls.append(request) }
                return "200\n"
            },
            clock: localClock,
            reachability: localNetwork
        )
        host.start()
        host.settle()
        localClock.fire()
        host.settle()

        XCTAssertTrue(host.status.offline, "control characters in sync identity must fail closed as offline")
        XCTAssertEqual([], lock.withLock { identityExchangeCalls }, "exchange must never run for malformed sync identity")
    }

    func testReachabilityCallbackFromBackgroundThreadMarshalsSyncToMainThread() {
        final class ThreadCheckingClock: Timekeeper {
            private let lock = NSLock()
            private let base = ManualClock()
            private var onMain: [Bool] = []

            var planned: [TimeInterval] { lock.withLock { base.planned } }
            var waiting: Bool { lock.withLock { base.waiting } }
            var scheduledOnMain: [Bool] { lock.withLock { onMain } }

            func after(_ seconds: TimeInterval, _ block: @escaping () -> Void) -> () -> Void {
                lock.withLock {
                    onMain.append(Thread.isMainThread)
                    return base.after(seconds, block)
                }
            }

            func fire() { base.fire() }
        }

        final class BackgroundReachability: Reachability, @unchecked Sendable {
            private let lock = NSLock()
            private var callback: (() -> Void)?

            func watch(_ reachable: @escaping () -> Void) {
                lock.withLock { callback = reachable }
            }

            func fireOffMain() {
                let notified = DispatchSemaphore(value: 0)
                DispatchQueue.global().async {
                    let cb = self.lock.withLock { self.callback }
                    cb?()
                    notified.signal()
                }
                notified.wait()
            }
        }

        let checkingClock = ThreadCheckingClock()
        let bgReachability = BackgroundReachability()
        let online = Flag()
        let host = AppHost(
            engine: engine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/maya-support.sqlite3", endpoint: self.support) },
            exchange: { _ in online.on ? "200\n" : Transport.offline },
            clock: checkingClock,
            reachability: bgReachability
        )
        host.start()
        host.settle()
        checkingClock.fire()
        host.settle()
        XCTAssertTrue(host.status.offline)

        engine.calls = []
        online.on = true
        bgReachability.fireOffMain()
        until { checkingClock.planned.last == 0 && checkingClock.waiting }

        XCTAssertTrue(checkingClock.scheduledOnMain.allSatisfy { $0 }, "SyncSchedule must only be touched on the main thread")
        XCTAssertEqual(0, checkingClock.planned.last)

        checkingClock.fire()
        host.settle()
        XCTAssertTrue(engine.calls.contains("sync " + support))
        XCTAssertFalse(host.status.offline)
    }

    func testReplaceSwitchesOnlyOnceWhenOutgoingPassAndTimeoutRace() {
        let release = DispatchSemaphore(value: 0)
        let hold = Flag()
        let host = host(leaveWithin: 0.05, answer: { _ in
            if hold.on { release.wait() }
            return "200\n"
        })
        host.perform("archive", args: ["id": "m2"], on: mailbox)
        host.settle()
        engine.calls = []
        hold.on = true

        host.replace(with: billing)
        until { host.root == self.billing && host.screens[self.billing] != nil }
        hold.on = false
        release.signal()
        release.signal()
        host.settle()

        XCTAssertEqual(1, engine.calls.filter { $0 == "open /tmp/maya-billing.sqlite3" }.count, "database switch must execute at most once")
        XCTAssertEqual(billing, host.root)
    }

    func testMainThreadBoxAlwaysDeallocatesCapturedObjectOnMainThread() {
        final class MainDeinitTracker {
            private let onDeinit: @Sendable (Bool) -> Void
            init(_ onDeinit: @escaping @Sendable (Bool) -> Void) { self.onDeinit = onDeinit }
            deinit { onDeinit(Thread.isMainThread) }
        }

        // Case 1: Box is dropped on a background queue without ever running takeOnMain().
        let droppedOnMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let droppedDone = expectation(description: "unconsumed MainThreadBox deallocated value on main")
        let mainReleased = DispatchSemaphore(value: 0)
        do {
            let tracker = MainDeinitTracker { isMain in
                droppedOnMain.withLock { $0 = isMain }
                droppedDone.fulfill()
            }
            var box: AppHost.MainThreadBox<() -> Void>? = AppHost.MainThreadBox { _ = tracker }
            let moved = box!
            box = nil
            DispatchQueue.global(qos: .userInitiated).async {
                withExtendedLifetime(moved) {
                    XCTAssertEqual(mainReleased.wait(timeout: .now() + 2), .success)
                }
            }
        }
        mainReleased.signal()
        wait(for: [droppedDone], timeout: 2)
        XCTAssertEqual(droppedOnMain.withLock { $0 }, true, "unconsumed MainThreadBox must bounce value release to main thread")

        // Case 2: Main finishes takeOnMain() while a background thread still holds the box strongly.
        let consumedOnMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let mainFinished = DispatchSemaphore(value: 0)
        let deinitFired = DispatchSemaphore(value: 0)
        let bgFinished = expectation(description: "background thread released box after main consumed it")
        do {
            let tracker = MainDeinitTracker { isMain in
                consumedOnMain.withLock { $0 = isMain }
                deinitFired.signal()
            }
            let box = AppHost.MainThreadBox { _ = tracker }
            DispatchQueue.global(qos: .userInitiated).async {
                DispatchQueue.main.async {
                    box.takeOnMain()?()
                    mainFinished.signal()
                }
                _ = mainFinished.wait(timeout: .now() + 2)
                // Value must already have been deallocated on main before this background thread drops `box`.
                XCTAssertEqual(deinitFired.wait(timeout: .now() + 1), .success)
                _ = box
                bgFinished.fulfill()
            }
        }
        wait(for: [bgFinished], timeout: 3)
        XCTAssertEqual(consumedOnMain.withLock { $0 }, true, "consumed MainThreadBox callback capture must deallocate on main even if EngineThread outlives main")

        // Case 3: End-to-end through afterwards(_:) and changeWrite(...).
        let host = host()
        let endToEndOnMain = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        let afterwardsDone = expectation(description: "afterwards tracker deallocated")
        let changeWriteDone = expectation(description: "changeWrite tracker deallocated")
        do {
            let t1 = MainDeinitTracker { isMain in
                endToEndOnMain.withLock { $0.append(isMain) }
                afterwardsDone.fulfill()
            }
            host.afterwards { _ = t1 }
        }
        do {
            let t2 = MainDeinitTracker { isMain in
                endToEndOnMain.withLock { $0.append(isMain) }
                changeWriteDone.fulfill()
            }
            host.changeWrite(.amend, type: "Message", id: "m1") { _ in _ = t2 }
        }
        host.settle()
        wait(for: [afterwardsDone, changeWriteDone], timeout: 2)
        XCTAssertEqual(endToEndOnMain.withLock { $0 }, [true, true])
    }

    func testLentToNeverRetainsOrDeallocatesClientOnEngineThread() throws {
        final class DeinitProbe {
            private let onDeinit: @Sendable (Bool) -> Void
            init(_ onDeinit: @escaping @Sendable (Bool) -> Void) { self.onDeinit = onDeinit }
            deinit { onDeinit(Thread.isMainThread) }
        }

        final class SimplePages: EnginePages, @unchecked Sendable {
            var open = false
            func begin() -> (size: Int, count: Int, version: Int)? { open = true; return (16, 2, 1) }
            func read(first: Int, count: Int) -> Data? { Data(repeating: 1, count: 16) }
            func commit(_ numbers: [UInt32], _ data: Data, count: Int) -> Bool { open = false; return true }
            func rollback() { open = false }
            func copy(to path: String) -> Bool { false }
            func close() {}
        }

        final class PausingRenderEngine: Engine, @unchecked Sendable {
            private let base = FakeEngine()
            private let lock = NSLock()
            private var pauseNextRender = false
            let enteredRender = DispatchSemaphore(value: 0)
            let releaseRender = DispatchSemaphore(value: 0)
            let pages = SimplePages()

            func armRenderPause() { lock.withLock { pauseNextRender = true } }
            func boot(database: String) -> Bool { base.boot(database: database) }
            func open(database: String) -> Bool { base.open(database: database) }
            func notice() -> String { base.notice() }
            func error() -> String { base.error() }
            func onExchange(_ answer: @escaping (String) -> String) { base.onExchange(answer) }
            func pages(of database: String) -> EnginePages? { pages }
            func call(_ entry: String, _ input: String) -> String? {
                if entry == "render" {
                    let shouldPause = lock.withLock { () -> Bool in
                        guard pauseNextRender else { return false }
                        pauseNextRender = false
                        return true
                    }
                    if shouldPause {
                        enteredRender.signal()
                        _ = releaseRender.wait(timeout: .now() + 2)
                    }
                }
                return base.call(entry, input)
            }
        }

        let dbURL = FileManager.default.temporaryDirectory.appending(path: "lent-\(UUID().uuidString).sqlite3")
        try Data("x".utf8).write(to: dbURL)
        defer { try? FileManager.default.removeItem(at: dbURL) }

        let pausingEngine = PausingRenderEngine()
        let host = AppHost(
            engine: pausingEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: dbURL.path, endpoint: self.support) },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        host.start()
        host.settle()

        let sharedOnMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let sharedWasNil = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let sharedCalled = expectation(description: "host.shared called on main")
        host.shared = { writer in
            let isNil = (writer == nil)
            sharedOnMain.withLock { $0 = Thread.isMainThread }
            sharedWasNil.withLock { $0 = isNil }
            sharedCalled.fulfill()
        }

        let openDone = DispatchSemaphore(value: 0)
        let dbID = OSAllocatedUnfairLock(initialState: "")
        host.lender.open { answer in
            let fields = (try? JSONSerialization.jsonObject(with: answer.body)) as? [String: Any]
            let database = fields?["database"] as? String ?? ""
            dbID.withLock { $0 = database }
            openDone.signal()
        }
        XCTAssertEqual(openDone.wait(timeout: .now() + 2), .success)

        let deinitOnMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let deallocated = DispatchSemaphore(value: 0)
        var client: DeinitProbe? = DeinitProbe { isMain in
            deinitOnMain.withLock { $0 = isMain }
            deallocated.signal()
        }
        let handle = DatabaseLender.ClientHandle(client!)

        let leaseDone = DispatchSemaphore(value: 0)
        let token = OSAllocatedUnfairLock(initialState: "")
        host.lender.lease(dbID.withLock { $0 }, for: handle) { answer in
            token.withLock { $0 = answer.token ?? "" }
            leaseDone.signal()
        }
        XCTAssertEqual(leaseDone.wait(timeout: .now() + 2), .success)

        pausingEngine.armRenderPause()
        let commitDone = DispatchSemaphore(value: 0)
        host.lender.ask(token.withLock { $0 }, .commit([1], Data(repeating: 7, count: 16), count: 2)) { _ in
            commitDone.signal()
        }
        XCTAssertEqual(commitDone.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(pausingEngine.enteredRender.wait(timeout: .now() + 2), .success)

        // Drop client on main while AppHost.lent(to:) is in the middle of draw() on EngineThread.
        client = nil
        XCTAssertEqual(deallocated.wait(timeout: .now() + 2), .success, "client must deallocate immediately on main during AppHost.lent(to:) draw()")
        XCTAssertEqual(deinitOnMain.withLock { $0 }, true)

        pausingEngine.releaseRender.signal()
        wait(for: [sharedCalled], timeout: 2)
        XCTAssertEqual(sharedOnMain.withLock { $0 }, true)
        XCTAssertEqual(sharedWasNil.withLock { $0 }, true)
    }

    func testOffMainPublicEntryPointsMarshalCleanlyWithoutDeadlocking() {
        let host = host()
        host.perform("archive", args: ["id": "m2"], on: mailbox)
        host.settle()
        host.replace(with: mailbox)
        host.settle()

        // Trigger a visible error first, then invoke public methods off-main while main waits on a semaphore.
        engine.raises = ["action"]
        host.perform("archive", args: ["id": "m1"], on: mailbox)
        host.settle()
        XCTAssertFalse(host.status.error.isEmpty)
        engine.raises = []

        let bgDone = DispatchSemaphore(value: 0)
        let targetBilling = billing
        DispatchQueue.global(qos: .userInitiated).async {
            host.dismissError()
            host.sync()
            host.front(true)
            host.loadMore("older", query: "cursor=1")
            host.replace(with: targetBilling)
            bgDone.signal()
        }
        XCTAssertEqual(bgDone.wait(timeout: .now() + 2), .success, "off-main AppHost entry points must marshal without deadlocking main")

        until { host.root == self.billing && host.status.error.isEmpty }
        host.settle()
        XCTAssertEqual(host.root, billing)
        XCTAssertEqual(host.status.error, "")
    }

    func testSettleDrainsMainQueueBehindSlowRunLoopSource() throws {
        final class SourceState: @unchecked Sendable {
            let ran = OSAllocatedUnfairLock(initialState: false)
            let onFire: @MainActor () -> Void

            init(onFire: @escaping @MainActor () -> Void) {
                self.onFire = onFire
            }
        }

        let host = host()
        let targetRoute = thread
        let state = SourceState {
            host.path.append(targetRoute)
        }
        try withExtendedLifetime(state) {
            var context = CFRunLoopSourceContext(
                version: 0,
                info: Unmanaged.passUnretained(state).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil,
                equal: nil,
                hash: nil,
                schedule: nil,
                cancel: nil,
                perform: { info in
                    guard let info else { return }
                    let state = Unmanaged<SourceState>.fromOpaque(info).takeUnretainedValue()
                    Thread.sleep(forTimeInterval: 0.05)
                    state.ran.withLock { $0 = true }
                    MainActor.assumeIsolated { state.onFire() }
                }
            )
            let source = try XCTUnwrap(CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context))
            let runLoop = CFRunLoopGetMain()
            CFRunLoopAddSource(runLoop, source, .defaultMode)
            defer {
                CFRunLoopRemoveSource(runLoop, source, .defaultMode)
                CFRunLoopSourceInvalidate(source)
            }

            CFRunLoopSourceSignal(source)
            host.settle()
        }

        XCTAssertTrue(state.ran.withLock { $0 }, "slow RunLoop source0 should have executed during settle()")
        XCTAssertEqual([thread], host.path)
        XCTAssertEqual("thread", host.screens[thread]?.text, "settle() must drain draw() publication behind a >10ms RunLoop source0")
    }

    func testSettleCompletesMultiHopChainBehindSlowMainQueueBacklog() {
        let host = host(answer: { request in
            request.contains("/records?") ? "200\n{\"records\":[],\"has_more\":false}" : "200\n"
        })
        engine.calls = []
        fetched = []

        let backlogRan = OSAllocatedUnfairLock(initialState: false)
        let targetRoute = thread
        DispatchQueue.main.async {
            Thread.sleep(forTimeInterval: 0.05)
            backlogRan.withLock { $0 = true }
        }
        DispatchQueue.main.async {
            host.loadMore("older:support", query: "type=MailEntry&before_id=m1")
            host.path.append(targetRoute)
        }

        host.settle()

        XCTAssertTrue(backlogRan.withLock { $0 }, "queued main-queue backlog must run during settle()")
        XCTAssertEqual(["GET /maya-support/records?type=MailEntry&before_id=m1"], lock.withLock { fetched })
        XCTAssertTrue(engine.calls.contains { $0.hasPrefix("history ") }, "loadMore history handoff must finish during settle()")
        XCTAssertNil(host.paging["older:support"], "loadMore paging state must clear after history and draw finish")
        XCTAssertEqual([thread], host.path)
        XCTAssertEqual("thread", host.screens[thread]?.text)
    }

    @MainActor
    func testSettleFromReentrantMainActorTurnDoesNotStall() async {
        let host = self.host()
        engine.calls = []
        engine.rows = ["m3", "m2", "m1"]
        engine.noticeAfter = ["stream": "records_changed\nMailEntry:m3"]

        await host.feed("id: 8\nevent: change\ndata: {}\n\n", from: AppHost.Store(database: "/tmp/maya-support.sqlite3", endpoint: support))

        let start = ProcessInfo.processInfo.systemUptime
        host.settle()
        let elapsed = ProcessInfo.processInfo.systemUptime - start

        XCTAssertLessThan(elapsed, 1.0, "re-entrant settle() inside a @MainActor async turn must not stall")
        XCTAssertEqual(["stream id: 8\nevent: change\ndata: {}\n\n", renderMailbox], engine.calls)
        XCTAssertEqual(["m3", "m2", "m1"], host.screens[mailbox]?.children.map(\.id))
    }

    func testStoreSwitchDuringInFlightSyncErrorAndOfflinePreservesNewStoreStateAndSchedule() {
        // Case 1: In-flight HTTP error for store A after switching to unbootstrapped store B.
        do {
            let localEngine = FakeEngine()
            let localClock = ManualClock()
            let localNetwork = ManualReachability()
            let supportEntered = DispatchSemaphore(value: 0)
            let releaseSupport = DispatchSemaphore(value: 0)
            let holdSupport = Flag()
            let recorded = OSAllocatedUnfairLock<[String]>(initialState: [])

            localEngine.onOpen = { path in
                if path.contains("billing") {
                    localEngine.bootstrapped = false
                    localEngine.rows = []
                } else {
                    localEngine.bootstrapped = true
                    localEngine.rows = ["m2", "m1"]
                }
                return true
            }

            let host = AppHost(
                engine: localEngine,
                root: mailbox,
                store: { route in
                    let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                    return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
                },
                exchange: { request in
                    let line = String(request.prefix { $0 != "\n" }).replacingOccurrences(of: "http://example.test", with: "")
                    recorded.withLock { $0.append(line) }
                    if line.contains("/maya-support/events"), holdSupport.on {
                        supportEntered.signal()
                        releaseSupport.wait()
                        return "500\nserver error"
                    }
                    return "200\n"
                },
                clock: localClock,
                reachability: localNetwork
            )
            host.start()
            host.settle()
            localClock.fire()
            host.settle()
            localEngine.calls = []
            recorded.withLock { $0.removeAll() }

            holdSupport.on = true
            host.sync()
            localClock.fire()
            XCTAssertEqual(supportEntered.wait(timeout: .now() + 2), .success)

            host.replace(with: billing)
            until { host.root == self.billing && host.fetchingFirst }
            XCTAssertTrue(host.fetchingFirst)

            holdSupport.on = false
            releaseSupport.signal()
            host.settle()

            XCTAssertTrue(host.fetchingFirst, "stale store A completion must not clear store B fetchingFirst")
            XCTAssertEqual(AppHost.Status(), host.status, "stale store A HTTP error must not leak onto store B")
            XCTAssertFalse(localEngine.calls.contains("sync " + support), "stale store A replies must not be synced into store B")
            XCTAssertTrue(localClock.waiting, "store B's queued sync must be scheduled immediately after stale pass releases")
            XCTAssertEqual(0, localClock.planned.last, "stale store A failure must not back off SyncSchedule")

            localClock.fire()
            host.settle()

            XCTAssertFalse(host.fetchingFirst)
            XCTAssertEqual(AppHost.Status(), host.status)
            XCTAssertTrue(recorded.withLock { $0 }.contains("GET /maya-billing/bootstrap"))
            XCTAssertFalse(localClock.waiting)
        }

        // Case 2: In-flight offline failure for store A (with prior backoff on store A) after switching to store B.
        do {
            let localEngine = FakeEngine()
            let localClock = ManualClock()
            let localNetwork = ManualReachability()
            let supportEntered = DispatchSemaphore(value: 0)
            let releaseSupport = DispatchSemaphore(value: 0)
            let holdSupport = Flag()
            let billingOffline = Flag()
            let supportOffline = Flag()

            localEngine.onOpen = { path in
                if path.contains("billing") {
                    localEngine.bootstrapped = false
                    localEngine.rows = []
                } else {
                    localEngine.bootstrapped = true
                    localEngine.rows = ["m2", "m1"]
                }
                return true
            }

            let host = AppHost(
                engine: localEngine,
                root: mailbox,
                store: { route in
                    let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                    return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
                },
                exchange: { request in
                    if request.contains("/maya-support/") {
                        if holdSupport.on {
                            supportEntered.signal()
                            releaseSupport.wait()
                            return Transport.offline
                        }
                        return supportOffline.on ? Transport.offline : "200\n"
                    }
                    if request.contains("/maya-billing/") {
                        return billingOffline.on ? Transport.offline : "200\n"
                    }
                    return "200\n"
                },
                clock: localClock,
                reachability: localNetwork
            )
            host.start()
            host.settle()
            localClock.fire()
            host.settle()

            // Drive store A offline once so SyncSchedule has already backed off (next wait = 10s).
            supportOffline.on = true
            host.sync()
            localClock.fire()
            host.settle()
            XCTAssertTrue(host.status.offline)
            XCTAssertEqual(5, localClock.planned.last)

            // Fire store A's retry pass and pause it in flight.
            holdSupport.on = true
            localClock.fire()
            XCTAssertEqual(supportEntered.wait(timeout: .now() + 2), .success)

            // Switch to unbootstrapped store B while store A's retry is in flight.
            host.replace(with: billing)
            until { host.root == self.billing && host.fetchingFirst }
            XCTAssertFalse(host.status.offline, "switching to store B must clear store A's prior offline status")

            holdSupport.on = false
            releaseSupport.signal()
            host.settle()

            XCTAssertTrue(host.fetchingFirst, "stale offline pass must not clear store B fetchingFirst")
            XCTAssertEqual(AppHost.Status(), host.status, "stale offline failure must not leak onto store B")
            XCTAssertTrue(localClock.waiting)
            XCTAssertEqual(0, localClock.planned.last, "store B's queued pass must run immediately, not with backoff")

            // If store B's first sync fails offline, backoff must start fresh at base retry (5s, not 10s/20s).
            billingOffline.on = true
            localClock.fire()
            host.settle()
            XCTAssertTrue(host.status.offline)
            XCTAssertEqual(5, localClock.planned.last, "store B retry backoff must start at base pace.retry")

            // Store B recovers cleanly on retry.
            billingOffline.on = false
            localClock.fire()
            host.settle()
            XCTAssertFalse(host.fetchingFirst)
            XCTAssertEqual(AppHost.Status(), host.status)
            XCTAssertFalse(localClock.waiting)
        }
    }

    func testStoreSwitchViaStartDuringInFlightSyncFencesStaleCompletion() {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let localNetwork = ManualReachability()
        let useBilling = Flag()
        let supportEntered = DispatchSemaphore(value: 0)
        let releaseSupport = DispatchSemaphore(value: 0)
        let holdSupport = Flag()

        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in
                if useBilling.on {
                    return AppHost.Store(database: "/tmp/maya-billing.sqlite3", endpoint: "http://example.test/maya-billing")
                }
                return AppHost.Store(database: "/tmp/maya-support.sqlite3", endpoint: "http://example.test/maya-support")
            },
            exchange: { request in
                if request.contains("/maya-support/"), holdSupport.on {
                    supportEntered.signal()
                    releaseSupport.wait()
                    return "500\nboom"
                }
                return "200\n"
            },
            clock: localClock,
            reachability: localNetwork
        )
        host.start()
        host.settle()
        localClock.fire()
        host.settle()

        holdSupport.on = true
        host.sync()
        localClock.fire()
        XCTAssertEqual(supportEntered.wait(timeout: .now() + 2), .success)

        // Switch stores through start() to an unbootstrapped store B while store A's sync is in flight.
        useBilling.on = true
        localEngine.bootstrapped = false
        host.start()
        until { host.fetchingFirst }
        XCTAssertTrue(host.fetchingFirst)

        holdSupport.on = false
        releaseSupport.signal()
        host.settle()

        XCTAssertTrue(host.fetchingFirst, "stale store A pass must not clear fetchingFirst set by start() for store B")
        XCTAssertEqual(AppHost.Status(), host.status, "stale store A error must not leak after start() switched stores")
        XCTAssertTrue(localClock.waiting)
        XCTAssertEqual(0.3, localClock.planned.last)

        localClock.fire()
        host.settle()
        XCTAssertFalse(host.fetchingFirst)
        XCTAssertEqual(AppHost.Status(), host.status)
    }

    func testRefreshContinuationResolvesWhenStoreSwitchSupersedesInFlightPass() {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let localNetwork = ManualReachability()
        let supportEntered = DispatchSemaphore(value: 0)
        let releaseSupport = DispatchSemaphore(value: 0)
        let holdSupport = Flag()
        let refreshDone = Flag()

        localEngine.onOpen = { path in
            if path.contains("billing") {
                localEngine.bootstrapped = false
                localEngine.rows = []
            }
            return true
        }

        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { route in
                let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
            },
            exchange: { request in
                if request.contains("/maya-support/"), holdSupport.on {
                    supportEntered.signal()
                    releaseSupport.wait()
                    return Transport.offline
                }
                return "200\n"
            },
            clock: localClock,
            reachability: localNetwork
        )
        host.start()
        host.settle()
        localClock.fire()
        host.settle()

        holdSupport.on = true
        Task { @MainActor in
            await host.refresh()
            refreshDone.on = true
        }
        until { localClock.waiting }
        localClock.fire()
        XCTAssertEqual(supportEntered.wait(timeout: .now() + 2), .success)
        XCTAssertFalse(refreshDone.on)

        // Switch stores while the refresh-backed pass is in flight.
        host.replace(with: billing)
        until { host.root == self.billing && host.fetchingFirst }

        holdSupport.on = false
        releaseSupport.signal()
        until { refreshDone.on }

        XCTAssertTrue(refreshDone.on, "awaiting refresh() must resolve when its in-flight pass is superseded by a store switch")
        XCTAssertTrue(host.fetchingFirst, "superseded refresh pass must not clear store B fetchingFirst")
        XCTAssertEqual(AppHost.Status(), host.status, "superseded refresh pass must not leak offline status onto store B")
        XCTAssertTrue(localClock.waiting)
        XCTAssertEqual(0, localClock.planned.last)

        localClock.fire()
        host.settle()
        XCTAssertFalse(host.fetchingFirst)
        XCTAssertEqual(AppHost.Status(), host.status)
    }

    func testPassWhileClosedReleasesScheduleWithoutBackoffAndResolvesRefresh() {
        let localEngine = FakeEngine()
        localEngine.boots = false
        let localClock = ManualClock()
        let localNetwork = ManualReachability()
        let refreshDone = Flag()

        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { route in
                let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
            },
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: localNetwork
        )
        host.start()
        host.settle()
        localClock.fire()
        host.settle()

        XCTAssertFalse(localClock.waiting, "a pass while databaseState is .closed must not spin a retry backoff timer")

        Task { @MainActor in
            await host.refresh()
            refreshDone.on = true
        }
        until { localClock.waiting }
        localClock.fire()
        until { refreshDone.on }

        XCTAssertTrue(refreshDone.on, "refresh() must resolve even when databaseState is .closed")
        XCTAssertFalse(localClock.waiting)

        localEngine.calls = []
        host.replace(with: billing)
        host.settle()
        localClock.fire()
        host.settle()
        XCTAssertEqual("sync http://example.test/maya-billing", localEngine.calls.filter { $0.hasPrefix("sync ") }.last)
    }

    func testSyncCompletionFinishingJustBeforeStoreSwitchDoesNotLeakStatusOrBackoff() {
        final class SyncSignallingEngine: Engine, @unchecked Sendable {
            private let base = FakeEngine()
            private let lock = NSLock()
            private var watchSupportSync = false
            let supportSynced = DispatchSemaphore(value: 0)

            var calls: [String] { base.calls }
            func armSupportSyncSignal() { lock.withLock { watchSupportSync = true } }
            func boot(database: String) -> Bool { base.boot(database: database) }
            func open(database: String) -> Bool {
                let ok = base.open(database: database)
                if database.contains("billing") {
                    base.bootstrapped = false
                    base.rows = []
                }
                return ok
            }
            func notice() -> String { base.notice() }
            func error() -> String { base.error() }
            func onExchange(_ answer: @escaping (String) -> String) { base.onExchange(answer) }
            func call(_ entry: String, _ input: String) -> String? {
                let result = base.call(entry, input)
                if entry == "sync", input.contains("maya-support") {
                    let shouldSignal = lock.withLock { () -> Bool in
                        guard watchSupportSync else { return false }
                        watchSupportSync = false
                        return true
                    }
                    if shouldSignal { supportSynced.signal() }
                }
                return result
            }
        }

        let signallingEngine = SyncSignallingEngine()
        let localClock = ManualClock()
        let localNetwork = ManualReachability()
        let failSupport = Flag()
        let billingOffline = Flag()

        let host = AppHost(
            engine: signallingEngine,
            root: mailbox,
            store: { route in
                let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
            },
            exchange: { request in
                if request.contains("/maya-support/"), failSupport.on {
                    return "500\nboom"
                }
                if request.contains("/maya-billing/"), billingOffline.on {
                    return Transport.offline
                }
                return "200\n"
            },
            clock: localClock,
            reachability: localNetwork
        )
        host.start()
        host.settle()
        localClock.fire()
        host.settle()

        // Run a failing store A pass and hold the main thread while store A's `ended()`
        // and store B's `replace(with:)` both finish on the engine thread before main drains.
        failSupport.on = true
        signallingEngine.armSupportSyncSignal()
        host.sync()
        localClock.fire()
        XCTAssertEqual(signallingEngine.supportSynced.wait(timeout: .now() + 2), .success)
        // Wait for store A's `ended()` to finish queueing onto DispatchQueue.main,
        // then switch stores on the engine thread before main executes that block.
        host.thread.wait()
        host.replace(with: billing)
        host.thread.wait()

        // Now drain main: store A's queued `ended()` runs before store B's `arrive()`,
        // and must be fenced by syncEpoch so it neither leaks status nor advances backoff.
        host.settle()

        XCTAssertEqual(billing, host.root)
        XCTAssertTrue(host.fetchingFirst)
        XCTAssertEqual(AppHost.Status(), host.status)
        XCTAssertTrue(localClock.waiting)
        XCTAssertEqual(0, localClock.planned.last)

        billingOffline.on = true
        localClock.fire()
        host.settle()
        XCTAssertTrue(host.status.offline)
        XCTAssertEqual(5, localClock.planned.last, "store B retry must start at base pace.retry without store A's backoff")
    }

    func testSupersededReplaceWhileLeavingPendingWritesNeverOpensStaleDatabase() {
        let sales = Route("mailbox", ["member": "maya", "inbox": "sales"])
        let firstFlushEntered = DispatchSemaphore(value: 0)
        let releaseFirstFlush = DispatchSemaphore(value: 0)
        let firstFlushReturned = DispatchSemaphore(value: 0)
        let flushCount = OSAllocatedUnfairLock(initialState: 0)

        engine.onOpen = { path in
            if path.contains("billing") {
                self.engine.rows = ["b1"]
            } else if path.contains("sales") {
                self.engine.rows = ["s1"]
            } else {
                self.engine.rows = ["m2", "m1"]
            }
            return true
        }

        let host = host(leaveWithin: 0.12, answer: { request in
            if request.contains("POST /maya-support/mutations") || request.contains("/maya-support/mutations") {
                let attempt = flushCount.withLock { count -> Int in
                    count += 1
                    return count
                }
                if attempt == 1 {
                    firstFlushEntered.signal()
                    releaseFirstFlush.wait()
                    defer { firstFlushReturned.signal() }
                    return "200\n"
                }
            }
            return "200\n"
        })

        host.perform("archive", args: ["id": "m2"], on: mailbox)
        host.settle()
        engine.calls = []
        fetched = []

        // Start A -> B while A has a pending write, pausing B's flush in flight.
        host.replace(with: billing)
        XCTAssertEqual(firstFlushEntered.wait(timeout: .now() + 2), .success)

        // Before B's flush finishes or leaveWithin fires, supersede with A -> C.
        host.replace(with: sales)
        until { host.root == sales && host.screens[sales] != nil }

        // Let B's leaveWithin timer fire, then release B's old flush request.
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        releaseFirstFlush.signal()
        XCTAssertEqual(firstFlushReturned.wait(timeout: .now() + 2), .success)
        host.settle()

        XCTAssertEqual(sales, host.root)
        XCTAssertEqual(["s1"], host.screens[sales]?.children.map(\.id))
        XCTAssertNil(host.screens[billing], "superseded switch must not publish stale store screens")
        XCTAssertFalse(engine.calls.contains("open /tmp/maya-billing.sqlite3"), "superseded switch must never open stale database")
        XCTAssertTrue(engine.calls.contains("open /tmp/maya-sales.sqlite3"))
    }

    func testSupersededReplaceReturningToSameDatabaseIgnoresStaleSwitchAndTimeout() {
        let flushEntered = DispatchSemaphore(value: 0)
        let releaseFlush = DispatchSemaphore(value: 0)
        let flushReturned = DispatchSemaphore(value: 0)
        let holdFlush = Flag()
        holdFlush.on = true

        let host = host(leaveWithin: 0.12, answer: { request in
            if request.contains("/maya-support/mutations"), holdFlush.on {
                holdFlush.on = false
                flushEntered.signal()
                releaseFlush.wait()
                flushReturned.signal()
            }
            return "200\n"
        })

        host.perform("archive", args: ["id": "m2"], on: mailbox)
        host.settle()
        host.typed[mailbox] = ["draft": "keep me"]
        engine.calls = []

        // Start A -> B while A has a pending write, pausing B's flush in flight.
        host.replace(with: billing)
        XCTAssertEqual(flushEntered.wait(timeout: .now() + 2), .success)

        // Immediately switch back to A (fast same-database path).
        host.replace(with: mailbox)
        host.thread.wait()

        // Wait past leaveWithin so B's timer fires, then complete B's old flush.
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        releaseFlush.signal()
        XCTAssertEqual(flushReturned.wait(timeout: .now() + 2), .success)
        host.settle()

        XCTAssertEqual(mailbox, host.root)
        XCTAssertNotNil(host.screens[mailbox])
        XCTAssertNil(host.screens[billing])
        XCTAssertEqual(["draft": "keep me"], host.typed[mailbox], "superseded switch must not wipe typed state after returning to A")
        XCTAssertFalse(engine.calls.contains("open /tmp/maya-billing.sqlite3"), "superseded switch must never open B after returning to A")
    }

    func testStartCancelsPendingLeaveWithinReplace() {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let localNetwork = ManualReachability()
        let flushEntered = DispatchSemaphore(value: 0)
        let releaseFlush = DispatchSemaphore(value: 0)
        let flushReturned = DispatchSemaphore(value: 0)
        let holdFlush = Flag()
        holdFlush.on = true

        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { route in
                let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
            },
            leaveWithin: 0.12,
            exchange: { request in
                if request.contains("/maya-support/mutations"), holdFlush.on {
                    holdFlush.on = false
                    flushEntered.signal()
                    releaseFlush.wait()
                    flushReturned.signal()
                }
                return "200\n"
            },
            clock: localClock,
            reachability: localNetwork
        )
        host.start()
        host.settle()
        localClock.fire()
        host.settle()

        host.perform("archive", args: ["id": "m2"], on: mailbox)
        host.settle()
        localEngine.calls = []

        host.replace(with: billing)
        XCTAssertEqual(flushEntered.wait(timeout: .now() + 2), .success)

        host.start()
        host.thread.wait()

        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        releaseFlush.signal()
        XCTAssertEqual(flushReturned.wait(timeout: .now() + 2), .success)
        host.settle()

        XCTAssertEqual(mailbox, host.root)
        XCTAssertNil(host.screens[billing])
        XCTAssertFalse(localEngine.calls.contains("open /tmp/maya-billing.sqlite3"), "start() must cancel pending leaveWithin replace(with:)")
    }

    func testStartFollowedImmediatelyByReplaceBootsThenOpensTargetStore() {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let localNetwork = ManualReachability()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { route in
                let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
            },
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: localNetwork
        )

        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        host.thread.run {
            entered.signal()
            release.wait()
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)

        host.start()
        host.replace(with: billing)
        release.signal()
        host.settle()

        XCTAssertEqual(billing, host.root)
        XCTAssertEqual(["b1"], host.screens[billing]?.children.map(\.id))
        XCTAssertEqual(
            "boot /tmp/maya-support.sqlite3",
            localEngine.calls.first,
            "cold-boot start(); replace(with:) must boot the engine first"
        )
        XCTAssertTrue(localEngine.calls.contains("open /tmp/maya-billing.sqlite3"))
    }

    func testReplaceFollowedByFailedReplaceStaysConsistentOnOpenedStore() {
        let locked = Route("mailbox", ["member": "maya", "inbox": "locked"])
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let localNetwork = ManualReachability()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { route in
                let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
            },
            exchange: { request in
                request.contains("/records?") ? "200\n{\"records\":[\"b-page\"],\"has_more\":false}" : "200\n"
            },
            clock: localClock,
            reachability: localNetwork
        )
        host.start()
        host.settle()
        localClock.fire()
        host.settle()

        // Open billing on EngineThread and queue its arrive() on main, then immediately
        // issue a failing replace(with: locked) before main drains.
        host.replace(with: billing)
        host.thread.wait()
        host.replace(with: locked)
        host.thread.wait()
        host.settle()

        XCTAssertEqual(billing, host.root, "root must reflect the billing database that remained open")
        XCTAssertEqual(["b1"], host.screens[billing]?.children.map(\.id))
        XCTAssertNil(host.screens[locked])
        XCTAssertEqual("ArgumentError: No screen named nowhere", host.status.error, "failed open must still report its error")

        // Paging fence must match billing's store epoch so loadMore works without split-brain.
        localEngine.calls = []
        host.loadMore("older:billing", query: "type=MailEntry&before_id=b1")
        host.settle()
        XCTAssertNil(host.paging["older:billing"])
        XCTAssertEqual(1, localEngine.calls.filter { $0.hasPrefix("history ") }.count)
    }

    func testAskerChangedFencesInFlightSyncAndShellHydrationWhilePreservingPerformNative() {
        // Case 1: askerChanged() during an in-flight sync pass on the same Store.
        do {
            let localEngine = FakeEngine()
            localEngine.bootstrapped = false
            let localClock = ManualClock()
            let localNetwork = ManualReachability()
            let userAEntered = DispatchSemaphore(value: 0)
            let releaseUserA = DispatchSemaphore(value: 0)
            let userAReturned = DispatchSemaphore(value: 0)
            let asker = OSAllocatedUnfairLock(initialState: "alice")
            let holdAlice = Flag()
            holdAlice.on = true

            let host = AppHost(
                engine: localEngine,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/shared-asker.sqlite3", endpoint: self.support) },
                exchange: { request in
                    let who = asker.withLock { $0 }
                    if who == "alice", holdAlice.on, request.contains("/bootstrap") {
                        holdAlice.on = false
                        userAEntered.signal()
                        releaseUserA.wait()
                        defer { userAReturned.signal() }
                        return "500\nalice-stale-error"
                    }
                    return "200\n"
                },
                clock: localClock,
                reachability: localNetwork
            )
            host.start()
            host.settle()
            XCTAssertTrue(host.fetchingFirst)
            localEngine.calls = []

            localClock.fire()
            XCTAssertEqual(userAEntered.wait(timeout: .now() + 2), .success)

            // Bob signs in on the same shared Store while Alice's bootstrap is in flight.
            asker.withLock { $0 = "bob" }
            host.askerChanged()

            releaseUserA.signal()
            XCTAssertEqual(userAReturned.wait(timeout: .now() + 2), .success)
            host.settle()

            XCTAssertFalse(localEngine.calls.contains("sync " + support), "stale asker reply must not be synced into SQLite")
            XCTAssertTrue(host.fetchingFirst, "stale asker pass must not clear fetchingFirst")
            XCTAssertEqual(AppHost.Status(), host.status, "stale asker error must not clobber status")
            XCTAssertTrue(localClock.waiting)
            XCTAssertEqual(0.3, localClock.planned.last, "stale asker error must not back off SyncSchedule")

            // Bob's subsequent sync pass succeeds cleanly.
            localClock.fire()
            host.settle()

            XCTAssertTrue(localEngine.calls.contains("sync " + support))
            XCTAssertFalse(host.fetchingFirst)
            XCTAssertEqual(AppHost.Status(), host.status)
            XCTAssertFalse(localClock.waiting)
        }

        // Case 2: askerChanged() during an in-flight shell hydration on the same Store.
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ir-asker-shell-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let dbPath = dir.appendingPathComponent("shared.sqlite3").path
            let sqliteBytes = Data("SQLite format 3\0alice-shell".utf8)

            let localEngine = FakeEngine()
            localEngine.bootstrapped = false
            localEngine.shellFingerprint = "fp-shared"
            let localClock = ManualClock()
            let localNetwork = ManualReachability()
            let grantEntered = DispatchSemaphore(value: 0)
            let releaseGrant = DispatchSemaphore(value: 0)
            let grantReturned = DispatchSemaphore(value: 0)
            let asker = OSAllocatedUnfairLock(initialState: "alice")
            let holdGrant = Flag()
            holdGrant.on = true
            let downloadedPaths = OSAllocatedUnfairLock<[String]>(initialState: [])

            let host = AppHost(
                engine: localEngine,
                root: mailbox,
                store: { _ in AppHost.Store(database: dbPath, endpoint: self.support) },
                exchange: { request in
                    if request.contains("/shell?fingerprint=fp-shared") {
                        let who = asker.withLock { $0 }
                        if who == "alice", holdGrant.on {
                            holdGrant.on = false
                            grantEntered.signal()
                            releaseGrant.wait()
                            defer { grantReturned.signal() }
                            return "200\n{\"path\":\"/shell/file?token=alice\",\"cursor\":10,\"identity\":\"id-alice\"}"
                        }
                        return "404\n"
                    }
                    return "200\n"
                },
                download: { address in
                    downloadedPaths.withLock { $0.append(address) }
                    return (200, sqliteBytes)
                },
                clock: localClock,
                reachability: localNetwork
            )
            host.start()
            host.settle()
            XCTAssertTrue(host.fetchingFirst)
            localEngine.calls = []

            localClock.fire()
            XCTAssertEqual(grantEntered.wait(timeout: .now() + 2), .success)

            asker.withLock { $0 = "bob" }
            host.askerChanged()

            releaseGrant.signal()
            XCTAssertEqual(grantReturned.wait(timeout: .now() + 2), .success)
            host.settle()

            XCTAssertFalse(localEngine.calls.contains { $0.contains(".shell.") }, "stale asker shell must never be opened or promoted")
            XCTAssertTrue(host.fetchingFirst, "stale asker shell hydration must not clear fetchingFirst")
            let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.filter { $0.contains(".shell.") } ?? []
            XCTAssertEqual([], leftovers, "rejected stale staged shell must be cleaned up")

            // Bob's pass falls back to /bootstrap and completes cleanly.
            localClock.fire()
            host.settle()
            XCTAssertFalse(host.fetchingFirst)
            XCTAssertTrue(localEngine.calls.contains("sync " + support))
        }
    }

    @MainActor
    func testAskerChangedInsidePerformNativePreservesCapabilityDelivery() async {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let localNetwork = ManualReachability()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/shared-native-session.sqlite3", endpoint: self.support) },
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: localNetwork
        )
        let capabilities = Capabilities(standard: false)
        capabilities.add("session.sign_in") { _ in
            host.askerChanged()
            let refreshTask = Task { @MainActor in await host.refresh() }
            for _ in 0..<400 where host.refreshing.isEmpty || !localClock.waiting {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            localClock.fire()
            await refreshTask.value
            return ["person": "bob"]
        }
        host.capabilities = capabilities
        host.start()
        host.settle()
        localClock.fire()
        host.settle()
        localEngine.calls = []

        host.perform("native:session.sign_in", on: mailbox)
        for _ in 0..<400 where !localEngine.calls.contains(where: { $0.contains("native:session.sign_in") }) {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        host.settle()

        XCTAssertTrue(
            localEngine.calls.contains("action mailbox inbox=support,member=maya native:session.sign_in  values person=bob")
                || localEngine.calls.contains("action mailbox inbox=support,member=maya native:session.sign_in values person=bob"),
            "performNative must still deliver facts after askerChanged() on the same Store; calls: \(localEngine.calls)"
        )
    }

    @MainActor
    func testStaleEpochStreamEventsAreDroppedAfterAskerChangedAndStoreReopen() async {
        let host = self.host()
        let first = await host.streamAddress()
        XCTAssertNotNil(first)
        guard let first else { return }

        // Advance syncEpoch via askerChanged() on the same Store.
        host.askerChanged()
        let second = await host.streamAddress()
        XCTAssertNotNil(second)
        guard let second else { return }
        XCTAssertEqual(first.store, second.store)
        XCTAssertNotEqual(first.epoch, second.epoch)

        engine.calls = []
        await host.feed("id: 8\nevent: change\ndata: {\"user\":\"old\"}\n\n", from: first.store, epoch: first.epoch)
        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("stream") }, "stale-epoch SSE event after askerChanged() must be dropped")

        await host.feed("id: 9\nevent: change\ndata: {\"user\":\"new\"}\n\n", from: second.store, epoch: second.epoch)
        XCTAssertEqual(["stream id: 9\nevent: change\ndata: {\"user\":\"new\"}\n\n"], engine.calls.filter { $0.hasPrefix("stream") })

        // Switch away to billing and back to support so the exact same Store is open again at a new epoch.
        host.replace(with: billing)
        pass(host)
        host.replace(with: mailbox)
        pass(host)

        let third = await host.streamAddress()
        XCTAssertNotNil(third)
        guard let third else { return }
        XCTAssertEqual(first.store, third.store)
        XCTAssertNotEqual(second.epoch, third.epoch)

        engine.calls = []
        await host.feed("id: 10\nevent: change\ndata: {\"reopen\":\"stale\"}\n\n", from: second.store, epoch: second.epoch)
        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("stream") }, "stale-epoch SSE event after store reopen must be dropped")

        await host.feed("id: 11\nevent: change\ndata: {\"reopen\":\"fresh\"}\n\n", from: third.store, epoch: third.epoch)
        XCTAssertEqual(["stream id: 11\nevent: change\ndata: {\"reopen\":\"fresh\"}\n\n"], engine.calls.filter { $0.hasPrefix("stream") })
    }

    func testStaleDrawDoesNotClobberScreensErrorOrChangedAfterAskerChangedOrStoreSwitch() {
        // Case 1: Stale draw queued on main before askerChanged() must not overwrite screens, error, or fire changed?().
        do {
            let localEngine = FakeEngine()
            let localClock = ManualClock()
            let localNetwork = ManualReachability()
            let host = AppHost(
                engine: localEngine,
                root: mailbox,
                store: { route in
                    let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                    return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
                },
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: localNetwork
            )
            host.start()
            host.settle()
            localClock.fire()
            host.settle()
            XCTAssertEqual(["m2", "m1"], host.screens[mailbox]?.children.map(\.id))

            var changedCalls = 0
            host.changed = { changedCalls += 1 }
            localEngine.rows = ["stale-asker-row"]
            host.thread.run { host.draw(recordsChanged: true) }
            host.thread.wait()

            // Advance syncEpoch on main before the stale draw's main-queue block runs.
            host.askerChanged()
            host.settle()

            XCTAssertEqual(["m2", "m1"], host.screens[mailbox]?.children.map(\.id), "stale draw after askerChanged() must not overwrite screens")
            XCTAssertEqual(0, changedCalls, "stale draw after askerChanged() must not fire changed?()")

            // Also verify stale render error does not clobber status.error after askerChanged().
            localEngine.raises.insert("render")
            host.thread.run { host.draw() }
            host.thread.wait()
            host.askerChanged()
            host.settle()
            XCTAssertEqual("", host.status.error, "stale draw error after askerChanged() must not set status.error")
        }

        // Case 2: Stale draw error and changed?() from Store A must not clobber Store B after replace(with:).
        do {
            let localEngine = FakeEngine()
            let localClock = ManualClock()
            let localNetwork = ManualReachability()
            localEngine.onOpen = { path in
                if path.contains("billing") {
                    localEngine.raises.remove("render")
                    localEngine.rows = ["b1"]
                }
                return true
            }
            let host = AppHost(
                engine: localEngine,
                root: mailbox,
                store: { route in
                    let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                    return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
                },
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: localNetwork
            )
            host.start()
            host.settle()
            localClock.fire()
            host.settle()

            var changedCalls = 0
            host.changed = { changedCalls += 1 }
            localEngine.raises.insert("render")
            host.thread.run { host.draw(recordsChanged: true) }
            host.thread.wait()

            host.replace(with: billing)
            host.thread.wait()
            host.settle()

            XCTAssertEqual(billing, host.root)
            XCTAssertEqual(["b1"], host.screens[billing]?.children.map(\.id))
            XCTAssertEqual("", host.status.error, "stale Store A render error must not leak onto Store B")
            XCTAssertEqual(0, changedCalls, "stale Store A changed?() must not fire after switching to Store B")
        }
    }

    func testSupersededArriveAndStartMainPublishesDoNotClobberActiveStore() {
        // Case 1: replace(with: billing) immediately superseded by replace(with: sales) before main drains.
        do {
            let sales = Route("mailbox", ["member": "maya", "inbox": "sales"])
            let localEngine = FakeEngine()
            let localClock = ManualClock()
            let localNetwork = ManualReachability()
            localEngine.onOpen = { path in
                if path.contains("billing") {
                    localEngine.rows = ["b1"]
                } else if path.contains("sales") {
                    localEngine.rows = ["s1"]
                }
                return true
            }
            let host = AppHost(
                engine: localEngine,
                root: mailbox,
                store: { route in
                    let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                    return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
                },
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: localNetwork
            )
            host.start()
            host.settle()
            localClock.fire()
            host.settle()

            var observedRoots: [Route] = []
            let cancellable = host.$root.dropFirst().sink { observedRoots.append($0) }
            defer { cancellable.cancel() }
            var switchedCalls = 0
            host.switched = { switchedCalls += 1 }

            host.replace(with: billing)
            host.thread.wait()
            host.replace(with: sales)
            host.thread.wait()
            host.settle()

            XCTAssertEqual(sales, host.root)
            XCTAssertEqual([sales], observedRoots, "superseded arrive(billing) must not publish billing as root")
            XCTAssertEqual(1, switchedCalls, "superseded arrive(billing) must not fire switched?()")
            XCTAssertEqual(["s1"], host.screens[sales]?.children.map(\.id))
            XCTAssertNil(host.screens[billing])
        }

        // Case 2: replace(with: billing) followed by same-DB replace(with: billingUnread) before main drains
        // still applies store-switch cleanup (typed cleared, pagingFence synced) on the superseding arrival.
        do {
            let billingUnread = Route("mailbox", ["member": "maya", "inbox": "billing", "filter": "unread"])
            let localEngine = FakeEngine()
            let localClock = ManualClock()
            let localNetwork = ManualReachability()
            let host = AppHost(
                engine: localEngine,
                root: mailbox,
                store: { route in
                    let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                    return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
                },
                exchange: { request in
                    request.contains("/records?") ? "200\n{\"records\":[\"b-page\"],\"has_more\":false}" : "200\n"
                },
                clock: localClock,
                reachability: localNetwork
            )
            host.start()
            host.settle()
            localClock.fire()
            host.settle()

            host.typed[mailbox] = ["draft": "store-a-draft"]
            var observedRoots: [Route] = []
            let cancellable = host.$root.dropFirst().sink { observedRoots.append($0) }
            defer { cancellable.cancel() }

            host.replace(with: billing)
            host.thread.wait()
            host.replace(with: billingUnread)
            host.thread.wait()
            host.settle()

            XCTAssertEqual(billingUnread, host.root)
            XCTAssertEqual([billingUnread], observedRoots, "superseded arrive(billing) must not flash billing")
            XCTAssertEqual([:], host.typed, "store switch cleanup must still clear previous store's typed state")

            localEngine.calls = []
            host.loadMore("older:billing", query: "type=MailEntry&before_id=b1")
            host.settle()
            XCTAssertNil(host.paging["older:billing"])
            XCTAssertEqual(1, localEngine.calls.filter { $0.hasPrefix("history ") }.count, "pagingFence must stay synced after carried-forward store switch")
        }

        // Case 3: start() superseded by replace(with: billing) before main drains does not publish start()'s fetchingFirst.
        do {
            let localEngine = FakeEngine()
            localEngine.bootstrapped = true
            localEngine.onOpen = { path in
                if path.contains("billing") {
                    localEngine.bootstrapped = false
                    localEngine.rows = []
                }
                return true
            }
            let localClock = ManualClock()
            let localNetwork = ManualReachability()
            let host = AppHost(
                engine: localEngine,
                root: mailbox,
                store: { route in
                    let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                    return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
                },
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: localNetwork
            )

            var observedFetchingFirst: [Bool] = []
            let cancellable = host.$fetchingFirst.dropFirst().sink { observedFetchingFirst.append($0) }
            defer { cancellable.cancel() }

            host.start()
            host.thread.wait()
            host.replace(with: billing)
            host.thread.wait()
            host.settle()

            XCTAssertEqual(billing, host.root)
            XCTAssertTrue(host.fetchingFirst)
            XCTAssertEqual([true], observedFetchingFirst, "superseded start() must not publish its stale fetchingFirst")
        }

        // Case 4: start() followed by askerChanged() before main drains still publishes fetchingFirst cleanly.
        do {
            let localEngine = FakeEngine()
            localEngine.bootstrapped = false
            let localClock = ManualClock()
            let localNetwork = ManualReachability()
            let host = AppHost(
                engine: localEngine,
                root: mailbox,
                store: { route in
                    let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                    return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
                },
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: localNetwork
            )

            host.start()
            host.thread.wait()
            host.askerChanged()
            host.settle()

            XCTAssertTrue(host.fetchingFirst, "start() + askerChanged() must preserve fetchingFirst for the open store")
        }
    }

    func testStaleStoreNoticesDoNotOverwriteActiveStoreNotices() {
        let noticeA = """
        {"id":"n-a","mutation_id":"m-a","kind":"rejected","record_type":"MailEntry","record_id":"r-a","operation":"update","reason":"Store A rejected","attempted_changes":{},"server_attributes":{},"server_version":1}
        """
        let noticeB = """
        {"id":"n-b","mutation_id":"m-b","kind":"rejected","record_type":"MailEntry","record_id":"r-b","operation":"update","reason":"Store B rejected","attempted_changes":{},"server_attributes":{},"server_version":1}
        """

        final class NoticeSwitchEngine: Engine, @unchecked Sendable {
            private let base = FakeEngine()
            private let lock = NSLock()
            var activeDB = ""
            var noticeToEmit = ""
            var noticesByDB: [String: String] = [:]
            var customNoticeResponses: [String: String] = [:]

            func boot(database: String) -> Bool {
                lock.withLock { activeDB = database }
                return base.boot(database: database)
            }
            func open(database: String) -> Bool {
                lock.withLock { activeDB = database }
                return base.open(database: database)
            }
            func notice() -> String {
                lock.withLock {
                    let current = noticeToEmit
                    noticeToEmit = ""
                    return current
                }
            }
            func error() -> String { base.error() }
            func onExchange(_ answer: @escaping (String) -> String) { base.onExchange(answer) }
            func call(_ entry: String, _ input: String) -> String? {
                if entry == "cursor" {
                    let count = lock.withLock { noticesByDB[activeDB] == nil ? 0 : 1 }
                    return "cursor=7 pending=0 bootstrap=ready identity= notices=\(count)"
                }
                if entry == "notices" {
                    let obj = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] ?? [:]
                    let action = obj["action"] as? String ?? ""
                    return lock.withLock {
                        if let custom = customNoticeResponses[action] { return custom }
                        if action == "list", let json = noticesByDB[activeDB] {
                            return "{\"ok\":true,\"notices\":[\(json)]}"
                        }
                        return "{\"ok\":true,\"notices\":[]}"
                    }
                }
                return base.call(entry, input)
            }
        }

        let noticeEngine = NoticeSwitchEngine()
        noticeEngine.noticesByDB["/tmp/maya-support.sqlite3"] = noticeA
        noticeEngine.noticesByDB["/tmp/maya-billing.sqlite3"] = noticeB
        let localClock = ManualClock()
        let localNetwork = ManualReachability()
        let host = AppHost(
            engine: noticeEngine,
            root: mailbox,
            store: { route in
                let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
            },
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: localNetwork
        )
        host.start()
        host.settle()
        localClock.fire()
        host.settle()
        XCTAssertEqual(["n-a"], host.notices.map(\.id))

        // 1. Stale mergeNotices + loadNoticesIfNeeded from Store A queued before switching to Store B
        // (and before askerChanged() where no new store loadNoticesIfNeeded overwrites it).
        noticeEngine.noticeToEmit = "records_changed\nsync_notice:" + noticeA
        var observedNoticeIDs: [[String]] = []
        let noticesCancellable = host.$notices.dropFirst().sink { observedNoticeIDs.append($0.map(\.id)) }
        defer { noticesCancellable.cancel() }

        host.thread.run {
            _ = host.recordsChanged()
            host.loadNoticesIfNeeded(from: ["notices": "1"])
        }
        host.thread.wait()

        host.replace(with: billing)
        host.thread.wait()
        host.settle()

        XCTAssertEqual(["n-b"], host.notices.map(\.id), "Store A's stale loadNoticesIfNeeded/mergeNotices must not overwrite Store B's notices")
        XCTAssertEqual([["n-b"]], observedNoticeIDs, "Store A's stale loadNoticesIfNeeded/mergeNotices must not publish after Store B opened")

        // Stale mergeNotices + loadNoticesIfNeeded queued before askerChanged() must not overwrite notices.
        noticeEngine.noticeToEmit = "records_changed\nsync_notice:" + noticeA
        host.thread.run {
            _ = host.recordsChanged()
            host.loadNoticesIfNeeded(from: ["notices": "0"])
        }
        host.thread.wait()
        host.askerChanged()
        host.settle()

        XCTAssertEqual(["n-b"], host.notices.map(\.id), "stale mergeNotices/loadNoticesIfNeeded before askerChanged() must not mutate notices")

        // 2. Stale resolveNotice (returning error + notices) and changeWrite from Store B queued before switching back to Store A.
        noticeEngine.customNoticeResponses["dismiss"] = "{\"ok\":false,\"error\":\"Stale resolve error\",\"notices\":[\(noticeB)]}"
        noticeEngine.customNoticeResponses["write_amend"] = "{\"ok\":false,\"error\":\"Stale write error\",\"notices\":[\(noticeB)]}"

        host.dismissNotice("n-b")
        host.changeWrite(.amend, type: "MailEntry", id: "r-b")
        host.thread.wait()

        host.replace(with: mailbox)
        host.thread.wait()
        host.settle()

        XCTAssertEqual(["n-a"], host.notices.map(\.id), "Store B's stale resolveNotice/changeWrite must not overwrite Store A's notices")
        XCTAssertEqual("", host.status.error, "Store B's stale resolveNotice/changeWrite errors must not leak onto Store A")

        // 3. Stale notice update before askerChanged() must not overwrite notices or error after askerChanged().
        noticeEngine.customNoticeResponses["dismiss"] = "{\"ok\":false,\"error\":\"Old asker error\",\"notices\":[\(noticeB)]}"
        host.dismissNotice("n-a")
        host.thread.wait()
        host.askerChanged()
        host.settle()

        XCTAssertEqual(["n-a"], host.notices.map(\.id), "stale resolveNotice before askerChanged() must not overwrite notices")
        XCTAssertEqual("", host.status.error, "stale resolveNotice error before askerChanged() must not surface after askerChanged()")
    }

    @MainActor
    func testPerformNativeFencesStoreRoundTripABA() async throws {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let localNetwork = ManualReachability()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { route in
                let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
            },
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: localNetwork
        )
        var resumeCapability: (([String: String]) -> Void)?
        var capabilityEntered: CheckedContinuation<Void, Never>?
        let capabilities = Capabilities(standard: false)
        capabilities.add("prompt.pick") { _ in
            let picked: [String: String] = await withCheckedContinuation { continuation in
                resumeCapability = { continuation.resume(returning: $0) }
                capabilityEntered?.resume()
                capabilityEntered = nil
            }
            return picked
        }
        host.capabilities = capabilities
        host.start()
        host.settle()
        localClock.fire()
        host.settle()
        localEngine.calls = []

        let nativeTask = host.performNativeTask("native:prompt.pick", on: mailbox)
        if resumeCapability == nil {
            await withCheckedContinuation { continuation in
                capabilityEntered = continuation
            }
        }
        let resume = try XCTUnwrap(resumeCapability)

        // Switch Store A -> Store B -> Store A while the native capability prompt is suspended.
        host.replace(with: billing)
        host.settle()
        host.replace(with: mailbox)
        host.settle()
        localEngine.calls = []

        resume(["picked": "stale-from-first-visit"])
        await nativeTask.value
        host.settle()

        XCTAssertFalse(
            localEngine.calls.contains(where: { $0.contains("native:prompt.pick") }),
            "performNative must drop stale results after an A->B->A store round-trip; calls: \(localEngine.calls)"
        )
    }

    func testPerformDoesNotClearTypedTextAfterAskerChangedOrStoreSwitch() {
        // Case 1: askerChanged() before perform's main-thread typed clear drains.
        do {
            let localEngine = FakeEngine()
            let localClock = ManualClock()
            let localNetwork = ManualReachability()
            let host = AppHost(
                engine: localEngine,
                root: mailbox,
                store: { route in
                    let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                    return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
                },
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: localNetwork
            )
            host.start()
            host.settle()
            localClock.fire()
            host.settle()

            host.typed[mailbox] = ["body": "hello"]
            host.perform("archive", args: ["id": "m2"], on: mailbox)
            host.thread.wait()

            // New asker takes over and types the same text before the old perform's clear runs on main.
            host.askerChanged()
            host.typed[mailbox] = ["body": "hello"]
            host.settle()

            XCTAssertEqual(["body": "hello"], host.typed[mailbox], "completed action from previous asker must not clear new asker's typed text")
        }

        // Case 2: store switch via start() onto the same route before perform's typed clear drains.
        do {
            let localEngine = FakeEngine()
            let localClock = ManualClock()
            let localNetwork = ManualReachability()
            let useSecondStore = Flag()
            let host = AppHost(
                engine: localEngine,
                root: mailbox,
                store: { _ in
                    let suffix = useSecondStore.on ? "store-b" : "store-a"
                    return AppHost.Store(database: "/tmp/\(suffix).sqlite3", endpoint: "http://example.test/\(suffix)")
                },
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: localNetwork
            )
            host.start()
            host.settle()
            localClock.fire()
            host.settle()

            host.typed[mailbox] = ["body": "hello"]
            host.perform("archive", args: ["id": "m2"], on: mailbox)
            host.thread.wait()

            useSecondStore.on = true
            host.start()
            host.thread.wait()
            host.typed[mailbox] = ["body": "hello"]
            host.settle()

            XCTAssertEqual(["body": "hello"], host.typed[mailbox], "completed action from Store A must not clear typed text on Store B")
        }
    }

    func testLeftReturnsTrueForNonNilDatabaseWhenClosedAndPageOrTakeRejectsIt() async throws {
        let localEngine = FakeEngine()
        localEngine.boots = false
        let localClock = ManualClock()
        let localNetwork = ManualReachability()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/maya-support.sqlite3", endpoint: self.support) },
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: localNetwork
        )
        host.start()
        host.settle()
        localEngine.calls = []

        let leftNonNil = await host.onThread { host.left("/tmp/maya-support.sqlite3") }
        let leftNil = await host.onThread { host.left(nil) }
        XCTAssertTrue(leftNonNil, "left(_:) must return true for a non-nil database when databaseState is .closed")
        XCTAssertFalse(leftNil, "left(nil) must remain false")

        let reply = await host.page("POST /orders HTTP/1.1\r\n\r\ntitle=stale", of: "/tmp/maya-support.sqlite3")
        XCTAssertNil(reply)
        XCTAssertEqual([], localEngine.calls, "page(_:of:) must not execute against a closed engine for a previous database")

        let form = try XCTUnwrap(WriteForm(
            path: "/ir/sync_notices/writes/retry",
            mount: "/ir",
            body: "record_type=Order&record_id=o-1"
        ))
        let problem = await host.take(form, of: "/tmp/maya-support.sqlite3")
        XCTAssertEqual("Another account was opened.", problem)
        XCTAssertEqual([], localEngine.calls, "take(_:of:) must not execute against a closed engine for a previous database")
    }

    func testStoreOpenNoticesSurviveAskerChangedBeforeMainDrains() {
        let noticeA = """
        {"id":"n-a","mutation_id":"m-a","kind":"rejected","record_type":"MailEntry","record_id":"r-a","operation":"update","reason":"Store A rejected","attempted_changes":{},"server_attributes":{},"server_version":1}
        """
        let noticeB = """
        {"id":"n-b","mutation_id":"m-b","kind":"rejected","record_type":"MailEntry","record_id":"r-b","operation":"update","reason":"Store B rejected","attempted_changes":{},"server_attributes":{},"server_version":1}
        """

        final class StoreNoticeEngine: Engine, @unchecked Sendable {
            private let base = FakeEngine()
            private let lock = NSLock()
            var activeDB = ""
            var noticesByDB: [String: String] = [:]

            func boot(database: String) -> Bool {
                lock.withLock { activeDB = database }
                return base.boot(database: database)
            }
            func open(database: String) -> Bool {
                lock.withLock { activeDB = database }
                return base.open(database: database)
            }
            func notice() -> String { base.notice() }
            func error() -> String { base.error() }
            func onExchange(_ answer: @escaping (String) -> String) { base.onExchange(answer) }
            func call(_ entry: String, _ input: String) -> String? {
                if entry == "cursor" {
                    let count = lock.withLock { noticesByDB[activeDB] == nil ? 0 : 1 }
                    return "cursor=7 pending=0 bootstrap=ready identity= notices=\(count)"
                }
                if entry == "notices" {
                    return lock.withLock {
                        if let json = noticesByDB[activeDB] {
                            return "{\"ok\":true,\"notices\":[\(json)]}"
                        }
                        return "{\"ok\":true,\"notices\":[]}"
                    }
                }
                return base.call(entry, input)
            }
        }

        // Case 1: askerChanged() racing arrive(at:) before main drains still updates notices
        // both to a store with notices and to a store with zero notices.
        do {
            let sales = Route("mailbox", ["member": "maya", "inbox": "sales"])
            let noticeEngine = StoreNoticeEngine()
            noticeEngine.noticesByDB["/tmp/maya-support.sqlite3"] = noticeA
            noticeEngine.noticesByDB["/tmp/maya-billing.sqlite3"] = noticeB
            let localClock = ManualClock()
            let localNetwork = ManualReachability()
            let host = AppHost(
                engine: noticeEngine,
                root: mailbox,
                store: { route in
                    let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                    return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
                },
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: localNetwork
            )
            host.start()
            host.settle()
            XCTAssertEqual(["n-a"], host.notices.map(\.id))

            host.replace(with: billing)
            host.thread.wait()
            host.askerChanged()
            host.settle()

            XCTAssertEqual(billing, host.root)
            XCTAssertEqual(["n-b"], host.notices.map(\.id), "askerChanged() racing arrive(at:) must not drop Store B's notices")

            host.replace(with: sales)
            host.thread.wait()
            host.askerChanged()
            host.settle()

            XCTAssertEqual(sales, host.root)
            XCTAssertEqual([], host.notices.map(\.id), "askerChanged() racing arrive(at:) must still clear notices for a store with none")
        }

        // Case 2: askerChanged() racing start() before main drains still publishes the booted store's notices.
        do {
            let noticeEngine = StoreNoticeEngine()
            noticeEngine.noticesByDB["/tmp/store-a.sqlite3"] = noticeA
            noticeEngine.noticesByDB["/tmp/store-b.sqlite3"] = noticeB
            let useSecondStore = Flag()
            let localClock = ManualClock()
            let localNetwork = ManualReachability()
            let host = AppHost(
                engine: noticeEngine,
                root: mailbox,
                store: { _ in
                    let suffix = useSecondStore.on ? "store-b" : "store-a"
                    return AppHost.Store(database: "/tmp/\(suffix).sqlite3", endpoint: "http://example.test/\(suffix)")
                },
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: localNetwork
            )

            host.start()
            host.thread.wait()
            host.askerChanged()
            host.settle()
            XCTAssertEqual(["n-a"], host.notices.map(\.id), "askerChanged() racing initial start() must not drop Store A's notices")

            useSecondStore.on = true
            host.start()
            host.thread.wait()
            host.askerChanged()
            host.settle()
            XCTAssertEqual(["n-b"], host.notices.map(\.id), "askerChanged() racing store-switching start() must not drop Store B's notices")
        }
    }

    func testFailedStartDoesNotClearBootErrorViaCarriedForwardRecovered() {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let localNetwork = ManualReachability()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { route in
                let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
            },
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: localNetwork
        )
        host.start()
        host.settle()

        // Put the host into an unavailable state so the next open commits unappliedRecovered = true.
        host.thread.run {
            host.databaseState = .unavailable("Previous database unavailable")
            host.report("Previous database unavailable")
        }
        host.settle()
        XCTAssertEqual("Previous database unavailable", host.status.error)

        // Recover via replace(with:) on EngineThread without draining main yet.
        host.replace(with: billing)
        host.thread.wait()

        // Immediately supersede with a failing start() before the recovered publication drains on main.
        localEngine.boots = false
        host.start()
        host.thread.wait()
        host.settle()

        XCTAssertEqual(
            localEngine.error(),
            host.status.error,
            "failed start() must clear carried-forward unappliedRecovered and keep its boot error banner"
        )
    }

    func testLentMainDispatchIsFencedBySyncEpoch() {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let localNetwork = ManualReachability()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/maya-support.sqlite3", endpoint: self.support) },
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: localNetwork
        )
        host.start()
        host.settle()
        localClock.fire()
        host.settle()
        XCTAssertFalse(localClock.waiting)

        var sharedCalls = 0
        host.shared = { _ in sharedCalls += 1 }

        let plannedBefore = localClock.planned
        host.thread.run { host.lent(to: nil) }
        host.thread.wait()
        host.advanceSyncEpoch()
        host.settle()

        XCTAssertEqual(0, sharedCalls, "stale lent(to:) must not fire shared?()")
        XCTAssertFalse(localClock.waiting, "stale lent(to:) must not call schedule.request()")
        XCTAssertEqual(plannedBefore, localClock.planned)

        host.thread.run { host.lent(to: nil) }
        host.thread.wait()
        host.askerChanged()
        host.settle()
        XCTAssertEqual(0, sharedCalls, "lent(to:) superseded by askerChanged() must not fire shared?()")

        localClock.fire()
        host.settle()
        XCTAssertFalse(localClock.waiting)

        host.thread.run { host.lent(to: nil) }
        host.thread.wait()
        host.settle()
        XCTAssertEqual(1, sharedCalls, "current-epoch lent(to:) must fire shared?()")
        XCTAssertTrue(localClock.waiting, "current-epoch lent(to:) must call schedule.request()")
    }

    @MainActor
    func testPageAndTakeMainDispatchesAreFencedBySyncEpoch() async throws {
        // 1. page(_:of:) fences both pageTrouble and schedule.request() against stale syncEpoch.
        do {
            final class HookBox: @unchecked Sendable {
                private let lock = NSLock()
                private var action: (@Sendable () -> Void)?
                func set(_ action: (@Sendable () -> Void)?) { lock.withLock { self.action = action } }
                func run() { lock.withLock { action }?() }
            }

            let requestHook = HookBox()
            let requestFails = Flag()
            requestFails.on = true
            let localClock = ManualClock()
            let localNetwork = ManualReachability()
            let devEngine = DevelopmentEngine(
                server: "http://localhost:3000/instant_record",
                library: FakeEngine(),
                looks: true,
                find: { _ in .init(url: "http://127.0.0.1:1", key: "k") },
                post: { _, path, data in
                    let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                    let entry = body["entry"] as? String ?? path
                    func reply(_ payload: [String: Any]) -> DevelopmentEngine.Sent {
                        .answered(200, (try? JSONSerialization.data(withJSONObject: payload)) ?? Data())
                    }
                    if entry == "boot" || entry == "open" || entry == "/drawn" {
                        return reply(["ok": true, "out": "", "notice": "", "error": ""])
                    }
                    if entry == "cursor" {
                        return reply(["ok": true, "out": "cursor=7 pending=0 bootstrap=ready identity= notices=0", "notice": "", "error": ""])
                    }
                    if entry == "sync_plan" {
                        return reply(["ok": true, "out": "{\"push\":\"\",\"bootstrap\":false}", "notice": "", "error": ""])
                    }
                    if entry == "sync" {
                        return reply(["ok": true, "out": "changed", "notice": "", "error": ""])
                    }
                    if entry == "render" {
                        let screen = "{\"kind\":\"screen\",\"id\":\"\",\"text\":\"mailbox\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[]}"
                        return reply(["ok": true, "out": screen, "notice": "", "error": ""])
                    }
                    if entry == "request" {
                        requestHook.run()
                        if requestFails.on {
                            return reply(["ok": false, "error": "Stale page crash"])
                        }
                        return reply(["ok": true, "out": "200\n\n<p>ok</p>", "notice": "", "error": ""])
                    }
                    return reply(["ok": true, "out": "", "notice": "", "error": ""])
                },
                listens: false
            )
            let host = AppHost(
                engine: devEngine,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/maya-support.sqlite3", endpoint: self.support) },
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: localNetwork
            )
            host.start()
            await drain(host)
            localClock.fire()
            await drain(host)
            XCTAssertFalse(localClock.waiting)
            XCTAssertNil(host.pageTrouble)

            requestHook.set { host.advanceSyncEpoch() }
            let staleReply = await host.page("POST /orders HTTP/1.1\r\n\r\ntitle=stale")
            XCTAssertNil(staleReply)
            XCTAssertNil(host.pageTrouble, "stale page(_:of:) must not update pageTrouble")
            XCTAssertFalse(localClock.waiting, "stale page(_:of:) must not call schedule.request()")

            requestHook.set(nil)
            let freshFailedReply = await host.page("POST /orders HTTP/1.1\r\n\r\ntitle=fresh-fail")
            XCTAssertNil(freshFailedReply)
            XCTAssertEqual("Stale page crash", host.pageTrouble, "current-epoch page(_:of:) must update pageTrouble")
            XCTAssertFalse(localClock.waiting, "failed write page(_:of:) must not call schedule.request()")

            requestFails.on = false
            requestHook.set { host.advanceSyncEpoch() }
            let staleSuccessReply = await host.page("POST /orders HTTP/1.1\r\n\r\ntitle=stale-ok")
            XCTAssertEqual(200, staleSuccessReply?.status)
            XCTAssertEqual("Stale page crash", host.pageTrouble, "stale successful page(_:of:) must not clear pageTrouble")
            XCTAssertFalse(localClock.waiting, "stale successful write page(_:of:) must not call schedule.request()")

            requestHook.set(nil)
            let freshSuccessReply = await host.page("POST /orders HTTP/1.1\r\n\r\ntitle=fresh-ok")
            XCTAssertEqual(200, freshSuccessReply?.status)
            XCTAssertNil(host.pageTrouble, "current-epoch successful page(_:of:) must clear pageTrouble")
            XCTAssertTrue(localClock.waiting, "current-epoch successful write page(_:of:) must call schedule.request()")
        }

        // 2. take(_:of:) fences schedule.request() against stale syncEpoch.
        do {
            final class HookNoticesEngine: Engine, @unchecked Sendable {
                private let base = FakeEngine()
                private let lock = NSLock()
                private var hook: (@Sendable () -> Void)?

                func setHook(_ hook: (@Sendable () -> Void)?) { lock.withLock { self.hook = hook } }
                func boot(database: String) -> Bool { base.boot(database: database) }
                func open(database: String) -> Bool { base.open(database: database) }
                func notice() -> String { base.notice() }
                func error() -> String { base.error() }
                func onExchange(_ answer: @escaping (String) -> String) { base.onExchange(answer) }
                func call(_ entry: String, _ input: String) -> String? {
                    if entry == "notices" {
                        lock.withLock { hook }?()
                    }
                    return base.call(entry, input)
                }
            }

            let hookEngine = HookNoticesEngine()
            let localClock = ManualClock()
            let localNetwork = ManualReachability()
            let host = AppHost(
                engine: hookEngine,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/maya-support.sqlite3", endpoint: self.support) },
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: localNetwork
            )
            host.start()
            await drain(host)
            localClock.fire()
            await drain(host)
            XCTAssertFalse(localClock.waiting)

            let form = try XCTUnwrap(WriteForm(
                path: "/ir/sync_notices/writes/retry",
                mount: "/ir",
                body: "record_type=Order&record_id=o-1"
            ))

            hookEngine.setHook { host.advanceSyncEpoch() }
            let staleProblem = await host.take(form)
            XCTAssertNil(staleProblem)
            XCTAssertFalse(localClock.waiting, "stale take(_:of:) must not call schedule.request()")

            hookEngine.setHook(nil)
            let freshProblem = await host.take(form)
            XCTAssertNil(freshProblem)
            XCTAssertTrue(localClock.waiting, "current-epoch sending take(_:of:) must call schedule.request()")
        }
    }

    @MainActor
    func testRefreshReturnsImmediatelyWhenTaskIsAlreadyCancelled() async {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/refresh-precancel.sqlite3", endpoint: self.support) },
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: ManualReachability()
        )
        host.start()
        await drain(host)
        localClock.fire()
        await drain(host)
        let plannedBefore = localClock.planned
        XCTAssertFalse(localClock.waiting)

        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await host.refresh()
        }
        await task.value

        XCTAssertEqual(plannedBefore, localClock.planned, "pre-cancelled refresh() must not schedule a pass")
        XCTAssertFalse(localClock.waiting)
        XCTAssertTrue(host.refreshing.isEmpty)
        XCTAssertTrue(host.passing.isEmpty)
    }

    @MainActor
    func testRefreshCancellationWhileQueuedPrunesWaiterWithoutBreakingPeers() async {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/refresh-cancel-queued.sqlite3", endpoint: self.support) },
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: ManualReachability()
        )
        host.start()
        await drain(host)
        localClock.fire()
        await drain(host)

        let cancelledDone = Flag()
        let peerDone = Flag()
        let cancelledTask = Task { @MainActor in
            await host.refresh()
            cancelledDone.on = true
        }
        let peerTask = Task { @MainActor in
            await host.refresh()
            peerDone.on = true
        }
        for _ in 0..<400 where host.refreshing.count < 2 || !localClock.waiting {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(2, host.refreshing.count)

        cancelledTask.cancel()
        let cancelledReturned = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await cancelledTask.value; return true }
            group.addTask { try? await Task.sleep(nanoseconds: 2_000_000_000); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }

        XCTAssertTrue(cancelledReturned, "cancelled queued refresh() must return promptly")
        XCTAssertTrue(cancelledDone.on)
        XCTAssertFalse(peerDone.on, "cancelling one waiter must not release its concurrent peer")
        XCTAssertEqual(1, host.refreshing.count, "cancelled waiter must be pruned from refreshing")

        localClock.fire()
        let peerReturned = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await peerTask.value; return true }
            group.addTask { try? await Task.sleep(nanoseconds: 2_000_000_000); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }

        XCTAssertTrue(peerReturned, "non-cancelled peer must resolve once the pass ends")
        XCTAssertTrue(peerDone.on)
        XCTAssertTrue(host.refreshing.isEmpty)
        XCTAssertTrue(host.passing.isEmpty)
    }

    @MainActor
    func testRefreshCancellationDuringInFlightPassPrunesWaiterWithoutBreakingPeers() async {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let hold = Flag()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/refresh-cancel-passing.sqlite3", endpoint: self.support) },
            exchange: { _ in
                if hold.on {
                    entered.signal()
                    release.wait()
                }
                return "200\n"
            },
            clock: localClock,
            reachability: ManualReachability()
        )
        host.start()
        await drain(host)
        localClock.fire()
        await drain(host)

        hold.on = true
        let cancelledDone = Flag()
        let peerDone = Flag()
        let cancelledTask = Task { @MainActor in
            await host.refresh()
            cancelledDone.on = true
        }
        let peerTask = Task { @MainActor in
            await host.refresh()
            peerDone.on = true
        }
        for _ in 0..<400 where host.refreshing.count < 2 || !localClock.waiting {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        localClock.fire()
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(2, host.passing.count)

        cancelledTask.cancel()
        let cancelledReturned = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await cancelledTask.value; return true }
            group.addTask { try? await Task.sleep(nanoseconds: 2_000_000_000); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }

        XCTAssertTrue(cancelledReturned, "cancelled in-flight refresh() must return promptly")
        XCTAssertTrue(cancelledDone.on)
        XCTAssertFalse(peerDone.on, "cancelling one in-flight waiter must not release its concurrent peer")
        XCTAssertEqual(1, host.passing.count, "cancelled waiter must be pruned from passing")

        hold.on = false
        release.signal()
        let peerReturned = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await peerTask.value; return true }
            group.addTask { try? await Task.sleep(nanoseconds: 2_000_000_000); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }

        XCTAssertTrue(peerReturned, "non-cancelled in-flight peer must resolve when the pass ends")
        XCTAssertTrue(peerDone.on)
        XCTAssertTrue(host.refreshing.isEmpty)
        XCTAssertTrue(host.passing.isEmpty)
    }

    @MainActor
    func testFrontFalseReleasesQueuedRefreshWaitersWhileKeepingInFlightPassWaiters() async {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let hold = Flag()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/refresh-front-false.sqlite3", endpoint: self.support) },
            exchange: { _ in
                if hold.on {
                    entered.signal()
                    release.wait()
                }
                return "200\n"
            },
            clock: localClock,
            reachability: ManualReachability()
        )
        host.start()
        await drain(host)
        localClock.fire()
        await drain(host)

        // Case 1: No pass is running; front(false) cancels the scheduled timer and releases queued refresh().
        host.front(true)
        localClock.fire()
        await drain(host)

        let queuedTask = Task { @MainActor in await host.refresh() }
        for _ in 0..<400 where host.refreshing.isEmpty || !localClock.waiting {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(1, host.refreshing.count)
        XCTAssertTrue(localClock.waiting)

        host.front(false)
        let queuedReturned = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await queuedTask.value; return true }
            group.addTask { try? await Task.sleep(nanoseconds: 2_000_000_000); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        XCTAssertTrue(queuedReturned, "front(false) must release queued refresh() waiters when cancelling the pending timer")
        XCTAssertFalse(localClock.waiting)
        XCTAssertTrue(host.refreshing.isEmpty)

        // Case 2: A pass is in flight; front(false) releases queued follow-up waiters while in-flight waiters finish with the pass.
        host.front(true)
        localClock.fire()
        await drain(host)

        hold.on = true
        let inFlightDone = Flag()
        let inFlightTask = Task { @MainActor in
            await host.refresh()
            inFlightDone.on = true
        }
        for _ in 0..<400 where host.refreshing.isEmpty || !localClock.waiting {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        localClock.fire()
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(1, host.passing.count)

        let followUpTask = Task { @MainActor in await host.refresh() }
        for _ in 0..<400 where host.refreshing.isEmpty {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(1, host.refreshing.count)

        host.front(false)
        let followUpReturned = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await followUpTask.value; return true }
            group.addTask { try? await Task.sleep(nanoseconds: 2_000_000_000); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        XCTAssertTrue(followUpReturned, "front(false) must release queued follow-up refresh() waiters")
        XCTAssertFalse(inFlightDone.on, "in-flight pass waiter must continue waiting for its running pass to finish")
        XCTAssertEqual(1, host.passing.count)

        hold.on = false
        release.signal()
        let inFlightReturned = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await inFlightTask.value; return true }
            group.addTask { try? await Task.sleep(nanoseconds: 2_000_000_000); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        XCTAssertTrue(inFlightReturned)
        XCTAssertTrue(inFlightDone.on)
        XCTAssertTrue(host.passing.isEmpty)
        XCTAssertEqual(0, localClock.planned.last, "refresh() queued during a running pass must schedule the follow-up at 0s")
    }

    @MainActor
    func testAppHostDeinitDrainsPendingRefreshAndPassingWaiters() async {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        weak var weakHost: AppHost?

        let queuedWaiter = AppHost.RefreshWaiter()
        let passingWaiter = AppHost.RefreshWaiter()
        let queuedAttached = Flag()
        let passingAttached = Flag()

        let queuedTask = Task { @MainActor in
            await withCheckedContinuation { done in
                queuedWaiter.attach(done)
                queuedAttached.on = true
            }
        }
        let passingTask = Task { @MainActor in
            await withCheckedContinuation { done in
                passingWaiter.attach(done)
                passingAttached.on = true
            }
        }
        for _ in 0..<400 where !queuedAttached.on || !passingAttached.on {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(queuedAttached.on)
        XCTAssertTrue(passingAttached.on)

        autoreleasepool {
            var host: AppHost? = AppHost(
                engine: localEngine,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/refresh-deinit.sqlite3", endpoint: self.support) },
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: ManualReachability()
            )
            weakHost = host
            host?.refreshing.append(queuedWaiter)
            host?.passing.append(passingWaiter)
            host = nil
        }

        XCTAssertNil(weakHost, "AppHost must deallocate cleanly")
        let drained = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await queuedTask.value
                await passingTask.value
                return true
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        XCTAssertTrue(drained, "AppHost.deinit must resume all pending refreshing and passing waiters")
    }

    func testRefreshWaiterResumeBeforeAttachAndRepeatedConcurrentResume() async {
        // 1. resume() before attach(_:) resolves immediately on attach and ignores extra resumes.
        let preResolved = AppHost.RefreshWaiter()
        preResolved.resume()
        preResolved.resume()
        let resumedImmediately = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await withCheckedContinuation { done in
                    preResolved.attach(done)
                }
                return true
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        XCTAssertTrue(resumedImmediately, "attach(_:) after resume() must resume immediately")
        preResolved.resume()

        // 2. Repeated and concurrent resume() calls after attach(_:) resolve exactly once.
        let attachedWaiter = AppHost.RefreshWaiter()
        let attached = Flag()
        let attachedCompleted = OSAllocatedUnfairLock(initialState: 0)
        let attachedTask = Task {
            await withCheckedContinuation { done in
                attachedWaiter.attach(done)
                attached.on = true
            }
            attachedCompleted.withLock { $0 += 1 }
        }
        for _ in 0..<400 where !attached.on {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(attached.on)
        await Task.detached {
            DispatchQueue.concurrentPerform(iterations: 8) { _ in
                attachedWaiter.resume()
            }
        }.value
        attachedWaiter.resume()
        let attachedReturned = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await attachedTask.value; return true }
            group.addTask { try? await Task.sleep(nanoseconds: 2_000_000_000); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        XCTAssertTrue(attachedReturned, "attached waiter must resume when resumed concurrently")
        XCTAssertEqual(1, attachedCompleted.withLock { $0 })

        // 3. Concurrent attach(_:) and multi-thread resume() races resolve exactly once.
        for _ in 0..<50 {
            let waiter = AppHost.RefreshWaiter()
            let completed = OSAllocatedUnfairLock(initialState: 0)
            let finished = await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    await withCheckedContinuation { done in
                        waiter.attach(done)
                    }
                    completed.withLock { $0 += 1 }
                    return true
                }
                group.addTask {
                    DispatchQueue.concurrentPerform(iterations: 8) { _ in
                        waiter.resume()
                    }
                    return false
                }
                var waiterFinished = false
                for await isWaiter in group where isWaiter {
                    waiterFinished = true
                }
                return waiterFinished
            }
            XCTAssertTrue(finished, "racing attach(_:) and concurrent resume() must resolve cleanly")
            XCTAssertEqual(1, completed.withLock { $0 })
            waiter.resume()
        }
    }

    @MainActor
    func testRefreshFollowUpWaiterStaysPendingWithSynchronousZeroClock() async {
        final class ImmediateZeroClock: Timekeeper {
            private(set) var planned: [TimeInterval] = []
            private var block: (() -> Void)?

            func after(_ seconds: TimeInterval, _ block: @escaping () -> Void) -> () -> Void {
                planned.append(seconds)
                if seconds == 0 {
                    block()
                    return {}
                }
                self.block = block
                return { self.block = nil }
            }

            func fire() {
                let due = block
                block = nil
                due?()
            }
        }

        let localEngine = FakeEngine()
        let localClock = ImmediateZeroClock()
        let gatePasses = Flag()
        let passNumber = OSAllocatedUnfairLock(initialState: 0)
        let pass1Entered = DispatchSemaphore(value: 0)
        let pass1Release = DispatchSemaphore(value: 0)
        let pass2Entered = DispatchSemaphore(value: 0)
        let pass2Release = DispatchSemaphore(value: 0)
        let pass1Released = OSAllocatedUnfairLock(initialState: false)
        let pass2Released = OSAllocatedUnfairLock(initialState: false)
        let releasePass1: () -> Void = {
            if pass1Released.withLock({ let was = $0; $0 = true; return !was }) {
                pass1Release.signal()
            }
        }
        let releasePass2: () -> Void = {
            if pass2Released.withLock({ let was = $0; $0 = true; return !was }) {
                pass2Release.signal()
            }
        }
        defer {
            releasePass1()
            releasePass2()
        }

        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/refresh-sync-zero-clock.sqlite3", endpoint: self.support) },
            exchange: { _ in
                if gatePasses.on {
                    let current = passNumber.withLock { count -> Int in
                        count += 1
                        return count
                    }
                    if current == 1 {
                        pass1Entered.signal()
                        pass1Release.wait()
                    } else if current == 2 {
                        pass2Entered.signal()
                        pass2Release.wait()
                    }
                }
                return "200\n"
            },
            clock: localClock,
            reachability: ManualReachability()
        )
        host.start()
        await drain(host)
        localClock.fire()
        await drain(host)

        gatePasses.on = true

        let firstDone = Flag()
        let firstTask = Task { @MainActor in
            await host.refresh()
            firstDone.on = true
        }
        for _ in 0..<400 where host.passing.isEmpty {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(1, host.passing.count)
        XCTAssertEqual(pass1Entered.wait(timeout: .now() + 2), .success)

        let secondDone = Flag()
        let secondTask = Task { @MainActor in
            await host.refresh()
            secondDone.on = true
        }
        for _ in 0..<400 where host.refreshing.isEmpty {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(1, host.refreshing.count)

        releasePass1()
        let firstReturned = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await firstTask.value; return true }
            group.addTask { try? await Task.sleep(nanoseconds: 2_000_000_000); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        XCTAssertTrue(firstReturned, "first refresh() must resolve when the first pass ends")
        XCTAssertTrue(firstDone.on)

        XCTAssertEqual(pass2Entered.wait(timeout: .now() + 2), .success, "0s follow-up pass must start immediately when first pass finishes")
        for _ in 0..<2 {
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        }
        XCTAssertFalse(secondDone.on, "follow-up refresh() waiter must stay pending until the second pass completes")
        XCTAssertEqual(1, host.passing.count, "follow-up waiter must remain in passing while the second pass is in flight")
        XCTAssertTrue(host.refreshing.isEmpty)

        releasePass2()
        let secondReturned = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await secondTask.value; return true }
            group.addTask { try? await Task.sleep(nanoseconds: 2_000_000_000); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        await drain(host)
        XCTAssertTrue(secondReturned, "follow-up refresh() must resolve once the second pass completes")
        XCTAssertTrue(secondDone.on)
        XCTAssertEqual(2, passNumber.withLock { $0 })
        XCTAssertEqual([0, 0], Array(localClock.planned.suffix(2)))
        XCTAssertTrue(host.passing.isEmpty)
        XCTAssertTrue(host.refreshing.isEmpty)
    }

    func testUnstartedHostDeallocationNeverSpawnsEngineThread() {
        var host: AppHost? = AppHost(
            engine: FakeEngine(),
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/unstarted.sqlite3", endpoint: self.support) },
            follows: false,
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        let engineThread = host!.thread
        weak var weakHost: AppHost?
        weakHost = host

        XCTAssertFalse(engineThread.hasStarted)
        XCTAssertFalse(engineThread.isExecuting)

        host = nil

        XCTAssertNil(weakHost)
        XCTAssertFalse(engineThread.hasStarted, "deallocating an unstarted AppHost must never spawn a 16 MB OS thread")
        XCTAssertFalse(engineThread.isExecuting)
        XCTAssertTrue(engineThread.hasFinished)
        engineThread.wait()
    }

    func testStartedHostDeallocationClosesLenderPagesOnEngineThreadAndStopsThread() throws {
        final class TrackingPages: EnginePages, @unchecked Sendable {
            private let lock = NSLock()
            private var openedOn: ObjectIdentifier?
            private var closedOn: ObjectIdentifier?
            private var closeCountValue = 0
            private var rolledBackValue = 0
            var openLease = false

            var openedThread: ObjectIdentifier? { lock.withLock { openedOn } }
            var closedThread: ObjectIdentifier? { lock.withLock { closedOn } }
            var closeCount: Int { lock.withLock { closeCountValue } }
            var rolledBack: Int { lock.withLock { rolledBackValue } }

            func recordOpen() { lock.withLock { openedOn = ObjectIdentifier(Thread.current) } }
            func begin() -> (size: Int, count: Int, version: Int)? {
                openLease = true
                return (16, 2, 1)
            }
            func read(first: Int, count: Int) -> Data? { nil }
            func commit(_ numbers: [UInt32], _ data: Data, count: Int) -> Bool { false }
            func rollback() {
                if openLease {
                    lock.withLock { rolledBackValue += 1 }
                }
                openLease = false
            }
            func copy(to path: String) -> Bool {
                (try? Data("copy".utf8).write(to: URL(fileURLWithPath: path))) != nil
            }
            func close() {
                lock.withLock {
                    closedOn = ObjectIdentifier(Thread.current)
                    closeCountValue += 1
                }
            }
        }

        final class PagesEngine: Engine, @unchecked Sendable {
            let pages: TrackingPages
            init(pages: TrackingPages) { self.pages = pages }
            func boot(database: String) -> Bool { true }
            func open(database: String) -> Bool { true }
            func call(_ entry: String, _ input: String) -> String? {
                switch entry {
                case "render": return "{\"kind\":\"screen\",\"id\":\"\",\"text\":\"mailbox\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[]}"
                case "cursor": return "cursor=1 pending=0 bootstrap=ready"
                default: return ""
                }
            }
            func notice() -> String { "" }
            func error() -> String { "" }
            func onExchange(_ answer: @escaping (String) -> String) {}
            func pages(of database: String) -> EnginePages? {
                pages.recordOpen()
                return pages
            }
        }

        let dbURL = FileManager.default.temporaryDirectory.appending(path: "apphost-deinit-\(UUID().uuidString).sqlite3")
        try Data("sqlite".utf8).write(to: dbURL)
        defer { try? FileManager.default.removeItem(at: dbURL) }

        let pages = TrackingPages()
        let pagesEngine = PagesEngine(pages: pages)
        let callerThread = ObjectIdentifier(Thread.current)
        let engineThread: EngineThread
        weak var weakHost: AppHost?

        do {
            let host = AppHost(
                engine: pagesEngine,
                root: mailbox,
                store: { _ in AppHost.Store(database: dbURL.path, endpoint: self.support) },
                follows: false,
                syncs: false,
                exchange: { _ in "200\n" },
                clock: ManualClock(),
                reachability: ManualReachability()
            )
            weakHost = host
            engineThread = host.thread
            host.start()
            host.settle()

            let opened = expectation(description: "lender opened database")
            host.lender.open { answer in
                XCTAssertEqual(answer.status, 200)
                opened.fulfill()
            }
            wait(for: [opened], timeout: 2)
            host.settle()

            XCTAssertNotNil(pages.openedThread)
            XCTAssertNil(pages.closedThread)
        }

        XCTAssertNil(weakHost)
        engineThread.wait()
        XCTAssertTrue(engineThread.hasFinished)
        if !engineThread.isFinished {
            let exited = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in engineThread.isFinished }, object: nil)
            wait(for: [exited], timeout: 2)
        }
        XCTAssertTrue(engineThread.isFinished, "OS thread must terminate after AppHost deallocates")
        XCTAssertEqual(pages.closeCount, 1)
        XCTAssertEqual(pages.closedThread, pages.openedThread, "AppHost.deinit must close lender EnginePages on the engine thread")
        XCTAssertNotEqual(pages.closedThread, callerThread)
    }

    func testHostDeallocationRevokesActiveLeaseAndTerminatesThreadPromptly() throws {
        final class LeasePages: EnginePages, @unchecked Sendable {
            private let lock = NSLock()
            private var openLease = false
            private var rolledBackCount = 0
            private var closedCount = 0
            var rolledBack: Int { lock.withLock { rolledBackCount } }
            var closed: Int { lock.withLock { closedCount } }
            func begin() -> (size: Int, count: Int, version: Int)? {
                lock.withLock { openLease = true }
                return (16, 2, 1)
            }
            func read(first: Int, count: Int) -> Data? { nil }
            func commit(_ numbers: [UInt32], _ data: Data, count: Int) -> Bool { false }
            func rollback() {
                lock.withLock {
                    if openLease { rolledBackCount += 1 }
                    openLease = false
                }
            }
            func copy(to path: String) -> Bool { false }
            func close() { lock.withLock { closedCount += 1 } }
        }

        let dbURL = FileManager.default.temporaryDirectory.appending(path: "apphost-lease-deinit-\(UUID().uuidString).sqlite3")
        try Data("sqlite".utf8).write(to: dbURL)
        defer { try? FileManager.default.removeItem(at: dbURL) }

        let pages = LeasePages()
        let leaseEngine = FakeEngine()
        leaseEngine.lends = pages
        let engineThread: EngineThread
        let externalLender: DatabaseLender
        weak var weakHost: AppHost?

        do {
            let host = AppHost(
                engine: leaseEngine,
                root: mailbox,
                store: { _ in AppHost.Store(database: dbURL.path, endpoint: self.support) },
                follows: false,
                syncs: false,
                exchange: { _ in "200\n" },
                clock: ManualClock(),
                reachability: ManualReachability()
            )
            weakHost = host
            engineThread = host.thread
            externalLender = host.lender
            host.start()
            host.settle()

            let opened = expectation(description: "opened")
            let dbID = OSAllocatedUnfairLock<String>(initialState: "")
            externalLender.open { answer in
                let fields = (try? JSONSerialization.jsonObject(with: answer.body)) as? [String: Any]
                let id = fields?["database"] as? String ?? ""
                dbID.withLock { $0 = id }
                opened.fulfill()
            }
            wait(for: [opened], timeout: 2)

            let leased = expectation(description: "leased")
            externalLender.lease(dbID.withLock { $0 }) { answer in
                XCTAssertEqual(answer.status, 200)
                leased.fulfill()
            }
            wait(for: [leased], timeout: 2)
        }

        let began = Date()
        XCTAssertNil(weakHost)
        engineThread.wait()
        XCTAssertLessThan(Date().timeIntervalSince(began), 1.0, "AppHost.deinit must revoke active lease promptly instead of waiting for 3s idle timeout")
        XCTAssertTrue(engineThread.hasFinished)
        XCTAssertEqual(pages.rolledBack, 1)
        XCTAssertEqual(pages.closed, 1)

        // Post-deinit external lender calls return immediately instead of hanging.
        let postOpen = expectation(description: "post-deinit open")
        externalLender.open { answer in
            XCTAssertEqual(answer, .busy)
            postOpen.fulfill()
        }
        wait(for: [postOpen], timeout: 2)
    }

    func testTrialDoneCleansUpTempFolderAfterAppHostDeallocates() async throws {
        final class TrialPages: EnginePages, @unchecked Sendable {
            private let lock = NSLock()
            private var copiedPathsValue: [String] = []
            private var closedCountValue = 0

            var copiedPaths: [String] { lock.withLock { copiedPathsValue } }
            var closedCount: Int { lock.withLock { closedCountValue } }

            func begin() -> (size: Int, count: Int, version: Int)? { nil }
            func read(first: Int, count: Int) -> Data? { nil }
            func commit(_ numbers: [UInt32], _ data: Data, count: Int) -> Bool { false }
            func rollback() {}
            func copy(to path: String) -> Bool {
                lock.withLock { copiedPathsValue.append(path) }
                return (try? Data("trial-copy".utf8).write(to: URL(fileURLWithPath: path))) != nil
            }
            func close() {
                lock.withLock { closedCountValue += 1 }
            }
        }

        let dbURL = FileManager.default.temporaryDirectory.appending(path: "apphost-trial-\(UUID().uuidString).sqlite3")
        try Data("sqlite".utf8).write(to: dbURL)
        defer { try? FileManager.default.removeItem(at: dbURL) }

        let mainPages = TrialPages()
        let trialPages = TrialPages()
        let trialEngine = FakeEngine()
        trialEngine.lends = mainPages

        let trialLender: DatabaseLender
        let done: () -> Void
        let engineThread: EngineThread
        let trialFolder: URL
        weak var weakHost: AppHost?

        do {
            let host = AppHost(
                engine: trialEngine,
                root: mailbox,
                store: { _ in AppHost.Store(database: dbURL.path, endpoint: self.support) },
                follows: false,
                syncs: false,
                exchange: { _ in "200\n" },
                clock: ManualClock(),
                reachability: ManualReachability()
            )
            weakHost = host
            engineThread = host.thread
            host.start()
            host.settle()

            let rawResult = await host.trial()
            let result = try XCTUnwrap(rawResult)
            trialLender = result.lender
            done = result.done

            let copiedPath = try XCTUnwrap(mainPages.copiedPaths.first)
            trialFolder = URL(fileURLWithPath: copiedPath).deletingLastPathComponent()
            XCTAssertTrue(FileManager.default.fileExists(atPath: trialFolder.path))

            // Open pages on the trial lender before AppHost deallocates.
            trialEngine.lends = trialPages
            let trialOpened = expectation(description: "trial lender opened")
            trialLender.open { answer in
                XCTAssertEqual(answer.status, 200)
                trialOpened.fulfill()
            }
            await fulfillment(of: [trialOpened], timeout: 2)
            host.settle()
        }

        XCTAssertNil(weakHost)
        engineThread.wait()
        XCTAssertTrue(engineThread.hasFinished)
        XCTAssertTrue(FileManager.default.fileExists(atPath: trialFolder.path), "trial folder should remain until done() is called")

        // Calling done() after AppHost deallocated and EngineThread stopped must
        // still close trial pages and remove the temporary folder without hanging.
        done()
        XCTAssertFalse(FileManager.default.fileExists(atPath: trialFolder.path), "done() must remove trial temp folder even after EngineThread has stopped")
        XCTAssertEqual(trialPages.closedCount, 1)

        // Calling done() again is a clean no-op, and post-stop trialLender calls do not hang.
        done()
        let postDoneOpen = expectation(description: "post-stop trial open returns busy")
        trialLender.open { answer in
            XCTAssertEqual(answer, .busy)
            postDoneOpen.fulfill()
        }
        await fulfillment(of: [postDoneOpen], timeout: 2)
    }

    private final class NativeCapabilityGate: @unchecked Sendable {
        private let enteredWaiter = AppHost.OneShotWaiter<Void>()
        private let cancelledWaiter = AppHost.OneShotWaiter<Void>()
        private let releaseWaiter = AppHost.OneShotWaiter<[String: String]>()
        private let state = OSAllocatedUnfairLock(initialState: (entered: 0, onCancelFired: false, sawTaskCancelled: false))

        var enteredCount: Int { state.withLock { $0.entered } }
        var onCancelFired: Bool { state.withLock { $0.onCancelFired } }
        var sawTaskCancelled: Bool { state.withLock { $0.sawTaskCancelled } }

        func awaitResult(throwOnCancel: Bool = true) async throws -> [String: Any] {
            state.withLock { $0.entered += 1 }
            enteredWaiter.resolve(())
            let result = await withTaskCancellationHandler {
                await withCheckedContinuation { done in
                    releaseWaiter.attach(done)
                }
            } onCancel: {
                self.state.withLock { $0.onCancelFired = true }
                self.cancelledWaiter.resolve(())
                if throwOnCancel {
                    self.releaseWaiter.resolve([:], cancelling: true)
                }
            }
            if Task.isCancelled {
                state.withLock { $0.sawTaskCancelled = true }
                if throwOnCancel {
                    throw CancellationError()
                }
            }
            return result.mapValues { $0 as Any }
        }

        func waitUntilEntered() async {
            await withCheckedContinuation { enteredWaiter.attach($0) }
        }

        func waitUntilCancelled() async {
            await withCheckedContinuation { cancelledWaiter.attach($0) }
        }

        func release(_ values: [String: String] = [:]) {
            releaseWaiter.resolve(values)
        }
    }

    @MainActor
    func testPerformNativeDeinitReleasesHostAndCancelsInFlightCapability() async {
        let localEngine = FakeEngine()
        let gate = NativeCapabilityGate()
        let capabilities = Capabilities(standard: false)
        capabilities.add("prompt.hang") { _ in
            try await gate.awaitResult(throwOnCancel: true)
        }

        weak var weakHost: AppHost?
        let engineThread: EngineThread
        let nativeTask: Task<Void, Never>

        do {
            let host = AppHost(
                engine: localEngine,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/native-deinit.sqlite3", endpoint: self.support) },
                follows: false,
                syncs: false,
                exchange: { _ in "200\n" },
                clock: ManualClock(),
                reachability: ManualReachability()
            )
            weakHost = host
            engineThread = host.thread
            host.capabilities = capabilities
            host.start()
            host.settle()
            localEngine.calls = []

            nativeTask = host.performNativeTask("native:prompt.hang", on: mailbox)
            await gate.waitUntilEntered()
            XCTAssertEqual(host.activeNativeTaskCount, 1)
        }

        XCTAssertNil(weakHost, "AppHost must deallocate promptly while performNativeTask is suspended in capabilities.call")
        await gate.waitUntilCancelled()
        await nativeTask.value
        engineThread.wait()

        XCTAssertTrue(gate.onCancelFired, "AppHost.deinit must cancel in-flight performNativeTask capability")
        XCTAssertTrue(gate.sawTaskCancelled, "in-flight capability must observe Task.isCancelled on AppHost.deinit")
        XCTAssertTrue(engineThread.hasFinished)
        XCTAssertFalse(localEngine.calls.contains(where: { $0.contains("native:prompt.hang") }))
    }

    @MainActor
    func testPerformNativeStoreSwitchCancelsInFlightCapabilityAndDropsResultOnABA() async {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { route in
                let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                return AppHost.Store(database: "/tmp/native-switch-\(place).sqlite3", endpoint: "http://example.test/" + place)
            },
            follows: false,
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: ManualReachability()
        )

        // Case 1: Capability suspended on Store A is cancelled immediately on switch to Store B,
        // and even if it ignores cancellation and returns after A -> B -> A, its result is dropped.
        let ignoringGate = NativeCapabilityGate()
        let capabilities = Capabilities(standard: false)
        capabilities.add("prompt.pick") { _ in
            try await ignoringGate.awaitResult(throwOnCancel: false)
        }
        host.capabilities = capabilities
        host.start()
        host.settle()
        localClock.fire()
        host.settle()
        localEngine.calls = []

        let nativeTask = host.performNativeTask("native:prompt.pick", on: mailbox)
        await ignoringGate.waitUntilEntered()
        XCTAssertEqual(host.activeNativeTaskCount, 1)

        host.replace(with: billing)
        await ignoringGate.waitUntilCancelled()
        XCTAssertTrue(ignoringGate.onCancelFired, "replace(with:) to a different database must cancel in-flight performNativeTask promptly")
        host.settle()
        XCTAssertEqual(host.activeNativeTaskCount, 0)

        // Return to Store A before releasing the cancelled capability to prove A -> B -> A drops stale output.
        host.replace(with: mailbox)
        host.settle()
        localEngine.calls = []

        ignoringGate.release(["picked": "stale-after-aba"])
        await nativeTask.value
        host.settle()

        XCTAssertTrue(ignoringGate.sawTaskCancelled)
        XCTAssertFalse(
            localEngine.calls.contains(where: { $0.contains("native:prompt.pick") }),
            "cancelled performNativeTask must not deliver stale values after A->B->A; calls: \(localEngine.calls)"
        )
        XCTAssertEqual(host.activeNativeTaskCount, 0)

        // Case 2: performNativeTask queued right before replace(with:) is cancelled on EngineThread before @MainActor yields to invoke capabilities.
        let preSwitchGate = NativeCapabilityGate()
        capabilities.add("prompt.queued") { _ in
            try await preSwitchGate.awaitResult(throwOnCancel: true)
        }
        localEngine.calls = []
        let queuedTask = host.performNativeTask("native:prompt.queued", on: mailbox)
        host.replace(with: billing)
        host.thread.wait()
        await queuedTask.value
        host.settle()

        XCTAssertEqual(preSwitchGate.enteredCount, 0, "performNativeTask superseded by immediate replace(with:) must not invoke capability")
        XCTAssertFalse(localEngine.calls.contains(where: { $0.contains("native:prompt.queued") }))
        XCTAssertEqual(host.activeNativeTaskCount, 0)
    }

    @MainActor
    func testPerformNativeSameStoreAskerChangedDoesNotCancelAndDeliversResult() async {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/native-asker-same-store.sqlite3", endpoint: self.support) },
            follows: false,
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: ManualReachability()
        )
        let gate = NativeCapabilityGate()
        let capabilities = Capabilities(standard: false)
        capabilities.add("session.sign_in") { _ in
            try await gate.awaitResult(throwOnCancel: true)
        }
        host.capabilities = capabilities
        host.start()
        host.settle()
        localClock.fire()
        host.settle()
        localEngine.calls = []

        let nativeTask = host.performNativeTask("native:session.sign_in", on: mailbox)
        await gate.waitUntilEntered()
        XCTAssertEqual(host.activeNativeTaskCount, 1)

        host.askerChanged()
        host.settle()

        XCTAssertFalse(gate.onCancelFired, "same-store askerChanged() must not cancel an in-flight performNativeTask")
        XCTAssertEqual(host.activeNativeTaskCount, 1)

        // Drain the sync requested by askerChanged() so we can also confirm post-act schedule.request().
        localClock.fire()
        host.settle()
        localEngine.calls = []
        XCTAssertFalse(localClock.waiting)

        gate.release(["person": "bob"])
        await nativeTask.value
        host.settle()

        XCTAssertFalse(gate.sawTaskCancelled)
        XCTAssertTrue(
            localEngine.calls.contains("action mailbox inbox=support,member=maya native:session.sign_in  values person=bob")
                || localEngine.calls.contains("action mailbox inbox=support,member=maya native:session.sign_in values person=bob"),
            "same-store askerChanged() must preserve performNativeTask act delivery; calls: \(localEngine.calls)"
        )
        XCTAssertTrue(localEngine.calls.contains(where: { $0.hasPrefix("render mailbox ") }), "performNativeTask must redraw after delivering result")
        XCTAssertTrue(localClock.waiting, "performNativeTask must request sync after delivering result")
        XCTAssertEqual(host.activeNativeTaskCount, 0)
    }

    @MainActor
    func testPerformNativeCallerCancellationPropagatesAndSkipsActAndSchedule() async {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/native-caller-cancel.sqlite3", endpoint: self.support) },
            follows: false,
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: ManualReachability()
        )
        let throwingGate = NativeCapabilityGate()
        let returningGate = NativeCapabilityGate()
        let capabilities = Capabilities(standard: false)
        capabilities.add("prompt.throw_on_cancel") { _ in
            try await throwingGate.awaitResult(throwOnCancel: true)
        }
        capabilities.add("prompt.return_on_cancel") { _ in
            try await returningGate.awaitResult(throwOnCancel: false)
        }
        host.capabilities = capabilities
        host.start()
        host.settle()
        localClock.fire()
        host.settle()
        localEngine.calls = []
        XCTAssertFalse(localClock.waiting)

        // Subcase 1: Capability throws CancellationError when caller cancels.
        let throwingTask = host.performNativeTask("native:prompt.throw_on_cancel", on: mailbox)
        await throwingGate.waitUntilEntered()
        XCTAssertEqual(host.activeNativeTaskCount, 1)

        throwingTask.cancel()
        await throwingGate.waitUntilCancelled()
        await throwingTask.value
        host.settle()

        XCTAssertTrue(throwingGate.onCancelFired)
        XCTAssertTrue(throwingGate.sawTaskCancelled)
        XCTAssertFalse(localEngine.calls.contains(where: { $0.contains("native:prompt.throw_on_cancel") }))
        XCTAssertFalse(localClock.waiting, "cancelled performNativeTask must not call schedule.request()")
        XCTAssertEqual(host.activeNativeTaskCount, 0)

        // Subcase 2: Capability ignores cancellation and returns a value after caller cancels.
        let returningTask = host.performNativeTask("native:prompt.return_on_cancel", on: mailbox)
        await returningGate.waitUntilEntered()
        XCTAssertEqual(host.activeNativeTaskCount, 1)

        returningTask.cancel()
        await returningGate.waitUntilCancelled()
        returningGate.release(["picked": "late"])
        await returningTask.value
        host.settle()

        XCTAssertTrue(returningGate.onCancelFired)
        XCTAssertTrue(returningGate.sawTaskCancelled)
        XCTAssertFalse(localEngine.calls.contains(where: { $0.contains("native:prompt.return_on_cancel") }))
        XCTAssertFalse(localClock.waiting, "cancelled performNativeTask must not call schedule.request()")
        XCTAssertEqual(host.activeNativeTaskCount, 0)
    }

    @MainActor
    func testPerformNativeRemovesCompletedTasksFromTrackingBagAndHandlesStoppedThread() async {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/native-tracking-cleanup.sqlite3", endpoint: self.support) },
            follows: false,
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: ManualReachability()
        )
        let capabilities = Capabilities(standard: false)
        capabilities.add("echo") { args in
            ["said": args["word"] ?? ""]
        }
        capabilities.add("fail") { _ in
            throw Capabilities.Failure("nope")
        }
        host.capabilities = capabilities
        host.start()
        host.settle()
        localClock.fire()
        host.settle()

        for i in 0..<5 {
            let okTask = host.performNativeTask("native:echo", args: ["word": "v\(i)"], on: mailbox)
            await okTask.value
        }
        XCTAssertEqual(host.activeNativeTaskCount, 0, "completed performNativeTask entries must be removed from tracking bag")

        let failTask = host.performNativeTask("native:fail", on: mailbox)
        await failTask.value
        XCTAssertEqual(host.activeNativeTaskCount, 0, "failed capability performNativeTask entries must be removed from tracking bag")

        // Stopping EngineThread before or during performNativeTask exits cleanly without trapping or leaking continuations.
        let gate = NativeCapabilityGate()
        capabilities.add("during_stop") { _ in
            try await gate.awaitResult(throwOnCancel: false)
        }
        let duringStopTask = host.performNativeTask("native:during_stop", on: mailbox)
        await gate.waitUntilEntered()
        XCTAssertEqual(host.activeNativeTaskCount, 1)

        host.thread.stop()
        host.thread.wait()
        gate.release(["value": "after-stop"])
        await duringStopTask.value
        XCTAssertEqual(host.activeNativeTaskCount, 0)

        let postStopTask = host.performNativeTask("native:echo", args: ["word": "post-stop"], on: mailbox)
        await postStopTask.value
        XCTAssertEqual(host.activeNativeTaskCount, 0)
    }

    func testInitSanitizesInvalidLeaveWithinAndPreservesValidValues() {
        for invalid in [TimeInterval.nan, -.infinity, .infinity, -0.01, -5] {
            let candidate = AppHost(
                engine: FakeEngine(),
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/leave-invalid.sqlite3", endpoint: self.support) },
                follows: false,
                syncs: false,
                leaveWithin: invalid,
                exchange: { _ in "200\n" },
                clock: ManualClock(),
                reachability: ManualReachability()
            )
            XCTAssertEqual(candidate.leaveWithin, 1, "expected leaveWithin \(invalid) to fall back to 1")
        }

        for valid in [0.0, 0.25, 3.5] {
            let candidate = AppHost(
                engine: FakeEngine(),
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/leave-valid.sqlite3", endpoint: self.support) },
                follows: false,
                syncs: false,
                leaveWithin: valid,
                exchange: { _ in "200\n" },
                clock: ManualClock(),
                reachability: ManualReachability()
            )
            XCTAssertEqual(candidate.leaveWithin, valid, "expected valid leaveWithin \(valid) to be preserved")
        }
    }

    @MainActor
    func testPerformClipboardWriteTracksTaskReleasesHostCancelsOnDeinitAndSurvivesAskerChanged() async {
        // 1. Writes text through capabilities, prunes completed task, and survives same-store askerChanged().
        let copiedLock = NSLock()
        var copiedTexts: [String] = []
        let gate = NativeCapabilityGate()
        let capabilities = Capabilities(standard: false)
        capabilities.add("clipboard.write") { args in
            let text = args["text"] ?? ""
            copiedLock.withLock { copiedTexts.append(text) }
            if text == "wait-asker" {
                return try await gate.awaitResult(throwOnCancel: true)
            }
            return [:]
        }

        let host = AppHost(
            engine: FakeEngine(),
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/clipboard-write.sqlite3", endpoint: self.support) },
            follows: false,
            syncs: false,
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        host.capabilities = capabilities
        host.start()
        host.settle()

        let quickTask = host.performClipboardWrite("hello")
        await quickTask.value
        XCTAssertEqual(copiedLock.withLock { copiedTexts }, ["hello"])
        XCTAssertEqual(host.activeNativeTaskCount, 0, "completed clipboard write task must be removed from nativeTasks")

        let askerTask = host.performClipboardWrite("wait-asker")
        await gate.waitUntilEntered()
        XCTAssertEqual(host.activeNativeTaskCount, 1)

        host.askerChanged()
        host.settle()
        XCTAssertFalse(gate.onCancelFired, "same-store askerChanged() must not cancel in-flight clipboard write")
        XCTAssertEqual(host.activeNativeTaskCount, 1)

        gate.release([:])
        await askerTask.value
        XCTAssertFalse(gate.sawTaskCancelled)
        XCTAssertEqual(host.activeNativeTaskCount, 0)

        // 2. Nil capabilities exits cleanly without leaving stale entries in nativeTasks.
        host.capabilities = nil
        let nilCapTask = host.performClipboardWrite("ignored")
        await nilCapTask.value
        XCTAssertEqual(host.activeNativeTaskCount, 0)

        // 3. AppHost.deinit releases promptly and cancels a suspended clipboard.write capability.
        let deinitGate = NativeCapabilityGate()
        let deinitCapabilities = Capabilities(standard: false)
        deinitCapabilities.add("clipboard.write") { _ in
            try await deinitGate.awaitResult(throwOnCancel: true)
        }

        weak var weakHost: AppHost?
        let deinitTask: Task<Void, Never>
        do {
            let transient = AppHost(
                engine: FakeEngine(),
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/clipboard-deinit.sqlite3", endpoint: self.support) },
                follows: false,
                syncs: false,
                exchange: { _ in "200\n" },
                clock: ManualClock(),
                reachability: ManualReachability()
            )
            weakHost = transient
            transient.capabilities = deinitCapabilities
            deinitTask = transient.performClipboardWrite("secret")
            await deinitGate.waitUntilEntered()
            XCTAssertEqual(transient.activeNativeTaskCount, 1)
        }

        XCTAssertNil(weakHost, "suspended clipboard.write task must not retain AppHost")
        await deinitGate.waitUntilCancelled()
        await deinitTask.value
        XCTAssertTrue(deinitGate.onCancelFired, "AppHost.deinit must cancel in-flight clipboard.write task")
        XCTAssertTrue(deinitGate.sawTaskCancelled, "in-flight clipboard.write capability must observe Task.isCancelled on AppHost.deinit")
    }

    func testReplaceWithPendingWritesReleasesHostPromptlyAfterFlushAndFallsBackWhenStalled() {
        // 1. Quick flush with a long leaveWithin (30s) must cancel the leave
        //    timeout and release AppHost immediately once the switch completes.
        let quickEngine = FakeEngine()
        let quickClock = ManualClock()
        let quickNetwork = ManualReachability()
        weak var weakQuickHost: AppHost?
        do {
            let candidate = AppHost(
                engine: quickEngine,
                root: mailbox,
                store: { route in
                    let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                    return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
                },
                leaveWithin: 30,
                exchange: { _ in "200\n" },
                clock: quickClock,
                reachability: quickNetwork
            )
            weakQuickHost = candidate
            candidate.start()
            candidate.settle()
            quickClock.fire()
            candidate.settle()

            candidate.perform("archive", args: ["id": "m2"], on: mailbox)
            candidate.settle()
            quickEngine.calls = []

            candidate.replace(with: billing)
            candidate.settle()

            XCTAssertEqual(candidate.root, billing)
            XCTAssertTrue(quickEngine.calls.contains("open /tmp/maya-billing.sqlite3"))
        }

        XCTAssertNil(weakQuickHost, "AppHost must be released promptly once replace(with:) completes instead of waiting for leaveWithin")

        // 2. A newer replace(with:) that supersedes a pending leaveWithin flush
        //    must cancel the prior timeout and also release AppHost promptly.
        let supersededEngine = FakeEngine()
        let supersededClock = ManualClock()
        let supersededNetwork = ManualReachability()
        let supersededEntered = DispatchSemaphore(value: 0)
        let releaseSuperseded = DispatchSemaphore(value: 0)
        let supersededDone = DispatchSemaphore(value: 0)
        let holdSuperseded = Flag()
        holdSuperseded.on = true
        defer { releaseSuperseded.signal() }

        weak var weakSupersededHost: AppHost?
        do {
            let candidate = AppHost(
                engine: supersededEngine,
                root: mailbox,
                store: { route in
                    let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                    return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
                },
                leaveWithin: 30,
                exchange: { request in
                    if request.contains("/maya-support/mutations"), holdSuperseded.on {
                        holdSuperseded.on = false
                        supersededEntered.signal()
                        releaseSuperseded.wait()
                        supersededDone.signal()
                    }
                    return "200\n"
                },
                clock: supersededClock,
                reachability: supersededNetwork
            )
            weakSupersededHost = candidate
            candidate.start()
            candidate.settle()
            supersededClock.fire()
            candidate.settle()

            candidate.perform("archive", args: ["id": "m2"], on: mailbox)
            candidate.settle()

            candidate.replace(with: billing)
            XCTAssertEqual(supersededEntered.wait(timeout: .now() + 2), .success)
            candidate.thread.wait()
            let installedTimeout = candidate.lock.withLock { candidate.leaveTimeout?.item }
            XCTAssertNotNil(installedTimeout)
            XCTAssertEqual(installedTimeout?.isCancelled, false)

            candidate.replace(with: mailbox)
            XCTAssertEqual(installedTimeout?.isCancelled, true)
            XCTAssertNil(candidate.lock.withLock { candidate.leaveTimeout })
            releaseSuperseded.signal()
            XCTAssertEqual(supersededDone.wait(timeout: .now() + 2), .success)
            candidate.settle()
            XCTAssertEqual(candidate.root, mailbox)
        }

        XCTAssertNil(weakSupersededHost, "Superseded replace(with:) must cancel prior leaveWithin timeout and not retain AppHost")

        // 3. When run(leaving) stalls while AppHost stays alive, leaveWithin
        //    still fires and switches stores without waiting for the stalled flush.
        let stalledEngine = FakeEngine()
        let stalledClock = ManualClock()
        let stalledNetwork = ManualReachability()
        let stalledEntered = DispatchSemaphore(value: 0)
        let releaseStalled = DispatchSemaphore(value: 0)
        let holdStalled = Flag()
        holdStalled.on = true
        defer { releaseStalled.signal() }

        let stalledHost = AppHost(
            engine: stalledEngine,
            root: mailbox,
            store: { route in
                let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
            },
            leaveWithin: 0.08,
            exchange: { request in
                if request.contains("/maya-support/mutations"), holdStalled.on {
                    holdStalled.on = false
                    stalledEntered.signal()
                    releaseStalled.wait()
                }
                return "200\n"
            },
            clock: stalledClock,
            reachability: stalledNetwork
        )
        stalledHost.start()
        stalledHost.settle()
        stalledClock.fire()
        stalledHost.settle()

        stalledHost.perform("archive", args: ["id": "m2"], on: mailbox)
        stalledHost.settle()
        stalledEngine.calls = []

        stalledHost.replace(with: billing)
        XCTAssertEqual(stalledEntered.wait(timeout: .now() + 2), .success)
        until(timeout: 2) { stalledHost.root == billing && stalledEngine.calls.contains("open /tmp/maya-billing.sqlite3") }
        XCTAssertEqual(stalledHost.root, billing)
        XCTAssertTrue(stalledEngine.calls.contains("open /tmp/maya-billing.sqlite3"))

        releaseStalled.signal()
        stalledHost.settle()
    }

    func testStartAndDeinitCancelInstalledLeaveTimeoutCleanly() throws {
        let startEngine = FakeEngine()
        let startClock = ManualClock()
        let startNetwork = ManualReachability()
        let startEntered = DispatchSemaphore(value: 0)
        let releaseStart = DispatchSemaphore(value: 0)
        let startDone = DispatchSemaphore(value: 0)
        let holdStart = Flag()
        holdStart.on = true
        defer { releaseStart.signal() }

        let startLeaveWithin: TimeInterval = 0.25
        let startHost = AppHost(
            engine: startEngine,
            root: mailbox,
            store: { route in
                let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
            },
            leaveWithin: startLeaveWithin,
            exchange: { request in
                if request.contains("/maya-support/mutations"), holdStart.on {
                    holdStart.on = false
                    startEntered.signal()
                    releaseStart.wait()
                    startDone.signal()
                }
                return "200\n"
            },
            clock: startClock,
            reachability: startNetwork
        )
        startHost.start()
        startHost.settle()
        startClock.fire()
        startHost.settle()

        startHost.perform("archive", args: ["id": "m2"], on: mailbox)
        startHost.settle()
        startEngine.calls = []

        startHost.replace(with: billing)
        XCTAssertEqual(startEntered.wait(timeout: .now() + 2), .success)
        startHost.thread.wait()
        let startTimeout = try XCTUnwrap(startHost.lock.withLock { startHost.leaveTimeout?.item })
        XCTAssertFalse(startTimeout.isCancelled)

        startHost.start()
        XCTAssertTrue(startTimeout.isCancelled, "AppHost.start() must cancel an installed leaveTimeout")
        XCTAssertNil(startHost.lock.withLock { startHost.leaveTimeout })

        RunLoop.main.run(until: Date().addingTimeInterval(startLeaveWithin + 0.1))
        startHost.thread.wait()
        XCTAssertEqual(startHost.root, mailbox)
        XCTAssertFalse(startEngine.calls.contains("open /tmp/maya-billing.sqlite3"))

        releaseStart.signal()
        XCTAssertEqual(startDone.wait(timeout: .now() + 2), .success)
        startHost.settle()
        XCTAssertEqual(startHost.root, mailbox)
        XCTAssertFalse(startEngine.calls.contains("open /tmp/maya-billing.sqlite3"))

        let deinitClock = ManualClock()
        let deinitNetwork = ManualReachability()
        let timeoutFired = Flag()
        let deinitTimeout = DispatchWorkItem { timeoutFired.on = true }
        weak var weakDeinitHost: AppHost?
        do {
            let candidate = AppHost(
                engine: FakeEngine(),
                root: mailbox,
                store: { route in
                    let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                    return AppHost.Store(database: "/tmp/\(place).sqlite3", endpoint: "http://example.test/" + place)
                },
                leaveWithin: 30,
                exchange: { _ in "200\n" },
                clock: deinitClock,
                reachability: deinitNetwork
            )
            weakDeinitHost = candidate
            let generation = candidate.advanceReplaceGeneration()
            XCTAssertTrue(candidate.installLeaveTimeout(deinitTimeout, for: generation))
            candidate.network.asyncAfter(deadline: .now() + 30, execute: deinitTimeout)
            XCTAssertFalse(deinitTimeout.isCancelled)
        }

        XCTAssertNil(weakDeinitHost, "AppHost must deallocate promptly instead of being retained by leaveTimeout")
        XCTAssertTrue(deinitTimeout.isCancelled, "AppHost.deinit must cancel an installed, uncompleted leaveTimeout")
        XCTAssertFalse(timeoutFired.on)
    }

    @MainActor
    func testPerformNativeTaskRefreshesStandaloneWidgetsAndSkipsWidgetAndSyncOnFailure() async {
        let folder = FileManager.default.temporaryDirectory.appending(path: "widgets-native-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let localEngine = FakeEngine()
        localEngine.syncs = false
        let localClock = ManualClock()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/native-standalone-widgets.sqlite3", endpoint: self.support) },
            follows: false,
            syncs: false,
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: ManualReachability()
        )
        host.widgets = Widgets(
            snapshots: WidgetSnapshots(folder: folder),
            scheme: "com.example.shop",
            kinds: ["stock": [.small]],
            opens: [],
            wait: 60
        ) { _ in }
        let capabilities = Capabilities(standard: false)
        capabilities.add("echo") { args in
            ["said": args["word"] ?? ""]
        }
        host.capabilities = capabilities

        host.start()
        await drain(host)
        localClock.fire()
        await drain(host)
        host.drawWidgets()
        await drain(host)
        localEngine.calls = []
        XCTAssertFalse(localClock.waiting)

        let okTask = host.performNativeTask("native:echo", args: ["word": "hi"], on: mailbox)
        await okTask.value
        await drain(host)
        host.drawWidgets()
        await drain(host)
        XCTAssertTrue(
            localEngine.calls.contains("render stock_widget family=small"),
            "standalone performNativeTask must trigger widget redraw on success; calls: \(localEngine.calls)"
        )
        XCTAssertTrue(localClock.waiting)
        localClock.fire()
        await drain(host)

        localEngine.calls = []
        localEngine.raises = ["action"]
        let failTask = host.performNativeTask("native:echo", args: ["word": "boom"], on: mailbox)
        await failTask.value
        await drain(host)
        host.drawWidgets()
        await drain(host)
        XCTAssertFalse(
            localEngine.calls.contains("render stock_widget family=small"),
            "failed performNativeTask must not trigger widget redraw; calls: \(localEngine.calls)"
        )
        XCTAssertFalse(localClock.waiting, "failed performNativeTask must not call schedule.request()")
        XCTAssertEqual(localEngine.error(), host.status.error)
    }

    func testFailedPerformDoesNotScheduleSyncOrRefreshStandaloneWidgets() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "widgets-perform-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let localEngine = FakeEngine()
        localEngine.syncs = false
        let localClock = ManualClock()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/perform-failed.sqlite3", endpoint: self.support) },
            follows: false,
            syncs: false,
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: ManualReachability()
        )
        host.widgets = Widgets(
            snapshots: WidgetSnapshots(folder: folder),
            scheme: "com.example.shop",
            kinds: ["stock": [.small]],
            opens: [],
            wait: 60
        ) { _ in }

        host.start()
        host.settle()
        localClock.fire()
        host.settle()
        host.drawWidgets()
        host.settle()
        localEngine.calls = []
        XCTAssertFalse(localClock.waiting)

        host.typed[mailbox] = ["body": "Draft"]
        localEngine.raises = ["action"]
        host.perform("archive", args: ["id": "m2"], on: mailbox)
        host.settle()
        host.drawWidgets()
        host.settle()

        XCTAssertFalse(localClock.waiting, "failed perform must not call schedule.request()")
        XCTAssertFalse(localEngine.calls.contains("render stock_widget family=small"))
        XCTAssertEqual(["body": "Draft"], host.typed[mailbox])
        XCTAssertEqual(localEngine.error(), host.status.error)
    }

    @MainActor
    func testChangeWriteAndTakeSkipSyncOnFailureAndChangeWriteDeliversCallbackWhenThreadStopped() async throws {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/change-write-hardening.sqlite3", endpoint: self.support) },
            follows: false,
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: ManualReachability()
        )
        host.start()
        await drain(host)
        localClock.fire()
        await drain(host)
        XCTAssertFalse(localClock.waiting)

        localEngine.noticesResponses["write_amend"] = "{\"ok\":false,\"error\":\"Title can't be blank\"}"
        let refusedProblem: String? = await withCheckedContinuation { cont in
            host.changeWrite(.amend, type: "Note", id: "n-1", overrides: ["title": ""]) { problem in
                cont.resume(returning: problem)
            }
        }
        await drain(host)
        XCTAssertEqual("Title can't be blank", refusedProblem)
        XCTAssertEqual("Title can't be blank", host.status.error)
        XCTAssertFalse(localClock.waiting, "refused changeWrite must not call schedule.request()")

        localEngine.raises = ["notices"]
        let raisedProblem: String? = await withCheckedContinuation { cont in
            host.changeWrite(.retry, type: "Note", id: "n-1") { problem in
                cont.resume(returning: problem)
            }
        }
        await drain(host)
        XCTAssertEqual(localEngine.error(), raisedProblem)
        XCTAssertFalse(localClock.waiting, "failed changeWrite must not call schedule.request()")
        localEngine.raises = []

        let form = try XCTUnwrap(WriteForm(
            path: "/ir/sync_notices/writes/amend",
            mount: "/ir",
            body: "record_type=Note&record_id=n-1&overrides[title]="
        ))
        let takeProblem = await host.take(form)
        await drain(host)
        XCTAssertEqual("Title can't be blank", takeProblem)
        XCTAssertFalse(localClock.waiting, "refused take(_:of:) must not call schedule.request()")

        host.thread.stop()
        host.thread.wait()
        let stoppedDone = expectation(description: "changeWrite done callback invoked when engine thread is stopped")
        let stoppedOutcome = OSAllocatedUnfairLock<(problem: String?, isMain: Bool)>(initialState: (nil, false))
        DispatchQueue.global().async {
            host.changeWrite(.retry, type: "Note", id: "n-1") { problem in
                let isMain = Thread.isMainThread
                stoppedOutcome.withLock { $0 = (problem, isMain) }
                stoppedDone.fulfill()
            }
        }
        await fulfillment(of: [stoppedDone], timeout: 2)
        let outcome = stoppedOutcome.withLock { $0 }
        XCTAssertEqual("The app is no longer running.", outcome.problem)
        XCTAssertTrue(outcome.isMain, "changeWrite done callback must run on the main thread when engine thread is stopped")
        XCTAssertFalse(localClock.waiting)
    }

    func testResolveNoticeErrorPathUpdatesNoticesAndErrorWithoutSchedulingSync() {
        let sampleNotice = """
        {"id":"n-1","mutation_id":"m-1","kind":"conflict","record_type":"MailEntry","record_id":"e-1","operation":"update","reason":"Conflict","attempted_changes":{},"server_attributes":{},"server_version":2}
        """
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/resolve-notice-error.sqlite3", endpoint: self.support) },
            follows: false,
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: ManualReachability()
        )
        host.start()
        host.settle()
        localClock.fire()
        host.settle()
        XCTAssertFalse(localClock.waiting)

        localEngine.noticesResponses["retry"] = "{\"ok\":false,\"error\":\"Notice already resolved\",\"notices\":[\(sampleNotice)]}"
        host.retryNotice("n-1")
        host.settle()
        XCTAssertEqual(["n-1"], host.notices.map(\.id))
        XCTAssertEqual("Notice already resolved", host.status.error)
        XCTAssertFalse(localClock.waiting, "failed retryNotice must not call schedule.request()")

        localEngine.noticesResponses["fork"] = "{\"ok\":false,\"error\":\"Cannot fork notice\",\"notices\":[]}"
        host.forkNotice("n-1")
        host.settle()
        XCTAssertTrue(host.notices.isEmpty)
        XCTAssertEqual("Cannot fork notice", host.status.error)
        XCTAssertFalse(localClock.waiting, "failed forkNotice must not call schedule.request()")

        localEngine.raises = ["notices"]
        host.retryNotice("n-1")
        host.settle()
        XCTAssertEqual(localEngine.error(), host.status.error)
        XCTAssertFalse(localClock.waiting, "engine-failed retryNotice must not call schedule.request()")
    }

    @MainActor
    func testStoppedEngineThreadDuringPassAndRunDoesNotHangRefreshOrStickSchedule() async {
        // Case 1: EngineThread is already stopped when pass() runs.
        do {
            let localEngine = FakeEngine()
            let localClock = ManualClock()
            let host = AppHost(
                engine: localEngine,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/stopped-pass.sqlite3", endpoint: self.support) },
                follows: false,
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: ManualReachability()
            )
            host.start()
            await drain(host)
            localClock.fire()
            await drain(host)
            XCTAssertFalse(localClock.waiting)

            host.thread.stop()
            host.thread.wait()

            let pull = Task { await host.refresh() }
            defer { pull.cancel() }
            for _ in 0..<200 where !localClock.waiting { try? await Task.sleep(nanoseconds: 5_000_000) }
            XCTAssertTrue(localClock.waiting)
            localClock.fire()

            let returned = await withTaskGroup(of: Bool.self) { group in
                group.addTask { await pull.value; return true }
                group.addTask { try? await Task.sleep(nanoseconds: 2_000_000_000); return false }
                let first = await group.next() ?? false
                if !first { pull.cancel() }
                group.cancelAll()
                return first
            }
            XCTAssertTrue(returned, "refresh() must not hang when pass() hits a stopped EngineThread")
            await drain(host)
            XCTAssertFalse(localClock.waiting)

            // SyncSchedule must not remain stuck in running == true; a new sync() must plan normally.
            host.sync()
            XCTAssertTrue(localClock.waiting, "SyncSchedule must not stay stuck running after pass() fails to enqueue")
            localClock.fire()
            await drain(host)
            XCTAssertFalse(localClock.waiting)
        }

        // Case 2: EngineThread stops while run(...) is in flight on network.
        do {
            let localEngine = FakeEngine()
            let localClock = ManualClock()
            let hold = Flag()
            let exchangeEntered = DispatchSemaphore(value: 0)
            let releaseExchange = DispatchSemaphore(value: 0)
            let host = AppHost(
                engine: localEngine,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/stopped-run.sqlite3", endpoint: self.support) },
                follows: false,
                exchange: { _ in
                    if hold.on {
                        exchangeEntered.signal()
                        releaseExchange.wait()
                    }
                    return "200\n"
                },
                clock: localClock,
                reachability: ManualReachability()
            )
            host.start()
            await drain(host)
            localClock.fire()
            await drain(host)
            XCTAssertFalse(localClock.waiting)

            hold.on = true
            let pull = Task { await host.refresh() }
            defer { pull.cancel() }
            for _ in 0..<200 where !localClock.waiting { try? await Task.sleep(nanoseconds: 5_000_000) }
            XCTAssertTrue(localClock.waiting)
            localClock.fire()

            XCTAssertEqual(exchangeEntered.wait(timeout: .now() + 2), .success)
            host.thread.stop()
            host.thread.wait()
            hold.on = false
            releaseExchange.signal()

            let returned = await withTaskGroup(of: Bool.self) { group in
                group.addTask { await pull.value; return true }
                group.addTask { try? await Task.sleep(nanoseconds: 2_000_000_000); return false }
                let first = await group.next() ?? false
                if !first { pull.cancel() }
                group.cancelAll()
                return first
            }
            XCTAssertTrue(returned, "refresh() must not hang when EngineThread stops during run()")
            await drain(host)
            XCTAssertFalse(localClock.waiting)

            host.sync()
            XCTAssertTrue(localClock.waiting, "SyncSchedule must not stay stuck running after run() fails to enqueue")
        }

        // Case 3: EngineThread stops while replace(with:) leave flush is in flight on network;
        // stale completion must not call engine.open off EngineThread and must cancel leaveTimeout.
        do {
            let localEngine = FakeEngine()
            let localClock = ManualClock()
            let hold = Flag()
            let flushEntered = DispatchSemaphore(value: 0)
            let releaseFlush = DispatchSemaphore(value: 0)
            let openedOffEngineThread = Flag()
            let hostBox = OSAllocatedUnfairLock<AppHost?>(initialState: nil)
            localEngine.onOpen = { _ in
                if let host = hostBox.withLock({ $0 }), Thread.current !== host.thread {
                    openedOffEngineThread.on = true
                }
                return true
            }
            let host = AppHost(
                engine: localEngine,
                root: mailbox,
                store: { route in
                    let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                    return AppHost.Store(database: "/tmp/stopped-leave-\(place).sqlite3", endpoint: "http://example.test/" + place)
                },
                follows: false,
                leaveWithin: 30,
                exchange: { request in
                    if hold.on, request.contains("/mutations") {
                        flushEntered.signal()
                        releaseFlush.wait()
                    }
                    return "200\n"
                },
                clock: localClock,
                reachability: ManualReachability()
            )
            hostBox.withLock { $0 = host }
            defer { hostBox.withLock { $0 = nil } }
            host.start()
            await drain(host)
            localClock.fire()
            await drain(host)

            host.perform("archive", args: ["id": "m2"], on: mailbox)
            await drain(host)
            hold.on = true
            host.replace(with: billing)
            XCTAssertEqual(flushEntered.wait(timeout: .now() + 2), .success)

            host.thread.stop()
            host.thread.wait()
            hold.on = false
            releaseFlush.signal()
            host.network.sync(flags: .barrier) {}

            XCTAssertFalse(openedOffEngineThread.on, "replace(with:) must never invoke engine.open off EngineThread when run() falls back to network")
            XCTAssertNil(host.lock.withLock { host.leaveTimeout }, "leaveTimeout must be cancelled when run() completes off EngineThread")
        }
    }

    @MainActor
    func testFailedPagePostAndTellOpenedSkipSyncWhileSuccessfulCallsScheduleSync() async {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/page-open-sync-gating.sqlite3", endpoint: self.support) },
            follows: false,
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: ManualReachability()
        )
        host.start()
        await drain(host)
        localClock.fire()
        await drain(host)
        XCTAssertFalse(localClock.waiting)

        // Failed POST in page(_:of:) must report the error and skip schedule.request().
        localEngine.raises = ["request"]
        let failedPage = await host.page("POST /orders HTTP/1.1\r\n\r\ntitle=fail")
        await drain(host)
        XCTAssertNil(failedPage)
        XCTAssertEqual(localEngine.error(), host.status.error)
        XCTAssertFalse(localClock.waiting, "failed POST in page(_:of:) must not schedule a sync pass")

        // Successful POST in page(_:of:) must still schedule a sync pass.
        localEngine.raises = []
        localEngine.pageBody = "<p>created</p>"
        host.dismissError()
        let succeededPage = await host.page("POST /orders HTTP/1.1\r\n\r\ntitle=ok")
        await drain(host)
        XCTAssertEqual(200, succeededPage?.status)
        XCTAssertTrue(localClock.waiting, "successful POST in page(_:of:) must schedule a sync pass")
        localClock.fire()
        await drain(host)
        XCTAssertFalse(localClock.waiting)

        // Failed "open" action in tellOpened(_:) must report the error and skip schedule.request().
        localEngine.raises = ["action"]
        host.path.append(thread)
        await drain(host)
        XCTAssertEqual(localEngine.error(), host.status.error)
        XCTAssertFalse(localClock.waiting, "failed open action in tellOpened(_:) must not schedule a sync pass")

        // Successful "open" action in tellOpened(_:) must still schedule a sync pass.
        host.path = []
        await drain(host)
        localEngine.raises = []
        host.dismissError()
        host.path.append(thread)
        await drain(host)
        XCTAssertTrue(localClock.waiting, "successful open action in tellOpened(_:) must schedule a sync pass")
    }

    @MainActor
    func testMidFlightAskerChangedFencesActionNoticeAndPageLeaks() async throws {
        final class GatedActionEngine: Engine, @unchecked Sendable {
            final class Gate: @unchecked Sendable {
                private let lock = NSLock()
                private var entered = false
                private var waiter: CheckedContinuation<Void, Never>?
                private let releaseSemaphore = DispatchSemaphore(value: 0)

                func markEnteredAndWaitForRelease() {
                    let cont: CheckedContinuation<Void, Never>? = lock.withLock {
                        entered = true
                        let pending = waiter
                        waiter = nil
                        return pending
                    }
                    cont?.resume()
                    _ = releaseSemaphore.wait(timeout: .now() + 5)
                }

                func waitForEntry() async {
                    await withCheckedContinuation { continuation in
                        let alreadyEntered = lock.withLock { () -> Bool in
                            if entered { return true }
                            waiter = continuation
                            return false
                        }
                        if alreadyEntered { continuation.resume() }
                    }
                }

                func release() {
                    releaseSemaphore.signal()
                }
            }

            let base = FakeEngine()
            private let lock = NSLock()
            private var gates: [String: Gate] = [:]

            var syncs: Bool { base.syncs }
            func boot(database: String) -> Bool { base.boot(database: database) }
            func open(database: String) -> Bool { base.open(database: database) }
            func notice() -> String { base.notice() }
            func error() -> String { base.error() }
            func onExchange(_ answer: @escaping (String) -> String) { base.onExchange(answer) }

            func gateNext(_ entry: String) -> Gate {
                let gate = Gate()
                lock.withLock { gates[entry] = gate }
                return gate
            }

            func call(_ entry: String, _ input: String) -> String? {
                let result = base.call(entry, input)
                let gate = lock.withLock { gates.removeValue(forKey: entry) }
                gate?.markEnteredAndWaitForRelease()
                return result
            }
        }

        let staleNoticeJSON = """
        {"id":"n-stale","mutation_id":"m-stale","kind":"rejected","record_type":"MailEntry","record_id":"r-stale","operation":"update","reason":"Old account rejected","attempted_changes":{},"server_attributes":{},"server_version":1}
        """

        // 1. perform(_:args:values:on:) failing and succeeding with mid-flight askerChanged()
        do {
            let gated = GatedActionEngine()
            let localClock = ManualClock()
            let host = AppHost(
                engine: gated,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/perform-midflight-fence.sqlite3", endpoint: self.support) },
                follows: false,
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: ManualReachability()
            )
            host.start()
            await drain(host)
            localClock.fire()
            await drain(host)

            // 1a. Failing engine.call("action", ...) mid-flight -> stale error must not leak.
            gated.base.raises = ["action"]
            let failGate = gated.gateNext("action")
            host.perform("archive", args: ["id": "m2"], on: mailbox)
            await failGate.waitForEntry()
            host.askerChanged()
            localClock.fire()
            failGate.release()
            await drain(host)
            XCTAssertEqual("", host.status.error, "mid-flight askerChanged() during failing perform() must not leak status.error")

            // 1b. Succeeding action with sync_notice and records_changed mid-flight -> stale notice, changed?(), and sync request must not leak.
            host.dismissError()
            gated.base.raises = []
            gated.base.noticeAfter["action"] = "records_changed\nsync_notice:\(staleNoticeJSON)"
            var changedCount = 0
            host.changed = { changedCount += 1 }
            let noticeGate = gated.gateNext("action")
            host.perform("archive", args: ["id": "m1"], on: mailbox)
            await noticeGate.waitForEntry()
            host.askerChanged()
            localClock.fire()
            noticeGate.release()
            await drain(host)
            XCTAssertEqual("", host.status.error)
            XCTAssertTrue(host.notices.isEmpty, "mid-flight askerChanged() during perform() must not leak stale notices: \(host.notices.map(\.id))")
            XCTAssertEqual(0, changedCount, "mid-flight askerChanged() during perform() must not fire stale changed?()")
        }

        // 1c. Non-syncing perform(_:args:values:on:) with widgets mid-flight -> stale widgetsChanged() must not draw.
        do {
            let gated = GatedActionEngine()
            gated.base.syncs = false
            let localClock = ManualClock()
            let folder = FileManager.default.temporaryDirectory.appending(path: "ir-perform-widget-fence-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let host = AppHost(
                engine: gated,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/perform-widget-fence.sqlite3", endpoint: self.support) },
                follows: false,
                syncs: false,
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: ManualReachability()
            )
            host.widgets = Widgets(
                snapshots: WidgetSnapshots(folder: folder),
                scheme: "com.example.shop",
                kinds: ["stock": [.small]],
                opens: [],
                wait: 60
            ) { _ in }
            host.start()
            await drain(host)
            host.drawWidgets()
            await drain(host)
            gated.base.calls = []

            let widgetGate = gated.gateNext("action")
            host.perform("archive", args: ["id": "m2"], on: mailbox)
            await widgetGate.waitForEntry()
            host.askerChanged()
            widgetGate.release()
            await drain(host)
            host.drawWidgets()
            await drain(host)
            XCTAssertFalse(
                gated.base.calls.contains("render stock_widget family=small"),
                "mid-flight askerChanged() during non-syncing perform() must not schedule widget redraw"
            )
        }

        // 2. performNativeTask(_:args:on:) failing and succeeding with mid-flight askerChanged() during engine-thread action
        do {
            let gated = GatedActionEngine()
            let localClock = ManualClock()
            let host = AppHost(
                engine: gated,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/native-midflight-fence.sqlite3", endpoint: self.support) },
                follows: false,
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: ManualReachability()
            )
            let capabilities = Capabilities(standard: false)
            capabilities.add("device.read") { _ in ["value": "ok"] }
            host.capabilities = capabilities
            host.start()
            await drain(host)
            localClock.fire()
            await drain(host)

            // 2a. Failing engine.call("action", ...) mid-flight -> stale error must not leak.
            gated.base.raises = ["action"]
            let failGate = gated.gateNext("action")
            let failTask = host.performNativeTask("native:device.read", on: mailbox)
            await failGate.waitForEntry()
            host.askerChanged()
            localClock.fire()
            failGate.release()
            await failTask.value
            await drain(host)
            XCTAssertEqual("", host.status.error, "mid-flight askerChanged() during failing performNativeTask() must not leak status.error")

            // 2b. Succeeding engine.call("action", ...) with stale notice + schedule.request() -> neither leaks.
            host.dismissError()
            gated.base.raises = []
            gated.base.noticeAfter["action"] = "records_changed\nsync_notice:\(staleNoticeJSON)"
            var changedCount = 0
            host.changed = { changedCount += 1 }
            let okGate = gated.gateNext("action")
            let okTask = host.performNativeTask("native:device.read", on: mailbox)
            await okGate.waitForEntry()
            host.askerChanged()
            localClock.fire()
            okGate.release()
            await okTask.value
            await drain(host)
            XCTAssertEqual("", host.status.error)
            XCTAssertTrue(host.notices.isEmpty, "mid-flight askerChanged() during performNativeTask() must not leak notices")
            XCTAssertEqual(0, changedCount, "mid-flight askerChanged() during performNativeTask() must not fire changed?()")
            XCTAssertFalse(localClock.waiting, "mid-flight askerChanged() during performNativeTask() must not schedule a stale sync pass")
        }

        // 3. changeWrite(...) with mid-flight askerChanged(): stale error does not leak, done still runs on main
        do {
            let gated = GatedActionEngine()
            let localClock = ManualClock()
            let host = AppHost(
                engine: gated,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/changewrite-midflight-fence.sqlite3", endpoint: self.support) },
                follows: false,
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: ManualReachability()
            )
            host.start()
            await drain(host)
            localClock.fire()
            await drain(host)

            // 3a. Failing engine.call("notices", ...) mid-flight -> status.error stays empty, done runs on main with error.
            gated.base.raises = ["notices"]
            let failGate = gated.gateNext("notices")
            let doneOutcome = OSAllocatedUnfairLock<(called: Bool, isMain: Bool, problem: String?)>(initialState: (false, false, nil))
            let doneFired = expectation(description: "changeWrite done callback completes even after askerChanged")
            host.changeWrite(.amend, type: "Note", id: "n-1", overrides: ["title": "Updated"]) { problem in
                let isMain = Thread.isMainThread
                doneOutcome.withLock { $0 = (true, isMain, problem) }
                doneFired.fulfill()
            }
            await failGate.waitForEntry()
            host.askerChanged()
            localClock.fire()
            failGate.release()
            await fulfillment(of: [doneFired], timeout: 2)
            await drain(host)

            let outcome = doneOutcome.withLock { $0 }
            XCTAssertTrue(outcome.called, "changeWrite done callback must still fire after mid-flight askerChanged()")
            XCTAssertTrue(outcome.isMain, "changeWrite done callback must run on the main thread")
            XCTAssertEqual(gated.error(), outcome.problem)
            XCTAssertEqual("", host.status.error, "mid-flight askerChanged() during failing changeWrite() must not leak status.error")

            // 3b. Succeeding changeWrite(.retry) mid-flight -> done runs on main with nil, stale sync is not scheduled.
            host.dismissError()
            gated.base.raises = []
            gated.base.noticesResponses["write_retry"] = "{\"ok\":true,\"notices\":[\(staleNoticeJSON)]}"
            let okGate = gated.gateNext("notices")
            let okDoneOutcome = OSAllocatedUnfairLock<(called: Bool, isMain: Bool, problem: String?)>(initialState: (false, false, "unset"))
            let okDoneFired = expectation(description: "succeeding changeWrite done callback completes after askerChanged")
            host.changeWrite(.retry, type: "Note", id: "n-1") { problem in
                let isMain = Thread.isMainThread
                okDoneOutcome.withLock { $0 = (true, isMain, problem) }
                okDoneFired.fulfill()
            }
            await okGate.waitForEntry()
            host.askerChanged()
            localClock.fire()
            okGate.release()
            await fulfillment(of: [okDoneFired], timeout: 2)
            await drain(host)

            let okOutcome = okDoneOutcome.withLock { $0 }
            XCTAssertTrue(okOutcome.called)
            XCTAssertTrue(okOutcome.isMain)
            XCTAssertNil(okOutcome.problem)
            XCTAssertTrue(host.notices.isEmpty, "mid-flight askerChanged() during changeWrite() must not leak notices")
            XCTAssertFalse(localClock.waiting, "mid-flight askerChanged() during changeWrite() must not schedule stale sync")
        }

        // 4. take(_:of:) with mid-flight askerChanged() when engine returns nil -> stale error does not leak
        do {
            let gated = GatedActionEngine()
            let localClock = ManualClock()
            let host = AppHost(
                engine: gated,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/take-midflight-fence.sqlite3", endpoint: self.support) },
                follows: false,
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: ManualReachability()
            )
            host.start()
            await drain(host)
            localClock.fire()
            await drain(host)

            let form = try XCTUnwrap(WriteForm(
                path: "/ir/sync_notices/writes/amend",
                mount: "/ir",
                body: "record_type=Note&record_id=n-1&overrides[title]=Updated"
            ))
            gated.base.raises = ["notices"]
            let takeGate = gated.gateNext("notices")
            let takeTask = Task { @MainActor in
                await host.take(form)
            }
            await takeGate.waitForEntry()
            host.askerChanged()
            localClock.fire()
            takeGate.release()
            let problem = await takeTask.value
            await drain(host)

            XCTAssertEqual(gated.error(), problem)
            XCTAssertEqual("", host.status.error, "mid-flight askerChanged() during failing take(_:of:) must not leak status.error")
        }

        // 5. resolveNotice(_:id:overrides:) with mid-flight askerChanged() when engine returns nil -> stale error does not leak
        do {
            let gated = GatedActionEngine()
            let localClock = ManualClock()
            let host = AppHost(
                engine: gated,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/resolve-midflight-fence.sqlite3", endpoint: self.support) },
                follows: false,
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: ManualReachability()
            )
            host.start()
            await drain(host)
            localClock.fire()
            await drain(host)

            gated.base.raises = ["notices"]
            let resolveGate = gated.gateNext("notices")
            host.retryNotice("n-1")
            await resolveGate.waitForEntry()
            host.askerChanged()
            localClock.fire()
            resolveGate.release()
            await drain(host)
            XCTAssertEqual("", host.status.error, "mid-flight askerChanged() during failing resolveNotice() must not leak status.error")
        }

        // 6. page(_:of:), loadMore(_:query:), and feed(_:from:epoch:) with mid-flight askerChanged() when engine returns nil
        do {
            let gated = GatedActionEngine()
            let localClock = ManualClock()
            let store = AppHost.Store(database: "/tmp/page-loadmore-feed-fence.sqlite3", endpoint: support)
            let host = AppHost(
                engine: gated,
                root: mailbox,
                store: { _ in store },
                follows: false,
                exchange: { request in
                    request.contains("/records?") ? "200\n{\"records\":[\"m0\"],\"has_more\":false}" : "200\n"
                },
                clock: localClock,
                reachability: ManualReachability()
            )
            host.start()
            await drain(host)
            localClock.fire()
            await drain(host)

            // 6a. Failing page(_:of:) mid-flight -> stale error must not leak.
            gated.base.raises = ["request"]
            let pageGate = gated.gateNext("request")
            let pageTask = Task { @MainActor in
                await host.page("POST /orders HTTP/1.1\r\n\r\ntitle=fail")
            }
            await pageGate.waitForEntry()
            host.askerChanged()
            localClock.fire()
            pageGate.release()
            let pageReply = await pageTask.value
            await drain(host)
            XCTAssertNil(pageReply)
            XCTAssertEqual("", host.status.error, "mid-flight askerChanged() during failing page(_:of:) must not leak status.error")

            // 6b. Failing loadMore(_:query:) history call mid-flight -> stale error must not leak.
            host.dismissError()
            gated.base.raises = ["history"]
            let historyGate = gated.gateNext("history")
            host.loadMore("older", query: "type=MailEntry&before_id=m1")
            await historyGate.waitForEntry()
            host.askerChanged()
            localClock.fire()
            historyGate.release()
            await drain(host)
            XCTAssertEqual("", host.status.error, "mid-flight askerChanged() during failing loadMore() must not leak status.error")

            // 6c. Failing feed(_:from:epoch:) stream call mid-flight -> stale error must not leak.
            host.dismissError()
            gated.base.raises = ["stream"]
            let rawAddress = await host.streamAddress()
            let address = try XCTUnwrap(rawAddress)
            let streamGate = gated.gateNext("stream")
            let feedTask = Task { @MainActor in
                await host.feed("id: 12\ndata: {}\n\n", from: address.store, epoch: address.epoch)
            }
            await streamGate.waitForEntry()
            host.askerChanged()
            localClock.fire()
            streamGate.release()
            await feedTask.value
            await drain(host)
            XCTAssertEqual("", host.status.error, "mid-flight askerChanged() during failing feed() must not leak status.error")
        }
    }

    func testNonFiniteNextReleaseMsDoesNotScheduleSpinPassAndFiniteValuesStillSchedule() {
        final class RawCursorEngine: Engine, @unchecked Sendable {
            private let lock = NSLock()
            private var cursorLineStorage: String
            private var answerStorage: (String) -> String = { _ in Transport.offline }

            init(cursorLine: String) {
                self.cursorLineStorage = cursorLine
            }

            var cursorLine: String {
                get { lock.withLock { cursorLineStorage } }
                set { lock.withLock { cursorLineStorage = newValue } }
            }

            func boot(database: String) -> Bool { true }
            func open(database: String) -> Bool { true }
            func notice() -> String { "" }
            func error() -> String { "" }
            func onExchange(_ answer: @escaping (String) -> String) { lock.withLock { answerStorage = answer } }

            func call(_ entry: String, _ input: String) -> String? {
                switch entry {
                case "render":
                    return "{\"kind\":\"screen\",\"id\":\"\",\"text\":\"mailbox\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[]}"
                case "sync_plan":
                    return "{\"push\":\"\",\"bootstrap\":false}"
                case "cursor":
                    return cursorLine
                case "sync":
                    let handler = lock.withLock { answerStorage }
                    _ = handler("GET \(input)/events?after=7&window=0\n")
                    return "unchanged"
                default:
                    return ""
                }
            }
        }

        for nonFinite in ["nan", "NaN", "inf", "-inf", "+inf", "-Infinity"] {
            let rawEngine = RawCursorEngine(cursorLine: "cursor=7 pending=0 bootstrap=ready identity= notices=0 next_release_ms=\(nonFinite)")
            let localClock = ManualClock()
            let host = AppHost(
                engine: rawEngine,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/nonfinite-release.sqlite3", endpoint: self.support) },
                follows: false,
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: ManualReachability()
            )
            host.start()
            host.settle()
            localClock.fire()
            host.settle()

            XCTAssertFalse(localClock.waiting, "non-finite next_release_ms=\(nonFinite) must not schedule a sync pass")
            XCTAssertNil(host.status.message)
        }

        // Valid finite negative and positive values still work (negative clamps to 0, positive converts ms -> s).
        do {
            let rawEngine = RawCursorEngine(cursorLine: "cursor=7 pending=0 bootstrap=ready identity= notices=0 next_release_ms=-250")
            let localClock = ManualClock()
            let host = AppHost(
                engine: rawEngine,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/finite-release.sqlite3", endpoint: self.support) },
                follows: false,
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: ManualReachability()
            )
            host.start()
            host.settle()
            localClock.fire()
            host.settle()

            XCTAssertTrue(localClock.waiting)
            XCTAssertEqual(0, localClock.planned.last)

            rawEngine.cursorLine = "cursor=7 pending=0 bootstrap=ready identity= notices=0 next_release_ms=4500"
            localClock.fire()
            host.settle()

            XCTAssertTrue(localClock.waiting)
            XCTAssertEqual(4.5, localClock.planned.last)
        }
        // Direct unit coverage for releaseDelay(from:) finite and non-finite inputs.
        for nonFinite in ["nan", "NaN", "inf", "-inf", "+inf", "-Infinity", "abc", ""] {
            XCTAssertNil(AppHost.releaseDelay(from: ["next_release_ms": nonFinite]))
        }
        XCTAssertNil(AppHost.releaseDelay(from: [:]))
        XCTAssertEqual(0, AppHost.releaseDelay(from: ["next_release_ms": "-250"]))
        XCTAssertEqual(0, AppHost.releaseDelay(from: ["next_release_ms": "0"]))
        XCTAssertEqual(4.5, AppHost.releaseDelay(from: ["next_release_ms": "4500"]))
    }

    @MainActor
    func testSyncAndStreamPercentEncodeCursorAndIdentityQueryValues() async throws {
        final class SpecialPositionEngine: Engine, @unchecked Sendable {
            private let lock = NSLock()
            private var cursorValueStorage: String
            private var identityValueStorage: String
            private var answerStorage: (String) -> String = { _ in Transport.offline }

            init(cursor: String, identity: String) {
                self.cursorValueStorage = cursor
                self.identityValueStorage = identity
            }

            func boot(database: String) -> Bool { true }
            func open(database: String) -> Bool { true }
            func notice() -> String { "" }
            func error() -> String { "" }
            func onExchange(_ answer: @escaping (String) -> String) { lock.withLock { answerStorage = answer } }

            func call(_ entry: String, _ input: String) -> String? {
                let (cursor, identity) = lock.withLock { (cursorValueStorage, identityValueStorage) }
                switch entry {
                case "render":
                    return "{\"kind\":\"screen\",\"id\":\"\",\"text\":\"mailbox\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[]}"
                case "sync_plan":
                    return "{\"push\":\"\",\"bootstrap\":false}"
                case "cursor":
                    return "cursor=\(cursor) pending=0 bootstrap=ready identity=\(identity) notices=0"
                case "sync":
                    // Mirrors InstantRecord::Client#poll which asks onExchange with its cursor and identity.
                    let handler = lock.withLock { answerStorage }
                    let who = identity.isEmpty ? "" : "&identity=\(identity)"
                    _ = handler("GET \(input)/events?after=\(cursor)&window=0\(who)\n")
                    return "unchanged"
                default:
                    return ""
                }
            }
        }

        // Special characters (&, =, #, ?, +, %, non-ASCII UTF-8) are percent-encoded while unreserved stay literal.
        do {
            let rawCursor = "7&inject=1#frag+2%3=4?5"
            let encodedCursor = "7%26inject%3D1%23frag%2B2%253%3D4%3F5"
            let rawIdentity = "a&b=c#d?e+f%20~._-é"
            let encodedIdentity = "a%26b%3Dc%23d%3Fe%2Bf%2520~._-%C3%A9"

            let specialEngine = SpecialPositionEngine(cursor: rawCursor, identity: rawIdentity)
            let localClock = ManualClock()
            let recorded = OSAllocatedUnfairLock(initialState: [String]())
            let host = AppHost(
                engine: specialEngine,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/encoded-query.sqlite3", endpoint: self.support) },
                follows: false,
                exchange: { request in
                    let line = String(request.prefix { $0 != "\n" }).replacingOccurrences(of: "http://example.test", with: "")
                    recorded.withLock { $0.append(line) }
                    return "200\n"
                },
                clock: localClock,
                reachability: ManualReachability()
            )

            host.start()
            await drain(host)

            let rawStreamTarget = await host.streamAddress()
            let streamTarget = try XCTUnwrap(rawStreamTarget)
            XCTAssertEqual(
                streamTarget.address,
                "\(support)/events?after=\(encodedCursor)&identity=\(encodedIdentity)"
            )

            localClock.fire()
            await drain(host)

            XCTAssertEqual(
                recorded.withLock { $0 },
                ["GET /maya-support/events?after=\(encodedCursor)&window=0&identity=\(encodedIdentity)"]
            )
            XCTAssertFalse(host.status.offline, "encoded sync URL must pass HTTPHeader.isAddress instead of turning offline")
            XCTAssertNil(host.status.message)
            XCTAssertFalse(localClock.waiting, "sync must match prepared reply without triggering an unanswered spin loop")
        }

        // Ordinary RFC 3986 unreserved values stay byte-identical.
        do {
            let plainEngine = SpecialPositionEngine(cursor: "42", identity: "id-ada_1.0~x")
            let localClock = ManualClock()
            let recorded = OSAllocatedUnfairLock(initialState: [String]())
            let host = AppHost(
                engine: plainEngine,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/plain-query.sqlite3", endpoint: self.support) },
                follows: false,
                exchange: { request in
                    let line = String(request.prefix { $0 != "\n" }).replacingOccurrences(of: "http://example.test", with: "")
                    recorded.withLock { $0.append(line) }
                    return "200\n"
                },
                clock: localClock,
                reachability: ManualReachability()
            )

            host.start()
            await drain(host)

            let rawStreamTarget = await host.streamAddress()
            let streamTarget = try XCTUnwrap(rawStreamTarget)
            XCTAssertEqual(streamTarget.address, "\(support)/events?after=42&identity=id-ada_1.0~x")

            localClock.fire()
            await drain(host)

            XCTAssertEqual(
                recorded.withLock { $0 },
                ["GET /maya-support/events?after=42&window=0&identity=id-ada_1.0~x"]
            )
            XCTAssertFalse(host.status.offline)
            XCTAssertNil(host.status.message)
            XCTAssertFalse(localClock.waiting)
        }

        // Direct unit coverage for RFC 3986 query value encoding and control-character rejection.
        XCTAssertEqual(
            AppHost.queryValue("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"),
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        XCTAssertEqual(
            AppHost.queryValue("a b&c=d#e?f+g%h é"),
            "a%20b%26c%3Dd%23e%3Ff%2Bg%25h%20%C3%A9"
        )
        for control in ["a\0b", "a\nb", "a\rb", "a\tb", "a\u{007F}b"] {
            XCTAssertNil(AppHost.queryValue(control), "control characters must fail closed")
        }

        // Control characters in stream identity fail closed with nil streamAddress().
        do {
            let badEngine = SpecialPositionEngine(cursor: "7", identity: "acct\u{0000}evil")
            let localClock = ManualClock()
            let host = AppHost(
                engine: badEngine,
                root: mailbox,
                store: { _ in AppHost.Store(database: "/tmp/bad-stream-query.sqlite3", endpoint: self.support) },
                follows: false,
                exchange: { _ in "200\n" },
                clock: localClock,
                reachability: ManualReachability()
            )
            host.start()
            await drain(host)
            let streamTarget = await host.streamAddress()
            XCTAssertNil(streamTarget, "control characters in identity must fail closed in streamAddress()")
        }
    }

    @MainActor
    func testStartBootFailureStopsActiveStreamAndSubsequentBootRestartsIt() async {
        let localEngine = FakeEngine()
        let localClock = ManualClock()
        let host = AppHost(
            engine: localEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: "/tmp/boot-failure-stream.sqlite3", endpoint: self.support) },
            follows: true,
            exchange: { _ in "200\n" },
            clock: localClock,
            reachability: ManualReachability()
        )

        let streamPolled = DispatchSemaphore(value: 0)
        let streamSleeping = DispatchSemaphore(value: 0)
        let streamStopSignal = DispatchSemaphore(value: 0)
        host.stream = StreamClient(
            transport: Transport(),
            address: {
                streamPolled.signal()
                return nil
            },
            feed: { _, _, _ in },
            sleep: { _ in
                try await withTaskCancellationHandler {
                    streamSleeping.signal()
                    try await Task.sleep(nanoseconds: 60_000_000_000)
                } onCancel: {
                    streamStopSignal.signal()
                }
            }
        )

        host.start()
        host.front(true)
        await drain(host)
        XCTAssertEqual(streamPolled.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(streamSleeping.wait(timeout: .now() + 2), .success)

        // Boot failure after an open store must stop the active stream.
        localEngine.boots = false
        host.start()
        await drain(host)
        XCTAssertEqual(streamStopSignal.wait(timeout: .now() + 2), .success, "failed start() must stop active StreamClient")

        // A later successful start() while still in front must restart the stream.
        localEngine.boots = true
        host.start()
        await drain(host)
        XCTAssertEqual(streamPolled.wait(timeout: .now() + 2), .success, "subsequent successful start() must restart stopped StreamClient")
        XCTAssertEqual(streamSleeping.wait(timeout: .now() + 2), .success)

        host.front(false)
        XCTAssertEqual(streamStopSignal.wait(timeout: .now() + 2), .success)
    }

    @MainActor
    func testTrialSweepsStaleDirectoriesHandlesCreationFailureAndCleansUpOnCancellation() async throws {
        final class ControlledTrialPages: EnginePages, @unchecked Sendable {
            private let lock = NSLock()
            private var copiedPathsValue: [String] = []
            private var onCopyValue: (@Sendable (String) -> Bool)?

            var copiedPaths: [String] { lock.withLock { copiedPathsValue } }

            func setOnCopy(_ handler: (@Sendable (String) -> Bool)?) {
                lock.withLock { onCopyValue = handler }
            }

            func resetCopiedPaths() {
                lock.withLock { copiedPathsValue.removeAll() }
            }

            func begin() -> (size: Int, count: Int, version: Int)? { nil }
            func read(first: Int, count: Int) -> Data? { nil }
            func commit(_ numbers: [UInt32], _ data: Data, count: Int) -> Bool { false }
            func rollback() {}
            func copy(to path: String) -> Bool {
                let handler = lock.withLock { () -> (@Sendable (String) -> Bool)? in
                    copiedPathsValue.append(path)
                    return onCopyValue
                }
                if let handler {
                    return handler(path)
                }
                return (try? Data("trial-copy".utf8).write(to: URL(fileURLWithPath: path))) != nil
            }
            func close() {}
        }

        let fileManager = FileManager.default
        let sandbox = fileManager.temporaryDirectory
            .appendingPathComponent("apphost-trial-hardening-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: sandbox) }

        let dbURL = sandbox.appendingPathComponent("source.sqlite3")
        try Data("sqlite".utf8).write(to: dbURL)

        let pages = ControlledTrialPages()
        let trialEngine = FakeEngine()
        trialEngine.lends = pages
        let host = AppHost(
            engine: trialEngine,
            root: mailbox,
            store: { _ in AppHost.Store(database: dbURL.path, endpoint: self.support) },
            follows: false,
            syncs: false,
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        host.start()
        await drain(host)

        // 1. Stale trial folders (>1h) are swept while newer ones and unrelated folders are preserved.
        let sweepDir = sandbox.appendingPathComponent("sweep", isDirectory: true)
        try fileManager.createDirectory(at: sweepDir, withIntermediateDirectories: true)
        let staleTrial = sweepDir.appendingPathComponent("instant-record-trial-stale", isDirectory: true)
        let freshTrial = sweepDir.appendingPathComponent("instant-record-trial-fresh", isDirectory: true)
        let unrelatedOld = sweepDir.appendingPathComponent("unrelated-folder", isDirectory: true)
        try fileManager.createDirectory(at: staleTrial, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: freshTrial, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: unrelatedOld, withIntermediateDirectories: true)
        let twoHoursAgo = Date(timeIntervalSinceNow: -7200)
        try fileManager.setAttributes([.creationDate: twoHoursAgo], ofItemAtPath: staleTrial.path)
        try fileManager.setAttributes([.creationDate: twoHoursAgo], ofItemAtPath: unrelatedOld.path)

        let rawTrial = await host.trial(in: sweepDir)
        let created = try XCTUnwrap(rawTrial)
        let copiedPath = try XCTUnwrap(pages.copiedPaths.last)
        let createdFolder = URL(fileURLWithPath: copiedPath).deletingLastPathComponent()
        XCTAssertFalse(fileManager.fileExists(atPath: staleTrial.path), "trial folder older than 1 hour must be swept")
        XCTAssertTrue(fileManager.fileExists(atPath: freshTrial.path), "recent trial folder must be preserved")
        XCTAssertTrue(fileManager.fileExists(atPath: unrelatedOld.path), "unrelated folder must be preserved")
        XCTAssertTrue(fileManager.fileExists(atPath: copiedPath), "new trial copy must exist")
        created.done()
        await drain(host)
        XCTAssertFalse(fileManager.fileExists(atPath: createdFolder.path), "done() must remove the created trial folder")

        // 2. Directory creation failure returns nil cleanly without invoking lender.copy.
        pages.resetCopiedPaths()
        let blockingFile = sandbox.appendingPathComponent("not-a-directory")
        try Data("block".utf8).write(to: blockingFile)
        let failedCreate = await host.trial(in: blockingFile)
        XCTAssertNil(failedCreate, "trial(in:) must return nil when createDirectory fails")
        XCTAssertTrue(pages.copiedPaths.isEmpty, "lender.copy must not run when createDirectory fails")

        // 3. Cancellation before trial starts returns nil without creating any trial folder or copying.
        pages.resetCopiedPaths()
        let preCancelDir = sandbox.appendingPathComponent("pre-cancel", isDirectory: true)
        try fileManager.createDirectory(at: preCancelDir, withIntermediateDirectories: true)
        let startGate = AppHost.OneShotWaiter<Void>()
        let preCancelledTask = Task<Bool, Never> { @MainActor in
            await startGate.wait(cancellingWith: ())
            return await host.trial(in: preCancelDir) != nil
        }
        preCancelledTask.cancel()
        startGate.resolve(())
        let preCancelledCreated = await preCancelledTask.value
        XCTAssertFalse(preCancelledCreated, "cancelled task must not create a trial")
        XCTAssertTrue(pages.copiedPaths.isEmpty, "cancelled task must not invoke lender.copy")
        let preCancelEntries = try fileManager.contentsOfDirectory(atPath: preCancelDir.path)
        XCTAssertEqual(preCancelEntries, [], "cancelled task must not leave trial folders behind")

        // 4. Cancellation during lender.copy returns nil and cleans up the created trial folder.
        pages.resetCopiedPaths()
        let copyCancelDir = sandbox.appendingPathComponent("copy-cancel", isDirectory: true)
        try fileManager.createDirectory(at: copyCancelDir, withIntermediateDirectories: true)
        let copyEntered = AppHost.OneShotWaiter<Void>()
        let releaseCopy = DispatchSemaphore(value: 0)
        pages.setOnCopy { path in
            copyEntered.resolve(())
            _ = releaseCopy.wait(timeout: .now() + 5)
            return (try? Data("trial-copy".utf8).write(to: URL(fileURLWithPath: path))) != nil
        }
        let inFlightTask = Task<Bool, Never> { @MainActor in
            await host.trial(in: copyCancelDir) != nil
        }
        await copyEntered.wait(cancellingWith: ())
        inFlightTask.cancel()
        releaseCopy.signal()
        let inFlightCreated = await inFlightTask.value
        XCTAssertFalse(inFlightCreated, "trial(in:) cancelled during lender.copy must return nil")
        let copyCancelEntries = try fileManager.contentsOfDirectory(atPath: copyCancelDir.path)
        XCTAssertEqual(copyCancelEntries, [], "trial(in:) cancelled during lender.copy must clean up its folder before returning")

        // 5. lender.copy failure returns nil and removes the created trial folder.
        pages.resetCopiedPaths()
        let copyFailDir = sandbox.appendingPathComponent("copy-fail", isDirectory: true)
        try fileManager.createDirectory(at: copyFailDir, withIntermediateDirectories: true)
        pages.setOnCopy { _ in false }
        let failedCopy = await host.trial(in: copyFailDir)
        XCTAssertNil(failedCopy, "trial(in:) must return nil when lender.copy returns false")
        XCTAssertEqual(pages.copiedPaths.count, 1)
        let copyFailEntries = try fileManager.contentsOfDirectory(atPath: copyFailDir.path)
        XCTAssertEqual(copyFailEntries, [], "trial(in:) must clean up its folder when lender.copy fails")
    }
}
