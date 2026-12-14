import Foundation
import SwiftUI

/// Find-navigator, search-focus, and search-selection specs and style plans for
/// `ScrollAndSearchModifiers`.
extension ScrollAndSearchModifiers {
    struct FindNavigatorSpec: Equatable, Sendable {
        let local: String

        nonisolated func isPresented(for storedValue: String) -> Bool {
            storedValue == "true"
        }

        nonisolated func nextStoredValue(presented: Bool, currentStoredValue: String) -> String? {
            let desired = presented ? "true" : "false"
            return currentStoredValue == desired ? nil : desired
        }
    }

    /// Resolves the winning `find-navigator` entry on a node so at most one
    /// `.findNavigator(isPresented:)` modifier is attached per node.
    struct FindNavigatorStylePlan: Equatable, Sendable {
        let spec: FindNavigatorSpec
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> FindNavigatorStylePlan? {
            var resolved: FindNavigatorSpec?
            var anchorIndex: Int?
            for (index, entry) in list.enumerated() where entry.name == "find-navigator" {
                if let parsed = findNavigatorSpec(entry.value) {
                    resolved = parsed
                    anchorIndex = index
                }
            }
            guard let spec = resolved, let anchorIndex else { return nil }
            return FindNavigatorStylePlan(spec: spec, anchorIndex: anchorIndex)
        }
    }

    /// Resolves the winning `search-focused` entry on a node so at most one
    /// `@FocusState` + `.searchFocused` modifier is attached per node.
    struct SearchFocusStylePlan: Equatable, Sendable {
        let focusSpec: InteractiveModifiers.FocusSpec
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> SearchFocusStylePlan? {
            var resolved: InteractiveModifiers.FocusSpec?
            var anchorIndex: Int?
            for (index, entry) in list.enumerated() where entry.name == "search-focused" {
                if let parsed = InteractiveModifiers.focusSpec(entry.value) {
                    resolved = parsed
                    anchorIndex = index
                }
            }
            guard let focusSpec = resolved, let anchorIndex else { return nil }
            return SearchFocusStylePlan(focusSpec: focusSpec, anchorIndex: anchorIndex)
        }
    }

    struct SearchSelectionSpec: Equatable, Sendable {
        let local: String

        /// Parses `""` (nil), `"offset"`, `"start..end"`, or comma-separated
        /// `"s1..e1,s2..e2"` integer character ranges.
        nonisolated static func parseRanges(_ storedValue: String) -> [Range<Int>]? {
            let trimmed = storedValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let parts = trimmed.split(separator: ",", omittingEmptySubsequences: false)
            var ranges: [Range<Int>] = []
            ranges.reserveCapacity(parts.count)
            for part in parts {
                let token = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !token.isEmpty else { return nil }
                if let dots = token.range(of: "..") {
                    let startStr = String(token[..<dots.lowerBound])
                    let endStr = String(token[dots.upperBound...])
                    guard !endStr.contains(".."),
                          let start = parseNonNegativeInt(startStr),
                          let end = parseNonNegativeInt(endStr),
                          start <= end else {
                        return nil
                    }
                    ranges.append(start..<end)
                } else {
                    guard let offset = parseNonNegativeInt(token) else { return nil }
                    ranges.append(offset..<offset)
                }
            }
            return ranges.isEmpty ? nil : ranges
        }

        private nonisolated static func parseNonNegativeInt(_ token: String) -> Int? {
            guard !token.isEmpty,
                  token.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }),
                  let value = Int(token) else {
                return nil
            }
            return value
        }

        private nonisolated static func safeOffset(of target: String.Index, in text: String) -> Int? {
            guard target >= text.startIndex, target <= text.endIndex else { return nil }
            var offset = 0
            var idx = text.startIndex
            while idx < text.endIndex {
                if idx >= target {
                    return offset
                }
                idx = text.index(after: idx)
                offset += 1
            }
            return offset
        }

        @available(iOS 18, macOS 15, *)
        nonisolated func resolvedSelection(storedValue: String, in text: String) -> TextSelection? {
            guard let ranges = Self.parseRanges(storedValue), !ranges.isEmpty else { return nil }
            let count = text.count
            if ranges.count == 1 {
                let range = ranges[0]
                let lower = min(range.lowerBound, count)
                let upper = min(range.upperBound, count)
                let startIdx = text.index(text.startIndex, offsetBy: lower)
                if lower == upper {
                    return TextSelection(insertionPoint: startIdx)
                }
                let endIdx = text.index(text.startIndex, offsetBy: upper)
                return TextSelection(range: startIdx..<endIdx)
            }

            var set = RangeSet<String.Index>()
            for range in ranges {
                let lower = min(range.lowerBound, count)
                let upper = min(range.upperBound, count)
                let startIdx = text.index(text.startIndex, offsetBy: lower)
                let endIdx = text.index(text.startIndex, offsetBy: upper)
                if startIdx < endIdx {
                    set.insert(contentsOf: startIdx..<endIdx)
                }
            }
            if !set.isEmpty {
                return TextSelection(ranges: set)
            }
            let fallbackOffset = min(ranges[0].lowerBound, count)
            return TextSelection(insertionPoint: text.index(text.startIndex, offsetBy: fallbackOffset))
        }

        @available(iOS 18, macOS 15, *)
        nonisolated func encodeSelection(_ selection: TextSelection?, in text: String) -> String {
            guard let selection else { return "" }
            switch selection.indices {
            case .selection(let range):
                guard let start = Self.safeOffset(of: range.lowerBound, in: text),
                      let end = Self.safeOffset(of: range.upperBound, in: text),
                      start <= end else {
                    return ""
                }
                return "\(start)..\(end)"
            case .multiSelection(let rangeSet):
                var encoded: [String] = []
                for range in rangeSet.ranges {
                    guard let start = Self.safeOffset(of: range.lowerBound, in: text),
                          let end = Self.safeOffset(of: range.upperBound, in: text),
                          start <= end else {
                        continue
                    }
                    encoded.append("\(start)..\(end)")
                }
                return encoded.joined(separator: ",")
            @unknown default:
                return ""
            }
        }

        @available(iOS 18, macOS 15, *)
        nonisolated func nextStoredValue(
            selection: TextSelection?,
            currentStoredValue: String,
            in text: String
        ) -> String? {
            let encoded = encodeSelection(selection, in: text)
            if currentStoredValue == encoded {
                return nil
            }
            if Self.parseRanges(currentStoredValue) == Self.parseRanges(encoded) {
                return nil
            }
            return encoded
        }
    }

    /// Resolves the winning `search-selection` entry on a node so at most one
    /// `.searchSelection` modifier is attached per node (last valid wins).
    struct SearchSelectionStylePlan: Equatable, Sendable {
        let spec: SearchSelectionSpec
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> SearchSelectionStylePlan? {
            var resolved: SearchSelectionSpec?
            var anchorIndex: Int?
            for (index, entry) in list.enumerated() where entry.name == "search-selection" {
                if let parsed = searchSelectionSpec(entry.value) {
                    resolved = parsed
                    anchorIndex = index
                }
            }
            guard let spec = resolved, let anchorIndex else { return nil }
            return SearchSelectionStylePlan(spec: spec, anchorIndex: anchorIndex)
        }
    }
}
