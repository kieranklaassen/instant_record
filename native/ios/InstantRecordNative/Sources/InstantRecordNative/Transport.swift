import Foundation

/// The network, for an app that never opens a connection itself. A request is
/// "METHOD URL\n" and then the body. The answer is the status on the first
/// line and then the response body, or "0\n" when the network failed.
///
/// `prepare` sees every request before it goes: an app adds what says who is
/// asking there, such as an Authorization header. It may run off the main
/// thread and concurrently across sync, stream, and file requests, so callers
/// should keep it thread-safe without relying on external locking.
public struct Transport {
    public static let offline = "0\n"
    private let sessionBox: SessionBox
    private let prepare: (inout URLRequest) -> Void

    var session: URLSession {
        guard let active = sessionBox.activeSession() else {
            preconditionFailure("Transport.sessionBox is never invalidated before deinit")
        }
        return active
    }

    var hasSession: Bool {
        sessionBox.hasSession
    }

    public init(timeout: TimeInterval = 10, prepare: @escaping (inout URLRequest) -> Void = { _ in }) {
        self.init(
            timeout: timeout,
            sessionFactory: { configuration in
                URLSession(configuration: configuration, delegate: CredentialsStayHome(), delegateQueue: nil)
            },
            prepare: prepare
        )
    }

    init(
        timeout: TimeInterval = 10,
        sessionFactory: @escaping @Sendable (URLSessionConfiguration) -> URLSession,
        prepare: @escaping (inout URLRequest) -> Void = { _ in }
    ) {
        let sanitizedTimeout = timeout.isFinite && timeout > 0 ? timeout : 10
        self.sessionBox = SessionBox(invalidation: .finishTasks) {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = sanitizedTimeout
            configuration.waitsForConnectivity = false
            return sessionFactory(configuration)
        }
        self.prepare = prepare
    }

    /// Apply this transport's request preparation (for example Authorization
    /// headers) to an outgoing request.
    public func prepareRequest(_ request: inout URLRequest) {
        prepare(&request)
    }

