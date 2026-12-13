import Foundation

extension FileStore {
    private struct UploadStanding: Decodable {
        let complete: Bool
        let offset: Int64
        let chunkSize: Int?

        enum CodingKeys: String, CodingKey {
            case complete, offset
            case chunkSize = "chunk_size"
        }
    }

    private struct ErrorPayload: Decodable {
        let error: String?
        let chunkSize: Int?

        enum CodingKeys: String, CodingKey {
            case error
            case chunkSize = "chunk_size"
        }
    }

    // MARK: - Downloading

    func performDownload(
        type: String,
        id: String,
        onProgress: (@Sendable (TransferProgress) -> Void)?
    ) async throws -> URL {
        guard let key = Self.recordKey(type, id) else {
            throw FileStoreError.invalidRecord(type: type, id: id)
        }
        let localURL = try await withRecordLock(key) { () async throws -> URL in
            if let existing = fileURL(forType: type, id: id) {
                return existing
            }

            var meta = try await resolveDownloadMeta(type: type, id: id)
            let folder = try createRecordFolder(type: type, id: id)
            let partialURL = partialURL(in: folder)

            let diskSize = fileSize(at: partialURL)
            let committed = max(0, min(meta.received, min(diskSize, meta.size)))
            meta.received = committed

            do {
                try ensureRoom(for: meta, bytesToWrite: meta.size - meta.received)
            } catch {
                dropRecord(type: type, id: id)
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

            while meta.received < meta.size {
                let step = meta.piece > 0 ? meta.piece : chunkSize
                let from = meta.received
                let expected = Int(min(Int64(step), meta.size - from))
                let to = from + Int64(expected) - 1

                var getRequest = try request("GET", type: type, id: id)
                getRequest.setValue("bytes=\(from)-\(to)", forHTTPHeaderField: "Range")
                let (body, response) = try await client.send(getRequest)
                if response.statusCode == 404 {
                    dropRecord(type: type, id: id)
                }
                try requireFile(response, type: type, id: id)

                let nextReceived: Int64
                if response.statusCode == 200 {
                    guard Int64(body.count) == meta.size else {
                        throw FileStoreError.unexpectedPieceSize(expected: Int(clamping: meta.size), actual: body.count)
                    }
                    try writeDownloadPiece(body, at: 0, truncate: true, to: partialURL)
                    nextReceived = meta.size
                } else {
                    guard body.count == expected else {
                        throw FileStoreError.unexpectedPieceSize(expected: expected, actual: body.count)
                    }
                    try writeDownloadPiece(body, at: from, truncate: false, to: partialURL)
                    nextReceived = to + 1
                }

                meta.received = nextReceived
                try writeMeta(meta, in: folder)

                onProgress?(TransferProgress(transferred: meta.received, size: meta.size))
                emit(.progress(type: type, id: id, transferred: meta.received, size: meta.size))
            }

            let contentURL = try keepPartial(partialURL, in: folder)
            meta.complete = true
            meta.usedAt = now().timeIntervalSince1970
            try writeMeta(meta, in: folder)
            return contentURL
        }

        emit(.fetched(type: type, id: id))
        return localURL
    }

    private func resolveDownloadMeta(type: String, id: String) async throws -> StoredMeta {
        if var existing = readMeta(type: type, id: id),
           existing.uploaded && !existing.complete && existing.size > 0 {
            if existing.piece <= 0 {
                existing.piece = chunkSize
            }
            return existing
        }

        let headRequest = try request("HEAD", type: type, id: id)
        let (_, headResponse) = try await client.send(headRequest)
        try requireFile(headResponse, type: type, id: id)
        let size = headResponse.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init) ?? 0
        guard size > 0 else {
            throw FileStoreError.httpError(status: headResponse.statusCode, message: "The server gave no size for \(type) \(id)")
        }
        let contentType = headResponse.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
        let advertised = headResponse.value(forHTTPHeaderField: "X-Instant-Record-Chunk-Size").flatMap(Int.init)
        let timestamp = now().timeIntervalSince1970
        dropRecord(type: type, id: id)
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
        try Self.requireValidKey(type: type, id: id)
        let (data, response) = try await client.send(request("GET", type: type, id: id))
        try requireFile(response, type: type, id: id)
        return data
    }

    // MARK: - Uploading

