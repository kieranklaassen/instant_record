import QuartzCore
import SwiftUI
import XCTest
@testable import InstantRecordNative

@MainActor
final class FocusScopeAndClipboardModifiersTests: XCTestCase {
    // MARK: - accessibility-focused & accessibility-default-focus

    func testAccessibilityFocusStylePlanCoordinatesAcrossCombinations() {
        let emailSpec = InteractiveModifiers.FocusSpec(local: "a11y_field", matchValue: "email")
        let noteSpec = InteractiveModifiers.FocusSpec(local: "a11y_field", matchValue: "note")
        let flagSpec = InteractiveModifiers.FocusSpec(local: "a11y_active", matchValue: nil)

        XCTAssertNil(FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: []))
        XCTAssertNil(FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: Modified.parse("padding 8\nfocused other")))

        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: Modified.parse("accessibility-focused a11y_active")),
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan(focusSpec: flagSpec, isDefault: false, anchorIndex: 0)
        )
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: Modified.parse("accessibility-focused a11y_field=email")),
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan(focusSpec: emailSpec, isDefault: false, anchorIndex: 0)
        )

        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: Modified.parse("accessibility-default-focus")),
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan(focusSpec: nil, isDefault: true, anchorIndex: 0)
        )
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: Modified.parse("accessibility-default-focus true")),
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan(focusSpec: nil, isDefault: true, anchorIndex: 0)
        )
        XCTAssertNil(FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: Modified.parse("accessibility-default-focus false")))
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: Modified.parse("accessibility-default-focus a11y_field=email")),
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan(focusSpec: emailSpec, isDefault: true, anchorIndex: 0)
        )

        // Combined in either order produces one plan anchored at the last valid entry.
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: Modified.parse("accessibility-focused a11y_active\naccessibility-default-focus")),
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan(focusSpec: flagSpec, isDefault: true, anchorIndex: 1)
        )
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: Modified.parse("accessibility-default-focus true\naccessibility-focused a11y_active")),
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan(focusSpec: flagSpec, isDefault: true, anchorIndex: 1)
        )

        // Explicit accessibility-focused owns the binding even when accessibility-default-focus names another local.
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: Modified.parse("accessibility-focused a11y_field=email\naccessibility-default-focus a11y_field=note")),
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan(focusSpec: emailSpec, isDefault: true, anchorIndex: 1)
        )
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: Modified.parse("accessibility-default-focus a11y_field=note\naccessibility-focused a11y_field=email")),
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan(focusSpec: emailSpec, isDefault: true, anchorIndex: 1)
        )

        // Explicit false disables default focus while preserving explicit binding.
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: Modified.parse("accessibility-focused a11y_active\naccessibility-default-focus false")),
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan(focusSpec: flagSpec, isDefault: false, anchorIndex: 1)
        )
        XCTAssertNil(
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: Modified.parse("accessibility-default-focus a11y_field=email\naccessibility-default-focus false"))
        )

        // Duplicates: last valid wins; invalid entries do not steal anchorIndex.
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: Modified.parse("accessibility-focused a11y_field=email\naccessibility-focused a11y_field=note")),
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan(focusSpec: noteSpec, isDefault: false, anchorIndex: 1)
        )
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: Modified.parse("accessibility-focused a11y_field=email\naccessibility-focused bad=")),
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan(focusSpec: emailSpec, isDefault: false, anchorIndex: 0)
        )
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: Modified.parse("padding 8\naccessibility-focused a11y_field=email\ncorner 12\naccessibility-default-focus true")),
            FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan(focusSpec: emailSpec, isDefault: true, anchorIndex: 3)
        )
    }

    // MARK: - search-scopes

    func testSearchScopesSpecParsesValidFormsAndRejectsInvalidInputs() {
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.searchScopesSpec("scope; All, Unread"),
            FocusScopeAndClipboardModifiers.SearchScopesSpec(
                local: "scope",
                options: [
                    .init(value: "All", label: "All"),
                    .init(value: "Unread", label: "Unread"),
                ]
            )
        )
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.searchScopesSpec("scope; all=All, unread=Unread"),
            FocusScopeAndClipboardModifiers.SearchScopesSpec(
                local: "scope",
                options: [
                    .init(value: "all", label: "All"),
                    .init(value: "unread", label: "Unread"),
                ]
            )
        )
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.searchScopesSpec("scope ; all = All Mail , Unread , eq = a=b"),
            FocusScopeAndClipboardModifiers.SearchScopesSpec(
                local: "scope",
                options: [
                    .init(value: "all", label: "All Mail"),
                    .init(value: "Unread", label: "Unread"),
                    .init(value: "eq", label: "a=b"),
                ]
            )
        )
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.searchScopesSpec("scope; only"),
            FocusScopeAndClipboardModifiers.SearchScopesSpec(
                local: "scope",
                options: [.init(value: "only", label: "only")]
            )
        )

        let invalid = [
            "",
            "   ",
            "scope",
            "scope;",
            "scope;   ",
            "; All",
            "   ; All",
            "two words; All",
            "scope\u{00A0}name; All",
            " scope; All",
            "scope; All ",
            "\u{00A0}scope; All",
            "scope; All\u{00A0}",
            "scope; All\u{2003}",
            "scope; All\n",
            "scope\n; All",
            "scope; All\r, Unread",
            "scope; All\u{000B}, Unread",
            "scope; All\u{000C}, Unread",
            "scope; All\u{0085}, Unread",
            "scope; All\u{2028}, Unread",
            "scope; All\u{2029}, Unread",
            "scope; All; Extra",
            "scope; , All",
            "scope; All, ",
            "scope; All, , Unread",
            "scope; =All",
            "scope; all=",
            "scope;  = ",
            "scope; \u{00A0}=All",
            "scope; all=\u{00A0}",
            "scope; all=All, all=Everything",
            "scope; All, All",
            "scope; All, All=Everything",
        ]
        for bad in invalid {
            XCTAssertNil(
                FocusScopeAndClipboardModifiers.searchScopesSpec(bad),
                "Expected nil searchScopesSpec for \(bad.debugDescription)"
            )
        }
    }

    func testSearchScopesSpecBidirectionalSyncAvoidsLoopsAndFallsBackCleanly() {
        let spec = FocusScopeAndClipboardModifiers.SearchScopesSpec(
            local: "scope",
            options: [
                .init(value: "all", label: "All"),
                .init(value: "unread", label: "Unread"),
                .init(value: "flagged", label: "Flagged"),
            ]
        )

        XCTAssertEqual(spec.defaultSelection, "all")
        XCTAssertEqual(spec.resolvedSelection(for: "unread"), "unread")
        XCTAssertEqual(spec.resolvedSelection(for: "flagged"), "flagged")
        XCTAssertEqual(spec.resolvedSelection(for: ""), "all")
        XCTAssertEqual(spec.resolvedSelection(for: "archived"), "all")

        // Redundant writes and fallback mount writes are suppressed.
        XCTAssertNil(spec.nextStoredValue(selected: "all", currentStoredValue: "all"))
        XCTAssertNil(spec.nextStoredValue(selected: "all", currentStoredValue: ""))
        XCTAssertNil(spec.nextStoredValue(selected: "all", currentStoredValue: "stale"))
        XCTAssertNil(spec.nextStoredValue(selected: "unknown", currentStoredValue: "all"))

        // Real selection changes write the new value.
        XCTAssertEqual(spec.nextStoredValue(selected: "unread", currentStoredValue: ""), "unread")
        XCTAssertEqual(spec.nextStoredValue(selected: "unread", currentStoredValue: "stale"), "unread")
        XCTAssertEqual(spec.nextStoredValue(selected: "unread", currentStoredValue: "all"), "unread")
        XCTAssertEqual(spec.nextStoredValue(selected: "all", currentStoredValue: "unread"), "all")
    }

    func testSearchScopesStylePlanResolvesLastValidEntry() {
        let first = FocusScopeAndClipboardModifiers.searchScopesSpec("scope; all=All, unread=Unread")!
        let second = FocusScopeAndClipboardModifiers.searchScopesSpec("filter; open=Open, closed=Closed")!

        XCTAssertNil(FocusScopeAndClipboardModifiers.SearchScopesStylePlan.resolve(from: []))
        XCTAssertNil(FocusScopeAndClipboardModifiers.SearchScopesStylePlan.resolve(from: Modified.parse("search-scopes bad")))
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.SearchScopesStylePlan.resolve(from: Modified.parse("search-scopes scope; all=All, unread=Unread")),
            FocusScopeAndClipboardModifiers.SearchScopesStylePlan(spec: first, anchorIndex: 0)
        )
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.SearchScopesStylePlan.resolve(from: Modified.parse("padding 8\nsearch-scopes scope; all=All, unread=Unread\nsearch-scopes filter; open=Open, closed=Closed")),
            FocusScopeAndClipboardModifiers.SearchScopesStylePlan(spec: second, anchorIndex: 2)
        )
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.SearchScopesStylePlan.resolve(from: Modified.parse("search-scopes scope; all=All, unread=Unread\nsearch-scopes invalid")),
            FocusScopeAndClipboardModifiers.SearchScopesStylePlan(spec: first, anchorIndex: 0)
        )
    }

    // MARK: - paste-destination

    func testPasteDestinationSpecParsesActionAndHandlesItems() {
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.pasteDestinationSpec("pasted"),
            FocusScopeAndClipboardModifiers.PasteDestinationSpec(action: "pasted")
        )
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.pasteDestinationSpec("  local:set pasted true  "),
            FocusScopeAndClipboardModifiers.PasteDestinationSpec(action: "local:set pasted true")
        )
        XCTAssertNil(FocusScopeAndClipboardModifiers.pasteDestinationSpec(""))
        XCTAssertNil(FocusScopeAndClipboardModifiers.pasteDestinationSpec("   \t\n "))

        let spec = FocusScopeAndClipboardModifiers.PasteDestinationSpec(action: "receive_paste")
        var recorded: [(String, [String: String])] = []

        XCTAssertTrue(spec.handle(items: ["Hello"]) { recorded.append(($0, $1)) })
        XCTAssertTrue(spec.handle(items: ["https://example.com/a", "line\n2"]) { recorded.append(($0, $1)) })
        XCTAssertFalse(spec.handle(items: []) { _, _ in XCTFail("Empty paste must not perform") })

        XCTAssertEqual(recorded.count, 2)
        XCTAssertEqual(recorded[0].0, "receive_paste")
        XCTAssertEqual(recorded[0].1, ["text": "Hello", "items": #"["Hello"]"#, "count": "1"])
        XCTAssertEqual(recorded[1].0, "receive_paste")
        XCTAssertEqual(recorded[1].1, [
            "text": "https://example.com/a",
            "items": #"["https://example.com/a","line\n2"]"#,
            "count": "2",
        ])
    }

    // MARK: - cuttable

    func testCuttableSpecParsesTextAndOptionalActionAndRejectsInvalidInputs() {
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.cuttableSpec("Snippet"),
            FocusScopeAndClipboardModifiers.CuttableSpec(text: "Snippet", action: nil)
        )
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.cuttableSpec("Two words"),
            FocusScopeAndClipboardModifiers.CuttableSpec(text: "Two words", action: nil)
        )
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.cuttableSpec("Snippet; remove_item"),
            FocusScopeAndClipboardModifiers.CuttableSpec(text: "Snippet", action: "remove_item")
        )
        XCTAssertEqual(
            FocusScopeAndClipboardModifiers.cuttableSpec("Snippet ; local:set cut true"),
            FocusScopeAndClipboardModifiers.CuttableSpec(text: "Snippet", action: "local:set cut true")
        )

        let invalid = [
            "",
            "   ",
            " Snippet",
            "Snippet ",
            "\u{00A0}Snippet",
            "Snippet\u{00A0}",
            "Snippet\u{2003}",
            "Snippet\n",
            "Line1\nLine2",
            "Line1\rLine2",
            "Line1\u{000B}Line2",
            "Line1\u{000C}Line2",
            "Line1\u{0085}Line2",
            "Line1\u{2028}Line2",
            "Line1\u{2029}Line2",
            ";",
            "; remove_item",
            "   ; remove_item",
            "\u{00A0}; remove_item",
            "Snippet;",
            "Snippet;   ",
            "Snippet; \u{00A0}",
            "a; b; c",
        ]
        for bad in invalid {
            XCTAssertNil(
                FocusScopeAndClipboardModifiers.cuttableSpec(bad),
                "Expected nil cuttableSpec for \(bad.debugDescription)"
            )
        }

        var recorded: [(String, [String: String])] = []
        let plain = FocusScopeAndClipboardModifiers.CuttableSpec(text: "Alpha", action: nil)
        XCTAssertEqual(plain.handle { recorded.append(($0, $1)) }, ["Alpha"])
        XCTAssertTrue(recorded.isEmpty)

        let withAction = FocusScopeAndClipboardModifiers.CuttableSpec(text: "Beta", action: "delete_beta")
        XCTAssertEqual(withAction.handle { recorded.append(($0, $1)) }, ["Beta"])
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded[0].0, "delete_beta")
        XCTAssertEqual(recorded[0].1, ["text": "Beta"])
    }

    // MARK: - projection

    func testProjectionTransformParsesSixAndSixteenNumbersAndRejectsInvalidInputs() {
        let affine = FocusScopeAndClipboardModifiers.projectionTransform("1 0 0 1 12.5 -4")
        XCTAssertEqual(affine, ProjectionTransform(CGAffineTransform(a: 1, b: 0, c: 0, d: 1, tx: 12.5, ty: -4)))

        let scientific = FocusScopeAndClipboardModifiers.projectionTransform("1. .5 -0.25 1e0 1.7976931348623157e308 0e9999")
        XCTAssertNotNil(scientific)
        XCTAssertEqual(scientific?.m11, 1)
        XCTAssertEqual(scientific?.m12, 0.5)
        XCTAssertEqual(scientific?.m21, -0.25)

        let tabSeparated = FocusScopeAndClipboardModifiers.projectionTransform("1\t0\t0\t1\t8\t-2")
        XCTAssertEqual(tabSeparated, ProjectionTransform(CGAffineTransform(a: 1, b: 0, c: 0, d: 1, tx: 8, ty: -2)))

        let matrix3D = FocusScopeAndClipboardModifiers.projectionTransform(
            "1 0 0 0.002 0 1 0 -0.001 0 0 1 0 10 20 0 1"
        )
        XCTAssertEqual(
            matrix3D,
            ProjectionTransform(CATransform3D(
                m11: 1, m12: 0, m13: 0, m14: 0.002,
                m21: 0, m22: 1, m23: 0, m24: -0.001,
                m31: 0, m32: 0, m33: 1, m34: 0,
                m41: 10, m42: 20, m43: 0, m44: 1
            ))
        )
        XCTAssertEqual(matrix3D?.m13, 0.002)
        XCTAssertEqual(matrix3D?.m23, -0.001)
        XCTAssertEqual(matrix3D?.m31, 10)
        XCTAssertEqual(matrix3D?.m32, 20)
        XCTAssertEqual(matrix3D?.m33, 1)

        let invalid = [
            "",
            "   ",
            "1 0 0 1",
            "1 0 0 1 0",
            "1 0 0 1 0 0 0",
            "1 0 0 0 0 1 0 0 0 0 1 0 0 0 0",
            "1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1 0",
            " 1 0 0 1 0 0",
            "1 0 0 1 0 0 ",
            "\u{00A0}1 0 0 1 0 0",
            "1 0 0 1 0 0\u{00A0}",
            "1\u{00A0}0 0 1 0 0",
            "1 0 0 1 0\n0",
            "1 0 0 1 0\r0",
            "1 0 0 1 0\u{2028}0",
            "1 0 0 1 +4 0",
            "1 0 0 1 1E2 0",
            "1 0 0 1 0x1p2 0",
            "1 0 0 1 1_000 0",
            "1 0 0 1 1e 0",
            "1 0 0 1 - 0",
            "1 0 0 1 . 0",
            "1 0 0 1 nan 0",
            "1 0 0 1 inf 0",
            "1 0 0 1 -inf 0",
            "1 0 0 1 1e309 0",
            "1 0 0 1 -1e309 0",
            "1 0 0 1 1.7976931348623159e308 0",
            "1 0 0 0 0 1 0 0 0 0 1 0 0 0 nan 1",
            "1 0 0 0 0 1 0 0 0 0 1 0 0 0 1E2 1",
        ]
        for bad in invalid {
            XCTAssertNil(
                FocusScopeAndClipboardModifiers.projectionTransform(bad),
                "Expected nil projectionTransform for \(bad.debugDescription)"
            )
        }
    }

    func testProjectionEffectChangesRenderedPixelsForAffineAnd3DMatrices() {
        func boxPixels(for style: String) -> Data? {
            let box = Color.blue
                .frame(width: 24, height: 24)
                .modifier(Modified(list: Modified.parse(style), act: { _ in }))
                .frame(width: 80, height: 80, alignment: .topLeading)
                .background(Color.white)
            return ImageRenderer(content: box).cgImage?.dataProvider?.data as Data?
        }

        let plain = boxPixels(for: "")
        let identity6 = boxPixels(for: "projection 1 0 0 1 0 0")
        let identity16 = boxPixels(for: "projection 1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1")
        let shifted6 = boxPixels(for: "projection 1 0 0 1 20 12")
        let projected16 = boxPixels(for: "projection 1 0 0 0.005 0 1 0 0 0 0 1 0 14 8 0 1")
        let invalidNaN = boxPixels(for: "projection 1 0 0 1 nan 0")
        let invalidUpperE = boxPixels(for: "projection 1 0 0 1 1E2 0")

        XCTAssertNotNil(plain)
        XCTAssertEqual(plain, identity6)
        XCTAssertEqual(plain, identity16)
        XCTAssertEqual(plain, invalidNaN)
        XCTAssertEqual(plain, invalidUpperE)
        XCTAssertNotEqual(plain, shifted6)
        XCTAssertNotEqual(plain, projected16)
        XCTAssertNotEqual(shifted6, projected16)
    }

    // MARK: - Fast-path non-bypass & rendering

    func testAllSixModifiersNeverBypassParsedStyleOrFastListNodeFastPaths() {
        let styles = [
            "accessibility-focused a11y_active",
            "font headline\naccessibility-focused a11y_field=email",
            "accessibility-default-focus true",
            "padding 8\naccessibility-default-focus a11y_field=email",
            "search-scopes scope; all=All, unread=Unread",
            "font title\nsearch-scopes scope; All, Unread",
            "paste-destination pasted",
            "padding 8\npaste-destination pasted",
            "cuttable Snippet; cut_item",
            "font body\ncuttable Snippet",
            "projection 1 0 0 1 4 0",
            "padding 8\nprojection 1 0 0 0 0 1 0 0 0 0 1 0 4 0 0 1",
        ]

        for raw in styles {
            let parsed = ParsedStyle.of(raw)
            XCTAssertNil(parsed.boxSpec, "boxSpec should not match \(raw)")
            XCTAssertNil(parsed.typographySpec, "typographySpec should not match \(raw)")
            XCTAssertLessThan(parsed.textTailStart, parsed.entries.count, "textTailStart must leave modifier on outer chain for \(raw)")
            XCTAssertNil(parsed.textTailBoxSpec, "textTailBoxSpec should not match \(raw)")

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
        host.locals.of(host.root).declare("a11y_field mail\nscope unread")

        let styledNode = Node(
            kind: "text",
            id: "focus-scope-clipboard-projection",
            text: "Ready",
            action: "",
            params: [:],
            args: [:],
            props: [
                "with": """
                accessibility-focused a11y_field=mail
                accessibility-default-focus a11y_field=mail
                accessibility-focused invalid=
                search-scopes scope; all=All, unread=Unread
                search-scopes invalid
                paste-destination pasted_set
                paste-destination
                cuttable Ready; cut_ready
                cuttable a; b; c
                projection 1 0 0 1 4 0
                projection 1 0 0 0 0 1 0 0 0 0 1 0 2 3 0 1
                projection 1 0 0 1 nan 0
                """,
            ],
            children: []
        )

        // Offscreen render with host/route and without host/route (widget/standalone safety).
        let withHostImage = ImageRenderer(
            content: NodeView(node: styledNode, route: host.root, host: host)
                .frame(width: 220, height: 80)
                .environment(\.theme, .system)
        ).cgImage
        XCTAssertNotNil(withHostImage)

        let withoutHostImage = ImageRenderer(
            content: Text("Standalone")
                .modifier(Modified(list: Modified.parse(styledNode.prop("with")), act: { _ in }))
                .frame(width: 220, height: 80)
                .environment(\.theme, .system)
        ).cgImage
        XCTAssertNotNil(withoutHostImage)

        #if os(macOS)
        let (window, hosting) = hostInWindow(
            NodeView(node: styledNode, route: host.root, host: host)
                .environment(\.theme, .system),
            width: 260,
            height: 100
        )
        defer { window.orderOut(nil) }
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        XCTAssertGreaterThan(hosting.fittingSize.height, 0)
        // Mounting with a valid stored scope must not overwrite LocalState.
        XCTAssertEqual(host.locals.of(host.root).box("scope").value, "unread")

        // Mounting with an unset scope must fall back cleanly without clobbering LocalState.
        let unsetNode = Node(
            kind: "text",
            id: "unset-scope",
            text: "Unset",
            action: "",
            params: [:],
            args: [:],
            props: ["with": "search-scopes fresh_scope; all=All, unread=Unread"],
            children: []
        )
        let (unsetWindow, unsetHosting) = hostInWindow(
            NodeView(node: unsetNode, route: host.root, host: host)
                .environment(\.theme, .system),
            width: 220,
            height: 80
        )
        defer { unsetWindow.orderOut(nil) }
        unsetHosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        XCTAssertEqual(host.locals.of(host.root).box("fresh_scope").value, "")
        #endif
    }
}
