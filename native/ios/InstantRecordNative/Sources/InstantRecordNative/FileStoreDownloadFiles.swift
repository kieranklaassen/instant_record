import Foundation

extension FileStore {
    // MARK: - Download Files & Chunks

    enum DownloadStart: Sendable {
        case cached(URL)
        case finished(URL)
        case ready(meta: StoredMeta, folder: URL, partialURL: URL)
    }

    struct ChunkRequestStep: Sendable {
        let request: URLRequest
        let from: Int64
        let expected: Int
        let to: Int64
    }

    enum ChunkOutcome: Sendable {
        case inProgress(meta: StoredMeta, progress: TransferProgress)
        case finished(url: URL, progress: TransferProgress)
    }

    func applyDownloadChunk(
        body: Data,
        response: HTTPURLResponse,
        meta currentMeta: StoredMeta,
        chunk: ChunkRequestStep,
        folder: URL,
        partialURL: URL
    ) throws -> ChunkOutcome {
        if response.statusCode == 404 {
            dropRecord(type: currentMeta.type, id: currentMeta.id)
        }
        try requireFile(response, type: currentMeta.type, id: currentMeta.id)

        let nextReceived: Int64
        switch response.statusCode {
        case 200:
            guard Int64(body.count) == currentMeta.size else {
                throw FileStoreError.unexpectedPieceSize(expected: Int(clamping: currentMeta.size), actual: body.count)
            }
            try writeDownloadPiece(body, at: 0, truncate: true, to: partialURL)
            nextReceived = currentMeta.size
        case 206:
            try Self.validateContentRange(
                response.value(forHTTPHeaderField: "Content-Range"),
                expectedFrom: chunk.from,
                expectedTo: chunk.to,
                expectedTotal: currentMeta.size
            )
            guard body.count == chunk.expected else {
                throw FileStoreError.unexpectedPieceSize(expected: chunk.expected, actual: body.count)
            }
            try writeDownloadPiece(body, at: chunk.from, truncate: false, to: partialURL)
            nextReceived = chunk.to + 1
        default:
            throw FileStoreError.httpError(status: response.statusCode, message: nil)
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

    func prepareDownloadFiles(meta initialMeta: StoredMeta, dropExisting: Bool) throws -> DownloadStart {
        var meta = initialMeta
        if dropExisting {
            dropRecord(type: meta.type, id: meta.id)
        }
        guard let folder = recordFolderURL(type: meta.type, id: meta.id) else {
            throw FileStoreError.invalidRecord(type: meta.type, id: meta.id)
        }
        let partialURL = partialURL(in: folder)

        let existingPartialSize = try Self.existingRegularFileSizeNoFollow(at: partialURL)
        let diskSize = existingPartialSize ?? 0
        let committed = max(0, min(meta.received, min(diskSize, meta.size)))
        meta.received = committed

        try ensureRoom(for: meta, bytesToWrite: meta.size - meta.received)

        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        if existingPartialSize == nil {
            try Self.createEmptyFile(at: partialURL)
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
        try writeMeta(meta, in: folder)
        return .ready(meta: meta, folder: folder, partialURL: partialURL)
    }

    func parseDownloadHead(_ headResponse: HTTPURLResponse, type: String, id: String) throws -> StoredMeta {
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

    private func finishDownloadFile(meta initialMeta: StoredMeta, folder: URL, partialURL: URL) throws -> URL {
        let contentURL = try keepPartial(partialURL, in: folder)
        var meta = initialMeta
        meta.complete = true
        meta.usedAt = now().timeIntervalSince1970
        try writeMeta(meta, in: folder)
        return contentURL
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
}
