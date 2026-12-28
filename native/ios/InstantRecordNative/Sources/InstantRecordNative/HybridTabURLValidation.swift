import Foundation

struct HybridTabURLValidator: Sendable {
    private enum ResolvedURL: Equatable, Sendable {
        case http(Origin)
        case local
        case external
    }

    let server: URL
    let serverOrigin: Origin?
    let allowsLocal: Bool

    init(server: URL, serverOrigin: Origin? = nil, allowsLocal: Bool = false) {
        self.server = server
        self.serverOrigin = serverOrigin ?? Origin(server)
        self.allowsLocal = allowsLocal
    }

    func resolve(_ href: String, webURL: URL? = nil) -> URL? {
        resolveValidated(href, base: { validatedOwnedWebURL(webURL)?.url ?? server })?.url
    }

    func matchesCurrentWebURL(_ rawURL: String, webURL: URL?) -> Bool {
        guard let webURL, !rawURL.isEmpty, isOwnedPageURL(webURL) else { return false }
        let currentURL = webURL.absoluteString
        if rawURL == currentURL { return true }
        guard let normalized = normalizedCurrentPageURL(rawURL) else { return false }
        return normalized.absoluteString == currentURL
    }

    func shareableURL(_ address: String, webURL: URL? = nil) -> URL? {
        guard let resolved = resolveValidated(address, base: { validatedOwnedWebURL(webURL)?.url ?? server }) else {
            return nil
        }
        return shareableURL(resolved.url, kind: resolved.kind)
    }

    func sharedURL(_ address: String?, webURL: URL? = nil) -> URL {
        var cachedWeb: ((url: URL, kind: ResolvedURL)?)?
        func validatedWeb() -> (url: URL, kind: ResolvedURL)? {
            if let cachedWeb { return cachedWeb }
            let resolved = validatedOwnedWebURL(webURL)
            cachedWeb = .some(resolved)
            return resolved
        }

        if let address,
           let resolved = resolveValidated(address, base: { validatedWeb()?.url ?? server }),
           let shared = shareableURL(resolved.url, kind: resolved.kind) {
            return shared
        }
        if let current = validatedWeb(),
           let shared = shareableURL(current.url, kind: current.kind) {
            return shared
        }
        return server
    }

    private static let hexDigits: [UInt8] = Array("0123456789ABCDEF".utf8)

    private static func afterDoubleSlash(_ text: Substring) -> Substring? {
        let utf8 = text.utf8
        let first = utf8.startIndex
        guard first < utf8.endIndex, utf8[first] == 0x2F else { return nil }
        let second = utf8.index(after: first)
        guard second < utf8.endIndex, utf8[second] == 0x2F else { return nil }
        return text[utf8.index(after: second)...]
    }

