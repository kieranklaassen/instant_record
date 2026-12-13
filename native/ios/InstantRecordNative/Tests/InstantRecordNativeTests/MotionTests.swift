import SwiftUI
import XCTest
@testable import InstantRecordNative

final class MotionTests: XCTestCase {
    func testACurveIsReadAndNonsenseIsTheUsualOne() {
        XCTAssertEqual(Animation.default, Motion.curve(""))
        XCTAssertEqual(Animation.default, Motion.curve("wobble 3"))
        XCTAssertEqual(Animation.spring, Motion.curve("spring"))
        XCTAssertEqual(Animation.spring(duration: 0.4, bounce: 0.2).delay(0.1), Motion.curve("spring 0.4 0.2 delay 0.1"))
        XCTAssertEqual(Animation.bouncy(duration: 0.5, extraBounce: 0), Motion.curve("bouncy"))
        XCTAssertEqual(Animation.bouncy(duration: 0.6, extraBounce: 0.3), Motion.curve("bouncy 0.6 0.3"))
        XCTAssertEqual(Animation.snappy(duration: 0.5, extraBounce: 0), Motion.curve("snappy"))
        XCTAssertEqual(Animation.snappy(duration: 0.3, extraBounce: -0.2), Motion.curve("snappy 0.3 -0.2"))
        XCTAssertEqual(Animation.smooth(duration: 0.5, extraBounce: 0), Motion.curve("smooth"))
        XCTAssertEqual(Animation.smooth(duration: 0.8, extraBounce: 0.4), Motion.curve("smooth 0.8 0.4"))
        XCTAssertEqual(Animation.easeIn(duration: 0.35), Motion.curve("ease-in"))
        XCTAssertEqual(Animation.easeIn(duration: 2), Motion.curve("ease-in 2"))
        XCTAssertEqual(Animation.easeOut(duration: 0.35), Motion.curve("ease-out"))
        XCTAssertEqual(Animation.easeOut(duration: 0.25), Motion.curve("ease-out 0.25"))
        XCTAssertEqual(Animation.easeInOut(duration: 0.35), Motion.curve("ease-in-out"))
        XCTAssertEqual(Animation.easeInOut(duration: 0.7), Motion.curve("ease-in-out 0.7"))
        XCTAssertEqual(Animation.linear(duration: 0.35), Motion.curve("linear"))
        XCTAssertEqual(Animation.linear(duration: 1.2), Motion.curve("linear 1.2"))
        XCTAssertEqual(Animation.spring, Motion.curve("spring nan delay inf"))
        XCTAssertEqual(Animation.default.delay(1), Motion.curve("delay 1"))
    }

    func testCurveClampsBounceDurationAndDelay() {
        // Bounce clamped to [-1, 1].
        XCTAssertEqual(Animation.spring(duration: 0.5, bounce: 1), Motion.curve("spring 0.5 5"))
        XCTAssertEqual(Animation.spring(duration: 0.5, bounce: -1), Motion.curve("spring 0.5 -5"))
        XCTAssertEqual(Animation.bouncy(duration: 0.5, extraBounce: 1), Motion.curve("bouncy 0.5 2.5"))
        XCTAssertEqual(Animation.smooth(duration: 0.5, extraBounce: -1), Motion.curve("smooth 0.5 -2.5"))

        // Zero and negative durations clamped to >= 0.01.
        XCTAssertEqual(Animation.linear(duration: 0.01), Motion.curve("linear 0"))
        XCTAssertEqual(Animation.linear(duration: 0.01), Motion.curve("linear -3"))
        XCTAssertEqual(Animation.easeOut(duration: 0.01), Motion.curve("ease-out 0"))
        XCTAssertEqual(Animation.spring(duration: 0.01, bounce: 0.2), Motion.curve("spring -1 0.2"))

        // Negative delay clamped to >= 0; missing or non-finite delay ignored.
        XCTAssertEqual(Animation.easeIn(duration: 0.5).delay(0), Motion.curve("ease-in 0.5 delay -2"))
        XCTAssertEqual(Animation.default.delay(0), Motion.curve("delay -1"))
        XCTAssertEqual(Animation.easeIn(duration: 0.5), Motion.curve("ease-in 0.5 delay"))
        XCTAssertEqual(Animation.easeIn(duration: 0.5), Motion.curve("ease-in 0.5 delay nan"))
    }

