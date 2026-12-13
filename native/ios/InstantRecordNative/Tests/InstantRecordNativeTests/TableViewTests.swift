import Accessibility
import Foundation
import Observation
import os
import SwiftUI
import XCTest
@testable import InstantRecordNative

final class TableViewTests: XCTestCase {
    // MARK: - Mode Detection

    func testUsesNativeTableDistinguishesLegacyStaticGridFromNativeTable() {
        let staticWithHead = node("table", props: ["head": "true"], children: [
            node("line", children: [node("text", text: "Name")]),
            node("line", children: [node("text", text: "Ada")]),
        ])
        let staticWithoutHead = node("table", children: [
            node("line", children: [node("text", text: "A")]),
        ])
        XCTAssertFalse(TableSpec.usesNativeTable(staticWithHead))
        XCTAssertFalse(TableSpec.usesNativeTable(staticWithoutHead))

        let nativeTriggers: [Node] = [
            node("table", children: [node("table-column", text: "Name")]),
            node("table", props: ["selection": "chosen"]),
            node("table", props: ["multiple": "true"]),
            node("table", props: ["sort": "table_sort"]),
            node("table", props: ["sort_order": "name:asc"]),
            node("table", props: ["sort_action": "did_sort"]),
            node("table", props: ["sortable": "true"]),
            node("table", action: "row_selected"),
        ]
        for trigger in nativeTriggers {
            XCTAssertTrue(TableSpec.usesNativeTable(trigger), "Expected native Table for \(trigger)")
        }
    }

    // MARK: - Spec Parsing

    func testTableSpecParsesDeclaredColumnsWidthsClampingAndSortValues() {
        let tableNode = node(
            "table",
            action: "pick_row",
            args: ["scope": "orders"],
            props: [
                "head": "true",
                "selection": "chosen",
                "multiple": "true",
                "sort": "order_sort",
                "sort_order": "amount:desc",
                "sort_action": "sorted",
                "height": "280",
            ],
            children: [
                node("table-column", text: "Name", props: ["key": "name", "sortable": "true", "min_width": "120", "max_width": "80", "width": "100"]),
                node("table-column", text: "Amount", props: ["key": "amount", "sort_type": "number", "width": "90"]),
                node("table-column", text: "Created", props: ["sort_type": "date", "min_width": "bad", "max_width": "-10"]),
                node("table-column", text: "Notes"),
                node("line", id: "r1", args: ["amount": "12.50"], children: [
                    node("text", text: "Tea"),
                    node("text", text: "$12.50"),
                    node("date", text: "2026-11-19"),
                    node("labeled", text: "Tag", props: ["value": "Rush"]),
                ]),
                node("line", id: "r1", children: [
                    node("stack", children: [node("text", text: "Coffee"), node("text", text: "Dark")]),
                    node("text", text: "9.25"),
                ]),
                node("line", children: [
                    node("text", text: "Unnamed"),
                ]),
            ]
        )

        let spec = TableSpec.parse(tableNode)
        XCTAssertEqual(spec.args, ["scope": "orders"])
        XCTAssertEqual(spec.selectionLocal, "chosen")
        XCTAssertTrue(spec.multipleSelection)
        XCTAssertTrue(spec.selectionEnabled)
        XCTAssertEqual(spec.selectionAction, "pick_row")
        XCTAssertEqual(spec.sortLocal, "order_sort")
        XCTAssertEqual(spec.initialSortRaw, "amount:desc")
        XCTAssertEqual(spec.sortAction, "sorted")
        XCTAssertEqual(spec.height, 280)
        XCTAssertTrue(spec.hasSortableColumns)
        XCTAssertEqual(spec.rowOrder, ["r1", "r1#1", "#2"])
        XCTAssertEqual(spec.validRowIDs, ["r1", "r1#1", "#2"])

        XCTAssertEqual(spec.columns.count, 4)
        XCTAssertEqual(spec.columns[0].key, "name")
        XCTAssertTrue(spec.columns[0].sortable)
        XCTAssertEqual(spec.columns[0].sortKind, .text)
        XCTAssertEqual(spec.columns[0].minWidth, 120)
        XCTAssertEqual(spec.columns[0].maxWidth, 120, "maxWidth must clamp to >= minWidth")
        XCTAssertEqual(spec.columns[0].effectiveIdealWidth, 120, "ideal width clamps into [minWidth, maxWidth]")

        XCTAssertEqual(spec.columns[1].key, "amount")
        XCTAssertTrue(spec.columns[1].sortable, "sort_type implies sortable")
        XCTAssertEqual(spec.columns[1].sortKind, .number)
        XCTAssertEqual(spec.columns[1].effectiveMinWidth, 90)
        XCTAssertEqual(spec.columns[1].effectiveIdealWidth, 90)
        XCTAssertEqual(spec.columns[1].effectiveMaxWidth, 90)

        XCTAssertEqual(spec.columns[2].key, "Created")
        XCTAssertTrue(spec.columns[2].sortable)
        XCTAssertEqual(spec.columns[2].sortKind, .date)
        XCTAssertNil(spec.columns[2].minWidth)
        XCTAssertNil(spec.columns[2].maxWidth)

        XCTAssertEqual(spec.columns[3].key, "Notes")
        XCTAssertFalse(spec.columns[3].sortable)

        XCTAssertEqual(spec.rows.map(\.id), ["r1", "r1#1", "#2"])
        XCTAssertEqual(spec.rows[0].sortValues, ["Tea", "12.50", "2026-11-19", "Tag Rush"])
        XCTAssertEqual(spec.rows[1].sortValues, ["Coffee Dark", "9.25", "", ""])
        XCTAssertEqual(spec.rows[2].sortValues, ["Unnamed", "", "", ""])
    }

