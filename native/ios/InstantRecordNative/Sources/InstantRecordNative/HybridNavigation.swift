import Foundation

/// A server, as far as trust goes: its scheme, host and port.
struct Origin: Equatable, Sendable {
    let scheme: String
    let host: String
    let port: Int

    init?(_ url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        self.init(url, components: components)
    }

    init?(_ url: URL, components: URLComponents) {
        guard let rawScheme = url.scheme else { return nil }
        let scheme = rawScheme.lowercased()
        guard scheme == "http" || scheme == "https",
              let rawHost = url.host, !rawHost.isEmpty
        else { return nil }
        let rawPort = url.port
        guard rawPort != 0 else { return nil }
        let port = rawPort ?? 0
        guard (0...65535).contains(port),
              let encodedHost = components.encodedHost,
              let normalizedHost = Self.normalizedHost(encodedHost, allowUnbracketedIPv6: false)
        else { return nil }
        if rawPort == nil, let portRange = components.rangeOfPort, !portRange.isEmpty {
            return nil
        }
        self.scheme = scheme
        self.host = normalizedHost
        self.port = port > 0 ? port : scheme == "https" ? 443 : 80
    }

    /// A port of 0 is the scheme's own, as WebKit writes it.
    init?(scheme: String, host: String, port: Int) {
        let scheme = scheme.lowercased()
        guard ["http", "https"].contains(scheme),
              let normalizedHost = Self.normalizedHost(host, allowUnbracketedIPv6: true),
              (0...65535).contains(port)
        else { return nil }
        self.scheme = scheme
        self.host = normalizedHost
        self.port = port > 0 ? port : scheme == "https" ? 443 : 80
    }

    private static func normalizedHost(_ host: String, allowUnbracketedIPv6: Bool) -> String? {
        guard !host.isEmpty else { return nil }
        var hasBracketOrColon = false
        for scalar in host.unicodeScalars {
            let value = scalar.value
            if value <= 0x20 || value == 0x7F || (value >= 0x80 && (value <= 0x9F || scalar.properties.isWhitespace)) {
                return nil
            }
            switch scalar {
            case "/", "\\", "?", "#", "@", "%":
                return nil
            case ":", "[", "]":
                hasBracketOrColon = true
            default:
                break
            }
        }
        guard hasBracketOrColon else { return host.lowercased() }
        if host.hasPrefix("[") || host.hasSuffix("]") {
            guard host.hasPrefix("["), host.hasSuffix("]") else { return nil }
            return canonicalIPv6Address(String(host.dropFirst().dropLast()))
        }
        guard allowUnbracketedIPv6, !host.contains("["), !host.contains("]") else { return nil }
        return canonicalIPv6Address(host)
    }

