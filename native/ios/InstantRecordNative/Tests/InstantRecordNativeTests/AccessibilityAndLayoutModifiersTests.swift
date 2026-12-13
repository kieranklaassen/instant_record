import SwiftUI
import XCTest
@testable import InstantRecordNative

@MainActor
final class AccessibilityAndLayoutModifiersTests: XCTestCase {
    // MARK: - namespaceID (accessibility-linked-group & accessibility-rotor-entry)

    func testNamespaceIDAcceptsValidIdentifiersAndRejectsInvalidInputs() {
        XCTAssertEqual(AccessibilityAndLayoutModifiers.namespaceID("header-group"), "header-group")
        XCTAssertEqual(AccessibilityAndLayoutModifiers.namespaceID("row item 1"), "row item 1")
        XCTAssertEqual(AccessibilityAndLayoutModifiers.namespaceID("café-1"), "café-1")

        let invalid = [
            "",
            "   ",
            "\t",
            "\u{00A0}",
            " header-group",
            "header-group ",
            "\u{00A0}header-group",
            "header-group\u{00A0}",
            "header-group\u{2003}",
            "header\ngroup",
            "header\rgroup",
            "header\u{000B}group",
            "header\u{000C}group",
            "header\u{0085}group",
            "header\u{2028}group",
            "header\u{2029}group",
        ]
        for bad in invalid {
            XCTAssertNil(
                AccessibilityAndLayoutModifiers.namespaceID(bad),
                "Expected nil namespaceID for \(bad.debugDescription)"
            )
            XCTAssertNil(
                Motion.glassUnionID(bad),
                "Expected nil glassUnionID for \(bad.debugDescription)"
            )
        }
    }

    // MARK: - accessibility-rotor

    func testAccessibilityRotorSpecParsesValidInputsAndRejectsInvalidInputs() {
        XCTAssertEqual(
            AccessibilityAndLayoutModifiers.accessibilityRotorSpec("Headings; intro"),
            AccessibilityAndLayoutModifiers.AccessibilityRotorSpec(
                label: "Headings",
                entries: [
                    AccessibilityAndLayoutModifiers.AccessibilityRotorEntrySpec(id: "intro", label: "intro"),
                ]
            )
        )
        XCTAssertEqual(
            AccessibilityAndLayoutModifiers.accessibilityRotorSpec("Headings; intro, body"),
            AccessibilityAndLayoutModifiers.AccessibilityRotorSpec(
                label: "Headings",
                entries: [
                    AccessibilityAndLayoutModifiers.AccessibilityRotorEntrySpec(id: "intro", label: "intro"),
                    AccessibilityAndLayoutModifiers.AccessibilityRotorEntrySpec(id: "body", label: "body"),
                ]
            )
        )
        XCTAssertEqual(
            AccessibilityAndLayoutModifiers.accessibilityRotorSpec("Unread; a1: First, b2: Second"),
            AccessibilityAndLayoutModifiers.AccessibilityRotorSpec(
                label: "Unread",
                entries: [
                    AccessibilityAndLayoutModifiers.AccessibilityRotorEntrySpec(id: "a1", label: "First"),
                    AccessibilityAndLayoutModifiers.AccessibilityRotorEntrySpec(id: "b2", label: "Second"),
                ]
            )
        )
        XCTAssertEqual(
            AccessibilityAndLayoutModifiers.accessibilityRotorSpec("Replies; m1: Re: Hello"),
            AccessibilityAndLayoutModifiers.AccessibilityRotorSpec(
                label: "Replies",
                entries: [
                    AccessibilityAndLayoutModifiers.AccessibilityRotorEntrySpec(id: "m1", label: "Re: Hello"),
                ]
            )
        )
        XCTAssertEqual(
            AccessibilityAndLayoutModifiers.accessibilityRotorSpec("Items ; a : Alpha , b : Beta"),
            AccessibilityAndLayoutModifiers.AccessibilityRotorSpec(
                label: "Items",
                entries: [
                    AccessibilityAndLayoutModifiers.AccessibilityRotorEntrySpec(id: "a", label: "Alpha"),
                    AccessibilityAndLayoutModifiers.AccessibilityRotorEntrySpec(id: "b", label: "Beta"),
                ]
            )
        )

        let invalid = [
            "",
            "   ",
            "Headings",
            "Headings;",
            "Headings;   ",
            "Headings; \u{00A0}",
            "; intro",
            "   ; intro",
            "\u{00A0}; intro",
            " Headings; intro",
            "Headings; intro ",
            "\u{00A0}Headings; intro",
            "Headings; intro\u{00A0}",
            "Headings; intro\u{2003}",
            "Headings;\nintro",
            "Headings; intro\r, body",
            "Headings; intro\u{000B}, body",
            "Headings; intro\u{000C}, body",
            "Headings; intro\u{0085}, body",
            "Headings; intro\u{2028}, body",
            "Headings; intro\u{2029}, body",
            "Headings; intro; extra",
            "Headings; , intro",
            "Headings; intro, ",
            "Headings; intro, , body",
            "Headings; : Intro",
            "Headings; intro:",
            "Headings;  : ",
            "Headings; \u{00A0}: Intro",
            "Headings; intro:\u{00A0}",
            "Headings; intro, intro",
            "Headings; intro: A, intro: B",
            "Headings; intro, intro: Intro",
        ]
        for bad in invalid {
            XCTAssertNil(
                AccessibilityAndLayoutModifiers.accessibilityRotorSpec(bad),
                "Expected nil accessibilityRotorSpec for \(bad.debugDescription)"
            )
        }
    }

