import Foundation

/// Follows the server's events while the app is in front, so a change made
/// elsewhere shows without a touch. It asks `<endpoint>/events?after=<cursor>`
/// and hands each event to the app as it arrives. A server that answers with
/// what it has and closes is asked again a second later. One that holds the
/// connection delivers as it goes. Only a failed request waits longer: five
/// seconds, then twice that, up to a minute.
///
/// Concurrency invariant: all stored properties except `task` and `startedEpoch`
/// are immutable and `Sendable`; `task` and `startedEpoch` are read and mutated
/// exclusively under `lock`.
final class StreamClient: @unchecked Sendable {
    /// Maximum normalized byte length of a single SSE frame (including its
    /// terminating `\n\n`). Each sync event carries one JSON record change or
    /// reset payload (binary files sync out-of-band), so 4 MiB leaves ample
    /// headroom for large text records while preventing malformed, stalled, or
    /// oversized frames from exhausting device memory.
    static let defaultMaxFrameBytes = 4 * 1024 * 1024

    /// Maximum backing allocation retained by `FrameDecoder` across frames.
    /// After emitting a frame whose buffer grew beyond this limit, the buffer
    /// releases its storage so occasional large events do not pin memory.
    static let retainedBufferCapacityLimit = 16 * 1024

    enum StreamError: Error, Equatable, Sendable {
        case frameTooLarge(limit: Int)
    }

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
    private let address: @Sendable () async -> (address: String, store: AppHost.Store, epoch: UInt64)?
    private let feed: @Sendable (String, AppHost.Store, UInt64) async -> Void
    private let sessionBox: SessionBox
    private let maxFrameBytes: Int
    private let sleep: @Sendable (UInt64) async throws -> Void
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var startedEpoch: UInt64?

    var isRunning: Bool {
        lock.withLock { task != nil }
    }

    var runningEpoch: UInt64? {
        lock.withLock { task != nil ? startedEpoch : nil }
    }

    var hasSession: Bool {
        sessionBox.hasSession
    }

    var session: URLSession? {
        sessionBox.activeSession()
    }

    private init(
        transport: Transport,
        address: @escaping @Sendable () async -> (address: String, store: AppHost.Store, epoch: UInt64)?,
        feed: @escaping @Sendable (String, AppHost.Store, UInt64) async -> Void,
        sessionBox: SessionBox,
        maxFrameBytes: Int,
        sleep: @escaping @Sendable (UInt64) async throws -> Void
    ) {
        self.requests = RequestBuilder(transport)
        self.address = address
        self.feed = feed
        self.sessionBox = sessionBox
        self.maxFrameBytes = maxFrameBytes > 0 ? maxFrameBytes : Self.defaultMaxFrameBytes
        self.sleep = sleep
    }

    /// `address` is where to ask from the app's present cursor, the database
    /// that address belongs to, and the sync epoch fencing it, or nil while
    /// there is nothing to follow. `feed` takes one event's text, that same
    /// database, and that sync epoch, so an event that arrives after the app
    /// has moved to another database or asker is not given to it.
    /// When `session` is nil, a default `URLSession` is allocated lazily on the
    /// first stream request and invalidated on `deinit`. When a custom `session`
    /// is supplied (for tests), `StreamClient` owns it and invalidates it on
    /// `deinit`. Non-positive `maxFrameBytes` values fall back to
    /// `defaultMaxFrameBytes`.
    convenience init(
        transport: Transport,
        address: @escaping @Sendable () async -> (address: String, store: AppHost.Store, epoch: UInt64)?,
        feed: @escaping @Sendable (String, AppHost.Store, UInt64) async -> Void,
        session: URLSession? = nil,
        maxFrameBytes: Int = StreamClient.defaultMaxFrameBytes,
        sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
    ) {
        let sessionBox: SessionBox
        if let session {
            sessionBox = SessionBox(session: session, invalidation: .cancelTasks)
        } else {
            sessionBox = Self.makeDefaultSessionBox { configuration in
                URLSession(configuration: configuration, delegate: CredentialsStayHome(), delegateQueue: nil)
            }
        }
        self.init(
            transport: transport,
            address: address,
            feed: feed,
            sessionBox: sessionBox,
            maxFrameBytes: maxFrameBytes,
            sleep: sleep
        )
    }

