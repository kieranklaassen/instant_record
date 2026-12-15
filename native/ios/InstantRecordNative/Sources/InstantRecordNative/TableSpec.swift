import Foundation
import SwiftUI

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

    nonisolated static func trimmed(_ raw: String) -> String {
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
