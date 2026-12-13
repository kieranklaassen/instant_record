import Foundation
import SwiftUI

enum TableSortKind: String, Equatable, Hashable, Sendable {
    case text
    case number
    case date

    nonisolated static func parse(_ raw: String) -> TableSortKind {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "number", "numeric":
            return .number
        case "date":
            return .date
        default:
            return .text
        }
    }
}

enum TableSortKey: Equatable, Hashable, Sendable {
    case text(String)
    case number(Double?, raw: String)
    case date(Date?, raw: String)

    nonisolated var raw: String {
        switch self {
        case let .text(value): return value
        case let .number(_, raw): return raw
        case let .date(_, raw): return raw
        }
    }

    nonisolated static func parse(_ raw: String, kind: TableSortKind) -> TableSortKey {
        switch kind {
        case .text:
            return .text(raw)
        case .number:
            return .number(parseFiniteNumber(raw), raw: raw)
        case .date:
            return .date(parseDate(raw), raw: raw)
        }
    }

    nonisolated static func compare(_ lhs: TableSortKey, _ rhs: TableSortKey, kind: TableSortKind) -> ComparisonResult {
        switch (kind, lhs, rhs) {
        case let (.text, .text(a), .text(b)):
            return a.localizedStandardCompare(b)
        case let (.number, .number(a, rawA), .number(b, rawB)):
            return compareOptional(a, b, fallback: (rawA, rawB))
        case let (.date, .date(a, rawA), .date(b, rawB)):
            return compareOptional(a, b, fallback: (rawA, rawB))
        default:
            return compare(parse(lhs.raw, kind: kind), parse(rhs.raw, kind: kind), kind: kind)
        }
    }

    nonisolated private static func compareOptional<T: Comparable>(
        _ lhs: T?,
        _ rhs: T?,
        fallback: (String, String)
    ) -> ComparisonResult {
        switch (lhs, rhs) {
        case let (a?, b?):
            if a < b { return .orderedAscending }
            if a > b { return .orderedDescending }
            return .orderedSame
        case (.some, .none):
            return .orderedAscending
        case (.none, .some):
            return .orderedDescending
        case (.none, .none):
            return fallback.0.localizedStandardCompare(fallback.1)
        }
    }

    nonisolated static func parseFiniteNumber(_ raw: String) -> Double? {
        Motion.number(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    nonisolated static func parseDate(_ raw: String) -> Date? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let count = trimmed.utf8.count
        guard count == 10 || count >= 20 else { return nil }

        if count == 10 {
            return trimmed.withUTF8 { bytes in
                guard bytes.count == 10,
                      bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-"),
                      let year = Moment.digits4(bytes, at: 0),
                      let month = Moment.digits2(bytes, at: 5),
                      let day = Moment.digits2(bytes, at: 8),
                      let days = Moment.daysSinceUnixEpoch(year: year, month: month, day: day) else {
                    return nil
                }
                return Date(timeIntervalSince1970: Double(days * 86400))
            }
        }

        let hasISOPrefix: Bool = trimmed.withUTF8 { bytes in
            guard bytes.count >= 20,
                  bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-"),
                  bytes[10] == UInt8(ascii: "T") || bytes[10] == UInt8(ascii: "t"),
                  bytes[13] == UInt8(ascii: ":"), bytes[16] == UInt8(ascii: ":"),
                  Moment.digits4(bytes, at: 0) != nil,
                  Moment.digits2(bytes, at: 5) != nil, Moment.digits2(bytes, at: 8) != nil,
                  Moment.digits2(bytes, at: 11) != nil, Moment.digits2(bytes, at: 14) != nil,
                  Moment.digits2(bytes, at: 17) != nil else {
                return false
            }
            return true
        }
        guard hasISOPrefix else { return nil }
        return Moment.date(trimmed)
    }
}

struct TableColumnSpec: Identifiable, Equatable, Hashable, Sendable {
    let index: Int
    let title: String
    let key: String
    let sortable: Bool
    let sortKind: TableSortKind
    let width: CGFloat?
    let minWidth: CGFloat?
    let maxWidth: CGFloat?

    var id: Int { index }

    nonisolated var effectiveMinWidth: CGFloat? {
        if minWidth != nil || maxWidth != nil { return minWidth }
        return width
    }

