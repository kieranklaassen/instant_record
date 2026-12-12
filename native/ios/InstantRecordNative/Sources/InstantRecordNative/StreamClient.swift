import Foundation

/// Follows the server's events while the app is in front, so a change made
/// elsewhere shows without a touch. It asks `<endpoint>/events?after=<cursor>`
/// and hands each event to the app as it arrives. A server that answers with
/// what it has and closes is asked again a second later. One that holds the
/// connection delivers as it goes. Only a failed request waits longer: five
/// seconds, then twice that, up to a minute.
final class StreamClient {
    // Mirrors TransportFileHTTPClient: Transport.prepare may run on background
    // queues, so we pass Transport across tasks without holding a lock across
    // the caller-supplied prepare closure.
    private final class RequestBuilder: @unchecked Sendable {
        private let transport: Transport

        init(_ transport: Transport) {
            self.transport = transport
        }

        func request(_ exchange: String) -> URLRequest? {
            transport.request(exchange)
        }
    }

    private let requests: RequestBuilder
    private let address: @Sendable () async -> (address: String, store: AppHost.Store)?
    private let feed: @Sendable (String, AppHost.Store) async -> Void
    private let session: URLSession
    private let sleep: @Sendable (UInt64) async throws -> Void
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    /// `address` is where to ask from the app's present cursor and the
    /// database that address belongs to, or nil while there is nothing to
    /// follow. `feed` takes one event's text and that same database, so an
    /// event that arrives after the app has moved to another is not given to it.
    /// When a custom `session` is supplied (for tests), `StreamClient` owns it
    /// and invalidates it on `deinit`.
    init(
        transport: Transport,
        address: @escaping @Sendable () async -> (address: String, store: AppHost.Store)?,
        feed: @escaping @Sendable (String, AppHost.Store) async -> Void,
        session: URLSession? = nil,
        sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
    ) {
        self.requests = RequestBuilder(transport)
        self.address = address
        self.feed = feed
        self.sleep = sleep
        if let session {
            self.session = session
        } else {
            // A held stream is quiet between events, so it gets longer than a request does.
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 90
            self.session = URLSession(configuration: configuration)
        }
    }

    deinit {
        stop()
        session.invalidateAndCancel()
    }

    func start() {
        lock.withLock {
            guard task == nil else { return }
            task = Task { [requests, address, feed, session, sleep] in
                await Self.follow(
                    requests: requests,
                    address: address,
                    feed: feed,
                    session: session,
                    sleep: sleep
                )
            }
        }
    }

    func stop() {
        let running = lock.withLock { () -> Task<Void, Never>? in
            let current = task
            task = nil
            return current
        }
        running?.cancel()
    }

    static func exchange(address: String, headers: [String: String]) -> String? {
        guard !address.isEmpty, isHeaderValue(address) else { return nil }
        let lines = headers
            .filter { isHeaderName($0.key) && isHeaderValue($0.value) }
            .sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value)" }
        let headerBlock = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n\n"
        return "GET \(address)\n\(headerBlock)"
    }

    private static func isHeaderName(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39)
                || (b >= 0x41 && b <= 0x5A)
                || (b >= 0x61 && b <= 0x7A)
                || b == 0x21 || b == 0x23 || b == 0x24 || b == 0x25 || b == 0x26
                || b == 0x27 || b == 0x2A || b == 0x2B || b == 0x2D || b == 0x2E
                || b == 0x5E || b == 0x5F || b == 0x60 || b == 0x7C || b == 0x7E
        }
    }

    private static func isHeaderValue(_ text: String) -> Bool {
        text.utf8.allSatisfy { $0 != 0x0D && $0 != 0x0A && $0 != 0x00 }
    }

    private static func follow(
        requests: RequestBuilder,
        address: @Sendable () async -> (address: String, store: AppHost.Store)?,
        feed: @Sendable (String, AppHost.Store) async -> Void,
        session: URLSession,
        sleep: @Sendable (UInt64) async throws -> Void
    ) async {
        var wait: UInt64 = 5
        while !Task.isCancelled {
            do {
                guard let (address, store) = await address() else {
                    try await sleep(1_000_000_000)
                    continue
                }
                if Task.isCancelled { return }
                guard let rawExchange = exchange(address: address, headers: store.headers),
                      let request = requests.request(rawExchange) else {
                    try await sleep(1_000_000_000)
                    continue
                }
                let (bytes, response) = try await session.bytes(for: request)
                if Task.isCancelled { return }
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw URLError(.badServerResponse)
                }
                wait = 5
                var decoder = FrameDecoder()
                for try await byte in bytes {
                    if Task.isCancelled { return }
                    if let event = decoder.append(byte) {
                        await feed(event, store)
                        if Task.isCancelled { return }
                    }
                }
                if Task.isCancelled { return }
                try await sleep(1_000_000_000)
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                do {
                    try await sleep(wait * 1_000_000_000)
                } catch {
                    return
                }
                wait = min(wait * 2, 60)
            }
        }
    }

    /// Normalizes SSE line endings (`\r\n`, `\r`, `\n`) to `\n` and emits each
    /// non-empty event once its blank-line delimiter arrives. Trailing bytes
    /// without a closing blank line are dropped when the stream ends.
    private struct FrameDecoder {
        private var buffer: [UInt8] = []
        private var sawCR = false

        mutating func append(_ byte: UInt8) -> String? {
            if byte == 10 {
                if sawCR {
                    sawCR = false
                    return nil
                }
                return appendNewline()
            }
            if byte == 13 {
                sawCR = true
                return appendNewline()
            }
            sawCR = false
            buffer.append(byte)
            return nil
        }

        private mutating func appendNewline() -> String? {
            guard !buffer.isEmpty else { return nil }
            buffer.append(10)
            guard buffer.count >= 2, buffer[buffer.count - 2] == 10 else { return nil }
            let frame = String(decoding: buffer, as: UTF8.self)
            buffer.removeAll(keepingCapacity: true)
            return frame
        }
    }
}
