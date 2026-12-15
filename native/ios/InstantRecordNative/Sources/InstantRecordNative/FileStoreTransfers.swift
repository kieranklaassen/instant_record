import Foundation

extension FileStore {
    // MARK: - Downloading

    private struct DownloadDriver: Sendable {
        let key: String
        let token: UUID
        let type: String
        let id: String
        let client: FileHTTPClient
        let getStore: @Sendable () -> FileStore?
    }

    private enum DownloadStart: Sendable {
        case cached(URL)
        case finished(URL)
        case ready(meta: StoredMeta, folder: URL, partialURL: URL)
    }

    private enum InitialDownloadStep: Sendable {
        case done(URL)
        case ready(meta: StoredMeta, folder: URL, partialURL: URL)
        case needsHead(URLRequest)
    }

    private struct ChunkRequestStep: Sendable {
        let request: URLRequest
        let from: Int64
        let expected: Int
        let to: Int64
    }

    private enum ChunkOutcome: Sendable {
        case inProgress(meta: StoredMeta, progress: TransferProgress)
        case finished(url: URL, progress: TransferProgress)
    }

    private enum ChunkStep: Sendable {
        case inProgress(StoredMeta)
        case finished(URL)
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
            Task { [weak self] in
                await self?.cancelDownloadWaiter(key: key, waiterToken: waiterToken)
            }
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
        let driver = DownloadDriver(
            key: key,
            token: token,
            type: type,
            id: id,
            client: client,
            getStore: { [weak self] in self }
        )
        let task = Task<Void, Never> {
            await Self.runDownload(driver)
        }
        downloads[key] = ActiveDownload(token: token, type: type, id: id, task: task, waiters: [waiterToken: waiter])
    }

    private static func runDownload(_ driver: DownloadDriver) async {
        let result: Result<URL, Error>
        do {
            result = .success(try await performDownload(driver))
        } catch {
            result = .failure(error)
        }
        await driver.getStore()?.finishDownload(key: driver.key, token: driver.token, result: result)
    }

    private func finishDownload(key: String, token: UUID, result: Result<URL, Error>) {
        let finalResult: Result<URL, Error>
        switch result {
        case .success:
            finalResult = result
        case let .failure(error):
            finalResult = .failure((invalidatedDownloadTokens.contains(token) || Task.isCancelled) ? CancellationError() : error)
        }
        let removed = downloads[key]?.token == token ? downloads.removeValue(forKey: key) : nil
        invalidatedDownloadTokens.remove(token)
        removed?.waiters.values.forEach { $0.continuation.resume(with: finalResult) }
    }

    private static func performDownload(_ driver: DownloadDriver) async throws -> URL {
        guard let initialStep = try await driver.getStore()?.beginDownload(driver) else {
            throw CancellationError()
        }

        var meta: StoredMeta
        let folder: URL
        let partialURL: URL

        switch initialStep {
        case let .done(url):
            return url
        case let .ready(preparedMeta, preparedFolder, preparedPartialURL):
            meta = preparedMeta
            folder = preparedFolder
            partialURL = preparedPartialURL
        case let .needsHead(headRequest):
            let (_, headResponse) = try await driver.client.send(headRequest)
            guard let headState = try await driver.getStore()?.completeDownloadHead(
                driver,
                response: headResponse
            ) else {
                throw CancellationError()
            }
            switch headState {
            case let .cached(url), let .finished(url):
                return url
            case let .ready(preparedMeta, preparedFolder, preparedPartialURL):
                meta = preparedMeta
                folder = preparedFolder
                partialURL = preparedPartialURL
            }
        }

        while true {
            guard let chunk = try await driver.getStore()?.prepareDownloadChunkRequest(driver, meta: meta) else {
                throw CancellationError()
            }
            let (body, response) = try await driver.client.send(chunk.request)
            guard let step = try await driver.getStore()?.completeDownloadChunk(
                driver,
                chunk: chunk,
                body: body,
                response: response,
                meta: meta,
                folder: folder,
                partialURL: partialURL
            ) else {
                throw CancellationError()
            }

            switch step {
            case let .inProgress(updated):
                meta = updated
            case let .finished(url):
                return url
            }
        }
    }

    private func beginDownload(_ driver: DownloadDriver) async throws -> InitialDownloadStep {
        try ensureDownloadActive(token: driver.token)
        if let local = try await withRecordLock(driver.key, { () throws -> DownloadStart? in
            try ensureDownloadActive(token: driver.token)
            if let existing = fileURL(forType: driver.type, id: driver.id) {
                return .cached(existing)
            }
            if var existing = readMeta(type: driver.type, id: driver.id),
               existing.uploaded && !existing.complete && existing.size > 0 {
                if existing.piece <= 0 {
                    existing.piece = chunkSize
                }
                return try prepareDownloadFiles(meta: existing, dropExisting: false)
            }
            return nil
        }) {
            switch local {
            case let .cached(url):
                return .done(url)
            case let .finished(url):
                emit(.fetched(type: driver.type, id: driver.id))
                return .done(url)
            case let .ready(meta, folder, partialURL):
                return .ready(meta: meta, folder: folder, partialURL: partialURL)
            }
        }

        try ensureDownloadActive(token: driver.token)
        return .needsHead(try request("HEAD", type: driver.type, id: driver.id))
    }