    func testTableSpecInfersColumnsFromHeaderRowAndCapsAtTenColumns() {
        let inferred = TableSpec.parse(node(
            "table",
            props: ["head": "true", "selection": "chosen", "sortable": "true"],
            children: [
                node("line", children: [node("text", text: "Item"), node("text", text: "Qty")]),
                node("line", id: "a", children: [node("text", text: "Pen"), node("text", text: "3"), node("text", text: "Extra")]),
                node("line", id: "b", children: [node("text", text: "Book"), node("text", text: "1")]),
            ]
        ))

        XCTAssertEqual(inferred.columns.map(\.title), ["Item", "Qty", ""])
        XCTAssertEqual(inferred.columns.map(\.key), ["Item", "Qty", "2"])
        XCTAssertTrue(inferred.columns.allSatisfy(\.sortable))
        XCTAssertEqual(inferred.rows.map(\.id), ["a", "b"])

        let headless = TableSpec.parse(node(
            "table",
            props: ["selection": "chosen"],
            children: [
                node("line", id: "x", children: [node("text", text: "One"), node("text", text: "Two")]),
            ]
        ))
        XCTAssertEqual(headless.columns.map(\.key), ["0", "1"])
        XCTAssertEqual(headless.rows.map(\.id), ["x"])

        let twelveColumns = (0..<12).map { node("table-column", text: "Col \($0)") }
        let capped = TableSpec.parse(node("table", children: twelveColumns))
        XCTAssertEqual(capped.columns.count, TableSpec.maxColumns)
    }

    // MARK: - Sorting & Reconciliation

    func testTableRowComparatorSortsParsedSortKeysTextNumberAndDateForwardAndReverse() {
        let parsed = TableSpec.parse(node(
            "table",
            children: [
                node("table-column", text: "Name", props: ["key": "name", "sortable": "true"]),
                node("table-column", text: "Amount", props: ["key": "amount", "sort_type": "number"]),
                node("table-column", text: "Created", props: ["key": "created", "sort_type": "date"]),
                node("line", id: "r1", children: [node("text", text: "Item 10"), node("text", text: "100"), node("date", text: "2026-11-20T12:00:00Z")]),
                node("line", id: "r2", children: [node("text", text: "Item 2"), node("text", text: "20.5"), node("date", text: "2026-11-18")]),
                node("line", id: "r3", children: [node("text", text: "item 1"), node("text", text: "z-bad"), node("date", text: "z-invalid")]),
                node("line", id: "r4", children: [node("text", text: "Item 3"), node("text", text: "-5"), node("date", text: "2026-11-19T06:00:00Z")]),
                node("line", id: "r5", children: [node("text", text: "Item 4"), node("text", text: "a-bad"), node("date", text: "a-invalid")]),
            ]
        ))
        let rows = parsed.rows

        let textAsc = TableRowComparator(columnIndex: 0, key: "name", kind: .text, order: .forward)
        XCTAssertEqual(rows.sorted(using: [textAsc]).map(\.id), ["r3", "r2", "r4", "r5", "r1"])

        let numAsc = TableRowComparator(columnIndex: 1, key: "amount", kind: .number, order: .forward)
        XCTAssertEqual(rows.sorted(using: [numAsc]).map(\.id), ["r4", "r2", "r1", "r5", "r3"])

        let numDesc = TableRowComparator(columnIndex: 1, key: "amount", kind: .number, order: .reverse)
        XCTAssertEqual(rows.sorted(using: [numDesc]).map(\.id), ["r3", "r5", "r1", "r2", "r4"])

        let dateAsc = TableRowComparator(columnIndex: 2, key: "created", kind: .date, order: .forward)
        XCTAssertEqual(rows.sorted(using: [dateAsc]).map(\.id), ["r2", "r4", "r1", "r5", "r3"])

        let dateDesc = TableRowComparator(columnIndex: 2, key: "created", kind: .date, order: .reverse)
        XCTAssertEqual(rows.sorted(using: [dateDesc]).map(\.id), ["r3", "r5", "r1", "r4", "r2"])

        let disabled = TableRowComparator(columnIndex: 0, key: "name", kind: .text, enabled: false, order: .reverse)
        XCTAssertEqual(disabled.compare(rows[0], rows[1]), .orderedSame)
    }

    func testTableSortKeyMismatchedKindsReParseFromRawValues() {
        // Negative numbers distinguish numeric ordering (-10 < -5) from localizedStandardCompare ("-10" > "-5").
        XCTAssertEqual(TableSortKey.compare(.text("-10"), .text("-5"), kind: .number), .orderedAscending)
        XCTAssertEqual(TableSortKey.compare(.text("-10"), .number(-5, raw: "-5"), kind: .number), .orderedAscending)
        XCTAssertEqual(TableSortKey.compare(.number(-5, raw: "-5"), .text("-10"), kind: .number), .orderedDescending)
        XCTAssertEqual(TableSortKey.compare(.number(-10, raw: "-10"), .number(-5, raw: "-5"), kind: .text), .orderedDescending)
        XCTAssertEqual(TableSortKey.compare(.date(nil, raw: "-10"), .number(-5, raw: "-5"), kind: .number), .orderedAscending)

        // Different timezone offsets distinguish instant comparison (08:00+03:00 == 05:00Z < 06:00Z) from text ordering.
        let earlier = "2026-11-19T08:00:00+03:00"
        let later = "2026-11-19T06:00:00Z"
        let parsedLater = TableSortKey.parseDate(later)
        XCTAssertEqual(TableSortKey.compare(.text(earlier), .text(later), kind: .date), .orderedAscending)
        XCTAssertEqual(TableSortKey.compare(.text(earlier), .date(parsedLater, raw: later), kind: .date), .orderedAscending)
        XCTAssertEqual(TableSortKey.compare(.number(nil, raw: earlier), .date(parsedLater, raw: later), kind: .date), .orderedAscending)
        XCTAssertEqual(TableSortKey.compare(.date(TableSortKey.parseDate(earlier), raw: earlier), .date(parsedLater, raw: later), kind: .text), .orderedDescending)

        // A TableRowComparator whose kind differs from how rows were originally parsed still compares by the comparator's kind.
        let textParsedRows = TableSpec.parse(node(
            "table",
            children: [
                node("table-column", text: "Delta", props: ["key": "delta", "sortable": "true"]),
                node("line", id: "neg5", children: [node("text", text: "-5")]),
                node("line", id: "neg10", children: [node("text", text: "-10")]),
            ]
        )).rows
        let numericComparator = TableRowComparator(columnIndex: 0, key: "delta", kind: .number, order: .forward)
        XCTAssertEqual(textParsedRows.sorted(using: [numericComparator]).map(\.id), ["neg10", "neg5"])
    }