    nonisolated var effectiveIdealWidth: CGFloat? {
        guard var ideal = width else { return nil }
        if let minWidth { ideal = max(ideal, minWidth) }
        if let maxWidth { ideal = min(ideal, maxWidth) }
        return ideal
    }

    nonisolated var effectiveMaxWidth: CGFloat? {
        if minWidth != nil || maxWidth != nil { return maxWidth }
        return width
    }
}

struct TableRowItem: Identifiable, Equatable, Sendable {
    let id: String
    let cells: [Node]
    let sortKeys: [TableSortKey]

    nonisolated var sortValues: [String] { sortKeys.map(\.raw) }

    nonisolated init(id: String, cells: [Node], sortKeys: [TableSortKey]) {
        self.id = id
        self.cells = cells
        self.sortKeys = sortKeys
    }

    nonisolated func sortKey(at index: Int) -> TableSortKey {
        index >= 0 && index < sortKeys.count ? sortKeys[index] : .text("")
    }
}

struct TableRowComparator: SortComparator, Hashable, Sendable {
    let columnIndex: Int
    let key: String
    let kind: TableSortKind
    let enabled: Bool
    var order: SortOrder = .forward

    nonisolated init(columnIndex: Int, key: String, kind: TableSortKind, enabled: Bool = true, order: SortOrder = .forward) {
        self.columnIndex = columnIndex
        self.key = key
        self.kind = kind
        self.enabled = enabled
        self.order = order
    }

    nonisolated func compare(_ lhs: TableRowItem, _ rhs: TableRowItem) -> ComparisonResult {
        guard enabled else { return .orderedSame }
        let base = TableSortKey.compare(lhs.sortKey(at: columnIndex), rhs.sortKey(at: columnIndex), kind: kind)
        guard order == .reverse else { return base }
        switch base {
        case .orderedAscending: return .orderedDescending
        case .orderedDescending: return .orderedAscending
        case .orderedSame: return .orderedSame
        }
    }
}

struct TableSpec: Equatable, Sendable {
    static let maxColumns = 10

    let columns: [TableColumnSpec]
    let rows: [TableRowItem]
    let rowOrder: [String]
    let validRowIDs: Set<String>
    let args: [String: String]
    let selectionLocal: String?
    let multipleSelection: Bool
    let selectionAction: String
    let sortLocal: String?
    let initialSortRaw: String
    let sortAction: String
    let height: CGFloat?

    var hasSortableColumns: Bool { columns.contains(where: \.sortable) }
    var selectionEnabled: Bool { selectionLocal != nil || !selectionAction.isEmpty || multipleSelection }

    nonisolated static func usesNativeTable(_ node: Node) -> Bool {
        node.children.contains { $0.kind == "table-column" }
            || !trimmed(node.prop("selection")).isEmpty
            || !trimmed(node.prop("sort")).isEmpty
            || !trimmed(node.prop("sort_order")).isEmpty
            || !trimmed(node.prop("sort_action")).isEmpty
            || !trimmed(node.action).isEmpty
            || node.prop("multiple") == "true"
            || node.prop("sortable") == "true"
    }

