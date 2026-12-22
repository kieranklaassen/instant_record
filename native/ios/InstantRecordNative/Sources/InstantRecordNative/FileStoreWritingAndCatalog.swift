import Foundation

extension FileStore {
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
        try Task.checkCancellation()
        try Self.requireValidKey(type: type, id: id)
        let size = try Self.regularFileSize(at: sourceURL)
        guard size > 0 else { throw FileStoreError.emptyFile }
        let resolvedName = filename ?? sourceURL.lastPathComponent
        return try await attachStream(
            type: type,
            id: id,
            size: size,
            filename: resolvedName,
            contentType: contentType,
            pinned: pinned,
            checkCancellation: true
        ) { partialURL in
            try await self.streamFileOffActor(from: sourceURL, to: partialURL)
        }
    }

    internal func attachStream(
        type: String,
        id: String,
        size: Int64,
        filename: String,
        contentType: String,
        pinned: Bool,
        checkCancellation: Bool = false,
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
            if checkCancellation {
                try Task.checkCancellation()
            }
            if isDownloading(key) || readMeta(type: type, id: id) != nil {
                throw FileStoreError.alreadyAttached(type: type, id: id)
            }
            try ensureRoom(for: meta, bytesToWrite: size)
            do {
                dropRecord(type: type, id: id)
                let folder = try createRecordFolder(type: type, id: id)
                try writeMeta(meta, in: folder)
                let partialURL = partialURL(in: folder)
                let written = try await writePartial(partialURL)
                if checkCancellation {
                    try Task.checkCancellation()
                }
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
            bytes: metas.reduce(Int64(0)) { Self.saturatingAdd($0, max(0, $1.size)) },
            waiting: waiting.count,
            waitingBytes: waiting.reduce(Int64(0)) { Self.saturatingAdd($0, max(0, $1.size)) }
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
}
