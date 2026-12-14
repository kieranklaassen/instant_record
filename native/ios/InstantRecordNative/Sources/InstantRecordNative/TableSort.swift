import Foundation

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

extension TableSpec {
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
}