    nonisolated static func parse(_ node: Node) -> TableSpec {
        let selectionLocal = nonEmpty(node.prop("selection"))
        let multipleSelection = node.prop("multiple") == "true"
        let selectionAction = trimmed(node.action)
        let sortLocal = nonEmpty(node.prop("sort"))
        let initialSortRaw = trimmed(node.prop("sort_order"))
        let sortAction = trimmed(node.prop("sort_action"))
        let height = positiveDimension(node.prop("height"))
        let tableSortable = node.prop("sortable") == "true"

        let declaredColumns = node.children(of: "table-column")
        let allLines = node.children(of: "line")
        let columns: [TableColumnSpec]
        let dataLines: [Node]

        var usedColumnKeys: Set<String> = []
        if !declaredColumns.isEmpty {
            usedColumnKeys.reserveCapacity(min(declaredColumns.count, maxColumns))
            columns = declaredColumns.prefix(maxColumns).enumerated().map { index, columnNode in
                let title = columnNode.text
                let explicitKey = trimmed(columnNode.prop("key"))
                let baseKey = !explicitKey.isEmpty ? explicitKey : (!trimmed(title).isEmpty ? trimmed(title) : String(index))
                let key = uniqueIdentifier(baseKey, used: &usedColumnKeys)
                let sortTypeRaw = trimmed(columnNode.prop("sort_type"))
                let sortable = tableSortable || columnNode.prop("sortable") == "true" || !sortTypeRaw.isEmpty
                let width = positiveDimension(columnNode.prop("width"))
                let minWidth = positiveDimension(columnNode.prop("min_width"))
                let rawMax = positiveDimension(columnNode.prop("max_width"))
                let maxWidth: CGFloat? = if let minWidth, let rawMax { max(minWidth, rawMax) } else { rawMax }
                return TableColumnSpec(
                    index: index,
                    title: title,
                    key: key,
                    sortable: sortable,
                    sortKind: TableSortKind.parse(sortTypeRaw),
                    width: width,
                    minWidth: minWidth,
                    maxWidth: maxWidth
                )
            }
            dataLines = allLines
        } else {
            let hasHeader = node.prop("head") == "true"
            let headerLine = hasHeader ? allLines.first : nil
            dataLines = hasHeader ? Array(allLines.dropFirst()) : allLines
            let headerCount = headerLine?.children.count ?? 0
            let maxRowCount = dataLines.map(\.children.count).max() ?? 0
            let columnCount = min(maxColumns, max(headerCount, maxRowCount))
            let defaultSortable = tableSortable || sortLocal != nil || !initialSortRaw.isEmpty || !sortAction.isEmpty
            usedColumnKeys.reserveCapacity(columnCount)
            columns = (0..<columnCount).map { index in
                let title = headerLine.flatMap { index < $0.children.count ? plainText(of: $0.children[index]) : nil } ?? ""
                let baseKey = !trimmed(title).isEmpty ? trimmed(title) : String(index)
                let key = uniqueIdentifier(baseKey, used: &usedColumnKeys)
                return TableColumnSpec(
                    index: index,
                    title: title,
                    key: key,
                    sortable: defaultSortable,
                    sortKind: .text,
                    width: nil,
                    minWidth: nil,
                    maxWidth: nil
                )
            }
        }

        var usedIDs: Set<String> = []
        usedIDs.reserveCapacity(dataLines.count)
        var rowOrder: [String] = []
        rowOrder.reserveCapacity(dataLines.count)

        let rows: [TableRowItem] = dataLines.enumerated().map { index, line in
            let cleanID = trimmed(line.id)
            let baseID = cleanID.isEmpty ? Node.positionalID(index) : cleanID
            let resolvedID = uniqueIdentifier(baseID, used: &usedIDs)
            rowOrder.append(resolvedID)

            let cells = line.children
            var sortKeys: [TableSortKey] = []
            sortKeys.reserveCapacity(columns.count)
            for column in columns {
                let raw: String
                if let explicit = line.args[column.key] {
                    raw = explicit
                } else if column.index < cells.count {
                    raw = plainText(of: cells[column.index])
                } else {
                    raw = ""
                }
                sortKeys.append(TableSortKey.parse(raw, kind: column.sortKind))
            }
            return TableRowItem(id: resolvedID, cells: cells, sortKeys: sortKeys)
        }

        return TableSpec(
            columns: columns,
            rows: rows,
            rowOrder: rowOrder,
            validRowIDs: usedIDs,
            args: node.args,
            selectionLocal: selectionLocal,
            multipleSelection: multipleSelection,
            selectionAction: selectionAction,
            sortLocal: sortLocal,
            initialSortRaw: initialSortRaw,
            sortAction: sortAction,
            height: height
        )
    }

    nonisolated static func encodeSortOrder(_ comparators: [TableRowComparator]) -> String {
        guard let first = comparators.first, first.enabled else { return "" }
        return "\(first.key):\(first.order == .reverse ? "desc" : "asc")"
    }

