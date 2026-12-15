import Foundation

extension FileStore {
    // MARK: - Downloading

    private enum DownloadStart {
        case cached(URL)
        case finished(URL)
        case ready(meta: StoredMeta, folder: URL, partialURL: URL)
    }

    private enum ChunkOutcome {
        case inProgress(meta: StoredMeta, progress: TransferProgress)
        case finished(url: URL, progress: TransferProgress)
    }

    func joinOrStartDownload(
        key: String,
        type: String,
        id: String,
        onProgress: (@Sendable (TransferProgress) -> Void)?
    ) async throws -> URL {
        try Task.checkCancellation()
        let waiterToken = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                registerDownloadWaiter(
                    key: key, type: type, id: id, waiterToken: waiterToken,
                    onProgress: onProgress, continuation: continuation
                )
            }
        } onCancel: {
            Task { await self.cancelDownloadWaiter(key: key, waiterToken: waiterToken) }
        }
    }

    private func registerDownloadWaiter(
        key: String, type: String, id: String, waiterToken: UUID,
        onProgress: (@Sendable (TransferProgress) -> Void)?,
        continuation: CheckedContinuation<URL, Error>
    ) {
        if Task.isCancelled {
            continuation.resume(throwing: CancellationError())
            return
        }
        if let local = fileURL(forType: type, id: id) {
            continuation.resume(returning: local)
            return
        }
        let waiter = DownloadWaiter(onProgress: onProgress, continuation: continuation)
        if var existing = downloads[key] {
            existing.waiters[waiterToken] = waiter
            downloads[key] = existing
            return
        }
        let token = UUID()
        let task = Task<Void, Never> { await self.runDownload(key: key, token: token, type: type, id: id) }
        downloads[key] = ActiveDownload(token: token, type: type, id: id, task: task, waiters: [waiterToken: waiter])
    }

    private func runDownload(key: String, token: UUID, type: String, id: String) async {
        let result: Result<URL, Error>
        do {
            result = .success(try await performDownload(key: key, token: token, type: type, id: id))
        } catch {
            result = .failure((invalidatedDownloadTokens.contains(token) || Task.isCancelled) ? CancellationError() : error)
        }
        let removed = downloads[key]?.token == token ? downloads.removeValue(forKey: key) : nil
        invalidatedDownloadTokens.remove(token)
        removed?.waiters.values.forEach { $0.continuation.resume(with: result) }
    }

    private func performDownload(key: String, token: UUID, type: String, id: String) async throws -> URL {
        let state = try await resolveDownloadState(key: key, token: token, type: type, id: id)
        var meta: StoredMeta
        let folder: URL
        let partialURL: URL

        switch state {
        case let .cached(url):
            return url
        case let .finished(url):
            emit(.fetched(type: type, id: id))
            return url
        case let .ready(preparedMeta, preparedFolder, preparedPartialURL):
            meta = preparedMeta
            folder = preparedFolder
            partialURL = preparedPartialURL
        }

        while true {
            try ensureDownloadActive(token: token)
            let step = meta.piece > 0 ? meta.piece : chunkSize
            let from = meta.received
            let expected = Int(min(Int64(step), meta.size - from))
            let to = from + Int64(expected) - 1

            var getRequest = try request("GET", type: type, id: id)
            getRequest.setValue("bytes=\(from)-\(to)", forHTTPHeaderField: "Range")
            let (body, response) = try await client.send(getRequest)
            try ensureDownloadActive(token: token)

            let currentMeta = meta
            let outcome = try await withRecordLock(key) { () throws -> ChunkOutcome in
                try ensureDownloadActive(token: token)
                return try applyDownloadChunk(
                    body: body,
                    response: response,
                    meta: currentMeta,
                    from: from,
                    expected: expected,
                    to: to,
                    folder: folder,
                    partialURL: partialURL
                )
            }

            switch outcome {
            case let .inProgress(updated, progress):
                meta = updated
                notifyDownloadProgress(key: key, token: token, progress: progress)
                emit(.progress(type: type, id: id, transferred: progress.transferred, size: progress.size))
            case let .finished(url, progress):
                notifyDownloadProgress(key: key, token: token, progress: progress)
                emit(.progress(type: type, id: id, transferred: progress.transferred, size: progress.size))
                emit(.fetched(type: type, id: id))
                return url
            }
        }
    }

    private func resolveDownloadState(
        key: String,
        token: UUID,
        type: String,
        id: String
    ) async throws -> DownloadStart {
        try ensureDownloadActive(token: token)
        if let local = try await withRecordLock(key, { () throws -> DownloadStart? in
            try ensureDownloadActive(token: token)
            if let existing = fileURL(forType: type, id: id) {
                return .cached(existing)
            }
            if var existing = readMeta(type: type, id: id),
               existing.uploaded && !existing.complete && existing.size > 0 {
                if existing.piece <= 0 {
                    existing.piece = chunkSize
                }
                return try prepareDownloadFiles(meta: existing, dropExisting: false)
            }
            return nil
        }) {
            return local
        }

        let headMeta = try await fetchDownloadHead(token: token, type: type, id: id)
        return try await withRecordLock(key) { () throws -> DownloadStart in
            try ensureDownloadActive(token: token)
            if let existing = fileURL(forType: type, id: id) {
                return .cached(existing)
            }
            return try prepareDownloadFiles(meta: headMeta, dropExisting: true)
        }
    }

    private func applyDownloadChunk(
        body: Data,
        response: HTTPURLResponse,
        meta currentMeta: StoredMeta,
        from: Int64,
        expected: Int,
        to: Int64,
        folder: URL,
        partialURL: URL
    ) throws -> ChunkOutcome {
        if response.statusCode == 404 {
            dropRecord(type: currentMeta.type, id: currentMeta.id)
        }
        try requireFile(response, type: currentMeta.type, id: currentMeta.id)

        let nextReceived: Int64
        if response.statusCode == 200 {
            guard Int64(body.count) == currentMeta.size else {
                throw FileStoreError.unexpectedPieceSize(expected: Int(clamping: currentMeta.size), actual: body.count)
            }
            try writeDownloadPiece(body, at: 0, truncate: true, to: partialURL)
            nextReceived = currentMeta.size
        } else {
            guard body.count == expected else {
                throw FileStoreError.unexpectedPieceSize(expected: expected, actual: body.count)
            }
            try writeDownloadPiece(body, at: from, truncate: false, to: partialURL)
            nextReceived = to + 1
        }

        var updated = currentMeta
        if let onDisk = readMeta(in: folder, includeTorn: false) {
            updated.pinned = onDisk.pinned
        }
        updated.received = nextReceived
        let progress = TransferProgress(transferred: updated.received, size: updated.size)

        if updated.received >= updated.size {
            let contentURL = try finishDownloadFile(meta: updated, folder: folder, partialURL: partialURL)
            return .finished(url: contentURL, progress: progress)
        }
        try writeMeta(updated, in: folder)
        return .inProgress(meta: updated, progress: progress)
    }

    private func finishDownloadFile(meta initialMeta: StoredMeta, folder: URL, partialURL: URL) throws -> URL {
        let contentURL = try keepPartial(partialURL, in: folder)
        var meta = initialMeta
        meta.complete = true
        meta.usedAt = now().timeIntervalSince1970
        try writeMeta(meta, in: folder)
        return contentURL
    }

    private func prepareDownloadFiles(meta initialMeta: StoredMeta, dropExisting: Bool) throws -> DownloadStart {
        var meta = initialMeta
        if dropExisting {
            dropRecord(type: meta.type, id: meta.id)
        }
        let folder = try createRecordFolder(type: meta.type, id: meta.id)
        let partialURL = partialURL(in: folder)

        let diskSize = fileSize(at: partialURL)
        let committed = max(0, min(meta.received, min(diskSize, meta.size)))
        meta.received = committed

        do {
            try ensureRoom(for: meta, bytesToWrite: meta.size - meta.received)
        } catch {
            dropRecord(type: meta.type, id: meta.id)
            throw error
        }

        try writeMeta(meta, in: folder)
        if !fileManager.fileExists(atPath: partialURL.path) {
            fileManager.createFile(atPath: partialURL.path, contents: nil)
        }
        if diskSize > committed {
            let handle = try FileHandle(forUpdating: partialURL)
            defer { try? handle.close() }
            try handle.truncate(atOffset: UInt64(committed))
        }
        if meta.received >= meta.size {
            let contentURL = try finishDownloadFile(meta: meta, folder: folder, partialURL: partialURL)
            return .finished(contentURL)
        }
        return .ready(meta: meta, folder: folder, partialURL: partialURL)
    }

    private func fetchDownloadHead(token: UUID, type: String, id: String) async throws -> StoredMeta {
        try ensureDownloadActive(token: token)
        let headRequest = try request("HEAD", type: type, id: id)
        let (_, headResponse) = try await client.send(headRequest)
        try ensureDownloadActive(token: token)
        try requireFile(headResponse, type: type, id: id)
        let size = headResponse.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init) ?? 0
        guard size > 0 else {
            throw FileStoreError.httpError(status: headResponse.statusCode, message: "The server gave no size for \(type) \(id)")
        }
        let contentType = headResponse.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
        let advertised = headResponse.value(forHTTPHeaderField: "X-Instant-Record-Chunk-Size").flatMap(Int.init)
        let timestamp = now().timeIntervalSince1970
        return StoredMeta(
            type: type,
            id: id,
            name: "",
            contentType: contentType,
            size: size,
            piece: Self.narrowed(chunkSize, to: advertised),
            received: 0,
            upload: nil,
            complete: false,
            uploaded: true,
            pinned: false,
            failed: nil,
            addedAt: timestamp,
            usedAt: timestamp
        )
    }

    private func writeDownloadPiece(_ data: Data, at offset: Int64, truncate: Bool, to partialURL: URL) throws {
        let handle = try FileHandle(forUpdating: partialURL)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: data)
        if truncate {
            try handle.truncate(atOffset: UInt64(data.count))
        }
        try handle.synchronize()
    }

    func fetchWholeUncached(type: String, id: String) async throws -> Data {
        try Task.checkCancellation()
        try Self.requireValidKey(type: type, id: id)
        let (data, response): (Data, HTTPURLResponse)
        do {
            (data, response) = try await client.send(request("GET", type: type, id: id))
        } catch {
            try Task.checkCancellation()
            throw error
        }
        try Task.checkCancellation()
        try requireFile(response, type: type, id: id)
        return data
    }

    internal func downloadProgressListenerCount(type: String, id: String) -> Int {
        guard let key = Self.recordKey(type, id) else { return 0 }
        return downloads[key]?.waiters.values.filter { $0.onProgress != nil }.count ?? 0
    }

    // MARK: - HTTP & Transfer Helpers

    func request(
        _ method: String,
        type: String,
        id: String,
        query: [(String, String)] = [],
        suffix: String = ""
    ) throws -> URLRequest {
        guard let url = serverURL(type: type, id: id, query: query, suffix: suffix) else {
            throw FileStoreError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        return request
    }

    func requireSuccess(_ response: HTTPURLResponse) throws {
        guard (200..<300).contains(response.statusCode) else {
            throw FileStoreError.httpError(status: response.statusCode, message: nil)
        }
    }

    private func requireFile(_ response: HTTPURLResponse, type: String, id: String) throws {
        if response.statusCode == 404 {
            throw FileStoreError.fileMissing(type: type, id: id)
        }
        try requireSuccess(response)
    }

    /// The server may ask for smaller pieces, never larger ones.
    static func narrowed(_ step: Int, to advertised: Int?) -> Int {
        guard let advertised, advertised > 0 else { return step }
        return min(step, advertised)
    }

    internal static func validateUploadOffset(_ offset: Int64, fileSize: Int64, complete: Bool) throws {
        if complete {
            guard offset >= 0 else {
                throw FileStoreError.invalidUploadOffset(offset: offset, size: fileSize)
            }
            return
        }
        guard offset >= 0 && offset < fileSize else {
            throw FileStoreError.invalidUploadOffset(offset: offset, size: fileSize)
        }
    }
}
