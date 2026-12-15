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

    struct UploadContext: Sendable {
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

    // MARK: - Per-File Upload

    static func sendFile(_ context: UploadContext, driver: SyncDriver) async throws -> UploadOutcome {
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
