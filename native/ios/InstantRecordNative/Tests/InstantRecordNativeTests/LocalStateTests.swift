import Combine
import os
import SwiftUI
import XCTest
@testable import InstantRecordNative

final class LocalStateTests: XCTestCase {
    private let engine = FakeEngine()
    private lazy var host = AppHost(engine: engine, root: Route("mailbox"), store: { _ in AppHost.Store(database: "", endpoint: "") },
                                    exchange: { _ in "200\n" }, clock: ManualClock(), reachability: ManualReachability())
    private var route: Route { host.root }

    private func node(_ kind: String, action: String = "", text: String = "", _ props: [String: String] = [:]) -> Node {
        Node(kind: kind, id: "", text: text, action: action, params: [:], args: [:], props: props, children: [])
    }

    private func declare(_ text: String) { host.locals.declare(node("screen", ["local": text]), on: route) }

    func testALocalActionWritesAndNeverAsksRuby() {
        declare("tab 0\nopen false")
        host.perform("local:set tab two words", on: route)
        host.perform("local:toggle open", on: route)
        host.settle()

        XCTAssertEqual(["two words", "true"], ["tab", "open"].map { host.local($0, on: route) })
        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("action") })
    }

    func testACarouselStaysAtItsPageWhenOthersComeAndGo() {
        func page(_ was: Int, _ before: [String], _ now: Int, _ after: [String]) -> Int? { Carousel.page(.init(page: was, keys: before), .init(page: now, keys: after)) }
        XCTAssertEqual([3, 1, 0, 1], [page(2, ["a", "b", "c"], 2, ["x", "a", "b", "c"]), page(2, ["a", "b", "c"], 2, ["a", "c"]), page(0, ["a"], 0, ["a"]), page(2, ["a", "b", "c"], 2, ["a", "b"])])
        XCTAssertEqual(0, page(2, ["a", "b", "c"], 0, ["x", "a", "b", "c"]), "Ruby's word at the same time")
    }

    func testAPlaceIsZoomedIntoOnlyWhileARowOfItIsOnShow() {
        let zooms = Zooms(), place = Route("mail")
        zooms.came(place)
        zooms.came(place)
        zooms.went(place)
        XCTAssertTrue(zooms.contains(place))
        zooms.went(place)
        zooms.went(place)
        XCTAssertFalse(zooms.contains(place))
    }

    func testAStepStaysInItsBounds() {
        declare("page 1")
        for (action, page) in [("local:step page 1 0 2", "2"), ("local:step page 1 0 2", "2"), ("local:step page -5 0 2", "0"), ("local:step page 0.5 0 2", "0.5")] {
            host.perform(action, on: route)
            XCTAssertEqual(page, host.local("page", on: route))
        }
    }

    func testStepFallsBackToLowerBoundForNonFiniteValues() throws {
        let step = try XCTUnwrap(LocalWrite("local:step page 1 0 4"))
        for bad in ["nan", "inf", "-inf", "+infinity", "abc", ""] {
            XCTAssertEqual("1", step.after(bad), bad)
        }
        let down = try XCTUnwrap(LocalWrite("local:step page -1 2 5"))
        for bad in ["nan", "inf", "-inf"] {
            XCTAssertEqual("2", down.after(bad), bad)
        }
    }

    func testWhatIsNoWriteChangesNothing() {
        declare("page 1")
        for action in ["local:", "local:set", "local:step page 1", "local:step page x 0 2", "local:step page 1 2 0", "local:step page 1 0 2 extra", "local:step page inf 0 2", "local:spin page"] {
            XCTAssertNil(LocalWrite(action))
            host.perform(action, on: route)
        }
        host.settle()
        XCTAssertEqual("1", host.local("page", on: route))
        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("action") })
    }

    func testCarouselPeekAndHeightRejectNonFiniteAndNegativeValues() {
        XCTAssertEqual(16, Carousel.peek("16"))
        XCTAssertEqual(12.5, Carousel.peek("12.5"))
        XCTAssertEqual(0, Carousel.peek("0"))
        for bad in ["-10", "inf", "+inf", "-inf", "+infinity", "nan", "", "abc"] {
            XCTAssertEqual(0, Carousel.peek(bad), bad)
        }

        XCTAssertEqual(100, Carousel.height("100"))
        for bad in ["0", "-5", "inf", "-inf", "nan", "", "abc"] {
            XCTAssertNil(Carousel.height(bad), bad)
        }
    }

    func testDotsAccessibilityValueHandlesEmptyAndClampedPages() {
        XCTAssertEqual("0 of 0", LocalElementView.dotsValue(page: 0, count: 0))
        XCTAssertEqual("0 of 0", LocalElementView.dotsValue(page: 2, count: 0))
        XCTAssertEqual("0 of 0", LocalElementView.dotsValue(page: 0, count: -3))
        XCTAssertEqual("1 of 3", LocalElementView.dotsValue(page: 0, count: 3))
        XCTAssertEqual("3 of 3", LocalElementView.dotsValue(page: 2, count: 3))
        XCTAssertEqual("3 of 3", LocalElementView.dotsValue(page: 10, count: 3))
        XCTAssertEqual("1 of 3", LocalElementView.dotsValue(page: -1, count: 3))
        XCTAssertEqual("50 of 50", LocalElementView.dotsValue(page: 60, count: 100))
    }

    func testRubysNewWordWinsAndItsOldOneDoesNot() {
        declare("tab 0")
        host.perform("local:set tab 3", on: route)
        declare("tab 0")
        XCTAssertEqual("3", host.local("tab", on: route))
        declare("tab 1")
        XCTAssertEqual("1", host.local("tab", on: route))
    }

    func testLocalsReachPerformUnderWhatIsTyped() {
        declare("tab 2\nbody ")
        host.typed[route] = ["body": "hello"]
        host.perform("send", on: route)
        host.settle()

        XCTAssertEqual(["action mailbox  send  values body=hello,tab=2"], engine.calls.filter { $0.hasPrefix("action") })
    }

    func testAControlThatIsALocalLastsAndOneWithAnActionIsRubys() {
        declare("open false\nseen false")
        let local = node("toggle", ["name": "open", "value": "false"]), rubys = node("toggle", action: "seen", ["name": "seen", "value": "false"])
        host.hold("true", local, on: route)
        host.hold("true", rubys, on: route)

        XCTAssertEqual(["true", "true"], [host.held(local, on: route, usual: "false"), host.held(rubys, on: route, usual: "false")])
        XCTAssertEqual(["seen": "true"], host.typed[route])
        host.typed[route] = nil
        XCTAssertEqual(["true", "false"], [host.held(local, on: route, usual: "false"), host.held(rubys, on: route, usual: "false")])
    }

    func testATextsLengthFollowsWhatIsTypedAndIsForgottenWithIt() {
        declare("body ")
        let count = node("local-text", ["name": "body", "shows": "left", "limit": "10"])
        host.typed[route] = ["body": "héllo👩‍👩‍👧"]
        XCTAssertEqual("4", LocalElementView.said(count, host.local("body", on: route)))
        host.typed[route] = nil
        XCTAssertEqual("10", LocalElementView.said(count, host.local("body", on: route)))
        XCTAssertEqual(["3", "abc"], [LocalElementView.said(node("local-text", ["shows": "length"]), "abc"), LocalElementView.said(node("local-text"), "abc")])
    }

    func testAFieldKeepsWhatRubyGaveItAndIsWrittenOver() {
        declare("note ")
        let field = node("field", text: "Saved", ["name": "note"])
        XCTAssertNil(host.typed[route]?["note"], "the field shows \(field.text)")
        host.typed[route] = ["note": "half a reply"]
        host.perform("local:set note ", on: route)
        XCTAssertEqual(["note": ""], host.typed[route])
        XCTAssertEqual("", host.local("note", on: route))
    }

    func testALocalNobodyDeclaredIsToldOnceItIsWritten() {
        XCTAssertEqual("", host.local("read", on: route))
        host.write("2", to: "page", on: route)
        XCTAssertEqual(["page": "2"], host.locals.values(route))
    }

    func testWriteFromBackgroundThreadDoesNotDeadlockMainThread() {
        declare("page 1")
        let done = DispatchSemaphore(value: 0)
        let backgroundHost = host
        let targetRoute = route
        DispatchQueue.global(qos: .userInitiated).async {
            backgroundHost.write("2", to: "page", on: targetRoute)
            backgroundHost.perform("local:set page 3", on: targetRoute)
            done.signal()
        }
        XCTAssertEqual(done.wait(timeout: .now() + 2), .success, "write off main thread must never block on DispatchQueue.main.sync")
        XCTAssertEqual("3", host.local("page", on: route))
    }

    func testTheLastOfTwoDeclarationsStandsAndAnOldOneIsForgotten() {
        declare("open false\nopen true")
        host.perform("local:set open maybe", on: route)
        declare("open false\nopen true")
        XCTAssertEqual("maybe", host.local("open", on: route))
        declare("")
        XCTAssertFalse(host.locals.declares("open", on: route))
        declare("open true")
        XCTAssertEqual("true", host.local("open", on: route))
    }

    func testAScreenThatIsGoneIsForgotten() {
        let other = Route("thread"), kept = Route("settings")
        declare("tab 1")
        host.locals.of(other).declare("tab 5")
        host.locals.of(kept).declare("tab 9")
        host.locals.forget(except: [route, kept, route])
        XCTAssertEqual(["1", "", "9"], [host.local("tab", on: route), host.local("tab", on: other), host.local("tab", on: kept)])
    }

    @MainActor
    func testEveryLocalElementDraws() throws {
        declare("page 0")
        for (kind, props) in [
            ("local-text", ["name": "page"]),
            ("dots", ["name": "page", "count": "3"]),
            ("dots", ["name": "page", "count": "0"]),
            ("carousel", ["name": "page", "height": "100"]),
            ("carousel", ["name": "page", "peek": "inf", "height": "inf"]),
        ] {
            let one = Node(kind: kind, id: "", text: "", action: "", params: [:], args: [:], props: props, children: [node("text", text: "One")])
            XCTAssertNotNil(ImageRenderer(content: NodeView(node: one, route: route, host: host).frame(width: 300, height: 100)).cgImage, kind)
        }
    }

    func testDeclarationAndStepFormattingMatchModifiedParseAndElementViewWritten() throws {
        let raw = "tab 0\nlabel hello world\nempty\n\ntab 2\nflag true"
        let parsed = Modified.parse(raw)
        XCTAssertEqual(parsed.map(\.name), ["tab", "label", "empty", "tab", "flag"])
        XCTAssertEqual(parsed.map(\.value), ["0", "hello world", "", "2", "true"])

        declare(raw)
        XCTAssertEqual(host.local("tab", on: route), "2")
        XCTAssertEqual(host.local("label", on: route), "hello world")
        XCTAssertEqual(host.local("empty", on: route), "")
        XCTAssertEqual(host.local("flag", on: route), "true")
        XCTAssertTrue(host.locals.declares("empty", on: route))

        let stepInt = try XCTUnwrap(LocalWrite("local:step count 1 -10 10"))
        XCTAssertEqual(stepInt.after("-1"), "0")
        XCTAssertEqual(stepInt.after("-1"), ElementView.written(0))
        XCTAssertEqual(stepInt.after("2"), "3")
        XCTAssertEqual(stepInt.after("2"), ElementView.written(3))

        let stepFrac = try XCTUnwrap(LocalWrite("local:step count 0.25 0 2"))
        XCTAssertEqual(stepFrac.after("1"), "1.25")
        XCTAssertEqual(stepFrac.after("1"), ElementView.written(1.25))
        XCTAssertEqual(stepFrac.after("1.75"), "2")
        XCTAssertEqual(stepFrac.after("1.75"), ElementView.written(2))

        let stepLarge = try XCTUnwrap(LocalWrite("local:step big 1 0 1e16"))
        XCTAssertEqual(stepLarge.after("1e15"), "1000000000000001.0")
        XCTAssertEqual(stepLarge.after("1e15"), ElementView.written(1e15 + 1))
    }

    func testOffMainWriteUpdatesTypedAndNotifiesObservationOnMainThread() {
        declare("note initial")
        host.typed[route] = ["note": "draft"]
        let box = host.locals.of(route).box("note")

        let observedOnMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let observed = expectation(description: "box observation fires on main")
        withObservationTracking {
            _ = box.value
        } onChange: {
            observedOnMain.withLock { $0 = Thread.isMainThread }
            observed.fulfill()
        }

        let bgDone = DispatchSemaphore(value: 0)
        let bgHost = host
        let targetRoute = route
        DispatchQueue.global(qos: .userInitiated).async {
            bgHost.write("updated", to: "note", on: targetRoute)
            bgDone.signal()
        }
        XCTAssertEqual(bgDone.wait(timeout: .now() + 2), .success, "background write with typed value must not deadlock main")

        wait(for: [observed], timeout: 2)
        XCTAssertEqual(observedOnMain.withLock { $0 }, true, "@Observable notification from off-main write must marshal to main")

        let drained = expectation(description: "main typed update drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)

        XCTAssertEqual(host.typed[route]?["note"], "updated")
        XCTAssertEqual(host.local("note", on: route), "updated")
    }

    func testConcurrentBackgroundWritesAndMainReadsAndDeclarationsAreRaceFree() {
        declare("counter 0\nmode idle")
        let targetRoute = route
        let concurrentHost = host
        let group = DispatchGroup()

        for worker in 0..<4 {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                for step in 0..<100 {
                    concurrentHost.write("\(worker)-\(step)", to: "counter", on: targetRoute)
                    concurrentHost.perform("local:set mode w\(worker)_\(step)", on: targetRoute)
                    _ = concurrentHost.local("counter", on: targetRoute)
                    _ = concurrentHost.locals.values(targetRoute)
                }
                group.leave()
            }
        }

        for round in 0..<100 {
            declare("counter 0\nround \(round)")
            _ = host.local("counter", on: targetRoute)
            _ = host.local("mode", on: targetRoute)
            _ = host.locals.values(targetRoute)
            RunLoop.main.run(until: Date().addingTimeInterval(0.0005))
        }

        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        let drained = expectation(description: "main notifications drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)

        XCTAssertFalse(host.local("counter", on: targetRoute).isEmpty)
        XCTAssertFalse(host.local("mode", on: targetRoute).isEmpty)
    }

    func testSequentialOffMainUpdatesDoNotClobberEachOtherBeforeMainDrains() {
        declare("note initial")
        host.typed[route] = ["note": "draft"]
        let firstControl = node("toggle", action: "first", ["name": "first", "value": "false"])
        let secondControl = node("toggle", action: "second", ["name": "second", "value": "false"])

        let bgDone = DispatchSemaphore(value: 0)
        let bgHost = host
        let targetRoute = route
        let snapshotChecks = OSAllocatedUnfairLock<[(String?, String?, String?)]>(initialState: [])
        let bgObserved = OSAllocatedUnfairLock<(String?, String?, String?)>(initialState: (nil, nil, nil))

        let cancellable = host.$typed.dropFirst().sink { _ in
            snapshotChecks.withLock {
                $0.append((
                    bgHost.typedValue("first", on: targetRoute),
                    bgHost.typedValue("second", on: targetRoute),
                    bgHost.typedValue("note", on: targetRoute)
                ))
            }
        }
        defer { cancellable.cancel() }

        // Main is blocked on bgDone, so none of the queued main-thread flushes can drain yet.
        DispatchQueue.global(qos: .userInitiated).async {
            bgHost.hold("one", firstControl, on: targetRoute)
            bgHost.hold("two", secondControl, on: targetRoute)
            bgHost.write("written", to: "note", on: targetRoute)
            bgObserved.withLock {
                $0 = (
                    bgHost.typedValue("first", on: targetRoute),
                    bgHost.typedValue("second", on: targetRoute),
                    bgHost.typedValue("note", on: targetRoute)
                )
            }
            bgDone.signal()
        }
        XCTAssertEqual(bgDone.wait(timeout: .now() + 2), .success)

        let immediate = bgObserved.withLock { $0 }
        XCTAssertEqual(immediate.0, "one")
        XCTAssertEqual(immediate.1, "two")
        XCTAssertEqual(immediate.2, "written")

        let drained = expectation(description: "all sequential off-main typed updates drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)

        let duringDrain = snapshotChecks.withLock { $0 }
        XCTAssertFalse(duringDrain.isEmpty, "expected typed to publish updates during drain")
        for (first, second, note) in duringDrain {
            XCTAssertEqual(first, "one", "earlier main flush must not clobber pending off-main snapshot")
            XCTAssertEqual(second, "two", "earlier main flush must not clobber pending off-main snapshot")
            XCTAssertEqual(note, "written", "earlier main flush must not clobber pending off-main snapshot")
        }

        XCTAssertEqual(host.typed[route], ["note": "written", "first": "one", "second": "two"])
        XCTAssertEqual(host.typedValue("first", on: route), "one")
        XCTAssertEqual(host.typedValue("second", on: route), "two")
        XCTAssertEqual(host.typedValue("note", on: route), "written")
        XCTAssertEqual(host.local("note", on: route), "written")
    }

    func testOffMainWriteAndHoldLoseToNewerMainThreadEditWithoutDesync() {
        declare("note initial\ntitle start\nshared 0")
        host.typed[route] = ["note": "draft", "title": "start", "shared": "0"]
        let control = node("toggle", action: "seen", ["name": "seen", "value": "false"])

        let bgDone = DispatchSemaphore(value: 0)
        let bgHost = host
        let targetRoute = route

        // Enqueue off-main write + hold while main is blocked so their async flushes sit pending.
        DispatchQueue.global(qos: .userInitiated).async {
            bgHost.write("from-bg", to: "note", on: targetRoute)
            bgHost.hold("bg-seen", control, on: targetRoute)
            bgHost.write("bg-title", to: "title", on: targetRoute)
            bgDone.signal()
        }
        XCTAssertEqual(bgDone.wait(timeout: .now() + 2), .success)

        // Newer main-thread edits arrive before the pending off-main async blocks drain.
        host.typed[route, default: [:]]["note"] = "from-main"
        host.typed[route, default: [:]]["seen"] = "main-seen"
        host.write("main-title", to: "title", on: route)

        let drained = expectation(description: "stale off-main flushes drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)

        XCTAssertEqual(host.typed[route]?["note"], "from-main")
        XCTAssertEqual(host.typedValue("note", on: route), "from-main")
        XCTAssertEqual(host.local("note", on: route), "from-main")
        XCTAssertEqual(host.typed[route]?["seen"], "main-seen")
        XCTAssertEqual(host.typedValue("seen", on: route), "main-seen")
        XCTAssertEqual(host.typed[route]?["title"], "main-title")
        XCTAssertEqual(host.typedValue("title", on: route), "main-title")
        XCTAssertEqual(host.local("title", on: route), "main-title")
        XCTAssertEqual(host.locals.values(route)["title"], "main-title", "typed and locals must stay in sync")

        // Concurrent off-main writes to the same key must converge to the exact same value in locals, snapshot, and typed.
        let group = DispatchGroup()
        for worker in 0..<4 {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                for step in 0..<50 {
                    bgHost.write("w\(worker)-\(step)", to: "shared", on: targetRoute)
                }
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)

        let concurrentDrained = expectation(description: "concurrent off-main writes drained")
        DispatchQueue.main.async { concurrentDrained.fulfill() }
        wait(for: [concurrentDrained], timeout: 2)

        let finalTyped = host.typed[route]?["shared"]
        let finalSnapshot = host.typedValue("shared", on: route)
        let finalLocal = host.locals.values(route)["shared"]
        XCTAssertNotNil(finalTyped)
        XCTAssertEqual(finalTyped, finalSnapshot)
        XCTAssertEqual(finalTyped, finalLocal, "concurrent off-main writes must never desync typed and locals")
    }

    func testOffMainHoldDoesNotResurrectClearedOrResetTypedState() {
        let control = node("toggle", action: "seen", ["name": "seen", "value": "false"])
        let bgHost = host
        let targetRoute = route

        // Case 1: Empty-to-empty full reset (`typed = [:]`, as in account switches) invalidates pending off-main hold.
        host.typed = [:]
        let resetDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            bgHost.hold("true", control, on: targetRoute)
            resetDone.signal()
        }
        XCTAssertEqual(resetDone.wait(timeout: .now() + 2), .success)
        host.typed = [:]

        let drainedReset = expectation(description: "reset hold drained")
        DispatchQueue.main.async { drainedReset.fulfill() }
        wait(for: [drainedReset], timeout: 2)

        XCTAssertTrue(host.typed.isEmpty, "delayed off-main hold must not resurrect reset typed dictionary")
        XCTAssertNil(host.typedValue("seen", on: route))
        XCTAssertEqual(host.held(control, on: route, usual: "false"), "false")

        // Case 2: Route-level clear (`typed[route] = nil`) invalidates pending off-main hold on that route.
        host.typed[route] = ["other": "draft"]
        let clearDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            bgHost.hold("true", control, on: targetRoute)
            clearDone.signal()
        }
        XCTAssertEqual(clearDone.wait(timeout: .now() + 2), .success)
        host.typed[route] = nil

        let drainedClear = expectation(description: "clear hold drained")
        DispatchQueue.main.async { drainedClear.fulfill() }
        wait(for: [drainedClear], timeout: 2)

        XCTAssertNil(host.typed[route], "delayed off-main hold must not resurrect cleared route")
        XCTAssertNil(host.typedValue("seen", on: route))

        // Case 3: Route dismissal via `path` / `show()` prunes pending off-main hold for the dismissed route.
        let detail = Route("detail")
        host.path = [detail]
        host.settle()
        let dismissDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            bgHost.hold("true", control, on: detail)
            dismissDone.signal()
        }
        XCTAssertEqual(dismissDone.wait(timeout: .now() + 2), .success)
        host.path = []

        let drainedDismiss = expectation(description: "dismissed route hold drained")
        DispatchQueue.main.async { drainedDismiss.fulfill() }
        wait(for: [drainedDismiss], timeout: 2)

        XCTAssertNil(host.typed[detail], "delayed off-main hold must not resurrect dismissed route")
        XCTAssertNil(host.typedValue("seen", on: detail))
    }

    func testUnrelatedMainRemovalsAndNoOpWritesPreservePendingOffMainUpdates() {
        let routeA = Route("routeA")
        let routeB = Route("routeB")
        host.locals.declare(Node(kind: "page", id: "", text: "", action: "", params: [:], args: [:], props: ["locals": "note initial"], children: []), on: routeB)
        host.typed[routeA] = ["a": "1", "drop": "2"]
        host.typed[routeB] = ["note": "initial"]
        let control = node("toggle", action: "seen", ["name": "seen", "value": "false"])

        let bgHost = host
        let bgDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            bgHost.write("from-bg", to: "note", on: routeB)
            bgHost.hold("true", control, on: routeB)
            bgDone.signal()
        }
        XCTAssertEqual(bgDone.wait(timeout: .now() + 2), .success)

        // Perform a non-empty no-op write, an unrelated key removal, and an unrelated route clear on main
        // before routeB's pending off-main flushes drain.
        host.typed[routeA]?["a"] = "1"
        host.typed[routeA]?["drop"] = nil
        host.typed[routeA] = nil

        // Snapshot for routeB must stay intact even before main drains.
        XCTAssertEqual(host.typedValue("note", on: routeB), "from-bg")
        XCTAssertEqual(host.typedValue("seen", on: routeB), "true")

        let drained = expectation(description: "routeB off-main flushes drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)

        XCTAssertNil(host.typed[routeA])
        XCTAssertEqual(host.typed[routeB]?["note"], "from-bg", "unrelated route clear must not desync LocalState and typed on routeB")
        XCTAssertEqual(host.typed[routeB]?["seen"], "true", "unrelated route clear must not drop pending off-main hold on routeB")
        XCTAssertEqual(host.local("note", on: routeB), "from-bg")
        XCTAssertEqual(host.locals.values(routeB)["note"], "from-bg")
        XCTAssertEqual(host.held(control, on: routeB, usual: "false"), "true")
    }

    func testOffMainLocalReadDoesNotAllocateStateOrBoxAndReturnsLiveValues() throws {
        func statesMap() throws -> [Route: LocalState] {
            try XCTUnwrap(Mirror(reflecting: host.locals).children.first { $0.label == "states" }?.value as? [Route: LocalState])
        }
        func boxesMap(for state: LocalState) throws -> [String: LocalState.Box] {
            try XCTUnwrap(Mirror(reflecting: state).children.first { $0.label == "boxes" }?.value as? [String: LocalState.Box])
        }

        let unknownRoute = Route("unallocated")
        let knownRoute = Route("known")
        host.locals.declare(node("screen", ["local": "tab 1"]), on: knownRoute)
        host.typed[knownRoute] = ["draft": "typing"]

        let bgHost = host
        let done = DispatchSemaphore(value: 0)
        let observed = OSAllocatedUnfairLock<(String, String, String, String)>(initialState: ("", "", "", ""))
        DispatchQueue.global(qos: .userInitiated).async {
            let fromUnknown = bgHost.local("ghost", on: unknownRoute)
            let missingOnKnown = bgHost.local("ghost", on: knownRoute)
            let declaredOnKnown = bgHost.local("tab", on: knownRoute)
            let typedOnKnown = bgHost.local("draft", on: knownRoute)
            observed.withLock { $0 = (fromUnknown, missingOnKnown, declaredOnKnown, typedOnKnown) }
            done.signal()
        }
        XCTAssertEqual(done.wait(timeout: .now() + 2), .success)

        let values = observed.withLock { $0 }
        XCTAssertEqual(values.0, "")
        XCTAssertEqual(values.1, "")
        XCTAssertEqual(values.2, "1")
        XCTAssertEqual(values.3, "typing")

        let states = try statesMap()
        XCTAssertNil(states[unknownRoute], "off-main local() must not allocate a LocalState for an unknown route")
        let knownState = try XCTUnwrap(states[knownRoute])
        let boxes = try boxesMap(for: knownState)
        XCTAssertNil(boxes["ghost"], "off-main local() must not allocate a Box for a missing key")
    }

    func testOffMainHeldReadDoesNotAllocateAndReturnsLiveOrUsualValues() throws {
        func statesMap() throws -> [Route: LocalState] {
            try XCTUnwrap(Mirror(reflecting: host.locals).children.first { $0.label == "states" }?.value as? [Route: LocalState])
        }
        func boxesMap(for state: LocalState) throws -> [String: LocalState.Box] {
            try XCTUnwrap(Mirror(reflecting: state).children.first { $0.label == "boxes" }?.value as? [String: LocalState.Box])
        }

        let unknownRoute = Route("held-unknown")
        let knownRoute = Route("held-known")
        let forgottenRoute = Route("held-forgotten")
        host.locals.declare(node("screen", ["local": "open false\ntab 1\nactioned yes"]), on: knownRoute)
        host.write("3", to: "tab", on: knownRoute)
        host.locals.declare(node("screen", ["local": "open true"]), on: forgottenRoute)
        host.locals.forget(forgottenRoute)

        let openControl = node("toggle", ["name": "open", "value": "fallback"])
        let tabControl = node("toggle", ["name": "tab", "value": "fallback"])
        let ghostControl = node("toggle", ["name": "ghost", "value": "fallback"])
        let actionControl = node("toggle", action: "save", ["name": "actioned", "value": "fallback"])

        let bgHost = host
        let done = DispatchSemaphore(value: 0)
        let observed = OSAllocatedUnfairLock<[String]>(initialState: [])
        DispatchQueue.global(qos: .userInitiated).async {
            let results = [
                bgHost.held(openControl, on: unknownRoute, usual: "fallback"),
                bgHost.held(openControl, on: forgottenRoute, usual: "fallback"),
                bgHost.held(ghostControl, on: knownRoute, usual: "fallback"),
                bgHost.held(openControl, on: knownRoute, usual: "fallback"),
                bgHost.held(tabControl, on: knownRoute, usual: "fallback"),
                bgHost.held(actionControl, on: knownRoute, usual: "fallback"),
            ]
            observed.withLock { $0 = results }
            done.signal()
        }
        XCTAssertEqual(done.wait(timeout: .now() + 2), .success)

        XCTAssertEqual(
            observed.withLock { $0 },
            ["fallback", "fallback", "fallback", "false", "3", "fallback"]
        )

        let states = try statesMap()
        XCTAssertNil(states[unknownRoute], "off-main held() must not allocate LocalState for an unknown route")
        XCTAssertNil(states[forgottenRoute], "off-main held() must not resurrect LocalState for a forgotten route")
        let knownState = try XCTUnwrap(states[knownRoute])
        let boxes = try boxesMap(for: knownState)
        XCTAssertNil(boxes["ghost"], "off-main held() must not allocate a Box for an undeclared key")
        XCTAssertNotNil(boxes["tab"])

        host.typed[knownRoute] = ["open": "typed-true"]
        let typedDone = DispatchSemaphore(value: 0)
        let typedRead = OSAllocatedUnfairLock<String>(initialState: "")
        DispatchQueue.global(qos: .userInitiated).async {
            typedRead.withLock { $0 = bgHost.held(openControl, on: knownRoute, usual: "fallback") }
            typedDone.signal()
        }
        XCTAssertEqual(typedDone.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(typedRead.withLock { $0 }, "typed-true")
        host.typed[knownRoute] = nil

        let tracked = expectation(description: "main-thread held() tracks Box mutations")
        withObservationTracking {
            XCTAssertEqual(host.held(openControl, on: knownRoute, usual: "fallback"), "false")
        } onChange: {
            tracked.fulfill()
        }
        host.write("true", to: "open", on: knownRoute)
        wait(for: [tracked], timeout: 2)
        XCTAssertEqual(host.held(openControl, on: knownRoute, usual: "fallback"), "true")

        let racingRoute = Route("held-racing")
        let racingScreen = node("screen", ["local": "open declared"])
        let stopFlag = OSAllocatedUnfairLock<Bool>(initialState: false)
        let readCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let unexpected = OSAllocatedUnfairLock<[String]>(initialState: [])
        let started = DispatchGroup()
        let readers = DispatchGroup()
        for _ in 0..<2 {
            started.enter()
            readers.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                var signaled = false
                while !stopFlag.withLock({ $0 }) {
                    let value = bgHost.held(openControl, on: racingRoute, usual: "fallback")
                    readCount.withLock { $0 += 1 }
                    if !signaled {
                        signaled = true
                        started.leave()
                    }
                    if value != "declared" && value != "fallback" {
                        unexpected.withLock { $0.append(value) }
                    }
                }
                if !signaled { started.leave() }
                readers.leave()
            }
        }
        XCTAssertEqual(started.wait(timeout: .now() + 5), .success)
        for _ in 0..<400 {
            host.locals.declare(racingScreen, on: racingRoute)
            host.locals.forget(racingRoute)
        }
        stopFlag.withLock { $0 = true }
        XCTAssertEqual(readers.wait(timeout: .now() + 5), .success)
        XCTAssertGreaterThan(readCount.withLock { $0 }, 0)
        XCTAssertEqual(unexpected.withLock { $0 }, [], "off-main held() racing with forget() must only return declared value or usual")
        XCTAssertNil(try statesMap()[racingRoute], "off-main held() racing with forget() must not resurrect LocalState")

        // Re-declaring a key whose Box already exists from a prior undeclare must not expose the stale value.
        let redeclareRoute = Route("held-redeclare")
        let oldScreen = node("screen", ["local": "open stale"])
        let emptyScreen = node("screen", ["local": ""])
        let freshScreen = node("screen", ["local": "open fresh"])
        host.locals.declare(oldScreen, on: redeclareRoute)
        host.locals.declare(emptyScreen, on: redeclareRoute)

        let redeclareStop = OSAllocatedUnfairLock<Bool>(initialState: false)
        let redeclareReads = OSAllocatedUnfairLock<Int>(initialState: 0)
        let redeclareUnexpected = OSAllocatedUnfairLock<[String]>(initialState: [])
        let redeclareStarted = DispatchGroup()
        let redeclareReaders = DispatchGroup()
        for _ in 0..<2 {
            redeclareStarted.enter()
            redeclareReaders.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                var signaled = false
                while !redeclareStop.withLock({ $0 }) {
                    let value = bgHost.held(openControl, on: redeclareRoute, usual: "fallback")
                    redeclareReads.withLock { $0 += 1 }
                    if !signaled {
                        signaled = true
                        redeclareStarted.leave()
                    }
                    if value != "fresh" && value != "fallback" {
                        redeclareUnexpected.withLock { $0.append(value) }
                    }
                }
                if !signaled { redeclareStarted.leave() }
                redeclareReaders.leave()
            }
        }
        XCTAssertEqual(redeclareStarted.wait(timeout: .now() + 5), .success)
        for _ in 0..<400 {
            host.locals.declare(freshScreen, on: redeclareRoute)
            host.locals.declare(emptyScreen, on: redeclareRoute)
        }
        redeclareStop.withLock { $0 = true }
        XCTAssertEqual(redeclareReaders.wait(timeout: .now() + 5), .success)
        XCTAssertGreaterThan(redeclareReads.withLock { $0 }, 0)
        XCTAssertEqual(redeclareUnexpected.withLock { $0 }, [], "re-declaring an existing Box must not expose a stale undeclared value to off-main held()")
    }

    func testLocalStateValuesSnapshotDoesNotAllocateBoxesAndPreservesLifecycle() throws {
        func statesMap() throws -> [Route: LocalState] {
            try XCTUnwrap(Mirror(reflecting: host.locals).children.first { $0.label == "states" }?.value as? [Route: LocalState])
        }
        func boxesMap(for state: LocalState) throws -> [String: LocalState.Box] {
            try XCTUnwrap(Mirror(reflecting: state).children.first { $0.label == "boxes" }?.value as? [String: LocalState.Box])
        }

        let unknownRoute = Route("values-unknown")
        XCTAssertEqual(host.locals.values(unknownRoute), [:])
        XCTAssertNil(try statesMap()[unknownRoute], "Locals.values() must not allocate LocalState for an unknown route")

        let state = LocalState()
        state.declare("tab 1\nopen false\nempty ")
        let boxesBeforeValues = try boxesMap(for: state)
        XCTAssertEqual(Set(boxesBeforeValues.keys), ["tab", "open", "empty"], "declare() initializes boxes for declared locals")
        XCTAssertEqual(state.values, ["tab": "1", "open": "false", "empty": ""])
        let boxesAfterValues = try boxesMap(for: state)
        XCTAssertEqual(Set(boxesAfterValues.keys), Set(boxesBeforeValues.keys))
        for (key, beforeBox) in boxesBeforeValues {
            XCTAssertTrue(boxesAfterValues[key] === beforeBox, "reading LocalState.values must preserve existing Box identity for \(key)")
        }

        state.write("2", to: "tab")
        state.write("draft", to: "extra")
        let boxesBeforeWrittenValues = try boxesMap(for: state)
        XCTAssertEqual(state.values, ["tab": "2", "open": "false", "empty": "", "extra": "draft"])
        XCTAssertEqual(Set(try boxesMap(for: state).keys), Set(boxesBeforeWrittenValues.keys))

        state.declare("tab 1\nopen true\nempty ")
        XCTAssertEqual(state.values, ["tab": "2", "open": "true", "empty": "", "extra": "draft"])

        let openBox = state.box("open")
        XCTAssertEqual(openBox.value, "true")
        let observedDeclare = expectation(description: "subsequent declare notifies observed Box")
        withObservationTracking {
            _ = openBox.value
        } onChange: {
            observedDeclare.fulfill()
        }
        state.declare("tab 9\nopen false\nempty ")
        wait(for: [observedDeclare], timeout: 2)
        XCTAssertEqual(openBox.value, "false")
        XCTAssertEqual(state.values, ["tab": "9", "open": "false", "empty": "", "extra": "draft"])

        state.declare("")
        XCTAssertFalse(state.declares("tab"))
        XCTAssertNil(state.declaredValue("tab"), "declaredValue() must return nil after undeclaring even when a Box exists")
        XCTAssertNil(state.declaredValue("extra"), "declaredValue() must return nil for written-only locals")
        XCTAssertEqual(state.values, ["tab": "9", "extra": "draft"])

        let declaredOnly = LocalState()
        declaredOnly.declare("open false\nempty ")
        let declaredBoxesBefore = try boxesMap(for: declaredOnly)
        XCTAssertEqual(declaredOnly.declaredValue("open"), "false")
        XCTAssertEqual(declaredOnly.declaredValue("empty"), "")
        XCTAssertNil(declaredOnly.declaredValue("missing"))
        XCTAssertEqual(Set(try boxesMap(for: declaredOnly).keys), Set(declaredBoxesBefore.keys), "declaredValue() must not allocate new Box entries")

        declaredOnly.write("true", to: "open")
        XCTAssertEqual(declaredOnly.declaredValue("open"), "true")

        let directUnknown = Route("declared-value-unknown")
        XCTAssertNil(host.locals.declaredValue("open", on: directUnknown))
        XCTAssertNil(try statesMap()[directUnknown], "Locals.declaredValue() must not allocate LocalState for an unknown route")
    }
}
