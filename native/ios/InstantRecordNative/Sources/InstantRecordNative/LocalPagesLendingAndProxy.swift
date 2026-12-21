import Foundation
import WebKit

extension LocalPages {
    // Pages of the database, for a worker of this app's own pages alone.
    func lend(_ task: WKURLSchemeTask, _ id: ObjectIdentifier, to webView: WKWebView) {
        let borrower = Borrower()
        active.setBorrower(borrower, for: id)
        let lender = lender
        let reply: @Sendable (DatabaseLender.Answer) -> Void = { [weak self] answer in
            DispatchQueue.main.async { [weak self] in
                var delivered = false
                defer {
                    if !delivered, let token = answer.token { lender?.revoke(token) }
                }
                guard let self else { return }
                self.active.removeBorrower(for: id, matching: borrower)
                guard borrower.there, let task = self.running.removeValue(forKey: id) else { return }
                guard let url = task.request.url,
                      let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/octet-stream", "Content-Length": String(answer.body.count), "Cache-Control": "no-store"]) else {
                    task.didFailWithError(URLError(.badURL))
                    return
                }
                delivered = true
                task.didReceive(response)
                task.didReceive(answer.body)
                task.didFinish()
            }
        }
        guard task.request.httpMethod == "POST", Self.own(task.request), let url = task.request.url, let route = DatabaseLender.route(for: url) else { return reply(.init(status: 403)) }
        guard let lender, shares || route != "open" else { return reply(route == "open" ? .json(["shared": false]) : .init(status: 404)) }
        if route == "sync" {
            trackSchemeTask(id) { [weak app = self.app] _ in
                guard !Task.isCancelled, borrower.there else { return }
                // A release on trial has nobody to send to.
                let said = await app?.passed() ?? ["pending": 0, "offline": true, "failed": false]
                guard !Task.isCancelled, borrower.there else { return }
                reply(.json(said))
            }
            return
        }
        let client = DatabaseLender.ClientHandle(webView)
        if !lender.answer(url, body: task.request.readBody(), from: client, wanted: { borrower.there }, reply) { reply(.init(status: 404)) }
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

    func proxy(_ task: WKURLSchemeTask, _ id: ObjectIdentifier) {
        guard Self.own(task.request), let url = task.request.url else {
            running.removeValue(forKey: id)
            return task.didFailWithError(URLError(.noPermissionsToReadFile))
        }
        // A page of a database that has since been left may not speak for the one now open.
        if let database = task.request.value(forHTTPHeaderField: Self.database), database != lender?.database {
            running.removeValue(forKey: id)
            return task.didFailWithError(URLError(.userAuthenticationRequired))
        }
        let body: Data
        switch task.request.readBody() {
        case .success(let data):
            body = data
        case .failure(.tooLarge):
            running.removeValue(forKey: id)
            return task.didFailWithError(URLError(.dataLengthExceedsMaximum))
        case .failure(.streamError):
            running.removeValue(forKey: id)
            return task.didFailWithError(URLError(.cannotDecodeRawData))
        }
        var request = URLRequest(url: Self.remote(url, server: server))
        request.httpMethod = task.request.httpMethod
        for (name, value) in task.request.allHTTPHeaderFields ?? [:] where !["origin", "referer", "host", "cookie", Self.database.lowercased()].contains(name.lowercased()) { request.setValue(value, forHTTPHeaderField: name) }
        if !body.isEmpty { request.httpBody = body }
        request.timeoutInterval = 60
        prepare(&request)
        app?.accountHeaders.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        @MainActor
        final class State {
            var responded = false
            weak var stream: ServerStream?
        }
        let state = State()
        let stream = ServerStream(request, server: server, configuration: session.configuration, answered: { [weak self] http in
            guard let self, !state.responded, let task = self.running[id] else { return }
            if [301, 302, 303, 307, 308].contains(http.statusCode) {
                self.failProxy(id, stream: state.stream, error: URLError(.noPermissionsToReadFile))
                return
            }
            let headers = Self.proxyResponseHeaders(http.allHeaderFields)
            guard let answer = HTTPURLResponse(url: url, statusCode: http.statusCode, httpVersion: "HTTP/1.1", headerFields: headers) else {
                self.failProxy(id, stream: state.stream, error: URLError(.badServerResponse))
                return
            }
            state.responded = true
            task.didReceive(answer)
        }, came: { [weak self] data in
            guard let self, state.responded, let task = self.running[id] else { return }
            task.didReceive(data)
        }, ended: { [weak self] error in
            guard let self else { return }
            if let stream = state.stream {
                self.active.removeProxy(for: id, matching: stream)
            }
            guard let task = self.running.removeValue(forKey: id) else { return }
            if let error {
                task.didFailWithError(error)
            } else if state.responded {
                task.didFinish()
            } else {
                task.didFailWithError(URLError(.badServerResponse))
            }
        })
        state.stream = stream
        active.setProxy(stream, for: id)?.cancel()
        stream.start()
    }

    private func failProxy(_ id: ObjectIdentifier, stream: ServerStream?, error: Error) {
        stream?.cancel()
        if let stream {
            active.removeProxy(for: id, matching: stream)
        }
        guard let task = running.removeValue(forKey: id) else { return }
        task.didFailWithError(error)
    }
}

/// Whether a page that asked for the database is still there.
final class Borrower: @unchecked Sendable {
    private let lock = NSLock()
    private var left = false
    var there: Bool { lock.withLock { !left } }
    func leave() { lock.withLock { left = true } }
}

/// Lock-backed registry of cancellable work owned by `LocalPages` so `deinit`
/// can cancel in-flight tasks, borrowers, and proxy streams without violating
/// `@MainActor` isolation or invoking `WKURLSchemeTask` callbacks.
final class CancellationBag: @unchecked Sendable {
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

    func removeProxy(for id: ObjectIdentifier, matching stream: ServerStream) {
        lock.withLock {
            if storedProxies[id] === stream {
                storedProxies.removeValue(forKey: id)
            }
        }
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
