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
        guard !route.screen.isEmpty, !scheme.isEmpty else { return nil }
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
        guard url.absoluteString.utf8.count <= 2048, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              !scheme.isEmpty, parts.scheme?.lowercased() == scheme.lowercased(), parts.host == "open",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil, ["", "/"].contains(parts.path) else { return nil }
        var to: String?
        var params: [String: String] = [:]
        for item in parts.queryItems ?? [] {
            let value = item.value ?? ""
            if item.name == "to", to == nil {
                to = value
            } else if item.name.hasPrefix("p."), item.name.count > 2, params[String(item.name.dropFirst(2))] == nil, params.count < 20 {
                params[String(item.name.dropFirst(2))] = value
            } else {
                return nil
            }
        }
        guard let to else { return nil }
        let route = Route(to, params)
        if let name = route.viewName { return opens.contains(to) && views.has(name) ? route : nil }
        if let path = route.pagePath { return params.isEmpty && owns(path, server) && listed(path, opens) ? route : nil }
        return opens.contains(to) ? route : nil
    }

    /// Whether `path` is one of those listed, or under it.
    private static func listed(_ path: String, _ opens: Set<String>) -> Bool {
        let path = String(path.prefix { $0 != "?" && $0 != "#" })
        // One that climbs is under nothing.
        guard !path.lowercased().contains("%2e"), !path.split(separator: "/").contains("..") else { return false }
        return opens.contains { allowed in
            guard allowed.hasPrefix("page:") else { return false }
            let base = String(allowed.dropFirst(5))
            return path == base || path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
        }
    }

    /// Whether `path` is an address of the server's own and nothing else.
    private static func owns(_ path: String, _ server: URL?) -> Bool {
        guard let server, path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("\\"),
              !path.unicodeScalars.contains(where: { $0.value < 33 || $0.value == 127 }),
              let url = URL(string: path, relativeTo: server)?.absoluteURL, let origin = Origin(url) else { return false }
        return origin == Origin(server) && url.user == nil && !url.path.hasPrefix("//")
    }
}
