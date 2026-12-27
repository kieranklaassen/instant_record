import Foundation

/// A server, as far as trust goes: its scheme, host and port.
struct Origin: Equatable, Sendable {
    let scheme: String
    let host: String
    let port: Int

    init?(_ url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            return nil
        }
        let port = url.port
        guard port != 0 else { return nil }
        if port == nil, let portRange = components.rangeOfPort, !portRange.isEmpty {
            return nil
        }
        self.init(scheme: url.scheme ?? "", host: url.host ?? "", port: port ?? 0)
    }

    /// A port of 0 is the scheme's own, as WebKit writes it.
    init?(scheme: String, host: String, port: Int) {
        let scheme = scheme.lowercased()
        guard ["http", "https"].contains(scheme),
              !host.isEmpty,
              !host.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7F || $0.properties.isWhitespace }),
              (0...65535).contains(port)
        else { return nil }
        self.scheme = scheme
        self.host = host.lowercased()
        self.port = port > 0 ? port : scheme == "https" ? 443 : 80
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
