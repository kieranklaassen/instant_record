import Observation
import SwiftUI
import XCTest
@testable import InstantRecordNative

@MainActor
final class ScrollAndSearchModifiersTests: XCTestCase {
    // MARK: - on-scroll-visibility

    func testScrollVisibilitySpecParsesDefaultAndExplicitThresholdsAndRejectsInvalidInputs() {
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("mark_seen"),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.5, action: "mark_seen")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("  local:set seen true  "),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.5, action: "local:set seen true")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("+"),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.5, action: "+")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("-"),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.5, action: "-")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("+mark_seen"),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.5, action: "+mark_seen")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("-mark_seen"),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.5, action: "-mark_seen")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("+ mark_seen"),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.5, action: "+ mark_seen")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("- mark_seen"),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.5, action: "- mark_seen")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("infinity_scroll"),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.5, action: "infinity_scroll")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("nanometer"),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.5, action: "nanometer")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("0 mark_seen"),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.0, action: "mark_seen")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("-0 mark_seen"),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.0, action: "mark_seen")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec(".5 mark_seen"),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.5, action: "mark_seen")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("0.25 mark_seen"),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.25, action: "mark_seen")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("5e-1 mark_seen"),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.5, action: "mark_seen")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("  0.75   local:set seen true  "),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.75, action: "local:set seen true")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("1 mark_seen"),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 1.0, action: "mark_seen")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("1. mark_seen"),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 1.0, action: "mark_seen")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollVisibilitySpec("1.0 mark_seen"),
            ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 1.0, action: "mark_seen")
        )

        let invalid = [
            "", "   ", "0.5", "0.5   ",
            "-0.01 mark_seen", "-0.1 mark_seen", "-1 mark_seen",
            "1.01 mark_seen", "1.5 mark_seen", "2 mark_seen",
            "nan", "nan mark_seen", "NaN mark_seen", "+nan mark_seen", "-nan mark_seen",
            "snan", "snan mark_seen", "sNaN mark_seen", "+snan mark_seen", "-sNaN mark_seen",
            "nan(123)", "nan(123) mark_seen", "-nan(123) mark_seen", "nan() mark_seen",
            "snan(123) mark_seen", "sNaN(abc) mark_seen",
            "inf", "inf mark_seen", "-inf mark_seen", "+inf mark_seen",
            "infinity mark_seen", "-infinity mark_seen", "-Infinity mark_seen", "+Infinity mark_seen",
            "1e309 mark_seen", "1E-1 mark_seen",
            "+0.5 mark_seen", "0x0.8p0 mark_seen", "0.5pt mark_seen",
        ]
        for bad in invalid {
            XCTAssertNil(
                ScrollAndSearchModifiers.scrollVisibilitySpec(bad),
                "Expected nil scrollVisibilitySpec for \(bad.debugDescription)"
            )
        }
    }

    func testScrollVisibilityDispatcherFormatsValuesAndDeduplicatesConsecutiveReports() {
        let spec = ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.5, action: "mark_seen")
        XCTAssertEqual(spec.values(visible: true), ["visible": "true"])
        XCTAssertEqual(spec.values(visible: false), ["visible": "false"])

        var dispatcher = ScrollAndSearchModifiers.ScrollVisibilityDispatcher()
        var recorded: [(String, [String: String])] = []
        let record: (String, [String: String]) -> Void = { recorded.append(($0, $1)) }

        XCTAssertTrue(dispatcher.handle(spec: spec, visible: true, perform: record))
        XCTAssertFalse(dispatcher.handle(spec: spec, visible: true, perform: record))
        XCTAssertTrue(dispatcher.handle(spec: spec, visible: false, perform: record))
        XCTAssertFalse(dispatcher.handle(spec: spec, visible: false, perform: record))
        XCTAssertTrue(dispatcher.handle(spec: spec, visible: true, perform: record))

        let other = ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.5, action: "other_seen")
        XCTAssertTrue(dispatcher.handle(spec: other, visible: true, perform: record))

        XCTAssertEqual(recorded.count, 4)
        XCTAssertEqual(recorded[0].0, "mark_seen")
        XCTAssertEqual(recorded[0].1, ["visible": "true"])
        XCTAssertEqual(recorded[1].1, ["visible": "false"])
        XCTAssertEqual(recorded[2].1, ["visible": "true"])
        XCTAssertEqual(recorded[3].0, "other_seen")
        XCTAssertEqual(recorded[3].1, ["visible": "true"])
    }

    // MARK: - on-scroll-phase

    func testScrollPhaseSpecParsesActionsAndLocalsAndRejectsMalformedInputs() {
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollPhaseSpec("scroll_phase_changed"),
            .action("scroll_phase_changed")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollPhaseSpec("  local:set scrolling true  "),
            .action("local:set scrolling true")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollPhaseSpec("$phase"),
            .local("phase")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollPhaseSpec("  $scroll_phase  "),
            .local("scroll_phase")
        )

        for bad in ["", "   ", "$", "$two words", "$a;b"] {
            XCTAssertNil(
                ScrollAndSearchModifiers.scrollPhaseSpec(bad),
                "Expected nil scrollPhaseSpec for \(bad.debugDescription)"
            )
        }
    }

    func testScrollPhaseValueMapsAllSwiftUIScrollPhases() {
        if #available(iOS 18, macOS 15, *) {
            XCTAssertEqual(ScrollAndSearchModifiers.ScrollPhaseValue(.idle).rawValue, "idle")
            XCTAssertEqual(ScrollAndSearchModifiers.ScrollPhaseValue(.tracking).rawValue, "tracking")
            XCTAssertEqual(ScrollAndSearchModifiers.ScrollPhaseValue(.interacting).rawValue, "interacting")
            XCTAssertEqual(ScrollAndSearchModifiers.ScrollPhaseValue(.decelerating).rawValue, "decelerating")
            XCTAssertEqual(ScrollAndSearchModifiers.ScrollPhaseValue(.animating).rawValue, "animating")
        }
    }

    func testScrollPhaseDispatcherSuppressesNoOpAndDuplicatePhasesAndSupportsLocalForm() {
        let actionSpec = ScrollAndSearchModifiers.ScrollPhaseSpec.action("phase_changed")
        var dispatcher = ScrollAndSearchModifiers.ScrollPhaseDispatcher()
        var recorded: [(String, [String: String])] = []
        let record: (String, [String: String]) -> Void = { recorded.append(($0, $1)) }

        // Same old and new phase is ignored.
        XCTAssertFalse(dispatcher.handle(spec: actionSpec, old: .idle, new: .idle, perform: record))
        XCTAssertTrue(recorded.isEmpty)

        // Distinct transitions dispatch with old and phase payloads.
        XCTAssertTrue(dispatcher.handle(spec: actionSpec, old: .idle, new: .tracking, perform: record))
        XCTAssertFalse(dispatcher.handle(spec: actionSpec, old: .idle, new: .tracking, perform: record))
        XCTAssertTrue(dispatcher.handle(spec: actionSpec, old: .tracking, new: .interacting, perform: record))
        XCTAssertTrue(dispatcher.handle(spec: actionSpec, old: .interacting, new: .decelerating, perform: record))
        XCTAssertTrue(dispatcher.handle(spec: actionSpec, old: .decelerating, new: .animating, perform: record))
        XCTAssertTrue(dispatcher.handle(spec: actionSpec, old: .animating, new: .idle, perform: record))

        XCTAssertEqual(recorded.count, 5)
        XCTAssertEqual(recorded[0].0, "phase_changed")
        XCTAssertEqual(recorded[0].1, ["old": "idle", "phase": "tracking"])
        XCTAssertEqual(recorded[1].1, ["old": "tracking", "phase": "interacting"])
        XCTAssertEqual(recorded[2].1, ["old": "interacting", "phase": "decelerating"])
        XCTAssertEqual(recorded[3].1, ["old": "decelerating", "phase": "animating"])
        XCTAssertEqual(recorded[4].1, ["old": "animating", "phase": "idle"])

        // Switching to $local spec writes local:set immediately.
        let localSpec = ScrollAndSearchModifiers.ScrollPhaseSpec.local("scroll_phase")
        XCTAssertTrue(dispatcher.handle(spec: localSpec, old: .idle, new: .tracking, perform: record))
        XCTAssertEqual(recorded.count, 6)
        XCTAssertEqual(recorded[5].0, "local:set scroll_phase tracking")
        XCTAssertEqual(recorded[5].1, [:])
    }

    // MARK: - on-geometry

    func testGeometrySpecQuantizationAndDispatcherGuardFiniteRangeAndDeduplicateJitter() {
        XCTAssertEqual(
            ScrollAndSearchModifiers.geometrySpec("measured"),
            ScrollAndSearchModifiers.GeometrySpec(action: "measured")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.geometrySpec("  local:set sized true  "),
            ScrollAndSearchModifiers.GeometrySpec(action: "local:set sized true")
        )
        XCTAssertNil(ScrollAndSearchModifiers.geometrySpec(""))
        XCTAssertNil(ScrollAndSearchModifiers.geometrySpec("   "))

        // Quantization rounds to nearest whole point and rejects non-finite, negative, or huge values.
        XCTAssertEqual(
            ScrollAndSearchModifiers.QuantizedSize(cgSize: CGSize(width: 120.333, height: 48.666)),
            ScrollAndSearchModifiers.QuantizedSize(width: 120, height: 49)
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.QuantizedSize(cgSize: CGSize(width: 0, height: 0)),
            ScrollAndSearchModifiers.QuantizedSize(width: 0, height: 0)
        )
        XCTAssertNil(ScrollAndSearchModifiers.QuantizedSize(cgSize: CGSize(width: CGFloat.nan, height: 40)))
        XCTAssertNil(ScrollAndSearchModifiers.QuantizedSize(cgSize: CGSize(width: 40, height: CGFloat.infinity)))
        XCTAssertNil(ScrollAndSearchModifiers.QuantizedSize(cgSize: CGSize(width: -CGFloat.infinity, height: 40)))
        XCTAssertNil(ScrollAndSearchModifiers.QuantizedSize(cgSize: CGSize(width: -1, height: 40)))
        XCTAssertNil(ScrollAndSearchModifiers.QuantizedSize(cgSize: CGSize(width: 1e20, height: 40)))
        XCTAssertNil(ScrollAndSearchModifiers.QuantizedSize(cgSize: CGSize(width: 1_000_001, height: 40)))

        let spec = ScrollAndSearchModifiers.GeometrySpec(action: "resized")
        var dispatcher = ScrollAndSearchModifiers.GeometryDispatcher()
        var recorded: [(String, [String: String])] = []
        let record: (String, [String: String]) -> Void = { recorded.append(($0, $1)) }

        // Non-finite nil size is ignored.
        XCTAssertFalse(dispatcher.handle(spec: spec, size: nil, perform: record))
        XCTAssertTrue(recorded.isEmpty)

        // Initial measurement includes width and height without old_width / old_height.
        let initial = ScrollAndSearchModifiers.QuantizedSize(cgSize: CGSize(width: 120.2, height: 48.1))
        XCTAssertTrue(dispatcher.handle(spec: spec, size: initial, perform: record))
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded[0].0, "resized")
        XCTAssertEqual(recorded[0].1, ["width": "120", "height": "48"])

        // Sub-pixel jitter that rounds to the same whole-point size is deduplicated.
        let jitter = ScrollAndSearchModifiers.QuantizedSize(cgSize: CGSize(width: 120.49, height: 47.6))
        XCTAssertFalse(dispatcher.handle(spec: spec, size: jitter, perform: record))
        XCTAssertEqual(recorded.count, 1)

        // Real resize dispatches with old_width and old_height.
        let resized = ScrollAndSearchModifiers.QuantizedSize(cgSize: CGSize(width: 240.0, height: 64.0))
        XCTAssertTrue(dispatcher.handle(spec: spec, size: resized, perform: record))
        XCTAssertEqual(recorded.count, 2)
        XCTAssertEqual(
            recorded[1].1,
            ["width": "240", "height": "64", "old_width": "120", "old_height": "48"]
        )

        // Switching to a different action dispatches cleanly without carrying the prior action's old size.
        let other = ScrollAndSearchModifiers.GeometrySpec(action: "other_resized")
        XCTAssertTrue(dispatcher.handle(spec: other, size: resized, perform: record))
        XCTAssertEqual(recorded.count, 3)
        XCTAssertEqual(recorded[2].0, "other_resized")
        XCTAssertEqual(recorded[2].1, ["width": "240", "height": "64"])
    }

    // MARK: - find-navigator

    func testFindNavigatorSpecParsesLocalKeyAndAvoidsRedundantWrites() {
        XCTAssertEqual(
            ScrollAndSearchModifiers.findNavigatorSpec("finding"),
            ScrollAndSearchModifiers.FindNavigatorSpec(local: "finding")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.findNavigatorSpec("  show_find  "),
            ScrollAndSearchModifiers.FindNavigatorSpec(local: "show_find")
        )

        for bad in ["", "   ", "two words", "a\tb"] {
            XCTAssertNil(
                ScrollAndSearchModifiers.findNavigatorSpec(bad),
                "Expected nil findNavigatorSpec for \(bad.debugDescription)"
            )
        }

        let spec = ScrollAndSearchModifiers.FindNavigatorSpec(local: "finding")
        XCTAssertTrue(spec.isPresented(for: "true"))
        XCTAssertFalse(spec.isPresented(for: "false"))
        XCTAssertFalse(spec.isPresented(for: ""))
        XCTAssertFalse(spec.isPresented(for: "yes"))

        XCTAssertEqual(spec.nextStoredValue(presented: true, currentStoredValue: ""), "true")
        XCTAssertEqual(spec.nextStoredValue(presented: true, currentStoredValue: "false"), "true")
        XCTAssertNil(spec.nextStoredValue(presented: true, currentStoredValue: "true"))

        XCTAssertEqual(spec.nextStoredValue(presented: false, currentStoredValue: "true"), "false")
        XCTAssertEqual(spec.nextStoredValue(presented: false, currentStoredValue: ""), "false")
        XCTAssertNil(spec.nextStoredValue(presented: false, currentStoredValue: "false"))
    }

    func testFindNavigatorStylePlanResolvesLastValidEntryAndIgnoresInvalidOnes() {
        let firstSpec = ScrollAndSearchModifiers.FindNavigatorSpec(local: "first_find")
        let secondSpec = ScrollAndSearchModifiers.FindNavigatorSpec(local: "second_find")

        XCTAssertNil(ScrollAndSearchModifiers.FindNavigatorStylePlan.resolve(from: []))
        XCTAssertNil(
            ScrollAndSearchModifiers.FindNavigatorStylePlan.resolve(
                from: Modified.parse("padding 8\nfind-navigator two words\nfind-navigator")
            )
        )

        XCTAssertEqual(
            ScrollAndSearchModifiers.FindNavigatorStylePlan.resolve(from: Modified.parse("find-navigator first_find")),
            ScrollAndSearchModifiers.FindNavigatorStylePlan(spec: firstSpec, anchorIndex: 0)
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.FindNavigatorStylePlan.resolve(
                from: Modified.parse("padding 8\nfind-navigator first_find\ncorner 12\nfind-navigator second_find")
            ),
            ScrollAndSearchModifiers.FindNavigatorStylePlan(spec: secondSpec, anchorIndex: 3)
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.FindNavigatorStylePlan.resolve(
                from: Modified.parse("find-navigator first_find\nfind-navigator two words")
            ),
            ScrollAndSearchModifiers.FindNavigatorStylePlan(spec: firstSpec, anchorIndex: 0)
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.FindNavigatorStylePlan.resolve(
                from: Modified.parse("find-navigator\nfind-navigator first_find\nfind-navigator second_find\nfind-navigator bad key")
            ),
            ScrollAndSearchModifiers.FindNavigatorStylePlan(spec: secondSpec, anchorIndex: 2)
        )
    }

    // MARK: - search-focused

    func testSearchFocusStylePlanResolvesLastValidEntryAndIgnoresInvalidOnes() {
        let boolSpec = InteractiveModifiers.FocusSpec(local: "search_active", matchValue: nil)
        let matchSpec = InteractiveModifiers.FocusSpec(local: "active", matchValue: "search")

        XCTAssertNil(ScrollAndSearchModifiers.SearchFocusStylePlan.resolve(from: []))
        XCTAssertNil(ScrollAndSearchModifiers.SearchFocusStylePlan.resolve(from: Modified.parse("padding 8\nsearch-focused bad=")))

        XCTAssertEqual(
            ScrollAndSearchModifiers.SearchFocusStylePlan.resolve(from: Modified.parse("search-focused search_active")),
            ScrollAndSearchModifiers.SearchFocusStylePlan(focusSpec: boolSpec, anchorIndex: 0)
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.SearchFocusStylePlan.resolve(from: Modified.parse("search-focused active=search")),
            ScrollAndSearchModifiers.SearchFocusStylePlan(focusSpec: matchSpec, anchorIndex: 0)
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.SearchFocusStylePlan.resolve(
                from: Modified.parse("padding 8\nsearch-focused search_active\ncorner 12\nsearch-focused active=search")
            ),
            ScrollAndSearchModifiers.SearchFocusStylePlan(focusSpec: matchSpec, anchorIndex: 3)
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.SearchFocusStylePlan.resolve(
                from: Modified.parse("search-focused active=search\nsearch-focused invalid=")
            ),
            ScrollAndSearchModifiers.SearchFocusStylePlan(focusSpec: matchSpec, anchorIndex: 0)
        )
    }

    // MARK: - coordinate-space

    func testCoordinateSpaceNameTrimsNonEmptyAndRejectsBlank() {
        XCTAssertEqual(ScrollAndSearchModifiers.coordinateSpaceName("letters-scroll"), "letters-scroll")
        XCTAssertEqual(ScrollAndSearchModifiers.coordinateSpaceName("  main scroll  "), "main scroll")
        XCTAssertNil(ScrollAndSearchModifiers.coordinateSpaceName(""))
        XCTAssertNil(ScrollAndSearchModifiers.coordinateSpaceName("   \n\t  "))
    }

    // MARK: - Fast-path and Widget exclusions

    func testScrollAndSearchModifiersBypassFastPathsAndAreExcludedFromWidgets() {
        let styles = [
            "on-scroll-visibility 0.5 mark_seen",
            "on-scroll-target-visibility 0.5 targets_seen",
            "on-scroll-phase scroll_phase_changed",
            "on-scroll-geometry scroll_moved",
            "on-geometry measured",
            "find-navigator finding",
            "search-focused search_active",
            "coordinate-space letters-scroll",
        ]

        for style in styles {
            let entries = Modified.parse(style)
            XCTAssertEqual(entries.count, 1)
            XCTAssertNil(ParsedStyle.BoxSpec.match(entries[...]), "\(style) must not match BoxSpec")
            XCTAssertNil(ParsedStyle.TypographySpec.match(entries[...]), "\(style) must not match TypographySpec")
            XCTAssertNil(TextNodeStyle.consumableBit(for: entries[0]), "\(style) must not be TextNodeStyle-consumable")
            XCTAssertFalse(WidgetNodeView.modifiers.contains(entries[0].name), "\(style) must not be in WidgetNodeView.modifiers")

            let textNode = Node(kind: "text", id: "", text: "Hi", action: "", params: [:], args: [:], props: ["with": style], children: [])
            XCTAssertFalse(FastListNode.isTextOrDate(textNode), "\(style) must exclude text from FastListNode.isTextOrDate")
            XCTAssertFalse(FastListNode.isTextOrOpacityText(textNode), "\(style) must exclude text from FastListNode.isTextOrOpacityText")
            XCTAssertFalse(FastListNode.isPillText(textNode), "\(style) must exclude text from FastListNode.isPillText")

            let rowNode = Node(
                kind: "row",
                id: "r1",
                text: "",
                action: "",
                params: [:],
                args: [:],
                props: ["link": "letter", "with": style],
                children: [
                    Node(kind: "text", id: "", text: "A", action: "", params: [:], args: [:], props: [:], children: []),
                    Node(kind: "text", id: "", text: "B", action: "", params: [:], args: [:], props: [:], children: []),
                ]
            )
            XCTAssertFalse(FastListNode.isLinkedTwoTextRow(rowNode), "\(style) must exclude row from FastListNode.isLinkedTwoTextRow")
            XCTAssertFalse(FastListNode.isCardBoxRow(rowNode), "\(style) must exclude row from FastListNode.isCardBoxRow")
        }
    }

    func testOffscreenRenderingWithoutHostIsSafeAndProducesImage() {
        let styles = Modified.parse("""
        on-scroll-visibility 0.5 mark_seen
        on-scroll-visibility bad_threshold_nan
        on-scroll-visibility nan mark_seen
        on-scroll-phase scroll_phase_changed
        on-scroll-phase $phase
        on-scroll-phase $bad key
        on-geometry measured
        on-geometry
        find-navigator finding
        find-navigator two words
        search-focused search_active
        search-focused active=search
        search-focused bad=
        coordinate-space letters-scroll
        coordinate-space
        """)
        let view = Text("Offscreen")
            .modifier(Modified(list: styles) { _ in })
            .environment(\.theme, .system)
        let renderer = ImageRenderer(content: view)
        XCTAssertNotNil(renderer.cgImage)
    }

    // MARK: - Live SwiftUI View Integration

    #if os(macOS)
    private func makeHost(engine: FakeEngine = FakeEngine()) -> AppHost {
        let host = AppHost(
            engine: engine,
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: "test.sqlite", endpoint: "https://example.test") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        host.start()
        return host
    }

    private final class NodeBox: ObservableObject {
        @Published var node: Node
        init(_ node: Node) { self.node = node }
    }

    private struct HostedNodeBox: View {
        @ObservedObject var box: NodeBox
        let route: Route
        let host: AppHost

        var body: some View {
            NodeView(node: box.node, route: route, host: host)
                .environment(\.theme, .system)
        }
    }

    func testOnGeometryReportsInitialSizeAndResizeWithoutLayoutLoop() {
        let engine = FakeEngine()
        let host = makeHost(engine: engine)
        let route = host.root

        func makeBox(width: String, height: String) -> Node {
            Node(
                kind: "text",
                id: "box",
                text: "Measured",
                action: "",
                params: [:],
                args: ["slot": "header"],
                props: ["with": "width \(width)\nheight \(height)\non-geometry measured"],
                children: []
            )
        }

        let model = NodeBox(makeBox(width: "120", height: "48"))
        let (window, hosting) = hostInWindow(
            HostedNodeBox(box: model, route: route, host: host),
            width: 300,
            height: 200
        )
        defer { window.orderOut(nil) }

        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        let initialActions = engine.calls.filter { $0.hasPrefix("action ") }
        XCTAssertEqual(initialActions.count, 1, "Expected 1 initial geometry action, got: \(initialActions)")
        XCTAssertTrue(initialActions[0].contains("measured"), "Expected measured action: \(initialActions[0])")
        XCTAssertTrue(initialActions[0].contains("slot=header"), "Expected node.args forwarded: \(initialActions[0])")
        XCTAssertTrue(initialActions[0].contains("width=120"), "Expected width=120: \(initialActions[0])")
        XCTAssertTrue(initialActions[0].contains("height=48"), "Expected height=48: \(initialActions[0])")
        XCTAssertFalse(initialActions[0].contains("old_width="), "Initial geometry report must omit old_width: \(initialActions[0])")

        // Additional layout ticks at the same size must not re-fire.
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }.count, 1)

        // Resizing fires once with old_width and old_height while preserving view identity.
        model.node = makeBox(width: "200", height: "64")
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        let afterResize = engine.calls.filter { $0.hasPrefix("action ") }
        XCTAssertEqual(afterResize.count, 2, "Expected 2 geometry actions after resize, got: \(afterResize)")
        XCTAssertTrue(afterResize[1].contains("width=200"), "Expected width=200: \(afterResize[1])")
        XCTAssertTrue(afterResize[1].contains("height=64"), "Expected height=64: \(afterResize[1])")
        XCTAssertTrue(afterResize[1].contains("old_width=120"), "Expected old_width=120: \(afterResize[1])")
        XCTAssertTrue(afterResize[1].contains("old_height=48"), "Expected old_height=48: \(afterResize[1])")

        // No feedback loop after resize settles.
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }.count, 2)
    }

    func testOnGeometryWithLocalActionUpdatesLocalCleanlyWithoutLoop() {
        let engine = FakeEngine()
        let host = makeHost(engine: engine)
        let route = host.root
        host.locals.of(route).declare("measured false")

        let node = Node(
            kind: "text",
            id: "local-geo",
            text: "Local",
            action: "",
            params: [:],
            args: [:],
            props: ["with": "width 90\nheight 32\non-geometry local:set measured true"],
            children: []
        )

        let (window, hosting) = hostInWindow(
            NodeView(node: node, route: route, host: host).environment(\.theme, .system),
            width: 240,
            height: 120
        )
        defer { window.orderOut(nil) }

        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        XCTAssertEqual(host.local("measured", on: route), "true")
    }

    func testScrollVisibilityPhaseCoordinateSpaceAndSearchFindMountCleanlyInNodeView() {
        let engine = FakeEngine()
        let host = makeHost(engine: engine)
        let route = host.root
        host.locals.of(route).declare("scroll_phase idle\nfinding false\nsearch_active")

        let nav = Node(
            kind: "navigation",
            id: "root-nav",
            text: "",
            action: "",
            params: [:],
            args: [:],
            props: ["title": "Letters", "with": "search-focused search_active\nfind-navigator finding"],
            children: [
                Node(
                    kind: "scroll",
                    id: "main-scroll",
                    text: "",
                    action: "",
                    params: [:],
                    args: [:],
                    props: ["with": "coordinate-space letters-scroll\non-scroll-phase $scroll_phase"],
                    children: [
                        Node(
                            kind: "text",
                            id: "item-zero",
                            text: "Zero threshold",
                            action: "",
                            params: [:],
                            args: ["item": "zero"],
                            props: ["with": "height 40\non-scroll-visibility 0 mark_zero"],
                            children: []
                        ),
                        Node(
                            kind: "text",
                            id: "item-half",
                            text: "Half threshold",
                            action: "",
                            params: [:],
                            args: ["item": "half"],
                            props: ["with": "height 40\non-scroll-visibility 0.5 mark_half"],
                            children: []
                        ),
                    ]
                ),
                Node(
                    kind: "search-bar",
                    id: "sb",
                    text: "Search letters",
                    action: "find",
                    params: [:],
                    args: [:],
                    props: ["name": "q"],
                    children: []
                ),
            ]
        )

        let (window, hosting) = hostInWindow(
            NavigationStack {
                NodeView(node: nav, route: route, host: host)
            }
            .environment(\.theme, .system),
            width: 360,
            height: 280
        )
        defer { window.orderOut(nil) }

        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        // Undeclared/empty search_active must not be spuriously overwritten on mount.
        XCTAssertEqual(host.local("search_active", on: route), "")
        XCTAssertEqual(host.local("finding", on: route), "false")

        // Toggling find-navigator local state syncs cleanly without loops.
        host.write("true", to: "finding", on: route, moving: false)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(host.local("finding", on: route), "true")

        host.write("false", to: "finding", on: route, moving: false)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(host.local("finding", on: route), "false")

        // Toggling search-focused local state syncs cleanly without loops.
        host.write("true", to: "search_active", on: route, moving: false)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(host.local("search_active", on: route), "true")

        host.write("false", to: "search_active", on: route, moving: false)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(host.local("search_active", on: route), "false")
    }

    func testDuplicateFindNavigatorResolvesLastValidEntryCleanlyInLiveNodeView() {
        let engine = FakeEngine()
        let host = makeHost(engine: engine)
        let route = host.root
        host.locals.of(route).declare("first_find true\nsecond_find false")

        func makeNav(with style: String) -> Node {
            Node(
                kind: "navigation",
                id: "dup-find-nav",
                text: "",
                action: "",
                params: [:],
                args: [:],
                props: ["title": "Notes", "with": style],
                children: [
                    Node(kind: "text", id: "body", text: "Hello", action: "", params: [:], args: [:], props: [:], children: []),
                ]
            )
        }

        // Duplicate valid entries plus a trailing invalid entry: only `second_find` attaches.
        let model = NodeBox(makeNav(with: "find-navigator first_find\nfind-navigator second_find\nfind-navigator two words"))
        let (window, hosting) = hostInWindow(
            NavigationStack {
                HostedNodeBox(box: model, route: route, host: host)
            }
            .environment(\.theme, .system),
            width: 320,
            height: 220
        )
        defer { window.orderOut(nil) }

        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        XCTAssertEqual(host.local("first_find", on: route), "true")
        XCTAssertEqual(host.local("second_find", on: route), "false")

        // Toggling the winning local syncs cleanly without disturbing the overridden local.
        host.write("true", to: "second_find", on: route, moving: false)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(host.local("second_find", on: route), "true")
        XCTAssertEqual(host.local("first_find", on: route), "true")

        host.write("false", to: "second_find", on: route, moving: false)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(host.local("second_find", on: route), "false")
        XCTAssertEqual(host.local("first_find", on: route), "true")

        // Dropping the second entry lets `first_find` become the sole active anchor cleanly.
        model.node = makeNav(with: "find-navigator first_find\nfind-navigator two words")
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(host.local("first_find", on: route), "true")
        XCTAssertEqual(host.local("second_find", on: route), "false")
    }
    #endif

    // MARK: - on-scroll-target-visibility

    func testScrollTargetVisibilityDispatcherEncodesIDsAndDeduplicatesConsecutiveSnapshots() {
        XCTAssertEqual(
            ScrollAndSearchModifiers.ScrollTargetVisibilityDispatcher.encodeIDs([]),
            "[]"
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.ScrollTargetVisibilityDispatcher.encodeIDs(["a/1", "quote\"2", "café"]),
            #"["a/1","quote\"2","café"]"#
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.ScrollTargetVisibilityDispatcher.values(ids: ["a1", "b2"]),
            ["ids": #"["a1","b2"]"#, "count": "2"]
        )

        let spec = ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.5, action: "targets_seen")
        var dispatcher = ScrollAndSearchModifiers.ScrollTargetVisibilityDispatcher()
        var recorded: [(String, [String: String])] = []
        let record: (String, [String: String]) -> Void = { recorded.append(($0, $1)) }

        XCTAssertTrue(dispatcher.handle(spec: spec, ids: ["a1", "b2"], perform: record))
        XCTAssertFalse(dispatcher.handle(spec: spec, ids: ["a1", "b2"], perform: record))
        // Order change is a distinct snapshot.
        XCTAssertTrue(dispatcher.handle(spec: spec, ids: ["b2", "a1"], perform: record))
        // Empty visible set dispatches cleanly.
        XCTAssertTrue(dispatcher.handle(spec: spec, ids: [], perform: record))
        XCTAssertFalse(dispatcher.handle(spec: spec, ids: [], perform: record))

        // Action change dispatches even for the same ID snapshot.
        let otherSpec = ScrollAndSearchModifiers.ScrollVisibilitySpec(threshold: 0.25, action: "other_targets")
        XCTAssertTrue(dispatcher.handle(spec: otherSpec, ids: [], perform: record))

        XCTAssertEqual(recorded.count, 4)
        XCTAssertEqual(recorded[0].0, "targets_seen")
        XCTAssertEqual(recorded[0].1, ["ids": #"["a1","b2"]"#, "count": "2"])
        XCTAssertEqual(recorded[1].1, ["ids": #"["b2","a1"]"#, "count": "2"])
        XCTAssertEqual(recorded[2].1, ["ids": "[]", "count": "0"])
        XCTAssertEqual(recorded[3].0, "other_targets")
        XCTAssertEqual(recorded[3].1, ["ids": "[]", "count": "0"])
    }

    // MARK: - on-scroll-geometry

    func testQuantizedScrollGeometryRoundsGuardsRangeAndRejectsInvalidInputs() {
        XCTAssertEqual(
            ScrollAndSearchModifiers.QuantizedScrollGeometry(
                contentOffset: CGPoint(x: -12.4, y: 120.6),
                visibleSize: CGSize(width: 375.2, height: 667.8),
                contentSize: CGSize(width: 375.0, height: 2400.4)
            ),
            ScrollAndSearchModifiers.QuantizedScrollGeometry(
                x: -12, y: 121, width: 375, height: 668, contentWidth: 375, contentHeight: 2400
            )
        )

        // -0.0 and exact bounds normalize cleanly.
        XCTAssertEqual(
            ScrollAndSearchModifiers.QuantizedScrollGeometry(
                contentOffset: CGPoint(x: -0.0, y: -1_000_000),
                visibleSize: CGSize(width: 0, height: 1_000_000),
                contentSize: CGSize(width: 1_000_000, height: 0)
            ),
            ScrollAndSearchModifiers.QuantizedScrollGeometry(
                x: 0, y: -1_000_000, width: 0, height: 1_000_000, contentWidth: 1_000_000, contentHeight: 0
            )
        )

        // Rejects non-finite values, out-of-range offsets, and negative dimensions.
        XCTAssertNil(ScrollAndSearchModifiers.QuantizedScrollGeometry(
            contentOffset: CGPoint(x: CGFloat.nan, y: 0),
            visibleSize: CGSize(width: 100, height: 100),
            contentSize: CGSize(width: 100, height: 100)
        ))
        XCTAssertNil(ScrollAndSearchModifiers.QuantizedScrollGeometry(
            contentOffset: CGPoint(x: 0, y: CGFloat.infinity),
            visibleSize: CGSize(width: 100, height: 100),
            contentSize: CGSize(width: 100, height: 100)
        ))
        XCTAssertNil(ScrollAndSearchModifiers.QuantizedScrollGeometry(
            contentOffset: CGPoint(x: 1_000_000.6, y: 0),
            visibleSize: CGSize(width: 100, height: 100),
            contentSize: CGSize(width: 100, height: 100)
        ))
        XCTAssertNil(ScrollAndSearchModifiers.QuantizedScrollGeometry(
            contentOffset: CGPoint(x: 0, y: -1_000_000.6),
            visibleSize: CGSize(width: 100, height: 100),
            contentSize: CGSize(width: 100, height: 100)
        ))
        XCTAssertNil(ScrollAndSearchModifiers.QuantizedScrollGeometry(
            contentOffset: .zero,
            visibleSize: CGSize(width: -1, height: 100),
            contentSize: CGSize(width: 100, height: 100)
        ))
        XCTAssertNil(ScrollAndSearchModifiers.QuantizedScrollGeometry(
            contentOffset: .zero,
            visibleSize: CGSize(width: 100, height: 100),
            contentSize: CGSize(width: 100, height: -0.5)
        ))
        XCTAssertNil(ScrollAndSearchModifiers.QuantizedScrollGeometry(
            contentOffset: .zero,
            visibleSize: CGSize(width: 1_000_001, height: 100),
            contentSize: CGSize(width: 100, height: 100)
        ))
        XCTAssertNil(ScrollAndSearchModifiers.QuantizedScrollGeometry(
            contentOffset: .zero,
            visibleSize: CGSize(width: 100, height: 100),
            contentSize: CGSize(width: 100, height: 1_000_001)
        ))

        if #available(iOS 18, macOS 15, *) {
            let swiftUIGeometry = ScrollGeometry(
                contentOffset: CGPoint(x: 10.4, y: 42.6),
                contentSize: CGSize(width: 320, height: 1200),
                contentInsets: EdgeInsets(),
                containerSize: CGSize(width: 320, height: 480)
            )
            XCTAssertEqual(
                ScrollAndSearchModifiers.QuantizedScrollGeometry(swiftUIGeometry),
                ScrollAndSearchModifiers.QuantizedScrollGeometry(
                    x: 10, y: 43, width: 320, height: 480, contentWidth: 320, contentHeight: 1200
                )
            )
        }
    }

    func testScrollGeometrySpecAndDispatcherFormatValuesAndDeduplicate() {
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollGeometrySpec("scroll_moved"),
            ScrollAndSearchModifiers.ScrollGeometrySpec(action: "scroll_moved")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.scrollGeometrySpec("  local:set scrolled true  "),
            ScrollAndSearchModifiers.ScrollGeometrySpec(action: "local:set scrolled true")
        )
        XCTAssertNil(ScrollAndSearchModifiers.scrollGeometrySpec(""))
        XCTAssertNil(ScrollAndSearchModifiers.scrollGeometrySpec("   "))

        let spec = ScrollAndSearchModifiers.ScrollGeometrySpec(action: "scroll_moved")
        let first = ScrollAndSearchModifiers.QuantizedScrollGeometry(
            x: 0, y: 40, width: 320, height: 500, contentWidth: 320, contentHeight: 1600
        )
        let second = ScrollAndSearchModifiers.QuantizedScrollGeometry(
            x: 0, y: 80, width: 320, height: 500, contentWidth: 320, contentHeight: 1600
        )

        var dispatcher = ScrollAndSearchModifiers.ScrollGeometryDispatcher()
        var recorded: [(String, [String: String])] = []
        let record: (String, [String: String]) -> Void = { recorded.append(($0, $1)) }

        // Nil geometry is ignored without mutating state.
        XCTAssertFalse(dispatcher.handle(spec: spec, geometry: nil, perform: record))
        XCTAssertTrue(dispatcher.handle(spec: spec, geometry: first, perform: record))
        XCTAssertFalse(dispatcher.handle(spec: spec, geometry: first, perform: record))
        XCTAssertFalse(dispatcher.handle(spec: spec, geometry: nil, perform: record))
        XCTAssertFalse(dispatcher.handle(spec: spec, geometry: first, perform: record))
        XCTAssertTrue(dispatcher.handle(spec: spec, geometry: second, perform: record))

        let otherSpec = ScrollAndSearchModifiers.ScrollGeometrySpec(action: "other_scroll")
        XCTAssertTrue(dispatcher.handle(spec: otherSpec, geometry: second, perform: record))

        XCTAssertEqual(recorded.count, 3)
        XCTAssertEqual(recorded[0].0, "scroll_moved")
        XCTAssertEqual(
            recorded[0].1,
            [
                "x": "0",
                "y": "40",
                "width": "320",
                "height": "500",
                "content_width": "320",
                "content_height": "1600",
            ]
        )
        XCTAssertEqual(recorded[1].1["y"], "80")
        XCTAssertEqual(recorded[2].0, "other_scroll")
    }

    func testNewScrollModifiersBypassFastPathsAndRenderCleanly() {
        for raw in [
            "on-scroll-target-visibility 0.5 targets_seen",
            "font title\non-scroll-target-visibility targets_seen",
            "on-scroll-geometry scroll_moved",
            "padding 8\non-scroll-geometry scroll_moved",
        ] {
            let parsed = ParsedStyle.of(raw)
            XCTAssertNil(parsed.boxSpec, "boxSpec should not match \(raw)")
            XCTAssertNil(parsed.typographySpec, "typographySpec should not match \(raw)")
            XCTAssertLessThan(parsed.textTailStart, parsed.entries.count, "textTailStart must leave modifier on outer chain for \(raw)")
            XCTAssertNil(parsed.textTailBoxSpec, "textTailBoxSpec should not match \(raw)")
        }

        let host = makeHost()
        let scrollNode = Node(
            kind: "scroll",
            id: "scroll-targets",
            text: "",
            action: "",
            params: [:],
            args: [:],
            props: [
                "axis": "vertical",
                "with": "on-scroll-target-visibility 0.5 targets_seen\non-scroll-target-visibility nan bad\non-scroll-geometry scroll_moved\non-scroll-geometry",
            ],
            children: [
                Node(kind: "text", id: "item-1", text: "One", action: "", params: [:], args: [:], props: [:], children: []),
            ]
        )
        let image = ImageRenderer(
            content: NodeView(node: scrollNode, route: host.root, host: host)
                .frame(width: 200, height: 120)
                .environment(\.theme, .system)
        ).cgImage
        XCTAssertNotNil(image)

        #if os(macOS)
        let (window, hosting) = hostInWindow(
            NodeView(node: scrollNode, route: host.root, host: host)
                .environment(\.theme, .system),
            width: 200,
            height: 120,
            fixedHeight: true
        )
        defer { window.orderOut(nil) }

        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertGreaterThan(hosting.fittingSize.height, 0)
        #endif
    }

    // MARK: - search-selection

    func testSearchSelectionNextStoredValuePropagatesShortenedTextAndBackspaceUpdates() throws {
        guard #available(iOS 18, macOS 15, *) else { return }

        let spec = try XCTUnwrap(ScrollAndSearchModifiers.searchSelectionSpec("search_sel"))

        // Backspace shrinks text from 11 chars ("hello world") to 10 chars ("hello worl"):
        // stored "11..11" must not compare equal via clamping to new caret "10..10".
        let backspaced = "hello worl"
        let endCaret = TextSelection(insertionPoint: backspaced.endIndex)
        XCTAssertEqual(
            spec.nextStoredValue(selection: endCaret, currentStoredValue: "11..11", in: backspaced),
            "10..10"
        )
        XCTAssertNil(
            spec.nextStoredValue(selection: endCaret, currentStoredValue: "10..10", in: backspaced)
        )

        // Shrinking a full-string range ("0..11" -> "0..5" on "hello") must also propagate.
        let shorter = "hello"
        let fullRange = TextSelection(range: shorter.startIndex..<shorter.endIndex)
        XCTAssertEqual(
            spec.nextStoredValue(selection: fullRange, currentStoredValue: "0..11", in: shorter),
            "0..5"
        )

        // Multi-selection shrink must also propagate.
        let multiText = "hello wor"
        let r1 = multiText.startIndex..<multiText.index(multiText.startIndex, offsetBy: 2)
        let r2 = multiText.index(multiText.startIndex, offsetBy: 5)..<multiText.endIndex
        var rangeSet = RangeSet<String.Index>()
        rangeSet.insert(contentsOf: r1)
        rangeSet.insert(contentsOf: r2)
        let multiSel = TextSelection(ranges: rangeSet)
        XCTAssertEqual(
            spec.nextStoredValue(selection: multiSel, currentStoredValue: "0..2,5..11", in: multiText),
            "0..2,5..9"
        )
        XCTAssertNil(
            spec.nextStoredValue(selection: multiSel, currentStoredValue: "0..2, 5..9", in: multiText)
        )

        // Unclamped canonical comparison still suppresses shorthand, whitespace, and invalid-vs-empty writes.
        let caretAt3 = TextSelection(insertionPoint: shorter.index(shorter.startIndex, offsetBy: 3))
        XCTAssertNil(spec.nextStoredValue(selection: caretAt3, currentStoredValue: "3", in: shorter))
        XCTAssertNil(spec.nextStoredValue(selection: caretAt3, currentStoredValue: " 3..3 ", in: shorter))
        XCTAssertNil(spec.nextStoredValue(selection: nil, currentStoredValue: "invalid", in: shorter))
        XCTAssertNil(spec.nextStoredValue(selection: nil, currentStoredValue: "", in: shorter))
    }

    #if os(macOS)
    func testSearchSelectionDoesNotClobberLiveSelectionOnSearchTextKeystrokesAndAppliesProgrammaticWrites() throws {
        guard #available(macOS 26, iOS 26, visionOS 26, *) else { return }

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.withLock { value += 1 } }
            func get() -> Int { lock.withLock { value } }
        }

        let host = makeHost()
        let route = host.root
        host.locals.of(route).declare("""
        search_sel 0..2
        unrelated initial
        """)

        let navNode = Node(
            kind: "navigation",
            id: "search-root",
            text: "",
            action: "",
            params: [:],
            args: [:],
            props: ["title": "Search", "with": "search-selection search_sel"],
            children: [
                Node(
                    kind: "search-bar",
                    id: "",
                    text: "Search",
                    action: "find",
                    params: [:],
                    args: [:],
                    props: ["name": "q", "value": "hello"],
                    children: []
                ),
            ]
        )

        let spec = try XCTUnwrap(ScrollAndSearchModifiers.searchSelectionSpec("search_sel"))
        let step = SearchSelectionAvailableStep(spec: spec, node: navNode, route: route, host: host)

        // Initial observation applies "0..2" against "hello".
        let obsChanges = Counter()
        let initialObs = withObservationTracking {
            step.currentObservation
        } onChange: {
            obsChanges.increment()
        }
        XCTAssertEqual(initialObs.stored, "0..2")
        var liveSelection: TextSelection?
        XCTAssertTrue(step.syncSelection(from: initialObs, current: &liveSelection))
        XCTAssertEqual(spec.encodeSelection(liveSelection, in: step.currentSearchText), "0..2")

        // Calling syncSelection again with identical indices must be a no-op.
        XCTAssertFalse(step.syncSelection(from: initialObs, current: &liveSelection))

        // Simulate user typing into SearchableBar: host.typed updates synchronously
        // while search_sel still holds stale "0..2" and SwiftUI advances liveSelection to caret at end.
        host.typed[route, default: [:]]["q"] = "hello world"
        let typedText = step.currentSearchText
        XCTAssertEqual(typedText, "hello world")
        liveSelection = TextSelection(insertionPoint: typedText.endIndex)

        // Typing into host.typed or changing unrelated locals must NOT trigger observation
        // or change currentObservation, so stale "0..2" never overwrites liveSelection.
        host.write("changed", to: "unrelated", on: route, moving: false)
        XCTAssertEqual(obsChanges.get(), 0, "typing or unrelated local writes must not re-fire search-selection observation")
        XCTAssertEqual(step.currentObservation, initialObs, "observation must ignore search text changes")
        XCTAssertEqual(spec.encodeSelection(liveSelection, in: typedText), "11..11")

        // SwiftUI's selection change handler persists the new live caret against the latest search text.
        step.handleSelectionChange(liveSelection)
        XCTAssertEqual(host.local("search_sel", on: route), "11..11")
        XCTAssertEqual(obsChanges.get(), 1)

        // Programmatic local write updates observation and resolves dynamically against latest host.typed text.
        let progChanges = Counter()
        let beforeProgrammatic = withObservationTracking {
            step.currentObservation
        } onChange: {
            progChanges.increment()
        }
        XCTAssertEqual(beforeProgrammatic.stored, "11..11")

        host.write("6..11", to: "search_sel", on: route, moving: false)
        XCTAssertEqual(progChanges.get(), 1)
        let afterProgrammatic = step.currentObservation
        XCTAssertEqual(afterProgrammatic.stored, "6..11")
        XCTAssertTrue(step.syncSelection(from: afterProgrammatic, current: &liveSelection))
        XCTAssertEqual(spec.encodeSelection(liveSelection, in: typedText), "6..11")

        // Repeated sync with same indices (including shorthand equivalent) is a no-op.
        XCTAssertFalse(step.syncSelection(from: afterProgrammatic, current: &liveSelection))
    }
    #endif
}
