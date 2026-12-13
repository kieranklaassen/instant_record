import SwiftUI
import XCTest
@testable import InstantRecordNative

@MainActor
final class InteractiveModifiersTests: XCTestCase {
    // MARK: - on-change

    func testOnChangeSpecParsesSpaceAndSemicolonDelimitersAndRejectsMalformedInputs() {
        XCTAssertEqual(
            InteractiveModifiers.onChangeSpec("query search_changed"),
            InteractiveModifiers.OnChangeSpec(local: "query", action: "search_changed")
        )
        XCTAssertEqual(
            InteractiveModifiers.onChangeSpec("  query   local:set dirty true  "),
            InteractiveModifiers.OnChangeSpec(local: "query", action: "local:set dirty true")
        )
        XCTAssertEqual(
            InteractiveModifiers.onChangeSpec("page; page_changed"),
            InteractiveModifiers.OnChangeSpec(local: "page", action: "page_changed")
        )
        XCTAssertEqual(
            InteractiveModifiers.onChangeSpec(" page ; local:toggle dirty "),
            InteractiveModifiers.OnChangeSpec(local: "page", action: "local:toggle dirty")
        )

        for bad in ["", "   ", "query", "query   ", "; action", "query;", "query;   ", "two words; action", "a; b; c"] {
            XCTAssertNil(InteractiveModifiers.onChangeSpec(bad), "Expected nil onChangeSpec for \(bad.debugDescription)")
        }
    }

    func testOnChangeSpecValuesIncludeLocalNewAndOldWithoutDuplicateKeyTrap() {
        let normal = InteractiveModifiers.OnChangeSpec(local: "filter", action: "filter_changed")
        XCTAssertEqual(
            normal.values(old: "all", new: "open"),
            ["filter": "open", "value": "open", "old": "all"]
        )

        let valueNamed = InteractiveModifiers.OnChangeSpec(local: "value", action: "changed")
        XCTAssertEqual(
            valueNamed.values(old: "before", new: "after"),
            ["value": "after", "old": "before"]
        )

        let oldNamed = InteractiveModifiers.OnChangeSpec(local: "old", action: "changed")
        XCTAssertEqual(
            oldNamed.values(old: "before", new: "after"),
            ["old": "after", "value": "after"]
        )
    }

    // MARK: - focused

    func testFocusSpecParsesBooleanAndValueMatchingFormsAndRejectsInvalidInputs() {
        XCTAssertEqual(
            InteractiveModifiers.focusSpec("email_focus"),
            InteractiveModifiers.FocusSpec(local: "email_focus", matchValue: nil)
        )
        XCTAssertEqual(
            InteractiveModifiers.focusSpec("  email_focus  "),
            InteractiveModifiers.FocusSpec(local: "email_focus", matchValue: nil)
        )
        XCTAssertEqual(
            InteractiveModifiers.focusSpec("active=email"),
            InteractiveModifiers.FocusSpec(local: "active", matchValue: "email")
        )
        XCTAssertEqual(
            InteractiveModifiers.focusSpec(" active = first name "),
            InteractiveModifiers.FocusSpec(local: "active", matchValue: "first name")
        )
        XCTAssertEqual(
            InteractiveModifiers.focusSpec("active=a=b"),
            InteractiveModifiers.FocusSpec(local: "active", matchValue: "a=b")
        )

        for bad in ["", "   ", "two words", "=email", "   =email", "active=", "active=   ", "two words=email"] {
            XCTAssertNil(InteractiveModifiers.focusSpec(bad), "Expected nil focusSpec for \(bad.debugDescription)")
        }
    }

    func testFocusSpecBooleanTwoWaySyncGuardsAgainstRedundantWrites() {
        let spec = InteractiveModifiers.FocusSpec(local: "focused_flag", matchValue: nil)

        XCTAssertTrue(spec.isFocused(for: "true"))
        XCTAssertFalse(spec.isFocused(for: "false"))
        XCTAssertFalse(spec.isFocused(for: ""))
        XCTAssertFalse(spec.isFocused(for: "other"))

        XCTAssertEqual(spec.nextStoredValue(focused: true, currentStoredValue: ""), "true")
        XCTAssertEqual(spec.nextStoredValue(focused: true, currentStoredValue: "false"), "true")
        XCTAssertNil(spec.nextStoredValue(focused: true, currentStoredValue: "true"))

        XCTAssertEqual(spec.nextStoredValue(focused: false, currentStoredValue: "true"), "false")
        XCTAssertEqual(spec.nextStoredValue(focused: false, currentStoredValue: ""), "false")
        XCTAssertNil(spec.nextStoredValue(focused: false, currentStoredValue: "false"))
    }