    func testZoomsTracksNestedArrivalsAndIgnoresUnknownDepartures() {
        let zooms = Zooms()
        let thread1 = Route("thread", ["id": "1"])
        let thread2 = Route("thread", ["id": "2"])

        XCTAssertFalse(zooms.contains(thread1))
        // Departing an unknown route is a safe no-op.
        zooms.went(thread1)
        XCTAssertFalse(zooms.contains(thread1))

        // Nested double-came requires two went calls before clearing.
        zooms.came(thread1)
        XCTAssertTrue(zooms.contains(thread1))
        XCTAssertFalse(zooms.contains(thread2))

        zooms.came(thread1)
        zooms.came(thread2)
        XCTAssertTrue(zooms.contains(thread1))
        XCTAssertTrue(zooms.contains(thread2))

        zooms.went(thread1)
        XCTAssertTrue(zooms.contains(thread1), "still active after first went of nested pair")
        XCTAssertTrue(zooms.contains(thread2))

        zooms.went(thread1)
        XCTAssertFalse(zooms.contains(thread1), "cleared after second went")
        XCTAssertTrue(zooms.contains(thread2))

        // Extra went does not underflow count; next came immediately activates.
        zooms.went(thread1)
        XCTAssertFalse(zooms.contains(thread1))
        zooms.came(thread1)
        XCTAssertTrue(zooms.contains(thread1))
    }

    func testFrameClampingAndInvalidValueRejection() throws {
        // Clamping opacity to [0, 1] and blur to >= 0.
        let high = try XCTUnwrap(Motion.Frame(["opacity", "2.5", "blur", "-8", "scale", "1.4", "rotate", "-30", "x", "-12", "y", "24"]))
        XCTAssertEqual(high.opacity, 1)
        XCTAssertEqual(high.blur, 0)
        XCTAssertEqual(high.scale, 1.4)
        XCTAssertEqual(high.rotate, -30)
        XCTAssertEqual(high.x, -12)
        XCTAssertEqual(high.y, 24)

        let low = try XCTUnwrap(Motion.Frame(["opacity", "-0.5", "blur", "6.5"]))
        XCTAssertEqual(low.opacity, 0)
        XCTAssertEqual(low.blur, 6.5)

        // Inheriting unspecified fields from `over:`.
        let next = try XCTUnwrap(Motion.Frame(["opacity", "0.4"], over: high))
        XCTAssertEqual(next.opacity, 0.4)
        XCTAssertEqual(next.scale, 1.4)
        XCTAssertEqual(next.rotate, -30)
        XCTAssertEqual(next.x, -12)
        XCTAssertEqual(next.y, 24)

        // Rejecting NaN, inf, empty, odd tokens, and unknown keys.
        for bad in [
            [],
            ["scale"],
            ["scale", "1", "opacity"],
            ["opacity", "nan"],
            ["opacity", "inf"],
            ["opacity", "-inf"],
            ["blur", "nan"],
            ["blur", "inf"],
            ["scale", "nan"],
            ["rotate", "inf"],
            ["x", "nan"],
            ["y", "-inf"],
            ["width", "10"],
        ] {
            XCTAssertNil(Motion.Frame(bad), "should reject \(bad)")
        }
    }

