import Foundation

/// A Route as a URL of the app's own scheme, which is all a widget can open:
///
///     com.example.shop://open?to=product&p.id=7
///     com.example.shop://open?to=page:/orders/1
///
/// Any app and any web page can open such a URL, so what it names is checked:
/// a link opens a place and never performs an action, and only a place this
/// app lets links open. The screen hears of it as `perform("open", ...)` with
/// "from" => "link", and should change nothing then.
enum DeepLink {
    static func url(_ route: Route, scheme: String) -> URL? {
        guard !route.screen.isEmpty, isValidScheme(scheme) else { return nil }
        // A page's address is all there is to it.
        let params = route.pagePath == nil ? route.params : [:]
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = "open"
        // A "+" is written as itself by URLComponents, and is read back so.
        parts.queryItems = [URLQueryItem(name: "to", value: route.screen)] +
            params.sorted { $0.key < $1.key }.map { URLQueryItem(name: "p." + $0.key, value: $0.value) }
        return parts.url
    }

    /// The route a URL names, or nil unless every part of it is as written above.
    /// - opens: what a link may open (Widgets.opens).
    /// - server: where pages come from, if the app has any.
    static func route(_ url: URL, scheme: String, opens: Set<String>, views: Screens, server: URL?) -> Route? {
        let raw = url.absoluteString
        guard url.baseURL == nil,
              raw.utf8.count <= 2048,
              isValidScheme(scheme),
              hasStrictOpenPrefix(raw, scheme: scheme),
              let parts = URLComponents(string: raw, encodingInvalidCharacters: false),
              parts.scheme?.lowercased() == scheme.lowercased(),
              parts.percentEncodedHost?.lowercased() == "open",
              parts.percentEncodedUser == nil,
              parts.percentEncodedPassword == nil,
              parts.port == nil,
              parts.rangeOfPort == nil,
              parts.percentEncodedFragment == nil,
              ["", "/"].contains(parts.percentEncodedPath),
              let items = parts.percentEncodedQueryItems else { return nil }
        var to: String?
        var params: [String: String] = [:]
        for item in items {
            guard let name = decodePercentEncoded(item.name) else { return nil }
            let value: String
            if let rawValue = item.value {
                guard let decoded = decodePercentEncoded(rawValue) else { return nil }
                value = decoded
            } else {
                value = ""
            }
            if name == "to", to == nil {
                to = value
            } else if name.hasPrefix("p."), name.utf8.count > 2, params.count < 20 {
                let key = String(name.dropFirst(2))
                guard params.updateValue(value, forKey: key) == nil else { return nil }
            } else {
                return nil
            }
        }
        guard let to, !to.isEmpty else { return nil }
        let route = Route(to, params)
        if let name = route.viewName { return !name.isEmpty && opens.contains(to) && views.has(name) ? route : nil }
        if let path = route.pagePath { return params.isEmpty && server != nil && listed(path, opens) && owns(path, server) ? route : nil }
        return opens.contains(to) ? route : nil
    }

    /// Whether `path` is one of those listed, or under it.
    private static func listed(_ path: String, _ opens: Set<String>) -> Bool {
        let splitIndex = path.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? path.endIndex
        let cleanPath = String(path[..<splitIndex])
        guard isSafeListedPath(cleanPath),
              !containsBlockedPercentEscape(path[splitIndex...].utf8, includePathSeparators: false) else { return false }
        return opens.contains { allowed in
            guard let base = Route(allowed).pagePath, isSafeListedPath(base) else { return false }
            return cleanPath == base || cleanPath.hasPrefix(base.hasSuffix("/") ? base : base + "/")
        }
    }