    func testFocusSpecValueMatchingTwoWaySyncNeverClobbersSiblingField() {
        let email = InteractiveModifiers.FocusSpec(local: "active", matchValue: "email")

        XCTAssertTrue(email.isFocused(for: "email"))
        XCTAssertFalse(email.isFocused(for: "subject"))
        XCTAssertFalse(email.isFocused(for: ""))

        // Gaining focus writes the matched value unless already set.
        XCTAssertEqual(email.nextStoredValue(focused: true, currentStoredValue: ""), "email")
        XCTAssertEqual(email.nextStoredValue(focused: true, currentStoredValue: "subject"), "email")
        XCTAssertNil(email.nextStoredValue(focused: true, currentStoredValue: "email"))

        // Losing focus clears only when still holding this field's value.
        XCTAssertEqual(email.nextStoredValue(focused: false, currentStoredValue: "email"), "")
        XCTAssertNil(email.nextStoredValue(focused: false, currentStoredValue: "subject"))
        XCTAssertNil(email.nextStoredValue(focused: false, currentStoredValue: ""))
    }

    // MARK: - default-focus

    func testDefaultFocusSpecParsesFlagsAndLocalBindings() {
        XCTAssertEqual(InteractiveModifiers.defaultFocusSpec(""), .enabled)
        XCTAssertEqual(InteractiveModifiers.defaultFocusSpec("true"), .enabled)
        XCTAssertEqual(InteractiveModifiers.defaultFocusSpec(" true "), .enabled)
        XCTAssertEqual(InteractiveModifiers.defaultFocusSpec("false"), .disabled)
        XCTAssertEqual(InteractiveModifiers.defaultFocusSpec(" false "), .disabled)
        XCTAssertEqual(
            InteractiveModifiers.defaultFocusSpec("email_focus"),
            .local(InteractiveModifiers.FocusSpec(local: "email_focus", matchValue: nil))
        )
        XCTAssertEqual(
            InteractiveModifiers.defaultFocusSpec("active=email"),
            .local(InteractiveModifiers.FocusSpec(local: "active", matchValue: "email"))
        )

        for bad in ["   ", "two words", "=email", "active=", "active=   ", "two words=email"] {
            XCTAssertNil(InteractiveModifiers.defaultFocusSpec(bad), "Expected nil defaultFocusSpec for \(bad.debugDescription)")
        }
    }

    func testFocusStylePlanCoordinatesFocusedAndDefaultFocusAcrossCombinations() {
        let emailSpec = InteractiveModifiers.FocusSpec(local: "active", matchValue: "email")
        let noteSpec = InteractiveModifiers.FocusSpec(local: "active", matchValue: "note")
        let flagSpec = InteractiveModifiers.FocusSpec(local: "note_focused", matchValue: nil)

        // No focus modifiers.
        XCTAssertNil(InteractiveModifiers.FocusStylePlan.resolve(from: []))
        XCTAssertNil(InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("padding 8\ncorner 12")))