    /// The request as it goes out, or nil when it cannot be read.
    /// Supports both "METHOD URL\n<body>" and "METHOD URL\nHeader: Value\n\n<body>"
    /// with either LF or CRLF line endings.
    func request(_ exchange: String) -> URLRequest? {
        let (firstLine, afterFirstLine) = Self.splitLine(exchange[...])
        let line = firstLine.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        guard line.count == 2 else { return nil }
        let method = String(line[0]).uppercased()
        let rawURL = String(line[1])
        guard HTTPHeader.isToken(method),
              HTTPHeader.isAddress(rawURL),
              let url = URL.web(rawURL) else { return nil }
        #if DEBUG
        if Development.offline { return nil }
        #endif
        var call = URLRequest(url: url)
        call.httpMethod = method
        var rest = afterFirstLine.map(String.init) ?? ""
        switch Self.parseHeaders(in: rest) {
        case .parsed(let headers, let body):
            for (name, value) in headers {
                call.setValue(value, forHTTPHeaderField: name)
            }
            rest = body
        case .invalid:
            return nil
        case .none:
            break
        }
        if method == "GET" || method == "HEAD" {
            if !rest.isEmpty { return nil }
        } else {
            call.httpBody = Data(rest.utf8)
            if call.value(forHTTPHeaderField: "Content-Type") == nil {
                call.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
        }
        prepare(&call)
        return call
    }

    static func splitLine(_ text: Substring) -> (line: Substring, rest: Substring?) {
        let utf8 = text.utf8
        guard let lf = utf8.firstIndex(of: 0x0A) else {
            return (text, nil)
        }
        let lineEnd: String.Index
        if lf > utf8.startIndex {
            let before = utf8.index(before: lf)
            lineEnd = utf8[before] == 0x0D ? before : lf
        } else {
            lineEnd = lf
        }
        let next = utf8.index(after: lf)
        return (text[..<lineEnd], text[next...])
    }

    private enum HeaderParse {
        case none
        case parsed([(String, String)], String)
        case invalid
    }

    private static func parseHeaders(in text: String) -> HeaderParse {
        var remaining = text[...]
        var headers: [(String, String)] = []
        var sawMalformedFirstLine = false
        while true {
            let (line, next) = splitLine(remaining)
            if line.isEmpty {
                guard let next else {
                    return headers.isEmpty ? .none : .invalid
                }
                if sawMalformedFirstLine { return .invalid }
                guard !headers.isEmpty else { return .none }
                return .parsed(headers, String(next))
            }
            guard let colon = line.range(of: ": ") else {
                return headers.isEmpty ? .none : .invalid
            }
            let name = line[..<colon.lowerBound]
            let value = line[colon.upperBound...]
            if HTTPHeader.isToken(name) {
                if sawMalformedFirstLine { return .invalid }
                guard HTTPHeader.isValue(value) else { return .invalid }
                guard let next else { return .invalid }
                headers.append((String(name), String(value)))
                remaining = next
                continue
            }
            if !headers.isEmpty { return .invalid }
            if isBodyOnlyPrefix(name) { return .none }
            guard let next else { return .none }
            sawMalformedFirstLine = true
            remaining = next
        }
    }

    static func isBodyOnlyPrefix(_ name: Substring) -> Bool {
        let trimmed = name.drop(while: { $0 == " " || $0 == "\t" })
        guard let first = trimmed.first else { return false }
        return first == "{" || first == "[" || first == "\"" || first == "<"
    }

    /// Blocks the calling thread until the answer is in. Never call it on the
    /// main thread, or on the engine's: a tap would wait behind it.
    public func exchange(_ exchange: String) -> String {
        guard let call = request(exchange) else { return Transport.offline }
        let answer = ResultBox(Transport.offline)
        let done = DispatchSemaphore(value: 0)
        session.dataTask(with: call) { data, response, error in
            if error == nil, let response = response as? HTTPURLResponse, let data {
                answer.set("\(response.statusCode)\n" + String(decoding: data, as: UTF8.self))
            }
            done.signal()
        }.resume()
        done.wait()
        return answer.get()
    }

    /// Downloads raw binary bytes (such as a prebuilt SQLite shell) without
    /// UTF-8 decoding. Runs `prepare` so auth headers travel with the request,
    /// and ignores caches so private shells are never reused across callers.
    /// The address may be followed by headers, as in an exchange.
    public func download(_ address: String) -> (status: Int, data: Data)? {
        #if DEBUG
        if Development.offline { return nil }
        #endif
        guard var call = request("GET " + address) else { return nil }
        call.cachePolicy = .reloadIgnoringLocalCacheData
        let result = ResultBox<(status: Int, data: Data)?>(nil)
        let done = DispatchSemaphore(value: 0)
        session.dataTask(with: call) { data, response, error in
            if error == nil, let response = response as? HTTPURLResponse, let data {
                result.set((response.statusCode, data))
            }
            done.signal()
        }.resume()
        done.wait()
        return result.get()
    }
}

/// Thread-safe lazy (or pre-initialized) `URLSession` holder shared by
/// `Transport`, `StreamClient`, and `TransportFileHTTPClient`.
///
/// Lazy sessions are constructed outside the lock on first use; any losing
/// session from a concurrent first-access race (or a race against
/// `invalidate()`) is invalidated immediately. Invalidation runs at most once
/// via explicit `invalidate()` or `deinit`.
final class SessionBox: @unchecked Sendable {
    enum Invalidation: Sendable {
        case finishTasks
        case cancelTasks

        func apply(to session: URLSession) {
            switch self {
            case .finishTasks:
                session.finishTasksAndInvalidate()
            case .cancelTasks:
                session.invalidateAndCancel()
            }
        }
    }

    private enum State {
        case uninitialized(@Sendable () -> URLSession)
        case initialized(URLSession)
        case invalidated
    }

    private let lock = NSLock()
    private let invalidation: Invalidation
    private var state: State

    init(
        invalidation: Invalidation = .finishTasks,
        makeSession: @escaping @Sendable () -> URLSession
    ) {
        self.invalidation = invalidation
        self.state = .uninitialized(makeSession)
    }

    init(
        session: URLSession,
        invalidation: Invalidation = .finishTasks
    ) {
        self.invalidation = invalidation
        self.state = .initialized(session)
    }

    deinit {
        invalidate()
    }

    var hasSession: Bool {
        lock.withLock {
            if case .initialized = state { return true }
            return false
        }
    }

    var isInvalidated: Bool {
        lock.withLock {
            if case .invalidated = state { return true }
            return false
        }
    }

