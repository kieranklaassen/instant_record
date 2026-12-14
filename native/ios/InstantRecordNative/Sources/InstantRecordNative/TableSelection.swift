import Foundation

extension TableSpec {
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
}
