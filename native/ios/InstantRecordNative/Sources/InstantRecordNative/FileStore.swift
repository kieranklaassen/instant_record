import Foundation

/// Disk-backed chunked file store for `sync_file` models on iOS and macOS.
///
/// Mirrors `frontend/files.js` and speaks directly to `InstantRecord::FilesController`:
/// - `attach` writes a record's bytes locally first (offline-safe) and queues
///   them for background chunked upload via `PUT <endpoint>/files/:type/:id`.
/// - `sync` uploads waiting files in proxy-safe chunks (512 KiB by default,
///   negotiated down if the server advertises a smaller `chunk_size`), resuming
///   interrupted transfers via `GET .../upload`.
/// - `open` / `download` reads locally when cached, or fetches via `Range`
///   requests and keeps partial progress across interruptions.
/// - Past `budget`, already-uploaded and unpinned files are evicted least
///   recently used first; unuploaded and pinned files are never dropped.
public actor FileStore {
    /// Default chunk size (512 KiB), safely below common 1-2 MB reverse-proxy
    /// request body limits.
    public static let defaultChunkSize = 512 * 1024
    public static let defaultTouchInterval: TimeInterval = 60

    private static let rootFolderName = "instant-record-files"

    public nonisolated let root: URL
    public nonisolated let endpoint: String
    public nonisolated let scope: String?
    public nonisolated let chunkSize: Int
    public nonisolated let budget: Int64?

    private nonisolated let validatedEndpoint: (origin: Origin, percentEncodedPath: String)?

    let client: FileHTTPClient
    let autoSync: Bool
    let touchInterval: TimeInterval
    let now: @Sendable () -> Date
    let fileManager = FileManager.default

    struct DownloadWaiter {
        let onProgress: (@Sendable (TransferProgress) -> Void)?
        let continuation: CheckedContinuation<URL, Error>
    }

    struct ActiveDownload {
        let token: UUID
        let type: String
        let id: String
        let task: Task<Void, Never>
        var waiters: [UUID: DownloadWaiter]
    }

    struct ActiveSync {
        let token: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<FileSyncResult, Never>]
        var hasAutoSync: Bool
        var syncAgain: Bool
        var sent: Int
    }

    enum UploadOutcome: Sendable {
        case uploaded
        case waiting
        case invalidated
    }

    struct ActiveUpload {
        let token: UUID
        let syncToken: UUID
        let key: String
        let type: String
        let id: String
        let task: Task<UploadOutcome, Error>
    }

    private var listeners: [UUID: @Sendable (FileEvent) -> Void] = [:]
    var downloads: [String: ActiveDownload] = [:]
    var invalidatedDownloadTokens: Set<UUID> = []
    var activeSync: ActiveSync?
    var activeUpload: ActiveUpload?
    var invalidatedUploadTokens: Set<UUID> = []
    private var lockedKeys: Set<String> = []
    private var lockWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    #if DEBUG
    final class StreamTestHookBox: @unchecked Sendable {
        private let lock = NSLock()
        private var onChunkWritten: (@Sendable (Int64) -> Void)?

        func set(_ hook: (@Sendable (Int64) -> Void)?) {
            lock.withLock { onChunkWritten = hook }
        }

        func invoke(written: Int64) {
            let hook = lock.withLock { onChunkWritten }
            hook?(written)
        }
    }

    nonisolated let streamTestHooks = StreamTestHookBox()

    nonisolated func setStreamChunkHook(_ hook: (@Sendable (Int64) -> Void)?) {
        streamTestHooks.set(hook)
    }

    func lockWaiterCount(type: String, id: String) -> Int {
        guard let key = Self.recordKey(type, id) else { return 0 }
        return lockWaiters[key]?.count ?? 0
    }
    #endif

    public init(
        directory: URL,
        endpoint: String,
        scope: String? = nil,
        name: String? = nil,
        chunkSize: Int = FileStore.defaultChunkSize,
        budget: Int64? = nil,
        autoSync: Bool = false,
        transport: Transport = Transport(),
        client: FileHTTPClient? = nil,
        touchInterval: TimeInterval = FileStore.defaultTouchInterval,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        guard chunkSize > 0 else { throw FileStoreError.invalidChunkSize(chunkSize) }
        var base = directory.appendingPathComponent(Self.rootFolderName, isDirectory: true)
        if let name, let safeName = Self.safe(name) {
            base = base.appendingPathComponent("name-\(safeName)", isDirectory: true)
        }
        self.root = base
        let normalizedEndpoint = endpoint.hasSuffix("/") ? String(endpoint.dropLast()) : endpoint
        self.endpoint = normalizedEndpoint
        self.validatedEndpoint = Origin.validatedEndpoint(normalizedEndpoint).map {
            (origin: $0.origin, percentEncodedPath: $0.components.percentEncodedPath)
        }
        self.scope = scope?.isEmpty == true ? nil : scope
        self.chunkSize = chunkSize
        self.budget = budget.map { max(0, $0) }
        self.autoSync = autoSync
        self.client = client ?? TransportFileHTTPClient(transport: transport)
        self.touchInterval = touchInterval.isFinite && touchInterval >= 0 ? touchInterval : Self.defaultTouchInterval
        self.now = now
    }

    deinit {
        activeSync?.task.cancel()
        if let activeSync, !activeSync.waiters.isEmpty {
            let result = FileSyncResult(sent: activeSync.sent, waiting: 0)
            for continuation in activeSync.waiters.values {
                continuation.resume(returning: result)
            }
        }
        activeUpload?.task.cancel()
        for active in downloads.values {
            active.task.cancel()
            for waiter in active.waiters.values {
                waiter.continuation.resume(throwing: CancellationError())
            }
        }
    }

    // MARK: - Events & URLs

    @discardableResult
    public func subscribe(_ listener: @escaping @Sendable (FileEvent) -> Void) -> UUID {
        let token = UUID()
        listeners[token] = listener
        return token
    }

    public func unsubscribe(_ token: UUID) {
        listeners.removeValue(forKey: token)
    }

    func emit(_ event: FileEvent) {
        for listener in listeners.values {
            listener(event)
        }
    }

    public func serverURL(type: String, id: String, query: [(String, String)] = [], suffix: String = "") -> URL? {
        guard Self.hasValidKey(type: type, id: id),
              let validatedEndpoint,
              suffix.isEmpty || Origin.hasSafePathSegments(suffix[...], allowAtSign: false)
        else { return nil }

        let encodedType = Self.urlSegment(type)
        let encodedID = Self.urlSegment(id)
        let expectedPath = "\(validatedEndpoint.percentEncodedPath)/files/\(encodedType)/\(encodedID)\(suffix)"
        let base = "\(endpoint)/files/\(encodedType)/\(encodedID)\(suffix)"
        guard let parsedBase = Origin.validatedComponents(for: base),
              parsedBase.components.percentEncodedPath == expectedPath,
              parsedBase.origin == validatedEndpoint.origin
        else { return nil }

        if scope == nil && query.isEmpty {
            return parsedBase.url
        }

        var components = parsedBase.components
        var items: [URLQueryItem] = []
        if let scope {
            items.append(URLQueryItem(name: "scope", value: scope))
        }
        for (name, value) in query {
            items.append(URLQueryItem(name: name, value: value))
        }
        components.queryItems = items
        guard let finalURL = components.url,
              Origin(finalURL) == validatedEndpoint.origin
        else { return nil }
        return finalURL
    }

    // MARK: - Per-Record Serialization

    func withRecordLock<T>(_ key: String, _ work: () async throws -> T) async rethrows -> T {
        if lockedKeys.contains(key) {
            await withCheckedContinuation { continuation in
                lockWaiters[key, default: []].append(continuation)
            }
        } else {
            lockedKeys.insert(key)
        }
        defer { unlockRecord(key) }
        return try await work()
    }

    func tryLockRecord(_ key: String) -> Bool {
        if lockedKeys.contains(key) { return false }
        lockedKeys.insert(key)
        return true
    }

    func unlockRecord(_ key: String) {
        if var waiters = lockWaiters[key], !waiters.isEmpty {
            let next = waiters.removeFirst()
            if waiters.isEmpty {
                lockWaiters.removeValue(forKey: key)
            } else {
                lockWaiters[key] = waiters
            }
            next.resume()
        } else {
            lockedKeys.remove(key)
        }
    }
}