        // focused alone (boolean and local=value).
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("focused note_focused")),
            InteractiveModifiers.FocusStylePlan(focusSpec: flagSpec, isDefault: false, anchorIndex: 0)
        )
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("focused active=email")),
            InteractiveModifiers.FocusStylePlan(focusSpec: emailSpec, isDefault: false, anchorIndex: 0)
        )

        // default-focus alone (.enabled, .disabled, .local).
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("default-focus")),
            InteractiveModifiers.FocusStylePlan(focusSpec: nil, isDefault: true, anchorIndex: 0)
        )
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("default-focus true")),
            InteractiveModifiers.FocusStylePlan(focusSpec: nil, isDefault: true, anchorIndex: 0)
        )
        XCTAssertNil(InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("default-focus false")))
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("default-focus active=email")),
            InteractiveModifiers.FocusStylePlan(focusSpec: emailSpec, isDefault: true, anchorIndex: 0)
        )

        // focused + bare default-focus (both orders) yields one unified plan with isDefault = true.
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("focused note_focused\ndefault-focus")),
            InteractiveModifiers.FocusStylePlan(focusSpec: flagSpec, isDefault: true, anchorIndex: 1)
        )
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("default-focus true\nfocused note_focused")),
            InteractiveModifiers.FocusStylePlan(focusSpec: flagSpec, isDefault: true, anchorIndex: 1)
        )

        // focused + matching default-focus local yields one unified plan at the last entry.
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("focused active=email\ndefault-focus active=email")),
            InteractiveModifiers.FocusStylePlan(focusSpec: emailSpec, isDefault: true, anchorIndex: 1)
        )

        // focused + different default-focus local: explicit focused owns the binding, default-focus activates isDefault.
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("focused active=email\ndefault-focus active=note")),
            InteractiveModifiers.FocusStylePlan(focusSpec: emailSpec, isDefault: true, anchorIndex: 1)
        )
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("default-focus active=note\nfocused active=email")),
            InteractiveModifiers.FocusStylePlan(focusSpec: emailSpec, isDefault: true, anchorIndex: 1)
        )

        // focused + explicit default-focus false keeps isDefault = false on the single binding.
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("focused note_focused\ndefault-focus false")),
            InteractiveModifiers.FocusStylePlan(focusSpec: flagSpec, isDefault: false, anchorIndex: 1)
        )
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("default-focus false\nfocused note_focused")),
            InteractiveModifiers.FocusStylePlan(focusSpec: flagSpec, isDefault: false, anchorIndex: 1)
        )

        // Duplicate focused entries: last valid wins, earlier entries do not anchor.
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("focused active=email\nfocused active=note")),
            InteractiveModifiers.FocusStylePlan(focusSpec: noteSpec, isDefault: false, anchorIndex: 1)
        )
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("focused active=email\nfocused active=email")),
            InteractiveModifiers.FocusStylePlan(focusSpec: emailSpec, isDefault: false, anchorIndex: 1)
        )

        // Duplicate default-focus entries: last valid wins.
        XCTAssertNil(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("default-focus active=email\ndefault-focus false"))
        )
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("default-focus false\ndefault-focus true")),
            InteractiveModifiers.FocusStylePlan(focusSpec: nil, isDefault: true, anchorIndex: 1)
        )

        // Invalid entries are ignored and do not steal anchorIndex.
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("focused active=email\nfocused invalid=")),
            InteractiveModifiers.FocusStylePlan(focusSpec: emailSpec, isDefault: false, anchorIndex: 0)
        )
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("focused active=email\ndefault-focus invalid=")),
            InteractiveModifiers.FocusStylePlan(focusSpec: emailSpec, isDefault: false, anchorIndex: 0)
        )

        // Anchor index tracks fullList position when interleaved with unrelated modifiers.
        XCTAssertEqual(
            InteractiveModifiers.FocusStylePlan.resolve(from: Modified.parse("padding 8\nfocused active=email\ncorner 12\ndefault-focus")),
            InteractiveModifiers.FocusStylePlan(focusSpec: emailSpec, isDefault: true, anchorIndex: 3)
        )
    }

    // MARK: - drop-destination

    func testDropDestinationSpecParsesActionAndHandlesDropsWithFiniteCoordinates() {
        XCTAssertEqual(
            InteractiveModifiers.dropDestinationSpec("dropped"),
            InteractiveModifiers.DropDestinationSpec(action: "dropped")
        )
        XCTAssertEqual(
            InteractiveModifiers.dropDestinationSpec("  local:set dropped true  "),
            InteractiveModifiers.DropDestinationSpec(action: "local:set dropped true")
        )
        XCTAssertNil(InteractiveModifiers.dropDestinationSpec(""))
        XCTAssertNil(InteractiveModifiers.dropDestinationSpec("   "))

        let spec = InteractiveModifiers.DropDestinationSpec(action: "receive_drop")
        var recorded: [(String, [String: String])] = []

        XCTAssertTrue(
            spec.handle(items: ["Hello"], location: CGPoint(x: 12.345, y: 40.0)) { action, values in
                recorded.append((action, values))
            }
        )
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded[0].0, "receive_drop")
        XCTAssertEqual(
            recorded[0].1,
            [
                "text": "Hello",
                "items": #"["Hello"]"#,
                "count": "1",
                "x": "12.35",
                "y": "40",
            ]
        )

        // Multiple items, URLs (no escaped slashes), and negative coordinates.
        XCTAssertTrue(
            spec.handle(items: ["https://example.com/a", "line\n2"], location: CGPoint(x: -5.5, y: 0)) { action, values in
                recorded.append((action, values))
            }
        )
        XCTAssertEqual(recorded.count, 2)
        XCTAssertEqual(recorded[1].1["text"], "https://example.com/a")
        XCTAssertEqual(recorded[1].1["items"], #"["https://example.com/a","line\n2"]"#)
        XCTAssertEqual(recorded[1].1["count"], "2")
        XCTAssertEqual(recorded[1].1["x"], "-5.5")
        XCTAssertEqual(recorded[1].1["y"], "0")

        // Rejects empty items and non-finite coordinates without calling perform.
        XCTAssertFalse(spec.handle(items: [], location: CGPoint(x: 1, y: 2)) { _, _ in XCTFail("Should not perform on empty items") })
        XCTAssertFalse(spec.handle(items: ["A"], location: CGPoint(x: CGFloat.nan, y: 2)) { _, _ in XCTFail("Should not perform on NaN x") })
        XCTAssertFalse(spec.handle(items: ["A"], location: CGPoint(x: 1, y: CGFloat.infinity)) { _, _ in XCTFail("Should not perform on Inf y") })
        XCTAssertFalse(spec.handle(items: ["A"], location: CGPoint(x: -CGFloat.infinity, y: 0)) { _, _ in XCTFail("Should not perform on -Inf x") })
    }

    // MARK: - on-continuous-hover

    func testContinuousHoverSpecParsesActionAndMapsActiveAndEndedPhases() {
        XCTAssertEqual(
            InteractiveModifiers.continuousHoverSpec("pointer_moved"),
            InteractiveModifiers.ContinuousHoverSpec(action: "pointer_moved")
        )
        XCTAssertEqual(
            InteractiveModifiers.continuousHoverSpec("  track_hover  "),
            InteractiveModifiers.ContinuousHoverSpec(action: "track_hover")
        )
        XCTAssertNil(InteractiveModifiers.continuousHoverSpec(""))
        XCTAssertNil(InteractiveModifiers.continuousHoverSpec("   "))

        let spec = InteractiveModifiers.ContinuousHoverSpec(action: "track_hover")
        var recorded: [(String, [String: String])] = []

        spec.handle(phase: .active(CGPoint(x: 18.256, y: 9.5))) { action, values in
            recorded.append((action, values))
        }
        spec.handle(phase: .ended) { action, values in
            recorded.append((action, values))
        }
        spec.handle(phase: .active(CGPoint(x: CGFloat.nan, y: 4))) { _, _ in
            XCTFail("Should ignore NaN hover coordinates")
        }
        spec.handle(phase: .active(CGPoint(x: 4, y: CGFloat.infinity))) { _, _ in
            XCTFail("Should ignore infinite hover coordinates")
        }

        XCTAssertEqual(recorded.count, 2)
        XCTAssertEqual(recorded[0].0, "track_hover")
        XCTAssertEqual(recorded[0].1, ["phase": "active", "x": "18.26", "y": "9.5"])
        XCTAssertEqual(recorded[1].0, "track_hover")
        XCTAssertEqual(recorded[1].1, ["phase": "ended"])
    }

    func testHoverDispatcherDeduplicatesThrottlesAndResetsOnEnded() {
        let spec = InteractiveModifiers.ContinuousHoverSpec(action: "track_hover")
        var dispatcher = InteractiveModifiers.HoverDispatcher(minInterval: 0.05)
        var recorded: [(String, [String: String])] = []
        let record: (String, [String: String]) -> Void = { action, values in
            recorded.append((action, values))
        }

        // Initial active event dispatches immediately.
        XCTAssertTrue(dispatcher.handle(spec: spec, phase: .active(CGPoint(x: 10.0, y: 20.0)), now: 0.10, perform: record))
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded[0].1, ["phase": "active", "x": "10", "y": "20"])

        // Rapid moves inside the 50ms throttle window are suppressed.
        XCTAssertFalse(dispatcher.handle(spec: spec, phase: .active(CGPoint(x: 11.0, y: 20.0)), now: 0.11, perform: record))
        XCTAssertFalse(dispatcher.handle(spec: spec, phase: .active(CGPoint(x: 12.0, y: 21.0)), now: 0.149, perform: record))
        XCTAssertEqual(recorded.count, 1)

        // Sub-0.01pt jitter formatting to identical Touch.written coordinates is suppressed even past the interval.
        XCTAssertFalse(dispatcher.handle(spec: spec, phase: .active(CGPoint(x: 10.004, y: 20.001)), now: 0.20, perform: record))
        XCTAssertEqual(recorded.count, 1)

        // Non-finite coordinates are ignored without disturbing dedup/throttle state.
        XCTAssertFalse(dispatcher.handle(spec: spec, phase: .active(CGPoint(x: CGFloat.nan, y: 20.0)), now: 0.21, perform: record))
        XCTAssertFalse(dispatcher.handle(spec: spec, phase: .active(CGPoint(x: 10.0, y: CGFloat.infinity)), now: 0.22, perform: record))
        XCTAssertFalse(dispatcher.handle(spec: spec, phase: .active(CGPoint(x: -CGFloat.infinity, y: 0.0)), now: 0.23, perform: record))
        XCTAssertEqual(recorded.count, 1)

        // Distinct coordinates after the throttle interval dispatch immediately (including exact 0.05s IEEE-754 boundary).
        var boundaryDispatcher = InteractiveModifiers.HoverDispatcher(minInterval: 0.05)
        var boundaryRecorded: [[String: String]] = []
        XCTAssertTrue(boundaryDispatcher.handle(spec: spec, phase: .active(CGPoint(x: 1, y: 2)), now: 0.10) { _, v in boundaryRecorded.append(v) })
        XCTAssertTrue(boundaryDispatcher.handle(spec: spec, phase: .active(CGPoint(x: 3, y: 4)), now: 0.15) { _, v in boundaryRecorded.append(v) })
        XCTAssertEqual(boundaryRecorded.count, 2)

        XCTAssertTrue(dispatcher.handle(spec: spec, phase: .active(CGPoint(x: 15.25, y: 25.5)), now: 0.25, perform: record))
        XCTAssertEqual(recorded.count, 2)
        XCTAssertEqual(recorded[1].1, ["phase": "active", "x": "15.25", "y": "25.5"])

        // Ended always dispatches immediately even inside the throttle window.
        XCTAssertTrue(dispatcher.handle(spec: spec, phase: .ended, now: 0.26, perform: record))
        XCTAssertEqual(recorded.count, 3)
        XCTAssertEqual(recorded[2].1, ["phase": "ended"])

        // Repeated ended events are suppressed.
        XCTAssertFalse(dispatcher.handle(spec: spec, phase: .ended, now: 0.27, perform: record))
        XCTAssertFalse(dispatcher.handle(spec: spec, phase: .ended, now: 0.50, perform: record))
        XCTAssertEqual(recorded.count, 3)

        // Re-entering at the exact same coordinates fires immediately because ended reset dedup/throttle state.
        XCTAssertTrue(dispatcher.handle(spec: spec, phase: .active(CGPoint(x: 15.25, y: 25.5)), now: 0.28, perform: record))
        XCTAssertEqual(recorded.count, 4)
        XCTAssertEqual(recorded[3].1, ["phase": "active", "x": "15.25", "y": "25.5"])

        // Switching to a different action while active dispatches immediately rather than deduping across actions.
        let otherSpec = InteractiveModifiers.ContinuousHoverSpec(action: "other_hover")
        XCTAssertTrue(dispatcher.handle(spec: otherSpec, phase: .active(CGPoint(x: 15.25, y: 25.5)), now: 0.29, perform: record))
        XCTAssertEqual(recorded.count, 5)
        XCTAssertEqual(recorded[4].0, "other_hover")
    }

    // MARK: - Fast-path and Widget exclusions

    func testInteractiveModifiersBypassFastPathsAndAreExcludedFromWidgets() {
        let interactiveStyles = [
            "on-change open changed",
            "focused active=mail",
            "default-focus active=mail",
            "drop-destination dropped",
            "on-continuous-hover pointer_moved",
        ]

        for style in interactiveStyles {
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

    func testOnChangeStepFiresOnlyOnSubsequentMutationsWithOldAndNewValues() {
        let engine = FakeEngine()
        let host = makeHost(engine: engine)
        let route = host.root
        host.locals.of(route).declare("filter all")

        let node = Node(
            kind: "text",
            id: "watched",
            text: "Watcher",
            action: "",
            params: [:],
            args: ["scope": "inbox"],
            props: ["with": "on-change filter filter_changed"],
            children: []
        )

        let (window, hosting) = hostInWindow(
            NodeView(node: node, route: route, host: host).environment(\.theme, .system),
            width: 200,
            height: 80
        )
        defer { window.orderOut(nil) }

        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let initialActions = engine.calls.filter { $0.hasPrefix("action ") }
        XCTAssertTrue(initialActions.isEmpty, "on-change must not fire on initial mount, got: \(initialActions)")

        host.write("unread", to: "filter", on: route, moving: false)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        let afterWrite = engine.calls.filter { $0.hasPrefix("action ") }
        XCTAssertEqual(afterWrite.count, 1, "Expected 1 action after local change, got: \(afterWrite)")
        XCTAssertTrue(afterWrite[0].contains("filter_changed"), "Expected filter_changed action: \(afterWrite[0])")
        XCTAssertTrue(afterWrite[0].contains("scope=inbox"), "Expected node.args forwarded: \(afterWrite[0])")
        XCTAssertTrue(afterWrite[0].contains("filter=unread"), "Expected local key in values: \(afterWrite[0])")
        XCTAssertTrue(afterWrite[0].contains("value=unread"), "Expected value key in values: \(afterWrite[0])")
        XCTAssertTrue(afterWrite[0].contains("old=all"), "Expected old key in values: \(afterWrite[0])")

        // Writing the same value again must not re-fire.
        host.write("unread", to: "filter", on: route, moving: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }.count, 1)

        // Switching the observed local name must not spuriously fire even if the new local holds a different value.
        host.locals.of(route).write("pinned", to: "other")
        let switchedNode = Node(
            kind: "text",
            id: "watched",
            text: "Watcher",
            action: "",
            params: [:],
            args: ["scope": "inbox"],
            props: ["with": "on-change other other_changed"],
            children: []
        )
        hosting.rootView = AnyView(
            NodeView(node: switchedNode, route: route, host: host).environment(\.theme, .system)
        )
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }.count, 1)
    }

    func testOnChangeWorksInsideMovingModifierPathAndSupportsLocalActions() {
        let engine = FakeEngine()
        let host = makeHost(engine: engine)
        let route = host.root
        host.locals.of(route).declare("count 0\ndirty false")

        let node = Node(
            kind: "text",
            id: "moving-watcher",
            text: "Counter",
            action: "",
            params: [:],
            args: [:],
            props: ["with": "enter fade\non-change count; local:set dirty true"],
            children: []
        )

        let (window, hosting) = hostInWindow(
            NodeView(node: node, route: route, host: host).environment(\.theme, .system),
            width: 200,
            height: 80
        )
        defer { window.orderOut(nil) }

        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(host.local("dirty", on: route), "false")

        host.write("1", to: "count", on: route, moving: false)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(host.local("dirty", on: route), "true")
    }

    private func textFields(in view: NSView) -> [NSTextField] {
        var found: [NSTextField] = []
        if let field = view as? NSTextField, field.isEditable {
            found.append(field)
        }
        for subview in view.subviews {
            found.append(contentsOf: textFields(in: subview))
        }
        return found
    }

    func testUnifiedDefaultFocusAndFocusedDoesNotClearOnAppearAndSwitchesSiblingsWithoutClobbering() {
        let engine = FakeEngine()
        let host = makeHost(engine: engine)
        let route = host.root
        // Local starts empty ("") so default-focus + focused must not cancel default focus on appear.
        host.locals.of(route).declare("active")
        XCTAssertEqual(host.local("active", on: route), "")

        let stack = Node(
            kind: "stack",
            id: "",
            text: "",
            action: "",
            params: [:],
            args: [:],
            props: [:],
            children: [
                Node(
                    kind: "field",
                    id: "f1",
                    text: "",
                    action: "",
                    params: [:],
                    args: [:],
                    props: ["name": "email", "label": "Email", "with": "focused active=email\ndefault-focus active=email"],
                    children: []
                ),
                Node(
                    kind: "field",
                    id: "f2",
                    text: "",
                    action: "",
                    params: [:],
                    args: [:],
                    props: ["name": "note", "label": "Note", "with": "focused active=note"],
                    children: []
                ),
            ]
        )

        let (window, hosting) = hostInWindow(
            NodeView(node: stack, route: route, host: host).environment(\.theme, .system),
            width: 300,
            height: 160
        )
        defer { window.orderOut(nil) }

        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let fields = textFields(in: hosting)
        XCTAssertEqual(fields.count, 2, "Expected two editable text fields for email and note")

        // Grant focus to the default-focus field if the offscreen window did not already activate it,
        // then confirm unified FocusStep syncs active -> "email" and does not clear focus on appear.
        if host.local("active", on: route).isEmpty, let emailField = fields.first {
            XCTAssertTrue(window.makeFirstResponder(emailField))
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(host.local("active", on: route), "email")

        // Switch focus to sibling field ("note") programmatically and verify email blur never clobbers "note".
        host.write("note", to: "active", on: route, moving: false)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(host.local("active", on: route), "note")

        // Switch focus back to "email" and verify note blur never clobbers "email".
        host.write("email", to: "active", on: route, moving: false)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(host.local("active", on: route), "email")

        // Also test responder-driven sibling switch via AppKit firstResponder.
        if fields.count == 2 {
            XCTAssertTrue(window.makeFirstResponder(fields[1]))
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertEqual(host.local("active", on: route), "note")
        }
    }

    func testBooleanFocusedCombinedWithBareDefaultFocusSyncsFromEmptyLocal() {
        let engine = FakeEngine()
        let host = makeHost(engine: engine)
        let route = host.root
        host.locals.of(route).declare("note_focused")
        XCTAssertEqual(host.local("note_focused", on: route), "")

        let node = Node(
            kind: "field",
            id: "bare-default",
            text: "",
            action: "",
            params: [:],
            args: [:],
            props: ["name": "note", "label": "Note", "with": "focused note_focused\ndefault-focus"],
            children: []
        )

        let (window, hosting) = hostInWindow(
            NodeView(node: node, route: route, host: host).environment(\.theme, .system),
            width: 300,
            height: 80
        )
        defer { window.orderOut(nil) }

        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let fields = textFields(in: hosting)
        XCTAssertEqual(fields.count, 1)

        if host.local("note_focused", on: route).isEmpty, let field = fields.first {
            XCTAssertTrue(window.makeFirstResponder(field))
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(host.local("note_focused", on: route), "true")
    }

    func testDefaultFocusDropAndContinuousHoverMountCleanlyInNodeView() {
        let engine = FakeEngine()
        let host = makeHost(engine: engine)
        let route = host.root
        host.locals.of(route).declare("flag_focus false")

        let stack = Node(
            kind: "stack",
            id: "",
            text: "",
            action: "",
            params: [:],
            args: [:],
            props: [:],
            children: [
                Node(
                    kind: "field",
                    id: "f1",
                    text: "",
                    action: "",
                    params: [:],
                    args: [:],
                    props: ["name": "bare", "label": "Bare", "with": "default-focus"],
                    children: []
                ),
                Node(
                    kind: "field",
                    id: "f2",
                    text: "",
                    action: "",
                    params: [:],
                    args: [:],
                    props: ["name": "note", "label": "Note", "with": "focused flag_focus\ndefault-focus false"],
                    children: []
                ),
                Node(
                    kind: "text",
                    id: "drop",
                    text: "Drop here",
                    action: "",
                    params: [:],
                    args: ["slot": "main"],
                    props: ["with": "draggable DragMe\ndrop-destination dropped\non-continuous-hover pointer_moved"],
                    children: []
                ),
            ]
        )

        let (window, hosting) = hostInWindow(
            NodeView(node: stack, route: route, host: host).environment(\.theme, .system),
            width: 300,
            height: 200
        )
        defer { window.orderOut(nil) }

        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        host.write("true", to: "flag_focus", on: route, moving: false)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertEqual(host.local("flag_focus", on: route), "true")
    }
    #endif
}
