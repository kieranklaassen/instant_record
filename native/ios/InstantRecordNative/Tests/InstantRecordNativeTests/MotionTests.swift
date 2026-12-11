import SwiftUI
import XCTest
@testable import InstantRecordNative

final class MotionTests: XCTestCase {
    func testACurveIsReadAndNonsenseIsTheUsualOne() {
        XCTAssertEqual(Animation.default, Motion.curve(""))
        XCTAssertEqual(Animation.default, Motion.curve("wobble 3"))
        XCTAssertEqual(Animation.spring, Motion.curve("spring"))
        XCTAssertEqual(Animation.spring(duration: 0.4, bounce: 0.2).delay(0.1), Motion.curve("spring 0.4 0.2 delay 0.1"))
        XCTAssertEqual(Animation.easeIn(duration: 2), Motion.curve("ease-in 2"))
        XCTAssertEqual(Animation.linear(duration: 0.01), Motion.curve("linear -3"))
        XCTAssertEqual(Animation.spring, Motion.curve("spring nan delay inf"))
        XCTAssertEqual(Animation.default.delay(1), Motion.curve("delay 1"))
    }

    func testPhasesAndFramesAreReadWholeOrNotAtAll() {
        XCTAssertEqual([1, 1.1], Motion.phases("scale 1; scale 1.1 opacity 0.8").map(\.scale))
        for text in ["", "scale 1", "scale; scale 1", "size 1; scale 2", "scale x; scale 2"] { XCTAssertEqual([], Motion.phases(text), text) }

        let frames = Motion.frames("0.1 scale 1.3; 0.2 rotate 5")
        XCTAssertEqual([1.3, 1.3], frames.map(\.scale), "a frame keeps what it does not name")
        XCTAssertEqual([0.1, 0.2], frames.map(\.seconds))
        for text in ["", "scale 1", "-1 scale 2", "0.1", "0.1 scale"] { XCTAssertEqual([], Motion.frames(text), text) }
    }

    func testWhenComesToAStyleOrToItsRest() {
        let local = { ["liked": "true", "tab": "1"][$0] ?? "" }
        XCTAssertEqual("zoom 1.3", told(Motion.when("liked true zoom 1.3", local: local)))
        XCTAssertEqual("zoom 1", told(Motion.when("liked false zoom 1.3", local: local)))
        XCTAssertEqual("color muted", told(Motion.when("tab 2 color tint else muted", local: local)))
        XCTAssertEqual("color tint", told(Motion.when("tab 1 color tint else muted", local: local)))
        for text in ["", "liked", "liked true", "liked false color red", "liked true gesture {}", "liked true bold", "liked true color red", "liked true when liked true zoom 2"] { XCTAssertNil(Motion.when(text, local: local), text) }
    }

    private func told(_ style: (name: String, value: String)?) -> String? { style.map { $0.name + " " + $0.value } }

    func testShownByALocal() {
        let local = { ["open": "true", "tab": "two words"][$0] ?? "" }
        for (text, shown) in [("open", true), ("open false", false), ("open !true", false), ("open !false", true), ("tab two words", true), ("none", false), ("none !true", true), ("", true)] {
            XCTAssertEqual(shown, Motion.shown(text, local: local), text)
        }
    }

    func testWithReduceMotionNothingMoves() {
        XCTAssertEqual(0, Motion.Away("bottom", reduced: true).opacity)
        XCTAssertEqual([0, 1, 0], { [$0.y, $0.scale, $0.blur] }(Motion.Away("bottom scale blur", reduced: true)))
        XCTAssertEqual([40, 0.8, 1], { [$0.y, $0.scale, $0.opacity] }(Motion.Away("bottom scale", reduced: false)))
        XCTAssertEqual(1, Motion.Away("none", reduced: true).opacity)
    }

    @MainActor
    func testReducedMotionReadsOnMainActor() {
        _ = Motion.reduced
    }

    @MainActor
    func testAStyleNamedForSomeOfTheTimeIsNamed() {
        XCTAssertEqual(["when", "color", "padding"], Modified.named("when liked true color red else ink\npadding 4"))
    }

    /// With every style that moves, and each with a value it cannot read.
    @MainActor
    func testEveryMotionDraws() throws {
        let host = AppHost(engine: FakeEngine(), root: Route("mailbox"), store: { _ in AppHost.Store(database: "", endpoint: "") },
                           exchange: { _ in "200\n" }, clock: ManualClock(), reachability: ManualReachability())
        host.locals.of(host.root).declare("open true")
        let good = ["enter": "fade top", "leave": "fade", "appear": "bottom", "stagger": "2 0.05", "content": "number", "matched": "hero", "opens": "zoom", "scroll-effect": "fade scale",
                    "parallax": "20", "phases": "scale 1; scale 2", "keyframes": "0.1 scale 2; 0.1 scale 1", "keyframes-loop": "0.1 scale 2", "symbol-change": "bounce", "haptic": "success",
                    "trigger": "$open", "shown": "open", "when": "open true zoom 1.1", "glass-id": "one", "touches": "false", "gesture": #"{"kind":"hold","id":"","text":"","action":"a","params":{},"args":{},"props":{},"children":[]}"#]
        XCTAssertEqual(Motion.names, Set(good.keys))
        for (name, value) in good {
            for given in [value, "nonsense", ""] where !(name == "shown" && given == "nonsense") && name != "appear" {
                let node = Node(kind: "text", id: "", text: "Hi", action: "", params: [:], args: [:], props: ["with": name + " " + given], children: [])
                XCTAssertNotNil(ImageRenderer(content: NodeView(node: node, route: host.root, host: host)).cgImage, "\(name) \(given)")
            }
        }
    }
}
