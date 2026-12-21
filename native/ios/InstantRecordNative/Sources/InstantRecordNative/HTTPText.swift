import Foundation

extension URLRequest {
    func readBody(maxBytes: Int = HTTPText.maxStreamBodyBytes) -> Result<Data, HTTPText.BodyReadError> {
        guard maxBytes >= 0 else { return .failure(.tooLarge) }
        if let httpBody {
            return httpBody.count <= maxBytes ? .success(httpBody) : .failure(.tooLarge)
        }
        guard let stream = httpBodyStream else { return .success(Data()) }
        stream.open()
        defer { stream.close() }
        if stream.streamStatus == .error { return .failure(.streamError) }
        var all = Data(), piece = [UInt8](repeating: 0, count: min(16_384, maxBytes == Int.max ? 16_384 : maxBytes + 1))
        while true {
            let remaining = maxBytes - all.count
            let toRead = min(piece.count, remaining == Int.max ? piece.count : remaining + 1)
            let count = stream.read(&piece, maxLength: toRead)
            if count < 0 || count > toRead { return .failure(.streamError) }
            if count > remaining { return .failure(.tooLarge) }
            if count == 0 { return stream.streamStatus == .error ? .failure(.streamError) : .success(all) }
            all.append(contentsOf: piece[0..<count])
        }
    }
}

/// HTTP as the compiled app reads and writes it.
enum HTTPText {
    static let maxStreamBodyBytes = 16 * 1024 * 1024

    enum BodyReadError: Error, Equatable, Sendable {
        case tooLarge
        case streamError
    }
    struct Reply {
        let status: Int
        let headers: [String: String]
        let cookies: [String]
        let body: Data
    }

    /// Rails forms send PATCH and DELETE as POST and a _method. The server
    /// that reads that is not between here and the app.
    static func method(_ method: String, type: String, text: String) -> String {
        guard method == "POST" else { return method }
        var asked: String?
        if type.isEmpty || type.hasPrefix("application/x-www-form-urlencoded") {
            asked = decodeFormBody(text).first { $0.name == "_method" }?.value
        } else if type.hasPrefix("multipart/form-data"), let found = text.range(of: #"name="_method"\r\n\r\n[A-Za-z]+"#, options: .regularExpression) {
            asked = text[found].components(separatedBy: "\r\n").last
        }
        let verb = asked?.uppercased() ?? method
        return ["PATCH", "PUT", "DELETE"].contains(verb) ? verb : method
    }

    static func decodeFormBody(_ body: String) -> [(name: String, value: String)] {
        var items: [(String, String)] = []
        for pair in body.utf8.split(separator: 0x26, omittingEmptySubsequences: true) {
            if let eq = pair.firstIndex(of: 0x3D) {
                let name = decodeFormComponent(pair[..<eq])
                let value = decodeFormComponent(pair[pair.index(after: eq)...])
                items.append((name, value))
            } else {
                items.append((decodeFormComponent(pair), ""))
            }
        }
        return items
    }

