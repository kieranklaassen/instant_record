import os
import SwiftUI
#if os(iOS)
import UIKit
#endif
import XCTest
@testable import InstantRecordNative

@MainActor
private final class ManualGestureScheduler {
    final class Entry: @unchecked Sendable {
        let delay: TimeInterval
        let action: @MainActor @Sendable () -> Void
        private let cancelledLock = OSAllocatedUnfairLock(initialState: false)

        var cancelled: Bool {
            cancelledLock.withLock { $0 }
        }

        init(delay: TimeInterval, action: @escaping @MainActor @Sendable () -> Void) {
            self.delay = delay
            self.action = action
        }

        func cancel() {
            cancelledLock.withLock { $0 = true }
        }
    }

    private(set) var entries: [Entry] = []

    func schedule(_ delay: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> @Sendable () -> Void {
        let entry = Entry(delay: delay, action: action)
        entries.append(entry)
        return { entry.cancel() }
    }
}

@MainActor
private final class ManualAfterwardsQueue {
    private(set) var pending: [() -> Void] = []

    func enqueue(_ callback: @escaping () -> Void) {
        pending.append(callback)
    }

    func flushNext() {
        guard !pending.isEmpty else { return }
        let next = pending.removeFirst()
        next()
    }
}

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

    func testPinchScaleGuardsNonPositiveAndNonFiniteBoundsAndInput() {
        for badLeast in ["0", "-2", "NaN", "inf", "-inf"] {
            let pinch = touch("pinch", ["least": badLeast, "most": "4"])
            XCTAssertEqual(0.5, Touch.scale(pinch, -1), "least=\(badLeast) must fall back to 0.5")
            XCTAssertEqual(0.5, Touch.scale(pinch, 0), "least=\(badLeast) must never return 0")
            XCTAssertEqual(2, Touch.scale(pinch, 2))
        }

        for badMost in ["0", "-1", "NaN", "inf", "-inf"] {
            let pinch = touch("pinch", ["least": "0.5", "most": badMost])
            XCTAssertEqual(2, Touch.scale(pinch, 2), "most=\(badMost) must fall back to 4")
            XCTAssertEqual(4, Touch.scale(pinch, 9), "most=\(badMost) must clamp at 4")
        }

        let wide = touch("pinch", ["least": "5", "most": "0"])
        XCTAssertEqual(5, Touch.scale(wide, 2))
        XCTAssertEqual(5, Touch.scale(wide, 9))

        let defaults = touch("pinch")
        XCTAssertEqual(1, Touch.scale(defaults, .nan))
        XCTAssertEqual(4, Touch.scale(defaults, .infinity))
        XCTAssertEqual(0.5, Touch.scale(defaults, -.infinity))
        XCTAssertEqual(0.5, Touch.scale(defaults, -3))

        let raised = touch("pinch", ["least": "2", "most": "3"])
        XCTAssertEqual(2, Touch.scale(raised, .nan))
    }

    func testAccessibleClampsDragThresholdAndGuardsZeroTurnStepAndUnknownSwipeEdges() {
        for badThreshold in ["0", "-50"] {
            let drag = touch("drag", ["axis": "horizontal", "threshold": badThreshold])
            let actions = Touch.accessible([drag])
            XCTAssertEqual(2, actions.count)
            XCTAssertEqual(["edge": "leading", "x": "-1", "y": "0"], actions[0].values)
            XCTAssertEqual(["edge": "trailing", "x": "1", "y": "0"], actions[1].values)
            XCTAssertEqual(Touch.drag(drag, way: CGSize(width: -1, height: 0), rightToLeft: false), actions[0].values)
            XCTAssertEqual(Touch.drag(drag, way: CGSize(width: 1, height: 0), rightToLeft: false), actions[1].values)
        }

        for zeroStep in ["0", "-0"] {
            let turn = touch("turn", ["step": zeroStep])
            XCTAssertEqual(["90", "-90"], Touch.accessible([turn]).map { $0.values["degrees"] })
        }
        let negativeStep = touch("turn", ["step": "-45"])
        XCTAssertEqual(["45", "-45"], Touch.accessible([negativeStep]).map { $0.values["degrees"] })

        XCTAssertTrue(Touch.accessible([touch("swipe", ["edge": "diagonal"]), touch("swipe"), touch("pinch"), touch("unknown")]).isEmpty)
    }