    nonisolated static func decodeSortOrder(_ raw: String, columns: [TableColumnSpec]) -> [TableRowComparator] {
        let clean = trimmed(raw)
        guard !clean.isEmpty else { return [] }

        let keyPart: String
        let order: SortOrder
        if let colon = clean.lastIndex(of: ":") {
            let suffix = trimmed(String(clean[clean.index(after: colon)...])).lowercased()
            if suffix == "asc" || suffix == "ascending" || suffix == "forward" {
                keyPart = trimmed(String(clean[..<colon]))
                order = .forward
            } else if suffix == "desc" || suffix == "descending" || suffix == "reverse" {
                keyPart = trimmed(String(clean[..<colon]))
                order = .reverse
            } else {
                keyPart = clean
                order = .forward
            }
        } else {
            keyPart = clean
            order = .forward
        }
        guard !keyPart.isEmpty else { return [] }

        let sortableColumns = columns.filter(\.sortable)
        let matched = sortableColumns.first(where: { $0.key == keyPart })
            ?? sortableColumns.first(where: { $0.key.caseInsensitiveCompare(keyPart) == .orderedSame })
            ?? sortableColumns.first(where: { $0.title.caseInsensitiveCompare(keyPart) == .orderedSame })
            ?? Int(keyPart).flatMap { idx in sortableColumns.first(where: { $0.index == idx }) }

        guard let column = matched else { return [] }
        return [TableRowComparator(columnIndex: column.index, key: column.key, kind: column.sortKind, order: order)]
    }

    nonisolated static func reconcileSortOrder(
        _ comparators: [TableRowComparator],
        columns: [TableColumnSpec]
    ) -> [TableRowComparator] {
        var columnsByIndex: [Int: TableColumnSpec] = [:]
        columnsByIndex.reserveCapacity(columns.count)
        var sortableByKey: [String: TableColumnSpec] = [:]
        sortableByKey.reserveCapacity(columns.count)
        for column in columns {
            columnsByIndex[column.index] = column
            if column.sortable, sortableByKey[column.key] == nil {
                sortableByKey[column.key] = column
            }
        }
        return comparators.compactMap { comparator in
            guard comparator.enabled else { return nil }
            let column: TableColumnSpec
            if let sameSlot = columnsByIndex[comparator.columnIndex], sameSlot.key == comparator.key {
                guard sameSlot.sortable else { return nil }
                column = sameSlot
            } else if let byKey = sortableByKey[comparator.key] {
                column = byKey
            } else {
                return nil
            }
            return TableRowComparator(
                columnIndex: column.index,
                key: column.key,
                kind: column.sortKind,
                order: comparator.order
            )
        }
    }

    nonisolated static func sortActionValues(
        order: [TableRowComparator],
        sortLocal: String?
    ) -> [String: String] {
        let encoded = encodeSortOrder(order)
        var values: [String: String] = [
            "sort": encoded,
            "column": order.first?.key ?? "",
            "order": order.first.map { $0.order == .reverse ? "desc" : "asc" } ?? "",
        ]
        if let local = sortLocal {
            values[local] = encoded
        }
        return values
    }

    nonisolated static func selectionActionValues(
        encoded: String,
        count: Int,
        selectionLocal: String?
    ) -> [String: String] {
        var values: [String: String] = [
            "selection": encoded,
            "count": String(count),
        ]
        if let local = selectionLocal {
            values[local] = encoded
        }
        return values
    }

    @MainActor
    static func resolveSortOrder(
        spec: TableSpec,
        fallback: [TableRowComparator],
        route: Route,
        host: AppHost
    ) -> [TableRowComparator] {
        if let local = spec.sortLocal {
            let raw = host.local(local, on: route)
            if !raw.isEmpty || host.locals.hasValue(local, on: route) {
                return raw.isEmpty ? [] : decodeSortOrder(raw, columns: spec.columns)
            }
        }
        return reconcileSortOrder(fallback, columns: spec.columns)
    }

    @MainActor
    static func applySortOrder(
        _ next: [TableRowComparator],
        spec: TableSpec,
        current: [TableRowComparator],
        route: Route,
        host: AppHost
    ) -> [TableRowComparator]? {
        if let first = next.first, !first.enabled { return nil }
        let reconciled = reconcileSortOrder(next, columns: spec.columns)
        let active = spec.sortLocal == nil ? reconciled : Array(reconciled.prefix(1))
        guard active != current else { return nil }
        let encoded = encodeSortOrder(active)
        if let local = spec.sortLocal {
            host.write(encoded, to: local, on: route, moving: false)
        }
        if !spec.sortAction.isEmpty {
            let values = sortActionValues(order: active, sortLocal: spec.sortLocal)
            host.perform(spec.sortAction, args: spec.args, values: values, on: route)
        }
        return active
    }