    // MARK: - alignment-guide

    func testAlignmentGuideSpecParsesAllGuidesAndStrictFiniteOffsets() {
        let guides: [(String, AccessibilityAndLayoutModifiers.AlignmentGuideKind)] = [
            ("leading", .leading),
            ("center", .center),
            ("trailing", .trailing),
            ("top", .top),
            ("center-y", .centerY),
            ("bottom", .bottom),
            ("first-text-baseline", .firstTextBaseline),
            ("last-text-baseline", .lastTextBaseline),
        ]
        for (token, expected) in guides {
            XCTAssertEqual(
                AccessibilityAndLayoutModifiers.alignmentGuideSpec("\(token) 0"),
                AccessibilityAndLayoutModifiers.AlignmentGuideSpec(guide: expected, offset: 0)
            )
            XCTAssertEqual(
                AccessibilityAndLayoutModifiers.alignmentGuideSpec("\(token) 12.5"),
                AccessibilityAndLayoutModifiers.AlignmentGuideSpec(guide: expected, offset: 12.5)
            )
            XCTAssertEqual(
                AccessibilityAndLayoutModifiers.alignmentGuideSpec("\(token) -8"),
                AccessibilityAndLayoutModifiers.AlignmentGuideSpec(guide: expected, offset: -8)
            )
        }

        XCTAssertEqual(
            AccessibilityAndLayoutModifiers.alignmentGuideSpec("leading .5"),
            AccessibilityAndLayoutModifiers.AlignmentGuideSpec(guide: .leading, offset: 0.5)
        )
        XCTAssertEqual(
            AccessibilityAndLayoutModifiers.alignmentGuideSpec("leading 1."),
            AccessibilityAndLayoutModifiers.AlignmentGuideSpec(guide: .leading, offset: 1)
        )
        XCTAssertEqual(
            AccessibilityAndLayoutModifiers.alignmentGuideSpec("leading 1e2"),
            AccessibilityAndLayoutModifiers.AlignmentGuideSpec(guide: .leading, offset: 100)
        )
        XCTAssertEqual(
            AccessibilityAndLayoutModifiers.alignmentGuideSpec("leading -2.5e-1"),
            AccessibilityAndLayoutModifiers.AlignmentGuideSpec(guide: .leading, offset: -0.25)
        )
        XCTAssertNotNil(AccessibilityAndLayoutModifiers.alignmentGuideSpec("leading 1.7976931348623157e308"))
        XCTAssertEqual(
            AccessibilityAndLayoutModifiers.alignmentGuideSpec("leading 0e9999"),
            AccessibilityAndLayoutModifiers.AlignmentGuideSpec(guide: .leading, offset: 0)
        )

        let invalid = [
            "",
            "   ",
            "leading",
            "leading ",
            " leading 8",
            "leading 8 ",
            "\u{00A0}leading 8",
            "leading 8\u{00A0}",
            "leading  8",
            "leading\t8",
            "leading\u{00A0}8",
            "leading\n8",
            "leading\r8",
            "leading\u{2028}8",
            "leading 8 4",
            "unknown 8",
            "center-x 8",
            "baseline 8",
            "leading +8",
            "leading 1E2",
            "leading 0x10",
            "leading 0x1p2",
            "leading 1_000",
            "leading 1e",
            "leading -",
            "leading .",
            "leading nan",
            "leading inf",
            "leading -inf",
            "leading 1e309",
            "leading -1e309",
            "leading 1.7976931348623159e308",
        ]
        for bad in invalid {
            XCTAssertNil(
                AccessibilityAndLayoutModifiers.alignmentGuideSpec(bad),
                "Expected nil alignmentGuideSpec for \(bad.debugDescription)"
            )
        }
    }

