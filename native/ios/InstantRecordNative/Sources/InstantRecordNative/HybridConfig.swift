import Foundation

/// The app's tabs, routes and tint: `config/native.yml`, which the gem serves
/// at `native/config`, so a deploy changes them. Keys this app has no use for
/// are ignored, so that an older app reads a newer file.
public struct HybridConfig: Equatable, Sendable {
    public struct Tab: Equatable, Sendable {
        public let title: String
        public let path: String
        /// An SF Symbol's name.
        public let icon: String
        public let key: String
        /// Whether the tab loads before it is first chosen.
        public let eager: Bool
        /// The Ruby screen that draws the tab, in an app that has it.
        public let screen: String?
        /// The SwiftUI view that draws it, in an app that registered it.
        public let view: String?
    }

    /// An address that opens a native place in an app that has it, and is an
    /// ordinary page in one that does not, and on the web.
    public struct Place: Equatable, Sendable {
        /// "/orders/:id": a word after a colon is a param of the place.
        public let path: String
        public let screen: String?
        public let view: String?
        public let sheet: Bool
        /// An address that stays a page though a later route would take it.
        public var page = false

        private var parts: [String] { HybridConfig.scalarSegments(path).map(String.init) }

        /// The place's route at an address, with the address's own words and
        /// its query as params. A word in the path wins over the query.
        func route(for url: URL) -> Route? {
            guard let params = params(for: url) else { return nil }
            if let screen { return Route(screen, params) }
            return view.map { Route.view($0, params) }
        }

        /// The params of an address that matches, page or place.
        func params(for url: URL) -> [String: String]? {
            let parts = self.parts
            guard HybridConfig.isSafeRoutePath(path),
                  let parsed = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
            let rawPath = parsed.percentEncodedPath.isEmpty ? "/" : parsed.percentEncodedPath
            guard rawPath.hasPrefix("/") else { return nil }
            let words: [Substring]
            if parts.isEmpty {
                guard rawPath == "/" else { return nil }
                words = []
            } else {
                guard rawPath != "/" else { return nil }
                let trimmed = rawPath.hasSuffix("/") ? rawPath.dropLast() : rawPath[...]
                words = trimmed.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                guard words.count == parts.count, !words.contains(where: \.isEmpty) else { return nil }
            }
            var pathParams: [(String, String)] = []
            for (part, word) in zip(parts, words) {
                guard let decoded = word.removingPercentEncoding else { return nil }
                if part.unicodeScalars.first == ":" {
                    pathParams.append((String(part.unicodeScalars.dropFirst()), decoded))
                } else if part != decoded {
                    return nil
                }
            }
            var params = Dictionary((parsed.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { $1 }
            for (name, value) in pathParams {
                params[name] = value
            }
            return params
        }

        /// The same match, for the page script, which must decide at once.
        var pattern: String {
            let parts = self.parts
            guard !parts.isEmpty else { return "^/$" }
            return "^/" + parts.map { $0.unicodeScalars.first == ":" ? "[^/]+" : NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "/") + "/?$"
        }
    }

    public let tabs: [Tab]
    public let routes: [Place]
    public let entryPath: String
    public let tint: (light: UInt32, dark: UInt32)?

    /// The app as one page, for a server with no config.
    static let bare = HybridConfig(tabs: [Tab(title: "Home", path: "/", icon: "house", key: "", eager: false, screen: nil, view: nil)], routes: [], entryPath: "/", tint: nil)

    private init(tabs: [Tab], routes: [Place], entryPath: String, tint: (light: UInt32, dark: UInt32)?) {
        self.tabs = tabs
        self.routes = routes
        self.entryPath = entryPath
        self.tint = tint
    }

    /// Nil for what is not a config with a tab that can be shown, so that an
    /// error's JSON never takes the place of a good copy.
    public init?(json: Data, languages: [String] = Locale.preferredLanguages) {
        guard let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return nil }
        let listed = (object["tabs"] as? [Any] ?? []).compactMap { ($0 as? [String: Any]).flatMap { Self.tab($0, languages) } }
        guard let first = listed.first else { return nil }
        let entry = object["start"] as? String ?? ""
        let routes = (object["routes"] as? [Any] ?? []).compactMap { ($0 as? [String: Any]).flatMap(Self.place) }
        self.init(tabs: listed, routes: routes, entryPath: Self.isSafePath(entry) ? entry : first.path, tint: Self.tint(object["tint"]))
    }

