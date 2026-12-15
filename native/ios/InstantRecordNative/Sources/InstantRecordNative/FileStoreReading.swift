import Foundation

extension FileStore {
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

    // MARK: - Download Coordination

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
}