    private static func decodeFormComponent(_ raw: Substring.UTF8View) -> String {
        var decoded: [UInt8] = []
        decoded.reserveCapacity(raw.count)
        var index = raw.startIndex
        while index < raw.endIndex {
            let byte = raw[index]
            if byte == 0x2B {
                decoded.append(0x20)
                index = raw.index(after: index)
            } else if byte == 0x25 {
                let first = raw.index(after: index)
                if first < raw.endIndex {
                    let second = raw.index(after: first)
                    if second < raw.endIndex,
                       let hi = hexValue(raw[first]),
                       let lo = hexValue(raw[second]) {
                        decoded.append((hi << 4) | lo)
                        index = raw.index(after: second)
                        continue
                    }
                }
                decoded.append(byte)
                index = first
            } else {
                decoded.append(byte)
                index = raw.index(after: index)
            }
        }
        return String(decoding: decoded, as: UTF8.self)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x41 + 10
        case 0x61...0x66: byte - 0x61 + 10
        default: nil
        }
    }

    static func isAllowedHeaderScalar(_ scalar: Unicode.Scalar, allowTab: Bool) -> Bool {
        let value = scalar.value
        if value < 0x20 { return allowTab && value == 0x09 }
        return value != 0x7F && value != 0x85 && value != 0x2028 && value != 0x2029
    }

    private static func stripControlCharacters(_ value: String) -> String {
        if value.unicodeScalars.allSatisfy({ isAllowedHeaderScalar($0, allowTab: false) }) { return value }
        return String(value.unicodeScalars.filter { isAllowedHeaderScalar($0, allowTab: false) })
    }

    private static let reservedRequestHeaders: Set<String> = ["host", "cookie", "content-type", "content-length"]

    static func request(method: String, path: String, headers: [String: String], body: Data, host: String, cookies: [String: String]) -> String {
        let type = headers.first { HTTPHeader.isToken($0.key) && $0.key.lowercased() == "content-type" }?.value ?? "application/x-www-form-urlencoded"
        let text = String(decoding: body, as: UTF8.self)
        let verb = stripControlCharacters(method)
        let target = stripControlCharacters(path)
        let safeHost = stripControlCharacters(host)
        func line(_ value: String) -> String {
            if value.unicodeScalars.allSatisfy({ isAllowedHeaderScalar($0, allowTab: true) }) { return value }
            let singleLine = value.components(separatedBy: .newlines).joined(separator: " ")
            return String(singleLine.unicodeScalars.filter { isAllowedHeaderScalar($0, allowTab: true) })
        }
        var head = "\(verb) \(target) HTTP/1.1\r\nHost: \(safeHost)\r\n"
        let cookiePairs = cookies.sorted { $0.key < $1.key }.compactMap { name, value -> String? in
            let cleanName = stripControlCharacters(name)
            guard !cleanName.isEmpty else { return nil }
            return "\(cleanName)=\(stripControlCharacters(value))"
        }
        if !cookiePairs.isEmpty { head += "Cookie: " + cookiePairs.joined(separator: "; ") + "\r\n" }
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) where HTTPHeader.isToken(name) && !reservedRequestHeaders.contains(name.lowercased()) {
            head += "\(name): \(line(value))\r\n"
        }
        if !body.isEmpty { head += "Content-Type: \(line(type))\r\nContent-Length: \(text.utf8.count)\r\n" }
        return head + "\r\n" + text
    }

    static func reply(_ text: String) -> Reply? {
        // Work on UTF-8 bytes so Swift grapheme clustering never merges \r\n.
        let utf8 = text.utf8
        var headEnd = utf8.endIndex
        var bodyStart: String.UTF8View.Index?
        var i = utf8.startIndex
        while i < utf8.endIndex {
            let byte = utf8[i]
            if byte == 0x0A {
                let next = utf8.index(after: i)
                if next < utf8.endIndex, utf8[next] == 0x0A {
                    headEnd = i
                    bodyStart = utf8.index(after: next)
                    break
                }
            } else if byte == 0x0D {
                let i1 = utf8.index(after: i)
                if i1 < utf8.endIndex, utf8[i1] == 0x0A {
                    let i2 = utf8.index(after: i1)
                    if i2 < utf8.endIndex, utf8[i2] == 0x0D {
                        let i3 = utf8.index(after: i2)
                        if i3 < utf8.endIndex, utf8[i3] == 0x0A {
                            headEnd = i
                            bodyStart = utf8.index(after: i3)
                            break
                        }
                    }
                }
            }
            i = utf8.index(after: i)
        }
        let headBytes = utf8[..<headEnd]
        let bodyData = bodyStart.map { Data(utf8[$0...]) } ?? Data()
        let lines = headBytes.split(separator: 0x0A, omittingEmptySubsequences: false).map { slice -> String in
            let trimmed = slice.last == 0x0D ? slice.dropLast() : slice
            return String(decoding: trimmed, as: UTF8.self)
        }
        guard let status = lines.first.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }) else { return nil }
        var headers: [String: String] = [:], cookies: [String] = []
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            guard !name.isEmpty else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if name == "set-cookie" { cookies.append(value) } else { headers[name] = value }
        }
        return Reply(status: status, headers: headers, cookies: cookies, body: bodyData)
    }
}
