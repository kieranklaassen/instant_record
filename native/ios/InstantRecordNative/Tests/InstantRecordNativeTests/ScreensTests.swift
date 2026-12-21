import SwiftUI
import XCTest
@testable import InstantRecordNative

final class ScreensTests: XCTestCase {
    // MARK: - Screens Registration & Lookup

    @MainActor
    func testScreensRegistersLooksUpAndReplacesViews() {
        var screens = Screens()
        XCTAssertFalse(screens.has("InboxView"))
        XCTAssertNil(screens.view("InboxView", Props(params: [:]), Actions(host: nil, route: Route("inbox"))))

        var callLog: [String] = []
        screens.register("InboxView") { props, _ in
            callLog.append("first:\(props["title"])")
            return Text(props["title"])
        }
        XCTAssertTrue(screens.has("InboxView"))
        XCTAssertNotNil(screens.view("InboxView", Props(params: ["title": "A"]), Actions(host: nil, route: Route("inbox"))))
        XCTAssertEqual(callLog, ["first:A"])

        // Re-registering under the same name replaces the previous builder.
        screens.register("InboxView") { props, _ in
            callLog.append("second:\(props["title"])")
            return Text(props["title"])
        }
        XCTAssertNotNil(screens.view("InboxView", Props(params: ["title": "B"]), Actions(host: nil, route: Route("inbox"))))
        XCTAssertEqual(callLog, ["first:A", "second:B"])
    }

    // MARK: - Props Decoding & Defaults

    func testPropsReadsScalarsNestedObjectsRecordListsAndScalarLists() {
        let root = node("swift", text: "TicketView", children: [
            prop("subject", type: "string", text: "Printer offline"),
            prop("archived", type: "bool", text: "true"),
            prop("unread", type: "int", text: "7"),
            prop("score", type: "float", text: "4.25"),
            prop("sent", type: "date", text: "2026-11-19T06:21:00Z"),
            node("record", props: ["name": "sender"], children: [
                prop("name", type: "string", text: "Maya"),
                prop("verified", type: "bool", text: "true"),
            ]),
            // Unnamed record directly under root is ignored by nestedObjects.
            node("record", children: [
                prop("ignored", type: "string", text: "yes"),
            ]),
            node("props", props: ["name": "messages"], children: [
                node("record", children: [prop("body", type: "string", text: "First")]),
                node("record", children: [prop("body", type: "string", text: "Second")]),
            ]),
            node("props", props: ["name": "tags"], children: [
                prop("", type: "string", text: "urgent"),
                prop("", type: "string", text: "hardware"),
            ]),
            node("props", props: ["name": "empty_list"], children: []),
        ])

        let props = Props(root)

        XCTAssertEqual(props["subject"], "Printer offline")
        XCTAssertTrue(props.bool("archived"))
        XCTAssertEqual(props.int("unread"), 7)
        XCTAssertEqual(props.double("score"), 4.25)
        XCTAssertEqual(props.date("sent"), Moment.date("2026-11-19T06:21:00Z"))

        XCTAssertEqual(props.nested("sender")?["name"], "Maya")
        XCTAssertEqual(props.nested("sender")?.bool("verified"), true)
        XCTAssertNil(props.nested(""))
        XCTAssertNil(props.nested("missing"))

        XCTAssertEqual(props.list("messages").map { $0["body"] }, ["First", "Second"])
        XCTAssertEqual(props.list("empty_list"), [])
        XCTAssertEqual(props.list("missing"), [])

        XCTAssertEqual(props.scalarLists["tags"], [
            Props.Value(type: "string", text: "urgent"),
            Props.Value(type: "string", text: "hardware"),
        ])
        XCTAssertNil(props.scalarLists["messages"])
        XCTAssertNil(props.scalarLists["empty_list"])
    }

    func testPropsReturnsDefaultsOnTypeMismatchMalformedValuesAndMissingKeys() {
        let root = node("swift", text: "EdgeView", children: [
            prop("as_string", type: "string", text: "true"),
            prop("num_string", type: "string", text: "42"),
            prop("bad_int", type: "int", text: "not-an-int"),
            prop("bad_float", type: "float", text: "not-a-float"),
            prop("bad_date", type: "date", text: "not-a-date"),
            prop("false_flag", type: "bool", text: "false"),
            prop("weird_flag", type: "bool", text: "1"),
            prop("int_val", type: "int", text: "9"),
        ])

        let props = Props(root)

        XCTAssertEqual(props["as_string"], "true")
        XCTAssertEqual(props["int_val"], "9")
        XCTAssertEqual(props["missing"], "")

        XCTAssertFalse(props.bool("as_string"))
        XCTAssertEqual(props.int("num_string"), 0)
        XCTAssertEqual(props.double("num_string"), 0)
        XCTAssertEqual(props.double("int_val"), 0)
        XCTAssertNil(props.date("as_string"))

        XCTAssertEqual(props.int("bad_int"), 0)
        XCTAssertEqual(props.double("bad_float"), 0)
        XCTAssertNil(props.date("bad_date"))
        XCTAssertFalse(props.bool("false_flag"))
        XCTAssertFalse(props.bool("weird_flag"))

        XCTAssertFalse(props.bool("missing"))
        XCTAssertEqual(props.int("missing"), 0)
        XCTAssertEqual(props.double("missing"), 0)
        XCTAssertNil(props.date("missing"))
    }