    /// Whether `path` is an address of the server's own and nothing else.
    private static func owns(_ path: String, _ server: URL?) -> Bool {
        guard let server, HybridConfig.isSafePath(path),
              let encodedPath = HybridConfig.encodeNonASCIIForURI(path),
              URL(string: encodedPath, encodingInvalidCharacters: false) != nil,
              let relative = URLComponents(string: encodedPath, encodingInvalidCharacters: false),
              relative.scheme == nil,
              relative.percentEncodedHost == nil,
              relative.percentEncodedUser == nil,
              relative.percentEncodedPassword == nil,
              relative.rangeOfPort == nil,
              let url = relative.url(relativeTo: server)?.absoluteURL,
              let parsed = URLComponents(url: url, resolvingAgainstBaseURL: true),
              parsed.percentEncodedUser == nil,
              parsed.percentEncodedPassword == nil,
              !parsed.percentEncodedPath.hasPrefix("//"),
              !url.path.hasPrefix("//"),
              let decodedPath = decodePercentEncoded(parsed.percentEncodedPath),
              HybridConfig.hasAllowedNonASCII(decodedPath),
              parsed.percentEncodedQuery.map({ decodePercentEncoded($0).map(HybridConfig.hasAllowedNonASCII) ?? false }) ?? true,
              parsed.percentEncodedFragment.map({ decodePercentEncoded($0).map(HybridConfig.hasAllowedNonASCII) ?? false }) ?? true else { return false }
        return Origin.matches(url, server)
    }

    private static func isSafeListedPath(_ path: String) -> Bool {
        HybridConfig.hasSafeSegments(path) && !containsBlockedPercentEscape(path[...].utf8, includePathSeparators: true)
    }

    private static func isValidScheme(_ scheme: String) -> Bool {
        let bytes = scheme.utf8
        guard let first = bytes.first, isASCIIAlpha(first) else { return false }
        return bytes.dropFirst().allSatisfy {
            isASCIIAlpha($0) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2B || $0 == 0x2D || $0 == 0x2E
        }
    }

    private static func hasStrictOpenPrefix(_ absoluteString: String, scheme: String) -> Bool {
        let raw = absoluteString.utf8
        let schemeBytes = scheme.utf8
        let hostAndDelim = "://open".utf8
        guard raw.count > schemeBytes.count + hostAndDelim.count else { return false }
        var index = raw.startIndex
        for expected in schemeBytes {
            guard asciiLower(raw[index]) == asciiLower(expected) else { return false }
            index = raw.index(after: index)
        }
        for expected in hostAndDelim {
            guard asciiLower(raw[index]) == expected else { return false }
            index = raw.index(after: index)
        }
        if raw[index] == 0x3F { return true }
        if raw[index] == 0x2F {
            let next = raw.index(after: index)
            return next < raw.endIndex && raw[next] == 0x3F
        }
        return false
    }

    private static func asciiLower(_ byte: UInt8) -> UInt8 {
        (byte >= 0x41 && byte <= 0x5A) ? byte + 32 : byte
    }

    private static func isASCIIAlpha(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    private static func asciiHexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x41 + 10
        case 0x61...0x66: byte - 0x61 + 10
        default: nil
        }
    }

    private static func percentEncodedByte(in utf8: Substring.UTF8View, at index: Substring.UTF8View.Index) -> (byte: UInt8, next: Substring.UTF8View.Index)? {
        let hiIndex = utf8.index(after: index)
        guard hiIndex < utf8.endIndex else { return nil }
        let loIndex = utf8.index(after: hiIndex)
        guard loIndex < utf8.endIndex,
              let hi = asciiHexValue(utf8[hiIndex]),
              let lo = asciiHexValue(utf8[loIndex]) else { return nil }
        return ((hi << 4) | lo, utf8.index(after: loIndex))
    }

    private static func decodePercentEncoded(_ raw: String) -> String? {
        let utf8 = raw[...].utf8
        var index = utf8.startIndex
        var sawPercent = false
        while index < utf8.endIndex {
            if utf8[index] == 0x25 {
                guard let (_, next) = percentEncodedByte(in: utf8, at: index) else { return nil }
                sawPercent = true
                index = next
            } else {
                index = utf8.index(after: index)
            }
        }
        return sawPercent ? raw.removingPercentEncoding : raw
    }

    private static func containsBlockedPercentEscape(_ utf8: Substring.UTF8View, includePathSeparators: Bool) -> Bool {
        var index = utf8.startIndex
        while index < utf8.endIndex {
            if utf8[index] == 0x25, let (byte, next) = percentEncodedByte(in: utf8, at: index) {
                if byte < 0x20 || byte == 0x7F || (includePathSeparators && (byte == 0x2E || byte == 0x2F || byte == 0x5C)) {
                    return true
                }
                index = next
            } else {
                index = utf8.index(after: index)
            }
        }
        return false
    }
}