    public static func == (a: HybridConfig, b: HybridConfig) -> Bool {
        a.tabs == b.tabs && a.routes == b.routes && a.entryPath == b.entryPath && a.tint?.light == b.tint?.light && a.tint?.dark == b.tint?.dark
    }

    /// The tab Ruby draws: the first that names the app's first screen.
    func screenTab(root: String?) -> Int? {
        tabs.firstIndex { $0.screen != nil && $0.screen == root }
    }

    /// The routes this app can open. An older app than the config leaves out
    /// those it lacks, and their addresses stay pages.
    func places(screens: Set<String>, views: Screens) -> [Place] {
        routes.filter { $0.page || ($0.screen.map(screens.contains) ?? $0.view.map(views.has) ?? false) }
    }

    private static let asciiCharacters = CharacterSet(charactersIn: Unicode.Scalar(0 as UInt8)...Unicode.Scalar(0x7F as UInt8))

    private static func isAllowedNonASCIIScalar(_ scalar: Unicode.Scalar) -> Bool {
        !(0x80...0x9F).contains(scalar.value) && !scalar.properties.isWhitespace
    }

    static func hasAllowedNonASCII(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { $0.value < 0x80 || isAllowedNonASCIIScalar($0) }
    }

    static func encodeNonASCIIForURI(_ text: String) -> String? {
        guard text.utf8.contains(where: { $0 >= 0x80 }) else { return text }
        guard hasAllowedNonASCII(text) else { return nil }
        return text.addingPercentEncoding(withAllowedCharacters: asciiCharacters)
    }

    static func isSafePath(_ path: String) -> Bool {
        let scalars = path.unicodeScalars
        guard let first = scalars.first, first == "/" else { return false }
        let secondIndex = scalars.index(after: scalars.startIndex)
        if secondIndex < scalars.endIndex, scalars[secondIndex] == "/" { return false }
        return !scalars.contains(where: { $0 == "\\" || $0.value < 33 || $0.value == 127 })
    }

    private static func scalarSegments(_ path: String) -> [String.UnicodeScalarView.SubSequence] {
        path.unicodeScalars.split(separator: "/")
    }

    static func hasSafeSegments(_ path: String) -> Bool {
        guard isSafePath(path) else { return false }
        var previousWasSlash = false
        for scalar in path.unicodeScalars {
            if scalar == "?" || scalar == "#" { return false }
            if scalar == "/" {
                if previousWasSlash { return false }
                previousWasSlash = true
            } else {
                previousWasSlash = false
            }
        }
        return !scalarSegments(path).contains { segment in
            let count = segment.count
            if count == 1 { return segment.first == "." }
            if count == 2 { return segment.allSatisfy { $0 == "." } }
            return false
        }
    }

    static func isSafeRoutePath(_ path: String) -> Bool {
        guard hasSafeSegments(path) else { return false }
        for segment in scalarSegments(path) where segment.first == ":" {
            let name = segment.dropFirst()
            guard !name.isEmpty, !name.contains(":") else { return false }
        }
        return true
    }

    private static func place(_ from: [String: Any]) -> Place? {
        guard let path = from["path"] as? String, Self.isSafeRoutePath(path) else { return nil }
        let screen = from["screen"] as? String, view = from["view"] as? String
        let page = from["page"] as? Bool ?? false
        // One of the three. More is a mistake with no right reading.
        guard [screen != nil, view != nil, page].filter({ $0 }).count == 1 else { return nil }
        return Place(path: path, screen: screen, view: view, sheet: from["sheet"] as? Bool ?? false, page: page)
    }

