import Foundation

/// Spec and token parsers for `ScrollAndSearchModifiers`.
extension ScrollAndSearchModifiers {
    private nonisolated static func asciiLowercased(_ slice: Substring) -> String {
        String(decoding: slice.utf8.map { ($0 >= 0x41 && $0 <= 0x5A) ? ($0 + 32) : $0 }, as: UTF8.self)
    }

    /// Matches Ruby's `Vocabulary.scroll_visibility?` numeric-like token rule:
    /// an optional leading `+`/`-` followed by an ASCII digit or `.`, or a
    /// non-finite float spelling (`nan`, `snan`, `nan(...)`, `snan(...)`,
    /// `inf`, `infinity`, ASCII case-insensitive).
    private nonisolated static func looksNumericToken(_ token: String) -> Bool {
        var slice = token[...]
        if let first = slice.first, first == "+" || first == "-" {
            slice = slice.dropFirst()
        }
        guard let firstByte = slice.utf8.first else { return false }
        if (firstByte >= 0x30 && firstByte <= 0x39) || firstByte == 0x2E {
            return true
        }
        let lowered = asciiLowercased(slice)
        if lowered == "nan" || lowered == "snan" || lowered == "inf" || lowered == "infinity" {
            return true
        }
        if lowered.hasSuffix(")") {
            let inner: Substring?
            if lowered.hasPrefix("nan(") {
                inner = lowered.dropFirst(4).dropLast()
            } else if lowered.hasPrefix("snan(") {
                inner = lowered.dropFirst(5).dropLast()
            } else {
                inner = nil
            }
            if let inner, !inner.contains(")") {
                return true
            }
        }
        return false
    }

    private nonisolated static func parseThreshold(_ token: String) -> Double? {
        guard !token.hasPrefix("+"), !token.contains("x"), !token.contains("X"), !token.contains("E") else {
            return nil
        }
        guard let value = Double(token), value.isFinite, value >= 0.0, value <= 1.0 else { return nil }
        return value == 0 ? 0.0 : value
    }

    nonisolated static func scrollVisibilitySpec(_ raw: String) -> ScrollVisibilitySpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
        guard let firstSlice = parts.first else { return nil }
        let first = String(firstSlice)
        if looksNumericToken(first) {
            guard parts.count == 2, let threshold = parseThreshold(first) else { return nil }
            let action = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !action.isEmpty else { return nil }
            return ScrollVisibilitySpec(threshold: threshold, action: action)
        }
        return ScrollVisibilitySpec(threshold: 0.5, action: trimmed)
    }

    nonisolated static func scrollPhaseSpec(_ raw: String) -> ScrollPhaseSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("$") {
            let local = String(trimmed.dropFirst())
            guard !local.isEmpty, !local.contains(where: \.isWhitespace), !local.contains(";") else { return nil }
            return .local(local)
        }
        return .action(trimmed)
    }

    nonisolated static func geometrySpec(_ raw: String) -> GeometrySpec? {
        Modified.actionName(raw).map(GeometrySpec.init)
    }

    nonisolated static func scrollGeometrySpec(_ raw: String) -> ScrollGeometrySpec? {
        Modified.actionName(raw).map(ScrollGeometrySpec.init)
    }

    nonisolated static func findNavigatorSpec(_ raw: String) -> FindNavigatorSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        return FindNavigatorSpec(local: trimmed)
    }

    nonisolated static func searchSelectionSpec(_ raw: String) -> SearchSelectionSpec? {
        guard !raw.isEmpty,
              !raw.hasPrefix("$"),
              !FocusScopeAndClipboardModifiers.containsNewline(raw),
              !raw.contains(where: \.isWhitespace) else {
            return nil
        }
        return SearchSelectionSpec(local: raw)
    }

    nonisolated static func coordinateSpaceName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
