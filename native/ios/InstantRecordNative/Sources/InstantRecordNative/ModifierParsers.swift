import SwiftUI

/// Line parsing and structured value/spec parsers for `Modified` styles that do
/// not map directly to a single vocabulary word switch.
extension Modified {
    /// The styles an element names, also those it names for some of the time.
    static func named(_ text: String) -> Set<String> {
        guard !text.isEmpty else { return [] }
        return Set(parse(text).flatMap { one in
            one.name == "when" ? [one.name] + one.value.split(separator: " ", maxSplits: 3).dropFirst(2).prefix(1).map(String.init) : [one.name]
        })
    }

    /// "name value" a line, as Node#styled writes them.
    nonisolated static func parse(_ text: String) -> [(name: String, value: String)] {
        guard !text.isEmpty else { return [] }
        if let parsed = text.utf8.withContiguousStorageIfAvailable({ Self.parseUTF8($0) }) {
            return parsed
        }
        var copy = text
        return copy.withUTF8 { Self.parseUTF8($0) }
    }

    private nonisolated static func parseUTF8(_ buffer: UnsafeBufferPointer<UInt8>) -> [(name: String, value: String)] {
        guard let base = buffer.baseAddress else { return [] }
        let count = buffer.count
        var out: [(name: String, value: String)] = []
        out.reserveCapacity(4)
        var i = 0
        while i < count {
            var lineEnd = i
            while lineEnd < count && base[lineEnd] != 0x0A { lineEnd += 1 }
            var nameStart = i
            while nameStart < lineEnd && base[nameStart] == 0x20 { nameStart += 1 }
            if nameStart < lineEnd {
                var nameEnd = nameStart
                while nameEnd < lineEnd && base[nameEnd] != 0x20 { nameEnd += 1 }
                let name = String(decoding: UnsafeBufferPointer(start: base.advanced(by: nameStart), count: nameEnd - nameStart), as: UTF8.self)
                let valStart = nameEnd < lineEnd ? nameEnd + 1 : lineEnd
                let value = valStart < lineEnd
                    ? String(decoding: UnsafeBufferPointer(start: base.advanced(by: valStart), count: lineEnd - valStart), as: UTF8.self)
                    : ""
                out.append((name, value))
            }
            i = lineEnd < count ? lineEnd + 1 : count
        }
        return out
    }

    nonisolated static func corners(_ text: String) -> RectangleCornerRadii? {
        guard text.contains(where: \.isWhitespace) else { return nil }
        let parts = text.split(whereSeparator: \.isWhitespace)
        guard parts.count == 4,
              let tl = Self.number(parts[0]),
              let tr = Self.number(parts[1]),
              let br = Self.number(parts[2]),
              let bl = Self.number(parts[3]) else { return nil }
        return RectangleCornerRadii(
            topLeading: max(0, tl),
            bottomLeading: max(0, bl),
            bottomTrailing: max(0, br),
            topTrailing: max(0, tr)
        )
    }

    nonisolated static func cornerRadii(_ text: String) -> RectangleCornerRadii {
        if let explicit = corners(text) { return explicit }
        let radius = max(0, number(text) ?? 12)
        return RectangleCornerRadii(topLeading: radius, bottomLeading: radius, bottomTrailing: radius, topTrailing: radius)
    }

    nonisolated static func dialogIconSymbol(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : Icons.symbol(trimmed)
    }

    nonisolated static func actionName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated static func inputLabels(_ raw: String) -> [String] {
        raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    struct CustomContentSpec: Equatable, Sendable {
        let label: String
        let value: String
    }

    nonisolated static func customContent(_ raw: String) -> CustomContentSpec? {
        guard let colon = raw.firstIndex(of: ":") else { return nil }
        let label = raw[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
        let value = raw[raw.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, !value.isEmpty else { return nil }
        return CustomContentSpec(label: label, value: value)
    }

    struct UserActivitySpec: Equatable, Sendable {
        let type: String
        let title: String?
    }

    struct ContinueUserActivitySpec: Equatable, Sendable {
        let type: String
        let action: String
    }

    nonisolated static func userActivity(_ raw: String) -> UserActivitySpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
        guard let first = parts.first else { return nil }
        let type = String(first)
        guard isReverseDNS(type) else { return nil }
        let title = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return UserActivitySpec(type: type, title: title.isEmpty ? nil : title)
    }

    nonisolated static func continueUserActivity(_ raw: String) -> ContinueUserActivitySpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
        guard parts.count == 2 else { return nil }
        let type = String(parts[0])
        guard isReverseDNS(type) else { return nil }
        let action = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !action.isEmpty else { return nil }
        return ContinueUserActivitySpec(type: type, action: action)
    }

    private nonisolated static func isReverseDNS(_ value: String) -> Bool {
        let segments = value.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count >= 2 else { return false }
        return segments.allSatisfy { segment in
            guard let first = segment.first, first.isASCII, first.isLetter || first.isNumber else { return false }
            return segment.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        }
    }

    nonisolated static func transform(_ raw: String) -> CGAffineTransform? {
        let parts = raw.split(whereSeparator: \.isWhitespace)
        guard parts.count == 6,
              let a = Self.number(parts[0]),
              let b = Self.number(parts[1]),
              let c = Self.number(parts[2]),
              let d = Self.number(parts[3]),
              let tx = Self.number(parts[4]),
              let ty = Self.number(parts[5]) else { return nil }
        return CGAffineTransform(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
    }

    struct HoverSpec: Equatable, Sendable {
        let enter: String
        let leave: String?

        nonisolated func handle(hovering: Bool, perform: (String) -> Void) {
            if hovering {
                perform(enter)
            } else if let leave {
                perform(leave)
            }
        }
    }

    nonisolated static func hoverSpec(_ raw: String) -> HoverSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("$") {
            let local = String(trimmed.dropFirst())
            guard !local.isEmpty, !local.contains(where: \.isWhitespace), !local.contains(";") else { return nil }
            return HoverSpec(enter: "local:set \(local) true", leave: "local:set \(local) false")
        }
        let parts = trimmed.split(separator: ";", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let enter = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !enter.isEmpty else { return nil }
        if parts.count == 1 {
            return HoverSpec(enter: enter, leave: nil)
        }
        let leave = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !leave.isEmpty else { return nil }
        return HoverSpec(enter: enter, leave: leave)
    }

    struct KeyPressSpec: Equatable, Sendable {
        let key: KeyEquivalent
        let action: String

        nonisolated func handle(_ pressed: KeyEquivalent, modifiers: EventModifiers = [], perform: (String) -> Void) -> KeyPress.Result {
            guard pressed == key, modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
            perform(action)
            return .handled
        }
    }

    struct TaskSpec: Hashable, Sendable {
        let id: String?
        let action: String
    }

    nonisolated static func taskSpec(_ raw: String) -> TaskSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ";", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        if parts.count == 1 {
            return TaskSpec(id: nil, action: trimmed)
        }
        let id = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let action = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !action.isEmpty else { return nil }
        return TaskSpec(id: id, action: action)
    }

    nonisolated static func keyPress(_ raw: String) -> KeyPressSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
        guard parts.count == 2, let key = keyEquivalent(String(parts[0])) else { return nil }
        let action = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !action.isEmpty else { return nil }
        return KeyPressSpec(key: key, action: action)
    }

    nonisolated static func navigationDocumentURL(_ raw: String) -> URL? {
        guard let url = URL.web(raw), let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}