    func testAlignmentGuideShiftsRenderedLayoutPixels() {
        func horizontalStackPixels(secondStyle: String) -> Data? {
            let stack = VStack(alignment: .leading, spacing: 4) {
                Color.red.frame(width: 16, height: 16)
                Color.blue
                    .frame(width: 16, height: 16)
                    .modifier(Modified(list: Modified.parse(secondStyle), act: { _ in }))
            }
            .frame(width: 80, height: 60, alignment: .topLeading)
            .background(Color.white)
            return ImageRenderer(content: stack).cgImage?.dataProvider?.data as Data?
        }

        func verticalStackPixels(secondStyle: String) -> Data? {
            let stack = HStack(alignment: .top, spacing: 4) {
                Color.red.frame(width: 16, height: 16)
                Color.blue
                    .frame(width: 16, height: 16)
                    .modifier(Modified(list: Modified.parse(secondStyle), act: { _ in }))
            }
            .frame(width: 80, height: 60, alignment: .topLeading)
            .background(Color.white)
            return ImageRenderer(content: stack).cgImage?.dataProvider?.data as Data?
        }

        let plainH = horizontalStackPixels(secondStyle: "")
        let shiftedLeading = horizontalStackPixels(secondStyle: "alignment-guide leading -16")
        let invalidLeading = horizontalStackPixels(secondStyle: "alignment-guide leading nan")
        XCTAssertNotNil(plainH)
        XCTAssertEqual(plainH, invalidLeading)
        XCTAssertNotEqual(plainH, shiftedLeading)

        let plainV = verticalStackPixels(secondStyle: "")
        let shiftedTop = verticalStackPixels(secondStyle: "alignment-guide top -16")
        let invalidTop = verticalStackPixels(secondStyle: "alignment-guide top 1E2")
        XCTAssertNotNil(plainV)
        XCTAssertEqual(plainV, invalidTop)
        XCTAssertNotEqual(plainV, shiftedTop)
    }

    // MARK: - on-interactive-resize

