import Foundation

extension FileStore {
    private struct UploadStanding: Decodable, Sendable {
        let complete: Bool
        let offset: Int64
        let chunkSize: Int?

        enum CodingKeys: String, CodingKey {
            case complete, offset
            case chunkSize = "chunk_size"
        }
    }

    private struct ErrorPayload: Decodable, Sendable {
        let error: String?
        let chunkSize: Int?

        enum CodingKeys: String, CodingKey {
            case error
            case chunkSize = "chunk_size"
        }
    }

    private struct SyncDriver: Sendable {
        let token: UUID
        let client: FileHTTPClient
        let chunkSize: Int
        let getStore: @Sendable () -> FileStore?
    }

    private struct UploadContext: Sendable {
        let meta: StoredMeta
        let attemptToken: UUID
        let uploadToken: String
        let syncToken: UUID
    }

    private enum StandingCheck: Sendable {
        case invalidated
        case notReady
        case standing(UploadStanding)
    }

    private enum UploadRequestStep: Sendable {
        case invalidated
        case request(URLRequest)
    }

    private enum PutReplyStep: Sendable {
        case invalidated
        case waiting
        case shrinkChunk(Int)
        case retryOffset(offset: Int64, step: Int)
        case advance(offset: Int64, step: Int, complete: Bool)
    }

    private enum BeginUploadResult: Sendable {
        case started(ActiveUpload)
        case skipped(replacementWaiting: Bool)
        case syncInactive(waiting: Int)
    }

    private enum UploadAttemptResolution: Sendable {
        case uploaded
        case waiting
        case invalidated(replacementWaiting: Bool)
        case syncCancelled(waiting: Int)
        case failed
    }

    // MARK: - Sync Coordination