    @MainActor
    static func applySingleSelection(
        _ next: String?,
        spec: TableSpec,
        current: String?,
        route: Route,
        host: AppHost
    ) -> Bool {
        guard next != current else { return false }
        let encoded = encodeSelection(single: next)
        commitSelection(encoded: encoded, count: next == nil ? 0 : 1, spec: spec, route: route, host: host)
        return true
    }

    @MainActor
    static func applyMultiSelection(
        _ next: Set<String>,
        spec: TableSpec,
        current: Set<String>,
        route: Route,
        host: AppHost
    ) -> Bool {
        guard next != current else { return false }
        let encoded = encodeSelection(multiple: next, rowOrder: spec.rowOrder)
        commitSelection(encoded: encoded, count: next.count, spec: spec, route: route, host: host)
        return true
    }

    @MainActor
    private static func commitSelection(
        encoded: String,
        count: Int,
        spec: TableSpec,
        route: Route,
        host: AppHost
    ) {
        if let local = spec.selectionLocal {
            host.write(encoded, to: local, on: route, moving: false)
        }
        if !spec.selectionAction.isEmpty {
            let values = selectionActionValues(encoded: encoded, count: count, selectionLocal: spec.selectionLocal)
            host.perform(spec.selectionAction, args: spec.args, values: values, on: route)
        }
    }

    nonisolated static func encodeSelection(single: String?) -> String {
        single ?? ""
    }

    nonisolated static func decodeSelectionSingle(_ raw: String, validIDs: Set<String>) -> String? {
        let clean = trimmed(raw)
        guard !clean.isEmpty, validIDs.contains(clean) else { return nil }
        return clean
    }

    nonisolated static func encodeSelection(multiple: Set<String>, rowOrder: [String]) -> String {
        guard !multiple.isEmpty else { return "" }
        let ordered = rowOrder.filter { multiple.contains($0) }
        let extras = multiple.subtracting(ordered).sorted()
        return (ordered + extras).joined(separator: ",")
    }

    nonisolated static func decodeSelectionMultiple(_ raw: String, validIDs: Set<String>) -> Set<String> {
        guard !raw.isEmpty else { return [] }
        var result: Set<String> = []
        for token in raw.split(separator: ",") {
            let clean = trimmed(String(token))
            if !clean.isEmpty, validIDs.contains(clean) {
                result.insert(clean)
            }
        }
        return result
    }

    nonisolated static func plainText(of node: Node) -> String {
        if node.children.isEmpty && node.kind != "labeled" {
            return trimmed(node.text)
        }
        var parts: [String] = []
        collectPlainText(of: node, into: &parts)
        return parts.joined(separator: " ")
    }

    nonisolated private static func collectPlainText(of node: Node, into parts: inout [String]) {
        if node.kind == "labeled" {
            let label = trimmed(node.text)
            let val = trimmed(node.prop("value"))
            if !label.isEmpty { parts.append(label) }
            if !val.isEmpty { parts.append(val) }
        } else {
            let own = trimmed(node.text)
            if !own.isEmpty { parts.append(own) }
        }
        for child in node.children {
            collectPlainText(of: child, into: &parts)
        }
    }

    nonisolated private static func uniqueIdentifier(_ base: String, used: inout Set<String>) -> String {
        if used.insert(base).inserted {
            return base
        }
        var suffix = 1
        while !used.insert("\(base)#\(suffix)").inserted {
            suffix += 1
        }
        return "\(base)#\(suffix)"
    }

    nonisolated private static func trimmed(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func nonEmpty(_ raw: String) -> String? {
        let clean = trimmed(raw)
        return clean.isEmpty ? nil : clean
    }

    nonisolated static func positiveDimension(_ raw: String) -> CGFloat? {
        Motion.number(trimmed(raw)).flatMap { $0 > 0 ? CGFloat($0) : nil }
    }
}

struct TableNodeView: View {
    let node: Node
    let route: Route
    let host: AppHost

    var body: some View {
        if TableSpec.usesNativeTable(node) {
            let spec = TableSpec.parse(node)
            if spec.columns.isEmpty {
                EmptyView()
            } else {
                NativeTableView(spec: spec, route: route, host: host)
            }
        } else {
            staticGrid
        }
    }

