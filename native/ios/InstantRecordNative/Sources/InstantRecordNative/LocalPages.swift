import CryptoKit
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

    private let app: AppHost?
    private let mount: String
    private let prepare: (inout URLRequest) -> Void
    /// A release taken over the air, whose pages are drawn in the library's place.
    private(set) var release: (folder: URL, list: Releases.List)?
    private var before: URL?
    /// Whether the release uses the phone's database, and not one of its own.
    private(set) var shares = false
    /// Lends that database to the release's pages, and to those of one before.
    var lender: DatabaseLender?
    private var proxies: [ObjectIdentifier: ServerStream] = [:]
    private let server: URL
    private let bundled: URL?
    private let copies: URL
    private let session: URLSession
    private var cookies: [String: String] = [:]
    private var cacheEpoch = 0
    private var routesEpoch = 0
    private var running: [ObjectIdentifier: WKURLSchemeTask] = [:]
    private var borrowing: [ObjectIdentifier: Borrower] = [:]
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
        self.mount = mount
        self.prepare = prepare
        self.server = server
        self.bundled = bundled
        self.copies = copies
        self.session = session ?? Self.defaultAssetSession
        lender = app?.lender
    }

    /// The same address on the device, for one of the server's.
    nonisolated static func local(_ url: URL) -> URL {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
        parts?.scheme = scheme
        parts?.host = "app"
        parts?.port = nil
        parts?.user = nil
        parts?.password = nil
        if parts?.path.isEmpty == true { parts?.path = "/" }
        return parts?.url ?? root
    }

    /// And the other way.
    nonisolated static func remote(_ url: URL, server: URL) -> URL {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
        parts?.scheme = server.scheme
        parts?.host = server.host
        parts?.port = server.port
        return parts?.url ?? server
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
        if let url = task.request.url, url.host == "app", DatabaseLender.route(for: url) != nil { return lend(task, id, to: webView) }
        // A release's own sync speaks to the server, through here, so that it
        // is one origin with its pages and carries the app's token.
        if release != nil, let url = task.request.url, url.host == "app", url.path == mount || url.path.hasPrefix(mount + "/") { return proxy(task, id) }
        Task {
            let answer = await self.answer(task.request, of: self.documents.object(forKey: webView) as String?)
            // A task that was stopped must not be answered.
            guard self.running.removeValue(forKey: id) != nil, let url = answer.url,
                  let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers) else { return }
            task.didReceive(response)
            task.didReceive(answer.body)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        running.removeValue(forKey: id)
        borrowing.removeValue(forKey: id)?.leave()
        proxies.removeValue(forKey: id)?.cancel()
    }

    // Pages of the database, for a worker of this app's own pages alone.
    private func lend(_ task: WKURLSchemeTask, _ id: ObjectIdentifier, to webView: WKWebView) {
        let borrower = Borrower()
        borrowing[id] = borrower
        let lender = lender
        let reply: @Sendable (DatabaseLender.Answer) -> Void = { answer in
            DispatchQueue.main.async {
                // A page that left as it was given the database does not keep it.
                if !borrower.there { lender?.revoke(answer.token) }
                if self.borrowing[id] === borrower { self.borrowing[id] = nil }
                guard borrower.there, let task = self.running.removeValue(forKey: id), let url = task.request.url,
                      let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/octet-stream", "Content-Length": String(answer.body.count), "Cache-Control": "no-store"]) else { return }
                task.didReceive(response)
                task.didReceive(answer.body)
                task.didFinish()
            }
        }
        guard task.request.httpMethod == "POST", Self.own(task.request), let url = task.request.url, let route = DatabaseLender.route(for: url) else { return reply(.init(status: 403)) }
        guard let lender, shares || route != "open" else { return reply(route == "open" ? .json(["shared": false]) : .init(status: 404)) }
        if route == "sync" {
            Task {
                // A release on trial has nobody to send to.
                let said = await self.app?.passed() ?? ["pending": 0, "offline": true, "failed": false]
                reply(.json(said))
            }
            return
        }
        let client = DatabaseLender.ClientHandle(webView)
        if !lender.answer(url, body: task.request.body, from: client, wanted: { borrower.there }, reply) { reply(.init(status: 404)) }
    }

    /// Strips response headers that must not cross the proxy boundary
    /// (already unpacked by URLSession, length changed, or server cookies).
    nonisolated static func proxyResponseHeaders(_ fields: [AnyHashable: Any]) -> [String: String] {
        let stripped: Set<String> = ["content-encoding", "content-length", "set-cookie"]
        var kept: [String: String] = [:]
        for (rawName, rawValue) in fields {
            guard let name = rawName as? String, let value = rawValue as? String else { continue }
            if !stripped.contains(name.lowercased()) { kept[name] = value }
        }
        return kept
    }

    private func proxy(_ task: WKURLSchemeTask, _ id: ObjectIdentifier) {
        guard Self.own(task.request), let url = task.request.url else {
            running.removeValue(forKey: id)
            return task.didFailWithError(URLError(.noPermissionsToReadFile))
        }
        // A page of a database that has since been left may not speak for the one now open.
        if let database = task.request.value(forHTTPHeaderField: Self.database), database != lender?.database {
            running.removeValue(forKey: id)
            return task.didFailWithError(URLError(.userAuthenticationRequired))
        }
        var request = URLRequest(url: Self.remote(url, server: server))
        request.httpMethod = task.request.httpMethod
        for (name, value) in task.request.allHTTPHeaderFields ?? [:] where !["origin", "referer", "host", "cookie", Self.database.lowercased()].contains(name.lowercased()) { request.setValue(value, forHTTPHeaderField: name) }
        let body = task.request.body
        if !body.isEmpty { request.httpBody = body }
        request.timeoutInterval = 60
        prepare(&request)
        app?.accountHeaders.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        proxies[id] = ServerStream(request, server: server, answered: { [weak self] http in
            guard let self, let task = self.running[id] else { return }
            let headers = Self.proxyResponseHeaders(http.allHeaderFields)
            if let answer = HTTPURLResponse(url: url, statusCode: http.statusCode, httpVersion: "HTTP/1.1", headerFields: headers) { task.didReceive(answer) }
        }, came: { [weak self] data in
            if let self, let task = self.running[id] { task.didReceive(data) }
        }, ended: { [weak self] error in
            guard let self else { return }
            self.proxies[id] = nil
            guard let task = self.running.removeValue(forKey: id) else { return }
            if let error { task.didFailWithError(error) } else { task.didFinish() }
        })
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

    private nonisolated func fetchRoutes() async -> String? { await app?.routes() }
    private nonisolated func fetchPage(_ request: String, of database: String?) async -> HTTPText.Reply? { await app?.page(request, of: database) }
    private nonisolated func takeForm(_ form: WriteForm, of database: String?) async -> String? { await app?.take(form, of: database) }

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
        try? FileManager.default.removeItem(at: copies)
    }

    /// Whether the library draws what is at an address.
    func has(_ url: URL, method: String = "GET") -> Bool { Self.matches(url, method: method, in: routes) }

    private static func matches(_ url: URL, method: String, in routes: [LocalRoute]) -> Bool {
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

    private func plain(_ url: URL?, _ status: Int, _ text: String, head: Bool = false) -> Answer {
        let body = Data(text.utf8)
        return Answer(
            url: url,
            status: status,
            headers: ["Content-Type": "text/plain; charset=utf-8", "Content-Length": String(body.count)],
            body: head ? Data() : body
        )
    }

    // To an address this app does not draw: the page script of a Turbo visit
    // reads the header, and a plain navigation runs the line.
    private func away(to target: URL, at url: URL, head: Bool = false) -> Answer {
        let json = (try? JSONEncoder().encode(target.absoluteString)).map { String(decoding: $0, as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c") } ?? "\"\""
        let body = Data("<!doctype html><script>window.InstantRecord.visit(\(json), { replace: true })</script>".utf8)
        return Answer(
            url: url,
            status: 200,
            headers: ["Content-Type": "text/html; charset=utf-8", "Content-Length": String(body.count), Self.elsewhere: target.absoluteString],
            body: head ? Data() : body
        )
    }

    func answer(_ request: URLRequest, of database: String? = nil) async -> Answer {
        let requestMethod = (request.httpMethod ?? "GET").uppercased()
        let head = requestMethod == "HEAD"
        let readOnly = requestMethod == "GET" || head
        guard let url = request.url, url.host == "app" else { return plain(request.url, 400, "Not this app's.", head: head) }
        guard Self.own(request) else { return plain(url, 403, "A write comes from this app's own pages.", head: head) }
        // A form still open on a page the library drew is the library's to take.
        if let release, readOnly { return await answer(url, from: release, head: head) }
        var bundled = bundled
        #if DEBUG
        // A style that was just saved is the server's.
        if app?.developing == true { bundled = nil }
        #endif
        if readOnly, let file = bundledFile(url.path, in: bundled) { return file.answer(for: url, head: head) }
        if readOnly, isAsset(url.path) { return await asset(url, head: head) }
        if routes.isEmpty { await learn() }

        let sent = request.body
        guard let text = String(data: sent, encoding: .utf8), !text.contains("\0") else { return plain(url, 415, "A file cannot be sent from a page drawn on the device.", head: head) }
        let turbo = request.value(forHTTPHeaderField: "X-Turbo-Request-Id") != nil
        var method = HTTPText.method(requestMethod, type: request.value(forHTTPHeaderField: "Content-Type") ?? "", text: text)
        var (body, at) = (sent, url)
        let activeRoutes = release == nil ? routes : LocalRoute.all(await fetchRoutes() ?? "")
        let drawn = Self.matches(url, method: method, in: activeRoutes)
        // How a write stands is changed by a form of the gem's, and not by a
        // route of the app's. Then back to the page it stood on.
        if !drawn, method == "POST", app != nil, let form = WriteForm(path: url.path, mount: mount, body: text) {
            if let problem = await takeForm(form, of: database) {
                if turbo { return Answer(url: url, status: 422, headers: ["Content-Type": "text/vnd.turbo-stream.html; charset=utf-8"], body: Data(form.failureStream(problem).utf8)) }
                return Answer(url: url, status: 422, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(form.failure(problem).utf8))
            }
            let back = URL(string: form.returnTo, relativeTo: Self.root)?.absoluteURL ?? Self.root
            // Turbo visits load through the web view (which serves `release` if active);
            // plain submissions fall through to `fetchPage` on the compiled library.
            let backRoutes = turbo ? routes : activeRoutes
            guard Self.matches(back, method: "GET", in: backRoutes) else { return away(to: Self.remote(back, server: server), at: url, head: head) }
            if turbo { return away(to: back, at: url, head: head) }
            (method, body, at) = ("GET", Data(), back)
        } else if !drawn {
            return readOnly ? away(to: Self.remote(url, server: server), at: url, head: head) : plain(url, 404, "This app draws no such page.", head: head)
        }
        // A redirect is followed here: a web view follows none of a scheme's.
        for _ in 0..<5 {
            let said = await fetchPage(HTTPText.request(method: method, path: Self.path(at), headers: request.allHTTPHeaderFields ?? [:], body: body, host: Self.root.host!, cookies: cookies), of: readOnly ? nil : database)
            guard let said else { return plain(at, 500, "The app could not draw this page.", head: head) }
            keep(said.cookies)
            guard [301, 302, 303, 307, 308].contains(said.status), let to = said.headers["location"].flatMap({ URL(string: $0, relativeTo: at)?.absoluteURL }) else {
                var headers = said.headers
                headers["content-type"] = headers["content-type"] ?? "text/html; charset=utf-8"
                if head {
                    if said.body.isEmpty {
                        let existingLength = headers["content-length"].flatMap { Int($0) }.flatMap { $0 >= 0 ? String($0) : nil }
                        headers["content-length"] = existingLength ?? "0"
                    } else {
                        headers["content-length"] = String(said.body.count)
                    }
                    return Answer(url: at, status: said.status, headers: headers, body: Data())
                }
                headers["content-length"] = String(said.body.count)
                return Answer(url: at, status: said.status, headers: headers, body: said.body)
            }
            let ours = (to.scheme == Self.scheme && to.host == "app") || Origin.matches(to, server) || (Origin(to) != nil && to.host == "app")
            // Turbo takes a form's answer only as a GET redirect it saw itself;
            // 307/308 preserve method and body so they continue locally against the compiled library.
            let handOffToTurbo = turbo && !readOnly && said.status < 307
            let nextMethod = said.status < 307 ? (head ? "HEAD" : "GET") : method
            let localTarget = Self.local(to)
            let targetRoutes = handOffToTurbo ? routes : activeRoutes
            guard ours, Self.matches(localTarget, method: nextMethod, in: targetRoutes) else {
                return away(to: ours ? Self.remote(to, server: server) : to, at: at, head: head)
            }
            if handOffToTurbo { return away(to: localTarget, at: at, head: head) }
            at = localTarget
            if said.status < 307 { (method, body) = (nextMethod, Data()) }
        }
        return plain(at, 508, "Too many redirects.", head: head)
    }

    private static func path(_ url: URL) -> String {
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
        let path = parts?.percentEncodedPath ?? ""
        return (path.isEmpty ? "/" : path) + (parts?.percentEncodedQuery.map { "?" + $0 } ?? "")
    }

    private func keep(_ set: [String]) {
        for cookie in set {
            let parts = cookie.split(separator: ";", omittingEmptySubsequences: false)
            guard let pair = parts.first?.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false), pair.count == 2 else { continue }
            let name = pair[0].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            let value = pair[1].trimmingCharacters(in: .whitespaces)
            let gone = parts.dropFirst().contains { attribute in
                let field = attribute.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard field.count == 2,
                      field[0].trimmingCharacters(in: .whitespaces).lowercased() == "max-age",
                      let seconds = Int(field[1].trimmingCharacters(in: .whitespaces)) else { return false }
                return seconds <= 0
            }
            cookies[name] = gone ? nil : value
        }
    }

    // MARK: what a page links beside

    private func isAsset(_ path: String) -> Bool {
        path.hasPrefix("/assets/") || path.hasPrefix("/vite/") || ["css", "js", "png", "jpg", "jpeg", "svg", "webp", "gif", "ico", "woff", "woff2"].contains((path as NSString).pathExtension.lowercased())
    }

    // A release is a site: its files, and for a page the shell that draws it.
    private func answer(_ url: URL, from release: (folder: URL, list: Releases.List), head: Bool = false) async -> Answer {
        if let file = bundledFile(url.path, in: release.folder) { return file.answer(for: url, head: head) }
        // A page of the one before, still on show, asks for its own.
        if let file = bundledFile(url.path, in: before) ?? bundledFile(url.path, in: bundled) { return file.answer(for: url, head: head) }
        if isAsset(url.path) { return await asset(url, head: head) }
        guard has(url), let shell = try? Data(contentsOf: release.folder.appending(path: "index.html")) else { return away(to: Self.remote(url, server: server), at: url, head: head) }
        return Answer(
            url: url,
            status: 200,
            headers: ["Content-Type": "text/html; charset=utf-8", "Content-Length": String(shell.count), "Cache-Control": "no-store"],
            body: head ? Data() : shell
        )
    }

    private func bundledFile(_ path: String, in bundled: URL?) -> File? {
        guard let bundled, path.count > 1, !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { return nil }
        let file = bundled.appending(path: String(path.dropFirst())).standardizedFileURL
        // A path with .. in it names nothing outside.
        guard file.path.hasPrefix(bundled.standardizedFileURL.path + "/") else { return nil }
        if let data = try? Data(contentsOf: file) { return File(data: data, type: File.type(path)) }
        // A page names base-1a2b3c4d5e.css, and the build keeps base.css.
        let plain = file.path.replacingOccurrences(of: #"-[0-9a-f]{8,64}(\.\w+)$"#, with: "$1", options: .regularExpression)
        guard plain != file.path, let data = FileManager.default.contents(atPath: plain) else { return nil }
        return File(data: data, type: File.type(path))
    }

    private func asset(_ url: URL, head: Bool = false) async -> Answer {
        let remote = Self.remote(url, server: server)
        let copy = copies.appending(path: SHA256.hash(data: Data(remote.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined())
        let fingerprinted = url.path.range(of: #"-[0-9a-f]{8,}\.\w+$"#, options: .regularExpression) != nil
        if fingerprinted, let data = try? Data(contentsOf: copy) { return File(data: data, type: File.type(url.path)).answer(for: url, head: head) }
        var request = URLRequest(url: remote)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        prepare(&request)
        let redirect = SameOriginRedirect(server: server)
        let epoch = cacheEpoch
        let fetched = try? await session.data(for: request, delegate: redirect)
        guard epoch == cacheEpoch else { return Answer(url: url, status: 404, headers: [:], body: Data()) }
        if let (data, response) = fetched, let http = response as? HTTPURLResponse {
            if http.statusCode == 200 {
                try? FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
                try? data.write(to: copy, options: .atomic)
                return File(data: data, type: File.type(url.path)).answer(for: url, head: head)
            }
            if [401, 403, 404].contains(http.statusCode) || (300..<400).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: copy)
                let status = (300..<400).contains(http.statusCode) ? 403 : http.statusCode
                return Answer(url: url, status: status, headers: [:], body: Data())
            }
        }
        if let data = try? Data(contentsOf: copy) { return File(data: data, type: File.type(url.path)).answer(for: url, head: head) }
        return Answer(url: url, status: 404, headers: [:], body: Data())
    }

    struct File {
        let data: Data
        let type: String

        func answer(for url: URL, head: Bool = false) -> Answer {
            Answer(
                url: url,
                status: 200,
                headers: ["Content-Type": type, "Content-Length": String(data.count), "Access-Control-Allow-Origin": "instant-record://app"],
                body: head ? Data() : data
            )
        }

        static func type(_ path: String) -> String {
            switch (path as NSString).pathExtension.lowercased() {
            case "css": "text/css; charset=utf-8"
            case "js", "mjs": "text/javascript; charset=utf-8"
            case "json": "application/json"
            case "svg": "image/svg+xml"
            case "png": "image/png"
            case "jpg", "jpeg": "image/jpeg"
            case "webp": "image/webp"
            case "gif": "image/gif"
            case "wasm": "application/wasm"
            case "html": "text/html; charset=utf-8"
            case "woff": "font/woff"
            case "woff2": "font/woff2"
            default: "application/octet-stream"
            }
        }
    }
}

/// Follows only redirects that stay on the app's own server origin, so
/// credentials added by `prepare` are never forwarded to another host.
final class SameOriginRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let server: URL

    init(server: URL) { self.server = server }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, Origin.matches(url, server) else { return completionHandler(nil) }
        completionHandler(request)
    }
}

/// Whether a page that asked for the database is still there.
private final class Borrower: @unchecked Sendable {
    private let lock = NSLock()
    private var left = false
    var there: Bool { lock.withLock { !left } }
    func leave() { lock.withLock { left = true } }
}

/// One of the library's routes.
struct LocalRoute: Equatable {
    let verb: String
    let parts: [String]

    static func all(_ text: String) -> [LocalRoute] {
        text.components(separatedBy: "\n").compactMap { line in
            let words = line.split(separator: " ", maxSplits: 1)
            guard words.count == 2, words[1].hasPrefix("/") else { return nil }
            return LocalRoute(verb: String(words[0]).uppercased(), parts: words[1].split(separator: "/").map(String.init))
        }
    }

    func matches(_ method: String, _ path: String) -> Bool {
        let words = path.split(separator: "/")
        let normalized = method.uppercased()
        guard (normalized == "HEAD" ? "GET" : normalized) == verb.uppercased(), words.count == parts.count else { return false }
        return zip(parts, words).allSatisfy { $0.hasPrefix(":") || $0 == $1 }
    }

    /// The same match, for the page script.
    var pattern: String {
        guard !parts.isEmpty else { return "^/$" }
        return "^/" + parts.map { $0.hasPrefix(":") ? "[^/]+" : NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "/") + "/?$"
    }
}

/// One request to the app's server, as its answer comes. It follows no
/// redirect to another, which would be handed the app's token.
final class ServerStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let server: URL
    private let answered: @MainActor (HTTPURLResponse) -> Void
    private let came: @MainActor (Data) -> Void
    private let ended: @MainActor (Error?) -> Void
    private let lock = NSLock()
    private var session: URLSession?
    private var cancelled = false

    init(_ request: URLRequest, server: URL, configuration: URLSessionConfiguration = .ephemeral,
         answered: @escaping @MainActor (HTTPURLResponse) -> Void,
         came: @escaping @MainActor (Data) -> Void,
         ended: @escaping @MainActor (Error?) -> Void) {
        self.server = server
        self.answered = answered
        self.came = came
        self.ended = ended
        super.init()
        let copy = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        copy.httpShouldSetCookies = false
        let created = URLSession(configuration: copy, delegate: self, delegateQueue: .main)
        lock.withLock { session = created }
        created.dataTask(with: request).resume()
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        let active: URLSession? = lock.withLock {
            cancelled = true
            let current = session
            session = nil
            return current
        }
        active?.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard !isCancelled, let url = request.url, Origin.matches(url, server) else { return completionHandler(nil) }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard !isCancelled else { return completionHandler(.cancel) }
        if let http = response as? HTTPURLResponse {
            MainActor.assumeIsolated { answered(http) }
        }
        completionHandler(isCancelled ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !isCancelled else { return }
        MainActor.assumeIsolated { came(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let notify = lock.withLock {
            let shouldNotify = !cancelled
            if self.session === session { self.session = nil }
            return shouldNotify
        }
        session.finishTasksAndInvalidate()
        if notify {
            MainActor.assumeIsolated { ended(error) }
        }
    }
}

extension URLRequest {
    var body: Data {
        if let httpBody { return httpBody }
        guard let stream = httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var all = Data(), piece = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = stream.read(&piece, maxLength: piece.count)
            if count <= 0 { return all }
            all.append(contentsOf: piece[0..<count])
        }
    }
}

/// HTTP as the compiled app reads and writes it.
enum HTTPText {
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

    static func request(method: String, path: String, headers: [String: String], body: Data, host: String, cookies: [String: String]) -> String {
        let type = headers.first { $0.key.lowercased() == "content-type" }?.value ?? "application/x-www-form-urlencoded"
        let text = String(decoding: body, as: UTF8.self)
        let verb = method
        func line(_ value: String) -> String { value.components(separatedBy: .newlines).joined(separator: " ") }
        var head = "\(verb) \(path) HTTP/1.1\r\nHost: \(host)\r\n"
        if !cookies.isEmpty { head += "Cookie: " + cookies.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ") + "\r\n" }
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) where !["host", "cookie", "content-type", "content-length"].contains(name.lowercased()) {
            head += "\(line(name)): \(line(value))\r\n"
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