    func testPropsDoubleRejectsNonFiniteFloatValues() {
        for raw in ["nan", "NaN", "inf", "+inf", "-inf", "1e999", "-1e999"] {
            let root = node("swift", text: "FloatView", children: [
                prop("metric", type: "float", text: raw),
            ])
            let props = Props(root)
            XCTAssertEqual(props.double("metric"), 0, "Expected 0 for non-finite float '\(raw)'")
            XCTAssertTrue(props.double("metric").isFinite, "Expected finite value for '\(raw)'")
        }
    }

    func testPropsDuplicateKeysUseLastValue() {
        let root = node("swift", text: "DupView", children: [
            prop("title", type: "string", text: "Old"),
            prop("title", type: "string", text: "New"),
            node("record", props: ["name": "owner"], children: [prop("name", type: "string", text: "First")]),
            node("record", props: ["name": "owner"], children: [prop("name", type: "string", text: "Second")]),
            node("props", props: ["name": "items"], children: [
                node("record", children: [prop("id", type: "string", text: "1")]),
            ]),
            node("props", props: ["name": "items"], children: [
                node("record", children: [prop("id", type: "string", text: "2")]),
            ]),
            node("props", props: ["name": "labels"], children: [prop("", type: "string", text: "old")]),
            node("props", props: ["name": "labels"], children: [prop("", type: "string", text: "new")]),
        ])

        let props = Props(root)
        XCTAssertEqual(props["title"], "New")
        XCTAssertEqual(props.nested("owner")?["name"], "Second")
        XCTAssertEqual(props.list("items").map { $0["id"] }, ["2"])
        XCTAssertEqual(props.scalarLists["labels"], [Props.Value(type: "string", text: "new")])
    }

    func testPropsMixedDuplicateListsClearOpposingEntriesSoLastWins() {
        let root = node("swift", text: "MixedDupLists", children: [
            node("props", props: ["name": "cleared"], children: [prop("", type: "string", text: "stale")]),
            node("props", props: ["name": "cleared"], children: []),
            node("props", props: ["name": "scalar_to_record"], children: [prop("", type: "string", text: "stale")]),
            node("props", props: ["name": "scalar_to_record"], children: [
                node("record", children: [prop("id", type: "string", text: "r1")]),
            ]),
            node("props", props: ["name": "record_to_scalar"], children: [
                node("record", children: [prop("id", type: "string", text: "stale")]),
            ]),
            node("props", props: ["name": "record_to_scalar"], children: [prop("", type: "string", text: "fresh")]),
        ])

        let props = Props(root)

        XCTAssertEqual(props.list("cleared"), [])
        XCTAssertEqual(props.lists["cleared"], [])
        XCTAssertNil(props.scalarLists["cleared"])

        XCTAssertEqual(props.list("scalar_to_record").map { $0["id"] }, ["r1"])
        XCTAssertNil(props.scalarLists["scalar_to_record"])

        XCTAssertEqual(props.list("record_to_scalar"), [])
        XCTAssertNil(props.lists["record_to_scalar"])
        XCTAssertEqual(props.scalarLists["record_to_scalar"], [Props.Value(type: "string", text: "fresh")])
    }

    func testPropsInitFromParamsTreatsAllEntriesAsStrings() {
        let props = Props(params: ["id": "42", "active": "true", "ratio": "1.5"])

        XCTAssertEqual(props["id"], "42")
        XCTAssertEqual(props["active"], "true")
        XCTAssertEqual(props["ratio"], "1.5")
        XCTAssertEqual(props["missing"], "")

        // Typed accessors require matching declared types, not "string".
        XCTAssertEqual(props.int("id"), 0)
        XCTAssertFalse(props.bool("active"))
        XCTAssertEqual(props.double("ratio"), 0)
        XCTAssertNil(props.date("id"))
        XCTAssertTrue(props.nestedObjects.isEmpty)
        XCTAssertTrue(props.lists.isEmpty)
        XCTAssertTrue(props.scalarLists.isEmpty)

        XCTAssertEqual(props, Props(params: ["ratio": "1.5", "id": "42", "active": "true"]))
        XCTAssertNotEqual(props, Props(params: ["id": "43"]))
    }

    // MARK: - Actions.perform

    func testActionsPerformForwardsToHostAndNoOpsWithNilHost() {
        let engine = FakeEngine()
        let route = Route("mailbox", ["member": "maya"])
        let host = AppHost(
            engine: engine,
            root: route,
            views: Screens(),
            store: { _ in AppHost.Store(database: "", endpoint: "") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        host.start()
        host.settle()

        let actions = Actions(host: host, route: route)
        actions.perform("reply", ["id": "m1"], values: ["body": "Thanks"])
        host.settle()

        XCTAssertTrue(
            engine.calls.contains("action mailbox member=maya reply id=m1 values body=Thanks"),
            "Unexpected engine calls: \(engine.calls)"
        )

        // Nil host (e.g. a Swift view opened directly by address) safely no-ops.
        let detached = Actions(host: nil, route: Route("swift:StandaloneView"))
        detached.perform("archive", ["id": "m1"], values: ["note": "none"])
    }

    // MARK: - Helpers

    private func prop(_ name: String, type: String, text: String) -> Node {
        node("prop", text: text, props: ["name": name, "type": type])
    }

    private func node(
        _ kind: String,
        id: String = "",
        text: String = "",
        props: [String: String] = [:],
        children: [Node] = []
    ) -> Node {
        Node(kind: kind, id: id, text: text, action: "", params: [:], args: [:], props: props, children: children)
    }
}