    private var staticGrid: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            ForEach(Array(node.children(of: "line").enumerated()), id: \.offset) { n, line in
                GridRow {
                    ForEach(Node.keyed(line.children)) {
                        NodeView(node: $0.node, route: route, host: host)
                            .fontWeight(n == 0 && node.prop("head") == "true" ? .semibold : nil)
                    }
                }
                if n == 0, node.prop("head") == "true" { Divider() }
            }
        }
        .frame(height: TableSpec.positiveDimension(node.prop("height")))
    }
}

@MainActor
final class TableSortCache {
    private var lastRows: [TableRowItem]?
    private var lastOrder: [TableRowComparator] = []
    private var cachedSorted: [TableRowItem] = []

    func rows(from source: [TableRowItem], order: [TableRowComparator]) -> [TableRowItem] {
        guard !order.isEmpty else { return source }
        if lastRows == source && lastOrder == order {
            return cachedSorted
        }
        let sorted = source.sorted(using: order)
        lastRows = source
        lastOrder = order
        cachedSorted = sorted
        return sorted
    }
}

private struct NativeTableView: View {
    let spec: TableSpec
    let route: Route
    @ObservedObject var host: AppHost

    @State private var sortOrder: [TableRowComparator]
    @State private var singleSelection: String?
    @State private var multiSelection: Set<String>
    @State private var sortCache = TableSortCache()

    init(spec: TableSpec, route: Route, host: AppHost) {
        self.spec = spec
        self.route = route
        self.host = host
        let initialSort = TableSpec.decodeSortOrder(spec.initialSortRaw, columns: spec.columns)
        _sortOrder = State(initialValue: initialSort)
        _singleSelection = State(initialValue: nil)
        _multiSelection = State(initialValue: [])
    }

    private var activeSortOrder: [TableRowComparator] {
        TableSpec.resolveSortOrder(spec: spec, fallback: sortOrder, route: route, host: host)
    }

    private var displayedRows: [TableRowItem] {
        sortCache.rows(from: spec.rows, order: activeSortOrder)
    }

    private var sortOrderBinding: Binding<[TableRowComparator]> {
        Binding(
            get: { activeSortOrder },
            set: { next in
                guard let active = TableSpec.applySortOrder(
                    next,
                    spec: spec,
                    current: activeSortOrder,
                    route: route,
                    host: host
                ) else { return }
                if spec.sortLocal == nil {
                    sortOrder = active
                }
            }
        )
    }

    private var currentSingleSelection: String? {
        if let local = spec.selectionLocal {
            return TableSpec.decodeSelectionSingle(host.local(local, on: route), validIDs: spec.validRowIDs)
        }
        return singleSelection.flatMap { spec.validRowIDs.contains($0) ? $0 : nil }
    }

    private var singleSelectionBinding: Binding<String?> {
        Binding(
            get: { currentSingleSelection },
            set: { next in
                guard TableSpec.applySingleSelection(
                    next,
                    spec: spec,
                    current: currentSingleSelection,
                    route: route,
                    host: host
                ) else { return }
                if spec.selectionLocal == nil {
                    singleSelection = next
                }
            }
        )
    }

    private var currentMultiSelection: Set<String> {
        if let local = spec.selectionLocal {
            return TableSpec.decodeSelectionMultiple(host.local(local, on: route), validIDs: spec.validRowIDs)
        }
        return multiSelection.intersection(spec.validRowIDs)
    }

    private var multiSelectionBinding: Binding<Set<String>> {
        Binding(
            get: { currentMultiSelection },
            set: { next in
                guard TableSpec.applyMultiSelection(
                    next,
                    spec: spec,
                    current: currentMultiSelection,
                    route: route,
                    host: host
                ) else { return }
                if spec.selectionLocal == nil {
                    multiSelection = next
                }
            }
        )
    }

    var body: some View {
        let rows = displayedRows
        tableBody(rows: rows)
            .frame(height: spec.height)
            .onChange(of: spec.initialSortRaw) { _, next in
                if spec.sortLocal == nil || !host.locals.hasValue(spec.sortLocal!, on: route) {
                    sortOrder = TableSpec.decodeSortOrder(next, columns: spec.columns)
                }
            }
    }

