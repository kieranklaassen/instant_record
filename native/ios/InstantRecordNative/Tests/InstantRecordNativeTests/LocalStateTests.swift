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
        nonisolated(unsafe) let backgroundHost = host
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
}