    func testTouchWrittenAndLabelHandleEdgeCases() {
        XCTAssertEqual("0", Touch.written(.nan))
        XCTAssertEqual("0", Touch.written(.infinity))
        XCTAssertEqual("0", Touch.written(-.infinity))
        XCTAssertEqual("0", Touch.written(-0.001))
        XCTAssertEqual("12.35", Touch.written(12.345))
        XCTAssertEqual("-12.35", Touch.written(-12.345))

        XCTAssertEqual("Archive mail", Touch.label(touch("hold", action: "archive_mail", label: "   ")))
        XCTAssertEqual("Swipe", Touch.label(touch("swipe", action: "", label: "")))
        XCTAssertEqual("Drag", Touch.label(touch("drag", action: "___", label: "  ")))
        XCTAssertEqual(["Drag left", "Drag right"], Touch.accessible([touch("drag", ["axis": "horizontal"], action: "", label: "")]).map(\.label))
    }

    func testSwipeAndDragHandleEdgeCasesAndMultiSwipeTies() {
        let vertical = [
            touch("swipe", ["edge": "top", "threshold": "80"], action: "dismiss_up"),
            touch("swipe", ["edge": "bottom", "threshold": "80"], action: "dismiss_down"),
        ]
        XCTAssertEqual("dismiss_up", Touch.swipe(vertical, way: CGSize(width: 0, height: -80), thrown: .zero, rightToLeft: false)?.action)
        XCTAssertEqual("dismiss_down", Touch.swipe(vertical, way: CGSize(width: 0, height: 30), thrown: CGSize(width: 0, height: 180), rightToLeft: false)?.action)
        XCTAssertNil(Touch.swipe([touch("swipe", ["edge": "diagonal", "threshold": "10"])], way: CGSize(width: 200, height: 200), thrown: .zero, rightToLeft: false))

        let clampedSwipe = [touch("swipe", ["edge": "trailing", "threshold": "-20"], action: "go")]
        XCTAssertNil(Touch.swipe(clampedSwipe, way: .zero, thrown: .zero, rightToLeft: false))
        XCTAssertEqual("go", Touch.swipe(clampedSwipe, way: CGSize(width: 1, height: 0), thrown: .zero, rightToLeft: false)?.action)
        XCTAssertNil(Touch.swipe(clampedSwipe, way: CGSize(width: Double.nan, height: 0), thrown: .zero, rightToLeft: false))
        XCTAssertNil(Touch.swipe(clampedSwipe, way: CGSize(width: Double.infinity, height: 0), thrown: .zero, rightToLeft: false))
        XCTAssertNil(Touch.swipe(both, way: CGSize(width: 40, height: 0), thrown: CGSize(width: Double.infinity, height: 0), rightToLeft: false))

        let tied = [
            touch("swipe", ["edge": "trailing", "threshold": "100"], action: "first_right"),
            touch("swipe", ["edge": "bottom", "threshold": "100"], action: "second_down"),
        ]
        XCTAssertEqual("first_right", Touch.swipe(tied, way: CGSize(width: 120, height: 120), thrown: .zero, rightToLeft: false)?.action)
        XCTAssertEqual("second_down", Touch.swipe(tied, way: CGSize(width: 120, height: 150), thrown: .zero, rightToLeft: false)?.action)

        let clampedDrag = touch("drag", ["axis": "horizontal", "threshold": "0"])
        XCTAssertNil(Touch.drag(clampedDrag, way: .zero, rightToLeft: false))
        XCTAssertEqual(["x": "1", "y": "0", "edge": "trailing"], Touch.drag(clampedDrag, way: CGSize(width: 1, height: 0), rightToLeft: false))
        XCTAssertNil(Touch.drag(clampedDrag, way: CGSize(width: Double.nan, height: 0), rightToLeft: false))
        XCTAssertNil(Touch.drag(clampedDrag, way: CGSize(width: Double.infinity, height: 0), rightToLeft: false))
        XCTAssertEqual("trailing", Touch.drag(touch("drag", ["axis": "any"]), way: CGSize(width: 60, height: 60), rightToLeft: false)?["edge"])
        XCTAssertEqual("leading", Touch.drag(touch("drag", ["axis": "any"]), way: CGSize(width: 60, height: 60), rightToLeft: true)?["edge"])
    }