    func testParseDateExactTimestampsAndRejections() {
        XCTAssertEqual(TableSortKey.parseDate("1970-01-01"), Date(timeIntervalSince1970: 0))
        XCTAssertEqual(TableSortKey.parseDate("1969-12-31"), Date(timeIntervalSince1970: -86_400))
        XCTAssertEqual(TableSortKey.parseDate("2000-02-29"), Date(timeIntervalSince1970: 951_782_400))
        XCTAssertEqual(TableSortKey.parseDate("2024-02-29"), Date(timeIntervalSince1970: 1_709_164_800))
        XCTAssertEqual(TableSortKey.parseDate("2026-11-28"), Date(timeIntervalSince1970: 1_795_824_000))
        XCTAssertEqual(TableSortKey.parseDate("  2026-11-28 \n"), Date(timeIntervalSince1970: 1_795_824_000))

        XCTAssertEqual(TableSortKey.parseDate("2026-11-28T12:34:56Z"), Date(timeIntervalSince1970: 1_795_869_296))
        XCTAssertEqual(TableSortKey.parseDate("2026-11-28T14:34:56+02:00"), Date(timeIntervalSince1970: 1_795_869_296))
        XCTAssertEqual(TableSortKey.parseDate("2026-11-28T07:34:56-05:00"), Date(timeIntervalSince1970: 1_795_869_296))
        XCTAssertEqual(TableSortKey.parseDate("2026-11-28T12:34:56.250Z"), Date(timeIntervalSince1970: 1_795_869_296.25))

        // Invalid calendar dates (including non-leap Feb 29 and century non-leap 1900-02-29) and non-ISO inputs return nil.
        let rejected = [
            "-",
            "Pending",
            "Nov 19",
            "1234-56-7890",
            "2026/11/28",
            "2026-11-2x",
            "2026-00-10",
            "2026-13-01",
            "2026-11-00",
            "2026-04-31",
            "2026-13-40",
            "0000-01-01",
            "2026-02-29",
            "1900-02-29",
            "2026-11-28 12:34:56Z",
            "2026-11-28T12:34:56",
            "Not a valid timestamp T",
            "2026-13-40T99:99:99Z",
        ]
        for input in rejected {
            XCTAssertNil(TableSortKey.parseDate(input), "Expected nil for \(input)")
        }
    }

    func testSortOrderEncodeDecodeAndReconcile() {
        let columns = [
            TableColumnSpec(index: 0, title: "Name", key: "name", sortable: true, sortKind: .text, width: nil, minWidth: nil, maxWidth: nil),
            TableColumnSpec(index: 1, title: "Amount", key: "amount", sortable: true, sortKind: .number, width: nil, minWidth: nil, maxWidth: nil),
            TableColumnSpec(index: 2, title: "Notes", key: "notes", sortable: false, sortKind: .text, width: nil, minWidth: nil, maxWidth: nil),
            TableColumnSpec(index: 3, title: "Tag", key: "meta:tag", sortable: true, sortKind: .text, width: nil, minWidth: nil, maxWidth: nil),
        ]

        let decodedDesc = TableSpec.decodeSortOrder("amount:desc", columns: columns)
        XCTAssertEqual(decodedDesc.count, 1)
        XCTAssertEqual(decodedDesc[0].columnIndex, 1)
        XCTAssertEqual(decodedDesc[0].key, "amount")
        XCTAssertEqual(decodedDesc[0].kind, .number)
        XCTAssertEqual(decodedDesc[0].order, .reverse)
        XCTAssertEqual(TableSpec.encodeSortOrder(decodedDesc), "amount:desc")

        let decodedByKeyCaseInsensitive = TableSpec.decodeSortOrder("NAME", columns: columns)
        XCTAssertEqual(TableSpec.encodeSortOrder(decodedByKeyCaseInsensitive), "name:asc")

        // Column 3 has title "Tag" distinct from key "meta:tag", exercising the title fallback directly.
        let decodedByTitle = TableSpec.decodeSortOrder("TAG", columns: columns)
        XCTAssertEqual(TableSpec.encodeSortOrder(decodedByTitle), "meta:tag:asc")

        let decodedByIndex = TableSpec.decodeSortOrder("1:ascending", columns: columns)
        XCTAssertEqual(TableSpec.encodeSortOrder(decodedByIndex), "amount:asc")

        let decodedColonKey = TableSpec.decodeSortOrder("meta:tag", columns: columns)
        XCTAssertEqual(TableSpec.encodeSortOrder(decodedColonKey), "meta:tag:asc")

        XCTAssertTrue(TableSpec.decodeSortOrder("notes:asc", columns: columns).isEmpty, "non-sortable column must not decode")
        XCTAssertTrue(TableSpec.decodeSortOrder(":asc", columns: columns).isEmpty)
        XCTAssertTrue(TableSpec.decodeSortOrder("", columns: columns).isEmpty)
        XCTAssertTrue(TableSpec.decodeSortOrder("unknown:desc", columns: columns).isEmpty)
        XCTAssertEqual(TableSpec.encodeSortOrder([]), "")
        XCTAssertEqual(
            TableSpec.encodeSortOrder([TableRowComparator(columnIndex: 2, key: "notes", kind: .text, enabled: false)]),
            ""
        )

        let reordered = [
            TableColumnSpec(index: 0, title: "Amount", key: "amount", sortable: true, sortKind: .date, width: nil, minWidth: nil, maxWidth: nil),
            TableColumnSpec(index: 1, title: "Name", key: "name", sortable: false, sortKind: .text, width: nil, minWidth: nil, maxWidth: nil),
        ]
        let reconciled = TableSpec.reconcileSortOrder(decodedDesc + decodedByKeyCaseInsensitive, columns: reordered)
        XCTAssertEqual(reconciled.count, 1)
        XCTAssertEqual(reconciled[0].columnIndex, 0)
        XCTAssertEqual(reconciled[0].key, "amount")
        XCTAssertEqual(reconciled[0].kind, .date)
        XCTAssertEqual(reconciled[0].order, .reverse)
    }

