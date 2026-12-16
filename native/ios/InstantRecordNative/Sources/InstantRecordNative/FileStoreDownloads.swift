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

    private enum InitialDownloadStep: Sendable {
        case done(URL)
        case ready(meta: StoredMeta, folder: URL, partialURL: URL)
        case needsHead(URLRequest)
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
}