    convenience init(
        transport: Transport,
        address: @escaping @Sendable () async -> (address: String, store: AppHost.Store, epoch: UInt64)?,
        feed: @escaping @Sendable (String, AppHost.Store, UInt64) async -> Void,
        sessionFactory: @escaping @Sendable (URLSessionConfiguration) -> URLSession,
        maxFrameBytes: Int = StreamClient.defaultMaxFrameBytes,
        sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
    ) {
        self.init(
            transport: transport,
            address: address,
            feed: feed,
            sessionBox: Self.makeDefaultSessionBox(sessionFactory),
            maxFrameBytes: maxFrameBytes,
            sleep: sleep
        )
    }

    convenience init(
        transport: Transport,
        address: @escaping @Sendable () async -> (address: String, store: AppHost.Store)?,
        feed: @escaping @Sendable (String, AppHost.Store) async -> Void,
        session: URLSession? = nil,
        maxFrameBytes: Int = StreamClient.defaultMaxFrameBytes,
        sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
    ) {
        self.init(
            transport: transport,
            address: {
                guard let target = await address() else { return nil }
                return (target.address, target.store, 0)
            },
            feed: { event, store, _ in
                await feed(event, store)
            },
            session: session,
            maxFrameBytes: maxFrameBytes,
            sleep: sleep
        )
    }

    convenience init(
        transport: Transport,
        address: @escaping @Sendable () async -> (address: String, store: AppHost.Store)?,
        feed: @escaping @Sendable (String, AppHost.Store) async -> Void,
        sessionFactory: @escaping @Sendable (URLSessionConfiguration) -> URLSession,
        maxFrameBytes: Int = StreamClient.defaultMaxFrameBytes,
        sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
    ) {
        self.init(
            transport: transport,
            address: {
                guard let target = await address() else { return nil }
                return (target.address, target.store, 0)
            },
            feed: { event, store, _ in
                await feed(event, store)
            },
            sessionFactory: sessionFactory,
            maxFrameBytes: maxFrameBytes,
            sleep: sleep
        )
    }

    private static func makeDefaultSessionBox(
        _ sessionFactory: @escaping @Sendable (URLSessionConfiguration) -> URLSession
    ) -> SessionBox {
        SessionBox(invalidation: .cancelTasks) {
            // A held stream is quiet between events, so it gets longer than a request does.
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 90
            return sessionFactory(configuration)
        }
    }

    deinit {
        stop()
        sessionBox.invalidate()
    }

    func start(epoch: UInt64? = nil) {
        lock.withLock {
            guard task == nil else { return }
            startedEpoch = epoch
            task = Task { [requests, address, feed, sessionBox, maxFrameBytes, sleep] in
                await Self.follow(
                    requests: requests,
                    address: address,
                    feed: feed,
                    sessionBox: sessionBox,
                    maxFrameBytes: maxFrameBytes,
                    sleep: sleep
                )
            }
        }
    }

    func stop() {
        let running = lock.withLock { () -> Task<Void, Never>? in
            let current = task
            task = nil
            startedEpoch = nil
            return current
        }
        running?.cancel()
    }

    static func exchange(address: String, headers: [String: String]) -> String? {
        guard HTTPHeader.isAddress(address) else { return nil }
        guard !headers.isEmpty else { return "GET \(address)\n" }
        guard let block = HTTPHeader.formattedBlock(headers) else { return nil }
        return "GET \(address)\n\(block)\n\n"
    }

