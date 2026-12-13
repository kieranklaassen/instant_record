import SwiftUI
import XCTest
@testable import InstantRecordNative

@MainActor
final class PencilAndEventModifiersTests: XCTestCase {
    // MARK: - on-pencil-double-tap

    func testPencilDoubleTapSpecParsesFormatsOptionalHoverLocationAndHandlesAction() {
        XCTAssertEqual(
            PencilAndEventModifiers.pencilDoubleTapSpec("pencil_tapped"),
            PencilAndEventModifiers.PencilDoubleTapSpec(action: "pencil_tapped")
        )
        XCTAssertEqual(
            PencilAndEventModifiers.pencilDoubleTapSpec("  local:toggle eraser  "),
            PencilAndEventModifiers.PencilDoubleTapSpec(action: "local:toggle eraser")
        )
        XCTAssertNil(PencilAndEventModifiers.pencilDoubleTapSpec(""))
        XCTAssertNil(PencilAndEventModifiers.pencilDoubleTapSpec("   \n\t "))

        let spec = PencilAndEventModifiers.PencilDoubleTapSpec(action: "pencil_tapped")
        XCTAssertEqual(spec.values(hoverLocation: nil), [:])
        XCTAssertEqual(spec.values(hoverLocation: CGPoint(x: 12.346, y: -0.001)), ["x": "12.35", "y": "0"])
        XCTAssertEqual(spec.values(hoverLocation: CGPoint(x: CGFloat.nan, y: 10)), [:])
        XCTAssertEqual(spec.values(hoverLocation: CGPoint(x: 10, y: CGFloat.infinity)), [:])

        var recorded: [(String, [String: String])] = []
        spec.handle(hoverLocation: CGPoint(x: 42.5, y: 18), perform: { recorded.append(($0, $1)) })
        spec.handle(hoverLocation: nil, perform: { recorded.append(($0, $1)) })

        XCTAssertEqual(recorded.count, 2)
        XCTAssertEqual(recorded[0].0, "pencil_tapped")
        XCTAssertEqual(recorded[0].1, ["x": "42.5", "y": "18"])
        XCTAssertEqual(recorded[1].0, "pencil_tapped")
        XCTAssertEqual(recorded[1].1, [:])
    }

    // MARK: - on-pencil-squeeze

    func testPencilSqueezeSpecAndPhaseValueMapPhasesAndCoordinates() {
        XCTAssertEqual(
            PencilAndEventModifiers.pencilSqueezeSpec("pencil_squeezed"),
            PencilAndEventModifiers.PencilSqueezeSpec(action: "pencil_squeezed")
        )
        XCTAssertEqual(
            PencilAndEventModifiers.pencilSqueezeSpec("  local:set palette open  "),
            PencilAndEventModifiers.PencilSqueezeSpec(action: "local:set palette open")
        )
        XCTAssertNil(PencilAndEventModifiers.pencilSqueezeSpec(""))
        XCTAssertNil(PencilAndEventModifiers.pencilSqueezeSpec("   "))

        let spec = PencilAndEventModifiers.PencilSqueezeSpec(action: "pencil_squeezed")
        XCTAssertEqual(
            spec.values(phase: .active(CGPoint(x: 100.125, y: 200.5))),
            ["phase": "active", "x": "100.13", "y": "200.5"]
        )
        XCTAssertEqual(
            spec.values(phase: .active(nil)),
            ["phase": "active"]
        )
        XCTAssertEqual(
            spec.values(phase: .active(CGPoint(x: CGFloat.nan, y: 50))),
            ["phase": "active"]
        )
        XCTAssertEqual(
            spec.values(phase: .ended(CGPoint(x: 15, y: 30))),
            ["phase": "ended", "x": "15", "y": "30"]
        )
        XCTAssertEqual(
            spec.values(phase: .ended(nil)),
            ["phase": "ended"]
        )
        XCTAssertEqual(
            spec.values(phase: .ended(CGPoint(x: 15, y: -CGFloat.infinity))),
            ["phase": "ended"]
        )
        XCTAssertEqual(
            spec.values(phase: .failed),
            ["phase": "failed"]
        )

        #if os(iOS) || os(macOS)
        if #available(iOS 17.5, macOS 14.5, *) {
            XCTAssertEqual(PencilAndEventModifiers.PencilSqueezePhaseValue(.failed), .failed)
        }
        #endif

