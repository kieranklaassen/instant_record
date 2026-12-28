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
}