    func drain() async -> FileSyncResult {
        let waiting = allMetas()
            .filter { $0.complete && !$0.uploaded && $0.failed == nil }
            .sorted { $0.addedAt < $1.addedAt }
        var sent = 0
        var left = 0
        for meta in waiting {
            do {
                if try await sendFile(meta) {
                    sent += 1
                } else {
                    left += 1
                }
            } catch {
                // Offline or transient server failure: stop this pass and leave
                // this file plus the remainder waiting.
                left = waiting.count - sent
                break
            }
        }
        return FileSyncResult(sent: sent, waiting: left)
    }

    /// Answers whether the server now holds the file. A file removed on the way,
    /// or replaced by another attached to the same record, is let go of: what
    /// comes of it says nothing about the file that is here now.
    private func sendFile(_ meta: StoredMeta) async throws -> Bool {
        guard let contentURL = fileURL(forType: meta.type, id: meta.id, touch: false),
              let uploadToken = meta.upload else {
            return false
        }
        guard meta.size > 0 else {
            throw FileStoreError.emptyFile
        }
        guard let initial = try await fetchUploadStanding(for: meta, uploadToken: uploadToken) else {
            return false
        }
        var complete = initial.complete
        var offset = initial.offset
        var step = Self.narrowed(chunkSize, to: initial.chunkSize)

        var turns = 0
        while !complete {
            guard isCurrent(meta) else { return false }
            let maxTurns = Int(ceil(Double(meta.size) / Double(step))) + 8
            guard turns <= maxTurns else { throw FileStoreError.uploadStalled }
            turns += 1

            let length = Int(min(Int64(step), meta.size - offset))
            let pieceData = try readSlice(from: contentURL, offset: offset, length: length)
            var putRequest = try request(
                "PUT",
                type: meta.type,
                id: meta.id,
                query: [("upload", uploadToken), ("offset", String(offset)), ("size", String(meta.size))]
            )
            putRequest.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            putRequest.httpBody = pieceData

            let (replyData, replyResponse) = try await client.send(putRequest)
            switch replyResponse.statusCode {
            case 404:
                return false
            case 400, 413, 415, 422:
                let payload = try? JSONDecoder().decode(ErrorPayload.self, from: replyData)
                if replyResponse.statusCode == 413 {
                    let smaller = Self.narrowed(step, to: payload?.chunkSize)
                    if smaller < step {
                        step = smaller
                        continue
                    }
                }
                let reason = payload?.error ?? "refused (\(replyResponse.statusCode))"
                if try await mark(type: meta.type, id: meta.id, upload: uploadToken, mutate: { $0.failed = reason }) {
                    emit(.failed(type: meta.type, id: meta.id, reason: reason))
                }
                return false
            case 409, 200..<300:
                let standing = try JSONDecoder().decode(UploadStanding.self, from: replyData)
                let nextComplete = replyResponse.statusCode == 409 ? false : standing.complete
                try Self.validateUploadOffset(standing.offset, fileSize: meta.size, complete: nextComplete)
                offset = standing.offset
                step = Self.narrowed(step, to: standing.chunkSize)
                if replyResponse.statusCode == 409 { continue }
                complete = nextComplete
                if isCurrent(meta) {
                    emit(.progress(type: meta.type, id: meta.id, transferred: min(offset, meta.size), size: meta.size))
                }
            default:
                throw FileStoreError.httpError(status: replyResponse.statusCode, message: nil)
            }
        }

        guard try await mark(type: meta.type, id: meta.id, upload: uploadToken, mutate: { $0.uploaded = true }) else {
            return false
        }
        emit(.uploaded(type: meta.type, id: meta.id))
        return true
    }

    private func fetchUploadStanding(for meta: StoredMeta, uploadToken: String) async throws -> UploadStanding? {
        let standingRequest = try request(
            "GET",
            type: meta.type,
            id: meta.id,
            query: [("upload", uploadToken)],
            suffix: "/upload"
        )
        let (standingData, standingResponse) = try await client.send(standingRequest)
        if standingResponse.statusCode == 404 {
            return nil
        }
        try requireSuccess(standingResponse)
        let standing = try JSONDecoder().decode(UploadStanding.self, from: standingData)
        try Self.validateUploadOffset(standing.offset, fileSize: meta.size, complete: standing.complete)
        return standing
    }

    // MARK: - HTTP & Transfer Helpers

    private func request(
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

    private func requireSuccess(_ response: HTTPURLResponse) throws {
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
    private static func narrowed(_ step: Int, to advertised: Int?) -> Int {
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