    func testPhasesAndFramesAreReadWholeOrNotAtAll() {
        XCTAssertEqual([1, 1.1], Motion.phases("scale 1; scale 1.1 opacity 0.8").map(\.scale))
        let clampedPhases = Motion.phases("opacity -1 blur -5; opacity 2 blur 8")
        XCTAssertEqual([0, 1], clampedPhases.map(\.opacity))
        XCTAssertEqual([0, 8], clampedPhases.map(\.blur))
        for text in ["", "scale 1", "scale; scale 1", "size 1; scale 2", "scale x; scale 2", "scale 1; opacity nan", "scale 1; blur inf"] {
            XCTAssertEqual([], Motion.phases(text), text)
        }

        let frames = Motion.frames("0.1 scale 1.3 x 10; 0.2 rotate 5; 0 opacity -2 blur -3")
        XCTAssertEqual([1.3, 1.3, 1.3], frames.map(\.scale), "a frame keeps what it does not name")
        XCTAssertEqual([10, 10, 10], frames.map(\.x))
        XCTAssertEqual([0.1, 0.2, 0.01], frames.map(\.seconds), "zero duration clamps to 0.01")
        XCTAssertEqual([1, 1, 0], frames.map(\.opacity))
        XCTAssertEqual([0, 0, 0], frames.map(\.blur))

        // Single valid frame is accepted (unlike phases).
        let single = Motion.frames("0.001 opacity 0.5")
        XCTAssertEqual(1, single.count)
        XCTAssertEqual(0.01, single.first?.seconds)
        XCTAssertEqual(0.5, single.first?.opacity)

        for text in ["", "scale 1", "-1 scale 2", "nan scale 1", "inf scale 1", "0.1", "0.1 scale", "0.1 scale 1.2; 0.2 scale nan"] {
            XCTAssertEqual([], Motion.frames(text), text)
        }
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
        XCTAssertEqual(1, Motion.Away("", reduced: true).opacity)

        // All directional and visual keywords without Reduce Motion.
        let topLeading = Motion.Away("fade scale blur top leading", reduced: false)
        XCTAssertEqual([0, 0.8, 10, -40, -40], [topLeading.opacity, topLeading.scale, topLeading.blur, topLeading.x, topLeading.y])

        let bottomTrailing = Motion.Away("bottom trailing unknown", reduced: false)
        XCTAssertEqual([1, 1, 0, 40, 40], [bottomTrailing.opacity, bottomTrailing.scale, bottomTrailing.blur, bottomTrailing.x, bottomTrailing.y])
    }

    @MainActor
    func testTransitionHandlesNoneReduceMotionCombosAndUnknownWords() {
        let specs: [(text: String, reduced: Bool)] = [
            ("none", false),
            ("none", true),
            ("bottom scale blur", true),
            ("fade top", true),
            ("fade scale blur top bottom leading trailing", false),
            ("unknown wobble", false),
            ("", false),
            ("", true),
        ]
        for (text, reduced) in specs {
            let transition = Motion.transition(text, reduced: reduced)
            let image = ImageRenderer(content: Text("Hi").transition(transition)).cgImage
            XCTAssertNotNil(image, "transition(\(text.debugDescription), reduced: \(reduced)) should render")
        }
    }

