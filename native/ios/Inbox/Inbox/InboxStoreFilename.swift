import CryptoKit
import Foundation

/// Encodes member and inbox route parameters into an APFS-safe, traversal-proof
/// SQLite filename that stays well under NAME_MAX with AppHost backup suffixes.
enum InboxStoreFilename {
    private static let hexDigits: [UnicodeScalar] = Array("0123456789ABCDEF".unicodeScalars)
    private static let maxSegmentBytes = 64

    static func filename(member: String, inbox: String) -> String {
        "\(safeSegment(member))-\(safeSegment(inbox)).sqlite3"
    }

    static func safeSegment(_ value: String) -> String {
        guard !value.isEmpty else { return "_" }
        var out = ""
        out.reserveCapacity(min(value.utf8.count, maxSegmentBytes))
        for byte in value.utf8 {
            let isLowerAlnum = (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x7A)
            if isLowerAlnum {
                out.unicodeScalars.append(UnicodeScalar(byte))
            } else {
                out.unicodeScalars.append("_")
                out.unicodeScalars.append(hexDigits[Int(byte >> 4)])
                out.unicodeScalars.append(hexDigits[Int(byte & 0x0F)])
            }
            if out.utf8.count > maxSegmentBytes {
                return "_h" + SHA256.hash(data: Data(value.utf8)).map {
                    String(UnicodeScalar(hexDigits[Int($0 >> 4)])) + String(UnicodeScalar(hexDigits[Int($0 & 0x0F)]))
                }.joined()
            }
        }
        return out
    }
}