    private static func follow(
        requests: RequestBuilder,
        address: @Sendable () async -> (address: String, store: AppHost.Store, epoch: UInt64)?,
        feed: @Sendable (String, AppHost.Store, UInt64) async -> Void,
        sessionBox: SessionBox,
        maxFrameBytes: Int,
        sleep: @Sendable (UInt64) async throws -> Void
    ) async {
        var wait: UInt64 = 5
        while !Task.isCancelled {
            do {
                guard let (address, store, epoch) = await address() else {
                    try await sleep(1_000_000_000)
                    continue
                }
                if Task.isCancelled { return }
                guard let rawExchange = exchange(address: address, headers: store.headers),
                      let request = requests.request(rawExchange) else {
                    try await sleep(1_000_000_000)
                    continue
                }
                if Task.isCancelled { return }
                guard let session = sessionBox.activeSession() else { return }
                if Task.isCancelled { return }
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    let streamTask = bytes.task
                    defer { streamTask.cancel() }
                    if Task.isCancelled { return }
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                        throw URLError(.badServerResponse)
                    }
                    try await withTaskCancellationHandler {
                        var decoder = FrameDecoder(maxFrameBytes: maxFrameBytes)
                        for try await byte in bytes {
                            if Task.isCancelled { return }
                            if let event = try decoder.append(byte) {
                                wait = 5
                                await feed(event, store, epoch)
                                if Task.isCancelled { return }
                            }
                        }
                    } onCancel: {
                        streamTask.cancel()
                    }
                }
                if Task.isCancelled { return }
                wait = 5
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

    /// Normalizes SSE line endings (`\r\n`, `\r`, `\n`), strips at most one
    /// leading UTF-8 BOM at the start of the stream per the EventSource spec,
    /// and emits each non-empty event once its blank-line delimiter arrives.
    ///
    /// Enforces `maxFrameBytes` on the normalized frame buffer so malformed,
    /// stalled, or oversized frames throw `StreamError.frameTooLarge` instead
    /// of growing unboundedly, and releases excess backing storage after frames
    /// whose buffer exceeded `retainedCapacityLimit`. Trailing bytes without a
    /// closing blank line are dropped when the stream ends.
    struct FrameDecoder: Sendable {
        private enum BOMState: Sendable {
            case start
            case matchedEF
            case matchedEFBB
            case done
        }

        let maxFrameBytes: Int
        let retainedCapacityLimit: Int
        private var buffer: [UInt8] = []
        private var sawCR = false
        private var bomState: BOMState = .start

        init(
            maxFrameBytes: Int = StreamClient.defaultMaxFrameBytes,
            retainedCapacityLimit: Int = StreamClient.retainedBufferCapacityLimit
        ) {
            self.maxFrameBytes = maxFrameBytes > 0 ? maxFrameBytes : StreamClient.defaultMaxFrameBytes
            self.retainedCapacityLimit = max(0, retainedCapacityLimit)
        }

        var bufferCapacity: Int {
            buffer.capacity
        }

        mutating func append(_ byte: UInt8) throws -> String? {
            switch bomState {
            case .done:
                return try appendByte(byte)
            case .start:
                if byte == 0xEF {
                    bomState = .matchedEF
                    return nil
                }
                bomState = .done
                return try appendByte(byte)
            case .matchedEF:
                if byte == 0xBB {
                    bomState = .matchedEFBB
                    return nil
                }
                bomState = .done
                _ = try appendByte(0xEF)
                return try appendByte(byte)
            case .matchedEFBB:
                bomState = .done
                if byte == 0xBF {
                    return nil
                }
                _ = try appendByte(0xEF)
                _ = try appendByte(0xBB)
                return try appendByte(byte)
            }
        }

        private mutating func appendByte(_ byte: UInt8) throws -> String? {
            if byte == 10 {
                if sawCR {
                    sawCR = false
                    return nil
                }
                return try appendNewline()
            }
            if byte == 13 {
                sawCR = true
                return try appendNewline()
            }
            sawCR = false
            try appendBounded(byte)
            return nil
        }

        private mutating func appendNewline() throws -> String? {
            guard !buffer.isEmpty else { return nil }
            try appendBounded(10)
            guard buffer.count >= 2, buffer[buffer.count - 2] == 10 else { return nil }
            let frame = String(decoding: buffer, as: UTF8.self)
            let keepCapacity = buffer.capacity <= retainedCapacityLimit
            buffer.removeAll(keepingCapacity: keepCapacity)
            return frame
        }

        private mutating func appendBounded(_ byte: UInt8) throws {
            guard buffer.count < maxFrameBytes else {
                resetReleasingStorage()
                throw StreamError.frameTooLarge(limit: maxFrameBytes)
            }
            buffer.append(byte)
        }

        private mutating func resetReleasingStorage() {
            buffer.removeAll(keepingCapacity: false)
            sawCR = false
        }
    }
}
