import SwiftUI
import XCTest
@testable import InstantRecordNative

final class GestureTests: XCTestCase {
    private func touch(_ kind: String, _ props: [String: String] = [:], action: String = "archive_mail", label: String = "") -> Node {
        Node(kind: kind, id: "", text: label, action: action, params: [:], args: [:], props: props, children: [])
    }

    private lazy var both = [touch("swipe", ["edge": "leading", "threshold": "100"], action: "skip"), touch("swipe", ["edge": "trailing", "threshold": "100"], action: "keep")]

    private func swiped(_ x: Double, _ y: Double = 0, thrown: Double = 0, rightToLeft: Bool = false) -> String? {
        Touch.swipe(both, way: CGSize(width: x, height: y), thrown: CGSize(width: thrown, height: 0), rightToLeft: rightToLeft)?.action
    }

    func testACardLeavesByTheEdgeItIsCarriedBeyond() {
        XCTAssertEqual(["keep", "skip", nil, nil], [swiped(100), swiped(-140), swiped(99), swiped(0, 300)])
        XCTAssertEqual("skip", swiped(140, rightToLeft: true))
    }

    func testACardThatIsThrownLeavesSooner() {
        XCTAssertEqual(["keep", nil, nil], [swiped(40, thrown: 300), swiped(20, thrown: 300), swiped(40, thrown: -300)])
    }

    func testADragBelowItsThresholdSaysNothing() {
        let drag = touch("drag", ["axis": "horizontal", "threshold": "80"])
        XCTAssertNil(Touch.drag(drag, way: CGSize(width: 79, height: 400), rightToLeft: false))
        XCTAssertEqual(["x": "-80", "y": "0", "edge": "leading"], Touch.drag(drag, way: CGSize(width: -80, height: 40), rightToLeft: false))
        XCTAssertEqual("trailing", Touch.drag(drag, way: CGSize(width: -80, height: 40), rightToLeft: true)?["edge"])
        XCTAssertEqual(["x": "0", "y": "90.26", "edge": "bottom"], Touch.drag(touch("drag", ["axis": "vertical"]), way: CGSize(width: 5, height: 90.256), rightToLeft: false))
        XCTAssertEqual("top", Touch.drag(touch("drag", ["axis": "any"]), way: CGSize(width: 50, height: -60), rightToLeft: false)?["edge"])
    }

    func testAPinchStaysBetweenItsBounds() {
        XCTAssertEqual([0.5, 4, 1.5], [0.1, 9, 1.5].map { Touch.scale(touch("pinch"), $0) })
        XCTAssertEqual(2, Touch.scale(touch("pinch", ["least": "2", "most": "1"]), 5), "bounds the wrong way round do not stop the app")
    }

    func testEveryGestureHasAnActionToAskFor() {
        XCTAssertEqual(["Archive mail", "Keep it"], [Touch.label(touch("hold")), Touch.label(touch("hold", label: "Keep it"))])
        XCTAssertEqual(["Archive mail left", "Archive mail right"], Touch.accessible([touch("drag", ["axis": "horizontal"])]).map(\.label))
        XCTAssertEqual(4, Touch.accessible([touch("drag", ["axis": "any"])]).count)
        XCTAssertEqual(["Skip", "Keep"], Touch.accessible(both).map(\.label))
        XCTAssertEqual(["90", "-90"], Touch.accessible([touch("turn")]).map { $0.values["degrees"] })
        XCTAssertEqual([1, 1, 1], ["hold", "taps", "pull"].map { Touch.accessible([touch($0)]).count })
        // What the action says is what the drag would have.
        let drag = touch("drag", ["axis": "vertical", "threshold": "80"])
        XCTAssertEqual(Touch.drag(drag, way: CGSize(width: 0, height: -80), rightToLeft: false), Touch.accessible([drag])[0].values)
    }

    func testAGestureLineIsReadAndAnotherIsNone() {
        let line = #"{"kind":"swipe","id":"","text":"","action":"keep","params":{},"args":{"id":"a\"1"},"props":{"edge":"leading"},"children":[]}"#
        XCTAssertEqual("a\"1", Touch.read(line)?.args["id"])
        XCTAssertEqual(Touch.read(line), Touch.read(line))
        XCTAssertNil(Touch.read("{}"))
    }