    @MainActor
    func testReducedMotionReadsOnMainActor() {
        #if os(iOS)
        XCTAssertEqual(Motion.reduced, UIAccessibility.isReduceMotionEnabled)
        #else
        XCTAssertEqual(Motion.reduced, NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        #endif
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
                    "trigger": "$open", "shown": "open", "when": "open true zoom 1.1", "glass-id": "one", "glass-union": "toolbar-glass", "accessibility-linked-group": "card-group",
                    "accessibility-rotor-entry": "item-1", "accessibility-rotor": "Items; item-1: First", "touches": "false", "gesture": #"{"kind":"hold","id":"","text":"","action":"a","params":{},"args":{},"props":{},"children":[]}"#]
        XCTAssertEqual(Motion.names, Set(good.keys))
        for (name, value) in good {
            for given in [value, "nonsense", ""] where !(name == "shown" && given == "nonsense") && name != "appear" {
                let node = Node(kind: "text", id: "", text: "Hi", action: "", params: [:], args: [:], props: ["with": name + " " + given], children: [])
                XCTAssertNotNil(ImageRenderer(content: NodeView(node: node, route: host.root, host: host)).cgImage, "\(name) \(given)")
            }
        }
    }

    @MainActor
    func testGlassUnionIDRejectsBlankOuterWhitespaceAndNewlinesAndTriggersMotionPath() {
        XCTAssertEqual(Motion.glassUnionID("toolbar-glass"), "toolbar-glass")
        XCTAssertEqual(Motion.glassUnionID("pill group"), "pill group")
        for invalid in [
            "",
            "   ",
            "   \t\n ",
            " toolbar-glass",
            "toolbar-glass ",
            " toolbar ",
            "\ttoolbar-glass",
            "toolbar-glass\t",
            "\n",
            "toolbar-glass\n",
            "\ntoolbar-glass",
            "toolbar\nglass",
            "toolbar\rglass",
            "toolbar\r\nglass",
        ] {
            XCTAssertNil(Motion.glassUnionID(invalid), "should reject \(invalid.debugDescription)")
        }

        let parsed = ParsedStyle.of("glass-union toolbar-glass")
        XCTAssertTrue(parsed.hasMotion)
        XCTAssertNil(parsed.boxSpec)
        XCTAssertNil(parsed.typographySpec)
        XCTAssertEqual(parsed.textTailStart, 0)
        XCTAssertNil(parsed.textTailBoxSpec)

        let host = makeHost()
        let unionNode = makeNode("text", text: "Glass", props: ["with": "glass\nglass-union toolbar-glass"])
        let blankUnionNode = makeNode("text", text: "Blank", props: ["with": "glass\nglass-union    "])
        let paddedUnionNode = makeNode("text", text: "Padded", props: ["with": "glass\nglass-union toolbar-glass "])
        let content = VStack {
            NodeView(node: unionNode, route: host.root, host: host)
            NodeView(node: blankUnionNode, route: host.root, host: host)
            NodeView(node: paddedUnionNode, route: host.root, host: host)
        }
        .modifier(MotionScreen())
        XCTAssertNotNil(ImageRenderer(content: content).cgImage)
    }

    #if os(macOS)
    @MainActor
    private func flush(_ hosting: NSHostingView<AnyView>) {
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        hosting.layoutSubtreeIfNeeded()
    }

    @MainActor
    func testMotionScreenZoomStackAndZoomArrivalProvideSpacesAndHostCleanly() {
        var outsideMotionAppeared = false
        var outsideZoomAppeared = false
        var outsideMotionSpace: Namespace.ID?
        var insideMotionSpace: Namespace.ID?
        var outsideZoomSpace: (space: Namespace.ID, zooms: Zooms)?
        var insideZoomSpace: (space: Namespace.ID, zooms: Zooms)?

        let probeOutside = MotionEnvironmentProbe(
            onMotionSpace: {
                outsideMotionAppeared = true
                outsideMotionSpace = $0
            },
            onZoomSpace: {
                outsideZoomAppeared = true
                outsideZoomSpace = $0
            }
        )
        let (outWin, outHosting) = hostInWindow(probeOutside, width: 200, height: 100)
        defer { outWin.orderOut(nil) }
        flush(outHosting)
        XCTAssertTrue(outsideMotionAppeared)
        XCTAssertTrue(outsideZoomAppeared)
        XCTAssertNil(outsideMotionSpace)
        XCTAssertNil(outsideZoomSpace)

        let detail = Route("thread", ["id": "42"])
        let probeInside = MotionEnvironmentProbe(
            onMotionSpace: { insideMotionSpace = $0 },
            onZoomSpace: {
                insideZoomSpace = $0
                $0?.zooms.came(detail)
            }
        )
        .modifier(ZoomArrival(route: detail))
        .modifier(MotionScreen())
        .modifier(ZoomStack())

        let (inWin, inHosting) = hostInWindow(probeInside, width: 200, height: 100)
        defer { inWin.orderOut(nil) }
        XCTAssertNotNil(insideMotionSpace)
        XCTAssertNotNil(insideZoomSpace)
        XCTAssertTrue(insideZoomSpace?.zooms.contains(detail) ?? false)
        XCTAssertGreaterThan(inHosting.fittingSize.height, 0)

        // ZoomArrival outside ZoomStack also hosts cleanly.
        let (bareWin, bareHosting) = hostInWindow(Text("Bare").modifier(ZoomArrival(route: detail)), width: 200, height: 100)
        defer { bareWin.orderOut(nil) }
        XCTAssertGreaterThan(bareHosting.fittingSize.height, 0)
    }

    @MainActor
    func testMovingShownTogglesVisibilityViaLocals() {
        let host = makeHost()
        host.locals.of(host.root).declare("open false")
        let node = makeNode("text", text: "Revealed", props: ["with": "shown open"])

        let view = VStack(spacing: 0) {
            Rectangle()
                .frame(width: 80, height: 40)
                .modifier(Moving(list: Modified.parse("shown open"), node: node, route: host.root, host: host))
        }
        let (window, hosting) = hostInWindow(view, width: 200, height: 200)
        defer { window.orderOut(nil) }
        XCTAssertEqual(hosting.fittingSize.height, 0, accuracy: 0.5, "hidden when local is false")

        host.locals.of(host.root).write("true", to: "open")
        flush(hosting)
        XCTAssertEqual(hosting.fittingSize.height, 40, accuracy: 0.5, "visible once local becomes true")

        host.locals.of(host.root).write("false", to: "open")
        flush(hosting)
        XCTAssertEqual(hosting.fittingSize.height, 0, accuracy: 0.5, "hidden again once local returns to false")
    }

    @MainActor
    func testMovingWhenAppliesActiveRestAndElseStyles() {
        let host = makeHost()
        host.locals.of(host.root).declare("expanded false\ntab 1")
        let padNode = makeNode("text", text: "Pad")
        let swapNode = makeNode("text", text: "Swap")

        let padView = Rectangle()
            .frame(width: 20, height: 20)
            .modifier(Moving(list: Modified.parse("when expanded true padding 30"), node: padNode, route: host.root, host: host))
        let (padWin, padHosting) = hostInWindow(padView, width: 200, height: 200)
        defer { padWin.orderOut(nil) }
        XCTAssertEqual(padHosting.fittingSize.height, 20, accuracy: 0.5, "rest padding is 0")

        host.locals.of(host.root).write("true", to: "expanded")
        flush(padHosting)
        XCTAssertEqual(padHosting.fittingSize.height, 80, accuracy: 0.5, "active padding 30 adds 60pt total height")

        host.locals.of(host.root).write("false", to: "expanded")
        flush(padHosting)
        XCTAssertEqual(padHosting.fittingSize.height, 20, accuracy: 0.5, "returns to rest padding 0")

        let swapView = Color.clear
            .modifier(Moving(list: Modified.parse("when tab 2 height 90 else 30"), node: swapNode, route: host.root, host: host))
        let (swapWin, swapHosting) = hostInWindow(swapView, width: 200, height: 200)
        defer { swapWin.orderOut(nil) }
        XCTAssertEqual(swapHosting.fittingSize.height, 30, accuracy: 0.5, "else branch applies when local does not match")

        host.locals.of(host.root).write("2", to: "tab")
        flush(swapHosting)
        XCTAssertEqual(swapHosting.fittingSize.height, 90, accuracy: 0.5, "active branch applies when local matches")
    }

    @MainActor
    func testMovingAppearsTriggerTouchesAndStaggerHostCleanly() {
        let host = makeHost()
        host.locals.of(host.root).declare("pulse 1")

        let appearNode = makeNode("text", text: "Appears", props: ["with": "appear bottom fade\nstagger 2 0.05\nanimate spring 0.2"])
        let localTriggerNode = makeNode("text", text: "LocalTrigger", props: ["with": "trigger $pulse\nhaptic success\nkeyframes 0.05 scale 1.1\nsymbol-change bounce"])
        let literalTriggerNode = makeNode("text", text: "LiteralTrigger", props: ["with": "trigger static\nhaptic warning\nenter fade top\nleave fade\nstagger 100 1\ntouches false"])
        let negativeStaggerNode = makeNode("text", text: "NegStagger", props: ["with": "enter scale\nstagger -3 0.1\ntouches true"])

        let stack = VStack(spacing: 8) {
            NodeView(node: appearNode, route: host.root, host: host)
            NodeView(node: localTriggerNode, route: host.root, host: host)
            NodeView(node: literalTriggerNode, route: host.root, host: host)
            NodeView(node: negativeStaggerNode, route: host.root, host: host)
        }
        .modifier(MotionScreen())
        .modifier(ZoomStack())

        let (window, hosting) = hostInWindow(stack, width: 320, height: 300)
        defer { window.orderOut(nil) }
        XCTAssertGreaterThan(hosting.fittingSize.height, 0)

        // Updating the $pulse local re-evaluates trigger without crashing.
        host.locals.of(host.root).write("2", to: "pulse")
        flush(hosting)
        XCTAssertGreaterThan(hosting.fittingSize.height, 0)
    }
    #endif
}

#if os(macOS)
private struct MotionEnvironmentProbe: View {
    @Environment(\.motionSpace) private var motionSpace
    @Environment(\.zoomSpace) private var zoomSpace
    let onMotionSpace: (Namespace.ID?) -> Void
    let onZoomSpace: ((space: Namespace.ID, zooms: Zooms)?) -> Void

    var body: some View {
        Text("Probe")
            .onAppear {
                onMotionSpace(motionSpace)
                onZoomSpace(zoomSpace)
            }
    }
}
#endif
