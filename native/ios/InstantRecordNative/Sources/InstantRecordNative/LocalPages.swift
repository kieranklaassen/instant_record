import Foundation
import WebKit

/// Pages the app's own Rails renders, on the device: the compiled library's
/// router, controllers and views, over the same SQLite file its Ruby screens
/// read. They need no network, and a form's write is queued and synced like
/// any other.
///
/// A web view asks for `instant-record://app/orders`. What the library has no
/// route for goes to the server, and what a page links beside (its scripts
/// and styles) comes from the app's bundle, or from the server once and then
/// from a copy.
@MainActor
final class LocalPages: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "instant-record"
    nonisolated static let root = URL(string: "instant-record://app/")!

    private enum LenderStorage {
        case app
        case explicit(DatabaseLender?)
    }

    private(set) weak var app: AppHost?
    let mount: String
    let prepare: (inout URLRequest) -> Void
    /// A release taken over the air, whose pages are drawn in the library's place.
    private(set) var release: (folder: URL, list: Releases.List)?
    private(set) var before: URL?
    /// Whether the release uses the phone's database, and not one of its own.
    private(set) var shares = false
    private var lenderStorage: LenderStorage = .app
    /// Lends that database to the release's pages, and to those of one before.
    var lender: DatabaseLender? {
        get {
            switch lenderStorage {
            case .app: app?.lender
            case .explicit(let lender): lender
            }
        }
        set {
            lenderStorage = .explicit(newValue)
        }
    }
    var proxies: [ObjectIdentifier: ServerStream] { active.proxies }
    let server: URL
    let bundled: URL?
    let assetCache: AssetDiskCache
    let session: URLSession
    private(set) var cookies: [String: String] = [:]
    private(set) var cacheEpoch = 0
    private var routesEpoch = 0
    var running: [ObjectIdentifier: WKURLSchemeTask] = [:]
    let active = CancellationBag()
    var schemeTasks: [ObjectIdentifier: (token: UUID, task: Task<Void, Never>)] { active.schemeTasks }
    private(set) var routes: [LocalRoute] = []
    /// Where a page is sent that this app does not draw.
    nonisolated static let elsewhere = "X-Instant-Record-Location"
    /// Which database a page that shares one asks for.
    nonisolated static let database = "X-Instant-Record-Database"

    nonisolated static let defaultAssetSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    init(app: AppHost?, server: URL, mount: String = "/instant_record", prepare: @escaping (inout URLRequest) -> Void = { _ in }, bundled: URL? = Bundle.main.url(forResource: "Pages", withExtension: nil),
         copies: URL = URL.cachesDirectory.appending(path: "instant-record-pages"), session: URLSession? = nil) {
        self.app = app
        self.mount = Self.normalizeMount(mount)
        self.prepare = prepare
        self.server = server
        self.bundled = bundled
        self.assetCache = AssetDiskCache.shared(for: copies)
        self.session = session ?? Self.defaultAssetSession
    }

    deinit {
        active.cancelAll()
    }

    nonisolated static func normalizeMount(_ mount: String) -> String {
        let trimmed = mount.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmed.isEmpty ? "" : "/" + trimmed
    }

    private nonisolated static func hasAppAuthority(_ url: URL, schemes: Set<String>, caseSensitive: Bool) -> Bool {
        let resolved = url.absoluteURL
        guard let rawScheme = resolved.scheme,
              let rawHost = resolved.host,
              resolved.port == nil,
              resolved.user == nil,
              resolved.password == nil,
              let parts = URLComponents(url: resolved, resolvingAgainstBaseURL: true),
              let rawPartsScheme = parts.scheme,
              let encodedHost = parts.encodedHost,
              parts.percentEncodedUser == nil,
              parts.percentEncodedPassword == nil,
              parts.port == nil,
              parts.rangeOfPort == nil else {
            return false
        }
        let matchedScheme = caseSensitive ? rawScheme : rawScheme.lowercased()
        let partsScheme = caseSensitive ? rawPartsScheme : rawPartsScheme.lowercased()
        let matchedHost = caseSensitive ? rawHost : rawHost.lowercased()
        let matchedEncodedHost = caseSensitive ? encodedHost : encodedHost.lowercased()
        guard schemes.contains(matchedScheme),
              partsScheme == matchedScheme,
              matchedHost == "app",
              matchedEncodedHost == "app" else {
            return false
        }
        // Foundation may leave port and rangeOfPort nil for an empty port (`<scheme>://app:/...`),
        // so confirm the authority ends right after `<scheme>://app`.
        let prefix = "\(matchedScheme)://app"
        let raw = resolved.absoluteString
        let matchesPrefix = caseSensitive ? raw.hasPrefix(prefix) : raw.prefix(prefix.count).lowercased() == prefix
        guard matchesPrefix else { return false }
        guard let next = raw.dropFirst(prefix.count).first else { return true }
        return next == "/" || next == "?" || next == "#"
    }

    nonisolated static func isAppURL(_ url: URL) -> Bool {
        hasAppAuthority(url, schemes: [scheme], caseSensitive: true)
    }

    nonisolated static func isSyntheticAppOrigin(_ url: URL) -> Bool {
        hasAppAuthority(url, schemes: ["http", "https"], caseSensitive: false)
    }

    private nonisolated static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x41 + 10
        case 0x61...0x66: byte - 0x61 + 10
        default: nil
        }
    }

    nonisolated static func isValidProxyPath(_ path: String, mount: String) -> Bool {
        guard !mount.isEmpty,
              !path.isEmpty,
              path.hasPrefix("/"),
              !path.contains("//"),
              !path.contains("\\"),
              path == mount || path.hasPrefix(mount + "/") else {
            return false
        }
        for segment in path.dropFirst().split(separator: "/", omittingEmptySubsequences: false) {
            let bytes = Array(segment.utf8)
            var decoded: [UInt8] = []
            decoded.reserveCapacity(bytes.count)
            var index = 0
            while index < bytes.count {
                let byte = bytes[index]
                if byte < 0x20 || byte == 0x7F || byte == 0x5C { return false }
                if byte == 0x25 {
                    guard index + 2 < bytes.count,
                          let hi = Self.hexNibble(bytes[index + 1]),
                          let lo = Self.hexNibble(bytes[index + 2]) else {
                        return false
                    }
                    let value = (hi << 4) | lo
                    if value < 0x20 || value == 0x7F || value == 0x2F || value == 0x5C {
                        return false
                    }
                    decoded.append(value)
                    index += 3
                } else {
                    decoded.append(byte)
                    index += 1
                }
            }
            if decoded == [0x2E] || decoded == [0x2E, 0x2E] {
                return false
            }
        }
        return true
    }

    func matchesProxyPath(_ url: URL) -> Bool {
        guard let path = URLComponents(url: url.absoluteURL, resolvingAgainstBaseURL: true)?.percentEncodedPath else {
            return false
        }
        return Self.isValidProxyPath(path, mount: mount)
    }

    /// The same address on the device, for one of the server's.
    nonisolated static func local(_ url: URL) -> URL {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
        parts?.scheme = scheme
        parts?.host = "app"
        parts?.port = nil
        parts?.percentEncodedUser = nil
        parts?.percentEncodedPassword = nil
        if parts?.percentEncodedPath.isEmpty == true { parts?.percentEncodedPath = "/" }
        return parts?.url ?? root
    }

    /// And the other way.
    nonisolated static func remote(_ url: URL, server: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let serverParts = URLComponents(url: server, resolvingAgainstBaseURL: true) else {
            return server
        }
        parts.scheme = serverParts.scheme
        parts.percentEncodedHost = serverParts.percentEncodedHost
        parts.port = serverParts.port
        parts.percentEncodedUser = nil
        parts.percentEncodedPassword = nil
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        return parts.url ?? server
    }

    // The database each web view's document was drawn from. A document is
    // loaded anew for another account.
    private let documents = NSMapTable<WKWebView, NSString>.weakToStrongObjects()
    func committed(_ web: WKWebView) {
        documents.setObject(app.map { $0.shownDatabase as NSString }, forKey: web)
        // The document before had a worker, which may have had a lease.
        lender?.revoke(from: web)
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        running[id] = task
        if let url = task.request.url, Self.isAppURL(url) {
            if DatabaseLender.route(for: url) != nil { return lend(task, id, to: webView) }
            // A release's own sync speaks to the server, through here, so that it
            // is one origin with its pages and carries the app's token.
            if release != nil, matchesProxyPath(url) { return proxy(task, id) }
        }
        let epoch = cacheEpoch
        let database = documents.object(forKey: webView) as String?
        trackSchemeTask(id) { [weak self] token in
            guard let self, !Task.isCancelled, self.cacheEpoch == epoch, self.running[id] === task else { return }
            let answer = await self.answer(task.request, of: database)
            // A task that was stopped or cancelled must not be answered.
            guard !Task.isCancelled, self.active.schemeTaskToken(for: id) == token, self.running[id] === task else { return }
            self.running.removeValue(forKey: id)
            guard self.cacheEpoch == epoch else {
                task.didFailWithError(URLError(.cancelled))
                return
            }
            guard let url = answer.url,
                  let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers) else {
                task.didFailWithError(URLError(.badURL))
                return
            }
            task.didReceive(response)
            task.didReceive(answer.body)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        running.removeValue(forKey: id)
        active.cancel(id)
    }

    func trackSchemeTask(_ id: ObjectIdentifier, _ work: @escaping @MainActor (UUID) async -> Void) {
        let token = UUID()
        let task = Task { [weak self] in
            defer { self?.finishSchemeTask(id, token: token) }
            await work(token)
        }
        active.setSchemeTask(token: token, task: task, for: id)?.cancel()
    }

    private func finishSchemeTask(_ id: ObjectIdentifier, token: UUID) {
        active.finishSchemeTask(id, token: token)
    }

    /// Draw pages with a release from the next one on.
    func turn(to release: (folder: URL, list: Releases.List)?, before: URL? = nil, shares: Bool = false) {
        routesEpoch &+= 1
        self.release = release
        self.shares = release != nil && shares
        self.before = before
        if release == nil { routes = [] }
        if let release { routes = LocalRoute.all(release.list.routes.joined(separator: "\n")) }
    }

    struct Answer {
        var url: URL?
        var status: Int
        var headers: [String: String]
        var body: Data
    }

    func fetchRoutes() async -> String? {
        guard let app else { return nil }
        return await Self.fetchRoutes(from: app)
    }

    private nonisolated static func fetchRoutes(from app: AppHost) async -> String? {
        await app.routes()
    }

    /// Ask the library once which pages it draws.
    func learn() async {
        guard !Task.isCancelled, release == nil, app != nil else { return }
        let epoch = routesEpoch
        // Those it knew stay, when the app could not say.
        guard let text = await fetchRoutes(), !Task.isCancelled, routesEpoch == epoch, release == nil else { return }
        routes = LocalRoute.all(text)
    }

    /// Another account's session is not this one's.
    func forget() {
        cacheEpoch &+= 1
        routesEpoch &+= 1
        cookies = [:]
        assetCache.reset()
        let (activeProxies, activeBorrowers, activeSchemeTasks) = active.drainAll()
        var activeTasks = running
        running = [:]
        var toFail: [(WKURLSchemeTask, Error)] = []
        for (id, stream) in activeProxies {
            stream.cancel()
            if let task = activeTasks.removeValue(forKey: id) {
                toFail.append((task, URLError(.userAuthenticationRequired)))
            }
        }
        for (id, borrower) in activeBorrowers {
            borrower.leave()
            if let task = activeTasks.removeValue(forKey: id) {
                toFail.append((task, URLError(.cancelled)))
            }
        }
        for entry in activeSchemeTasks.values {
            entry.task.cancel()
        }
        for task in activeTasks.values {
            toFail.append((task, URLError(.cancelled)))
        }
        for (task, error) in toFail {
            task.didFailWithError(error)
        }
    }

    /// Whether the library draws what is at an address.
    func has(_ url: URL, method: String = "GET") -> Bool { Self.matches(url, method: method, in: routes) }

    static func matches(_ url: URL, method: String, in routes: [LocalRoute]) -> Bool {
        routes.contains { $0.matches(method, url.path) }
    }

    /// A write is taken from this app's own pages. A frame, and a page of a
    /// server's, say another origin, or none.
    static func own(_ request: URLRequest) -> Bool {
        let method = (request.httpMethod ?? "GET").uppercased()
        if ["GET", "HEAD"].contains(method) { return true }
        if let origin = request.value(forHTTPHeaderField: "Origin") { return origin == "\(scheme)://app" }
        return request.value(forHTTPHeaderField: "Referer")?.hasPrefix("\(scheme)://app/") ?? false
    }

    func keep(_ set: [String], now: Date = Date()) {
        for header in set {
            guard let cookie = HTTPText.parseSetCookie(header, now: now) else { continue }
            cookies[cookie.name] = cookie.expired ? nil : cookie.value
        }
    }
}