    func testRightToLeftAnActionSaysWhatTheDragWould() {
        let drag = touch("drag", ["axis": "horizontal", "threshold": "80"])
        for (at, x) in [(0, -80.0), (1, 80.0)] {
            XCTAssertEqual(Touch.drag(drag, way: CGSize(width: x, height: 0), rightToLeft: true), Touch.accessible([drag], rightToLeft: true)[at].values)
        }
    }

    @MainActor
    func testACardThatLeavesIsTakenForAnotherOnlyWhenItIs() {
        func card(_ text: String, _ args: String) -> Node {
            let line = #"{"kind":"swipe","id":"","text":"","action":"keep","params":{},"args":{\#(args)},"props":{"edge":"leading"},"children":[]}"#
            return Node(kind: "card", id: "", text: text, action: "", params: [:], args: [:], props: ["with": "gesture \(line)"], children: [])
        }
        XCTAssertFalse(Dragged.another(card("a", #""id":"1""#), card("b", #""id":"1""#), told: true), "a word changed by a sync")
        XCTAssertTrue(Dragged.another(card("a", #""id":"1""#), card("a", #""id":"2""#), told: false))
        XCTAssertFalse(Dragged.another(card("a", ""), card("b", ""), told: false))
        XCTAssertTrue(Dragged.another(card("a", ""), card("b", ""), told: true))
    }

    @MainActor
    func testAnOrderUnderAFingerKeepsUpWithWhatThereIs() {
        XCTAssertEqual(["c", "a", "d"], DragOrder.kept(["c", "b", "a"], of: ["a", "c", "d"]))
    }

    @MainActor
    func testWhatVoiceOverWorksIsNotReadAsOne() {
        func card(_ kind: String) -> Node { Node(kind: "card", id: "", text: "", action: "", params: [:], args: [:], props: [:], children: [touch("stack"), touch(kind)]) }
        XCTAssertTrue(Gestures.readAsOne(card("text")))
        XCTAssertFalse(Gestures.readAsOne(card("slider")))
        XCTAssertFalse(Gestures.readAsOne(touch("text")))
    }

    @MainActor
    func testAnElementGoesWhereItsMiddleIs() {
        let middles = ["a": 10.0, "b": 30, "c": 50]
        XCTAssertEqual(["a", "b", "c"], DragOrder.order(["a", "b", "c"], moving: "a", to: 12, middles: middles))
        XCTAssertEqual(["b", "a", "c"], DragOrder.order(["a", "b", "c"], moving: "a", to: 31, middles: middles))
        XCTAssertEqual(["b", "c", "a"], DragOrder.order(["a", "b", "c"], moving: "a", to: 90, middles: middles))
        XCTAssertEqual(["c", "a", "b"], DragOrder.order(["a", "b", "c"], moving: "c", to: -5, middles: middles))
    }

    @MainActor
    func testEveryGestureDraws() throws {
        let host = AppHost(engine: FakeEngine(), root: Route("mailbox"), store: { _ in AppHost.Store(database: "", endpoint: "") },
                           exchange: { _ in "200\n" }, clock: ManualClock(), reachability: ManualReachability())
        let touches = ["drag", "swipe", "hold", "pinch", "turn", "taps", "pull", "wave"].map { touch($0) }
        XCTAssertNotNil(ImageRenderer(content: Text("Card").modifier(Gestures(touches: touches, route: host.root, host: host, node: touch("card"))).modifier(CountedTaps(touches: touches, route: host.root, host: host))).cgImage)
        let order = Node(kind: "drag-order", id: "", text: "", action: "sort", params: [:], args: [:], props: [:],
                         children: ["a", "b"].map { Node(kind: "text", id: $0, text: $0, action: "", params: [:], args: [:], props: [:], children: []) })
        XCTAssertNotNil(ImageRenderer(content: NodeView(node: order, route: host.root, host: host)).cgImage)
    }
}