    func testInteractiveResizeSpecParsesAllFormsAndDispatchesCorrectly() {
        XCTAssertEqual(
            AccessibilityAndLayoutModifiers.interactiveResizeSpec("resize_changed"),
            .action("resize_changed")
        )
        XCTAssertEqual(
            AccessibilityAndLayoutModifiers.interactiveResizeSpec("local:set resizing true"),
            .action("local:set resizing true")
        )
        XCTAssertEqual(
            AccessibilityAndLayoutModifiers.interactiveResizeSpec("resize_started; resize_ended"),
            .pair(start: "resize_started", end: "resize_ended")
        )
        XCTAssertEqual(
            AccessibilityAndLayoutModifiers.interactiveResizeSpec("resize_started ; resize_ended"),
            .pair(start: "resize_started", end: "resize_ended")
        )
        XCTAssertEqual(
            AccessibilityAndLayoutModifiers.interactiveResizeSpec("$resizing"),
            .local("resizing")
        )

        let invalid = [
            "",
            "   ",
            " resize_changed",
            "resize_changed ",
            "\u{00A0}resize_changed",
            "resize_changed\u{00A0}",
            "resize_changed\u{2003}",
            "resize\nchanged",
            "resize\rchanged",
            "resize\u{000B}changed",
            "resize\u{000C}changed",
            "resize\u{0085}changed",
            "resize\u{2028}changed",
            "resize\u{2029}changed",
            "$",
            "$a b",
            "$a\u{00A0}b",
            "$a;b",
            "$a; $b",
            ";",
            "; resize_ended",
            "   ; resize_ended",
            "\u{00A0}; resize_ended",
            "resize_started;",
            "resize_started;   ",
            "resize_started; \u{00A0}",
            "a; b; c",
        ]
        for bad in invalid {
            XCTAssertNil(
                AccessibilityAndLayoutModifiers.interactiveResizeSpec(bad),
                "Expected nil interactiveResizeSpec for \(bad.debugDescription)"
            )
        }

        // Dispatch behavior: $local
        var writes: [(String, String)] = []
        var actions: [(String, [String: String])] = []
        let localSpec = AccessibilityAndLayoutModifiers.InteractiveResizeSpec.local("resizing")
        localSpec.handle(resizing: true, writeLocal: { writes.append(($0, $1)) }, perform: { actions.append(($0, $1)) })
        localSpec.handle(resizing: false, writeLocal: { writes.append(($0, $1)) }, perform: { actions.append(($0, $1)) })
        XCTAssertEqual(writes.map(\.0), ["resizing", "resizing"])
        XCTAssertEqual(writes.map(\.1), ["true", "false"])
        XCTAssertTrue(actions.isEmpty)

        // Dispatch behavior: single action
        writes = []
        actions = []
        let actionSpec = AccessibilityAndLayoutModifiers.InteractiveResizeSpec.action("resize_changed")
        actionSpec.handle(resizing: true, writeLocal: { writes.append(($0, $1)) }, perform: { actions.append(($0, $1)) })
        actionSpec.handle(resizing: false, writeLocal: { writes.append(($0, $1)) }, perform: { actions.append(($0, $1)) })
        XCTAssertTrue(writes.isEmpty)
        XCTAssertEqual(actions.count, 2)
        XCTAssertEqual(actions[0].0, "resize_changed")
        XCTAssertEqual(actions[0].1, ["resizing": "true"])
        XCTAssertEqual(actions[1].0, "resize_changed")
        XCTAssertEqual(actions[1].1, ["resizing": "false"])

        // Dispatch behavior: start; end pair
        writes = []
        actions = []
        let pairSpec = AccessibilityAndLayoutModifiers.InteractiveResizeSpec.pair(start: "resize_start", end: "resize_end")
        pairSpec.handle(resizing: true, writeLocal: { writes.append(($0, $1)) }, perform: { actions.append(($0, $1)) })
        pairSpec.handle(resizing: false, writeLocal: { writes.append(($0, $1)) }, perform: { actions.append(($0, $1)) })
        XCTAssertTrue(writes.isEmpty)
        XCTAssertEqual(actions.count, 2)
        XCTAssertEqual(actions[0].0, "resize_start")
        XCTAssertEqual(actions[0].1, [:])
        XCTAssertEqual(actions[1].0, "resize_end")
        XCTAssertEqual(actions[1].1, [:])
    }