    @MainActor
    func testDuplicateColumnKeysDisambiguateAndReconcileWithoutCollapsing() {
        // 1. Declared duplicate column keys/titles are disambiguated in TableSpec.parse so sort local and sorting target each column cleanly.
        let parsedDeclared = TableSpec.parse(node(
            "table",
            props: ["sort": "dup_sort", "sortable": "true"],
            children: [
                node("table-column", text: "Total", props: ["key": "total", "sort_type": "number"]),
                node("table-column", text: "Total", props: ["key": "total", "sort_type": "number"]),
                node("line", id: "r1", args: ["total": "100"], children: [node("text", text: "$100"), node("text", text: "5")]),
                node("line", id: "r2", args: ["total": "20"], children: [node("text", text: "$20"), node("text", text: "50")]),
            ]
        ))
        XCTAssertEqual(parsedDeclared.columns.map(\.key), ["total", "total#1"])
        XCTAssertEqual(parsedDeclared.rows[0].sortValues, ["100", "5"])
        XCTAssertEqual(parsedDeclared.rows[1].sortValues, ["20", "50"])

        let host = makeHost()
        let route = host.root
        let secondColAsc = [TableRowComparator(columnIndex: 1, key: "total#1", kind: .number, order: .forward)]
        let applied = TableSpec.applySortOrder(secondColAsc, spec: parsedDeclared, current: [], route: route, host: host)
        XCTAssertEqual(applied, secondColAsc)
        XCTAssertEqual(host.local("dup_sort", on: route), "total#1:asc")
        let resolved = TableSpec.resolveSortOrder(spec: parsedDeclared, fallback: [], route: route, host: host)
        XCTAssertEqual(resolved, secondColAsc)
        XCTAssertEqual(parsedDeclared.rows.sorted(using: resolved).map(\.id), ["r1", "r2"])

        // 2. Inferred duplicate header titles also disambiguate cleanly.
        let parsedInferred = TableSpec.parse(node(
            "table",
            props: ["head": "true", "sortable": "true"],
            children: [
                node("line", children: [node("text", text: "Score"), node("text", text: "Score")]),
                node("line", id: "a", children: [node("text", text: "1"), node("text", text: "9")]),
            ]
        ))
        XCTAssertEqual(parsedInferred.columns.map(\.key), ["Score", "Score#1"])

        // 3. Direct reconcileSortOrder with manually constructed duplicate keys matches by (columnIndex, key) instead of collapsing onto column 0.
        let duplicateColumns = [
            TableColumnSpec(index: 0, title: "Total", key: "total", sortable: true, sortKind: .number, width: nil, minWidth: nil, maxWidth: nil),
            TableColumnSpec(index: 1, title: "Total", key: "total", sortable: true, sortKind: .date, width: nil, minWidth: nil, maxWidth: nil),
        ]
        let secondDup = [TableRowComparator(columnIndex: 1, key: "total", kind: .text, order: .reverse)]
        let reconciledSecond = TableSpec.reconcileSortOrder(secondDup, columns: duplicateColumns)
        XCTAssertEqual(reconciledSecond.count, 1)
        XCTAssertEqual(reconciledSecond[0].columnIndex, 1)
        XCTAssertEqual(reconciledSecond[0].key, "total")
        XCTAssertEqual(reconciledSecond[0].kind, .date)
        XCTAssertEqual(reconciledSecond[0].order, .reverse)

        // When the same-slot column becomes non-sortable, reconcileSortOrder drops it rather than jumping to another duplicate key.
        let disabledFirstColumns = [
            TableColumnSpec(index: 0, title: "Total", key: "total", sortable: false, sortKind: .number, width: nil, minWidth: nil, maxWidth: nil),
            TableColumnSpec(index: 1, title: "Total", key: "total", sortable: true, sortKind: .date, width: nil, minWidth: nil, maxWidth: nil),
        ]
        let firstDup = [TableRowComparator(columnIndex: 0, key: "total", kind: .number, order: .forward)]
        XCTAssertTrue(TableSpec.reconcileSortOrder(firstDup, columns: disabledFirstColumns).isEmpty)
    }

    // MARK: - Selection Encoding

    func testSelectionEncodeAndDecodeSingleAndMultiple() {
        let valid: Set<String> = ["a", "b", "c"]
        let rowOrder = ["c", "a", "b"]

        XCTAssertEqual(TableSpec.decodeSelectionSingle(" a ", validIDs: valid), "a")
        XCTAssertNil(TableSpec.decodeSelectionSingle("stale", validIDs: valid))
        XCTAssertNil(TableSpec.decodeSelectionSingle("", validIDs: valid))
        XCTAssertEqual(TableSpec.encodeSelection(single: "a"), "a")
        XCTAssertEqual(TableSpec.encodeSelection(single: nil), "")

        XCTAssertEqual(TableSpec.decodeSelectionMultiple("b, stale, a, , b", validIDs: valid), ["a", "b"])
        XCTAssertEqual(TableSpec.encodeSelection(multiple: ["b", "c"], rowOrder: rowOrder), "c,b")
        XCTAssertEqual(TableSpec.encodeSelection(multiple: ["z", "b", "x"], rowOrder: rowOrder), "b,x,z")
        XCTAssertEqual(TableSpec.encodeSelection(multiple: [], rowOrder: rowOrder), "")
    }

