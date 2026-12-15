import Foundation
import QuartzCore
import SwiftUI

/// Shared single-line / finite-number parsers and 2D/3D projection
/// (`projection`) parsing for `RareStyleStep`. Assistive focus, search scope,
/// and clipboard modifiers live in `AccessibilityFocusModifiers.swift`,
/// `SearchScopesModifiers.swift`, and `ClipboardModifiers.swift`.
enum FocusScopeAndClipboardModifiers {
    // MARK: - Shared Parsers

    nonisolated static func containsNewline(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029: true
            default: false
            }
        }
    }

    nonisolated static func isTrimmedSingleLine(_ raw: String) -> Bool {
        !raw.isEmpty
            && !containsNewline(raw)
            && raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw
    }

    /// Matches Ruby `Vocabulary.finite_number?` (`\A-?(\d+(\.\d*)?|\.\d+)(e[-+]?\d+)?\z`
    /// plus IEEE-754 double finiteness).
    nonisolated static func strictFiniteNumber(_ token: Substring) -> CGFloat? {
        let bytes = Array(token.utf8)
        guard !bytes.isEmpty else { return nil }
        var i = 0
        if bytes[i] == 0x2D { // '-'
            i += 1
        }
        let digitStart = i
        while i < bytes.count, bytes[i] >= 0x30 && bytes[i] <= 0x39 {
            i += 1
        }
        let hasWholeDigits = i > digitStart
        var hasFractionDigits = false
        if i < bytes.count, bytes[i] == 0x2E { // '.'
            i += 1
            let fracStart = i
            while i < bytes.count, bytes[i] >= 0x30 && bytes[i] <= 0x39 {
                i += 1
            }
            hasFractionDigits = i > fracStart
        }
        guard hasWholeDigits || hasFractionDigits else { return nil }
        if i < bytes.count, bytes[i] == 0x65 { // lowercase 'e' only
            i += 1
            if i < bytes.count, bytes[i] == 0x2B || bytes[i] == 0x2D { // '+' or '-'
                i += 1
            }
            let expStart = i
            while i < bytes.count, bytes[i] >= 0x30 && bytes[i] <= 0x39 {
                i += 1
            }
            guard i > expStart else { return nil }
        }
        guard i == bytes.count, let value = Double(token), value.isFinite else { return nil }
        return CGFloat(value)
    }

    nonisolated static func projectionTransform(_ raw: String) -> ProjectionTransform? {
        guard isTrimmedSingleLine(raw) else {
            return nil
        }
        let parts = raw.split(omittingEmptySubsequences: true) { $0 == " " || $0 == "\t" }
        guard parts.count == 6 || parts.count == 16 else { return nil }

        var values: [CGFloat] = []
        values.reserveCapacity(parts.count)
        for part in parts {
            guard let n = strictFiniteNumber(part) else { return nil }
            values.append(n)
        }

        if values.count == 6 {
            return ProjectionTransform(CGAffineTransform(
                a: values[0], b: values[1],
                c: values[2], d: values[3],
                tx: values[4], ty: values[5]
            ))
        }
        return ProjectionTransform(CATransform3D(
            m11: values[0], m12: values[1], m13: values[2], m14: values[3],
            m21: values[4], m22: values[5], m23: values[6], m24: values[7],
            m31: values[8], m32: values[9], m33: values[10], m34: values[11],
            m41: values[12], m42: values[13], m43: values[14], m44: values[15]
        ))
    }
}
