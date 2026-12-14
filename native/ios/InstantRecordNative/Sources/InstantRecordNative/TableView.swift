import Foundation
import SwiftUI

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