    @MainActor
    func testUntrimmedRowIDsNormalizeConsistentlyWithSelectionLocals() {
        let tableNode = node(
            "table",
            props: ["selection": "chosen", "multiple": "true"],
            children: [
                node("table-column", text: "Name"),
                node("line", id: "  r1 \n", children: [node("text", text: "First")]),
                node("line", id: "r1", children: [node("text", text: "Duplicate after trim")]),
                node("line", id: "   ", children: [node("text", text: "Whitespace only")]),
            ]
        )

        let spec = TableSpec.parse(tableNode)
        XCTAssertEqual(spec.rowOrder, ["r1", "r1#1", "#2"])
        XCTAssertEqual(spec.validRowIDs, ["r1", "r1#1", "#2"])

        let host = makeHost()
        let route = host.root
        XCTAssertTrue(TableSpec.applySingleSelection(spec.rows[0].id, spec: spec, current: nil, route: route, host: host))
        XCTAssertEqual(host.local("chosen", on: route), "r1")
        XCTAssertEqual(TableSpec.decodeSelectionSingle(host.local("chosen", on: route), validIDs: spec.validRowIDs), "r1")

        XCTAssertTrue(TableSpec.applyMultiSelection([spec.rows[2].id, spec.rows[0].id], spec: spec, current: [], route: route, host: host))
        XCTAssertEqual(host.local("chosen", on: route), "r1,#2")
        XCTAssertEqual(TableSpec.decodeSelectionMultiple(host.local("chosen", on: route), validIDs: spec.validRowIDs), ["r1", "#2"])
    }

    // MARK: - Interactive Sort & Selection Bindings

    @MainActor
    func testTableBindingsWriteLocalsDispatchActionsDeduplicateAndClearUndeclaredSortLocal() {
        let engine = FakeEngine()
        let host = makeHost(engine: engine)
        host.start()
        host.settle()

        let route = Route("tables")
        let tableNode = node(
            "table",
            action: "row_picked",
            args: ["scope": "orders"],
            props: [
                "selection": "chosen",
                "sort": "table_sort",
                "sort_order": "name:asc",
                "sort_action": "table_sorted",
            ],
            children: [
                node("table-column", text: "Name", props: ["key": "name", "sortable": "true"]),
                node("table-column", text: "Amount", props: ["key": "amount", "sort_type": "number"]),
                node("table-column", text: "Notes", props: ["key": "notes"]),
                node("line", id: "r1", args: ["amount": "12"], children: [node("text", text: "Tea"), node("text", text: "$12"), node("text", text: "Hot")]),
                node("line", id: "r2", args: ["amount": "5"], children: [node("text", text: "Bun"), node("text", text: "$5"), node("text", text: "Fresh")]),
            ]
        )
        let spec = TableSpec.parse(tableNode)
        let initialFallback = TableSpec.decodeSortOrder(spec.initialSortRaw, columns: spec.columns)

        // Before sort local is declared or written, resolveSortOrder uses initialSortRaw fallback.
        let initialResolved = TableSpec.resolveSortOrder(spec: spec, fallback: initialFallback, route: route, host: host)
        XCTAssertEqual(TableSpec.encodeSortOrder(initialResolved), "name:asc")

        // Tapping a non-sortable column header (enabled: false on iOS 17.0-17.3) is a no-op and preserves active sort.
        engine.calls = []
        let disabledClick = TableSpec.applySortOrder(
            [TableRowComparator(columnIndex: 2, key: "notes", kind: .text, enabled: false)],
            spec: spec,
            current: initialResolved,
            route: route,
            host: host
        )
        XCTAssertNil(disabledClick)
        XCTAssertEqual(host.local("table_sort", on: route), "")
        XCTAssertFalse(host.locals.hasValue("table_sort", on: route))
        XCTAssertTrue(engine.calls.isEmpty)

        // Applying a valid sort writes the local and performs sort_action with sort/column/order + local key + args.
        let amountDesc = [TableRowComparator(columnIndex: 1, key: "amount", kind: .number, order: .reverse)]
        let appliedSort = TableSpec.applySortOrder(amountDesc, spec: spec, current: initialResolved, route: route, host: host)
        host.settle()
        XCTAssertEqual(appliedSort, amountDesc)
        XCTAssertEqual(host.local("table_sort", on: route), "amount:desc")
        XCTAssertTrue(host.locals.hasValue("table_sort", on: route))
        XCTAssertEqual(
            engine.calls.filter { $0.contains("table_sorted") },
            ["action tables  table_sorted scope=orders values column=amount,order=desc,sort=amount:desc,table_sort=amount:desc"]
        )

        // Repeating the same sort (including with a secondary tie-breaker when sortLocal persists only the primary) is deduplicated.
        engine.calls = []
        XCTAssertNil(TableSpec.applySortOrder(amountDesc, spec: spec, current: amountDesc, route: route, host: host))
        let amountDescWithTieBreaker = [
            TableRowComparator(columnIndex: 1, key: "amount", kind: .number, order: .reverse),
            TableRowComparator(columnIndex: 0, key: "name", kind: .text, order: .forward),
        ]
        XCTAssertNil(TableSpec.applySortOrder(amountDescWithTieBreaker, spec: spec, current: amountDesc, route: route, host: host))
        host.settle()
        XCTAssertTrue(engine.calls.isEmpty)

        // Clearing an undeclared sort local to "" resets resolveSortOrder to [] instead of stale fallback.
        host.write("", to: "table_sort", on: route, moving: false)
        XCTAssertTrue(host.locals.hasValue("table_sort", on: route))
        XCTAssertEqual(TableSpec.resolveSortOrder(spec: spec, fallback: initialFallback, route: route, host: host), [])

        // Single selection writes local, dispatches action with selection/count/local, and deduplicates repeats.
        engine.calls = []
        XCTAssertTrue(TableSpec.applySingleSelection("r2", spec: spec, current: nil, route: route, host: host))
        host.settle()
        XCTAssertEqual(host.local("chosen", on: route), "r2")
        XCTAssertEqual(
            engine.calls.filter { $0.contains("row_picked") },
            ["action tables  row_picked scope=orders values chosen=r2,count=1,selection=r2,table_sort="]
        )
        engine.calls = []
        XCTAssertFalse(TableSpec.applySingleSelection("r2", spec: spec, current: "r2", route: route, host: host))
        host.settle()
        XCTAssertTrue(engine.calls.isEmpty)

        // Multi selection preserves rowOrder and dispatches count.
        engine.calls = []
        XCTAssertTrue(TableSpec.applyMultiSelection(["r2", "r1"], spec: spec, current: [], route: route, host: host))
        host.settle()
        XCTAssertEqual(host.local("chosen", on: route), "r1,r2")
        XCTAssertEqual(
            engine.calls.filter { $0.contains("row_picked") },
            ["action tables  row_picked scope=orders values chosen=r1,r2,count=2,selection=r1,r2,table_sort="]
        )

        // TableSortCache caches repeated queries and invalidates on order or row changes.
        let cache = TableSortCache()
        let byAmountAsc = [TableRowComparator(columnIndex: 1, key: "amount", kind: .number, order: .forward)]
        XCTAssertEqual(cache.rows(from: spec.rows, order: byAmountAsc).map(\.id), ["r2", "r1"])
        XCTAssertEqual(cache.rows(from: spec.rows, order: byAmountAsc).map(\.id), ["r2", "r1"])
        XCTAssertEqual(cache.rows(from: spec.rows, order: amountDesc).map(\.id), ["r1", "r2"])
        XCTAssertEqual(cache.rows(from: Array(spec.rows.prefix(1)), order: byAmountAsc).map(\.id), ["r1"])
        XCTAssertEqual(cache.rows(from: spec.rows, order: []).map(\.id), ["r1", "r2"])
    }