    @ViewBuilder
    private func tableBody(rows: [TableRowItem]) -> some View {
        if spec.hasSortableColumns {
            sortableTable(rows: rows)
        } else {
            plainTable(rows: rows)
        }
    }

    @ViewBuilder
    private func sortableTable(rows: [TableRowItem]) -> some View {
        if #available(iOS 17.4, macOS 14.4, *) {
            sortableTableContainer(rows: rows) {
                TableColumnForEach(spec.columns) { column in
                    maybeSortableColumn(column)
                }
            }
        } else {
            legacySortableTable(rows: rows)
        }
    }

    @ViewBuilder
    private func plainTable(rows: [TableRowItem]) -> some View {
        if #available(iOS 17.4, macOS 14.4, *) {
            plainTableContainer(rows: rows) {
                TableColumnForEach(spec.columns) { column in
                    plainColumn(column)
                }
            }
        } else {
            legacyPlainTable(rows: rows)
        }
    }

    // iOS 17.0-17.3 / macOS 14.0-14.3 lack TableColumnForEach and TableColumnBuilder.buildIf.
    @ViewBuilder
    private func legacySortableTable(rows: [TableRowItem]) -> some View {
        let c = spec.columns
        switch c.count {
        case 1: sortableTableContainer(rows: rows) { sortableColumn(c[0]) }
        case 2: sortableTableContainer(rows: rows) { sortableColumn(c[0]); sortableColumn(c[1]) }
        case 3: sortableTableContainer(rows: rows) { sortableColumn(c[0]); sortableColumn(c[1]); sortableColumn(c[2]) }
        case 4: sortableTableContainer(rows: rows) { sortableColumn(c[0]); sortableColumn(c[1]); sortableColumn(c[2]); sortableColumn(c[3]) }
        case 5: sortableTableContainer(rows: rows) { sortableColumn(c[0]); sortableColumn(c[1]); sortableColumn(c[2]); sortableColumn(c[3]); sortableColumn(c[4]) }
        case 6: sortableTableContainer(rows: rows) { sortableColumn(c[0]); sortableColumn(c[1]); sortableColumn(c[2]); sortableColumn(c[3]); sortableColumn(c[4]); sortableColumn(c[5]) }
        case 7: sortableTableContainer(rows: rows) { sortableColumn(c[0]); sortableColumn(c[1]); sortableColumn(c[2]); sortableColumn(c[3]); sortableColumn(c[4]); sortableColumn(c[5]); sortableColumn(c[6]) }
        case 8: sortableTableContainer(rows: rows) { sortableColumn(c[0]); sortableColumn(c[1]); sortableColumn(c[2]); sortableColumn(c[3]); sortableColumn(c[4]); sortableColumn(c[5]); sortableColumn(c[6]); sortableColumn(c[7]) }
        case 9: sortableTableContainer(rows: rows) { sortableColumn(c[0]); sortableColumn(c[1]); sortableColumn(c[2]); sortableColumn(c[3]); sortableColumn(c[4]); sortableColumn(c[5]); sortableColumn(c[6]); sortableColumn(c[7]); sortableColumn(c[8]) }
        default: sortableTableContainer(rows: rows) { sortableColumn(c[0]); sortableColumn(c[1]); sortableColumn(c[2]); sortableColumn(c[3]); sortableColumn(c[4]); sortableColumn(c[5]); sortableColumn(c[6]); sortableColumn(c[7]); sortableColumn(c[8]); sortableColumn(c[9]) }
        }
    }

    @ViewBuilder
    private func legacyPlainTable(rows: [TableRowItem]) -> some View {
        let c = spec.columns
        switch c.count {
        case 1: plainTableContainer(rows: rows) { plainColumn(c[0]) }
        case 2: plainTableContainer(rows: rows) { plainColumn(c[0]); plainColumn(c[1]) }
        case 3: plainTableContainer(rows: rows) { plainColumn(c[0]); plainColumn(c[1]); plainColumn(c[2]) }
        case 4: plainTableContainer(rows: rows) { plainColumn(c[0]); plainColumn(c[1]); plainColumn(c[2]); plainColumn(c[3]) }
        case 5: plainTableContainer(rows: rows) { plainColumn(c[0]); plainColumn(c[1]); plainColumn(c[2]); plainColumn(c[3]); plainColumn(c[4]) }
        case 6: plainTableContainer(rows: rows) { plainColumn(c[0]); plainColumn(c[1]); plainColumn(c[2]); plainColumn(c[3]); plainColumn(c[4]); plainColumn(c[5]) }
        case 7: plainTableContainer(rows: rows) { plainColumn(c[0]); plainColumn(c[1]); plainColumn(c[2]); plainColumn(c[3]); plainColumn(c[4]); plainColumn(c[5]); plainColumn(c[6]) }
        case 8: plainTableContainer(rows: rows) { plainColumn(c[0]); plainColumn(c[1]); plainColumn(c[2]); plainColumn(c[3]); plainColumn(c[4]); plainColumn(c[5]); plainColumn(c[6]); plainColumn(c[7]) }
        case 9: plainTableContainer(rows: rows) { plainColumn(c[0]); plainColumn(c[1]); plainColumn(c[2]); plainColumn(c[3]); plainColumn(c[4]); plainColumn(c[5]); plainColumn(c[6]); plainColumn(c[7]); plainColumn(c[8]) }
        default: plainTableContainer(rows: rows) { plainColumn(c[0]); plainColumn(c[1]); plainColumn(c[2]); plainColumn(c[3]); plainColumn(c[4]); plainColumn(c[5]); plainColumn(c[6]); plainColumn(c[7]); plainColumn(c[8]); plainColumn(c[9]) }
        }
    }

    @ViewBuilder
    private func sortableTableContainer<Columns: TableColumnContent<TableRowItem, TableRowComparator>>(
        rows: [TableRowItem],
        @TableColumnBuilder<TableRowItem, TableRowComparator> columns: () -> Columns
    ) -> some View {
        if spec.selectionEnabled {
            if spec.multipleSelection {
                Table(rows, selection: multiSelectionBinding, sortOrder: sortOrderBinding, columns: columns)
            } else {
                Table(rows, selection: singleSelectionBinding, sortOrder: sortOrderBinding, columns: columns)
            }
        } else {
            Table(rows, sortOrder: sortOrderBinding, columns: columns)
        }
    }

    @ViewBuilder
    private func plainTableContainer<Columns: TableColumnContent<TableRowItem, Never>>(
        rows: [TableRowItem],
        @TableColumnBuilder<TableRowItem, Never> columns: () -> Columns
    ) -> some View {
        if spec.selectionEnabled {
            if spec.multipleSelection {
                Table(rows, selection: multiSelectionBinding, columns: columns)
            } else {
                Table(rows, selection: singleSelectionBinding, columns: columns)
            }
        } else {
            Table(rows, columns: columns)
        }
    }

    @available(iOS 17.4, macOS 14.4, *)
    @TableColumnBuilder<TableRowItem, TableRowComparator>
    private func maybeSortableColumn(_ column: TableColumnSpec) -> some TableColumnContent<TableRowItem, TableRowComparator> {
        if column.sortable {
            sortableColumn(column)
        }
        if !column.sortable {
            plainColumn(column)
        }
    }

    private func sortableColumn(_ column: TableColumnSpec) -> some TableColumnContent<TableRowItem, TableRowComparator> {
        let comparator = TableRowComparator(
            columnIndex: column.index,
            key: column.key,
            kind: column.sortKind,
            enabled: column.sortable
        )
        return TableColumn(column.title, sortUsing: comparator) { row in
            cellView(row: row, index: column.index)
        }
        .width(min: column.effectiveMinWidth, ideal: column.effectiveIdealWidth, max: column.effectiveMaxWidth)
    }

    private func plainColumn(_ column: TableColumnSpec) -> some TableColumnContent<TableRowItem, Never> {
        TableColumn(column.title) { row in
            cellView(row: row, index: column.index)
        }
        .width(min: column.effectiveMinWidth, ideal: column.effectiveIdealWidth, max: column.effectiveMaxWidth)
    }

    @ViewBuilder
    private func cellView(row: TableRowItem, index: Int) -> some View {
        if index < row.cells.count {
            NodeView(node: row.cells[index], route: route, host: host)
        } else {
            EmptyView()
        }
    }
}