    private func completeDownloadHead(
        _ driver: DownloadDriver,
        response: HTTPURLResponse
    ) async throws -> DownloadStart {
        try ensureDownloadActive(token: driver.token)
        let headMeta = try parseDownloadHead(response, type: driver.type, id: driver.id)
        let state = try await withRecordLock(driver.key) { () throws -> DownloadStart in
            try ensureDownloadActive(token: driver.token)
            if let existing = fileURL(forType: driver.type, id: driver.id) {
                return .cached(existing)
            }
            return try prepareDownloadFiles(meta: headMeta, dropExisting: true)
        }
        if case .finished = state {
            emit(.fetched(type: driver.type, id: driver.id))
        }
        return state
    }

    private func prepareDownloadChunkRequest(
        _ driver: DownloadDriver,
        meta: StoredMeta
    ) throws -> ChunkRequestStep {
        try ensureDownloadActive(token: driver.token)
        let step = meta.piece > 0 ? meta.piece : chunkSize
        let from = meta.received
        let expected = Int(min(Int64(step), meta.size - from))
        let to = from + Int64(expected) - 1

        var getRequest = try request("GET", type: driver.type, id: driver.id)
        getRequest.setValue("bytes=\(from)-\(to)", forHTTPHeaderField: "Range")
        return ChunkRequestStep(request: getRequest, from: from, expected: expected, to: to)
    }

    private func completeDownloadChunk(
        _ driver: DownloadDriver,
        chunk: ChunkRequestStep,
        body: Data,
        response: HTTPURLResponse,
        meta currentMeta: StoredMeta,
        folder: URL,
        partialURL: URL
    ) async throws -> ChunkStep {
        try ensureDownloadActive(token: driver.token)
        let outcome = try await withRecordLock(driver.key) { () throws -> ChunkOutcome in
            try ensureDownloadActive(token: driver.token)
            return try applyDownloadChunk(
                body: body,
                response: response,
                meta: currentMeta,
                chunk: chunk,
                folder: folder,
                partialURL: partialURL
            )
        }

        switch outcome {
        case let .inProgress(updated, progress):
            notifyDownloadProgress(key: driver.key, token: driver.token, progress: progress)
            emit(.progress(type: driver.type, id: driver.id, transferred: progress.transferred, size: progress.size))
            return .inProgress(updated)
        case let .finished(url, progress):
            notifyDownloadProgress(key: driver.key, token: driver.token, progress: progress)
            emit(.progress(type: driver.type, id: driver.id, transferred: progress.transferred, size: progress.size))
            emit(.fetched(type: driver.type, id: driver.id))
            return .finished(url)
        }
    }

    private func applyDownloadChunk(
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
        guard let folder = recordFolderURL(type: meta.type, id: meta.id) else {
            throw FileStoreError.invalidRecord(type: meta.type, id: meta.id)
        }
        let partialURL = partialURL(in: folder)

        let diskSize = fileSize(at: partialURL)
        let committed = max(0, min(meta.received, min(diskSize, meta.size)))
        meta.received = committed

        try ensureRoom(for: meta, bytesToWrite: meta.size - meta.received)

        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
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

    private func parseDownloadHead(_ headResponse: HTTPURLResponse, type: String, id: String) throws -> StoredMeta {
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

    private static func validateContentRange(
        _ header: String?,
        expectedFrom: Int64,
        expectedTo: Int64,
        expectedTotal: Int64
    ) throws {
        guard let rawHeader = header else {
            throw FileStoreError.httpError(
                status: 206,
                message: "Missing Content-Range (expected bytes \(expectedFrom)-\(expectedTo)/\(expectedTotal))"
            )
        }
        guard let parsed = parseContentRange(rawHeader),
              parsed.from == expectedFrom,
              parsed.to == expectedTo,
              parsed.total == expectedTotal else {
            throw FileStoreError.httpError(
                status: 206,
                message: "Unexpected Content-Range '\(rawHeader)' (expected bytes \(expectedFrom)-\(expectedTo)/\(expectedTotal))"
            )
        }
    }

    private static func parseContentRange(_ header: String) -> (from: Int64, to: Int64, total: Int64)? {
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard let space = trimmed.firstIndex(of: " ") else { return nil }
        let unit = trimmed[..<space]
        guard unit.lowercased() == "bytes" else { return nil }
        let spec = trimmed[trimmed.index(after: space)...]
        let slashParts = spec.split(separator: "/", omittingEmptySubsequences: false)
        guard slashParts.count == 2 else { return nil }
        let dashParts = slashParts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard dashParts.count == 2 else { return nil }
        guard let from = parseNonNegativeDecimal(dashParts[0]),
              let to = parseNonNegativeDecimal(dashParts[1]),
              let total = parseNonNegativeDecimal(slashParts[1]),
              from <= to,
              to < total else {
            return nil
        }
        return (from: from, to: to, total: total)
    }

    private static func parseNonNegativeDecimal(_ slice: Substring) -> Int64? {
        guard !slice.isEmpty,
              slice.utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }) else {
            return nil
        }
        return Int64(slice)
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