    @MainActor
    func testUndeclaredSortLocalTracksObservationAndClearsToEmptyBeforeFirstWrite() async {
        final class ObservedFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func mark() { lock.withLock { value = true } }
            var isMarked: Bool { lock.withLock { value } }
        }

        let engine = FakeEngine()
        let host = makeHost(engine: engine)
        let route = host.root
        let tableNode = node(
            "table",
            props: ["sort": "letter_sort", "sort_order": "name:asc", "sort_action": "sorted"],
            children: [
                node("table-column", text: "Name", props: ["key": "name", "sortable": "true"]),
                node("table-column", text: "Amount", props: ["key": "amount", "sortable": "true", "sort_type": "number"]),
                node("line", id: "r1", children: [node("text", text: "Beta"), node("text", text: "20")]),
                node("line", id: "r2", children: [node("text", text: "Alpha"), node("text", text: "5")]),
            ]
        )
        let spec = TableSpec.parse(tableNode)
        let fallback = TableSpec.decodeSortOrder(spec.initialSortRaw, columns: spec.columns)

        // Initial read of an undeclared sort local must still subscribe to @Observable tracking.
        let mainObserved = ObservedFlag()
        let initial = withObservationTracking {
            TableSpec.resolveSortOrder(spec: spec, fallback: fallback, route: route, host: host)
        } onChange: {
            mainObserved.mark()
        }
        XCTAssertEqual(TableSpec.encodeSortOrder(initial), "name:asc")
        XCTAssertFalse(host.locals.hasValue("letter_sort", on: route))

        // Clearing an undeclared sort local to "" BEFORE any prior non-empty write must be recorded and notify observers.
        host.write("", to: "letter_sort", on: route, moving: false)
        XCTAssertTrue(mainObserved.isMarked)
        XCTAssertTrue(host.locals.hasValue("letter_sort", on: route))
        XCTAssertEqual(TableSpec.resolveSortOrder(spec: spec, fallback: fallback, route: route, host: host), [])

        // Subsequent non-empty write also triggers @Observable tracking when starting from an undeclared local.
        let nonEmptyHost = makeHost(engine: FakeEngine())
        let nonEmptyRoute = nonEmptyHost.root
        let nonEmptyObserved = ObservedFlag()
        _ = withObservationTracking {
            TableSpec.resolveSortOrder(spec: spec, fallback: fallback, route: nonEmptyRoute, host: nonEmptyHost)
        } onChange: {
            nonEmptyObserved.mark()
        }
        nonEmptyHost.write("amount:desc", to: "letter_sort", on: nonEmptyRoute, moving: false)
        XCTAssertTrue(nonEmptyObserved.isMarked)
        XCTAssertEqual(
            TableSpec.encodeSortOrder(TableSpec.resolveSortOrder(spec: spec, fallback: fallback, route: nonEmptyRoute, host: nonEmptyHost)),
            "amount:desc"
        )

        // Off-main clear to "" before any prior write on a fresh undeclared local records presence and notifies on main.
        let offMainHost = makeHost(engine: FakeEngine())
        let offMainRoute = offMainHost.root
        let offMainNotified = expectation(description: "off-main empty clear notifies observation on main")
        let notifiedOnMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let offMainInitial = withObservationTracking {
            TableSpec.resolveSortOrder(spec: spec, fallback: fallback, route: offMainRoute, host: offMainHost)
        } onChange: {
            notifiedOnMain.withLock { $0 = Thread.isMainThread }
            offMainNotified.fulfill()
        }
        XCTAssertEqual(TableSpec.encodeSortOrder(offMainInitial), "name:asc")
        Task.detached {
            offMainHost.write("", to: "letter_sort", on: offMainRoute, moving: false)
        }
        await fulfillment(of: [offMainNotified], timeout: 2)
        XCTAssertEqual(notifiedOnMain.withLock { $0 }, true)
        XCTAssertTrue(offMainHost.locals.hasValue("letter_sort", on: offMainRoute))
        XCTAssertEqual(TableSpec.resolveSortOrder(spec: spec, fallback: fallback, route: offMainRoute, host: offMainHost), [])