    @MainActor
    func testDraggedAnotherAndReadAsOneEdgeCases() {
        let plain = Node(kind: "card", id: "", text: "a", action: "", params: [:], args: [:], props: [:], children: [])
        XCTAssertFalse(Dragged.another(plain, plain, told: false))
        XCTAssertTrue(Dragged.another(plain, plain, told: true))

        let swipeLine = #"{"kind":"swipe","id":"","text":"","action":"keep","params":{},"args":{"id":"1"},"props":{"edge":"leading"},"children":[]}"#
        let holdLine = #"{"kind":"hold","id":"","text":"","action":"menu","params":{},"args":{},"props":{},"children":[]}"#
        let mixed = Node(kind: "card", id: "", text: "a", action: "", params: [:], args: [:], props: ["with": "gesture \(swipeLine)\ngesture \(holdLine)"], children: [])
        XCTAssertFalse(Dragged.another(mixed, mixed, told: true))
        XCTAssertTrue(Dragged.another(mixed, plain, told: false))

        let nestedWorked = Node(kind: "card", id: "", text: "", action: "", params: [:], args: [:], props: [:], children: [
            Node(kind: "stack", id: "", text: "", action: "", params: [:], args: [:], props: [:], children: [touch("toggle")]),
        ])
        XCTAssertFalse(Gestures.readAsOne(nestedWorked))

        let workedRoot = Node(kind: "scroll", id: "", text: "", action: "", params: [:], args: [:], props: [:], children: [touch("text")])
        XCTAssertFalse(Gestures.readAsOne(workedRoot))

        let nestedStatic = Node(kind: "card", id: "", text: "", action: "", params: [:], args: [:], props: [:], children: [
            Node(kind: "stack", id: "", text: "", action: "", params: [:], args: [:], props: [:], children: [touch("text")]),
        ])
        XCTAssertTrue(Gestures.readAsOne(nestedStatic))
    }

    func testPanBeginsHandlesAxesZeroVelocityDiagonalTiesAndNonFinite() {
        XCTAssertTrue(Touch.begins(speed: CGPoint(x: 120, y: 20), across: true, down: false))
        XCTAssertFalse(Touch.begins(speed: CGPoint(x: -120, y: 20), across: false, down: true))
        XCTAssertTrue(Touch.begins(speed: CGPoint(x: 20, y: -120), across: false, down: true))
        XCTAssertFalse(Touch.begins(speed: CGPoint(x: 20, y: 120), across: true, down: false))

        for (across, down) in [(false, false), (true, false), (false, true), (true, true)] {
            XCTAssertFalse(Touch.begins(speed: .zero, across: across, down: down))
        }

        XCTAssertTrue(Touch.begins(speed: .zero, translation: CGPoint(x: -16, y: 2), across: true, down: false))
        XCTAssertFalse(Touch.begins(speed: .zero, translation: CGPoint(x: -16, y: 2), across: false, down: true))
        XCTAssertTrue(Touch.begins(speed: .zero, translation: CGPoint(x: 2, y: 16), across: false, down: true))
        XCTAssertTrue(Touch.begins(speed: .zero, translation: CGPoint(x: 16, y: 16), across: true, down: true))
        XCTAssertFalse(Touch.begins(speed: .zero, translation: CGPoint(x: 16, y: 16), across: false, down: true))

        for tie in [CGPoint(x: 50, y: 50), CGPoint(x: -50, y: 50), CGPoint(x: 50, y: -50)] {
            XCTAssertTrue(Touch.begins(speed: tie, across: true, down: true))
            XCTAssertFalse(Touch.begins(speed: tie, across: true, down: false))
            XCTAssertFalse(Touch.begins(speed: tie, across: false, down: true))
            XCTAssertFalse(Touch.begins(speed: tie, across: false, down: false))
        }

        XCTAssertFalse(Touch.begins(speed: CGPoint(x: Double.nan, y: 10), across: true, down: true))
        XCTAssertFalse(Touch.begins(speed: CGPoint(x: Double.infinity, y: 0), across: true, down: true))
        XCTAssertFalse(Touch.begins(speed: .zero, translation: CGPoint(x: 0, y: Double.nan), across: true, down: true))
    }

    @MainActor
    func testHighPriorityGesturesRecognizeFlagAndRenderCleanly() {
        XCTAssertTrue(Touch.isHighPriority(touch("taps", ["count": "2", "priority": "high"])))
        XCTAssertFalse(Touch.isHighPriority(touch("taps", ["count": "2"])))
        XCTAssertFalse(Touch.isHighPriority(touch("taps", ["count": "2", "priority": ""])))
        XCTAssertFalse(Touch.isHighPriority(touch("taps", ["count": "2", "priority": "HIGH"])))
        XCTAssertFalse(Touch.isHighPriority(touch("taps", ["count": "2", "priority": "normal"])))

        let host = AppHost(engine: FakeEngine(), root: Route("mailbox"), store: { _ in AppHost.Store(database: "", endpoint: "") },
                           exchange: { _ in "200\n" }, clock: ManualClock(), reachability: ManualReachability())
        let highTouches = [
            touch("taps", ["count": "2", "priority": "high"]),
            touch("drag", ["axis": "horizontal", "priority": "high"]),
            touch("swipe", ["edge": "leading", "priority": "high"]),
            touch("hold", ["seconds": "0.4", "priority": "high"]),
            touch("pinch", ["priority": "high"]),
            touch("turn", ["priority": "high"]),
        ]
        XCTAssertNotNil(ImageRenderer(content: Text("Priority Card")
            .modifier(Gestures(touches: highTouches, route: host.root, host: host, node: touch("card")))
            .modifier(CountedTaps(touches: highTouches, route: host.root, host: host))).cgImage)
    }