    private static func canonicalIPv6Address(_ text: String) -> String? {
        guard !text.isEmpty,
              text.utf8.allSatisfy({
                  ($0 >= 0x30 && $0 <= 0x39) ||
                  ($0 >= 0x41 && $0 <= 0x46) ||
                  ($0 >= 0x61 && $0 <= 0x66) ||
                  $0 == 0x3A || $0 == 0x2E
              })
        else { return nil }
        var address = in6_addr()
        guard text.withCString({ inet_pton(AF_INET6, $0, &address) == 1 }) else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &address, &buffer, socklen_t(buffer.count)) != nil else { return nil }
        return String(decoding: buffer.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    static func validatedComponents(
        for address: String,
        allowQuery: Bool = false
    ) -> (url: URL, components: URLComponents, origin: Origin, encodedHost: String)? {
        guard HTTPHeader.isAddress(address),
              let components = URLComponents(string: address, encodingInvalidCharacters: false),
              components.percentEncodedUser == nil,
              components.percentEncodedPassword == nil,
              allowQuery || components.percentEncodedQuery == nil,
              components.percentEncodedFragment == nil,
              let encodedHost = components.encodedHost,
              !encodedHost.isEmpty,
              !encodedHost.contains("%"),
              let url = URL(string: address, encodingInvalidCharacters: false),
              let origin = Origin(url, components: components)
        else { return nil }
        return (url, components, origin, encodedHost)
    }

    static func validatedEndpoint(_ endpoint: String) -> (url: URL, components: URLComponents, origin: Origin, encodedHost: String)? {
        guard !endpoint.hasSuffix("/"),
              let parsed = validatedComponents(for: endpoint)
        else { return nil }
        let path = parsed.components.percentEncodedPath
        guard path.isEmpty || hasSafePathSegments(path[...]) else { return nil }
        return parsed
    }

    static func hasSafePathSegments(_ path: Substring, allowAtSign: Bool = true) -> Bool {
        let scalars = path.unicodeScalars
        guard scalars.first == "/",
              scalars.last != "/",
              HTTPHeader.isAddress(path),
              !scalars.contains(where: { $0 == "\\" || $0 == "?" || $0 == "#" || (!allowAtSign && $0 == "@") })
        else { return false }

        let segments = scalars.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.isEmpty else { return false }
        for segmentScalars in segments {
            guard !segmentScalars.isEmpty else { return false }
            let segment = Substring(segmentScalars)
            guard segment != ".",
                  segment != "..",
                  let decoded = decodeValidatedPercentEncoding(segment),
                  decoded != ".",
                  decoded != "..",
                  !decoded.unicodeScalars.contains(where: { $0 == "/" || $0 == "\\" || $0 == "?" || $0 == "#" || (!allowAtSign && $0 == "@") })
            else { return false }
        }
        return true
    }

    static func decodeValidatedPercentEncoding(_ raw: Substring) -> String? {
        let utf8 = raw.utf8
        var index = utf8.startIndex
        var sawPercent = false
        while index < utf8.endIndex {
            if utf8[index] == 0x25 {
                let hiIndex = utf8.index(after: index)
                guard hiIndex < utf8.endIndex else { return nil }
                let loIndex = utf8.index(after: hiIndex)
                guard loIndex < utf8.endIndex,
                      let hi = asciiHexValue(utf8[hiIndex]),
                      let lo = asciiHexValue(utf8[loIndex])
                else { return nil }
                let decodedByte = (hi << 4) | lo
                guard decodedByte >= 0x20 && decodedByte != 0x7F else { return nil }
                sawPercent = true
                index = utf8.index(after: loIndex)
            } else {
                index = utf8.index(after: index)
            }
        }
        guard let decoded = sawPercent ? String(raw).removingPercentEncoding : String(raw) else {
            return nil
        }
        guard decoded.unicodeScalars.allSatisfy({ scalar in
            let value = scalar.value
            return value >= 0x20 && value != 0x7F && !(0x80...0x9F).contains(value)
        }) else {
            return nil
        }
        return decoded
    }

    static func asciiHexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x41 + 10
        case 0x61...0x66: byte - 0x61 + 10
        default: nil
        }
    }

    static func matches(_ a: Origin?, _ b: Origin?) -> Bool {
        guard let a, let b else { return false }
        return a == b
    }

    static func matches(_ url: URL, _ server: URL) -> Bool {
        matches(Origin(url), Origin(server))
    }
}

enum HybridNavigation: Equatable {
    static let externalSchemes: Set<String> = ["mailto", "tel", "sms", "facetime"]

    case stay
    /// Another app's: a browser, mail, the phone.
    case outside
    case refuse

    /// What becomes of a request the page or a native element makes.
    static func decide(_ url: URL, server: URL, mainFrame: Bool = true, method: String = "GET") -> HybridNavigation {
        guard mainFrame else { return .stay }
        if url.absoluteString.lowercased() == "about:blank" { return .stay }
        if let origin = Origin(url) {
            if Origin.matches(origin, Origin(server)) { return .stay }
            return method.uppercased() == "GET" ? .outside : .refuse
        }
        return Self.externalSchemes.contains(url.scheme?.lowercased() ?? "") ? .outside : .refuse
    }

    /// How far back to go: to the nearest earlier page that is not a form.
    /// `forms` is whether each earlier page is one, oldest first.
    static func back(over forms: [Bool]) -> Int? {
        forms.lastIndex(of: false)
    }
}