        var recorded: [(String, [String: String])] = []
        spec.handle(phase: .active(CGPoint(x: 8, y: 16)), perform: { recorded.append(($0, $1)) })
        spec.handle(phase: .ended(nil), perform: { recorded.append(($0, $1)) })
        spec.handle(phase: .failed, perform: { recorded.append(($0, $1)) })

        XCTAssertEqual(recorded.count, 3)
        XCTAssertEqual(recorded[0].0, "pencil_squeezed")
        XCTAssertEqual(recorded[0].1, ["phase": "active", "x": "8", "y": "16"])
        XCTAssertEqual(recorded[1].1, ["phase": "ended"])
        XCTAssertEqual(recorded[2].1, ["phase": "failed"])
    }

    // MARK: - external-events

    func testExternalEventsSpecParsesPreferringAndAllowingAndRejectsInvalidInputs() {
        XCTAssertEqual(
            PencilAndEventModifiers.externalEventsSpec("inbox"),
            PencilAndEventModifiers.ExternalEventsSpec(preferring: ["inbox"], allowing: ["inbox"])
        )
        XCTAssertEqual(
            PencilAndEventModifiers.externalEventsSpec("inbox, draft"),
            PencilAndEventModifiers.ExternalEventsSpec(preferring: ["inbox", "draft"], allowing: ["inbox", "draft"])
        )
        XCTAssertEqual(
            PencilAndEventModifiers.externalEventsSpec("inbox; *"),
            PencilAndEventModifiers.ExternalEventsSpec(preferring: ["inbox"], allowing: ["*"])
        )
        XCTAssertEqual(
            PencilAndEventModifiers.externalEventsSpec("  inbox , draft ; * , archive  "),
            PencilAndEventModifiers.ExternalEventsSpec(preferring: ["inbox", "draft"], allowing: ["*", "archive"])
        )
        XCTAssertEqual(
            PencilAndEventModifiers.externalEventsSpec("inbox, inbox; *, *"),
            PencilAndEventModifiers.ExternalEventsSpec(preferring: ["inbox"], allowing: ["*"])
        )

        let invalid = [
            "", "   ",
            ",", ", ,", "inbox,", "inbox, ", ", inbox", "inbox,,draft",
            ";", "; inbox", "inbox;", "inbox;   ", "inbox; , *", "inbox; *, ",
            "a; b; c", "inbox; draft; archive",
        ]
        for bad in invalid {
            XCTAssertNil(
                PencilAndEventModifiers.externalEventsSpec(bad),
                "Expected nil externalEventsSpec for \(bad.debugDescription)"
            )
        }
    }

    func testExternalEventsStylePlanResolvesLastValidEntryAndIgnoresInvalidOnes() {
        let first = PencilAndEventModifiers.ExternalEventsSpec(preferring: ["inbox"], allowing: ["inbox"])
        let second = PencilAndEventModifiers.ExternalEventsSpec(preferring: ["draft"], allowing: ["*"])

        XCTAssertNil(PencilAndEventModifiers.ExternalEventsStylePlan.resolve(from: []))
        XCTAssertNil(PencilAndEventModifiers.ExternalEventsStylePlan.resolve(from: Modified.parse("padding 8\nexternal-events inbox;")))
        XCTAssertEqual(
            PencilAndEventModifiers.ExternalEventsStylePlan.resolve(from: Modified.parse("external-events inbox")),
            PencilAndEventModifiers.ExternalEventsStylePlan(spec: first, anchorIndex: 0)
        )
        XCTAssertEqual(
            PencilAndEventModifiers.ExternalEventsStylePlan.resolve(from: Modified.parse("padding 8\nexternal-events inbox\ncorner 12\nexternal-events draft; *")),
            PencilAndEventModifiers.ExternalEventsStylePlan(spec: second, anchorIndex: 3)
        )
        XCTAssertEqual(
            PencilAndEventModifiers.ExternalEventsStylePlan.resolve(from: Modified.parse("external-events inbox\nexternal-events bad;")),
            PencilAndEventModifiers.ExternalEventsStylePlan(spec: first, anchorIndex: 0)
        )
        XCTAssertEqual(
            PencilAndEventModifiers.ExternalEventsStylePlan.resolve(from: Modified.parse("external-events ,\npadding 4\nexternal-events draft; *")),
            PencilAndEventModifiers.ExternalEventsStylePlan(spec: second, anchorIndex: 2)
        )
    }

    // MARK: - accessibility-scroll-action

    func testAccessibilityScrollActionMapsAllEdgesAndHandlesDispatch() {
        XCTAssertEqual(PencilAndEventModifiers.edgeName(.top), "top")
        XCTAssertEqual(PencilAndEventModifiers.edgeName(.bottom), "bottom")
        XCTAssertEqual(PencilAndEventModifiers.edgeName(.leading), "leading")
        XCTAssertEqual(PencilAndEventModifiers.edgeName(.trailing), "trailing")

        XCTAssertEqual(
            PencilAndEventModifiers.accessibilityScrollActionSpec("scroll_page"),
            PencilAndEventModifiers.AccessibilityScrollActionSpec(action: "scroll_page")
        )
        XCTAssertEqual(
            PencilAndEventModifiers.accessibilityScrollActionSpec("  local:step page 1 0 5  "),
            PencilAndEventModifiers.AccessibilityScrollActionSpec(action: "local:step page 1 0 5")
        )
        XCTAssertNil(PencilAndEventModifiers.accessibilityScrollActionSpec(""))
        XCTAssertNil(PencilAndEventModifiers.accessibilityScrollActionSpec("   "))

        let spec = PencilAndEventModifiers.AccessibilityScrollActionSpec(action: "scroll_page")
        var recorded: [(String, [String: String])] = []
        for edge in Edge.allCases {
            spec.handle(edge: edge, perform: { recorded.append(($0, $1)) })
        }

        XCTAssertEqual(recorded.count, 4)
        XCTAssertEqual(recorded.map(\.0), ["scroll_page", "scroll_page", "scroll_page", "scroll_page"])
        XCTAssertEqual(Set(recorded.compactMap { $0.1["edge"] }), Set(["top", "bottom", "leading", "trailing"]))
    }

    // MARK: - Fast-path non-bypass and rendering

    func testPencilAndEventModifiersBypassFastPathsAndRenderCleanly() {
        for raw in [
            "on-pencil-double-tap pencil_tapped",
            "font title\non-pencil-double-tap pencil_tapped",
            "on-pencil-squeeze pencil_squeezed",
            "padding 8\non-pencil-squeeze pencil_squeezed",
            "external-events inbox; *",
            "font headline\nexternal-events inbox",
            "accessibility-scroll-action scroll_page",
            "padding 8\naccessibility-scroll-action scroll_page",
        ] {
            let parsed = ParsedStyle.of(raw)
            XCTAssertNil(parsed.boxSpec, "boxSpec should not match \(raw)")
            XCTAssertNil(parsed.typographySpec, "typographySpec should not match \(raw)")
            XCTAssertLessThan(parsed.textTailStart, parsed.entries.count, "textTailStart must leave modifier on outer chain for \(raw)")
            XCTAssertNil(parsed.textTailBoxSpec, "textTailBoxSpec should not match \(raw)")
        }

        let host = makeHost()
        let styledNode = Node(
            kind: "text",
            id: "pencil-events",
            text: "Canvas",
            action: "",
            params: [:],
            args: [:],
            props: [
                "with": """
                on-pencil-double-tap pencil_tapped
                on-pencil-double-tap
                on-pencil-squeeze pencil_squeezed
                on-pencil-squeeze
                external-events inbox
                external-events draft; *
                external-events bad;
                accessibility-scroll-action scroll_page
                accessibility-scroll-action
                """,
            ],
            children: []
        )
        let image = ImageRenderer(
            content: NodeView(node: styledNode, route: host.root, host: host)
                .frame(width: 200, height: 80)
                .environment(\.theme, .system)
        ).cgImage
        XCTAssertNotNil(image)

        #if os(macOS)
        let (window, hosting) = hostInWindow(
            NodeView(node: styledNode, route: host.root, host: host)
                .environment(\.theme, .system),
            width: 240,
            height: 100
        )
        defer { window.orderOut(nil) }
        hosting.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(hosting.fittingSize.height, 0)
        #endif
    }
}