    private static func tab(_ from: [String: Any], _ languages: [String]) -> Tab? {
        guard let path = from["path"] as? String, Self.isSafePath(path) else { return nil }
        let titles = from["titles"] as? [String: String] ?? [:]
        let title = Self.localizedTitle(from: titles, languages: languages)
        return Tab(title: title ?? from["title"] as? String ?? "", path: path,
                   icon: from["icon"] as? String ?? "circle",
                   key: from["key"] as? String ?? "",
                   eager: from["eager"] as? Bool ?? false, screen: from["screen"] as? String, view: from["view"] as? String)
    }

    private static func localizedTitle(from titles: [String: String], languages: [String]) -> String? {
        guard !titles.isEmpty, !languages.isEmpty else { return nil }
        var normalized: [String: String]?
        for language in languages {
            let subtags = languageSubtags(language)
            for count in stride(from: subtags.count, through: 1, by: -1) {
                let candidate = subtags.prefix(count).joined(separator: "-")
                if let exact = titles[candidate] { return exact }
                if normalized == nil {
                    var table: [String: String] = [:]
                    for (tag, value) in titles.sorted(by: { $0.key < $1.key }) {
                        let key = languageSubtags(tag).joined(separator: "-").lowercased()
                        if !key.isEmpty, table[key] == nil { table[key] = value }
                    }
                    normalized = table
                }
                if let matched = normalized?[candidate.lowercased()] { return matched }
            }
        }
        return nil
    }

    private static func languageSubtags(_ tag: String) -> [Substring] {
        tag.replacingOccurrences(of: "_", with: "-")
            .split(separator: "-", omittingEmptySubsequences: true)
    }

    private static func tint(_ value: Any?) -> (light: UInt32, dark: UInt32)? {
        if let one = value as? String { return hex(one).map { ($0, $0) } }
        guard let pair = value as? [String: String] else { return nil }
        guard let light = hex(pair["light"] ?? pair["dark"] ?? ""), let dark = hex(pair["dark"] ?? pair["light"] ?? "") else { return nil }
        return (light, dark)
    }

    static func hex(_ text: String) -> UInt32? {
        guard text.unicodeScalars.count == 7, text.unicodeScalars.first == "#" else { return nil }
        let digits = text.unicodeScalars.dropFirst()
        guard digits.allSatisfy({
            ($0.value >= 0x30 && $0.value <= 0x39) ||
            ($0.value >= 0x41 && $0.value <= 0x46) ||
            ($0.value >= 0x61 && $0.value <= 0x66)
        }) else { return nil }
        return UInt32(text.dropFirst(), radix: 16)
    }
}

/// The last good config of a server, kept for the next launch and for when
/// the server cannot be reached.
struct HybridConfigStore {
    let server: URL
    /// Where the gem's engine is mounted.
    var mount = "/instant_record"
    let defaults: UserDefaults
    /// Asks for the config: a request in, "status\nbody" out (Transport.exchange).
    let exchange: (String) -> String
    private var key: String { "instant-record-hybrid-config " + server.absoluteString }

    func kept() -> HybridConfig? {
        defaults.data(forKey: key).flatMap { HybridConfig(json: $0) }
    }

    private var configPath: String? {
        let trimmed = mount.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let path = (trimmed.isEmpty ? "" : "/" + trimmed) + "/native/config"
        return HybridConfig.hasSafeSegments(path) ? path : nil
    }

    /// Fetches and validates the server's config without writing to `defaults`.
    func fetchRaw() -> (config: HybridConfig, body: Data)? {
        guard let path = configPath,
              let url = URL(string: path, relativeTo: server)?.absoluteURL,
              Origin.matches(url, server) else { return nil }
        let reply = Reply(exchange("GET \(url.absoluteString)\n"))
        guard reply.status == 200 else { return nil }
        let body = Data(reply.body.utf8)
        guard let config = HybridConfig(json: body) else { return nil }
        return (config, body)
    }

    /// Persists a previously validated config payload to `defaults`.
    func keep(_ body: Data) {
        if defaults.data(forKey: key) != body { defaults.set(body, forKey: key) }
    }

    /// The server's config now. Nil, and nothing kept, unless it is a good one.
    func fetch() -> HybridConfig? {
        guard let fetched = fetchRaw() else { return nil }
        keep(fetched.body)
        return fetched.config
    }
}
