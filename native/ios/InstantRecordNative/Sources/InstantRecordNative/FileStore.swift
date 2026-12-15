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

    let client: FileHTTPClient
    private let autoSync: Bool
    private let touchInterval: TimeInterval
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
        self.endpoint = endpoint.hasSuffix("/") ? String(endpoint.dropLast()) : endpoint
        self.scope = scope?.isEmpty == true ? nil : scope
        self.chunkSize = chunkSize
        self.budget = budget
        self.autoSync = autoSync
        self.client = client ?? TransportFileHTTPClient(transport: transport)
        self.touchInterval = touchInterval.isFinite && touchInterval >= 0 ? touchInterval : Self.defaultTouchInterval
        self.now = now
    }

    deinit {
        activeSync?.task.cancel()
        activeUpload?.task.cancel()
        for active in downloads.values {
            active.task.cancel()
        }
    }

    // MARK: - Writing

    /// Store `data` locally as the file for `(type, id)` and mark it waiting for upload.
    @discardableResult
    public func attach(
        type: String,
        id: String,
        data: Data,
        filename: String = "",
        contentType: String = "application/octet-stream",
        pinned: Bool = false
    ) async throws -> AttachedFile {
        try Self.requireValidKey(type: type, id: id)
        guard !data.isEmpty else { throw FileStoreError.emptyFile }
        let size = Int64(data.count)
        return try await attachStream(
            type: type,
            id: id,
            size: size,
            filename: filename,
            contentType: contentType,
            pinned: pinned
        ) { partialURL in
            try data.write(to: partialURL, options: .atomic)
            return size
        }
    }

    /// Stream an existing local file URL into the store in chunk-sized reads so
    /// large files are never buffered whole in memory.
    @discardableResult
    public func attach(
        type: String,
        id: String,
        fileURL sourceURL: URL,
        filename: String? = nil,
        contentType: String = "application/octet-stream",
        pinned: Bool = false
    ) async throws -> AttachedFile {
        try Self.requireValidKey(type: type, id: id)
        let attributes = try fileManager.attributesOfItem(atPath: sourceURL.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else { throw FileStoreError.emptyFile }
        let resolvedName = filename ?? sourceURL.lastPathComponent
        return try await attachStream(
            type: type,
            id: id,
            size: size,
            filename: resolvedName,
            contentType: contentType,
            pinned: pinned
        ) { partialURL in
            try self.streamFile(from: sourceURL, to: partialURL)
        }
    }

    internal func attachStream(
        type: String,
        id: String,
        size: Int64,
        filename: String,
        contentType: String,
        pinned: Bool,
        writePartial: @Sendable (URL) async throws -> Int64
    ) async throws -> AttachedFile {
        guard let key = Self.recordKey(type, id) else {
            throw FileStoreError.invalidRecord(type: type, id: id)
        }
        let timestamp = now().timeIntervalSince1970
        var meta = StoredMeta(
            type: type,
            id: id,
            name: filename,
            contentType: contentType,
            size: size,
            piece: chunkSize,
            received: 0,
            upload: Self.uploadToken(),
            complete: false,
            uploaded: false,
            pinned: pinned,
            failed: nil,
            addedAt: timestamp,
            usedAt: timestamp
        )

        let attached = try await withRecordLock(key) { () async throws -> AttachedFile in
            if readMeta(type: type, id: id) != nil {
                throw FileStoreError.alreadyAttached(type: type, id: id)
            }
            try ensureRoom(for: meta, bytesToWrite: size)
            do {
                dropRecord(type: type, id: id)
                let folder = try createRecordFolder(type: type, id: id)
                try writeMeta(meta, in: folder)
                let partialURL = partialURL(in: folder)
                let written = try await writePartial(partialURL)
                guard written > 0 else {
                    throw FileStoreError.emptyFile
                }
                if written != meta.size {
                    let initialSize = meta.size
                    meta.size = written
                    if written > initialSize {
                        try ensureRoom(for: meta, bytesToWrite: written)
                    }
                }
                let contentURL = try keepPartial(partialURL, in: folder)
                meta.received = written
                meta.complete = true
                try writeMeta(meta, in: folder)
                return AttachedFile(
                    filename: meta.name,
                    contentType: meta.contentType,
                    byteSize: meta.size,
                    localURL: contentURL
                )
            } catch {
                dropRecord(type: type, id: id)
                throw error
            }
        }

        emit(.added(type: type, id: id))
        if autoSync {
            scheduleAutoSync()
        }
        return attached
    }

    // MARK: - Reading

    /// Returns the local file URL if the complete file is cached on disk, else nil.
    /// Never touches the network.
    public func fileURL(forType type: String, id: String, touch: Bool = true) -> URL? {
        guard let folder = recordFolderURL(type: type, id: id),
              var meta = readMeta(in: folder, includeTorn: false),
              meta.complete else { return nil }
        let contentURL = contentURL(in: folder)
        guard fileManager.fileExists(atPath: contentURL.path) else { return nil }
        if touch {
            let timestamp = now().timeIntervalSince1970
            if timestamp - meta.usedAt > touchInterval {
                meta.usedAt = timestamp
                try? writeMeta(meta, in: folder)
            }
        }
        return contentURL
    }

    /// Returns the file's bytes if cached locally, else nil. Never touches the network.
    public func get(type: String, id: String, touch: Bool = true) throws -> Data? {
        guard let url = fileURL(forType: type, id: id, touch: touch) else { return nil }
        return try Data(contentsOf: url)
    }

    /// Returns the file's bytes from local cache, or fetches it from the server in
    /// chunks and caches it. If the store's budget cannot accommodate caching the
    /// file even after evicting droppable files, it still returns the bytes read
    /// from the server without keeping them on disk.
    public func open(
        type: String,
        id: String,
        onProgress: (@Sendable (TransferProgress) -> Void)? = nil
    ) async throws -> Data {
        try Task.checkCancellation()
        try Self.requireValidKey(type: type, id: id)
        if let local = try get(type: type, id: id) {
            return local
        }
        do {
            let url = try await download(type: type, id: id, onProgress: onProgress)
            try Task.checkCancellation()
            return try Data(contentsOf: url)
        } catch FileStoreError.noRoom {
            return try await fetchWholeUncached(type: type, id: id)
        }
    }

    /// Returns the local cached URL for `(type, id)`, downloading it in resumable
    /// chunks from the server if not already cached. Concurrent callers for the
    /// same record share a single download.
    public func download(
        type: String,
        id: String,
        onProgress: (@Sendable (TransferProgress) -> Void)? = nil
    ) async throws -> URL {
        try Task.checkCancellation()
        guard let key = Self.recordKey(type, id) else {
            throw FileStoreError.invalidRecord(type: type, id: id)
        }
        if let local = fileURL(forType: type, id: id) {
            return local
        }
        return try await joinOrStartDownload(key: key, type: type, id: id, onProgress: onProgress)
    }

    func isDownloading(_ key: String) -> Bool {
        downloads[key] != nil
    }

    func cancelDownload(forKey key: String) {
        guard let active = downloads[key] else { return }
        invalidateDownload(key: key, active: active)
    }

    func cancelDownloads(where isGone: (String, String) -> Bool) {
        for (key, active) in downloads where isGone(active.type, active.id) {
            invalidateDownload(key: key, active: active)
        }
    }

    func invalidateDownload(key: String, active: ActiveDownload) {
        invalidatedDownloadTokens.insert(active.token)
        let removed = downloads[key]?.token == active.token ? downloads.removeValue(forKey: key) : nil
        active.task.cancel()
        removed?.waiters.values.forEach { $0.continuation.resume(throwing: CancellationError()) }
    }

    func cancelDownloadWaiter(key: String, waiterToken: UUID) {
        guard var active = downloads[key],
              let waiter = active.waiters.removeValue(forKey: waiterToken) else { return }
        downloads[key] = active
        if active.waiters.isEmpty {
            invalidateDownload(key: key, active: active)
        }
        waiter.continuation.resume(throwing: CancellationError())
    }

    func ensureDownloadActive(token: UUID) throws {
        if invalidatedDownloadTokens.contains(token) || Task.isCancelled {
            throw CancellationError()
        }
    }

    func notifyDownloadProgress(key: String, token: UUID, progress: TransferProgress) {
        guard let active = downloads[key], active.token == token else { return }
        for waiter in active.waiters.values {
            waiter.onProgress?(progress)
        }
    }

    // MARK: - Introspection

    public func stat(type: String, id: String) -> FileMetadata? {
        readMeta(type: type, id: id)?.shown()
    }

    public func list() -> [FileMetadata] {
        allMetas().map { $0.shown() }
    }

    public func usage() -> StorageUsage {
        let metas = allMetas()
        let held = metas.filter(\.complete)
        let waiting = held.filter { !$0.uploaded }
        return StorageUsage(
            files: held.count,
            bytes: metas.reduce(0) { $0 + $1.size },
            waiting: waiting.count,
            waitingBytes: waiting.reduce(0) { $0 + $1.size }
        )
    }

    // MARK: - Keeping & Evicting

    @discardableResult
    public func pin(type: String, id: String) async throws -> Bool {
        try await mark(type: type, id: id) { $0.pinned = true }
    }

    @discardableResult
    public func unpin(type: String, id: String) async throws -> Bool {
        try await mark(type: type, id: id) { $0.pinned = false }
    }

    public func remove(type: String, id: String) async {
        guard let key = Self.recordKey(type, id) else { return }
        cancelDownload(forKey: key)
        cancelUpload(forKey: key)
        await withRecordLock(key) {
            cancelDownload(forKey: key)
            cancelUpload(forKey: key)
            dropRecord(type: type, id: id)
        }
        emit(.removed(type: type, id: id))
    }

    @discardableResult
    public func prune(type: String, keepingIds: Set<String>) async -> Int {
        await removeAll { $0 == type && !keepingIds.contains($1) }
    }

    @discardableResult
    public func clear(type: String? = nil) async -> Int {
        await removeAll { recordType, _ in type == nil || recordType == type }
    }

    /// Evict torn partials and already-uploaded, unpinned files (torn partials
    /// first, then incomplete downloads, then least recently used) until at
    /// least `bytes` are freed. Returns bytes freed.
    @discardableResult
    public func free(bytes: Int64) -> Int64 {
        evict(bytes: bytes, keeping: nil)
    }

    /// Remove torn partials left behind by an interrupted `attach`.
    @discardableResult
    public func tidy() -> Int {
        let dead = allMetas(includeTorn: true).filter(\.torn)
        var removed = 0
        for meta in dead {
            guard let key = Self.recordKey(meta.type, meta.id),
                  tryLockRecord(key) else { continue }
            defer { unlockRecord(key) }
            if let current = readMeta(type: meta.type, id: meta.id, includeTorn: true),
               current.torn {
                dropRecord(type: meta.type, id: meta.id)
                removed += 1
            }
        }
        return removed
    }

    // MARK: - Uploading

    /// Upload all complete, non-failed files the server does not hold yet, oldest
    /// first. Concurrent calls coalesce into one pass and loop again if called
    /// mid-pass.
    public func sync() async -> FileSyncResult {
        await joinOrStartSync()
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

    public func serverURL(type: String, id: String, query: [(String, String)] = [], suffix: String = "") -> URL? {
        guard Self.hasValidKey(type: type, id: id) else { return nil }
        let base = "\(endpoint)/files/\(Self.urlSegment(type))/\(Self.urlSegment(id))\(suffix)"
        guard var components = URLComponents(string: base) else { return nil }
        var items: [URLQueryItem] = []
        if let scope {
            items.append(URLQueryItem(name: "scope", value: scope))
        }
        for (name, value) in query {
            items.append(URLQueryItem(name: name, value: value))
        }
        if !items.isEmpty {
            components.queryItems = items
        }
        return components.url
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

    func emit(_ event: FileEvent) {
        for listener in listeners.values {
            listener(event)
        }
    }
}
