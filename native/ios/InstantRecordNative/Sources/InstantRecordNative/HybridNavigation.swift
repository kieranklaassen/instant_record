import Foundation

/// A server, as far as trust goes: its scheme, host and port.
struct Origin: Equatable, Sendable {
    let scheme: String
    let host: String
    let port: Int

    init?(_ url: URL) {
        guard let rawScheme = url.scheme else { return nil }
        let scheme = rawScheme.lowercased()
        guard ["http", "https"].contains(scheme),
              let rawHost = url.host, !rawHost.isEmpty
        else { return nil }
        let rawPort = url.port
        guard rawPort != 0 else { return nil }
        let port = rawPort ?? 0
        guard (0...65535).contains(port),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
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

    static func validatedComponents(for address: String) -> (url: URL, components: URLComponents, origin: Origin, encodedHost: String)? {
        guard HTTPHeader.isAddress(address),
              let components = URLComponents(string: address, encodingInvalidCharacters: false),
              components.percentEncodedUser == nil,
              components.percentEncodedPassword == nil,
              components.percentEncodedQuery == nil,
              components.percentEncodedFragment == nil,
              let encodedHost = components.encodedHost,
              !encodedHost.isEmpty,
              !encodedHost.contains("%"),
              let url = URL(string: address, encodingInvalidCharacters: false),
              let origin = Origin(url)
        else { return nil }
        return (url, components, origin, encodedHost)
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
        return ["mailto", "tel", "sms", "facetime"].contains(url.scheme?.lowercased() ?? "") ? .outside : .refuse
    }

    /// How far back to go: to the nearest earlier page that is not a form.
    /// `forms` is whether each earlier page is one, oldest first.
    static func back(over forms: [Bool]) -> Int? {
        forms.lastIndex(of: false)
    }
}
