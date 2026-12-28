import Foundation

extension LocalPages {
    private func fetchPage(_ request: String, of database: String?) async -> HTTPText.Reply? {
        guard let app else { return nil }
        return await Self.fetchPage(from: app, request, of: database)
    }

    private nonisolated static func fetchPage(from app: AppHost, _ request: String, of database: String?) async -> HTTPText.Reply? {
        await app.page(request, of: database)
    }

    private nonisolated static func takeForm(from app: AppHost, _ form: WriteForm, of database: String?) async -> String? {
        await app.take(form, of: database)
    }

    func answer(_ request: URLRequest, of database: String? = nil) async -> Answer {
        let epoch = cacheEpoch
        let requestMethod = (request.httpMethod ?? "GET").uppercased()
        let head = requestMethod == "HEAD"
        let readOnly = requestMethod == "GET" || head
        guard !Task.isCancelled else { return cancelled(request.url, head: head) }
        guard let url = request.url, Self.isAppURL(url) else { return plain(request.url, 400, "Not this app's.", head: head) }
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

        let sent: Data
        switch request.readBody() {
        case .success(let data):
            sent = data
        case .failure(.tooLarge):
            return plain(url, 413, "Request body too large.", head: head)
        case .failure(.streamError):
            return plain(url, 400, "Could not read request body.", head: head)
        }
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
        if !drawn, method == "POST", let app, let form = WriteForm(path: url.path, mount: mount, body: text) {
            let problem = await Self.takeForm(from: app, form, of: database)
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
            let ours = Self.isAppURL(to) || Origin.matches(to, server) || Self.isSyntheticAppOrigin(to)
            // Turbo takes a form's answer only as a GET redirect it saw itself;
            // 307/308 preserve method and body so they continue locally against the compiled library.
            let handOffToTurbo = turbo && !readOnly && said.status < 307
            let nextMethod = said.status < 307 ? (head ? "HEAD" : "GET") : method
            let localTarget = Self.local(to)
            let targetRoutes = handOffToTurbo ? routes : activeRoutes
            guard ours, Self.matches(localTarget, method: nextMethod, in: targetRoutes) else {
                if to.scheme?.lowercased() == Self.scheme && !Self.isAppURL(to) {
                    return plain(at, 400, "Not this app's.", head: head)
                }
                return away(to: ours ? Self.remote(to, server: server) : to, at: at, head: head)
            }
            if handOffToTurbo { return away(to: localTarget, at: at, head: head) }
            at = localTarget
            if said.status < 307 { (method, body) = (nextMethod, Data()) }
        }
        return plain(at, 508, "Too many redirects.", head: head)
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

    private static func path(_ url: URL) -> String {
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
        let path = parts?.percentEncodedPath ?? ""
        return (path.isEmpty ? "/" : path) + (parts?.percentEncodedQuery.map { "?" + $0 } ?? "")
    }
}