    @MainActor
    func testSimultaneousHighPriorityPinchAndTurnRenderCleanly() {
        let normalPinch = touch("pinch")
        let highPinch = touch("pinch", ["priority": "high"])
        let normalTurn = touch("turn")
        let highTurn = touch("turn", ["priority": "high"])

        // Verify all 9 combinations resolve to mutually exclusive modes, and mixed-priority
        // pinch+turn always composes simultaneously instead of preempting the other gesture.
        XCTAssertEqual(Pinched.Mode.resolve(pinch: nil, turn: nil), .none)
        XCTAssertEqual(Pinched.Mode.resolve(pinch: normalPinch, turn: nil), .pinch(high: false))
        XCTAssertEqual(Pinched.Mode.resolve(pinch: highPinch, turn: nil), .pinch(high: true))
        XCTAssertEqual(Pinched.Mode.resolve(pinch: nil, turn: normalTurn), .turn(high: false))
        XCTAssertEqual(Pinched.Mode.resolve(pinch: nil, turn: highTurn), .turn(high: true))
        XCTAssertEqual(Pinched.Mode.resolve(pinch: normalPinch, turn: normalTurn), .both(high: false))
        XCTAssertEqual(Pinched.Mode.resolve(pinch: highPinch, turn: normalTurn), .both(high: true))
        XCTAssertEqual(Pinched.Mode.resolve(pinch: normalPinch, turn: highTurn), .both(high: true))
        XCTAssertEqual(Pinched.Mode.resolve(pinch: highPinch, turn: highTurn), .both(high: true))

        let host = AppHost(engine: FakeEngine(), root: Route("mailbox"), store: { _ in AppHost.Store(database: "", endpoint: "") },
                           exchange: { _ in "200\n" }, clock: ManualClock(), reachability: ManualReachability())

        let combinations: [[Node]] = [
            [highPinch, highTurn],
            [highPinch, normalTurn],
            [normalPinch, highTurn],
            [normalPinch, normalTurn],
        ]

        for touches in combinations {
            XCTAssertNotNil(
                ImageRenderer(
                    content: Text("Canvas")
                        .modifier(Gestures(touches: touches, route: host.root, host: host, node: touch("card")))
                        .frame(width: 120, height: 80)
                ).cgImage
            )
        }
    }

    func testAxisPanPreemptionPreservesScrollAndNonPanGesturesAndAvoidsCycles() {
        // Normal priority never preempts competing recognizers.
        XCTAssertFalse(Touch.panPreempts(highPriority: false, isPanOrSwipe: true, otherIsHighPriorityAxisPan: false, otherIsStrictDescendant: true))

        // High priority never preempts taps, long-presses, or two-finger recognizers.
        XCTAssertFalse(Touch.panPreempts(highPriority: true, isPanOrSwipe: false, otherIsHighPriorityAxisPan: false, otherIsStrictDescendant: true))

        // High priority preempts normal pan/swipe recognizers (with off-axis scroll handoff gated by gestureRecognizerShouldBegin).
        XCTAssertTrue(Touch.panPreempts(highPriority: true, isPanOrSwipe: true, otherIsHighPriorityAxisPan: false, otherIsStrictDescendant: false))
        XCTAssertTrue(Touch.panPreempts(highPriority: true, isPanOrSwipe: true, otherIsHighPriorityAxisPan: false, otherIsStrictDescendant: true))

        // Nested high-priority AxisPan recognizers only preempt strict descendants so UIKit never sees a mutual failure cycle.
        XCTAssertTrue(Touch.panPreempts(highPriority: true, isPanOrSwipe: true, otherIsHighPriorityAxisPan: true, otherIsStrictDescendant: true))
        XCTAssertFalse(Touch.panPreempts(highPriority: true, isPanOrSwipe: true, otherIsHighPriorityAxisPan: true, otherIsStrictDescendant: false))
    }

    func testAxisPanPreemptionExcludesScreenEdgePanRecognizers() {
        // UIScreenEdgePanGestureRecognizer subclasses UIPanGestureRecognizer, so high-priority
        // AxisPan must exclude screen-edge pans to keep NavigationStack interactive back-swipe working.
        XCTAssertFalse(Touch.panPreempts(highPriority: true, isPanOrSwipe: true, isScreenEdgePan: true, otherIsHighPriorityAxisPan: false, otherIsStrictDescendant: false))
        XCTAssertFalse(Touch.panPreempts(highPriority: true, isPanOrSwipe: true, isScreenEdgePan: true, otherIsHighPriorityAxisPan: false, otherIsStrictDescendant: true))
        XCTAssertFalse(Touch.panPreempts(highPriority: true, isPanOrSwipe: true, isScreenEdgePan: true, otherIsHighPriorityAxisPan: true, otherIsStrictDescendant: true))
        XCTAssertTrue(Touch.panPreempts(highPriority: true, isPanOrSwipe: true, isScreenEdgePan: false, otherIsHighPriorityAxisPan: false, otherIsStrictDescendant: false))
    }

