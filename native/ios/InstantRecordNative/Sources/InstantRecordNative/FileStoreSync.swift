import Foundation

extension FileStore {
    struct SyncDriver: Sendable {
        let token: UUID
        let client: FileHTTPClient
        let chunkSize: Int
        let getStore: @Sendable () -> FileStore?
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
}