    func activeSession() -> URLSession? {
        let make: @Sendable () -> URLSession
        switch lock.withLock({ state }) {
        case .initialized(let existing):
            return existing
        case .invalidated:
            return nil
        case .uninitialized(let factory):
            make = factory
        }

        let created = make()
        enum InstallOutcome {
            case installed(URLSession, replaced: State)
            case alreadyInitialized(URLSession)
            case alreadyInvalidated
        }
        let outcome: InstallOutcome = lock.withLock {
            switch state {
            case .uninitialized:
                let previous = state
                state = .initialized(created)
                return .installed(created, replaced: previous)
            case .initialized(let existing):
                return .alreadyInitialized(existing)
            case .invalidated:
                return .alreadyInvalidated
            }
        }
        switch outcome {
        case .installed(let session, replaced: _):
            return session
        case .alreadyInitialized(let existing):
            invalidation.apply(to: created)
            return existing
        case .alreadyInvalidated:
            invalidation.apply(to: created)
            return nil
        }
    }

    func invalidate() {
        let previous: State = lock.withLock {
            let current = state
            state = .invalidated
            return current
        }
        if case .initialized(let session) = previous {
            invalidation.apply(to: session)
        }
    }
}

/// Follows a redirect, but to another server without what says who is asking:
/// the headers `prepare` and the store put there are for the one they know.
/// An app that puts them on requests of its own gives its `URLSession` one.
public final class CredentialsStayHome: NSObject, URLSessionTaskDelegate, Sendable {
    public override init() { super.init() }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Self.follow(request, from: response.url))
    }

    static func follow(_ request: URLRequest, from address: URL?) -> URLRequest {
        guard !Origin.matches(request.url.flatMap(Origin.init(_:)), address.flatMap(Origin.init(_:))) else { return request }
        var request = request
        for name in (request.allHTTPHeaderFields ?? [:]).keys where isCredential(name) {
            request.setValue(nil, forHTTPHeaderField: name)
        }
        return request
    }

    private static func isCredential(_ name: String) -> Bool {
        let name = name.lowercased()
        return name == "authorization" || name == "cookie" || name.hasPrefix("x-instant-record-")
    }
}

private final class ResultBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ initial: Value) {
        value = initial
    }

    func set(_ newValue: Value) {
        lock.withLock { value = newValue }
    }

    func get() -> Value {
        lock.withLock { value }
    }
}

/// One answer from the network, read apart.
struct Reply {
    let status: Int
    let body: String

    init(_ answer: String) {
        let parts = answer.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        status = Int(parts[0]) ?? 0
        body = parts.count > 1 ? String(parts[1]) : ""
    }

    var ok: Bool { (200..<300).contains(status) }
}

/// RFC 9110 HTTP token, field-value, and address validation shared by
/// `Transport`, `StreamClient`, and `AppHost`.
enum HTTPHeader {
    /// RFC 9110 HTTP token (valid method or header field name).
    static func isToken<S: StringProtocol>(_ text: S) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39) // 0-9
                || (b >= 0x41 && b <= 0x5A) // A-Z
                || (b >= 0x61 && b <= 0x7A) // a-z
                || b == 0x21 || b == 0x23 || b == 0x24 || b == 0x25 || b == 0x26
                || b == 0x27 || b == 0x2A || b == 0x2B || b == 0x2D || b == 0x2E
                || b == 0x5E || b == 0x5F || b == 0x60 || b == 0x7C || b == 0x7E
        }
    }

    /// RFC 9110 HTTP field value: rejects C0 controls (except HTAB) and DEL.
    static func isValue<S: StringProtocol>(_ text: S) -> Bool {
        text.utf8.allSatisfy { b in
            (b >= 0x20 && b != 0x7F) || b == 0x09
        }
    }

    /// Non-empty, whitespace-free address with no C0 controls or DEL.
    static func isAddress<S: StringProtocol>(_ text: S) -> Bool {
        !text.isEmpty
            && isValue(text)
            && !text.unicodeScalars.contains(where: \.properties.isWhitespace)
    }

    /// Validates every header key and value against RFC 9110 and formats them
    /// as sorted `Name: Value` lines joined by LF, or nil when any entry fails.
    static func formattedBlock(_ headers: [String: String]) -> String? {
        guard headers.allSatisfy({ isToken($0.key) && isValue($0.value) }) else { return nil }
        return headers
            .sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value)" }
            .joined(separator: "\n")
    }
}