    // MARK: - on-drag

    func testOnDragPayloadAcceptsPlainTextAndRejectsBlankOrNewlines() {
        XCTAssertEqual(AccessibilityAndLayoutModifiers.onDragPayload("Letter #1"), "Letter #1")
        XCTAssertEqual(AccessibilityAndLayoutModifiers.onDragPayload("  padded  "), "  padded  ")
        XCTAssertEqual(AccessibilityAndLayoutModifiers.onDragPayload("café ☕"), "café ☕")

        let invalid = [
            "",
            " ",
            "   ",
            "\t",
            "\u{00A0}",
            "\u{2003}",
            "\n",
            "line1\nline2",
            "line1\rline2",
            "line1\u{000B}line2",
            "line1\u{000C}line2",
            "line1\u{0085}line2",
            "line1\u{2028}line2",
            "line1\u{2029}line2",
        ]
        for bad in invalid {
            XCTAssertNil(
                AccessibilityAndLayoutModifiers.onDragPayload(bad),
                "Expected nil onDragPayload for \(bad.debugDescription)"
            )
        }
    }

    // MARK: - Fast-path non-bypass & live-mount rendering

    func testNewModifiersNeverMatchFastPathsOrFastListRows() {
        let motionStyles = [
            "accessibility-linked-group card-group",
            "padding 8\naccessibility-linked-group card-group",
            "accessibility-rotor-entry item-1",
            "font headline\naccessibility-rotor-entry item-1",
            "accessibility-rotor Items; item-1: First",
            "padding 8\naccessibility-rotor Items; item-1: First",
        ]
        for raw in motionStyles {
            let parsed = ParsedStyle.of(raw)
            XCTAssertTrue(parsed.hasMotion, "expected hasMotion for \(raw)")
            XCTAssertNil(parsed.boxSpec, "boxSpec should not match \(raw)")
            XCTAssertNil(parsed.typographySpec, "typographySpec should not match \(raw)")
            XCTAssertEqual(parsed.textTailStart, 0, "textTailStart must be 0 for motion style \(raw)")
            XCTAssertNil(parsed.textTailBoxSpec, "textTailBoxSpec should not match \(raw)")
        }

        let nonMotionStyles = [
            "alignment-guide leading 8",
            "padding 8\nalignment-guide leading 8",
            "font headline\nalignment-guide first-text-baseline -2",
            "on-interactive-resize resize_changed",
            "padding 8\non-interactive-resize $resizing",
            "on-drag Letter #1",
            "font body\non-drag Letter #1",
        ]
        for raw in nonMotionStyles {
            let parsed = ParsedStyle.of(raw)
            XCTAssertFalse(parsed.hasMotion, "expected non-motion for \(raw)")
            XCTAssertNil(parsed.boxSpec, "boxSpec should not match \(raw)")
            XCTAssertNil(parsed.typographySpec, "typographySpec should not match \(raw)")
            XCTAssertLessThan(parsed.textTailStart, parsed.entries.count, "textTailStart must leave modifier on outer chain for \(raw)")
            XCTAssertNil(parsed.textTailBoxSpec, "textTailBoxSpec should not match \(raw)")
        }

        for raw in motionStyles + nonMotionStyles {
            let textNode = Node(kind: "text", id: "", text: "Item", action: "", params: [:], args: [:], props: ["with": raw], children: [])
            XCTAssertFalse(FastListNode.isUnmodified(textNode), "isUnmodified must be false for \(raw)")
            XCTAssertFalse(FastListNode.isTextOrDate(textNode), "isTextOrDate must be false for \(raw)")
            XCTAssertFalse(FastListNode.isTextOrOpacityText(textNode), "isTextOrOpacityText must be false for \(raw)")
            XCTAssertFalse(FastListNode.isPillText(textNode), "isPillText must be false for \(raw)")

            let rowNode = Node(
                kind: "row",
                id: "",
                text: "",
                action: "",
                params: [:],
                args: [:],
                props: ["link": "detail", "with": raw],
                children: [
                    Node(kind: "text", id: "", text: "Title", action: "", params: [:], args: [:], props: [:], children: []),
                    Node(kind: "text", id: "", text: "Body", action: "", params: [:], args: [:], props: [:], children: []),
                ]
            )
            XCTAssertFalse(FastListNode.isCardBoxRow(rowNode), "isCardBoxRow must be false for \(raw)")
            XCTAssertEqual(FastListNode.classifyRow(rowNode, theme: .system), .general, "classifyRow must fall back to .general for \(raw)")
        }
    }