    #if os(iOS)
    @MainActor
    func testAxisPanCoordinatorDoesNotPreemptUIScreenEdgePanGestureRecognizer() {
        guard #available(iOS 18, *) else { return }
        let coordinator = AxisPan.Coordinator()
        coordinator.across = true
        coordinator.highPriority = true

        let mine = UIPanGestureRecognizer()
        let screenEdgePan = UIScreenEdgePanGestureRecognizer()
        let otherPan = UIPanGestureRecognizer()
        let otherSwipe = UISwipeGestureRecognizer()
        let tap = UITapGestureRecognizer()

        XCTAssertFalse(coordinator.gestureRecognizer(mine, shouldBeRequiredToFailBy: screenEdgePan))
        XCTAssertTrue(coordinator.gestureRecognizer(mine, shouldBeRequiredToFailBy: otherPan))
        XCTAssertTrue(coordinator.gestureRecognizer(mine, shouldBeRequiredToFailBy: otherSwipe))
        XCTAssertFalse(coordinator.gestureRecognizer(mine, shouldBeRequiredToFailBy: tap))
    }
    #endif

    #if os(macOS)
    private final class GestureStateProbeBox {
        var tokens: [UUID] = []
        var appearCount = 0
    }

    private struct GestureStatefulProbeView: View {
        @State private var token = UUID()
        let box: GestureStateProbeBox

        var body: some View {
            let _ = record()
            Text("Probe \(token.uuidString.prefix(4))")
                .onAppear { box.appearCount += 1 }
        }

        private func record() {
            if box.tokens.last != token {
                box.tokens.append(token)
            }
        }
    }

    private struct PriorityToggleHostView: View {
        let priority: String
        let turnPriority: String
        let host: AppHost
        let box: GestureStateProbeBox

        init(priority: String, turnPriority: String? = nil, host: AppHost, box: GestureStateProbeBox) {
            self.priority = priority
            self.turnPriority = turnPriority ?? priority
            self.host = host
            self.box = box
        }

        var body: some View {
            let props = priority.isEmpty ? [:] : ["priority": priority]
            let turnProps = turnPriority.isEmpty ? [:] : ["priority": turnPriority]
            let touches = [
                Node(kind: "taps", id: "", text: "", action: "double_tap", params: [:], args: [:], props: props.merging(["count": "2"]) { current, _ in current }, children: []),
                Node(kind: "hold", id: "", text: "", action: "hold_item", params: [:], args: [:], props: props.merging(["seconds": "0.4"]) { current, _ in current }, children: []),
                Node(kind: "drag", id: "", text: "", action: "drag_item", params: [:], args: [:], props: props.merging(["axis": "horizontal"]) { current, _ in current }, children: []),
                Node(kind: "swipe", id: "", text: "", action: "swipe_item", params: [:], args: [:], props: props.merging(["edge": "leading"]) { current, _ in current }, children: []),
                Node(kind: "pinch", id: "", text: "", action: "zoom", params: [:], args: [:], props: props, children: []),
                Node(kind: "turn", id: "", text: "", action: "rotate", params: [:], args: [:], props: turnProps, children: []),
            ]
            let card = Node(kind: "card", id: "probe-card", text: "", action: "", params: [:], args: [:], props: [:], children: [])
            GestureStatefulProbeView(box: box)
                .modifier(Gestures(touches: touches, route: host.root, host: host, node: card))
                .modifier(CountedTaps(touches: touches, route: host.root, host: host))
                .frame(width: 160, height: 80)
        }
    }

    @MainActor
    func testTogglingGesturePriorityPreservesChildStateForTapsHoldAndPinchTurn() throws {
        let box = GestureStateProbeBox()
        let host = AppHost(engine: FakeEngine(), root: Route("mailbox"), store: { _ in AppHost.Store(database: "", endpoint: "") },
                           exchange: { _ in "200\n" }, clock: ManualClock(), reachability: ManualReachability())

        let hosting = NSHostingView(rootView: PriorityToggleHostView(priority: "", host: host, box: box))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 160, height: 80),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        func pump() {
            for _ in 0..<3 {
                hosting.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                hosting.layoutSubtreeIfNeeded()
            }
        }

        pump()
        let initialToken = try XCTUnwrap(box.tokens.first, "gesture state probe should mount")
        XCTAssertEqual(box.appearCount, 1)