        // Declared empty local (`local_value "letter_sort", ""`) counts as present: resolveSortOrder returns []
        // instead of the sort_order fallback, and writing "" again is an observation no-op on both main and off-main.
        let declaredHost = makeHost(engine: FakeEngine())
        let declaredRoute = declaredHost.root
        declaredHost.locals.of(declaredRoute).declare("letter_sort ")
        XCTAssertTrue(declaredHost.locals.hasValue("letter_sort", on: declaredRoute))
        let redundantObserved = ObservedFlag()
        let declaredResolved = withObservationTracking {
            TableSpec.resolveSortOrder(spec: spec, fallback: fallback, route: declaredRoute, host: declaredHost)
        } onChange: {
            redundantObserved.mark()
        }
        XCTAssertEqual(declaredResolved, [])
        declaredHost.write("", to: "letter_sort", on: declaredRoute, moving: false)
        XCTAssertFalse(redundantObserved.isMarked, "redundant empty write to already-declared empty local must not fire onChange")
        await Task.detached {
            declaredHost.write("", to: "letter_sort", on: declaredRoute, moving: false)
        }.value
        await Task.yield()
        XCTAssertFalse(redundantObserved.isMarked, "redundant off-main empty write to already-declared empty local must not fire onChange")
    }

    @MainActor
    func testTableBindingsCoverClearDeselectAndNoLocalPaths() {
        let engine = FakeEngine()
        let host = makeHost(engine: engine)
        let route = host.root

        // 1. No-local table preserves multi-comparator sort order and omits local keys from sort_action/selection action values.
        let noLocalNode = node(
            "table",
            action: "row_picked",
            args: ["scope": "orders"],
            props: ["sortable": "true", "sort_action": "table_sorted"],
            children: [
                node("table-column", text: "Name", props: ["key": "name", "sortable": "true"]),
                node("table-column", text: "Amount", props: ["key": "amount", "sortable": "true", "sort_type": "number"]),
                node("line", id: "r1", children: [node("text", text: "Beta"), node("text", text: "20")]),
                node("line", id: "r2", children: [node("text", text: "Alpha"), node("text", text: "5")]),
            ]
        )
        let noLocalSpec = TableSpec.parse(noLocalNode)
        XCTAssertNil(noLocalSpec.sortLocal)
        XCTAssertNil(noLocalSpec.selectionLocal)

        let multiOrder = [
            TableRowComparator(columnIndex: 1, key: "amount", kind: .number, order: .reverse),
            TableRowComparator(columnIndex: 0, key: "name", kind: .text, order: .forward),
        ]
        engine.calls = []
        let appliedMulti = TableSpec.applySortOrder(multiOrder, spec: noLocalSpec, current: [], route: route, host: host)
        host.settle()
        XCTAssertEqual(appliedMulti, multiOrder, "sortLocal == nil must preserve multi-comparator tie-breakers")
        XCTAssertEqual(
            engine.calls.filter { $0.contains("table_sorted") },
            ["action tables  table_sorted scope=orders values column=amount,order=desc,sort=amount:desc"]
        )

        // Clearing active sort dispatches empty column/order/sort values.
        engine.calls = []
        let clearedNoLocal = TableSpec.applySortOrder([], spec: noLocalSpec, current: multiOrder, route: route, host: host)
        host.settle()
        XCTAssertEqual(clearedNoLocal, [])
        XCTAssertEqual(
            engine.calls.filter { $0.contains("table_sorted") },
            ["action tables  table_sorted scope=orders values column=,order=,sort="]
        )

        // Single and multi selection without selectionLocal, plus deselect and duplicate multi-selection deduplication.
        engine.calls = []
        XCTAssertTrue(TableSpec.applySingleSelection("r1", spec: noLocalSpec, current: nil, route: route, host: host))
        XCTAssertTrue(TableSpec.applySingleSelection(nil, spec: noLocalSpec, current: "r1", route: route, host: host))
        XCTAssertTrue(TableSpec.applyMultiSelection(["r2", "r1"], spec: noLocalSpec, current: [], route: route, host: host))
        XCTAssertFalse(TableSpec.applyMultiSelection(["r1", "r2"], spec: noLocalSpec, current: ["r1", "r2"], route: route, host: host))
        XCTAssertTrue(TableSpec.applyMultiSelection([], spec: noLocalSpec, current: ["r1", "r2"], route: route, host: host))
        host.settle()
        XCTAssertEqual(
            engine.calls.filter { $0.contains("row_picked") },
            [
                "action tables  row_picked scope=orders values count=1,selection=r1",
                "action tables  row_picked scope=orders values count=0,selection=",
                "action tables  row_picked scope=orders values count=2,selection=r1,r2",
                "action tables  row_picked scope=orders values count=0,selection=",
            ]
        )

        // 2. With sortLocal set, applySortOrder([], ...) writes "" to sortLocal and dispatches empty sort action values.
        let withLocalNode = node(
            "table",
            props: ["sort": "local_sort", "sort_action": "table_sorted"],
            children: [
                node("table-column", text: "Name", props: ["key": "name", "sortable": "true"]),
                node("line", id: "r1", children: [node("text", text: "Alpha")]),
            ]
        )
        let withLocalSpec = TableSpec.parse(withLocalNode)
        let asc = [TableRowComparator(columnIndex: 0, key: "name", kind: .text, order: .forward)]
        _ = TableSpec.applySortOrder(asc, spec: withLocalSpec, current: [], route: route, host: host)
        host.settle()
        engine.calls = []
        let clearedLocal = TableSpec.applySortOrder([], spec: withLocalSpec, current: asc, route: route, host: host)
        host.settle()
        XCTAssertEqual(clearedLocal, [])
        XCTAssertEqual(host.local("local_sort", on: route), "")
        XCTAssertEqual(
            engine.calls.filter { $0.contains("table_sorted") },
            ["action tables  table_sorted  values column=,local_sort=,order=,sort="]
        )

        // 3. WidgetNodeView.table renders declared table-column headers and suppresses duplicate head divider.
        func widgetPixels(_ tableNode: Node) -> Data? {
            ImageRenderer(
                content: WidgetNodeView(node: tableNode, size: .medium, scheme: "widget")
                    .frame(width: 220, height: 100)
                    .background(Color.white)
            ).cgImage?.dataProvider?.data as Data?
        }
        let widgetDataLine = node("line", id: "w1", children: [node("text", text: "Apples"), node("text", text: "4")])
        let widgetWithColsHeadTrue = node("table", props: ["head": "true"], children: [
            node("table-column", text: "Item"),
            node("table-column", text: "Qty"),
            widgetDataLine,
        ])
        let widgetWithColsHeadFalse = node("table", props: ["head": "false"], children: [
            node("table-column", text: "Item"),
            node("table-column", text: "Qty"),
            widgetDataLine,
        ])
        let widgetWithoutCols = node("table", props: ["head": "false"], children: [widgetDataLine])
        let widgetHeadersOnly = node("table", props: ["head": "true"], children: [
            node("table-column", text: "Item"),
            node("table-column", text: "Qty"),
        ])
        let widgetEmpty = node("table", props: ["head": "false"])

        let colsTruePixels = widgetPixels(widgetWithColsHeadTrue)
        let colsFalsePixels = widgetPixels(widgetWithColsHeadFalse)
        let noColsPixels = widgetPixels(widgetWithoutCols)
        let headersOnlyPixels = widgetPixels(widgetHeadersOnly)
        let emptyPixels = widgetPixels(widgetEmpty)

        XCTAssertNotNil(colsTruePixels)
        XCTAssertEqual(colsTruePixels, colsFalsePixels, "head: true must not render a duplicate divider when table-column headers are declared")
        XCTAssertNotEqual(colsTruePixels, noColsPixels, "declared table-column headers must be rendered visibly in WidgetNodeView.table")
        XCTAssertNotNil(headersOnlyPixels)
        XCTAssertNotEqual(headersOnlyPixels, emptyPixels, "headers-only widget table must render column headers visibly")
    }

    // MARK: - Rendering

    @MainActor
    func testTableNodeViewRendersStaticAndNativeConfigurationsSafely() {
        let host = makeHost()
        let route = Route("tables")
        host.locals.of(route).declare("sel r1\nmulti r1,r2\nsort_key amount:desc")

        let tables: [Node] = [
            // Legacy static Grid (with optional height)
            node("table", props: ["head": "true", "height": "140"], children: [
                node("line", children: [node("text", text: "A"), node("text", text: "B")]),
                node("line", children: [node("text", text: "1"), node("text", text: "2")]),
            ]),
            // Native sortable + single selection
            node("table", props: ["selection": "sel", "sort": "sort_key", "height": "180"], children: [
                node("table-column", text: "Name", props: ["key": "name", "sortable": "true"]),
                node("table-column", text: "Amount", props: ["key": "amount", "sortable": "true", "sort_type": "number", "width": "80"]),
                node("table-column", text: "Note"),
                node("line", id: "r1", args: ["amount": "12"], children: [node("text", text: "Tea"), node("text", text: "$12"), node("text", text: "Hot")]),
                node("line", id: "r2", args: ["amount": "5"], children: [node("text", text: "Bun"), node("text", text: "$5"), node("text", text: "Fresh")]),
            ]),
            // Native sortable + multi selection + sort_order fallback
            node("table", props: ["selection": "multi", "multiple": "true", "sort_order": "name:asc", "height": "160"], children: [
                node("table-column", text: "Name", props: ["key": "name", "sortable": "true", "min_width": "80", "max_width": "180"]),
                node("line", id: "r1", children: [node("text", text: "Beta")]),
                node("line", id: "r2", children: [node("text", text: "Alpha")]),
            ]),
            // Native non-sortable selection only
            node("table", props: ["selection": "sel", "height": "140"], children: [
                node("table-column", text: "Only"),
                node("line", id: "r1", children: [node("text", text: "Row 1")]),
            ]),
            // Native plain table (no sort, no selection, declared columns)
            node("table", props: ["height": "120", "with": "table-style inset\ntable-column-headers visible"], children: [
                node("table-column", text: "Col 1"),
                node("table-column", text: "Col 2"),
                node("line", id: "r1", children: [node("text", text: "X"), node("text", text: "Y")]),
            ]),
            // Native table with empty columns/rows
            node("table", props: ["selection": "sel"]),
        ]

        for table in tables {
            let view = NodeView(node: table, route: route, host: host).frame(width: 320, height: 200)
            let renderer = ImageRenderer(content: view)
            XCTAssertNotNil(renderer.cgImage, "Failed to render table node")
        }

        #if os(macOS)
        let (window, hosting) = hostInWindow(
            NodeView(node: tables[1], route: route, host: host),
            width: 420,
            height: 220,
            fixedHeight: true
        )
        defer { window.orderOut(nil) }
        XCTAssertGreaterThan(hosting.fittingSize.width, 0)
        #endif
    }

    // MARK: - Helpers

    private func makeHost(engine: FakeEngine = FakeEngine()) -> AppHost {
        AppHost(
            engine: engine,
            root: Route("tables"),
            views: Screens(),
            store: { _ in AppHost.Store(database: "/tmp/tables.sqlite3", endpoint: "http://example.test") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
    }

    private func node(
        _ kind: String,
        id: String = "",
        text: String = "",
        action: String = "",
        params: [String: String] = [:],
        args: [String: String] = [:],
        props: [String: String] = [:],
        children: [Node] = []
    ) -> Node {
        Node(kind: kind, id: id, text: text, action: action, params: params, args: args, props: props, children: children)
    }
}
