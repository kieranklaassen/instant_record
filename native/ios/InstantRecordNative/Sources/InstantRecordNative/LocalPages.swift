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
    let prepare: (inout URLRequest) -> Void
    /// A release taken over the air, whose pages are drawn in the library's place.
    private(set) var release: (folder: URL, list: Releases.List)?
    private(set) var before: URL?
    /// Whether the release uses the phone's database, and not one of its own.
    private(set) var shares = false
    /// Lends that database to the release's pages, and to those of one before.
    var lender: DatabaseLender?
    var proxies: [ObjectIdentifier: ServerStream] { active.proxies }
    let server: URL
    let bundled: URL?
    let copies: URL
    let session: URLSession
    private var cookies: [String: String] = [:]
    private(set) var cacheEpoch = 0
    private var routesEpoch = 0
    private var running: [ObjectIdentifier: WKURLSchemeTask] = [:]
    private let active = CancellationBag()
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
        self.mount = mount
        self.prepare = prepare
        self.server = server
        self.bundled = bundled
        self.copies = copies
        self.session = session ?? Self.defaultAssetSession
        lender = app?.lender
    }

    deinit {
        active.cancelAll()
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

    private func trackSchemeTask(_ id: ObjectIdentifier, _ work: @escaping @MainActor (UUID) async -> Void) {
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

    // Pages of the database, for a worker of this app's own pages alone.
    private func lend(_ task: WKURLSchemeTask, _ id: ObjectIdentifier, to webView: WKWebView) {
        let borrower = Borrower()
        active.setBorrower(borrower, for: id)
        let lender = lender
        let reply: @Sendable (DatabaseLender.Answer) -> Void = { [weak self] answer in
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    lender?.revoke(answer.token)
                    return
                }
                // A page that left as it was given the database does not keep it.
                if !borrower.there { lender?.revoke(answer.token) }
                self.active.removeBorrower(for: id, matching: borrower)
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
            let app = self.app
            trackSchemeTask(id) { _ in
                guard !Task.isCancelled, borrower.there else { return }
                // A release on trial has nobody to send to.
                let said = await app?.passed() ?? ["pending": 0, "offline": true, "failed": false]
                guard !Task.isCancelled, borrower.there else { return }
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
        let stream = ServerStream(request, server: server, configuration: session.configuration, answered: { [weak self] http in
            guard let self, let task = self.running[id] else { return }
            let headers = Self.proxyResponseHeaders(http.allHeaderFields)
            if let answer = HTTPURLResponse(url: url, statusCode: http.statusCode, httpVersion: "HTTP/1.1", headerFields: headers) { task.didReceive(answer) }
        }, came: { [weak self] data in
            if let self, let task = self.running[id] { task.didReceive(data) }
        }, ended: { [weak self] error in
            guard let self else { return }
            self.active.removeProxy(for: id)
            guard let task = self.running.removeValue(forKey: id) else { return }
            if let error { task.didFailWithError(error) } else { task.didFinish() }
        })
        active.setProxy(stream, for: id)?.cancel()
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

    private func forgotten(_ url: URL, head: Bool = false) -> Answer {
        plain(url, 503, "Another account was opened.", head: head)
    }

    private func cancelled(_ url: URL?, head: Bool = false) -> Answer {
        plain(url, 499, "Cancelled.", head: head)
    }

    // To an address this app does not draw: the page script of a Turbo visit
    // reads the header, and a plain navigation runs the line.
    func away(to target: URL, at url: URL, head: Bool = false) -> Answer {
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
        let epoch = cacheEpoch
        let requestMethod = (request.httpMethod ?? "GET").uppercased()
        let head = requestMethod == "HEAD"
        let readOnly = requestMethod == "GET" || head
        guard !Task.isCancelled else { return cancelled(request.url, head: head) }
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
        if routes.isEmpty {
            await learn()
            guard cacheEpoch == epoch else { return forgotten(url, head: head) }
            guard !Task.isCancelled else { return cancelled(url, head: head) }
        }

        let sent = request.body
        guard let text = String(data: sent, encoding: .utf8), !text.contains("\0") else { return plain(url, 415, "A file cannot be sent from a page drawn on the device.", head: head) }
        let turbo = request.value(forHTTPHeaderField: "X-Turbo-Request-Id") != nil
        var method = HTTPText.method(requestMethod, type: request.value(forHTTPHeaderField: "Content-Type") ?? "", text: text)
        var (body, at) = (sent, url)
        let activeRoutes: [LocalRoute]
        if release == nil {
            activeRoutes = routes
        } else {
            let fetched = await fetchRoutes()
            guard cacheEpoch == epoch else { return forgotten(url, head: head) }
            guard !Task.isCancelled else { return cancelled(url, head: head) }
            activeRoutes = LocalRoute.all(fetched ?? "")
        }
        let drawn = Self.matches(url, method: method, in: activeRoutes)
        // How a write stands is changed by a form of the gem's, and not by a
        // route of the app's. Then back to the page it stood on.
        if !drawn, method == "POST", app != nil, let form = WriteForm(path: url.path, mount: mount, body: text) {
            let problem = await takeForm(form, of: database)
            guard cacheEpoch == epoch else { return forgotten(url, head: head) }
            guard !Task.isCancelled else { return cancelled(url, head: head) }
            if let problem {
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
            guard !Task.isCancelled else { return cancelled(at, head: head) }
            let said = await fetchPage(HTTPText.request(method: method, path: Self.path(at), headers: request.allHTTPHeaderFields ?? [:], body: body, host: Self.root.host!, cookies: cookies), of: readOnly ? nil : database)
            guard cacheEpoch == epoch else { return forgotten(at, head: head) }
            guard !Task.isCancelled else { return cancelled(at, head: head) }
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
}

/// Whether a page that asked for the database is still there.
private final class Borrower: @unchecked Sendable {
    private let lock = NSLock()
    private var left = false
    var there: Bool { lock.withLock { !left } }
    func leave() { lock.withLock { left = true } }
}

/// Lock-backed registry of cancellable work owned by `LocalPages` so `deinit`
/// can cancel in-flight tasks, borrowers, and proxy streams without violating
/// `@MainActor` isolation or invoking `WKURLSchemeTask` callbacks.
private final class CancellationBag: @unchecked Sendable {
    private let lock = NSLock()
    private var storedProxies: [ObjectIdentifier: ServerStream] = [:]
    private var storedBorrowing: [ObjectIdentifier: Borrower] = [:]
    private var storedSchemeTasks: [ObjectIdentifier: (token: UUID, task: Task<Void, Never>)] = [:]

    var proxies: [ObjectIdentifier: ServerStream] { lock.withLock { storedProxies } }
    var schemeTasks: [ObjectIdentifier: (token: UUID, task: Task<Void, Never>)] { lock.withLock { storedSchemeTasks } }

    func schemeTaskToken(for id: ObjectIdentifier) -> UUID? {
        lock.withLock { storedSchemeTasks[id]?.token }
    }

    func setSchemeTask(token: UUID, task: Task<Void, Never>, for id: ObjectIdentifier) -> Task<Void, Never>? {
        lock.withLock { storedSchemeTasks.updateValue((token: token, task: task), forKey: id)?.task }
    }

    func finishSchemeTask(_ id: ObjectIdentifier, token: UUID) {
        lock.withLock {
            if storedSchemeTasks[id]?.token == token {
                storedSchemeTasks.removeValue(forKey: id)
            }
        }
    }

    func setBorrower(_ borrower: Borrower, for id: ObjectIdentifier) {
        let previous = lock.withLock { storedBorrowing.updateValue(borrower, forKey: id) }
        previous?.leave()
    }

    func removeBorrower(for id: ObjectIdentifier, matching borrower: Borrower) {
        lock.withLock {
            if storedBorrowing[id] === borrower {
                storedBorrowing.removeValue(forKey: id)
            }
        }
    }

    func setProxy(_ stream: ServerStream, for id: ObjectIdentifier) -> ServerStream? {
        lock.withLock { storedProxies.updateValue(stream, forKey: id) }
    }

    func removeProxy(for id: ObjectIdentifier) {
        lock.withLock { storedProxies[id] = nil }
    }

    func cancel(_ id: ObjectIdentifier) {
        let (borrower, stream, entry): (Borrower?, ServerStream?, (token: UUID, task: Task<Void, Never>)?) = lock.withLock {
            (storedBorrowing.removeValue(forKey: id), storedProxies.removeValue(forKey: id), storedSchemeTasks.removeValue(forKey: id))
        }
        borrower?.leave()
        stream?.cancel()
        entry?.task.cancel()
    }

    func drainAll() -> ([ObjectIdentifier: ServerStream], [ObjectIdentifier: Borrower], [ObjectIdentifier: (token: UUID, task: Task<Void, Never>)]) {
        lock.withLock {
            let drained = (storedProxies, storedBorrowing, storedSchemeTasks)
            storedProxies = [:]
            storedBorrowing = [:]
            storedSchemeTasks = [:]
            return drained
        }
    }

    func cancelAll() {
        let (proxies, borrowers, schemeTasks) = drainAll()
        for stream in proxies.values { stream.cancel() }
        for borrower in borrowers.values { borrower.leave() }
        for entry in schemeTasks.values { entry.task.cancel() }
    }
}