    func joinOrStartSync() async -> FileSyncResult {
        if Task.isCancelled {
            return FileSyncResult(sent: 0, waiting: waitingUploadCount())
        }
        let waiterToken = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                registerSyncWaiter(waiterToken: waiterToken, continuation: continuation)
            }
        } onCancel: {
            Task { [weak self] in
                await self?.cancelSyncWaiter(waiterToken: waiterToken)
            }
        }
    }

    func scheduleAutoSync() {
        if var existing = activeSync {
            existing.syncAgain = true
            existing.hasAutoSync = true
            activeSync = existing
            return
        }
        startSync(waiterToken: nil, continuation: nil, hasAutoSync: true)
    }

    private func registerSyncWaiter(
        waiterToken: UUID,
        continuation: CheckedContinuation<FileSyncResult, Never>
    ) {
        if Task.isCancelled {
            continuation.resume(returning: FileSyncResult(sent: 0, waiting: waitingUploadCount()))
            return
        }
        if var existing = activeSync {
            existing.syncAgain = true
            existing.waiters[waiterToken] = continuation
            activeSync = existing
            return
        }
        startSync(waiterToken: waiterToken, continuation: continuation, hasAutoSync: false)
    }

    private func startSync(
        waiterToken: UUID?,
        continuation: CheckedContinuation<FileSyncResult, Never>?,
        hasAutoSync: Bool
    ) {
        let token = UUID()
        let driver = SyncDriver(
            token: token,
            client: client,
            chunkSize: chunkSize,
            getStore: { [weak self] in self }
        )
        let task = Task<Void, Never> {
            await Self.runSyncLoop(driver)
        }
        var waiters: [UUID: CheckedContinuation<FileSyncResult, Never>] = [:]
        if let waiterToken, let continuation {
            waiters[waiterToken] = continuation
        }
        activeSync = ActiveSync(
            token: token,
            task: task,
            waiters: waiters,
            hasAutoSync: hasAutoSync,
            syncAgain: false,
            sent: 0
        )
    }

    func cancelSyncWaiter(waiterToken: UUID) {
        guard var active = activeSync,
              let continuation = active.waiters.removeValue(forKey: waiterToken) else {
            return
        }
        let partial = FileSyncResult(sent: active.sent, waiting: waitingUploadCount())
        activeSync = active
        if active.waiters.isEmpty && !active.hasAutoSync {
            cancelActiveSync(active)
        }
        continuation.resume(returning: partial)
    }

    private func cancelActiveSync(_ active: ActiveSync) {
        let removed = detachActiveSync(token: active.token)
        active.task.cancel()
        if let upload = activeUpload, upload.syncToken == active.token {
            invalidateUpload(upload)
        }
        if let removed {
            resumeSyncWaiters(removed, waiting: waitingUploadCount())
        }
    }

    private func detachActiveSync(token: UUID) -> ActiveSync? {
        guard let active = activeSync, active.token == token else { return nil }
        activeSync = nil
        return active
    }

    private func resumeSyncWaiters(_ active: ActiveSync, waiting: Int) {
        guard !active.waiters.isEmpty else { return }
        let result = FileSyncResult(sent: active.sent, waiting: waiting)
        for continuation in active.waiters.values {
            continuation.resume(returning: result)
        }
    }

    func isSyncActive(token: UUID) -> Bool {
        activeSync?.token == token && !Task.isCancelled
    }

    func cancelUpload(forKey key: String) {
        guard let active = activeUpload, active.key == key else { return }
        invalidateUpload(active)
    }

    func cancelUploads(where isGone: (String, String) -> Bool) {
        guard let active = activeUpload, isGone(active.type, active.id) else { return }
        invalidateUpload(active)
    }

    func invalidateUpload(_ active: ActiveUpload) {
        invalidatedUploadTokens.insert(active.token)
        if activeUpload?.token == active.token {
            activeUpload = nil
        }
        active.task.cancel()
    }

    func isUploadActive(token: UUID) -> Bool {
        !invalidatedUploadTokens.contains(token) && !Task.isCancelled
    }

    func ensureUploadActive(token: UUID) throws {
        guard isUploadActive(token: token) else {
            throw CancellationError()
        }
    }

    // MARK: - Sync Loop

    private static func runSyncLoop(_ driver: SyncDriver) async {
        var lastWaiting = 0
        while !Task.isCancelled {
            guard let waiting = await driver.getStore()?.beginSyncPass(token: driver.token) else {
                break
            }
            lastWaiting = await drainPass(waiting: waiting, driver: driver)
            guard await driver.getStore()?.finishSyncPass(token: driver.token, lastWaiting: lastWaiting) == true else {
                return
            }
        }
        await driver.getStore()?.finalizeCancelledSync(token: driver.token, lastWaiting: lastWaiting)
    }

    private func beginSyncPass(token: UUID) -> [StoredMeta]? {
        guard var active = activeSync, active.token == token, !Task.isCancelled else {
            return nil
        }
        active.syncAgain = false
        activeSync = active
        return waitingMetas()
    }

    private func finishSyncPass(token: UUID, lastWaiting: Int) -> Bool {
        guard let active = activeSync, active.token == token else {
            return false
        }
        if !Task.isCancelled && active.syncAgain {
            return true
        }
        activeSync = nil
        resumeSyncWaiters(active, waiting: lastWaiting)
        return false
    }

    private func finalizeCancelledSync(token: UUID, lastWaiting: Int) {
        guard let active = detachActiveSync(token: token) else { return }
        resumeSyncWaiters(active, waiting: lastWaiting)
    }

    private static func drainPass(waiting: [StoredMeta], driver: SyncDriver) async -> Int {
        var left = 0
        for (index, meta) in waiting.enumerated() {
            if Task.isCancelled {
                return await driver.getStore()?.waitingUploadCount() ?? left
            }
            guard let beginResult = await driver.getStore()?.beginUploadAttempt(meta: meta, driver: driver) else {
                return left
            }
            let active: ActiveUpload
            switch beginResult {
            case let .syncInactive(waitingCount):
                return waitingCount
            case let .skipped(replacementWaiting):
                if replacementWaiting { left += 1 }
                continue
            case let .started(started):
                active = started
            }

            let attemptResult: Result<UploadOutcome, Error>
            do {
                let outcome = try await withTaskCancellationHandler {
                    try await active.task.value
                } onCancel: {
                    active.task.cancel()
                }
                attemptResult = .success(outcome)
            } catch {
                attemptResult = .failure(error)
            }

            guard let resolution = await driver.getStore()?.finishUploadAttempt(
                token: active.token,
                meta: meta,
                syncToken: driver.token,
                result: attemptResult
            ) else {
                return left
            }
            switch resolution {
            case .uploaded:
                break
            case .waiting:
                left += 1
            case let .invalidated(replacementWaiting):
                if replacementWaiting { left += 1 }
            case let .syncCancelled(waitingCount):
                return waitingCount
            case .failed:
                left += waiting.count - index
                return left
            }
        }
        return left
    }

    private func beginUploadAttempt(meta: StoredMeta, driver: SyncDriver) -> BeginUploadResult {
        guard isSyncActive(token: driver.token) else {
            return .syncInactive(waiting: waitingUploadCount())
        }
        guard let key = Self.recordKey(meta.type, meta.id),
              let uploadToken = meta.upload,
              isCurrent(meta) else {
            return .skipped(replacementWaiting: hasWaitingRecord(type: meta.type, id: meta.id))
        }
        let context = UploadContext(
            meta: meta,
            attemptToken: UUID(),
            uploadToken: uploadToken,
            syncToken: driver.token
        )
        let task = Task<UploadOutcome, Error> {
            try await Self.sendFile(context, driver: driver)
        }
        let active = ActiveUpload(
            token: context.attemptToken,
            syncToken: driver.token,
            key: key,
            type: meta.type,
            id: meta.id,
            task: task
        )
        activeUpload = active
        return .started(active)
    }

    private func finishUploadAttempt(
        token: UUID,
        meta: StoredMeta,
        syncToken: UUID,
        result: Result<UploadOutcome, Error>
    ) -> UploadAttemptResolution {
        if activeUpload?.token == token {
            activeUpload = nil
        }
        let wasInvalidated = invalidatedUploadTokens.remove(token) != nil

        if !isSyncActive(token: syncToken) || Task.isCancelled {
            return .syncCancelled(waiting: waitingUploadCount())
        }
        if wasInvalidated {
            return .invalidated(replacementWaiting: hasWaitingRecord(type: meta.type, id: meta.id))
        }
        switch result {
        case .success(.uploaded):
            return .uploaded
        case .success(.waiting):
            return .waiting
        case .success(.invalidated):
            return .invalidated(replacementWaiting: hasWaitingRecord(type: meta.type, id: meta.id))
        case .failure:
            return .failed
        }
    }

    // MARK: - Per-File Upload

    private static func sendFile(_ context: UploadContext, driver: SyncDriver) async throws -> UploadOutcome {
        guard let standingStep = try await driver.getStore()?.prepareUploadStandingRequest(context) else {
            throw CancellationError()
        }
        guard case let .request(standingRequest) = standingStep else {
            return .invalidated
        }

        let (standingData, standingResponse) = try await driver.client.send(standingRequest)

        guard let standingCheck = try await driver.getStore()?.processUploadStanding(
            data: standingData,
            response: standingResponse,
            context: context
        ) else {
            throw CancellationError()
        }
        let initial: UploadStanding
        switch standingCheck {
        case .invalidated:
            return .invalidated
        case .notReady:
            return .waiting
        case let .standing(value):
            initial = value
        }

        var complete = initial.complete
        var offset = initial.offset
        var step = Self.narrowed(driver.chunkSize, to: initial.chunkSize)
        var turns = 0

        while !complete {
            let maxTurns = Int(ceil(Double(context.meta.size) / Double(step))) + 8
            guard turns <= maxTurns else { throw FileStoreError.uploadStalled }
            turns += 1

            guard let putStep = try await driver.getStore()?.prepareUploadChunkRequest(
                context,
                offset: offset,
                step: step
            ) else {
                throw CancellationError()
            }
            guard case let .request(putRequest) = putStep else {
                return .invalidated
            }

            let (replyData, replyResponse) = try await driver.client.send(putRequest)

            guard let replyStep = try await driver.getStore()?.processUploadPutReply(
                data: replyData,
                response: replyResponse,
                context: context,
                step: step
            ) else {
                throw CancellationError()
            }
            switch replyStep {
            case .invalidated:
                return .invalidated
            case .waiting:
                return .waiting
            case let .shrinkChunk(smaller):
                step = smaller
            case let .retryOffset(nextOffset, nextStep):
                offset = nextOffset
                step = nextStep
            case let .advance(nextOffset, nextStep, nextComplete):
                offset = nextOffset
                step = nextStep
                complete = nextComplete
            }
        }

        guard let outcome = try await driver.getStore()?.completeUpload(context) else {
            throw CancellationError()
        }
        return outcome
    }

    private func prepareUploadStandingRequest(_ context: UploadContext) throws -> UploadRequestStep {
        try ensureUploadActive(token: context.attemptToken)
        guard isCurrent(context.meta),
              fileURL(forType: context.meta.type, id: context.meta.id, touch: false) != nil else {
            return .invalidated
        }
        guard context.meta.size > 0 else {
            throw FileStoreError.emptyFile
        }
        return .request(try request(
            "GET",
            type: context.meta.type,
            id: context.meta.id,
            query: [("upload", context.uploadToken)],
            suffix: "/upload"
        ))
    }

    private func processUploadStanding(
        data: Data,
        response: HTTPURLResponse,
        context: UploadContext
    ) throws -> StandingCheck {
        try ensureUploadActive(token: context.attemptToken)
        guard isCurrent(context.meta) else { return .invalidated }
        if response.statusCode == 404 {
            return .notReady
        }
        try requireSuccess(response)
        let standing = try JSONDecoder().decode(UploadStanding.self, from: data)
        try Self.validateUploadOffset(standing.offset, fileSize: context.meta.size, complete: standing.complete)
        return .standing(standing)
    }

    private func prepareUploadChunkRequest(
        _ context: UploadContext,
        offset: Int64,
        step: Int
    ) throws -> UploadRequestStep {
        try ensureUploadActive(token: context.attemptToken)
        guard isCurrent(context.meta),
              let contentURL = fileURL(forType: context.meta.type, id: context.meta.id, touch: false) else {
            return .invalidated
        }
        let length = Int(min(Int64(step), context.meta.size - offset))
        let pieceData = try readSlice(from: contentURL, offset: offset, length: length)
        var putRequest = try request(
            "PUT",
            type: context.meta.type,
            id: context.meta.id,
            query: [("upload", context.uploadToken), ("offset", String(offset)), ("size", String(context.meta.size))]
        )
        putRequest.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        putRequest.httpBody = pieceData
        return .request(putRequest)
    }

    private func processUploadPutReply(
        data: Data,
        response: HTTPURLResponse,
        context: UploadContext,
        step: Int
    ) async throws -> PutReplyStep {
        try ensureUploadActive(token: context.attemptToken)
        guard isCurrent(context.meta) else { return .invalidated }

        switch response.statusCode {
        case 404:
            return .waiting
        case 400, 413, 415, 422:
            let payload = try? JSONDecoder().decode(ErrorPayload.self, from: data)
            if response.statusCode == 413 {
                let smaller = Self.narrowed(step, to: payload?.chunkSize)
                if smaller < step {
                    return .shrinkChunk(smaller)
                }
            }
            let reason = payload?.error ?? "refused (\(response.statusCode))"
            if try await mark(
                type: context.meta.type,
                id: context.meta.id,
                upload: context.uploadToken,
                attemptToken: context.attemptToken,
                mutate: { $0.failed = reason }
            ) {
                emit(.failed(type: context.meta.type, id: context.meta.id, reason: reason))
                return .waiting
            }
            return .invalidated
        case 409, 200..<300:
            let standing = try JSONDecoder().decode(UploadStanding.self, from: data)
            let nextComplete = response.statusCode == 409 ? false : standing.complete
            try Self.validateUploadOffset(standing.offset, fileSize: context.meta.size, complete: nextComplete)
            let nextStep = Self.narrowed(step, to: standing.chunkSize)
            if response.statusCode == 409 {
                return .retryOffset(offset: standing.offset, step: nextStep)
            }
            emit(.progress(
                type: context.meta.type,
                id: context.meta.id,
                transferred: min(standing.offset, context.meta.size),
                size: context.meta.size
            ))
            return .advance(offset: standing.offset, step: nextStep, complete: nextComplete)
        default:
            throw FileStoreError.httpError(status: response.statusCode, message: nil)
        }
    }

    private func completeUpload(_ context: UploadContext) async throws -> UploadOutcome {
        try ensureUploadActive(token: context.attemptToken)
        guard try await mark(
            type: context.meta.type,
            id: context.meta.id,
            upload: context.uploadToken,
            attemptToken: context.attemptToken,
            mutate: { $0.uploaded = true }
        ) else {
            return .invalidated
        }
        if var active = activeSync, active.token == context.syncToken {
            active.sent += 1
            activeSync = active
        }
        emit(.uploaded(type: context.meta.type, id: context.meta.id))
        return .uploaded
    }
}
