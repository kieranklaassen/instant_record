import Foundation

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