        hosting.rootView = PriorityToggleHostView(priority: "high", turnPriority: "", host: host, box: box)
        pump()
        XCTAssertEqual(box.tokens, [initialToken], "mixed pinch(high)+turn(normal) must preserve child @State")
        XCTAssertEqual(box.appearCount, 1)

        hosting.rootView = PriorityToggleHostView(priority: "", turnPriority: "high", host: host, box: box)
        pump()
        XCTAssertEqual(box.tokens, [initialToken], "mixed pinch(normal)+turn(high) must preserve child @State")
        XCTAssertEqual(box.appearCount, 1)

        hosting.rootView = PriorityToggleHostView(priority: "high", host: host, box: box)
        pump()
        XCTAssertEqual(box.tokens, [initialToken], "enabling high priority must preserve child @State")
        XCTAssertEqual(box.appearCount, 1)

        hosting.rootView = PriorityToggleHostView(priority: "", host: host, box: box)
        pump()
        XCTAssertEqual(box.tokens, [initialToken], "disabling high priority must preserve child @State")
        XCTAssertEqual(box.appearCount, 1)
    }
    #endif

    @MainActor
    func testDraggedControllerCancelsFallbackOnReplacementRestDisappearDeinitAndLateAfterwards() {
        let scheduler = ManualGestureScheduler()
        let afterwards = ManualAfterwardsQueue()
        let controller = Dragged.Controller(schedule: scheduler.schedule)

        // 1. Normal swipe leave schedules fallback after `afterwards` and rests when it fires.
        let first = controller.beginLeave()
        controller.setLeaving(to: CGSize(width: 700, height: 0))
        XCTAssertTrue(controller.leaving)
        XCTAssertFalse(controller.told)
        controller.completeLeave(first, after: afterwards.enqueue, reducedMotion: true)
        XCTAssertTrue(controller.told)
        XCTAssertEqual(afterwards.pending.count, 1)
        XCTAssertTrue(scheduler.entries.isEmpty, "timer must not be scheduled until afterwards runs")

        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 1)
        XCTAssertEqual(scheduler.entries[0].delay, Dragged.Controller.fallbackDelay)
        XCTAssertFalse(scheduler.entries[0].cancelled)

        scheduler.entries[0].action()
        XCTAssertFalse(controller.leaving)
        XCTAssertEqual(controller.way, .zero)

        // 2. A second swipe cancels an active fallback timer and ignores its stale callback.
        let second = controller.beginLeave()
        controller.setLeaving(to: CGSize(width: -700, height: 0))
        controller.completeLeave(second, after: afterwards.enqueue, reducedMotion: false)
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 2)
        XCTAssertFalse(scheduler.entries[1].cancelled)

        let third = controller.beginLeave()
        controller.setLeaving(to: CGSize(width: 700, height: 0))
        XCTAssertTrue(scheduler.entries[1].cancelled, "new swipe must cancel previous fallback timer")
        scheduler.entries[1].action()
        XCTAssertTrue(controller.leaving, "stale fallback callback must not rest the newer swipe")

        // 3. Starting a new swipe while `afterwards` is still pending suppresses the late `afterwards`.
        controller.completeLeave(third, after: afterwards.enqueue, reducedMotion: true)
        XCTAssertEqual(afterwards.pending.count, 1)
        let fourth = controller.beginLeave()
        controller.setLeaving(to: CGSize(width: 0, height: -700))
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 2, "superseded afterwards must not schedule a fallback timer")

        // 4. Duplicate `afterwards` callback for the same ticket schedules at most one timer.
        var duplicateAfterwards: (() -> Void)?
        controller.completeLeave(fourth, after: { callback in duplicateAfterwards = callback }, reducedMotion: true)
        duplicateAfterwards?()
        duplicateAfterwards?()
        XCTAssertEqual(scheduler.entries.count, 3)

        // 5. rest() cancels active timer and suppresses pending afterwards.
        controller.rest(reducedMotion: true)
        XCTAssertTrue(scheduler.entries[2].cancelled, "rest() must cancel active fallback timer")
        XCTAssertFalse(controller.leaving)
        XCTAssertEqual(controller.way, .zero)

        let fifth = controller.beginLeave()
        controller.setLeaving(to: CGSize(width: 700, height: 0))
        controller.completeLeave(fifth, after: afterwards.enqueue, reducedMotion: true)
        controller.rest(reducedMotion: true)
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 3, "rest() must suppress late afterwards")

        // 6. Card replacement cancels active timer and suppresses pending afterwards.
        let sixth = controller.beginLeave()
        controller.setLeaving(to: CGSize(width: 700, height: 0))
        controller.completeLeave(sixth, after: afterwards.enqueue, reducedMotion: true)
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 4)
        controller.acceptReplacement()
        XCTAssertTrue(scheduler.entries[3].cancelled, "card replacement must cancel active fallback timer")
        XCTAssertFalse(controller.leaving)

        let seventh = controller.beginLeave()
        controller.setLeaving(to: CGSize(width: 700, height: 0))
        controller.completeLeave(seventh, after: afterwards.enqueue, reducedMotion: true)
        controller.acceptReplacement()
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 4, "card replacement must suppress late afterwards")

        // 7. onDisappear / cancel() cancels active timers, suppresses late afterwards, and ignores late animation completions.
        let eighth = controller.beginLeave()
        controller.setLeaving(to: CGSize(width: 700, height: 0))
        controller.completeLeave(eighth, after: afterwards.enqueue, reducedMotion: true)
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 5)
        controller.cancel()
        XCTAssertTrue(scheduler.entries[4].cancelled, "cancel() must cancel active fallback timer")
        XCTAssertFalse(controller.leaving)
        scheduler.entries[4].action()
        XCTAssertFalse(controller.leaving)

        let ninth = controller.beginLeave()
        controller.setLeaving(to: CGSize(width: 700, height: 0))
        controller.completeLeave(ninth, after: afterwards.enqueue, reducedMotion: true)
        controller.cancel()
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 5, "cancel() must suppress late afterwards")

        let tenth = controller.beginLeave()
        controller.setLeaving(to: CGSize(width: 700, height: 0))
        controller.cancel()
        controller.completeLeave(tenth, after: afterwards.enqueue, reducedMotion: true)
        XCTAssertTrue(afterwards.pending.isEmpty, "completeLeave after cancel() must not enqueue afterwards")
        XCTAssertEqual(scheduler.entries.count, 5)

        // 8. deinit cancels active timer and prevents late afterwards from scheduling a timer.
        var scopedActive: Dragged.Controller? = Dragged.Controller(schedule: scheduler.schedule)
        let scopedActiveTicket = scopedActive!.beginLeave()
        scopedActive!.setLeaving(to: CGSize(width: 700, height: 0))
        scopedActive!.completeLeave(scopedActiveTicket, after: afterwards.enqueue, reducedMotion: true)
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 6)
        XCTAssertFalse(scheduler.entries[5].cancelled)
        scopedActive = nil
        XCTAssertTrue(scheduler.entries[5].cancelled, "deinit must cancel active fallback timer")
        scheduler.entries[5].action()

        var scopedPending: Dragged.Controller? = Dragged.Controller(schedule: scheduler.schedule)
        let scopedPendingTicket = scopedPending!.beginLeave()
        scopedPending!.setLeaving(to: CGSize(width: 700, height: 0))
        scopedPending!.completeLeave(scopedPendingTicket, after: afterwards.enqueue, reducedMotion: true)
        scopedPending = nil
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 6, "late afterwards after deinit must not schedule a fallback timer")
    }

    @MainActor
    func testDragOrderControllerCancelsFallbackOnReplacementDragSyncDisappearDeinitAndDoesNotRetainHost() {
        let given = ["a", "b", "c"]
        let scheduler = ManualGestureScheduler()
        let afterwards = ManualAfterwardsQueue()
        let controller = DragOrder.Controller(schedule: scheduler.schedule)

        // 1. Normal reorder schedules fallback after `afterwards` and clears optimistic order on expiry.
        controller.beginDrag("c", shown: given)
        controller.updateOrder(["c", "a", "b"])
        controller.endDrag(kept: true)
        XCTAssertNil(controller.held)
        XCTAssertEqual(controller.shown(given: given), ["c", "a", "b"])
        controller.scheduleFallback(after: afterwards.enqueue, reducedMotion: true)
        XCTAssertEqual(afterwards.pending.count, 1)
        XCTAssertTrue(scheduler.entries.isEmpty)

        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 1)
        XCTAssertEqual(scheduler.entries[0].delay, DragOrder.Controller.fallbackDelay)
        XCTAssertFalse(scheduler.entries[0].cancelled)

        scheduler.entries[0].action()
        XCTAssertTrue(controller.order.isEmpty)
        XCTAssertEqual(controller.shown(given: given), given)

        // 2. Superseding reorder cancels active timer and ignores stale callback.
        controller.updateOrder(["b", "a", "c"])
        controller.scheduleFallback(after: afterwards.enqueue, reducedMotion: false)
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 2)
        XCTAssertFalse(scheduler.entries[1].cancelled)

        controller.updateOrder(["b", "c", "a"])
        controller.scheduleFallback(after: afterwards.enqueue, reducedMotion: true)
        XCTAssertTrue(scheduler.entries[1].cancelled, "new reorder must cancel previous fallback timer")
        scheduler.entries[1].action()
        XCTAssertEqual(controller.shown(given: given), ["b", "c", "a"], "stale callback must not clear newer order")

        // 3. Starting a new drag suppresses pending `afterwards` and cancels any active timer.
        controller.beginDrag("b", shown: controller.shown(given: given))
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 2, "starting a drag must suppress late afterwards")
        controller.endDrag(kept: true)
        controller.scheduleFallback(after: afterwards.enqueue, reducedMotion: true)
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 3)
        controller.beginDrag("a", shown: controller.shown(given: given))
        XCTAssertTrue(scheduler.entries[2].cancelled, "starting a drag must cancel active fallback timer")
        controller.endDrag(kept: false)
        XCTAssertTrue(controller.order.isEmpty)

        // 4. syncGiven() cancels active timer and suppresses late afterwards.
        controller.updateOrder(["c", "a", "b"])
        controller.scheduleFallback(after: afterwards.enqueue, reducedMotion: true)
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 4)
        controller.syncGiven()
        XCTAssertTrue(scheduler.entries[3].cancelled, "syncGiven() must cancel active fallback timer")
        XCTAssertTrue(controller.order.isEmpty)

        controller.updateOrder(["c", "a", "b"])
        controller.scheduleFallback(after: afterwards.enqueue, reducedMotion: true)
        controller.syncGiven()
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 4, "syncGiven() must suppress late afterwards")

        // 5. onDisappear / cancel() cancels active timer and suppresses late afterwards.
        controller.updateOrder(["c", "b", "a"])
        controller.scheduleFallback(after: afterwards.enqueue, reducedMotion: true)
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 5)
        controller.cancel()
        XCTAssertTrue(scheduler.entries[4].cancelled, "cancel() must cancel active fallback timer")
        XCTAssertNil(controller.held)
        XCTAssertTrue(controller.order.isEmpty)
        scheduler.entries[4].action()
        XCTAssertTrue(controller.order.isEmpty)

        controller.updateOrder(["c", "b", "a"])
        controller.scheduleFallback(after: afterwards.enqueue, reducedMotion: true)
        controller.cancel()
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 5, "cancel() must suppress late afterwards")

        // 6. deinit cancels active timer and suppresses late afterwards.
        var scopedActive: DragOrder.Controller? = DragOrder.Controller(schedule: scheduler.schedule)
        scopedActive!.updateOrder(["b", "a", "c"])
        scopedActive!.scheduleFallback(after: afterwards.enqueue, reducedMotion: true)
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 6)
        XCTAssertFalse(scheduler.entries[5].cancelled)
        scopedActive = nil
        XCTAssertTrue(scheduler.entries[5].cancelled, "deinit must cancel active fallback timer")
        scheduler.entries[5].action()

        var scopedPending: DragOrder.Controller? = DragOrder.Controller(schedule: scheduler.schedule)
        scopedPending!.updateOrder(["b", "a", "c"])
        scopedPending!.scheduleFallback(after: afterwards.enqueue, reducedMotion: true)
        scopedPending = nil
        afterwards.flushNext()
        XCTAssertEqual(scheduler.entries.count, 6, "late afterwards after deinit must not schedule a fallback timer")

        // 7. Pending fallback timer does not retain AppHost past teardown.
        weak var weakOrderHost: AppHost?
        let retainedOrderController = DragOrder.Controller(schedule: scheduler.schedule)
        do {
            let host = AppHost(engine: FakeEngine(), root: Route("mailbox"), store: { _ in AppHost.Store(database: "", endpoint: "") },
                               exchange: { _ in "200\n" }, clock: ManualClock(), reachability: ManualReachability())
            weakOrderHost = host
            retainedOrderController.updateOrder(["c", "a", "b"])
            retainedOrderController.scheduleFallback(after: host.afterwards, reducedMotion: true)
            host.settle()
        }
        XCTAssertEqual(scheduler.entries.count, 7)
        XCTAssertNil(weakOrderHost, "pending DragOrder fallback timer must not retain AppHost")

        weak var weakSwipeHost: AppHost?
        let retainedSwipeController = Dragged.Controller(schedule: scheduler.schedule)
        do {
            let host = AppHost(engine: FakeEngine(), root: Route("mailbox"), store: { _ in AppHost.Store(database: "", endpoint: "") },
                               exchange: { _ in "200\n" }, clock: ManualClock(), reachability: ManualReachability())
            weakSwipeHost = host
            let ticket = retainedSwipeController.beginLeave()
            retainedSwipeController.setLeaving(to: CGSize(width: 700, height: 0))
            retainedSwipeController.completeLeave(ticket, after: host.afterwards, reducedMotion: true)
            host.settle()
        }
        XCTAssertEqual(scheduler.entries.count, 8)
        XCTAssertNil(weakSwipeHost, "pending Dragged fallback timer must not retain AppHost")
    }
}