    func testModifiersRenderCleanlyOffscreenAndInLiveWindow() {
        let host = makeHost()
        host.locals.of(host.root).declare("resizing false")

        let entryA = Node(
            kind: "text",
            id: "entry-a",
            text: "Item A",
            action: "",
            params: [:],
            args: [:],
            props: [
                "with": """
                accessibility-linked-group card-a
                accessibility-linked-group   
                accessibility-rotor-entry item-a
                accessibility-rotor-entry invalid 
                alignment-guide leading 8
                alignment-guide center -4
                alignment-guide trailing 2
                alignment-guide top 1
                alignment-guide center-y -1
                alignment-guide bottom 3
                alignment-guide first-text-baseline 0.5
                alignment-guide last-text-baseline -0.5
                alignment-guide invalid 8
                on-interactive-resize resize_changed
                on-interactive-resize resize_start; resize_end
                on-interactive-resize $resizing
                on-interactive-resize $bad name
                on-drag Item A
                on-drag   
                """,
            ],
            children: []
        )
        let entryB = Node(
            kind: "text",
            id: "entry-b",
            text: "Item B",
            action: "",
            params: [:],
            args: [:],
            props: ["with": "accessibility-linked-group card-a\naccessibility-rotor-entry item-b"],
            children: []
        )
        let container = Node(
            kind: "stack",
            id: "rotor-container",
            text: "",
            action: "",
            params: [:],
            args: [:],
            props: [
                "with": """
                accessibility-rotor Items; item-a: First, item-b: Second
                accessibility-rotor Invalid
                """,
            ],
            children: [entryA, entryB]
        )

        // Offscreen render inside MotionScreen (provides motionSpace) and standalone without host/route.
        let withHostImage = ImageRenderer(
            content: NodeView(node: container, route: host.root, host: host)
                .modifier(MotionScreen())
                .frame(width: 240, height: 100)
                .environment(\.theme, .system)
        ).cgImage
        XCTAssertNotNil(withHostImage)

        let withoutSpaceImage = ImageRenderer(
            content: NodeView(node: container, route: host.root, host: host)
                .frame(width: 240, height: 100)
                .environment(\.theme, .system)
        ).cgImage
        XCTAssertNotNil(withoutSpaceImage)

        let standaloneImage = ImageRenderer(
            content: Text("Standalone")
                .modifier(Modified(list: Modified.parse(entryA.prop("with")), act: { _ in }))
                .frame(width: 240, height: 80)
                .environment(\.theme, .system)
        ).cgImage
        XCTAssertNotNil(standaloneImage)

        #if os(macOS)
        let (window, hosting) = hostInWindow(
            NodeView(node: container, route: host.root, host: host)
                .modifier(MotionScreen())
                .environment(\.theme, .system),
            width: 260,
            height: 120
        )
        defer { window.orderOut(nil) }
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        XCTAssertGreaterThan(hosting.fittingSize.height, 0)
        XCTAssertEqual(host.locals.of(host.root).box("resizing").value, "false")
        #endif
    }
}
