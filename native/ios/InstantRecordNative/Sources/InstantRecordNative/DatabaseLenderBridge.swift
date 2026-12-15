import Foundation

/// The lender as a release's worker speaks to it: POST, at paths of the
/// device's scheme that only this app's own pages may use.
extension DatabaseLender {
    static let bridge = "/instant_record_database/"

    /// The literal route segment after `bridge`, rejecting percent-encoded
    /// bridge prefixes and preserving trailing slashes or encoded route names.
    static func route(for url: URL) -> Substring? {
        guard let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              path.hasPrefix(bridge) else { return nil }
        return path.dropFirst(bridge.count)
    }

    /// What a commit carries: the database's length in pages, how many are
    /// written, and for each its number and its bytes, in network order.
    static func pages(_ body: Data) -> (numbers: [UInt32], data: Data, count: Int)? {
        guard body.count >= 8 else { return nil }
        return body.withUnsafeBytes { raw -> (numbers: [UInt32], data: Data, count: Int)? in
            func word(_ at: Int) -> UInt32 { UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
            guard let count = Int(exactly: word(0)), let written = Int(exactly: word(4)),
                  count > 0, written > 0, written <= count, (body.count - 8) % written == 0 else { return nil }
            let step = (body.count - 8) / written
            guard step > 4 else { return nil }
            let expectedBytes = written.multipliedReportingOverflow(by: step - 4)
            guard !expectedBytes.overflow else { return nil }
            var numbers: [UInt32] = []
            var seen = Set<UInt32>(minimumCapacity: written)
            var data = Data(capacity: expectedBytes.partialValue)
            numbers.reserveCapacity(written)
            for at in stride(from: 8, to: body.count, by: step) {
                let number = word(at)
                guard number >= 1, Int(number) <= count, seen.insert(number).inserted else { return nil }
                numbers.append(number)
                data.append(contentsOf: raw[(at + 4)..<(at + step)])
            }
            return (numbers, data, count)
        }
    }

    static func validRead(first: Int, count: Int) -> Bool {
        (1...Int(UInt32.max)).contains(first) && (1...256).contains(count) && first <= Int(UInt32.max) - count + 1
    }

    /// False when it is nothing of the lender's.
    func answer(_ url: URL, body: Data, from client: ClientHandle?, wanted: @escaping @Sendable () -> Bool, _ reply: @escaping Reply) -> Bool {
        guard let route = Self.route(for: url) else { return false }
        if route == "open" {
            open(reply)
            return true
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func singleValue(_ name: String) -> String? {
            var found: String?
            for item in query where item.name == name {
                guard found == nil, let value = item.value, !value.isEmpty else { return nil }
                found = value
            }
            return found
        }
        switch route {
        case "lease":
            guard let database = singleValue("database") else { reply(.wrong); break }
            lease(database, for: client, wanted: wanted, reply)
        case "read":
            guard let firstText = singleValue("first"), let countText = singleValue("count"),
                  let first = Int(firstText), let count = Int(countText),
                  Self.validRead(first: first, count: count) else { reply(.wrong); break }
            guard let token = singleValue("token") else { reply(.refused); break }
            ask(token, .read(first: first, count: count), reply)
        case "commit":
            guard let token = singleValue("token") else { reply(.refused); break }
            // What cannot be read is no commit, and the lease is over.
            guard let said = Self.pages(body) else {
                ask(token, .end) { _ in reply(.refused) }
                break
            }
            ask(token, .commit(said.numbers, said.data, count: said.count), reply)
        case "end":
            guard let token = singleValue("token") else { reply(.refused); break }
            ask(token, .end, reply)
        default:
            return false
        }
        return true
    }
}