    private static func isASCIIAlpha(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    private static func scanValidatedAddress(_ text: Substring) -> Bool {
        let utf8 = text.utf8
        var index = utf8.startIndex
        var sawPercent = false
        var sawNonASCII = false
        while index < utf8.endIndex {
            let byte = utf8[index]
            if byte < 0x20 || byte == 0x7F || byte == 0x5C { return false }
            if byte >= 0x80 {
                sawNonASCII = true
                index = utf8.index(after: index)
            } else if byte == 0x25 {
                let hi = utf8.index(after: index)
                guard hi < utf8.endIndex else { return false }
                let lo = utf8.index(after: hi)
                guard lo < utf8.endIndex,
                      let high = Origin.asciiHexValue(utf8[hi]),
                      let low = Origin.asciiHexValue(utf8[lo]) else { return false }
                let decodedByte = (high << 4) | low
                if (decodedByte < 0x20 && decodedByte != 0x09 && decodedByte != 0x0A && decodedByte != 0x0D)
                    || decodedByte == 0x7F {
                    return false
                }
                sawPercent = true
                index = utf8.index(after: lo)
            } else {
                index = utf8.index(after: index)
            }
        }
        if sawPercent {
            guard let decoded = String(text).removingPercentEncoding,
                  HybridConfig.hasAllowedNonASCII(decoded) else { return false }
        } else if sawNonASCII {
            guard HybridConfig.hasAllowedNonASCII(String(text)) else { return false }
        }
        return true
    }

    private enum NonAuthorityPart {
        case path
        case query
        case fragment
    }

    private enum NonAuthorityEncodingMode {
        case strict
        case currentPage(encodeBackslashInPath: Bool)

        func encodesBackslash(in part: NonAuthorityPart) -> Bool {
            switch self {
            case .strict:
                return false
            case .currentPage(let encodeBackslashInPath):
                return part != .path || encodeBackslashInPath
            }
        }
    }

    private static func needsNonAuthorityEncoding(
        _ byte: UInt8,
        in part: NonAuthorityPart,
        mode: NonAuthorityEncodingMode
    ) -> Bool {
        if byte >= 0x80 || byte == 0x20 || byte == 0x5B || byte == 0x5D || byte == 0x7C {
            return true
        }
        if byte == 0x5C {
            return mode.encodesBackslash(in: part)
        }
        switch part {
        case .path:
            return false
        case .query:
            return byte == 0x5E || byte == 0x60 || byte == 0x7B || byte == 0x7D
        case .fragment:
            if byte == 0x5E || byte == 0x7B || byte == 0x7D {
                return true
            }
            if case .currentPage = mode {
                return byte == 0x23
            }
            return false
        }
    }

    private static func encodeNonAuthorityComponent(
        _ text: Substring,
        mode: NonAuthorityEncodingMode
    ) -> String? {
        let utf8 = text.utf8
        var part: NonAuthorityPart = .path
        var bytes: [UInt8]?
        var index = utf8.startIndex

        func appendPercentEncoded(_ byte: UInt8, at prefixEnd: Substring.UTF8View.Index) {
            if bytes == nil {
                var buffer: [UInt8] = []
                buffer.reserveCapacity(utf8.count + 6)
                buffer.append(contentsOf: utf8[..<prefixEnd])
                bytes = buffer
            }
            bytes?.append(0x25)
            bytes?.append(hexDigits[Int(byte >> 4)])
            bytes?.append(hexDigits[Int(byte & 0x0F)])
        }

        while index < utf8.endIndex {
            let byte = utf8[index]
            if byte < 0x20 || byte == 0x7F {
                return nil
            }
            if case .currentPage = mode, byte == 0x25 {
                let hi = utf8.index(after: index)
                if hi < utf8.endIndex {
                    let lo = utf8.index(after: hi)
                    if lo < utf8.endIndex,
                       Origin.asciiHexValue(utf8[hi]) != nil,
                       Origin.asciiHexValue(utf8[lo]) != nil {
                        bytes?.append(0x25)
                        bytes?.append(utf8[hi])
                        bytes?.append(utf8[lo])
                        index = utf8.index(after: lo)
                        continue
                    }
                }
                appendPercentEncoded(0x25, at: index)
                index = hi
                continue
            }
            if part == .path && byte == 0x3F {
                part = .query
                bytes?.append(byte)
            } else if part != .fragment && byte == 0x23 {
                part = .fragment
                bytes?.append(byte)
            } else if byte == 0x5C && !mode.encodesBackslash(in: part) {
                return nil
            } else if needsNonAuthorityEncoding(byte, in: part, mode: mode) {
                appendPercentEncoded(byte, at: index)
            } else {
                bytes?.append(byte)
            }
            index = utf8.index(after: index)
        }
        guard let bytes else { return String(text) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func explicitSchemePrefix(in text: Substring) -> (scheme: String, rawScheme: Substring, remainder: Substring)? {
        let utf8 = text.utf8
        guard let first = utf8.first, isASCIIAlpha(first) else { return nil }
        var index = utf8.index(after: utf8.startIndex)
        while index < utf8.endIndex {
            let byte = utf8[index]
            if byte == 0x3A {
                let rawScheme = text[..<index]
                let scheme = String(rawScheme).lowercased()
                let afterColon = utf8.index(after: index)
                return (scheme, rawScheme, text[afterColon...])
            }
            guard isASCIIAlpha(byte) || (byte >= 0x30 && byte <= 0x39) || byte == 0x2B || byte == 0x2D || byte == 0x2E else {
                return nil
            }
            index = utf8.index(after: index)
        }
        return nil
    }

    private static func splitAuthority(_ afterDoubleSlash: Substring) -> (authority: Substring, suffix: Substring) {
        let utf8 = afterDoubleSlash.utf8
        let split = utf8.firstIndex(where: { $0 == 0x2F || $0 == 0x3F || $0 == 0x23 }) ?? utf8.endIndex
        return (afterDoubleSlash[..<split], afterDoubleSlash[split...])
    }

    private static func encodeIDNHost(_ rawHost: Substring) -> String? {
        guard !rawHost.isEmpty,
              let components = URLComponents(string: "https://\(rawHost)", encodingInvalidCharacters: true),
              components.percentEncodedUser == nil,
              components.rangeOfUser == nil,
              components.percentEncodedPassword == nil,
              components.rangeOfPassword == nil,
              components.port == nil,
              components.rangeOfPort == nil,
              components.percentEncodedPath.isEmpty,
              components.percentEncodedQuery == nil,
              components.percentEncodedFragment == nil,
              let encodedHost = components.encodedHost,
              !encodedHost.isEmpty,
              !encodedHost.contains("%"),
              encodedHost.utf8.allSatisfy({ $0 < 0x80 })
        else { return nil }
        return encodedHost
    }

    private static func prepareAuthority(_ rawAuthority: Substring, allowIDN: Bool) -> String? {
        let utf8 = rawAuthority.utf8
        guard !utf8.isEmpty else { return nil }
        var sawNonASCII = false
        var colonIndex: Substring.UTF8View.Index?
        var sawSecondColon = false
        var sawBracket = false
        var index = utf8.startIndex
        while index < utf8.endIndex {
            let byte = utf8[index]
            if byte == 0x25 || byte == 0x40 || byte == 0x20 { return nil }
            if byte >= 0x80 {
                sawNonASCII = true
            } else if byte == 0x3A {
                if colonIndex == nil { colonIndex = index } else { sawSecondColon = true }
            } else if byte == 0x5B || byte == 0x5D {
                sawBracket = true
            }
            index = utf8.index(after: index)
        }
        guard sawNonASCII else { return String(rawAuthority) }
        guard allowIDN, !sawBracket, !sawSecondColon else { return nil }
        let rawHost = colonIndex.map { rawAuthority[..<$0] } ?? rawAuthority
        let portSuffix = colonIndex.map { rawAuthority[$0...] } ?? Substring()
        guard let encodedHost = encodeIDNHost(rawHost) else { return nil }
        return "\(encodedHost)\(portSuffix)"
    }

    private static func isValidFaceTimeAuthority(_ authority: Substring) -> Bool {
        guard !authority.isEmpty else { return false }
        let utf8 = authority.utf8
        var atIndex: Substring.UTF8View.Index?
        var index = utf8.startIndex
        while index < utf8.endIndex {
            let byte = utf8[index]
            switch byte {
            case 0x20, 0x23, 0x25, 0x2F, 0x3A, 0x3F, 0x5B, 0x5C, 0x5D:
                return false
            case 0x40:
                if atIndex != nil { return false }
                atIndex = index
            default:
                if byte < 0x20 || byte >= 0x7F { return false }
            }
            index = utf8.index(after: index)
        }
        if let atIndex {
            let afterAt = utf8.index(after: atIndex)
            return atIndex > utf8.startIndex && afterAt < utf8.endIndex
        }
        return true
    }

    private static func hasVisibleExternalPayload(_ text: String?) -> Bool {
        guard let text else { return false }
        return text.unicodeScalars.contains { scalar in
            scalar.value > 0x20
                && scalar.value != 0x7F
                && !(0x80...0x9F).contains(scalar.value)
                && !scalar.properties.isWhitespace
        }
    }

    /// Prepares a trimmed address for strict RFC 3986 parsing (`encodingInvalidCharacters: false`).
    ///
    /// We intentionally avoid falling back to Foundation's permissive `URL(string:relativeTo:)`,
    /// which double-encodes existing `%HH` escapes whenever spaces, brackets, or IDN hosts are
    /// also present and leniently rewrites malformed URLs (such as double `#` fragments or raw
    /// `<`, `>`, `"`, or path `{`, `}`, `` ` ``, `^` characters). Instead, only well-defined valid
    /// cases are encoded before strict parsing:
    /// 1. Non-ASCII IDN hosts in `http`, `https`, and scheme-relative `//` authorities (punycode-encoded in isolation).
    /// 2. Validated non-ASCII bytes, ASCII spaces (`0x20`), square brackets (`[` / `]`), and `|` in non-authority components.
    /// 3. Additional WHATWG URL characters left unencoded by WebKit per component: `{`, `}`, `^`, `` ` `` in query, and `{`, `}`, `^` in fragment.
    private static func prepareStrictCandidate(
        _ trimmed: Substring,
        base: () -> URL
    ) -> (candidate: String, resolvedBase: URL?)? {
        guard scanValidatedAddress(trimmed) else { return nil }

        guard let explicit = explicitSchemePrefix(in: trimmed) else {
            let resolvedBase = base()
            if let afterSlashes = afterDoubleSlash(trimmed) {
                let (rawAuthority, suffix) = splitAuthority(afterSlashes)
                let allowIDN = resolvedBase.scheme?.lowercased() != LocalPages.scheme
                guard let authority = prepareAuthority(rawAuthority, allowIDN: allowIDN),
                      let encodedSuffix = encodeNonAuthorityComponent(suffix, mode: .strict)
                else { return nil }
                return ("//\(authority)\(encodedSuffix)", resolvedBase)
            }
            guard let encoded = encodeNonAuthorityComponent(trimmed, mode: .strict) else { return nil }
            return (encoded, resolvedBase)
        }

        if explicit.scheme == "http" || explicit.scheme == "https" || explicit.scheme == LocalPages.scheme {
            guard let afterSlashes = afterDoubleSlash(explicit.remainder) else { return nil }
            let (rawAuthority, suffix) = splitAuthority(afterSlashes)
            let allowIDN = explicit.scheme != LocalPages.scheme
            guard let authority = prepareAuthority(rawAuthority, allowIDN: allowIDN),
                  let encodedSuffix = encodeNonAuthorityComponent(suffix, mode: .strict)
            else { return nil }
            return ("\(explicit.rawScheme)://\(authority)\(encodedSuffix)", nil)
        }
        if explicit.scheme == "facetime" {
            if let authority = afterDoubleSlash(explicit.remainder) {
                guard isValidFaceTimeAuthority(authority) else { return nil }
                return (String(trimmed), nil)
            }
            guard !explicit.remainder.isEmpty,
                  let encodedRemainder = encodeNonAuthorityComponent(explicit.remainder, mode: .strict)
            else { return nil }
            return ("\(explicit.rawScheme):\(encodedRemainder)", nil)
        }
        if HybridNavigation.externalSchemes.contains(explicit.scheme) {
            guard !explicit.remainder.isEmpty,
                  afterDoubleSlash(explicit.remainder) == nil,
                  let encodedRemainder = encodeNonAuthorityComponent(explicit.remainder, mode: .strict)
            else { return nil }
            return ("\(explicit.rawScheme):\(encodedRemainder)", nil)
        }
        return nil
    }

    private func isOwnedPageURL(_ url: URL) -> Bool {
        if url.scheme == LocalPages.scheme {
            return allowsLocal && LocalPages.isAppURL(url)
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.percentEncodedUser == nil,
              components.rangeOfUser == nil,
              components.percentEncodedPassword == nil,
              components.rangeOfPassword == nil,
              let origin = Origin(url, components: components) else {
            return false
        }
        return Origin.matches(origin, serverOrigin)
    }

    private func validatedOwnedWebURL(_ webURL: URL?) -> (url: URL, kind: ResolvedURL)? {
        guard let webURL, let kind = validateResolvedURL(webURL) else { return nil }
        switch kind {
        case .http(let origin):
            return Origin.matches(origin, serverOrigin) ? (webURL, kind) : nil
        case .local:
            return (webURL, kind)
        case .external:
            return nil
        }
    }

    private func validateResolvedURL(_ url: URL) -> ResolvedURL? {
        let absoluteString = url.absoluteString
        guard let rawScheme = url.scheme,
              Self.scanValidatedAddress(absoluteString[...]) else { return nil }
        let scheme = rawScheme.lowercased()
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.percentEncodedPassword == nil,
              components.rangeOfPassword == nil else { return nil }
        if scheme == "facetime", components.percentEncodedHost != nil || components.rangeOfHost != nil {
            guard let explicit = Self.explicitSchemePrefix(in: absoluteString[...]),
                  explicit.scheme == scheme,
                  let authority = Self.afterDoubleSlash(explicit.remainder),
                  Self.isValidFaceTimeAuthority(authority) else { return nil }
            if components.percentEncodedUser != nil || components.rangeOfUser != nil {
                guard let user = components.percentEncodedUser, !user.isEmpty else { return nil }
            }
            guard let host = components.percentEncodedHost,
                  !host.isEmpty,
                  components.port == nil,
                  components.rangeOfPort == nil,
                  components.percentEncodedPath.isEmpty,
                  components.percentEncodedQuery == nil,
                  components.percentEncodedFragment == nil else { return nil }
            return .external
        }
        guard components.percentEncodedUser == nil,
              components.rangeOfUser == nil else { return nil }
        if scheme == "http" || scheme == "https" {
            return Origin(url, components: components).map(ResolvedURL.http)
        }
        if scheme == LocalPages.scheme {
            return allowsLocal && LocalPages.isAppURL(url) ? .local : nil
        }
        if HybridNavigation.externalSchemes.contains(scheme) {
            guard components.percentEncodedHost == nil,
                  components.rangeOfHost == nil else { return nil }
            let hasPath = Self.hasVisibleExternalPayload(components.path)
            let hasQuery = Self.hasVisibleExternalPayload(components.query)
            return (hasPath || hasQuery) ? .external : nil
        }
        return nil
    }

    private func normalizedCurrentPageURL(_ rawURL: String) -> URL? {
        let candidate = rawURL[...]
        guard !rawURL.isEmpty,
              URL.trimASCIIEdgeWhitespace(rawURL).utf8.count == rawURL.utf8.count,
              let explicit = Self.explicitSchemePrefix(in: candidate),
              explicit.scheme == "http" || explicit.scheme == "https" || (allowsLocal && explicit.scheme == LocalPages.scheme),
              let afterSlashes = Self.afterDoubleSlash(explicit.remainder)
        else { return nil }
        let (rawAuthority, suffix) = Self.splitAuthority(afterSlashes)
        let isLocal = explicit.scheme == LocalPages.scheme
        guard rawAuthority.utf8.allSatisfy({ $0 >= 0x20 && $0 != 0x7F && $0 != 0x5C }),
              let authority = Self.prepareAuthority(rawAuthority, allowIDN: !isLocal),
              let encodedSuffix = Self.encodeNonAuthorityComponent(
                  suffix,
                  mode: .currentPage(encodeBackslashInPath: isLocal)
              )
        else { return nil }
        let prepared = "\(explicit.rawScheme)://\(authority)\(encodedSuffix)"
        guard URL(string: prepared, encodingInvalidCharacters: false) != nil,
              let components = URLComponents(string: prepared, encodingInvalidCharacters: false),
              !(components.encodedHost?.contains("%") ?? false)
        else { return nil }
        return components.url?.absoluteURL
    }

    private func resolveValidated(_ href: String, base: () -> URL) -> (url: URL, kind: ResolvedURL)? {
        let trimmed = URL.trimASCIIEdgeWhitespace(href)
        guard !trimmed.isEmpty,
              let prepared = Self.prepareStrictCandidate(trimmed, base: base),
              URL(string: prepared.candidate, encodingInvalidCharacters: false) != nil,
              let components = URLComponents(string: prepared.candidate, encodingInvalidCharacters: false),
              !(components.encodedHost?.contains("%") ?? false),
              let resolved = components.url(relativeTo: prepared.resolvedBase)?.absoluteURL,
              let kind = validateResolvedURL(resolved)
        else { return nil }
        return (resolved, kind)
    }

    private func shareableURL(_ url: URL, kind: ResolvedURL) -> URL? {
        switch kind {
        case .http(let origin):
            return Origin.matches(origin, serverOrigin) ? url : nil
        case .local:
            guard serverOrigin != nil else { return nil }
            let shared = LocalPages.remote(url, server: server)
            return Origin.matches(Origin(shared), serverOrigin) ? shared : nil
        case .external:
            return nil
        }
    }
}
