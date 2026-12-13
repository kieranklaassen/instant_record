#if os(macOS)
import AppKit
#endif
import SwiftUI
import XCTest
@testable import InstantRecordNative

@MainActor
final class AnimatorAndAccessibilityViewsTests: XCTestCase {
    private func makeNode(
        _ kind: String,
        id: String = "",
        text: String = "",
        props: [String: String] = [:],
        children: [Node] = []
    ) -> Node {
        Node(kind: kind, id: id, text: text, action: "", params: [:], args: [:], props: props, children: children)
    }

    private func makeHost(views: Screens = Screens()) -> AppHost {
        let host = AppHost(
            engine: FakeEngine(),
            root: Route("home"),
            views: views,
            store: { route in AppHost.Store(database: "/tmp/\(route.screen).sqlite3", endpoint: "http://example.test/\(route.screen)") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        host.start()
        host.settle()
        return host
    }

    // MARK: - PhaseAnimator parsers

    func testParsePhasesSupportsPresetsKeyValuePairsAndSpacePairs() {
        XCTAssertEqual(
            AnimatorSpec.parsePhases("idle; pulse"),
            [.identity, AnimatorVisualValues(scale: 1.08, opacity: 0.85)]
        )
        XCTAssertEqual(
            AnimatorSpec.parsePhases("pulse"),
            [.identity, AnimatorVisualValues(scale: 1.08, opacity: 0.85)]
        )
        XCTAssertEqual(
            AnimatorSpec.parsePhases("bounce"),
            [.identity, AnimatorVisualValues(scale: 1.05, offsetY: -8)]
        )
        XCTAssertEqual(
            AnimatorSpec.parsePhases("fade"),
            [.identity, AnimatorVisualValues(opacity: 0.35)]
        )
        XCTAssertEqual(
            AnimatorSpec.parsePhases("wiggle"),
            [.identity, AnimatorVisualValues(rotation: 6)]
        )
        XCTAssertEqual(
            AnimatorSpec.parsePhases("scale=1, opacity=1; scale=1.2, opacity=0.6, offset-x=10, offset-y=-6, rotation=15, blur=2"),
            [
                AnimatorVisualValues(scale: 1, opacity: 1),
                AnimatorVisualValues(scale: 1.2, opacity: 0.6, offsetX: 10, offsetY: -6, rotation: 15, blur: 2),
            ]
        )
        XCTAssertEqual(
            AnimatorSpec.parsePhases("scale 1; scale 1.15 opacity 1.5 blur -4 x 4 y -2 rotate 12"),
            [
                AnimatorVisualValues(scale: 1),
                AnimatorVisualValues(scale: 1.15, opacity: 1.0, offsetX: 4, offsetY: -2, rotation: 12, blur: 0),
            ]
        )
    }

    func testParsePhasesRejectsInvalidInputsWithoutTrapping() {
        let invalid = [
            "",
            "   ",
            "idle",
            "scale=1.2",
            "scale=1;",
            "; scale=1",
            "scale=1; ",
            "scale=1; scale=nan",
            "scale=1; scale=inf",
            "scale=1; unknown=2",
            "scale=1; scale=1.2,",
            "scale=1; scale=",
            "scale=1; =1.2",
            "scale 1; bogus",
        ]
        for bad in invalid {
            XCTAssertEqual(
                AnimatorSpec.parsePhases(bad),
                [],
                "Expected empty phases for \(bad.debugDescription)"
            )
        }
    }

    func testTriggerLocalNameAndDurationParsing() {
        XCTAssertEqual(AnimatorSpec.triggerLocalName("open"), "open")
        XCTAssertEqual(AnimatorSpec.triggerLocalName("$open"), "open")
        XCTAssertEqual(AnimatorSpec.triggerLocalName("  $count  "), "count")
        XCTAssertNil(AnimatorSpec.triggerLocalName(""))
        XCTAssertNil(AnimatorSpec.triggerLocalName("   "))
        XCTAssertNil(AnimatorSpec.triggerLocalName("$"))
        XCTAssertNil(AnimatorSpec.triggerLocalName("two words"))
        XCTAssertNil(AnimatorSpec.triggerLocalName("$two words"))

        XCTAssertEqual(AnimatorSpec.parseDuration("0.5"), 0.5)
        XCTAssertEqual(AnimatorSpec.parseDuration("0.001"), 0.01)
        XCTAssertNil(AnimatorSpec.parseDuration(""))
        XCTAssertNil(AnimatorSpec.parseDuration("0"))
        XCTAssertNil(AnimatorSpec.parseDuration("-1"))
        XCTAssertNil(AnimatorSpec.parseDuration("nan"))
        XCTAssertNil(AnimatorSpec.parseDuration("inf"))
    }

    // MARK: - KeyframeAnimator parsers

    func testParseKeyframesSupportsAllInterpolationsCarriesStateAndClampsDuration() {
        let steps = AnimatorSpec.parseKeyframes(
            "move offset-x=-12; 0.15 spring scale=1.2, offset-y=-8; 0.2 cubic rotation=12; 0 linear opacity=0.5, scale=1"
        )
        XCTAssertEqual(steps.count, 4)

        XCTAssertEqual(steps[0].interpolation, .move)
        XCTAssertEqual(steps[0].duration, 0)
        XCTAssertEqual(steps[0].values, AnimatorVisualValues(offsetX: -12))

        XCTAssertEqual(steps[1].interpolation, .spring)
        XCTAssertEqual(steps[1].duration, 0.15)
        XCTAssertEqual(steps[1].values, AnimatorVisualValues(scale: 1.2, offsetX: -12, offsetY: -8))

        XCTAssertEqual(steps[2].interpolation, .cubic)
        XCTAssertEqual(steps[2].duration, 0.2)
        XCTAssertEqual(steps[2].values, AnimatorVisualValues(scale: 1.2, offsetX: -12, offsetY: -8, rotation: 12))

        XCTAssertEqual(steps[3].interpolation, .linear)
        XCTAssertEqual(steps[3].duration, 0.01)
        XCTAssertEqual(steps[3].values, AnimatorVisualValues(scale: 1, opacity: 0.5, offsetX: -12, offsetY: -8, rotation: 12))

        let namedForm = AnimatorSpec.parseKeyframes("duration=0.25, mode=spring, pulse; 0.3 idle")
        XCTAssertEqual(namedForm.count, 2)
        XCTAssertEqual(namedForm[0], AnimatorKeyframeStep(duration: 0.25, interpolation: .spring, values: AnimatorVisualValues(scale: 1.08, opacity: 0.85)))
        XCTAssertEqual(namedForm[1], AnimatorKeyframeStep(duration: 0.3, interpolation: nil, values: .identity))
    }

    func testParseKeyframesRejectsMalformedSpecsWithoutTrapping() {
        let invalid = [
            "",
            "   ",
            "0.2",
            "0.2 spring",
            "scale=1.2",
            "-0.2 scale=1.2",
            "nan scale=1.2",
            "inf scale=1.2",
            "0.2 bogus=1",
            "0.2 mode=elastic scale=1.2",
            "0.2 scale=1.2;",
            "0.2 scale=1.2; ",
            "0.2 scale=1.2, ",
            "duration=-1, scale=1.2",
        ]
        for bad in invalid {
            XCTAssertEqual(
                AnimatorSpec.parseKeyframes(bad),
                [],
                "Expected empty keyframes for \(bad.debugDescription)"
            )
        }
    }

    // MARK: - AccessibilitySlotSplit

    func testAccessibilitySlotSplitSeparatesMainAndAccessibilityContentSlots() {
        let visual = makeNode("canvas")
        let extraVisual = makeNode("text", text: "Caption")
        let a11yButton1 = makeNode("button", text: "First")
        let a11yButton2 = makeNode("button", text: "Second")
        let slot1 = makeNode("accessibility-content", props: ["with": "accessibility-label First Group"], children: [a11yButton1])
        let slot2 = makeNode("accessibility-content", props: ["with": "accessibility-hint Second Group"], children: [a11yButton2])

        let container = makeNode("accessibility-children", children: [visual, slot1, extraVisual, slot2])
        let split = AccessibilitySlotSplit.split(container)
        XCTAssertTrue(split.hasSlot)
        XCTAssertEqual(split.main, [visual, extraVisual])
        XCTAssertEqual(split.slots, [slot1, slot2])
        XCTAssertEqual(split.slots.map { $0.prop("with") }, ["accessibility-label First Group", "accessibility-hint Second Group"])

        let emptySlotNode = makeNode("accessibility-content")
        let emptySlot = makeNode("accessibility-representation", children: [visual, emptySlotNode])
        let emptySlotSplit = AccessibilitySlotSplit.split(emptySlot)
        XCTAssertTrue(emptySlotSplit.hasSlot)
        XCTAssertEqual(emptySlotSplit.main, [visual])
        XCTAssertEqual(emptySlotSplit.slots, [emptySlotNode])

        let noSlot = makeNode("accessibility-children", children: [visual])
        let noSlotSplit = AccessibilitySlotSplit.split(noSlot)
        XCTAssertFalse(noSlotSplit.hasSlot)
        XCTAssertEqual(noSlotSplit.main, [visual])
        XCTAssertEqual(noSlotSplit.slots, [])
    }

    // MARK: - TabCustomizationSpec

    func testTabCustomizationSpecNamespacesValidKeysAndRejectsInvalidOnes() {
        XCTAssertEqual(
            TabCustomizationSpec.storageKey("main-tabs"),
            "instant_record.tab_customization.main-tabs"
        )
        XCTAssertEqual(
            TabCustomizationSpec.storageKey("workspace.v1"),
            "instant_record.tab_customization.workspace.v1"
        )
        XCTAssertFalse(TabCustomizationSpec.disabledSentinelKey.hasPrefix(TabCustomizationSpec.storagePrefix))
        XCTAssertNotEqual(
            TabCustomizationSpec.storageKey("__disabled__"),
            TabCustomizationSpec.disabledSentinelKey
        )

        let invalid = [
            "",
            " ",
            "   ",
            " main",
            "main ",
            "main tabs",
            "main\ttabs",
            "main\ntabs",
            "main\rtabs",
            "main\u{00A0}tabs",
            "main\u{2028}tabs",
        ]
        for bad in invalid {
            XCTAssertNil(
                TabCustomizationSpec.storageKey(bad),
                "Expected nil storageKey for \(bad.debugDescription)"
            )
        }
    }

    // MARK: - MoreElementView kinds & runtime rendering

    func testMoreElementViewRegistersAllNewKinds() {
        for kind in ["phase-animator", "keyframe-animator", "accessibility-children", "accessibility-representation", "accessibility-content"] {
            XCTAssertTrue(MoreElementView.kinds.contains(kind), "Missing kind \(kind)")
        }
    }

    #if os(macOS)
    @MainActor
    private func hostWindow<V: View>(_ view: V, width: CGFloat = 320, height: CGFloat = 240) -> (window: NSWindow, hosting: NSHostingView<V>) {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        return (window, hosting)
    }

    @MainActor
    private func pump(_ rounds: Int = 3) {
        for _ in 0..<rounds {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    func testPhaseAndKeyframeAnimatorViewsRenderAcrossModesAndMalformedInput() {
        var drawn: [String] = []
        var views = Screens()
        for name in ["PhaseLoop", "PhaseTrigger", "PhaseBad", "KeyframeLoop", "KeyframeTrigger", "KeyframeBad"] {
            views.register(name) { _, _ -> Text in
                drawn.append(name)
                return Text(name)
            }
        }
        let host = makeHost(views: views)
        let root = makeNode("stack", props: ["axis": "vertical"], children: [
            makeNode("phase-animator", props: ["phases": "idle; pulse", "duration": "0.3", "animation": "spring"], children: [
                makeNode("swift", text: "PhaseLoop"),
            ]),
            makeNode("phase-animator", props: ["phases": "scale=1; scale=1.2", "trigger": "pulse_tick"], children: [
                makeNode("swift", text: "PhaseTrigger"),
            ]),
            makeNode("phase-animator", props: ["phases": "invalid=nan"], children: [
                makeNode("swift", text: "PhaseBad"),
            ]),
            makeNode("keyframe-animator", props: ["keyframes": "0.15 spring scale=1.2; 0.2 linear scale=1", "repeating": "true"], children: [
                makeNode("swift", text: "KeyframeLoop"),
            ]),
            makeNode("keyframe-animator", props: ["keyframes": "move offset-x=-4; 0.15 cubic offset-x=0", "trigger": "kf_tick"], children: [
                makeNode("swift", text: "KeyframeTrigger"),
            ]),
            makeNode("keyframe-animator", props: ["keyframes": "bogus"], children: [
                makeNode("swift", text: "KeyframeBad"),
            ]),
        ])

        let (window, hosting) = hostWindow(NodeView(node: root, route: host.root, host: host))
        defer { window.orderOut(nil) }
        pump()

        XCTAssertGreaterThan(hosting.fittingSize.width, 0)
        for name in ["PhaseLoop", "PhaseTrigger", "PhaseBad", "KeyframeLoop", "KeyframeTrigger", "KeyframeBad"] {
            XCTAssertTrue(drawn.contains(name), "Expected \(name) to render, got \(drawn)")
        }

        // Updating trigger locals should not crash or lose rendered views.
        host.write("1", to: "pulse_tick", on: host.root, moving: false)
        host.write("1", to: "kf_tick", on: host.root, moving: false)
        pump()
        XCTAssertGreaterThan(hosting.fittingSize.height, 0)
    }

    func testDefaultOneShotKeyframeAnimatorAnimatesPastInitialValueOnAppear() {
        var observedOffsets: [CGFloat] = []
        var views = Screens()
        views.register("OffsetProbe") { _, _ in
            Color.clear
                .frame(width: 20, height: 20)
                .background(
                    GeometryReader { proxy in
                        let minX = proxy.frame(in: .global).minX
                        Color.clear.onChange(of: minX, initial: true) { _, next in
                            observedOffsets.append(next)
                        }
                    }
                )
        }
        let host = makeHost(views: views)
        let root = makeNode("keyframe-animator", props: ["keyframes": "0.03 linear offset-x=40; 0.05 linear offset-x=40"], children: [
            makeNode("swift", text: "OffsetProbe"),
        ])

        let (window, hosting) = hostWindow(NodeView(node: root, route: host.root, host: host))
        defer { window.orderOut(nil) }
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        pump(12)

        XCTAssertFalse(observedOffsets.isEmpty, "probe should report initial geometry")
        let initialX = observedOffsets[0]
        let maxDelta = observedOffsets.map { abs($0 - initialX) }.max() ?? 0
        XCTAssertGreaterThan(
            maxDelta,
            10,
            "default no-trigger repeating=false keyframe-animator must animate past initialValue on appear, observed=\(observedOffsets)"
        )
    }

    func testStyledAccessibilityContentSlotsArePreservedAndRenderedCleanly() {
        var visualDraws = 0
        var slotChildDraws = 0
        var views = Screens()
        views.register("StyledChart") { _, _ -> Text in
            visualDraws += 1
            return Text("Chart")
        }
        views.register("StyledSlotProbe") { _, _ -> Text in
            slotChildDraws += 1
            return Text("Series A")
        }
        let host = makeHost(views: views)

        let styledChildrenSlot = makeNode(
            "accessibility-content",
            props: ["with": "accessibility-label Series Summary\naccessibility-hint Lists chart series"],
            children: [makeNode("swift", text: "StyledSlotProbe")]
        )
        let styledRepSlot = makeNode(
            "accessibility-content",
            props: ["with": "accessibility-label Meter Value"],
            children: [makeNode("text", text: "75 percent")]
        )
        let childrenNode = makeNode("accessibility-children", children: [
            makeNode("swift", text: "StyledChart"),
            styledChildrenSlot,
        ])
        let repNode = makeNode("accessibility-representation", children: [
            makeNode("text", text: "Visual Meter"),
            styledRepSlot,
        ])

        XCTAssertEqual(AccessibilitySlotSplit.split(childrenNode).slots, [styledChildrenSlot])
        XCTAssertEqual(AccessibilitySlotSplit.split(repNode).slots, [styledRepSlot])

        let root = makeNode("stack", props: ["axis": "vertical"], children: [childrenNode, repNode])
        let (window, hosting) = hostWindow(NodeView(node: root, route: host.root, host: host))
        defer { window.orderOut(nil) }
        pump()

        XCTAssertGreaterThan(hosting.fittingSize.width, 0)
        XCTAssertGreaterThan(visualDraws, 0)

        // Verify NodeView renders a styled accessibility-content node and its children cleanly.
        let (slotWindow, slotHosting) = hostWindow(NodeView(node: styledChildrenSlot, route: host.root, host: host))
        defer { slotWindow.orderOut(nil) }
        pump()
        XCTAssertGreaterThan(slotHosting.fittingSize.width, 0)
        XCTAssertGreaterThan(slotChildDraws, 0)
    }

    private final class VisualStateTracker {
        var tokens: [UUID] = []
    }

    private struct StatefulVisualProbe: View {
        @State private var token = UUID()
        let label: String
        let tracker: VisualStateTracker

        var body: some View {
            let _ = record()
            Text(label)
        }

        private func record() {
            if tracker.tokens.last != token {
                tracker.tokens.append(token)
            }
        }
    }

    private final class NodeHarnessModel: ObservableObject {
        @Published var node: Node
        init(node: Node) {
            self.node = node
        }
    }

    private struct NodeHarnessView: View {
        @ObservedObject var model: NodeHarnessModel
        let route: Route
        let host: AppHost

        var body: some View {
            NodeView(node: model.node, route: route, host: host)
        }
    }

    func testAccessibilitySlotsDistinguishOmittedFromEmptyAtRuntime() {
        for kind in ["accessibility-children", "accessibility-representation"] {
            let tracker = VisualStateTracker()
            var views = Screens()
            views.register("StatefulVisual") { _, _ in
                StatefulVisualProbe(label: kind, tracker: tracker)
            }
            let host = makeHost(views: views)

            func makeContainer(slot: Node?, extraLabel: String) -> Node {
                var children = [
                    makeNode("swift", id: "visual", text: "StatefulVisual"),
                    makeNode("text", id: "caption", text: extraLabel),
                ]
                if let slot {
                    children.append(slot)
                }
                return makeNode(kind, children: children)
            }

            // 1. Omitted accessibility-content renders visual content cleanly and preserves @State across updates.
            let omitted1 = makeContainer(slot: nil, extraLabel: "v1")
            XCTAssertFalse(AccessibilitySlotSplit.split(omitted1).hasSlot)
            let model = NodeHarnessModel(node: omitted1)
            let (window, hosting) = hostWindow(NodeHarnessView(model: model, route: host.root, host: host))
            defer { window.orderOut(nil) }
            pump()

            XCTAssertGreaterThan(hosting.fittingSize.width, 0)
            let omittedTokens = tracker.tokens
            XCTAssertFalse(omittedTokens.isEmpty, "\(kind) omitted slot should mount visual probe")

            model.node = makeContainer(slot: nil, extraLabel: "v2")
            pump()
            XCTAssertEqual(tracker.tokens, omittedTokens, "\(kind) staying omitted must preserve visual @State")

            // 2. Switching from omitted to empty accessibility-content {} enters the replacement branch (distinct from omitted).
            let emptySlot = makeNode("accessibility-content")
            let emptyNode = makeContainer(slot: emptySlot, extraLabel: "v3")
            XCTAssertTrue(AccessibilitySlotSplit.split(emptyNode).hasSlot)
            XCTAssertEqual(AccessibilitySlotSplit.split(emptyNode).slots, [emptySlot])

            model.node = emptyNode
            pump()
            XCTAssertGreaterThan(hosting.fittingSize.width, 0)
            let slotTokens = tracker.tokens
            XCTAssertGreaterThan(slotTokens.count, omittedTokens.count, "\(kind) empty accessibility-content {} must take the slot-replacement branch distinct from omitted")
            XCTAssertNotEqual(slotTokens.last, omittedTokens.last)

            // 3. Keeping accessibility-content declared (empty <-> populated) preserves visual @State.
            let populatedSlot = makeNode("accessibility-content", children: [makeNode("button", text: "Accessible Action")])
            model.node = makeContainer(slot: populatedSlot, extraLabel: "v4")
            pump()
            XCTAssertGreaterThan(hosting.fittingSize.width, 0)
            XCTAssertEqual(tracker.tokens, slotTokens, "\(kind) updating between empty and populated accessibility-content must preserve visual @State")

            model.node = makeContainer(slot: makeNode("accessibility-content"), extraLabel: "v5")
            pump()
            XCTAssertEqual(tracker.tokens, slotTokens, "\(kind) returning to empty accessibility-content {} must preserve visual @State")
        }
    }

    func testAccessibilityChildrenAndRepresentationViewsRenderVisualAndSlotNodes() {
        var visualRendered = 0
        var repVisualRendered = 0
        var views = Screens()
        views.register("VisualChart") { _, _ -> Text in
            visualRendered += 1
            return Text("Chart")
        }
        views.register("VisualMeter") { _, _ -> Text in
            repVisualRendered += 1
            return Text("Meter")
        }
        let host = makeHost(views: views)
        let root = makeNode("stack", props: ["axis": "vertical"], children: [
            makeNode("accessibility-children", children: [
                makeNode("swift", text: "VisualChart"),
                makeNode("accessibility-content", children: [
                    makeNode("button", text: "Series A"),
                    makeNode("button", text: "Series B"),
                ]),
            ]),
            makeNode("accessibility-representation", children: [
                makeNode("swift", text: "VisualMeter"),
                makeNode("accessibility-content", children: [
                    makeNode("progress", text: "Progress", props: ["value": "0.5", "total": "1"]),
                ]),
            ]),
            makeNode("accessibility-children", children: [
                makeNode("text", text: "Fallback without slot"),
            ]),
        ])

        let (window, hosting) = hostWindow(NodeView(node: root, route: host.root, host: host))
        defer { window.orderOut(nil) }
        pump()

        XCTAssertGreaterThan(hosting.fittingSize.width, 0)
        XCTAssertGreaterThan(visualRendered, 0)
        XCTAssertGreaterThan(repVisualRendered, 0)
    }

    func testTabViewCustomizationModifierAppliesWithIsolatedStoreAndDisabledNilKey() {
        let suiteName = "instant_record.tests.tab_customization.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: suiteName)
        defer { store?.removePersistentDomain(forName: suiteName) }

        let enabledView = Text("Enabled")
            .modifier(TabViewCustomizationModifier(storageKey: TabCustomizationSpec.storageKey("suite-tabs"), store: store))
        let (window1, hosting1) = hostWindow(enabledView)
        defer { window1.orderOut(nil) }
        pump()
        XCTAssertGreaterThan(hosting1.fittingSize.width, 0)

        let disabledView = Text("Disabled")
            .modifier(TabViewCustomizationModifier(storageKey: nil, store: store))
        let (window2, hosting2) = hostWindow(disabledView)
        defer { window2.orderOut(nil) }
        pump()
        XCTAssertGreaterThan(hosting2.fittingSize.width, 0)
        XCTAssertNil(store?.object(forKey: TabCustomizationSpec.disabledSentinelKey), "disabled modifier must not write sentinel key to storage")
    }
    #endif
}
