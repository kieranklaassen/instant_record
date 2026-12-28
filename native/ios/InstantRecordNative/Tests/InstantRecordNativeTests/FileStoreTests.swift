import Foundation
import XCTest
@testable import InstantRecordNative

/// In-memory stand-in for `InstantRecord::FilesController` over `FileHTTPClient`.
final class FakeFilesServer: FileHTTPClient, @unchecked Sendable {
    struct RecordedRequest: Equatable {
        let method: String
        let path: String
        let key: String
        let isUploadCheck: Bool
        let range: String?
        let offset: String?
        let scope: String?
        let authorization: String?
        let bodySize: Int
    }

    private let lock = NSLock()
    var records: Set<String>
    var files: [String: (data: Data, contentType: String)] = [:]
    var partials: [String: Data] = [:]
    var requests: [RecordedRequest] = []
    var offline = false
    var failAfter: Int = .max
    var supportsRanges = true
    var maxSize: Int64 = .max
    var chunkSize: Int?
    var advertiseChunkSize = true
    var onRequest: ((URLRequest) async -> Void)?

    init(records: Set<String> = [], maxSize: Int64 = .max, chunkSize: Int? = nil, advertiseChunkSize: Bool = true) {
        self.records = records
        self.maxSize = maxSize
        self.chunkSize = chunkSize
        self.advertiseChunkSize = advertiseChunkSize
    }

    func hold(type: String, id: String, data: Data, contentType: String = "audio/wav") {
        lock.withLock {
            let key = "\(type)/\(id)"
            records.insert(key)
            files[key] = (data, contentType)
        }
    }

    func asked(_ method: String) -> [RecordedRequest] {
        lock.withLock {
            requests.filter { $0.method == method && !$0.isUploadCheck }
        }
    }

    func clearRequests() {
        lock.withLock { requests.removeAll() }
    }

    func fileData(for key: String) -> Data? {
        lock.withLock { files[key]?.data }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if let hook = onRequest {
            await hook(request)
        }
        guard let url = request.url else {
            throw URLError(.badURL)
        }
        let method = request.httpMethod ?? "GET"
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let query = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let rawPath = components?.percentEncodedPath ?? url.path

        guard let filesRange = rawPath.range(of: "/files/") else {
            return response(url: url, status: 404, body: Data())
        }
        let tail = String(rawPath[filesRange.upperBound...])
        let parts = tail.split(separator: "/").map(String.init)
        guard parts.count >= 2 else {
            return response(url: url, status: 404, body: Data())
        }
        let type = parts[0].removingPercentEncoding ?? parts[0]
        let id = parts[1].removingPercentEncoding ?? parts[1]
        let isUploadCheck = parts.count >= 3 && parts[2] == "upload"
        let key = "\(type)/\(id)"
        let body = request.httpBody ?? Data()

        let shouldFail: Bool = lock.withLock {
            if offline { return true }
            requests.append(RecordedRequest(
                method: method,
                path: rawPath,
                key: key,
                isUploadCheck: isUploadCheck,
                range: request.value(forHTTPHeaderField: "Range"),
                offset: query["offset"],
                scope: query["scope"],
                authorization: request.value(forHTTPHeaderField: "Authorization"),
                bodySize: body.count
            ))
            return requests.count > failAfter
        }
        if shouldFail {
            throw URLError(.notConnectedToInternet)
        }

        if isUploadCheck || method == "PUT" {
            return lock.withLock {
                guard records.contains(key) else {
                    return response(url: url, status: 404, body: Data())
                }
                if let complete = files[key] {
                    return jsonResponse(url: url, status: 200, object: standingJSON(complete: true, offset: Int64(complete.data.count)))
                }
                guard let upload = query["upload"], !upload.isEmpty else {
                    return response(url: url, status: 400, body: Data())
                }
                let partialKey = "\(key).\(upload)"
                let held = partials[partialKey] ?? Data()
                if isUploadCheck {
                    return jsonResponse(url: url, status: 200, object: standingJSON(complete: false, offset: Int64(held.count)))
                }
                guard request.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream" else {
                    return response(url: url, status: 415, body: Data())
                }
                let size = Int64(query["size"] ?? "") ?? 0
                let offset = Int64(query["offset"] ?? "") ?? -1
                if size > maxSize {
                    return jsonResponse(url: url, status: 413, object: ["error": "larger than this server takes"])
                }
                if let limit = chunkSize, body.count > limit {
                    return jsonResponse(url: url, status: 413, object: ["error": "piece larger than this server takes", "chunk_size": limit])
                }
                if offset != Int64(held.count) {
                    return jsonResponse(url: url, status: 409, object: standingJSON(complete: false, offset: Int64(held.count)))
                }
                var grown = held
                grown.append(body)
                if Int64(grown.count) < size {
                    partials[partialKey] = grown
                    return jsonResponse(url: url, status: 200, object: standingJSON(complete: false, offset: Int64(grown.count)))
                }
                partials.removeValue(forKey: partialKey)
                files[key] = (grown, "application/octet-stream")
                return jsonResponse(url: url, status: 200, object: standingJSON(complete: true, offset: Int64(grown.count)))
            }
        }

        return lock.withLock {
            guard records.contains(key), let held = files[key] else {
                return response(url: url, status: 404, body: Data())
            }
            var headers: [String: String] = [
                "Content-Type": held.contentType,
                "Content-Length": String(held.data.count),
            ]
            if let limit = chunkSize, advertiseChunkSize {
                headers["X-Instant-Record-Chunk-Size"] = String(limit)
            }
            if method == "HEAD" {
                return response(url: url, status: 200, headers: headers, body: Data())
            }
            guard supportsRanges, let range = request.value(forHTTPHeaderField: "Range"), range.hasPrefix("bytes=") else {
                return response(url: url, status: 200, headers: headers, body: held.data)
            }
            let bounds = range.dropFirst("bytes=".count).split(separator: "-")
            let from = Int(bounds[0]) ?? 0
            let to = min(Int(bounds[1]) ?? (held.data.count - 1), held.data.count - 1)
            let slice = held.data.subdata(in: from..<(to + 1))
            headers["Content-Range"] = "bytes \(from)-\(to)/\(held.data.count)"
            headers["Content-Length"] = String(slice.count)
            return response(url: url, status: 206, headers: headers, body: slice)
        }
    }

    private func standingJSON(complete: Bool, offset: Int64) -> [String: Any] {
        var payload: [String: Any] = ["complete": complete, "offset": offset]
        if let limit = chunkSize, advertiseChunkSize {
            payload["chunk_size"] = limit
        }
        return payload
    }

    private func jsonResponse(url: URL, status: Int, object: [String: Any]) -> (Data, HTTPURLResponse) {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return response(url: url, status: status, headers: ["Content-Type": "application/json"], body: data)
    }

    private func response(url: URL, status: Int, headers: [String: String] = [:], body: Data) -> (Data, HTTPURLResponse) {
        let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        return (body, http)
    }
}

/// Deterministic manual clock for LRU eviction tests.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: TimeInterval

    init(_ start: TimeInterval = 1_700_000_000) {
        self.current = start
    }

    func now() -> Date {
        lock.withLock { Date(timeIntervalSince1970: current) }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { current += seconds }
    }
}

/// Runs `onReply` after the server has answered and before the store hears it.
final class AfterReplyClient: FileHTTPClient, @unchecked Sendable {
    let server: FakeFilesServer
    var onReply: ((URLRequest) async throws -> Void)?

    init(server: FakeFilesServer) {
        self.server = server
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let reply = try await server.send(request)
        try await onReply?(request)
        return reply
    }
}

/// Captures `FileEvent` values safely across concurrent tasks.
final class EventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [FileEvent] = []

    func record(_ event: FileEvent) {
        lock.withLock { items.append(event) }
    }

    var events: [FileEvent] {
        lock.withLock { items }
    }
}

final class FileStoreTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("instant-record-file-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeStore(
        server: FakeFilesServer = FakeFilesServer(),
        chunkSize: Int = 4,
        budget: Int64? = nil,
        scope: String? = nil,
        name: String? = nil,
        touchInterval: TimeInterval = 0,
        clock: TestClock = TestClock()
    ) throws -> FileStore {
        try FileStore(
            directory: root,
            endpoint: "http://rails.test/instant_record",
            scope: scope,
            name: name,
            chunkSize: chunkSize,
            budget: budget,
            client: server,
            touchInterval: touchInterval,
            now: { clock.now() }
        )
    }

    func testDefaultChunkSizeIsProxySafeAndValidated() throws {
        XCTAssertEqual(512 * 1024, FileStore.defaultChunkSize)
        XCTAssertLessThan(FileStore.defaultChunkSize, 1024 * 1024)

        XCTAssertThrowsError(try FileStore(directory: root, endpoint: "http://rails.test/instant_record", chunkSize: 0)) { error in
            XCTAssertEqual(error as? FileStoreError, .invalidChunkSize(0))
        }
        XCTAssertThrowsError(try FileStore(directory: root, endpoint: "http://rails.test/instant_record", chunkSize: -8)) { error in
            XCTAssertEqual(error as? FileStoreError, .invalidChunkSize(-8))
        }
    }

    func testAttachPersistsLocallyAcrossReloadsAndSupportsStreamingFromFileURL() async throws {
        let server = FakeFilesServer()
        let store = try makeStore(server: server)

        let attached = try await store.attach(
            type: "Clip",
            id: "one",
            data: Data("a take of ten".utf8),
            filename: "take.wav",
            contentType: "audio/wav"
        )
        XCTAssertEqual(attached.filename, "take.wav")
        XCTAssertEqual(attached.contentType, "audio/wav")
        XCTAssertEqual(attached.byteSize, 13)
        XCTAssertEqual(try Data(contentsOf: attached.localURL), Data("a take of ten".utf8))

        let reloaded = try makeStore(server: server)
        let bytes = try await reloaded.get(type: "Clip", id: "one")
        XCTAssertEqual(bytes, Data("a take of ten".utf8))
        let meta = await reloaded.stat(type: "Clip", id: "one")
        XCTAssertEqual(meta?.local, true)
        XCTAssertEqual(meta?.uploaded, false)
        XCTAssertEqual(meta?.size, 13)

        // Streaming attach from an existing disk file URL.
        let sourceURL = root.appendingPathComponent("recording.wav")
        try Data("streamed payload".utf8).write(to: sourceURL)
        let streamed = try await reloaded.attach(type: "Clip", id: "two", fileURL: sourceURL, contentType: "audio/wav")
        XCTAssertEqual(streamed.filename, "recording.wav")
        XCTAssertEqual(streamed.byteSize, 16)
        let streamedBytes = try await reloaded.get(type: "Clip", id: "two")
        XCTAssertEqual(streamedBytes, Data("streamed payload".utf8))
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testAttachRejectsDuplicateAndEmptyFiles() async throws {
        let store = try makeStore()
        try await store.attach(type: "Clip", id: "one", data: Data("first".utf8))

        do {
            try await store.attach(type: "Clip", id: "one", data: Data("second".utf8))
            XCTFail("Expected alreadyAttached error")
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .alreadyAttached(type: "Clip", id: "one"))
        }

        do {
            try await store.attach(type: "Clip", id: "two", data: Data())
            XCTFail("Expected emptyFile error")
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .emptyFile)
        }
        let firstBytes = try await store.get(type: "Clip", id: "one")
        XCTAssertEqual(firstBytes, Data("first".utf8))
    }

    func testAttachedFileUploadsInChunksAndMarksUploaded() async throws {
        let server = FakeFilesServer(records: ["Clip/one"])
        let store = try makeStore(server: server)
        let recorder = EventRecorder()
        _ = await store.subscribe { recorder.record($0) }

        try await store.attach(type: "Clip", id: "one", data: Data("a take of ten".utf8))
        let result = await store.sync()

        XCTAssertEqual(result, FileSyncResult(sent: 1, waiting: 0))
        XCTAssertEqual(server.fileData(for: "Clip/one"), Data("a take of ten".utf8))
        XCTAssertEqual(server.asked("PUT").compactMap(\.offset), ["0", "4", "8", "12"])
        let stat = await store.stat(type: "Clip", id: "one")
        XCTAssertEqual(stat?.uploaded, true)
        XCTAssertTrue(recorder.events.contains(.added(type: "Clip", id: "one")))
        XCTAssertTrue(recorder.events.contains(.uploaded(type: "Clip", id: "one")))

        let before = server.requests.count
        let second = await store.sync()
        XCTAssertEqual(second, FileSyncResult(sent: 0, waiting: 0))
        XCTAssertEqual(server.requests.count, before)
    }

    func testUploadAdaptsToServerAdvertisedAnd413ChunkSizes() async throws {
        let server = FakeFilesServer(records: ["Clip/one"], chunkSize: 3)
        let store = try makeStore(server: server, chunkSize: 8)
        try await store.attach(type: "Clip", id: "one", data: Data("0123456789".utf8))

        let result = await store.sync()
        XCTAssertEqual(result, FileSyncResult(sent: 1, waiting: 0))
        XCTAssertEqual(server.fileData(for: "Clip/one"), Data("0123456789".utf8))
        XCTAssertEqual(server.asked("PUT").compactMap(\.offset), ["0", "3", "6", "9"])

        // When server does not advertise chunk_size on GET /upload, 413 shrinks the step and succeeds.
        let strictServer = FakeFilesServer(records: ["Clip/two"], chunkSize: 3, advertiseChunkSize: false)
        let store2 = try makeStore(server: strictServer, chunkSize: 8)
        try await store2.attach(type: "Clip", id: "two", data: Data("01234567".utf8))

        let result2 = await store2.sync()
        XCTAssertEqual(result2, FileSyncResult(sent: 1, waiting: 0))
        XCTAssertEqual(strictServer.fileData(for: "Clip/two"), Data("01234567".utf8))
        XCTAssertEqual(strictServer.asked("PUT").map(\.bodySize), [8, 3, 3, 2])
    }

    func testUploadWaitsForRecordAndResumesAfterInterruptionAndConflict() async throws {
        let server = FakeFilesServer()
        let store = try makeStore(server: server)
        try await store.attach(type: "Clip", id: "one", data: Data("0123456789abcdef".utf8))

        // Record not on server yet (404).
        let waiting = await store.sync()
        XCTAssertEqual(waiting, FileSyncResult(sent: 0, waiting: 1))
        XCTAssertTrue(server.asked("PUT").isEmpty)

        // Record arrives, connection drops after GET /upload + 2 PUTs.
        server.records.insert("Clip/one")
        server.clearRequests()
        server.failAfter = 3
        let interrupted = await store.sync()
        XCTAssertEqual(interrupted, FileSyncResult(sent: 0, waiting: 1))
        let interruptedStat = await store.stat(type: "Clip", id: "one")
        XCTAssertEqual(interruptedStat?.uploaded, false)

        // Reload and resume from offset 8.
        server.failAfter = .max
        server.clearRequests()
        let resumed = await (try makeStore(server: server)).sync()
        XCTAssertEqual(resumed, FileSyncResult(sent: 1, waiting: 0))
        XCTAssertEqual(server.asked("PUT").compactMap(\.offset), ["8", "12"])
        XCTAssertEqual(server.fileData(for: "Clip/one"), Data("0123456789abcdef".utf8))

        // 409 conflict reconciliation: server advances offset behind our back before first PUT.
        server.records.insert("Clip/raced")
        let store2 = try makeStore(server: server)
        try await store2.attach(type: "Clip", id: "raced", data: Data("0123456789".utf8))
        var injectedConflict = false
        server.onRequest = { request in
            guard request.httpMethod == "PUT", !injectedConflict, let url = request.url,
                  let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let upload = comps.queryItems?.first(where: { $0.name == "upload" })?.value else {
                return
            }
            injectedConflict = true
            server.partials["Clip/raced.\(upload)"] = Data("0123".utf8)
        }
        let reconciled = await store2.sync()
        server.onRequest = nil
        XCTAssertEqual(reconciled, FileSyncResult(sent: 1, waiting: 0))
        XCTAssertEqual(server.fileData(for: "Clip/raced"), Data("0123456789".utf8))
    }

    func testPermanentRefusalMarksFailedAndStopsRetrying() async throws {
        let server = FakeFilesServer(records: ["Clip/one"], maxSize: 8)
        let store = try makeStore(server: server)
        let recorder = EventRecorder()
        _ = await store.subscribe { recorder.record($0) }

        try await store.attach(type: "Clip", id: "one", data: Data("more than eight bytes".utf8))
        let first = await store.sync()
        XCTAssertEqual(first, FileSyncResult(sent: 0, waiting: 1))
        let stat = await store.stat(type: "Clip", id: "one")
        XCTAssertEqual(stat?.failed, "larger than this server takes")
        XCTAssertTrue(recorder.events.contains(.failed(type: "Clip", id: "one", reason: "larger than this server takes")))

        let before = server.requests.count
        let second = await store.sync()
        XCTAssertEqual(second, FileSyncResult(sent: 0, waiting: 0))
        XCTAssertEqual(server.requests.count, before)
        let keptBytes = try await store.get(type: "Clip", id: "one")
        XCTAssertEqual(keptBytes, Data("more than eight bytes".utf8))
    }

    func testFileAttachedAgainDuringAnUploadIsStillSent() async throws {
        // The server took the old file whole, has more of it to come, or refuses it.
        for (id, old) in [("whole", "old"), ("partway", "old bytes"), ("refused", "far too old")] {
            let server = FakeFilesServer(records: ["Clip/\(id)"], maxSize: 9)
            let client = AfterReplyClient(server: server)
            let store = try FileStore(
                directory: root.appendingPathComponent(id),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: client
            )
            let recorder = EventRecorder()
            _ = await store.subscribe { recorder.record($0) }
            try await store.attach(type: "Clip", id: id, data: Data(old.utf8))
            client.onReply = { request in
                guard request.httpMethod == "PUT" else { return }
                client.onReply = nil
                // The record was deleted and made again, so the server let the old file go.
                server.files.removeAll()
                await store.remove(type: "Clip", id: id)
                try await store.attach(type: "Clip", id: id, data: Data("new bytes".utf8))
            }

            let stale = await store.sync()
            XCTAssertEqual(stale, FileSyncResult(sent: 0, waiting: 1), id)
            let added = FileEvent.added(type: "Clip", id: id)
            XCTAssertEqual(recorder.events, [added, .removed(type: "Clip", id: id), added], id)
            let waiting = await store.stat(type: "Clip", id: id)
            XCTAssertEqual(waiting?.uploaded, false, id)
            XCTAssertNil(waiting?.failed, id)
            let freed = await store.free(bytes: 1)
            XCTAssertEqual(freed, 0, id)

            let next = await store.sync()
            XCTAssertEqual(next, FileSyncResult(sent: 1, waiting: 0), id)
            XCTAssertEqual(server.fileData(for: "Clip/\(id)"), Data("new bytes".utf8), id)
        }
    }

    func testDownloadFetchesInChunksCachesOfflineAndResumesAfterCutOff() async throws {
        let server = FakeFilesServer(chunkSize: 4)
        server.hold(type: "Clip", id: "theirs", data: Data("0123456789abcdef".utf8))
        let store = try makeStore(server: server, chunkSize: 16)

        // HEAD + 2 GETs, then cut off.
        server.failAfter = 3
        do {
            _ = try await store.open(type: "Clip", id: "theirs")
            XCTFail("Expected network failure")
        } catch {
            // Expected URLError.notConnectedToInternet
        }
        let incomplete = try await store.get(type: "Clip", id: "theirs")
        XCTAssertNil(incomplete)
        let partialStat = await store.stat(type: "Clip", id: "theirs")
        XCTAssertEqual(partialStat?.local, false)
        XCTAssertEqual(partialStat?.uploaded, true)

        // Reload and resume: only asks for bytes 8-11 and 12-15.
        server.failAfter = .max
        server.clearRequests()
        let reloaded = try makeStore(server: server, chunkSize: 16)
        let data = try await reloaded.open(type: "Clip", id: "theirs")
        XCTAssertEqual(data, Data("0123456789abcdef".utf8))
        XCTAssertEqual(server.asked("GET").compactMap(\.range), ["bytes=8-11", "bytes=12-15"])

        // Offline cache hit asks nothing of the server.
        server.offline = true
        let cached = try await reloaded.open(type: "Clip", id: "theirs")
        XCTAssertEqual(cached, Data("0123456789abcdef".utf8))
    }

    func testDownloadDeduplicatesConcurrentCallersAndHandlesNoRangeAndMissing() async throws {
        let server = FakeFilesServer()
        server.hold(type: "Clip", id: "shared", data: Data("from far away".utf8))
        let store = try makeStore(server: server)

        async let first = store.open(type: "Clip", id: "shared")
        async let second = store.open(type: "Clip", id: "shared")
        let results = try await [first, second]
        XCTAssertEqual(results[0], Data("from far away".utf8))
        XCTAssertEqual(results[1], Data("from far away".utf8))
        XCTAssertEqual(server.asked("HEAD").count, 1)
        XCTAssertEqual(server.asked("GET").count, 4)

        // Server without Range support still works.
        server.supportsRanges = false
        server.hold(type: "Clip", id: "whole", data: Data("0123456789".utf8))
        let whole = try await store.open(type: "Clip", id: "whole")
        XCTAssertEqual(whole, Data("0123456789".utf8))

        // Missing file throws fileMissing and leaves nothing on disk.
        do {
            _ = try await store.open(type: "Clip", id: "ghost")
            XCTFail("Expected fileMissing")
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .fileMissing(type: "Clip", id: "ghost"))
        }
        let ghostStat = await store.stat(type: "Clip", id: "ghost")
        XCTAssertNil(ghostStat)
    }

    func testBudgetEvictsUploadedLeastRecentlyUsedAndNeverDropsUnsentOrPinned() async throws {
        let clock = TestClock()
        let server = FakeFilesServer(records: ["Clip/older", "Clip/old", "Clip/mine"])
        let store = try makeStore(server: server, budget: 30, clock: clock)
        let recorder = EventRecorder()
        _ = await store.subscribe { recorder.record($0) }

        try await store.attach(type: "Clip", id: "older", data: Data("0123456789".utf8))
        clock.advance(by: 10)
        try await store.attach(type: "Clip", id: "old", data: Data("0123456789".utf8))
        _ = await store.sync()

        // Touch "old" more recently than "older".
        clock.advance(by: 10)
        _ = try await store.get(type: "Clip", id: "old")
        clock.advance(by: 10)
        try await store.attach(type: "Clip", id: "mine", data: Data("0123456789".utf8)) // not synced yet

        // Adding 10 more bytes exceeds 30-byte budget -> "older" is evicted.
        clock.advance(by: 10)
        try await store.attach(type: "Clip", id: "new", data: Data("0123456789".utf8))

        let olderAfter = try await store.get(type: "Clip", id: "older")
        let oldAfter = try await store.get(type: "Clip", id: "old")
        let mineAfter = try await store.get(type: "Clip", id: "mine")
        XCTAssertNil(olderAfter)
        XCTAssertNotNil(oldAfter)
        XCTAssertNotNil(mineAfter)
        XCTAssertTrue(recorder.events.contains(.evicted(type: "Clip", id: "older")))

        // Pin "old": now nothing droppable remains (mine and new are unsent, old is pinned).
        _ = try await store.pin(type: "Clip", id: "old")
        do {
            try await store.attach(type: "Clip", id: "too-much", data: Data("0123456789".utf8))
            XCTFail("Expected noRoom error")
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .noRoom(needed: 10))
        }
        let tooMuchStat = await store.stat(type: "Clip", id: "too-much")
        XCTAssertNil(tooMuchStat)

        // Unpinning allows eviction.
        _ = try await store.unpin(type: "Clip", id: "old")
        try await store.attach(type: "Clip", id: "fits", data: Data("0123456789".utf8))
        let oldEvicted = try await store.get(type: "Clip", id: "old")
        XCTAssertNil(oldEvicted)
    }

    func testOpenOverBudgetFallsBackToUncachedDownload() async throws {
        let server = FakeFilesServer()
        server.hold(type: "Clip", id: "big", data: Data("0123456789abcdef".utf8))
        let store = try makeStore(server: server, budget: 8)

        let bytes = try await store.open(type: "Clip", id: "big")
        XCTAssertEqual(bytes, Data("0123456789abcdef".utf8))
        let stat = await store.stat(type: "Clip", id: "big")
        XCTAssertNil(stat)
    }

    func testRemovePruneClearTidyUsageAndAccountNamespaces() async throws {
        let server = FakeFilesServer(records: ["Clip/a"])
        let store = try makeStore(server: server, scope: "ada-token", name: "ada")
        let otherAccount = try makeStore(server: server, scope: "ben-token", name: "ben")

        try await store.attach(type: "Clip", id: "a", data: Data("0123456789".utf8))
        _ = await store.sync()
        try await store.attach(type: "Clip", id: "b", data: Data("01234".utf8))
        try await store.attach(type: "Cover", id: "a", data: Data("cover".utf8))

        // Account isolation.
        let otherAccountFile = try await otherAccount.get(type: "Clip", id: "a")
        XCTAssertNil(otherAccountFile)
        XCTAssertEqual(server.requests.allSatisfy { $0.scope == "ada-token" }, true)

        let usage = await store.usage()
        XCTAssertEqual(usage, StorageUsage(files: 3, bytes: 20, waiting: 2, waitingBytes: 10))

        // URL percent-encodes namespaces and slashes identically to frontend/files.js.
        let url = await store.serverURL(type: "Mix::Stem", id: "a/b")
        XCTAssertEqual(url?.absoluteString, "http://rails.test/instant_record/files/Mix%3A%3AStem/a%2Fb?scope=ada-token")

        // Prune & clear.
        let pruned = await store.prune(type: "Clip", keepingIds: ["b"])
        XCTAssertEqual(pruned, 1)
        let prunedClip = try await store.get(type: "Clip", id: "a")
        let keptCover = try await store.get(type: "Cover", id: "a")
        XCTAssertNil(prunedClip)
        XCTAssertNotNil(keptCover)

        // Simulate a torn attach and tidy it.
        let tornDir = store.root.appendingPathComponent("type-Clip/torn", isDirectory: true)
        try FileManager.default.createDirectory(at: tornDir, withIntermediateDirectories: true)
        let tornJSON = """
        {"type":"Clip","id":"torn","name":"","contentType":"","size":10,"piece":4,"received":0,"upload":"u1","complete":false,"uploaded":false,"pinned":false,"addedAt":1,"usedAt":1}
        """
        try Data(tornJSON.utf8).write(to: tornDir.appendingPathComponent("meta.json"))
        let tidied = await store.tidy()
        XCTAssertEqual(tidied, 1)

        let clearedClip = await store.clear(type: "Clip")
        XCTAssertEqual(clearedClip, 1)
        let clearedAll = await store.clear()
        XCTAssertEqual(clearedAll, 1)
        let finalList = await store.list()
        XCTAssertTrue(finalList.isEmpty)
    }

    func testTransportPrepareAppliesAuthorizationHeadersToFileRequests() {
        let transport = Transport(prepare: { $0.setValue("Bearer secret-token", forHTTPHeaderField: "Authorization") })
        var request = URLRequest(url: URL(string: "http://rails.test/instant_record/files/Clip/one")!)
        transport.prepareRequest(&request)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret-token")
    }

    func testTransportFileHTTPClientPreparesRequestsHandlesBadResponseAndInvalidatesSessionOnDeinit() async throws {
        let host = "filestore-test-\(UUID().uuidString.lowercased()).invalid"
        defer { FileHTTPStubURLProtocol.unregister(host: host) }

        let captured = LockedRequest()
        let invalidated = expectation(description: "URLSession invalidated on client deinit")
        let delegate = SessionInvalidationDelegate { invalidated.fulfill() }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FileHTTPStubURLProtocol.self]
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)

        FileHTTPStubURLProtocol.register(host: host) { request in
            captured.store(request)
            if request.url?.path == "/non-http" {
                let response = URLResponse(url: request.url!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil)
                return (response, Data())
            }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/octet-stream"]
            )!
            return (response, Data("payload".utf8))
        }

        let transport = Transport(prepare: {
            $0.setValue("Bearer file-secret", forHTTPHeaderField: "Authorization")
        })

        var client: TransportFileHTTPClient? = TransportFileHTTPClient(transport: transport, session: session)
        weak let weakClient = client

        var okRequest = URLRequest(url: URL(string: "http://\(host)/files/Clip/1")!)
        okRequest.httpMethod = "GET"
        okRequest.setValue("bytes=0-6", forHTTPHeaderField: "Range")

        let (data, response) = try await client!.send(okRequest)
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(data, Data("payload".utf8))
        XCTAssertEqual(captured.load()?.value(forHTTPHeaderField: "Authorization"), "Bearer file-secret")
        XCTAssertEqual(captured.load()?.value(forHTTPHeaderField: "Range"), "bytes=0-6")

        let nonHTTPRequest = URLRequest(url: URL(string: "http://\(host)/non-http")!)
        do {
            _ = try await client!.send(nonHTTPRequest)
            XCTFail("Expected URLError.badServerResponse for non-HTTP URLResponse")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .badServerResponse)
        }

        client = nil
        XCTAssertNil(weakClient)
        await fulfillment(of: [invalidated], timeout: 2)
    }

    func testTransportFileHTTPClientAllocatesSessionLazilySkipsOfflineAndInvalidatesOnDeinit() async throws {
        let host = "filestore-lazy-\(UUID().uuidString.lowercased()).invalid"
        defer { FileHTTPStubURLProtocol.unregister(host: host) }

        FileHTTPStubURLProtocol.register(host: host) { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/octet-stream"]
            )!
            return (response, Data("ok".utf8))
        }

        // 1. Unused client never invokes sessionFactory on init or deinit.
        let unusedFactoryCalls = LockedBox(0)
        do {
            let unused = TransportFileHTTPClient(sessionFactory: { configuration in
                unusedFactoryCalls.withLock { $0 += 1 }
                return URLSession(configuration: configuration)
            })
            XCTAssertFalse(unused.hasSession)
        }
        XCTAssertEqual(0, unusedFactoryCalls.get())

        // 2. Development.offline short-circuits before allocating a URLSession.
        #if DEBUG
        let offlineFactoryCalls = LockedBox(0)
        let offlineClient = TransportFileHTTPClient(sessionFactory: { configuration in
            offlineFactoryCalls.withLock { $0 += 1 }
            return URLSession(configuration: configuration)
        })
        let previousOffline = Development.offline
        Development.offline = true
        defer { Development.offline = previousOffline }
        do {
            _ = try await offlineClient.send(URLRequest(url: URL(string: "http://\(host)/offline")!))
            XCTFail("Expected URLError.notConnectedToInternet while offline")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }
        Development.offline = previousOffline
        XCTAssertFalse(offlineClient.hasSession)
        XCTAssertEqual(0, offlineFactoryCalls.get())
        #endif

        // 3. First real send allocates lazily, reuses across sends, and invalidates on deinit.
        let factoryCalls = LockedBox(0)
        let invalidationCount = LockedBox(0)
        let invalidated = expectation(description: "Lazy file HTTP session invalidated on deinit")
        let delegate = SessionInvalidationDelegate {
            let count = invalidationCount.withLock { value -> Int in
                value += 1
                return value
            }
            if count == 1 {
                invalidated.fulfill()
            }
        }
        let transport = Transport(prepare: {
            $0.setValue("Bearer lazy-token", forHTTPHeaderField: "Authorization")
        })
        var client: TransportFileHTTPClient? = TransportFileHTTPClient(
            transport: transport,
            timeout: 45,
            sessionFactory: { configuration in
                factoryCalls.withLock { $0 += 1 }
                configuration.protocolClasses = [FileHTTPStubURLProtocol.self]
                return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
            }
        )
        weak let weakClient = client

        XCTAssertFalse(client!.hasSession)
        XCTAssertFalse(transport.hasSession)
        XCTAssertEqual(0, factoryCalls.get())

        let (firstData, firstResponse) = try await client!.send(URLRequest(url: URL(string: "http://\(host)/one")!))
        XCTAssertEqual(200, firstResponse.statusCode)
        XCTAssertEqual(Data("ok".utf8), firstData)
        XCTAssertTrue(client!.hasSession)
        XCTAssertFalse(transport.hasSession, "prepareRequest must not allocate Transport's own URLSession")
        XCTAssertEqual(1, factoryCalls.get())
        XCTAssertEqual(45, client!.session.configuration.timeoutIntervalForRequest)
        XCTAssertFalse(client!.session.configuration.waitsForConnectivity)

        let firstSessionID = ObjectIdentifier(client!.session)
        let (secondData, secondResponse) = try await client!.send(URLRequest(url: URL(string: "http://\(host)/two")!))
        XCTAssertEqual(200, secondResponse.statusCode)
        XCTAssertEqual(Data("ok".utf8), secondData)
        XCTAssertEqual(1, factoryCalls.get())
        XCTAssertEqual(firstSessionID, ObjectIdentifier(client!.session))

        client = nil
        XCTAssertNil(weakClient)
        await fulfillment(of: [invalidated], timeout: 5)
        XCTAssertEqual(1, invalidationCount.get())
    }

    func testTransportFileHTTPClientSanitizesInvalidTimeoutsAndPreservesPositiveFiniteValues() {
        for invalid in [0.0, -1.0, -5.0, Double.nan, Double.infinity, -Double.infinity] {
            let client = TransportFileHTTPClient(timeout: invalid)
            XCTAssertFalse(client.hasSession)
            XCTAssertEqual(120, client.session.configuration.timeoutIntervalForRequest, "timeout \(invalid) should fall back to 120")
            XCTAssertTrue(client.hasSession)
            XCTAssertFalse(client.session.configuration.waitsForConnectivity)
            XCTAssertTrue(client.session.delegate is CredentialsStayHome)
        }

        let custom = TransportFileHTTPClient(timeout: 30.5)
        XCTAssertFalse(custom.hasSession)
        XCTAssertEqual(30.5, custom.session.configuration.timeoutIntervalForRequest)
        XCTAssertEqual(120, TransportFileHTTPClient().session.configuration.timeoutIntervalForRequest)
    }

    func testTransportFileHTTPClientConcurrentSendAllocatesOneWinningSessionAndInvalidatesLosers() async throws {
        let host = "filestore-race-\(UUID().uuidString.lowercased()).invalid"
        defer { FileHTTPStubURLProtocol.unregister(host: host) }

        FileHTTPStubURLProtocol.register(host: host) { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            return (response, Data((request.url?.path ?? "").utf8))
        }

        let spy = FileSessionInvalidationSpy()
        let createdTags = LockedBox<[String]>([])
        let raceCount = 2
        let workerCount = 4
        let startBarrier = ConditionBarrier(count: workerCount)
        let factoryBarrier = ConditionBarrier(count: raceCount)
        let factoryEntries = LockedBox(0)

        let clientBox = LockedBox<TransportFileHTTPClient?>(
            TransportFileHTTPClient(sessionFactory: { configuration in
                let entryIndex = factoryEntries.withLock { count -> Int in
                    count += 1
                    return count
                }
                factoryBarrier.arriveAndWait(timeout: 2)
                configuration.protocolClasses = [FileHTTPStubURLProtocol.self]
                let session = URLSession(configuration: configuration, delegate: spy, delegateQueue: nil)
                let tag = "file-session-\(entryIndex)"
                session.sessionDescription = tag
                createdTags.mutate { $0.append(tag) }
                return session
            })
        )
        weak let weakClient = clientBox.get()

        // Race first session creation across detached OS threads so the factory
        // barrier never blocks Swift's cooperative concurrency pool.
        let observedTags = LockedBox<[String]>([])
        let workersDone = expectation(description: "Concurrent session workers finished")
        workersDone.expectedFulfillmentCount = workerCount
        for _ in 0..<workerCount {
            Thread.detachNewThread {
                defer { workersDone.fulfill() }
                startBarrier.arriveAndWait(timeout: 5)
                let tag: String? = {
                    guard let client = clientBox.get() else { return nil }
                    return client.session.sessionDescription
                }()
                if let tag {
                    observedTags.mutate { $0.append(tag) }
                }
            }
        }
        await fulfillment(of: [workersDone], timeout: 5)

        let observed = observedTags.get()
        XCTAssertEqual(workerCount, observed.count)
        let uniqueObserved = Set(observed)
        XCTAssertEqual(1, uniqueObserved.count, "All concurrent callers must receive the exact same URLSession")

        let winnerTag = try XCTUnwrap(uniqueObserved.first)
        let allCreated = createdTags.get()
        XCTAssertGreaterThanOrEqual(allCreated.count, raceCount, "Expected at least \(raceCount) concurrent callers to race in sessionFactory")

        let loserTags = Set(allCreated).subtracting([winnerTag])
        XCTAssertFalse(loserTags.isEmpty, "Expected at least one losing raced session")

        let losersInvalidated = expectation(description: "Losing raced file sessions invalidated immediately")
        spy.expectInvalidation(ofTags: loserTags, fulfilling: losersInvalidated)
        await fulfillment(of: [losersInvalidated], timeout: 5)
        XCTAssertFalse(spy.invalidatedTags.contains(winnerTag), "Winning session must remain valid while client is alive")

        let replies = try await withThrowingTaskGroup(of: String.self) { group in
            for i in 0..<4 {
                group.addTask {
                    let request = URLRequest(url: URL(string: "http://\(host)/part-\(i)")!)
                    let client = clientBox.get()!
                    let (data, response) = try await client.send(request)
                    XCTAssertEqual(200, response.statusCode)
                    return String(decoding: data, as: UTF8.self)
                }
            }
            var collected: [String] = []
            for try await body in group {
                collected.append(body)
            }
            return collected
        }

        XCTAssertEqual(Set(["/part-0", "/part-1", "/part-2", "/part-3"]), Set(replies))
        XCTAssertEqual(allCreated.count, createdTags.get().count, "Concurrent sends must reuse the winning session")
        XCTAssertEqual(winnerTag, clientBox.get()?.session.sessionDescription)

        let winnerInvalidated = expectation(description: "Winning file session invalidated on client deinit")
        spy.expectInvalidation(ofTags: [winnerTag], fulfilling: winnerInvalidated)
        clientBox.set(nil)
        XCTAssertNil(weakClient)

        await fulfillment(of: [winnerInvalidated], timeout: 5)
        XCTAssertEqual(Set(allCreated), Set(spy.invalidatedTags))
        XCTAssertEqual(allCreated.count, spy.invalidatedTags.count)
    }

    func testEmptyTypeOrIdIsRejectedWithoutDeletingSiblingRecords() async throws {
        let server = FakeFilesServer()
        let store = try makeStore(server: server)

        try await store.attach(type: "Attachment", id: "one", data: Data("first".utf8))
        try await store.attach(type: "Attachment", id: "two", data: Data("second".utf8))
        try await store.attach(type: "Other", id: "one", data: Data("other".utf8))

        let recorder = EventRecorder()
        _ = await store.subscribe { recorder.record($0) }

        let sourceURL = root.appendingPathComponent("valid-source.bin")
        try Data("source bytes".utf8).write(to: sourceURL)

        let invalidPairs: [(String, String)] = [
            ("Attachment", ""),
            ("", "one"),
            ("", ""),
            (".", "one"),
            ("..", "one"),
            ("Attachment", "."),
            ("Attachment", ".."),
            (".", ".."),
            ("..", "."),
        ]

        for (type, id) in invalidPairs {
            XCTAssertFalse(FileStore.hasValidKey(type: type, id: id))
            XCTAssertNil(FileStore.recordKey(type, id))

            let fileURL = await store.fileURL(forType: type, id: id)
            XCTAssertNil(fileURL)

            let bytes = try await store.get(type: type, id: id)
            XCTAssertNil(bytes)

            let metadata = await store.stat(type: type, id: id)
            XCTAssertNil(metadata)

            let remoteURL = await store.serverURL(type: type, id: id)
            XCTAssertNil(remoteURL)

            let pinned = try await store.pin(type: type, id: id)
            XCTAssertFalse(pinned)

            let unpinned = try await store.unpin(type: type, id: id)
            XCTAssertFalse(unpinned)

            await store.remove(type: type, id: id)

            do {
                _ = try await store.attach(type: type, id: id, data: Data("payload".utf8))
                XCTFail("Expected invalidRecord for attach(data:) with (\(type), \(id))")
            } catch let error as FileStoreError {
                XCTAssertEqual(error, .invalidRecord(type: type, id: id))
                XCTAssertEqual(error.errorDescription, "Record type and id must not be empty or dot segments ('.' or '..')")
            }

            do {
                _ = try await store.attach(type: type, id: id, fileURL: sourceURL)
                XCTFail("Expected invalidRecord for attach(fileURL:) with (\(type), \(id))")
            } catch let error as FileStoreError {
                XCTAssertEqual(error, .invalidRecord(type: type, id: id))
            }

            do {
                _ = try await store.open(type: type, id: id)
                XCTFail("Expected invalidRecord for open with (\(type), \(id))")
            } catch let error as FileStoreError {
                XCTAssertEqual(error, .invalidRecord(type: type, id: id))
            }

            do {
                _ = try await store.download(type: type, id: id)
                XCTFail("Expected invalidRecord for download with (\(type), \(id))")
            } catch let error as FileStoreError {
                XCTAssertEqual(error, .invalidRecord(type: type, id: id))
            }
        }

        // Sibling records must remain untouched and no removal events emitted.
        let oneBytes = try await store.get(type: "Attachment", id: "one")
        let twoBytes = try await store.get(type: "Attachment", id: "two")
        let otherBytes = try await store.get(type: "Other", id: "one")
        XCTAssertEqual(oneBytes, Data("first".utf8))
        XCTAssertEqual(twoBytes, Data("second".utf8))
        XCTAssertEqual(otherBytes, Data("other".utf8))
        XCTAssertTrue(recorder.events.isEmpty)
        XCTAssertTrue(server.requests.isEmpty)

        // Rejected empty and dot-segment attaches must not leave waiting records or deadlock sync().
        server.records = ["Attachment/one", "Attachment/two", "Other/one"]
        let synced = await store.sync()
        XCTAssertEqual(synced, FileSyncResult(sent: 3, waiting: 0))

        // Empty store name must not append a trailing empty name- component.
        let emptyNameStore = try makeStore(server: server, name: "")
        XCTAssertEqual(emptyNameStore.root.lastPathComponent, "instant-record-files")
    }

    func testSyncCoalescingDoesNotLosePassAtFinishingBoundary() async throws {
        // Part 1: concurrent sync during an in-flight upload sends the newly attached file too.
        let server = FakeFilesServer(records: ["Clip/first", "Clip/second"])
        let gate = AsyncGate()
        let firstPutPaused = LockedFlag()
        let client = ScriptedFileHTTPClient { request in
            if request.httpMethod == "PUT",
               request.url?.path.contains("/Clip/first") == true,
               firstPutPaused.testAndSet() {
                await gate.enterAndWait()
            }
            return try await server.send(request)
        }
        let store = try FileStore(
            directory: root.appendingPathComponent("sync-midpass"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 4,
            client: client
        )

        try await store.attach(type: "Clip", id: "first", data: Data("1234".utf8))
        let firstSync = Task { await store.sync() }
        await gate.waitUntilEntered()

        try await store.attach(type: "Clip", id: "second", data: Data("5678".utf8))
        let secondSync = Task { await store.sync() }
        await gate.release()

        _ = await firstSync.value
        _ = await secondSync.value

        XCTAssertEqual(server.fileData(for: "Clip/first"), Data("1234".utf8))
        XCTAssertEqual(server.fileData(for: "Clip/second"), Data("5678".utf8))

        // Part 2: triggering attach + sync right from the `.uploaded` event at the
        // end of a pass must never lose the follow-up pass across the loop exit boundary.
        let boundaryServer = FakeFilesServer()
        let boundaryStore = try FileStore(
            directory: root.appendingPathComponent("sync-boundary"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 4,
            client: boundaryServer
        )

        for iteration in 0..<40 {
            let firstID = "a-\(iteration)"
            let secondID = "b-\(iteration)"
            boundaryServer.records.insert("Clip/\(firstID)")
            boundaryServer.records.insert("Clip/\(secondID)")

            let followUpStarted = AsyncGate()
            let followUpTask = LockedBox<Task<FileSyncResult, Error>?>(nil)
            let token = await boundaryStore.subscribe { event in
                if event == .uploaded(type: "Clip", id: firstID) {
                    let task = Task<FileSyncResult, Error> {
                        try await boundaryStore.attach(type: "Clip", id: secondID, data: Data("next".utf8))
                        return await boundaryStore.sync()
                    }
                    followUpTask.set(task)
                    Task { await followUpStarted.release() }
                }
            }

            try await boundaryStore.attach(type: "Clip", id: firstID, data: Data("init".utf8))
            _ = await boundaryStore.sync()
            await followUpStarted.enterAndWait()
            if let task = followUpTask.get() {
                _ = try await task.value
            }
            await boundaryStore.unsubscribe(token)

            let secondStat = await boundaryStore.stat(type: "Clip", id: secondID)
            XCTAssertEqual(secondStat?.uploaded, true, "Iteration \(iteration) lost follow-up sync pass")
            XCTAssertEqual(boundaryServer.fileData(for: "Clip/\(secondID)"), Data("next".utf8), "Iteration \(iteration)")
        }
    }

    func testDownloadDoesNotReuseStaleFailedTaskAndCleansUpOnCancellation() async throws {
        let payload = Data("recovered bytes".utf8)
        let headAttempts = LockedCounter()
        let firstAttemptGate = AsyncGate()

        let client = ScriptedFileHTTPClient { request in
            let url = request.url!
            if request.httpMethod == "HEAD" {
                let attempt = headAttempts.increment()
                if attempt == 1 {
                    await firstAttemptGate.enterAndWait()
                    throw URLError(.notConnectedToInternet)
                }
                if attempt == 2 {
                    throw URLError(.timedOut)
                }
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/octet-stream",
                        "Content-Length": String(payload.count),
                    ]
                )!
                return (Data(), http)
            }

            return rangeResponse(url: url, request: request, payload: payload)
        }

        let store = try FileStore(
            directory: root.appendingPathComponent("download-reentrancy"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 8,
            client: client
        )

        // Attempt 1: sole caller cancels while HEAD is in flight.
        // Cancellation returns immediately with CancellationError and invalidates the download
        // even before the blocked HEAD finishes and fails.
        let cancelledCaller = Task {
            try await store.download(type: "Clip", id: "retry")
        }
        await firstAttemptGate.waitUntilEntered()
        cancelledCaller.cancel()
        do {
            _ = try await cancelledCaller.value
            XCTFail("Expected attempt 1 to fail with CancellationError")
        } catch is CancellationError {
            // Expected
        }
        let stillDownloading = await store.isDownloading(FileStore.recordKey("Clip", "retry")!)
        XCTAssertFalse(stillDownloading)
        await firstAttemptGate.release()

        // Attempt 2: immediate subsequent caller must start a fresh download (not reuse attempt 1).
        do {
            _ = try await store.download(type: "Clip", id: "retry")
            XCTFail("Expected attempt 2 to fail with timedOut")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
        }
        XCTAssertEqual(headAttempts.value, 2)

        // Attempt 3: succeeds immediately and caches cleanly; downloads entry is not leaked.
        let localURL = try await store.download(type: "Clip", id: "retry")
        XCTAssertEqual(try Data(contentsOf: localURL), payload)
        XCTAssertEqual(headAttempts.value, 3)

        let freed = await store.free(bytes: 1)
        XCTAssertEqual(freed, Int64(payload.count))
    }

    func testSendFileRejectsNegativeOutOfBoundsAndStalledServerOffsets() async throws {
        // Direct validation helper checks.
        XCTAssertThrowsError(try FileStore.validateUploadOffset(-1, fileSize: 10, complete: false)) { error in
            XCTAssertEqual(error as? FileStoreError, .invalidUploadOffset(offset: -1, size: 10))
        }
        XCTAssertThrowsError(try FileStore.validateUploadOffset(-1, fileSize: 10, complete: true)) { error in
            XCTAssertEqual(error as? FileStoreError, .invalidUploadOffset(offset: -1, size: 10))
        }
        XCTAssertThrowsError(try FileStore.validateUploadOffset(11, fileSize: 10, complete: false)) { error in
            XCTAssertEqual(error as? FileStoreError, .invalidUploadOffset(offset: 11, size: 10))
        }
        XCTAssertNoThrow(try FileStore.validateUploadOffset(11, fileSize: 10, complete: true))
        XCTAssertThrowsError(try FileStore.validateUploadOffset(10, fileSize: 10, complete: false)) { error in
            XCTAssertEqual(error as? FileStoreError, .invalidUploadOffset(offset: 10, size: 10))
        }
        XCTAssertNoThrow(try FileStore.validateUploadOffset(10, fileSize: 10, complete: true))
        XCTAssertNoThrow(try FileStore.validateUploadOffset(0, fileSize: 10, complete: false))

        struct MalformedCase {
            let label: String
            let phase: String // "GET" or "PUT"
            let status: Int
            let complete: Bool
            let offset: Int64
            let expectedPuts: Int
        }

        let cases: [MalformedCase] = [
            MalformedCase(label: "get-negative", phase: "GET", status: 200, complete: false, offset: -5, expectedPuts: 0),
            MalformedCase(label: "get-past-end", phase: "GET", status: 200, complete: false, offset: 25, expectedPuts: 0),
            MalformedCase(label: "get-at-end-incomplete", phase: "GET", status: 200, complete: false, offset: 10, expectedPuts: 0),
            MalformedCase(label: "put-200-negative", phase: "PUT", status: 200, complete: false, offset: -1, expectedPuts: 1),
            MalformedCase(label: "put-200-past-end", phase: "PUT", status: 200, complete: false, offset: 25, expectedPuts: 1),
            MalformedCase(label: "put-200-at-end-incomplete", phase: "PUT", status: 200, complete: false, offset: 10, expectedPuts: 1),
            MalformedCase(label: "put-409-negative", phase: "PUT", status: 409, complete: false, offset: -1, expectedPuts: 1),
            MalformedCase(label: "put-409-past-end", phase: "PUT", status: 409, complete: false, offset: 25, expectedPuts: 1),
            MalformedCase(label: "put-409-at-end-incomplete", phase: "PUT", status: 409, complete: false, offset: 10, expectedPuts: 1),
            MalformedCase(label: "put-409-at-end-complete-flag", phase: "PUT", status: 409, complete: true, offset: 10, expectedPuts: 1),
        ]

        for testCase in cases {
            let putCount = LockedCounter()
            let client = ScriptedFileHTTPClient { request in
                let url = request.url!
                let isGet = request.httpMethod == "GET"
                if !isGet {
                    _ = putCount.increment()
                }
                let payload: [String: Any]
                let status: Int
                if (isGet && testCase.phase == "GET") || (!isGet && testCase.phase == "PUT") {
                    status = testCase.status
                    payload = ["complete": testCase.complete, "offset": testCase.offset]
                } else {
                    status = 200
                    payload = ["complete": false, "offset": 0]
                }
                let body = try JSONSerialization.data(withJSONObject: payload)
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (body, http)
            }

            let store = try FileStore(
                directory: root.appendingPathComponent("bad-offset-\(testCase.label)"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: client
            )
            let recorder = EventRecorder()
            _ = await store.subscribe { recorder.record($0) }

            try await store.attach(type: "Clip", id: "one", data: Data("0123456789".utf8))
            let result = await store.sync()

            XCTAssertEqual(result, FileSyncResult(sent: 0, waiting: 1), testCase.label)
            XCTAssertEqual(putCount.value, testCase.expectedPuts, testCase.label)
            let stat = await store.stat(type: "Clip", id: "one")
            XCTAssertEqual(stat?.uploaded, false, testCase.label)
            XCTAssertNil(stat?.failed, testCase.label)
            XCTAssertFalse(
                recorder.events.contains {
                    if case .progress = $0 { return true }
                    return false
                },
                "Invalid offset must not emit progress for \(testCase.label)"
            )
        }

        // When the server already holds a larger completed file for a record (complete: true, offset > meta.size),
        // sync() must mark it uploaded without wedging subsequent uploads and clamp progress transferred to meta.size.
        for phase in ["GET", "PUT"] {
            let client = ScriptedFileHTTPClient { request in
                let url = request.url!
                let isGet = request.httpMethod == "GET"
                let isFirst = url.path.contains("/one")
                let payload: [String: Any]
                if isFirst && ((phase == "GET" && isGet) || (phase == "PUT" && !isGet)) {
                    payload = ["complete": true, "offset": 25]
                } else if isFirst {
                    payload = ["complete": false, "offset": 0]
                } else if isGet {
                    payload = ["complete": false, "offset": 0]
                } else {
                    payload = ["complete": true, "offset": 4]
                }
                let body = try JSONSerialization.data(withJSONObject: payload)
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (body, http)
            }
            let store = try FileStore(
                directory: root.appendingPathComponent("complete-larger-\(phase)"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 10,
                client: client
            )
            let recorder = EventRecorder()
            _ = await store.subscribe { recorder.record($0) }

            try await store.attach(type: "Clip", id: "one", data: Data("0123456789".utf8))
            try await store.attach(type: "Clip", id: "two", data: Data("next".utf8))
            let result = await store.sync()

            XCTAssertEqual(result, FileSyncResult(sent: 2, waiting: 0), phase)
            let firstStat = await store.stat(type: "Clip", id: "one")
            let secondStat = await store.stat(type: "Clip", id: "two")
            XCTAssertEqual(firstStat?.uploaded, true, phase)
            XCTAssertEqual(secondStat?.uploaded, true, phase)
            if phase == "PUT" {
                XCTAssertTrue(
                    recorder.events.contains(.progress(type: "Clip", id: "one", transferred: 10, size: 10)),
                    "Progress transferred should clamp to meta.size when server reports a larger completed file"
                )
            }
        }
    }

    func testRecordKeyAvoidsSlashCollisionInDownloadsAndLocks() async throws {
        XCTAssertEqual(FileStore.recordKey("a", "b/c"), "a/b%2Fc")
        XCTAssertEqual(FileStore.recordKey("a/b", "c"), "a%2Fb/c")
        XCTAssertNotEqual(FileStore.recordKey("a", "b/c"), FileStore.recordKey("a/b", "c"))

        let firstPayload = Data("first-slash-record".utf8)
        let secondPayload = Data("second-slash-record".utf8)
        let firstDownloadGate = AsyncGate()
        let firstPaused = LockedFlag()

        let client = ScriptedFileHTTPClient { request in
            let url = request.url!
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let rawPath = comps?.percentEncodedPath ?? url.path
            let filesRange = rawPath.range(of: "/files/")!
            let segments = rawPath[filesRange.upperBound...].split(separator: "/").map(String.init)
            let route = "\(segments[0])/\(segments[1])"

            let data: Data
            if route == "a/b%2Fc" {
                data = firstPayload
                if request.httpMethod == "GET", firstPaused.testAndSet() {
                    await firstDownloadGate.enterAndWait()
                }
            } else if route == "a%2Fb/c" {
                data = secondPayload
            } else {
                let http = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(), http)
            }

            if request.httpMethod == "HEAD" {
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/octet-stream",
                        "Content-Length": String(data.count),
                    ]
                )!
                return (Data(), http)
            }

            return rangeResponse(url: url, request: request, payload: data)
        }

        let store = try FileStore(
            directory: root.appendingPathComponent("slash-keys"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 8,
            client: client
        )

        let firstTask = Task { try await store.open(type: "a", id: "b/c") }
        await firstDownloadGate.waitUntilEntered()

        // Must complete without waiting on ("a", "b/c")'s download entry or record lock.
        let secondData = try await store.open(type: "a/b", id: "c")
        XCTAssertEqual(secondData, secondPayload)

        await firstDownloadGate.release()
        let firstData = try await firstTask.value
        XCTAssertEqual(firstData, firstPayload)

        // Removing one must not affect the other.
        await store.remove(type: "a", id: "b/c")
        let firstAfter = try await store.get(type: "a", id: "b/c")
        let secondAfter = try await store.get(type: "a/b", id: "c")
        XCTAssertNil(firstAfter)
        XCTAssertEqual(secondAfter, secondPayload)
    }

    func testResumedDownloadRecoversFromNonPositivePersistedPieceSizeAndNegativeReceived() async throws {
        let server = FakeFilesServer()
        let payload = Data("0123456789ab".utf8)
        server.hold(type: "Clip", id: "zero-piece", data: payload)
        server.hold(type: "Clip", id: "neg-piece", data: payload)
        server.hold(type: "Clip", id: "neg-received", data: payload)
        server.hold(type: "Clip", id: "max-piece", data: payload)

        let store = try makeStore(server: server, chunkSize: 4)

        for (id, piece, received, partialPrefix) in [
            ("zero-piece", 0, 4, "0123"),
            ("neg-piece", -8, 4, "0123"),
            ("neg-received", 0, -5, "0123"),
            ("max-piece", Int.max, 4, "0123"),
        ] {
            let folder = store.root.appendingPathComponent("type-Clip/\(id)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let metaJSON = """
            {"type":"Clip","id":"\(id)","name":"","contentType":"audio/wav","size":\(payload.count),"piece":\(piece),"received":\(received),"complete":false,"uploaded":true,"pinned":false,"addedAt":1,"usedAt":1}
            """
            try Data(metaJSON.utf8).write(to: folder.appendingPathComponent("meta.json"))
            try Data(partialPrefix.utf8).write(to: folder.appendingPathComponent("partial"))
        }

        let zeroBytes = try await store.open(type: "Clip", id: "zero-piece")
        XCTAssertEqual(zeroBytes, payload)

        let negBytes = try await store.open(type: "Clip", id: "neg-piece")
        XCTAssertEqual(negBytes, payload)

        let maxPieceBytes = try await store.open(type: "Clip", id: "max-piece")
        XCTAssertEqual(maxPieceBytes, payload)

        let negReceivedBytes = try await store.open(type: "Clip", id: "neg-received")
        XCTAssertEqual(negReceivedBytes, payload)

        let ranges = server.asked("GET").compactMap(\.range)
        XCTAssertEqual(ranges, [
            "bytes=4-7", "bytes=8-11",
            "bytes=4-7", "bytes=8-11",
            "bytes=4-11",
            "bytes=0-3", "bytes=4-7", "bytes=8-11",
        ])
    }

    func testAttachFileURLTracksActualStreamedByteCount() async throws {
        let server = FakeFilesServer(records: ["Clip/shrank", "Clip/old", "Clip/grew-fits"])
        let store = try makeStore(server: server, chunkSize: 4, budget: 14)

        // Empty 0-byte file on disk is rejected upfront.
        let emptyFile = root.appendingPathComponent("empty.bin")
        try Data().write(to: emptyFile)
        do {
            _ = try await store.attach(type: "Clip", id: "empty", fileURL: emptyFile)
            XCTFail("Expected emptyFile error")
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .emptyFile)
        }
        let emptyStat = await store.stat(type: "Clip", id: "empty")
        XCTAssertNil(emptyStat)

        // File truncated to 0 bytes after initial stat fails with emptyFile and cleans up.
        let truncatedSource = root.appendingPathComponent("truncated.bin")
        try Data("will-vanish".utf8).write(to: truncatedSource)
        do {
            _ = try await store.attachStream(
                type: "Clip",
                id: "truncated",
                size: 11,
                filename: "truncated.bin",
                contentType: "application/octet-stream",
                pinned: false
            ) { partialURL in
                try Data().write(to: truncatedSource)
                return try store.streamFile(from: truncatedSource, to: partialURL)
            }
            XCTFail("Expected emptyFile when source truncated before copy")
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .emptyFile)
        }
        let truncatedStat = await store.stat(type: "Clip", id: "truncated")
        XCTAssertNil(truncatedStat)

        // File shrinks before streaming: metadata, usage, and upload reflect actual 5 bytes.
        let shrankSource = root.appendingPathComponent("shrank.bin")
        try Data("0123456789ab".utf8).write(to: shrankSource)
        let shrank = try await store.attachStream(
            type: "Clip",
            id: "shrank",
            size: 12,
            filename: "shrank.bin",
            contentType: "application/octet-stream",
            pinned: false
        ) { partialURL in
            try Data("short".utf8).write(to: shrankSource)
            return try store.streamFile(from: shrankSource, to: partialURL)
        }
        XCTAssertEqual(shrank.byteSize, 5)
        let shrankStat = await store.stat(type: "Clip", id: "shrank")
        XCTAssertEqual(shrankStat?.size, 5)
        let shrankBytes = try await store.get(type: "Clip", id: "shrank")
        XCTAssertEqual(shrankBytes, Data("short".utf8))
        let shrankSync = await store.sync()
        XCTAssertEqual(shrankSync, FileSyncResult(sent: 1, waiting: 0))
        XCTAssertEqual(server.fileData(for: "Clip/shrank"), Data("short".utf8))
        await store.remove(type: "Clip", id: "shrank")

        // File grows before streaming: fits in budget by evicting an uploaded unpinned file.
        try await store.attach(type: "Clip", id: "old", data: Data("0123456789".utf8))
        _ = await store.sync()

        let grewSource = root.appendingPathComponent("grew.bin")
        try Data("tiny".utf8).write(to: grewSource)
        let grew = try await store.attachStream(
            type: "Clip",
            id: "grew-fits",
            size: 4,
            filename: "grew.bin",
            contentType: "application/octet-stream",
            pinned: false
        ) { partialURL in
            try Data("twelve bytes".utf8).write(to: grewSource)
            return try store.streamFile(from: grewSource, to: partialURL)
        }
        XCTAssertEqual(grew.byteSize, 12)
        let oldAfterEviction = try await store.get(type: "Clip", id: "old")
        XCTAssertNil(oldAfterEviction)
        let grewStat = await store.stat(type: "Clip", id: "grew-fits")
        XCTAssertEqual(grewStat?.size, 12)
        let grewBytes = try await store.get(type: "Clip", id: "grew-fits")
        XCTAssertEqual(grewBytes, Data("twelve bytes".utf8))

        // File grows before streaming beyond budget with nothing droppable: throws noRoom and cleans up.
        _ = await store.sync()
        _ = try await store.pin(type: "Clip", id: "grew-fits")
        do {
            _ = try await store.attachStream(
                type: "Clip",
                id: "grew-too-big",
                size: 2,
                filename: "grew.bin",
                contentType: "application/octet-stream",
                pinned: false
            ) { partialURL in
                try Data("too big for budget".utf8).write(to: grewSource)
                return try store.streamFile(from: grewSource, to: partialURL)
            }
            XCTFail("Expected noRoom when grown file exceeds budget")
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .noRoom(needed: 18))
        }
        let tooBigStat = await store.stat(type: "Clip", id: "grew-too-big")
        XCTAssertNil(tooBigStat)
        let pinnedStillThere = try await store.get(type: "Clip", id: "grew-fits")
        XCTAssertEqual(pinnedStillThere, Data("twelve bytes".utf8))
    }

    private func writeTornRecord(
        in store: FileStore,
        type: String,
        id: String,
        size: Int64,
        partial: Data = Data("part".utf8),
        pinned: Bool = false,
        usedAt: TimeInterval = 1
    ) throws -> URL {
        let folder = store.root
            .appendingPathComponent("type-\(type)", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let metaJSON = """
        {"type":"\(type)","id":"\(id)","name":"\(id).bin","contentType":"application/octet-stream","size":\(size),"piece":4,"received":0,"upload":"torn-\(id)","complete":false,"uploaded":false,"pinned":\(pinned ? "true" : "false"),"addedAt":\(usedAt),"usedAt":\(usedAt)}
        """
        try Data(metaJSON.utf8).write(to: folder.appendingPathComponent("meta.json"))
        try partial.write(to: folder.appendingPathComponent("partial"))
        return folder
    }

    func testEvictAndFreeReclaimUnlockedTornRecordsFirstAndSkipLockedInFlightAttach() async throws {
        let clock = TestClock()
        let server = FakeFilesServer(records: ["Clip/uploaded"])
        server.hold(type: "Clip", id: "remote", data: Data("0123456789".utf8))
        let store = try makeStore(server: server, budget: 20, clock: clock)
        let recorder = EventRecorder()
        _ = await store.subscribe { recorder.record($0) }

        // Keep an uploaded, unpinned record that is older than the torn record.
        try await store.attach(type: "Clip", id: "uploaded", data: Data("0123456789".utf8))
        _ = await store.sync()

        // Plant a newer, pinned torn record (simulating a crashed attach) occupying 10 bytes.
        let tornAttachFolder = try writeTornRecord(
            in: store,
            type: "Clip",
            id: "crashed-attach",
            size: 10,
            partial: Data("partial-bytes".utf8),
            pinned: true,
            usedAt: clock.now().timeIntervalSince1970 + 100
        )

        // Attaching 10 bytes needs 10 bytes freed: torn record must be evicted BEFORE "uploaded",
        // without emitting `.evicted`.
        try await store.attach(type: "Clip", id: "fresh", data: Data("abcdefghij".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tornAttachFolder.path))
        let uploadedStillPresent = try await store.get(type: "Clip", id: "uploaded")
        XCTAssertEqual(uploadedStillPresent, Data("0123456789".utf8))
        XCTAssertFalse(recorder.events.contains(.evicted(type: "Clip", id: "crashed-attach")))
        XCTAssertFalse(recorder.events.contains(.evicted(type: "Clip", id: "uploaded")))

        // Remove "fresh", plant another torn record, and verify download reclaims it within budget.
        await store.remove(type: "Clip", id: "fresh")
        let tornDownloadFolder = try writeTornRecord(in: store, type: "Clip", id: "crashed-dl", size: 10)
        let downloaded = try await store.open(type: "Clip", id: "remote")
        XCTAssertEqual(downloaded, Data("0123456789".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tornDownloadFolder.path))

        // `free(bytes:)` directly reclaims an unlocked torn record without emitting `.evicted`.
        _ = await store.clear()
        let tornFreeFolder = try writeTornRecord(in: store, type: "Clip", id: "crashed-free", size: 12)
        let freed = await store.free(bytes: 5)
        XCTAssertEqual(freed, 12)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tornFreeFolder.path))
        XCTAssertFalse(recorder.events.contains(.evicted(type: "Clip", id: "crashed-free")))

        // An active, locked in-flight `attachStream` writes a torn meta while holding its record lock.
        // Both `free(bytes:)` and `ensureRoom` must skip it safely.
        let writeStarted = AsyncGate()
        let inFlightTask = Task {
            try await store.attachStream(
                type: "Clip",
                id: "inflight",
                size: 15,
                filename: "inflight.bin",
                contentType: "application/octet-stream",
                pinned: false
            ) { partialURL in
                try Data("01234".utf8).write(to: partialURL)
                await writeStarted.enterAndWait()
                try Data("0123456789abcde".utf8).write(to: partialURL)
                return 15
            }
        }
        await writeStarted.waitUntilEntered()

        let inFlightFolder = store.root.appendingPathComponent("type-Clip/inflight", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: inFlightFolder.appendingPathComponent("partial").path))

        let freedWhileLocked = await store.free(bytes: 15)
        XCTAssertEqual(freedWhileLocked, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: inFlightFolder.path))

        do {
            _ = try await store.attach(type: "Clip", id: "no-room-rival", data: Data("0123456789".utf8))
            XCTFail("Expected noRoom while in-flight attach holds the only 15 bytes")
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .noRoom(needed: 10))
        }

        await writeStarted.release()
        let finished = try await inFlightTask.value
        XCTAssertEqual(finished.byteSize, 15)
        let inFlightBytes = try await store.get(type: "Clip", id: "inflight")
        XCTAssertEqual(inFlightBytes, Data("0123456789abcde".utf8))
    }

    func testClearAndPruneRemoveTornRecordsAndSerializeWithInFlightAttach() async throws {
        let store = try makeStore()
        let recorder = EventRecorder()
        _ = await store.subscribe { recorder.record($0) }

        try await store.attach(type: "Clip", id: "kept", data: Data("kept".utf8))
        let tornClipGone = try writeTornRecord(in: store, type: "Clip", id: "torn-gone", size: 8, partial: Data("secret-1".utf8))
        let tornClipKept = try writeTornRecord(in: store, type: "Clip", id: "torn-kept", size: 8, partial: Data("secret-2".utf8))
        let tornCover = try writeTornRecord(in: store, type: "Cover", id: "torn-cover", size: 8, partial: Data("secret-3".utf8))

        // `prune` removes torn records not in `keepingIds` (along with their `partial` files),
        // without emitting `.removed` for torn entries.
        let pruned = await store.prune(type: "Clip", keepingIds: ["kept", "torn-kept"])
        XCTAssertEqual(pruned, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tornClipGone.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tornClipKept.appendingPathComponent("partial").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tornCover.appendingPathComponent("partial").path))
        XCTAssertFalse(recorder.events.contains(.removed(type: "Clip", id: "torn-gone")))

        // `clear(type:)` removes both complete and torn records of that type only.
        let clearedClips = await store.clear(type: "Clip")
        XCTAssertEqual(clearedClips, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tornClipKept.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tornCover.appendingPathComponent("partial").path))
        XCTAssertTrue(recorder.events.contains(.removed(type: "Clip", id: "kept")))
        XCTAssertFalse(recorder.events.contains(.removed(type: "Clip", id: "torn-kept")))

        // `clear()` removes remaining torn records of every type.
        let clearedAll = await store.clear()
        XCTAssertEqual(clearedAll, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tornCover.path))
        XCTAssertFalse(recorder.events.contains(.removed(type: "Cover", id: "torn-cover")))

        // Concurrent `clear()` while an `attachStream` is in flight waits on the record lock,
        // does not clobber `partial` mid-write, and removes the finished record cleanly.
        let writeStarted = AsyncGate()
        let inFlightAttach = Task {
            try await store.attachStream(
                type: "Clip",
                id: "racing",
                size: 8,
                filename: "racing.bin",
                contentType: "application/octet-stream",
                pinned: false
            ) { partialURL in
                try Data("1234".utf8).write(to: partialURL)
                await writeStarted.enterAndWait()
                let existing = try Data(contentsOf: partialURL)
                XCTAssertEqual(existing, Data("1234".utf8))
                try Data("12345678".utf8).write(to: partialURL)
                return 8
            }
        }
        await writeStarted.waitUntilEntered()

        let concurrentClear = Task { await store.clear() }
        await Task.yield()
        await writeStarted.release()

        _ = try await inFlightAttach.value
        let clearedRacing = await concurrentClear.value
        XCTAssertEqual(clearedRacing, 1)
        let racingAfter = try await store.get(type: "Clip", id: "racing")
        XCTAssertNil(racingAfter)
        let racingFolder = store.root.appendingPathComponent("type-Clip/racing", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: racingFolder.path))

        let racingEvents = recorder.events.filter {
            switch $0 {
            case .added(type: "Clip", id: "racing"), .removed(type: "Clip", id: "racing"):
                return true
            default:
                return false
            }
        }
        XCTAssertEqual(racingEvents, [.added(type: "Clip", id: "racing"), .removed(type: "Clip", id: "racing")])
    }

    func testNonRange200FullFileDownloadCompletesInSingleGetForFreshAndResumedDownloads() async throws {
        let server = FakeFilesServer()
        server.supportsRanges = false
        let payload = Data("0123456789abcdef".utf8) // 16 bytes across 4 chunks of 4 bytes
        server.hold(type: "Clip", id: "fresh-200", data: payload)
        server.hold(type: "Clip", id: "resumed-200", data: payload)

        let store = try makeStore(server: server, chunkSize: 4)
        let recorder = EventRecorder()
        _ = await store.subscribe { recorder.record($0) }

        // Case 1: Fresh download (received == 0) completes in 1 GET request.
        let freshProgress = LockedBox<[TransferProgress]>([])
        let freshData = try await store.open(type: "Clip", id: "fresh-200") { progress in
            var items = freshProgress.get()
            items.append(progress)
            freshProgress.set(items)
        }
        XCTAssertEqual(freshData, payload)
        XCTAssertEqual(server.asked("HEAD").count, 1)
        XCTAssertEqual(server.asked("GET").count, 1)
        XCTAssertEqual(freshProgress.get(), [TransferProgress(transferred: Int64(payload.count), size: Int64(payload.count))])
        XCTAssertTrue(recorder.events.contains(.progress(type: "Clip", id: "fresh-200", transferred: 16, size: 16)))
        XCTAssertTrue(recorder.events.contains(.fetched(type: "Clip", id: "fresh-200")))
        let cachedFresh = try await store.get(type: "Clip", id: "fresh-200")
        XCTAssertEqual(cachedFresh, payload)

        // Case 2: Resumed download (received > 0 with stale partial bytes) completes in 1 GET request
        // and overwrites from offset 0 so the cached file matches the authoritative 200 body.
        server.clearRequests()
        let resumedFolder = store.root.appendingPathComponent("type-Clip/resumed-200", isDirectory: true)
        try FileManager.default.createDirectory(at: resumedFolder, withIntermediateDirectories: true)
        let resumedMeta = """
        {"type":"Clip","id":"resumed-200","name":"","contentType":"audio/wav","size":\(payload.count),"piece":4,"received":4,"complete":false,"uploaded":true,"pinned":false,"addedAt":1,"usedAt":1}
        """
        try Data(resumedMeta.utf8).write(to: resumedFolder.appendingPathComponent("meta.json"))
        try Data("XXXX".utf8).write(to: resumedFolder.appendingPathComponent("partial"))

        let resumedProgress = LockedBox<[TransferProgress]>([])
        let resumedData = try await store.open(type: "Clip", id: "resumed-200") { progress in
            var items = resumedProgress.get()
            items.append(progress)
            resumedProgress.set(items)
        }
        XCTAssertEqual(resumedData, payload)
        XCTAssertEqual(server.asked("HEAD").count, 0)
        XCTAssertEqual(server.asked("GET").count, 1)
        XCTAssertEqual(server.asked("GET").first?.range, "bytes=4-7")
        XCTAssertEqual(resumedProgress.get(), [TransferProgress(transferred: Int64(payload.count), size: Int64(payload.count))])
        let cachedResumed = try await store.get(type: "Clip", id: "resumed-200")
        XCTAssertEqual(cachedResumed, payload)

        // Case 3: 200 OK with wrong body length (truncated or chunk-sized for a larger file)
        // throws `unexpectedPieceSize`.
        for (id, advertisedSize, bodyBytes) in [
            ("wrong-len", 10, Data("0123456".utf8)),
            ("chunk-on-200", 10, Data("0123".utf8)),
            ("short-single", 4, Data("012".utf8)),
        ] {
            let badClient = ScriptedFileHTTPClient { request in
                let url = request.url!
                if request.httpMethod == "HEAD" {
                    let http = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: [
                            "Content-Type": "application/octet-stream",
                            "Content-Length": String(advertisedSize),
                        ]
                    )!
                    return (Data(), http)
                }
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/octet-stream",
                        "Content-Length": String(bodyBytes.count),
                    ]
                )!
                return (bodyBytes, http)
            }
            let badStore = try FileStore(
                directory: root.appendingPathComponent("bad-200-\(id)"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: badClient
            )
            do {
                _ = try await badStore.download(type: "Clip", id: id)
                XCTFail("Expected unexpectedPieceSize for \(id)")
            } catch let error as FileStoreError {
                XCTAssertEqual(error, .unexpectedPieceSize(expected: advertisedSize, actual: bodyBytes.count), id)
            }
            let stored = try await badStore.get(type: "Clip", id: id)
            XCTAssertNil(stored, id)
        }
    }

    func testClearAndClearByTypeCancelInFlightDownloadDuringHeadWithoutResurrection() async throws {
        let payload = Data("0123456789abcdef".utf8)

        // Part 1: clear() cancels an in-flight HEAD before any folder exists on disk.
        let allHeadGate = AsyncGate()
        let allHeadAttempts = LockedCounter()
        let allGetCount = LockedCounter()
        let allClient = ScriptedFileHTTPClient { request in
            let url = request.url!
            if request.httpMethod == "HEAD" {
                if allHeadAttempts.increment() == 1 {
                    await allHeadGate.enterAndWait()
                }
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/octet-stream",
                        "Content-Length": String(payload.count),
                    ]
                )!
                return (Data(), http)
            }
            _ = allGetCount.increment()
            return rangeResponse(url: url, request: request, payload: payload)
        }

        let allStore = try FileStore(
            directory: root.appendingPathComponent("clear-all-head"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 4,
            client: allClient
        )
        let allRecorder = EventRecorder()
        _ = await allStore.subscribe { allRecorder.record($0) }

        let cancelledAllTask = Task { try await allStore.download(type: "Clip", id: "pending") }
        await allHeadGate.waitUntilEntered()

        let folderAll = allStore.root.appendingPathComponent("type-Clip/pending", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folderAll.path))

        let clearedAll = await allStore.clear()
        XCTAssertEqual(clearedAll, 0)

        await allHeadGate.release()
        do {
            _ = try await cancelledAllTask.value
            XCTFail("Expected CancellationError when clear() runs during HEAD")
        } catch is CancellationError {
            // Expected
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: folderAll.path))
        let allAfterStat = await allStore.stat(type: "Clip", id: "pending")
        XCTAssertNil(allAfterStat)
        let allAfterData = try await allStore.get(type: "Clip", id: "pending")
        XCTAssertNil(allAfterData)
        XCTAssertEqual(allGetCount.value, 0)
        XCTAssertFalse(allRecorder.events.contains(.fetched(type: "Clip", id: "pending")))

        // Subsequent fresh download succeeds cleanly.
        let freshAllURL = try await allStore.download(type: "Clip", id: "pending")
        XCTAssertEqual(try Data(contentsOf: freshAllURL), payload)
        XCTAssertEqual(allHeadAttempts.value, 2)
        XCTAssertTrue(allRecorder.events.contains(.fetched(type: "Clip", id: "pending")))

        // Part 2: clear(type:) only cancels matching types during HEAD and leaves other types intact.
        let clipGate = AsyncGate()
        let coverGate = AsyncGate()
        let clipHeadAttempts = LockedCounter()
        let typedClient = ScriptedFileHTTPClient { request in
            let url = request.url!
            if request.httpMethod == "HEAD" {
                if url.path.contains("/Clip/a"), clipHeadAttempts.increment() == 1 {
                    await clipGate.enterAndWait()
                } else if url.path.contains("/Cover/b") {
                    await coverGate.enterAndWait()
                }
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/octet-stream",
                        "Content-Length": String(payload.count),
                    ]
                )!
                return (Data(), http)
            }
            return rangeResponse(url: url, request: request, payload: payload)
        }

        let typedStore = try FileStore(
            directory: root.appendingPathComponent("clear-type-head"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 4,
            client: typedClient
        )
        let typedRecorder = EventRecorder()
        _ = await typedStore.subscribe { typedRecorder.record($0) }

        let clipTask = Task { try await typedStore.download(type: "Clip", id: "a") }
        let coverTask = Task { try await typedStore.download(type: "Cover", id: "b") }
        await clipGate.waitUntilEntered()
        await coverGate.waitUntilEntered()

        // Clearing an unrelated type cancels neither.
        let clearedOther = await typedStore.clear(type: "Other")
        XCTAssertEqual(clearedOther, 0)

        // Clearing Clip cancels only Clip/a, while Cover/b finishes normally.
        let clearedClip = await typedStore.clear(type: "Clip")
        XCTAssertEqual(clearedClip, 0)

        await clipGate.release()
        await coverGate.release()

        do {
            _ = try await clipTask.value
            XCTFail("Expected CancellationError for Clip/a after clear(type: Clip)")
        } catch is CancellationError {
            // Expected
        }
        let coverURL = try await coverTask.value
        XCTAssertEqual(try Data(contentsOf: coverURL), payload)
        XCTAssertTrue(typedRecorder.events.contains(.fetched(type: "Cover", id: "b")))
        XCTAssertFalse(typedRecorder.events.contains(.fetched(type: "Clip", id: "a")))
        let clipAfterClear = try await typedStore.get(type: "Clip", id: "a")
        XCTAssertNil(clipAfterClear)

        // Fresh download of Clip/a succeeds.
        let redownloadedClip = try await typedStore.download(type: "Clip", id: "a")
        XCTAssertEqual(try Data(contentsOf: redownloadedClip), payload)
        XCTAssertEqual(clipHeadAttempts.value, 2)
    }

    func testPruneCancelsNonKeptInFlightDownloadsWhileKeptDownloadCompletes() async throws {
        let keptPayload = Data("kept-payload-123".utf8)
        let dropHeadPayload = Data("drop-head-123456".utf8)
        let dropMidPayload = Data("drop-mid-1234567".utf8)

        let keptGate = AsyncGate()
        let dropHeadGate = AsyncGate()
        let dropMidGate = AsyncGate()
        let keptPaused = LockedFlag()
        let dropMidPaused = LockedFlag()
        let dropMidGetCount = LockedCounter()

        let client = ScriptedFileHTTPClient { request in
            let url = request.url!
            let payload: Data
            if url.path.contains("/Clip/keep") {
                payload = keptPayload
                if request.httpMethod == "GET",
                   request.value(forHTTPHeaderField: "Range") == "bytes=4-7",
                   keptPaused.testAndSet() {
                    await keptGate.enterAndWait()
                }
            } else if url.path.contains("/Clip/drop-head") {
                payload = dropHeadPayload
                if request.httpMethod == "HEAD" {
                    await dropHeadGate.enterAndWait()
                }
            } else if url.path.contains("/Clip/drop-mid") {
                payload = dropMidPayload
                if request.httpMethod == "GET" {
                    _ = dropMidGetCount.increment()
                    if request.value(forHTTPHeaderField: "Range") == "bytes=4-7",
                       dropMidPaused.testAndSet() {
                        await dropMidGate.enterAndWait()
                    }
                }
            } else {
                let http = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(), http)
            }

            if request.httpMethod == "HEAD" {
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/octet-stream",
                        "Content-Length": String(payload.count),
                    ]
                )!
                return (Data(), http)
            }
            return rangeResponse(url: url, request: request, payload: payload)
        }

        let store = try FileStore(
            directory: root.appendingPathComponent("prune-inflight"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 4,
            client: client
        )
        let recorder = EventRecorder()
        _ = await store.subscribe { recorder.record($0) }

        let keptTask = Task { try await store.download(type: "Clip", id: "keep") }
        let dropHeadTask = Task { try await store.download(type: "Clip", id: "drop-head") }
        let dropMidTask = Task { try await store.download(type: "Clip", id: "drop-mid") }

        await keptGate.waitUntilEntered()
        await dropHeadGate.waitUntilEntered()
        await dropMidGate.waitUntilEntered()

        // drop-mid already wrote chunk 1 to disk; prune removes its partial immediately and cancels both drops.
        let dropMidFolder = store.root.appendingPathComponent("type-Clip/drop-mid", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dropMidFolder.appendingPathComponent("partial").path))

        let pruned = await store.prune(type: "Clip", keepingIds: ["keep"])
        XCTAssertEqual(pruned, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dropMidFolder.path))

        await keptGate.release()
        await dropHeadGate.release()
        await dropMidGate.release()

        do {
            _ = try await dropHeadTask.value
            XCTFail("Expected CancellationError for pruned drop-head download")
        } catch is CancellationError {
            // Expected
        }
        do {
            _ = try await dropMidTask.value
            XCTFail("Expected CancellationError for pruned drop-mid download")
        } catch is CancellationError {
            // Expected
        }

        let keptURL = try await keptTask.value
        XCTAssertEqual(try Data(contentsOf: keptURL), keptPayload)
        XCTAssertEqual(dropMidGetCount.value, 2)

        let dropHeadStat = await store.stat(type: "Clip", id: "drop-head")
        let dropMidStat = await store.stat(type: "Clip", id: "drop-mid")
        XCTAssertNil(dropHeadStat)
        XCTAssertNil(dropMidStat)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dropMidFolder.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.root.appendingPathComponent("type-Clip/drop-head", isDirectory: true).path))

        XCTAssertTrue(recorder.events.contains(.fetched(type: "Clip", id: "keep")))
        XCTAssertFalse(recorder.events.contains(.fetched(type: "Clip", id: "drop-head")))
        XCTAssertFalse(recorder.events.contains(.fetched(type: "Clip", id: "drop-mid")))
    }

    func testRemoveCancelsMultiChunkDownloadCleansPartialsAndAllowsImmediateAttachOrRedownload() async throws {
        let remotePayload = Data("0123456789abcdef".utf8)

        // Case 1: remove() mid-download followed immediately by attach() before old GET returns.
        let attachCaseGate = AsyncGate()
        let attachCasePaused = LockedFlag()
        let attachCaseGetCount = LockedCounter()
        let attachClient = ScriptedFileHTTPClient { request in
            let url = request.url!
            if request.httpMethod == "HEAD" {
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/octet-stream",
                        "Content-Length": String(remotePayload.count),
                    ]
                )!
                return (Data(), http)
            }
            _ = attachCaseGetCount.increment()
            if request.value(forHTTPHeaderField: "Range") == "bytes=4-7",
               attachCasePaused.testAndSet() {
                await attachCaseGate.enterAndWait()
            }
            return rangeResponse(url: url, request: request, payload: remotePayload)
        }

        let attachStore = try FileStore(
            directory: root.appendingPathComponent("remove-then-attach"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 4,
            client: attachClient
        )
        let attachRecorder = EventRecorder()
        _ = await attachStore.subscribe { attachRecorder.record($0) }

        let oldAttachDownload = Task { try await attachStore.download(type: "Clip", id: "item") }
        await attachCaseGate.waitUntilEntered()

        let attachFolder = attachStore.root.appendingPathComponent("type-Clip/item", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: attachFolder.appendingPathComponent("partial").path))

        // remove() completes promptly without blocking on the paused chunk 2 GET and wipes partial.
        await attachStore.remove(type: "Clip", id: "item")
        XCTAssertFalse(FileManager.default.fileExists(atPath: attachFolder.path))

        // Immediately attach a replacement record before the old cancelled GET resumes.
        let replacement = Data("fresh-local-bytes".utf8)
        _ = try await attachStore.attach(type: "Clip", id: "item", data: replacement)

        await attachCaseGate.release()
        do {
            _ = try await oldAttachDownload.value
            XCTFail("Expected CancellationError for removed in-flight download")
        } catch is CancellationError {
            // Expected
        }

        // Old download stopped after chunk 2 (never requested chunks 3/4), did not emit .fetched,
        // and did not clobber or delete the newly attached replacement file.
        XCTAssertEqual(attachCaseGetCount.value, 2)
        let storedReplacement = try await attachStore.get(type: "Clip", id: "item")
        XCTAssertEqual(storedReplacement, replacement)
        XCTAssertFalse(attachRecorder.events.contains(.fetched(type: "Clip", id: "item")))
        XCTAssertEqual(
            attachRecorder.events.filter {
                switch $0 {
                case .removed(type: "Clip", id: "item"), .added(type: "Clip", id: "item"):
                    return true
                default:
                    return false
                }
            },
            [.removed(type: "Clip", id: "item"), .added(type: "Clip", id: "item")]
        )

        // Case 2: remove() mid-download followed immediately by a fresh download before old GET returns.
        let redownloadGate = AsyncGate()
        let redownloadPaused = LockedFlag()
        let headCount = LockedCounter()
        let redownloadClient = ScriptedFileHTTPClient { request in
            let url = request.url!
            if request.httpMethod == "HEAD" {
                _ = headCount.increment()
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/octet-stream",
                        "Content-Length": String(remotePayload.count),
                    ]
                )!
                return (Data(), http)
            }
            if request.value(forHTTPHeaderField: "Range") == "bytes=4-7",
               redownloadPaused.testAndSet() {
                await redownloadGate.enterAndWait()
            }
            return rangeResponse(url: url, request: request, payload: remotePayload)
        }

        let redownloadStore = try FileStore(
            directory: root.appendingPathComponent("remove-then-redownload"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 4,
            client: redownloadClient
        )
        let redownloadRecorder = EventRecorder()
        _ = await redownloadStore.subscribe { redownloadRecorder.record($0) }

        let staleDownload = Task { try await redownloadStore.download(type: "Clip", id: "item") }
        await redownloadGate.waitUntilEntered()

        await redownloadStore.remove(type: "Clip", id: "item")

        // Start and complete a brand-new download while the old download's GET is still paused.
        let freshURL = try await redownloadStore.download(type: "Clip", id: "item")
        XCTAssertEqual(try Data(contentsOf: freshURL), remotePayload)
        XCTAssertEqual(headCount.value, 2)

        await redownloadGate.release()
        do {
            _ = try await staleDownload.value
            XCTFail("Expected CancellationError for stale download")
        } catch is CancellationError {
            // Expected
        }

        // Newly downloaded file remains intact and only one .fetched event was emitted (after .removed).
        let freshBytes = try await redownloadStore.get(type: "Clip", id: "item")
        XCTAssertEqual(freshBytes, remotePayload)
        let lifecycle = redownloadRecorder.events.filter {
            switch $0 {
            case .removed(type: "Clip", id: "item"), .fetched(type: "Clip", id: "item"):
                return true
            default:
                return false
            }
        }
        XCTAssertEqual(lifecycle, [.removed(type: "Clip", id: "item"), .fetched(type: "Clip", id: "item")])
    }

    func testCoalescedDownloadFansOutProgressToAllConcurrentCallersAndUnregistersCancelledCallers() async throws {
        let payload = Data("0123456789abcdef".utf8)
        let headGate = AsyncGate()
        let chunk2Gate = AsyncGate()
        let headCount = LockedCounter()
        let getCount = LockedCounter()

        let client = ScriptedFileHTTPClient { request in
            let url = request.url!
            if request.httpMethod == "HEAD" {
                _ = headCount.increment()
                await headGate.enterAndWait()
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/octet-stream",
                        "Content-Length": String(payload.count),
                    ]
                )!
                return (Data(), http)
            }
            _ = getCount.increment()
            if request.value(forHTTPHeaderField: "Range") == "bytes=4-7" {
                await chunk2Gate.enterAndWait()
            }
            return rangeResponse(url: url, request: request, payload: payload)
        }

        let store = try FileStore(
            directory: root.appendingPathComponent("progress-fanout"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 4,
            client: client
        )

        let progressA = LockedBox<[TransferProgress]>([])
        let progressB = LockedBox<[TransferProgress]>([])
        let progressC = LockedBox<[TransferProgress]>([])

        let callerA = Task {
            try await store.download(type: "Clip", id: "fanout") { update in
                progressA.mutate { $0.append(update) }
            }
        }
        await headGate.waitUntilEntered()

        let callerB = Task {
            try await store.download(type: "Clip", id: "fanout") { update in
                progressB.mutate { $0.append(update) }
            }
        }
        let callerC = Task {
            try await store.download(type: "Clip", id: "fanout") { update in
                progressC.mutate { $0.append(update) }
            }
        }
        while await store.downloadProgressListenerCount(type: "Clip", id: "fanout") < 3 {
            await Task.yield()
        }

        await headGate.release()
        await chunk2Gate.waitUntilEntered()

        // After chunk 1, all three callers received the first progress update.
        XCTAssertEqual(progressA.get(), [TransferProgress(transferred: 4, size: 16)])
        XCTAssertEqual(progressB.get(), [TransferProgress(transferred: 4, size: 16)])
        XCTAssertEqual(progressC.get(), [TransferProgress(transferred: 4, size: 16)])

        // Cancel caller C mid-transfer; caller C fails immediately with CancellationError
        // and its progress listener is unregistered before chunk 2 finishes.
        callerC.cancel()
        do {
            _ = try await callerC.value
            XCTFail("Expected CancellationError for cancelled caller C")
        } catch is CancellationError {
            // Expected
        }
        let listenersAfterCancel = await store.downloadProgressListenerCount(type: "Clip", id: "fanout")
        XCTAssertEqual(listenersAfterCancel, 2)

        await chunk2Gate.release()

        let urlA = try await callerA.value
        let urlB = try await callerB.value

        XCTAssertEqual(urlA, urlB)
        XCTAssertEqual(try Data(contentsOf: urlA), payload)
        XCTAssertEqual(headCount.value, 1)
        XCTAssertEqual(getCount.value, 4)

        let expectedFull: [TransferProgress] = [
            TransferProgress(transferred: 4, size: 16),
            TransferProgress(transferred: 8, size: 16),
            TransferProgress(transferred: 12, size: 16),
            TransferProgress(transferred: 16, size: 16),
        ]
        XCTAssertEqual(progressA.get(), expectedFull)
        XCTAssertEqual(progressB.get(), expectedFull)
        XCTAssertEqual(progressC.get(), [TransferProgress(transferred: 4, size: 16)])

        let remainingListeners = await store.downloadProgressListenerCount(type: "Clip", id: "fanout")
        XCTAssertEqual(remainingListeners, 0)
    }

    func testMidDownloadPinAndUnpinPersistThroughCompletion() async throws {
        let payload = Data("0123456789abcdef".utf8)
        let pinChunk2Gate = AsyncGate()
        let unpinChunk2Gate = AsyncGate()

        let client = ScriptedFileHTTPClient { request in
            let url = request.url!
            if request.httpMethod == "HEAD" {
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/octet-stream",
                        "Content-Length": String(payload.count),
                    ]
                )!
                return (Data(), http)
            }
            if request.value(forHTTPHeaderField: "Range") == "bytes=4-7" {
                if url.path.hasSuffix("/pin-mid") {
                    await pinChunk2Gate.enterAndWait()
                } else if url.path.hasSuffix("/unpin-mid") {
                    await unpinChunk2Gate.enterAndWait()
                }
            }
            return rangeResponse(url: url, request: request, payload: payload)
        }

        let store = try FileStore(
            directory: root.appendingPathComponent("mid-download-pin"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 4,
            client: client
        )

        // Case 1: pin() during an in-flight download persists through remaining chunks and completion.
        let pinDownload = Task { try await store.download(type: "Clip", id: "pin-mid") }
        await pinChunk2Gate.waitUntilEntered()
        let pinned = try await store.pin(type: "Clip", id: "pin-mid")
        XCTAssertTrue(pinned)
        await pinChunk2Gate.release()

        let pinnedURL = try await pinDownload.value
        XCTAssertEqual(try Data(contentsOf: pinnedURL), payload)
        let pinnedStat = await store.stat(type: "Clip", id: "pin-mid")
        XCTAssertEqual(pinnedStat?.pinned, true)
        let freedWhilePinned = await store.free(bytes: Int64(payload.count))
        XCTAssertEqual(freedWhilePinned, 0)

        // Case 2: unpin() during a resumed download of a pinned partial persists through completion.
        let partialFolder = store.root.appendingPathComponent("type-Clip/unpin-mid", isDirectory: true)
        try FileManager.default.createDirectory(at: partialFolder, withIntermediateDirectories: true)
        try Data("0123".utf8).write(to: partialFolder.appendingPathComponent("partial"))
        let seededMeta = FileStore.StoredMeta(
            type: "Clip",
            id: "unpin-mid",
            name: "",
            contentType: "application/octet-stream",
            size: Int64(payload.count),
            piece: 4,
            received: 4,
            upload: nil,
            complete: false,
            uploaded: true,
            pinned: true,
            failed: nil,
            addedAt: 100,
            usedAt: 100
        )
        try JSONEncoder().encode(seededMeta).write(to: partialFolder.appendingPathComponent("meta.json"))

        let unpinDownload = Task { try await store.download(type: "Clip", id: "unpin-mid") }
        await unpinChunk2Gate.waitUntilEntered()
        let unpinned = try await store.unpin(type: "Clip", id: "unpin-mid")
        XCTAssertTrue(unpinned)
        await unpinChunk2Gate.release()

        let unpinnedURL = try await unpinDownload.value
        XCTAssertEqual(try Data(contentsOf: unpinnedURL), payload)
        let unpinnedStat = await store.stat(type: "Clip", id: "unpin-mid")
        XCTAssertEqual(unpinnedStat?.pinned, false)
        let freedAfterUnpin = await store.free(bytes: Int64(payload.count))
        XCTAssertEqual(freedAfterUnpin, Int64(payload.count))
    }

    func testDownloadAndOpenFromAlreadyCancelledTaskThrowImmediatelyWithoutNetwork() async throws {
        let server = FakeFilesServer()
        server.hold(type: "Clip", id: "remote", data: Data("0123456789abcdef".utf8))
        let store = try makeStore(server: server, chunkSize: 4)
        let budgetStore = try makeStore(server: server, chunkSize: 4, budget: 4)

        let cancelledDownload = Task<URL, Error> {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.download(type: "Clip", id: "remote")
        }
        do {
            _ = try await cancelledDownload.value
            XCTFail("Expected CancellationError from already-cancelled download")
        } catch is CancellationError {
            // Expected
        }

        let cancelledOpen = Task<Data, Error> {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.open(type: "Clip", id: "remote")
        }
        do {
            _ = try await cancelledOpen.value
            XCTFail("Expected CancellationError from already-cancelled open")
        } catch is CancellationError {
            // Expected
        }

        let cancelledOverBudgetOpen = Task<Data, Error> {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await budgetStore.open(type: "Clip", id: "remote")
        }
        do {
            _ = try await cancelledOverBudgetOpen.value
            XCTFail("Expected CancellationError from already-cancelled over-budget open")
        } catch is CancellationError {
            // Expected
        }

        XCTAssertTrue(server.requests.isEmpty)
        let key = try XCTUnwrap(FileStore.recordKey("Clip", "remote"))
        let active = await store.isDownloading(key)
        XCTAssertFalse(active)
        let waiters = await waiterCount(in: store, type: "Clip", id: "remote")
        XCTAssertEqual(waiters, 0)
        let listeners = await store.downloadProgressListenerCount(type: "Clip", id: "remote")
        XCTAssertEqual(listeners, 0)
    }

    func testSoleCallerCancellationCancelsUnderlyingDownloadAndPreservesResumablePartial() async throws {
        let payload = Data("0123456789abcdef".utf8)

        for withProgress in [false, true] {
            let label = withProgress ? "with-progress" : "no-progress"
            let chunk2Gate = CancellableGate()
            let pausedOnce = LockedFlag()
            let headCount = LockedCounter()
            let requestedRanges = LockedBox<[String]>([])

            let client = ScriptedFileHTTPClient { request in
                let url = request.url!
                if request.httpMethod == "HEAD" {
                    _ = headCount.increment()
                    let http = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: [
                            "Content-Type": "application/octet-stream",
                            "Content-Length": String(payload.count),
                        ]
                    )!
                    return (Data(), http)
                }
                let range = request.value(forHTTPHeaderField: "Range") ?? ""
                requestedRanges.mutate { $0.append(range) }
                if range == "bytes=4-7", pausedOnce.testAndSet() {
                    try await chunk2Gate.enterAndWait()
                }
                return rangeResponse(url: url, request: request, payload: payload)
            }

            let store = try FileStore(
                directory: root.appendingPathComponent("sole-cancel-\(label)"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: client
            )
            let progress = LockedBox<[TransferProgress]>([])

            let caller = Task {
                if withProgress {
                    return try await store.download(type: "Clip", id: "clip") { update in
                        progress.mutate { $0.append(update) }
                    }
                }
                return try await store.download(type: "Clip", id: "clip")
            }

            await chunk2Gate.waitUntilEntered()
            caller.cancel()

            // Caller fails promptly without waiting for chunk2Gate.release().
            do {
                _ = try await caller.value
                XCTFail("Expected CancellationError for sole caller (\(label))")
            } catch is CancellationError {
                // Expected
            }

            // Underlying download task was cancelled and removed.
            await chunk2Gate.waitUntilCancelled()
            while await !store.invalidatedDownloadTokens.isEmpty {
                await Task.yield()
            }
            let key = try XCTUnwrap(FileStore.recordKey("Clip", "clip"))
            let stillDownloading = await store.isDownloading(key)
            XCTAssertFalse(stillDownloading, label)
            let remainingWaiters = await waiterCount(in: store, type: "Clip", id: "clip")
            XCTAssertEqual(remainingWaiters, 0, label)
            let remainingListeners = await store.downloadProgressListenerCount(type: "Clip", id: "clip")
            XCTAssertEqual(remainingListeners, 0, label)
            XCTAssertEqual(requestedRanges.get(), ["bytes=0-3", "bytes=4-7"], label)
            if withProgress {
                XCTAssertEqual(progress.get(), [TransferProgress(transferred: 4, size: 16)], label)
            }

            // Subsequent download resumes cleanly from committed chunk 1 without another HEAD.
            requestedRanges.set([])
            let resumedURL = try await store.download(type: "Clip", id: "clip")
            XCTAssertEqual(try Data(contentsOf: resumedURL), payload, label)
            XCTAssertEqual(headCount.value, 1, label)
            XCTAssertEqual(requestedRanges.get(), ["bytes=4-7", "bytes=8-11", "bytes=12-15"], label)
        }
    }

    func testOpenCancellationFailsPromptlyDuringDownloadAndDuringUncachedFallback() async throws {
        let payload = Data("0123456789abcdef".utf8)

        // Part 1: open() cancelled mid-download stops underlying download and keeps partial resumable.
        let chunk2Gate = CancellableGate()
        let pausedOnce = LockedFlag()
        let downloadClient = ScriptedFileHTTPClient { request in
            let url = request.url!
            if request.httpMethod == "HEAD" {
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/octet-stream",
                        "Content-Length": String(payload.count),
                    ]
                )!
                return (Data(), http)
            }
            if request.value(forHTTPHeaderField: "Range") == "bytes=4-7", pausedOnce.testAndSet() {
                try await chunk2Gate.enterAndWait()
            }
            return rangeResponse(url: url, request: request, payload: payload)
        }
        let store = try FileStore(
            directory: root.appendingPathComponent("open-cancel-download"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 4,
            client: downloadClient
        )

        let openTask = Task { try await store.open(type: "Clip", id: "song") }
        await chunk2Gate.waitUntilEntered()
        openTask.cancel()

        do {
            _ = try await openTask.value
            XCTFail("Expected CancellationError when open() is cancelled mid-download")
        } catch is CancellationError {
            // Expected
        }
        await chunk2Gate.waitUntilCancelled()
        let resumedBytes = try await store.open(type: "Clip", id: "song")
        XCTAssertEqual(resumedBytes, payload)

        // Part 2: open() over budget falls back to fetchWholeUncached and honours cancellation there too.
        let uncachedGate = CancellableGate()
        let uncachedClient = ScriptedFileHTTPClient { request in
            let url = request.url!
            if request.httpMethod == "HEAD" {
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/octet-stream",
                        "Content-Length": String(payload.count),
                    ]
                )!
                return (Data(), http)
            }
            try await uncachedGate.enterAndWait()
            let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (payload, http)
        }
        let tightStore = try FileStore(
            directory: root.appendingPathComponent("open-cancel-uncached"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 4,
            budget: 8,
            client: uncachedClient
        )

        let uncachedTask = Task { try await tightStore.open(type: "Clip", id: "big") }
        await uncachedGate.waitUntilEntered()
        uncachedTask.cancel()
        do {
            _ = try await uncachedTask.value
            XCTFail("Expected CancellationError when open() is cancelled during uncached fallback")
        } catch is CancellationError {
            // Expected
        }
        await uncachedGate.waitUntilCancelled()
    }

    func testSharedDownloadCancelsOnlyWhenLastWaiterCancels() async throws {
        let payload = Data("0123456789abcdef".utf8)

        // Part 1: A and B share a download; cancelling A fails A promptly while B finishes without restart.
        do {
            let chunk2Gate = CancellableGate()
            let headCount = LockedCounter()
            let getCount = LockedCounter()
            let client = ScriptedFileHTTPClient { request in
                let url = request.url!
                if request.httpMethod == "HEAD" {
                    _ = headCount.increment()
                    let http = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: [
                            "Content-Type": "application/octet-stream",
                            "Content-Length": String(payload.count),
                        ]
                    )!
                    return (Data(), http)
                }
                _ = getCount.increment()
                if request.value(forHTTPHeaderField: "Range") == "bytes=4-7" {
                    try await chunk2Gate.enterAndWait()
                }
                return rangeResponse(url: url, request: request, payload: payload)
            }
            let store = try FileStore(
                directory: root.appendingPathComponent("shared-one-cancels"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: client
            )

            let progressA = LockedBox<[TransferProgress]>([])
            let progressB = LockedBox<[TransferProgress]>([])
            let callerA = Task {
                try await store.download(type: "Clip", id: "shared") { update in
                    progressA.mutate { $0.append(update) }
                }
            }
            await chunk2Gate.waitUntilEntered()

            let callerB = Task {
                try await store.download(type: "Clip", id: "shared") { update in
                    progressB.mutate { $0.append(update) }
                }
            }
            while await waiterCount(in: store, type: "Clip", id: "shared") < 2 {
                await Task.yield()
            }

            callerA.cancel()
            do {
                _ = try await callerA.value
                XCTFail("Expected CancellationError for caller A")
            } catch is CancellationError {
                // Expected
            }

            let key = try XCTUnwrap(FileStore.recordKey("Clip", "shared"))
            let activeAfterA = await store.isDownloading(key)
            XCTAssertTrue(activeAfterA)
            let waitersAfterA = await waiterCount(in: store, type: "Clip", id: "shared")
            XCTAssertEqual(waitersAfterA, 1)
            let listenersAfterA = await store.downloadProgressListenerCount(type: "Clip", id: "shared")
            XCTAssertEqual(listenersAfterA, 1)
            let underlyingCancelled = await chunk2Gate.isCancelled
            XCTAssertFalse(underlyingCancelled)

            await chunk2Gate.release()
            let urlB = try await callerB.value
            XCTAssertEqual(try Data(contentsOf: urlB), payload)
            XCTAssertEqual(headCount.value, 1)
            XCTAssertEqual(getCount.value, 4)
            XCTAssertEqual(progressA.get(), [TransferProgress(transferred: 4, size: 16)])
            XCTAssertEqual(progressB.get(), [
                TransferProgress(transferred: 8, size: 16),
                TransferProgress(transferred: 12, size: 16),
                TransferProgress(transferred: 16, size: 16),
            ])
        }

        // Part 2: Cancelling BOTH A and B (without progress callbacks) cancels underlying download
        // only when the second waiter cancels, and a later caller resumes cleanly.
        do {
            let chunk2Gate = CancellableGate()
            let pausedOnce = LockedFlag()
            let headCount = LockedCounter()
            let requestedRanges = LockedBox<[String]>([])
            let client = ScriptedFileHTTPClient { request in
                let url = request.url!
                if request.httpMethod == "HEAD" {
                    _ = headCount.increment()
                    let http = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: [
                            "Content-Type": "application/octet-stream",
                            "Content-Length": String(payload.count),
                        ]
                    )!
                    return (Data(), http)
                }
                let range = request.value(forHTTPHeaderField: "Range") ?? ""
                requestedRanges.mutate { $0.append(range) }
                if range == "bytes=4-7", pausedOnce.testAndSet() {
                    try await chunk2Gate.enterAndWait()
                }
                return rangeResponse(url: url, request: request, payload: payload)
            }
            let store = try FileStore(
                directory: root.appendingPathComponent("shared-both-cancel"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: client
            )

            let callerA = Task { try await store.download(type: "Clip", id: "both") }
            await chunk2Gate.waitUntilEntered()
            let callerB = Task { try await store.download(type: "Clip", id: "both") }
            while await waiterCount(in: store, type: "Clip", id: "both") < 2 {
                await Task.yield()
            }

            callerA.cancel()
            do {
                _ = try await callerA.value
                XCTFail("Expected CancellationError for caller A")
            } catch is CancellationError {
                // Expected
            }
            let key = try XCTUnwrap(FileStore.recordKey("Clip", "both"))
            let activeAfterA = await store.isDownloading(key)
            XCTAssertTrue(activeAfterA)
            let cancelledAfterA = await chunk2Gate.isCancelled
            XCTAssertFalse(cancelledAfterA)

            callerB.cancel()
            do {
                _ = try await callerB.value
                XCTFail("Expected CancellationError for caller B")
            } catch is CancellationError {
                // Expected
            }
            await chunk2Gate.waitUntilCancelled()
            while await !store.invalidatedDownloadTokens.isEmpty {
                await Task.yield()
            }
            let activeAfterB = await store.isDownloading(key)
            XCTAssertFalse(activeAfterB)
            let waitersAfterB = await waiterCount(in: store, type: "Clip", id: "both")
            XCTAssertEqual(waitersAfterB, 0)

            // Fresh caller resumes from chunk 1 without another HEAD.
            requestedRanges.set([])
            let resumedURL = try await store.download(type: "Clip", id: "both")
            XCTAssertEqual(try Data(contentsOf: resumedURL), payload)
            XCTAssertEqual(headCount.value, 1)
            XCTAssertEqual(requestedRanges.get(), ["bytes=4-7", "bytes=8-11", "bytes=12-15"])
        }
    }

    func testRemovePruneAndClearPromptlyFailMultipleDownloadWaitersWithoutResurrection() async throws {
        let payload = Data("0123456789abcdef".utf8)

        enum InvalidationKind: String, CaseIterable {
            case remove, prune, clear
        }

        for kind in InvalidationKind.allCases {
            // Use non-cancelling AsyncGate to prove waiters fail IMMEDIATELY on invalidation
            // and that a late HTTP response after invalidation never resurrects deleted files.
            let chunk2Gate = AsyncGate()
            let getCount = LockedCounter()
            let client = ScriptedFileHTTPClient { request in
                let url = request.url!
                if request.httpMethod == "HEAD" {
                    let http = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: [
                            "Content-Type": "application/octet-stream",
                            "Content-Length": String(payload.count),
                        ]
                    )!
                    return (Data(), http)
                }
                _ = getCount.increment()
                if request.value(forHTTPHeaderField: "Range") == "bytes=4-7" {
                    await chunk2Gate.enterAndWait()
                }
                return rangeResponse(url: url, request: request, payload: payload)
            }

            let store = try FileStore(
                directory: root.appendingPathComponent("invalidate-waiters-\(kind.rawValue)"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: client
            )

            let callerA = Task {
                try await store.download(type: "Clip", id: "target") { _ in }
            }
            await chunk2Gate.waitUntilEntered()
            let callerB = Task {
                try await store.download(type: "Clip", id: "target")
            }
            while await waiterCount(in: store, type: "Clip", id: "target") < 2 {
                await Task.yield()
            }

            switch kind {
            case .remove:
                await store.remove(type: "Clip", id: "target")
            case .prune:
                _ = await store.prune(type: "Clip", keepingIds: [])
            case .clear:
                _ = await store.clear(type: "Clip")
            }

            // Both waiters fail with CancellationError immediately, BEFORE chunk2Gate.release().
            do {
                _ = try await callerA.value
                XCTFail("Expected CancellationError for waiter A on \(kind.rawValue)")
            } catch is CancellationError {
                // Expected
            }
            do {
                _ = try await callerB.value
                XCTFail("Expected CancellationError for waiter B on \(kind.rawValue)")
            } catch is CancellationError {
                // Expected
            }

            let key = try XCTUnwrap(FileStore.recordKey("Clip", "target"))
            let active = await store.isDownloading(key)
            XCTAssertFalse(active, kind.rawValue)
            let waiters = await waiterCount(in: store, type: "Clip", id: "target")
            XCTAssertEqual(waiters, 0, kind.rawValue)
            let listeners = await store.downloadProgressListenerCount(type: "Clip", id: "target")
            XCTAssertEqual(listeners, 0, kind.rawValue)

            // Releasing the late GET must unwind cleanly without resurrecting the deleted record
            // or issuing further GETs.
            await chunk2Gate.release()
            while await !store.invalidatedDownloadTokens.isEmpty {
                await Task.yield()
            }
            let dataAfter = try await store.get(type: "Clip", id: "target")
            XCTAssertNil(dataAfter, kind.rawValue)
            let folder = store.root.appendingPathComponent("type-Clip/target", isDirectory: true)
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), kind.rawValue)
            XCTAssertEqual(getCount.value, 2, kind.rawValue)
        }
    }

    func testDownloadCancellationRaceInterleavingsNeverLeakOrDoubleResumeContinuations() async throws {
        let payload = Data("0123456789abcdef".utf8)
        let server = FakeFilesServer()
        let store = try makeStore(server: server, chunkSize: 4)

        for iteration in 0..<50 {
            let id = "race-\(iteration)"
            server.hold(type: "Clip", id: id, data: payload)

            let tasks = (0..<4).map { idx in
                Task {
                    try await store.download(type: "Clip", id: id) { _ in }
                }
            }
            // Cancel subsets at different points (including immediately before actor registration).
            tasks[0].cancel()
            await Task.yield()
            tasks[1].cancel()
            if iteration % 2 == 0 {
                tasks[2].cancel()
                tasks[3].cancel()
            }

            for (idx, task) in tasks.enumerated() {
                do {
                    let url = try await task.value
                    XCTAssertEqual(try Data(contentsOf: url), payload, "iter \(iteration) task \(idx)")
                } catch is CancellationError {
                    // Expected for cancelled callers
                }
            }

            let key = try XCTUnwrap(FileStore.recordKey("Clip", id))
            let stillActive = await store.isDownloading(key)
            XCTAssertFalse(stillActive, "iter \(iteration)")
            let remainingWaiters = await waiterCount(in: store, type: "Clip", id: id)
            XCTAssertEqual(remainingWaiters, 0, "iter \(iteration)")
            while await !store.invalidatedDownloadTokens.isEmpty {
                await Task.yield()
            }

            // Regardless of whether all 4 cancelled or some survived, a fresh open always succeeds.
            let finalBytes = try await store.open(type: "Clip", id: id)
            XCTAssertEqual(finalBytes, payload, "iter \(iteration)")
        }
    }

    private func waiterCount(in store: FileStore, type: String, id: String) async -> Int {
        guard let key = FileStore.recordKey(type, id) else { return 0 }
        return await store.downloads[key]?.waiters.count ?? 0
    }

    private func syncWaiterCount(in store: FileStore) async -> Int {
        await store.activeSync?.waiters.count ?? 0
    }

    func testSyncFromAlreadyCancelledTaskReturnsImmediatelyWithoutNetwork() async throws {
        let server = FakeFilesServer(records: ["Clip/one", "Clip/two"])
        let store = try makeStore(server: server, chunkSize: 4)
        try await store.attach(type: "Clip", id: "one", data: Data("01234567".utf8))
        try await store.attach(type: "Clip", id: "two", data: Data("89abcdef".utf8))

        let cancelledSync = Task<FileSyncResult, Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            return await store.sync()
        }
        let result = await cancelledSync.value

        XCTAssertEqual(result, FileSyncResult(sent: 0, waiting: 2))
        XCTAssertTrue(server.requests.isEmpty)
        let activeSync = await store.activeSync
        let activeUpload = await store.activeUpload
        XCTAssertNil(activeSync)
        XCTAssertNil(activeUpload)
        let statOne = await store.stat(type: "Clip", id: "one")
        let statTwo = await store.stat(type: "Clip", id: "two")
        XCTAssertEqual(statOne?.uploaded, false)
        XCTAssertEqual(statTwo?.uploaded, false)
    }

    func testSoleSyncCallerCancellationCancelsInFlightUploadPromptlyAndResumesCleanly() async throws {
        // Part 1: Cancel during GET /upload stops immediately before any PUT.
        do {
            let server = FakeFilesServer(records: ["Clip/get-cancel"])
            let standingGate = CancellableGate()
            let pausedOnce = LockedFlag()
            let client = ScriptedFileHTTPClient { request in
                if request.httpMethod == "GET", pausedOnce.testAndSet() {
                    try await standingGate.enterAndWait()
                }
                return try await server.send(request)
            }
            let store = try FileStore(
                directory: root.appendingPathComponent("sync-cancel-get"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: client
            )
            try await store.attach(type: "Clip", id: "get-cancel", data: Data("01234567".utf8))

            let syncTask = Task { await store.sync() }
            await standingGate.waitUntilEntered()
            syncTask.cancel()

            let result = await syncTask.value
            XCTAssertEqual(result, FileSyncResult(sent: 0, waiting: 1))
            await standingGate.waitUntilCancelled()
            while await !store.invalidatedUploadTokens.isEmpty {
                await Task.yield()
            }
            let activeSync = await store.activeSync
            let activeUpload = await store.activeUpload
            XCTAssertNil(activeSync)
            XCTAssertNil(activeUpload)
            XCTAssertTrue(server.asked("PUT").isEmpty)

            let resumed = await store.sync()
            XCTAssertEqual(resumed, FileSyncResult(sent: 1, waiting: 0))
            XCTAssertEqual(server.fileData(for: "Clip/get-cancel"), Data("01234567".utf8))
        }

        // Part 2: Cancel mid-chunk PUT after first file finishes and first chunk of second file succeeds.
        do {
            let clock = TestClock()
            let server = FakeFilesServer(records: ["Clip/first", "Clip/second"])
            let chunk2Gate = CancellableGate()
            let pausedOnce = LockedFlag()
            let client = ScriptedFileHTTPClient { request in
                if request.httpMethod == "PUT",
                   request.url?.path.contains("/Clip/second") == true,
                   URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "offset" })?.value == "4",
                   pausedOnce.testAndSet() {
                    try await chunk2Gate.enterAndWait()
                }
                return try await server.send(request)
            }
            let store = try FileStore(
                directory: root.appendingPathComponent("sync-cancel-put"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: client,
                now: { clock.now() }
            )
            try await store.attach(type: "Clip", id: "first", data: Data("1234".utf8))
            clock.advance(by: 1)
            try await store.attach(type: "Clip", id: "second", data: Data("0123456789abcdef".utf8))

            let syncTask = Task { await store.sync() }
            await chunk2Gate.waitUntilEntered()
            syncTask.cancel()

            let partial = await syncTask.value
            XCTAssertEqual(partial, FileSyncResult(sent: 1, waiting: 1))
            await chunk2Gate.waitUntilCancelled()
            while await !store.invalidatedUploadTokens.isEmpty {
                await Task.yield()
            }
            let activeSync = await store.activeSync
            let activeUpload = await store.activeUpload
            XCTAssertNil(activeSync)
            XCTAssertNil(activeUpload)
            let firstStat = await store.stat(type: "Clip", id: "first")
            let secondStat = await store.stat(type: "Clip", id: "second")
            XCTAssertEqual(firstStat?.uploaded, true)
            XCTAssertEqual(secondStat?.uploaded, false)

            // Subsequent sync resumes Clip/second from offset 4 without resending chunk 0.
            server.clearRequests()
            let resumed = await store.sync()
            XCTAssertEqual(resumed, FileSyncResult(sent: 1, waiting: 0))
            XCTAssertEqual(server.asked("PUT").compactMap(\.offset), ["4", "8", "12"])
            XCTAssertEqual(server.fileData(for: "Clip/second"), Data("0123456789abcdef".utf8))
        }
    }

    func testSharedSyncCancelsUnderlyingUploadOnlyWhenLastWaiterCancels() async throws {
        // Part 1: Two concurrent sync() callers; cancelling one resumes only that caller while the other completes.
        do {
            let server = FakeFilesServer(records: ["Clip/shared"])
            let chunk2Gate = CancellableGate()
            let pausedOnce = LockedFlag()
            let client = ScriptedFileHTTPClient { request in
                if request.httpMethod == "PUT",
                   URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "offset" })?.value == "4",
                   pausedOnce.testAndSet() {
                    try await chunk2Gate.enterAndWait()
                }
                return try await server.send(request)
            }
            let store = try FileStore(
                directory: root.appendingPathComponent("sync-shared-one-cancels"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: client
            )
            try await store.attach(type: "Clip", id: "shared", data: Data("0123456789abcdef".utf8))

            let callerA = Task { await store.sync() }
            await chunk2Gate.waitUntilEntered()
            let callerB = Task { await store.sync() }
            while await syncWaiterCount(in: store) < 2 {
                await Task.yield()
            }

            callerA.cancel()
            let resultA = await callerA.value
            XCTAssertEqual(resultA, FileSyncResult(sent: 0, waiting: 1))

            let waitersAfterA = await syncWaiterCount(in: store)
            XCTAssertEqual(waitersAfterA, 1)
            let gateCancelledAfterA = await chunk2Gate.isCancelled
            XCTAssertFalse(gateCancelledAfterA)

            await chunk2Gate.release()
            let resultB = await callerB.value
            XCTAssertEqual(resultB, FileSyncResult(sent: 1, waiting: 0))
            XCTAssertEqual(server.fileData(for: "Clip/shared"), Data("0123456789abcdef".utf8))
            let activeAfterB = await store.activeSync
            XCTAssertNil(activeAfterB)
        }

        // Part 2: Cancelling both callers cancels the underlying upload only on the second cancellation.
        do {
            let server = FakeFilesServer(records: ["Clip/both"])
            let chunk2Gate = CancellableGate()
            let pausedOnce = LockedFlag()
            let client = ScriptedFileHTTPClient { request in
                if request.httpMethod == "PUT",
                   URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "offset" })?.value == "4",
                   pausedOnce.testAndSet() {
                    try await chunk2Gate.enterAndWait()
                }
                return try await server.send(request)
            }
            let store = try FileStore(
                directory: root.appendingPathComponent("sync-shared-both-cancel"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: client
            )
            try await store.attach(type: "Clip", id: "both", data: Data("0123456789abcdef".utf8))

            let callerA = Task { await store.sync() }
            await chunk2Gate.waitUntilEntered()
            let callerB = Task { await store.sync() }
            while await syncWaiterCount(in: store) < 2 {
                await Task.yield()
            }

            callerA.cancel()
            let resultA = await callerA.value
            XCTAssertEqual(resultA, FileSyncResult(sent: 0, waiting: 1))
            let gateCancelledAfterA = await chunk2Gate.isCancelled
            XCTAssertFalse(gateCancelledAfterA)

            callerB.cancel()
            let resultB = await callerB.value
            XCTAssertEqual(resultB, FileSyncResult(sent: 0, waiting: 1))
            await chunk2Gate.waitUntilCancelled()
            while await !store.invalidatedUploadTokens.isEmpty {
                await Task.yield()
            }
            let activeSync = await store.activeSync
            let activeUpload = await store.activeUpload
            XCTAssertNil(activeSync)
            XCTAssertNil(activeUpload)

            // Subsequent sync resumes cleanly from offset 4.
            server.clearRequests()
            let resumed = await store.sync()
            XCTAssertEqual(resumed, FileSyncResult(sent: 1, waiting: 0))
            XCTAssertEqual(server.asked("PUT").compactMap(\.offset), ["4", "8", "12"])
            XCTAssertEqual(server.fileData(for: "Clip/both"), Data("0123456789abcdef".utf8))
        }
    }

    func testRemoveDuringActiveUploadCancelsInFlightHTTPWithoutBlockingOtherQueuedFiles() async throws {
        // Case 1: remove() during GET /upload cancels immediately and continues draining the next file.
        do {
            let clock = TestClock()
            let server = FakeFilesServer(records: ["Clip/drop-get", "Clip/keep-get"])
            let standingGate = CancellableGate()
            let client = ScriptedFileHTTPClient { request in
                if request.httpMethod == "GET",
                   request.url?.path.contains("/Clip/drop-get") == true {
                    try await standingGate.enterAndWait()
                }
                return try await server.send(request)
            }
            let store = try FileStore(
                directory: root.appendingPathComponent("remove-during-get"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: client,
                now: { clock.now() }
            )
            let recorder = EventRecorder()
            _ = await store.subscribe { recorder.record($0) }

            try await store.attach(type: "Clip", id: "drop-get", data: Data("01234567".utf8))
            clock.advance(by: 1)
            try await store.attach(type: "Clip", id: "keep-get", data: Data("keptdata".utf8))

            let syncTask = Task { await store.sync() }
            await standingGate.waitUntilEntered()

            await store.remove(type: "Clip", id: "drop-get")
            await standingGate.waitUntilCancelled()

            let result = await syncTask.value
            XCTAssertEqual(result, FileSyncResult(sent: 1, waiting: 0))
            XCTAssertEqual(server.fileData(for: "Clip/keep-get"), Data("keptdata".utf8))
            XCTAssertNil(server.fileData(for: "Clip/drop-get"))
            let dropStat = await store.stat(type: "Clip", id: "drop-get")
            XCTAssertNil(dropStat)
            let keepStat = await store.stat(type: "Clip", id: "keep-get")
            XCTAssertEqual(keepStat?.uploaded, true)
            XCTAssertFalse(recorder.events.contains { event in
                switch event {
                case .progress(type: "Clip", id: "drop-get", _, _),
                     .uploaded(type: "Clip", id: "drop-get"),
                     .failed(type: "Clip", id: "drop-get", _):
                    return true
                default:
                    return false
                }
            })
            XCTAssertTrue(recorder.events.contains(.uploaded(type: "Clip", id: "keep-get")))
        }

        // Case 2: remove() mid-chunk PUT cancels immediately, skips remaining chunks, and uploads next queued file.
        do {
            let clock = TestClock()
            let server = FakeFilesServer(records: ["Clip/drop-put", "Clip/keep-put"])
            let chunk2Gate = CancellableGate()
            let dropPutOffsets = LockedBox<[String]>([])
            let client = ScriptedFileHTTPClient { request in
                if request.httpMethod == "PUT",
                   request.url?.path.contains("/Clip/drop-put") == true {
                    let offset = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "offset" })?.value ?? ""
                    dropPutOffsets.mutate { $0.append(offset) }
                    if offset == "4" {
                        try await chunk2Gate.enterAndWait()
                    }
                }
                return try await server.send(request)
            }
            let store = try FileStore(
                directory: root.appendingPathComponent("remove-during-put"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: client,
                now: { clock.now() }
            )
            let recorder = EventRecorder()
            _ = await store.subscribe { recorder.record($0) }

            try await store.attach(type: "Clip", id: "drop-put", data: Data("0123456789abcdef".utf8))
            clock.advance(by: 1)
            try await store.attach(type: "Clip", id: "keep-put", data: Data("survivor".utf8))

            let syncTask = Task { await store.sync() }
            await chunk2Gate.waitUntilEntered()

            await store.remove(type: "Clip", id: "drop-put")
            await chunk2Gate.waitUntilCancelled()

            let result = await syncTask.value
            XCTAssertEqual(result, FileSyncResult(sent: 1, waiting: 0))
            XCTAssertEqual(dropPutOffsets.get(), ["0", "4"])
            XCTAssertEqual(server.fileData(for: "Clip/keep-put"), Data("survivor".utf8))
            XCTAssertNil(server.fileData(for: "Clip/drop-put"))
            let dropStat = await store.stat(type: "Clip", id: "drop-put")
            XCTAssertNil(dropStat)
            let dropEventsAfterRemove = recorder.events
                .drop(while: { $0 != .removed(type: "Clip", id: "drop-put") })
                .dropFirst()
                .filter { event in
                    switch event {
                    case .progress(type: "Clip", id: "drop-put", _, _),
                         .uploaded(type: "Clip", id: "drop-put"),
                         .failed(type: "Clip", id: "drop-put", _):
                        return true
                    default:
                        return false
                    }
                }
            XCTAssertTrue(dropEventsAfterRemove.isEmpty)
            XCTAssertTrue(recorder.events.contains(.uploaded(type: "Clip", id: "keep-put")))
        }

        // Case 3: Non-cooperative HTTP response arriving after remove() never resurrects metadata or emits events.
        do {
            let clock = TestClock()
            let server = FakeFilesServer(records: ["Clip/late", "Clip/next"])
            let latePutGate = AsyncGate()
            let client = ScriptedFileHTTPClient { request in
                let reply = try await server.send(request)
                if request.httpMethod == "PUT",
                   request.url?.path.contains("/Clip/late") == true {
                    await latePutGate.enterAndWait()
                }
                return reply
            }
            let store = try FileStore(
                directory: root.appendingPathComponent("remove-late-reply"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 8,
                client: client,
                now: { clock.now() }
            )
            let recorder = EventRecorder()
            _ = await store.subscribe { recorder.record($0) }

            try await store.attach(type: "Clip", id: "late", data: Data("1234".utf8))
            clock.advance(by: 1)
            try await store.attach(type: "Clip", id: "next", data: Data("5678".utf8))

            let syncTask = Task { await store.sync() }
            await latePutGate.waitUntilEntered()

            await store.remove(type: "Clip", id: "late")
            await latePutGate.release()

            let result = await syncTask.value
            XCTAssertEqual(result, FileSyncResult(sent: 1, waiting: 0))
            let lateStat = await store.stat(type: "Clip", id: "late")
            XCTAssertNil(lateStat)
            XCTAssertEqual(server.fileData(for: "Clip/next"), Data("5678".utf8))
            XCTAssertFalse(recorder.events.contains(.uploaded(type: "Clip", id: "late")))
            XCTAssertFalse(recorder.events.contains { event in
                if case .progress(type: "Clip", id: "late", _, _) = event { return true }
                return false
            })
            XCTAssertTrue(recorder.events.contains(.uploaded(type: "Clip", id: "next")))
        }
    }

    func testPruneCancelsActiveNonKeptUploadWhileUploadingKeptRecords() async throws {
        let clock = TestClock()
        let server = FakeFilesServer(records: ["Clip/drop-active", "Clip/drop-queued", "Clip/keep", "Cover/other"])
        let dropGate = CancellableGate()
        let dropQueuedRequests = LockedCounter()
        let client = ScriptedFileHTTPClient { request in
            if request.url?.path.contains("/Clip/drop-queued") == true {
                _ = dropQueuedRequests.increment()
            }
            if request.httpMethod == "PUT",
               request.url?.path.contains("/Clip/drop-active") == true,
               URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "offset" })?.value == "4" {
                try await dropGate.enterAndWait()
            }
            return try await server.send(request)
        }
        let store = try FileStore(
            directory: root.appendingPathComponent("prune-active-upload"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 4,
            client: client,
            now: { clock.now() }
        )
        let recorder = EventRecorder()
        _ = await store.subscribe { recorder.record($0) }

        try await store.attach(type: "Clip", id: "drop-active", data: Data("0123456789abcdef".utf8))
        clock.advance(by: 1)
        try await store.attach(type: "Clip", id: "drop-queued", data: Data("queued!!".utf8))
        clock.advance(by: 1)
        try await store.attach(type: "Clip", id: "keep", data: Data("keptfile".utf8))
        clock.advance(by: 1)
        try await store.attach(type: "Cover", id: "other", data: Data("coverimg".utf8))

        let syncTask = Task { await store.sync() }
        await dropGate.waitUntilEntered()

        let pruned = await store.prune(type: "Clip", keepingIds: ["keep"])
        XCTAssertEqual(pruned, 2)
        await dropGate.waitUntilCancelled()

        let result = await syncTask.value
        XCTAssertEqual(result, FileSyncResult(sent: 2, waiting: 0))
        XCTAssertEqual(dropQueuedRequests.value, 0)
        XCTAssertNil(server.fileData(for: "Clip/drop-active"))
        XCTAssertNil(server.fileData(for: "Clip/drop-queued"))
        XCTAssertEqual(server.fileData(for: "Clip/keep"), Data("keptfile".utf8))
        XCTAssertEqual(server.fileData(for: "Cover/other"), Data("coverimg".utf8))
        let dropActiveStat = await store.stat(type: "Clip", id: "drop-active")
        let dropQueuedStat = await store.stat(type: "Clip", id: "drop-queued")
        let keepStat = await store.stat(type: "Clip", id: "keep")
        let otherStat = await store.stat(type: "Cover", id: "other")
        XCTAssertNil(dropActiveStat)
        XCTAssertNil(dropQueuedStat)
        XCTAssertEqual(keepStat?.uploaded, true)
        XCTAssertEqual(otherStat?.uploaded, true)
        XCTAssertFalse(recorder.events.contains(.uploaded(type: "Clip", id: "drop-active")))
        XCTAssertFalse(recorder.events.contains(.uploaded(type: "Clip", id: "drop-queued")))
        XCTAssertTrue(recorder.events.contains(.uploaded(type: "Clip", id: "keep")))
        XCTAssertTrue(recorder.events.contains(.uploaded(type: "Cover", id: "other")))
    }

    func testClearAndClearByTypeCancelActiveUploadsForClearedTypesOnly() async throws {
        // Part 1: clear(type:) cancels active and queued uploads of that type while preserving other types.
        do {
            let clock = TestClock()
            let server = FakeFilesServer(records: ["Clip/a", "Clip/b", "Cover/c"])
            let clipAGate = CancellableGate()
            let clipBRequests = LockedCounter()
            let client = ScriptedFileHTTPClient { request in
                if request.url?.path.contains("/Clip/b") == true {
                    _ = clipBRequests.increment()
                }
                if request.httpMethod == "PUT",
                   request.url?.path.contains("/Clip/a") == true,
                   URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "offset" })?.value == "4" {
                    try await clipAGate.enterAndWait()
                }
                return try await server.send(request)
            }
            let store = try FileStore(
                directory: root.appendingPathComponent("clear-type-upload"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: client,
                now: { clock.now() }
            )
            let recorder = EventRecorder()
            _ = await store.subscribe { recorder.record($0) }

            try await store.attach(type: "Clip", id: "a", data: Data("0123456789abcdef".utf8))
            clock.advance(by: 1)
            try await store.attach(type: "Clip", id: "b", data: Data("bbbbbbbb".utf8))
            clock.advance(by: 1)
            try await store.attach(type: "Cover", id: "c", data: Data("cccccccc".utf8))

            let syncTask = Task { await store.sync() }
            await clipAGate.waitUntilEntered()

            let cleared = await store.clear(type: "Clip")
            XCTAssertEqual(cleared, 2)
            await clipAGate.waitUntilCancelled()

            let result = await syncTask.value
            XCTAssertEqual(result, FileSyncResult(sent: 1, waiting: 0))
            XCTAssertEqual(clipBRequests.value, 0)
            XCTAssertNil(server.fileData(for: "Clip/a"))
            XCTAssertNil(server.fileData(for: "Clip/b"))
            XCTAssertEqual(server.fileData(for: "Cover/c"), Data("cccccccc".utf8))
            XCTAssertFalse(recorder.events.contains(.uploaded(type: "Clip", id: "a")))
            XCTAssertFalse(recorder.events.contains(.uploaded(type: "Clip", id: "b")))
            XCTAssertTrue(recorder.events.contains(.uploaded(type: "Cover", id: "c")))
        }

        // Part 2: clear() cancels all active and queued uploads across all types.
        do {
            let clock = TestClock()
            let server = FakeFilesServer(records: ["Clip/x", "Cover/y"])
            let clipXGate = CancellableGate()
            let coverYRequests = LockedCounter()
            let client = ScriptedFileHTTPClient { request in
                if request.url?.path.contains("/Cover/y") == true {
                    _ = coverYRequests.increment()
                }
                if request.httpMethod == "PUT",
                   request.url?.path.contains("/Clip/x") == true {
                    try await clipXGate.enterAndWait()
                }
                return try await server.send(request)
            }
            let store = try FileStore(
                directory: root.appendingPathComponent("clear-all-upload"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: client,
                now: { clock.now() }
            )
            let recorder = EventRecorder()
            _ = await store.subscribe { recorder.record($0) }

            try await store.attach(type: "Clip", id: "x", data: Data("xxxxxxxx".utf8))
            clock.advance(by: 1)
            try await store.attach(type: "Cover", id: "y", data: Data("yyyyyyyy".utf8))

            let syncTask = Task { await store.sync() }
            await clipXGate.waitUntilEntered()

            let cleared = await store.clear()
            XCTAssertEqual(cleared, 2)
            await clipXGate.waitUntilCancelled()

            let result = await syncTask.value
            XCTAssertEqual(result, FileSyncResult(sent: 0, waiting: 0))
            XCTAssertEqual(coverYRequests.value, 0)
            let remaining = await store.list()
            XCTAssertTrue(remaining.isEmpty)
            XCTAssertFalse(recorder.events.contains(.uploaded(type: "Clip", id: "x")))
            XCTAssertFalse(recorder.events.contains(.uploaded(type: "Cover", id: "y")))
        }
    }

    func testAutoSyncDoesNotPinFileStoreAndCancelsInFlightUploadOnDeinit() async throws {
        // Part 1: Dropping FileStore while autoSync is mid-upload deinits immediately and cancels HTTP.
        do {
            let server = FakeFilesServer(records: ["Clip/auto"])
            let uploadGate = CancellableGate()
            let client = ScriptedFileHTTPClient { request in
                if request.httpMethod == "PUT" {
                    try await uploadGate.enterAndWait()
                }
                return try await server.send(request)
            }
            var store: FileStore? = try FileStore(
                directory: root.appendingPathComponent("autosync-deinit"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                autoSync: true,
                client: client
            )
            weak let weakStore = store
            try await store!.attach(type: "Clip", id: "auto", data: Data("01234567".utf8))
            await uploadGate.waitUntilEntered()

            store = nil
            await uploadGate.waitUntilCancelled()
            XCTAssertNil(weakStore)
        }

        // Part 2: Cancelling an explicit sync() waiter during autoSync resumes only that waiter while autoSync finishes.
        do {
            let server = FakeFilesServer(records: ["Clip/auto-live"])
            let uploadGate = CancellableGate()
            let pausedOnce = LockedFlag()
            let client = ScriptedFileHTTPClient { request in
                if request.httpMethod == "PUT", pausedOnce.testAndSet() {
                    try await uploadGate.enterAndWait()
                }
                return try await server.send(request)
            }
            let store = try FileStore(
                directory: root.appendingPathComponent("autosync-waiter-cancel"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                autoSync: true,
                client: client
            )
            let uploadedGate = AsyncGate()
            _ = await store.subscribe { event in
                if event == .uploaded(type: "Clip", id: "auto-live") {
                    Task { await uploadedGate.release() }
                }
            }
            try await store.attach(type: "Clip", id: "auto-live", data: Data("01234567".utf8))
            await uploadGate.waitUntilEntered()

            let explicitSync = Task { await store.sync() }
            while await syncWaiterCount(in: store) < 1 {
                await Task.yield()
            }
            explicitSync.cancel()
            let cancelledResult = await explicitSync.value
            XCTAssertEqual(cancelledResult, FileSyncResult(sent: 0, waiting: 1))
            let gateCancelled = await uploadGate.isCancelled
            XCTAssertFalse(gateCancelled)

            await uploadGate.release()
            await uploadedGate.enterAndWait()
            XCTAssertEqual(server.fileData(for: "Clip/auto-live"), Data("01234567".utf8))
        }
    }

    func testSyncCancellationRaceInterleavingsNeverLeakOrDoubleResumeContinuations() async throws {
        let server = FakeFilesServer()
        let store = try makeStore(server: server, chunkSize: 4)

        for iteration in 0..<40 {
            let id = "sync-race-\(iteration)"
            server.records.insert("Clip/\(id)")
            try await store.attach(type: "Clip", id: id, data: Data("0123456789abcdef".utf8))

            let tasks = (0..<4).map { _ in
                Task { await store.sync() }
            }
            tasks[0].cancel()
            await Task.yield()
            tasks[1].cancel()
            if iteration % 2 == 0 {
                tasks[2].cancel()
                tasks[3].cancel()
            }

            for task in tasks {
                _ = await task.value
            }

            while await hasPendingUploadState(in: store) {
                await Task.yield()
            }

            let finalResult = await store.sync()
            XCTAssertEqual(finalResult.waiting, 0, "iter \(iteration)")
            XCTAssertEqual(server.fileData(for: "Clip/\(id)"), Data("0123456789abcdef".utf8), "iter \(iteration)")
        }
    }

    func testTouchIntervalSanitizesInvalidValuesAndPreservesZeroAndPositiveFiniteValues() async throws {
        let invalidIntervals: [(String, TimeInterval)] = [
            ("negative", -1),
            ("small-negative", -0.001),
            ("nan", .nan),
            ("pos-inf", .infinity),
            ("neg-inf", -.infinity),
        ]

        for (label, interval) in invalidIntervals {
            let clock = TestClock(1_700_000_000)
            let store = try makeStore(name: "touch-\(label)", touchInterval: interval, clock: clock)
            let initial = clock.now()
            try await store.attach(type: "Clip", id: "one", data: Data("hello".utf8))

            clock.advance(by: FileStore.defaultTouchInterval / 2)
            _ = await store.fileURL(forType: "Clip", id: "one")
            let midStat = await store.stat(type: "Clip", id: "one")
            XCTAssertEqual(midStat?.usedAt, initial, "\(label) should fall back to defaultTouchInterval and not touch early")

            clock.advance(by: FileStore.defaultTouchInterval / 2 + 1)
            let afterDefault = clock.now()
            _ = await store.fileURL(forType: "Clip", id: "one")
            let lateStat = await store.stat(type: "Clip", id: "one")
            XCTAssertEqual(lateStat?.usedAt, afterDefault, "\(label) should fall back to defaultTouchInterval and touch after 60s")
        }

        // Zero is preserved: any forward clock advance touches usedAt.
        do {
            let clock = TestClock(1_700_000_000)
            let store = try makeStore(name: "touch-zero", touchInterval: 0, clock: clock)
            try await store.attach(type: "Clip", id: "zero", data: Data("hello".utf8))

            clock.advance(by: 0.5)
            let expected = clock.now()
            _ = await store.fileURL(forType: "Clip", id: "zero")
            let stat = await store.stat(type: "Clip", id: "zero")
            XCTAssertEqual(stat?.usedAt, expected)
        }

        // Positive finite interval is preserved.
        do {
            let clock = TestClock(1_700_000_000)
            let store = try makeStore(name: "touch-positive", touchInterval: 10, clock: clock)
            let initial = clock.now()
            try await store.attach(type: "Clip", id: "pos", data: Data("hello".utf8))

            clock.advance(by: 5)
            _ = await store.fileURL(forType: "Clip", id: "pos")
            let earlyStat = await store.stat(type: "Clip", id: "pos")
            XCTAssertEqual(earlyStat?.usedAt, initial)

            clock.advance(by: 6)
            let expected = clock.now()
            _ = await store.fileURL(forType: "Clip", id: "pos")
            let lateStat = await store.stat(type: "Clip", id: "pos")
            XCTAssertEqual(lateStat?.usedAt, expected)
        }
    }

    func testUploadStopsCleanlyWhenLocalContentIsTruncated() async throws {
        // Case 1: Content truncated shorter than the first chunk before upload starts.
        do {
            let server = FakeFilesServer(records: ["Clip/short-first"])
            let store = try makeStore(server: server, chunkSize: 8, name: "short-first")
            let attached = try await store.attach(
                type: "Clip",
                id: "short-first",
                data: Data("0123456789abcdef".utf8)
            )
            try Data("01234".utf8).write(to: attached.localURL, options: .atomic)

            do {
                _ = try await store.readSlice(from: attached.localURL, offset: 0, length: 8)
                XCTFail("Expected unexpectedPieceSize for truncated local content")
            } catch let error as FileStoreError {
                XCTAssertEqual(error, .unexpectedPieceSize(expected: 8, actual: 5))
            }

            let result = await store.sync()
            XCTAssertEqual(result, FileSyncResult(sent: 0, waiting: 1))
            XCTAssertTrue(server.asked("PUT").isEmpty, "Must not send truncated chunk PUT to server")
            XCTAssertNil(server.fileData(for: "Clip/short-first"))
        }

        // Case 2: Content truncated mid-upload so the next chunk offset is past EOF (0 bytes available).
        do {
            let server = FakeFilesServer(records: ["Clip/short-mid"])
            let client = AfterReplyClient(server: server)
            let store = try FileStore(
                directory: root,
                endpoint: "http://rails.test/instant_record",
                name: "short-mid",
                chunkSize: 8,
                client: client,
                touchInterval: 0
            )
            let attached = try await store.attach(
                type: "Clip",
                id: "short-mid",
                data: Data("0123456789abcdef".utf8)
            )
            let contentURL = attached.localURL
            let truncated = LockedFlag()
            client.onReply = { request in
                if request.httpMethod == "PUT", truncated.testAndSet() {
                    try Data("0123".utf8).write(to: contentURL, options: .atomic)
                }
            }

            let result = await store.sync()
            XCTAssertEqual(result, FileSyncResult(sent: 0, waiting: 1))
            XCTAssertEqual(server.asked("PUT").count, 1, "Must stop immediately after short read instead of spinning with empty PUTs")
            XCTAssertNil(server.fileData(for: "Clip/short-mid"))

            do {
                _ = try await store.readSlice(from: contentURL, offset: 8, length: 8)
                XCTFail("Expected unexpectedPieceSize when offset is past EOF")
            } catch let error as FileStoreError {
                XCTAssertEqual(error, .unexpectedPieceSize(expected: 8, actual: 0))
            }
        }
    }

    func testRangeDownloadRejectsUnexpected2xxStatusesWithoutCorruptingPartial() async throws {
        let payload = Data("0123456789abcdef".utf8)

        // Case 1: Unexpected 2xx statuses (201, 202, 204) on the first Range GET are rejected.
        for (status, body) in [(201, Data("xxxx".utf8)), (202, Data("xxxx".utf8)), (204, Data())] {
            let client = ScriptedFileHTTPClient { request in
                let url = request.url!
                if request.httpMethod == "HEAD" {
                    let http = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: [
                            "Content-Type": "application/octet-stream",
                            "Content-Length": String(payload.count),
                        ]
                    )!
                    return (Data(), http)
                }
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/octet-stream"]
                )!
                return (body, http)
            }
            let store = try FileStore(
                directory: root.appendingPathComponent("unexpected-\(status)"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: client
            )

            do {
                _ = try await store.download(type: "Clip", id: "one")
                XCTFail("Expected httpError(\(status)) for Range GET returning \(status)")
            } catch let error as FileStoreError {
                XCTAssertEqual(error, .httpError(status: status, message: nil))
            }
            let cached = try await store.get(type: "Clip", id: "one")
            XCTAssertNil(cached, "Status \(status) must not complete the file")
        }

        // Case 2: Unexpected 2xx status on a later chunk leaves prior partial progress intact and resumable.
        let injectedStatus = LockedBox<Int?>(201)
        let getRanges = LockedBox<[String]>([])
        let client = ScriptedFileHTTPClient { request in
            let url = request.url!
            if request.httpMethod == "HEAD" {
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/octet-stream",
                        "Content-Length": String(payload.count),
                    ]
                )!
                return (Data(), http)
            }
            let range = request.value(forHTTPHeaderField: "Range") ?? ""
            getRanges.withLock { $0.append(range) }
            if range == "bytes=4-7", let badStatus = injectedStatus.get() {
                let badBody = badStatus == 204 ? Data() : Data("XXXX".utf8)
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: badStatus,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/octet-stream"]
                )!
                return (badBody, http)
            }
            return rangeResponse(url: url, request: request, payload: payload)
        }
        let store = try FileStore(
            directory: root.appendingPathComponent("unexpected-mid"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 4,
            client: client
        )

        for badStatus in [201, 204] {
            injectedStatus.set(badStatus)
            do {
                _ = try await store.download(type: "Clip", id: "mid")
                XCTFail("Expected httpError(\(badStatus)) on second chunk")
            } catch let error as FileStoreError {
                XCTAssertEqual(error, .httpError(status: badStatus, message: nil))
            }
            let cached = try await store.get(type: "Clip", id: "mid")
            XCTAssertNil(cached)
            let partialURL = store.root.appendingPathComponent("type-Clip/mid/partial")
            XCTAssertEqual(try Data(contentsOf: partialURL), Data("0123".utf8))
        }

        injectedStatus.set(nil)
        getRanges.set([])
        let completed = try await store.open(type: "Clip", id: "mid")
        XCTAssertEqual(completed, payload)
        XCTAssertEqual(getRanges.get(), ["bytes=4-7", "bytes=8-11", "bytes=12-15"])
    }

    func testRangeDownloadValidates206ContentRangeHeader() async throws {
        let payload = Data("0123456789abcdef".utf8)
        let badHeaders: [(label: String, header: String?)] = [
            ("missing", nil),
            ("wrong-start", "bytes 0-3/16"),
            ("wrong-end", "bytes 4-6/16"),
            ("changed-total", "bytes 4-7/20"),
            ("unknown-total", "bytes 4-7/*"),
            ("wrong-unit", "items 4-7/16"),
            ("range-syntax", "bytes=4-7/16"),
            ("missing-total", "bytes 4-7"),
            ("plus-sign", "bytes +4-7/16"),
            ("inverted-bounds", "bytes 7-4/16"),
            ("end-out-of-bounds", "bytes 4-16/16"),
            ("extra-slash", "bytes 4-7/16/1"),
            ("extra-space", "bytes  4-7/16"),
            ("empty", ""),
        ]

        let injectedHeader = LockedBox<(active: Bool, value: String?, body: Data)>((false, nil, Data()))
        let client = ScriptedFileHTTPClient { request in
            let url = request.url!
            if request.httpMethod == "HEAD" {
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/octet-stream",
                        "Content-Length": String(payload.count),
                    ]
                )!
                return (Data(), http)
            }
            if request.value(forHTTPHeaderField: "Range") == "bytes=4-7" {
                let config = injectedHeader.get()
                if config.active {
                    var headers: [String: String] = [
                        "Content-Type": "application/octet-stream",
                        "Content-Length": String(config.body.count),
                    ]
                    if let value = config.value {
                        headers["Content-Range"] = value
                    }
                    let http = HTTPURLResponse(
                        url: url,
                        statusCode: 206,
                        httpVersion: "HTTP/1.1",
                        headerFields: headers
                    )!
                    return (config.body, http)
                }
            }
            return rangeResponse(url: url, request: request, payload: payload)
        }
        let store = try FileStore(
            directory: root.appendingPathComponent("content-range"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 4,
            client: client
        )
        let partialURL = store.root.appendingPathComponent("type-Clip/ranged/partial")

        for testCase in badHeaders {
            injectedHeader.set((true, testCase.header, Data("BAD!".utf8)))
            do {
                _ = try await store.download(type: "Clip", id: "ranged")
                XCTFail("Expected 206 Content-Range rejection for \(testCase.label)")
            } catch let error as FileStoreError {
                guard case let .httpError(status, message) = error else {
                    return XCTFail("Expected httpError(206) for \(testCase.label), got \(error)")
                }
                XCTAssertEqual(status, 206, testCase.label)
                XCTAssertNotNil(message, testCase.label)
            }
            let cached = try await store.get(type: "Clip", id: "ranged")
            XCTAssertNil(cached, testCase.label)
            XCTAssertEqual(try Data(contentsOf: partialURL), Data("0123".utf8), testCase.label)
        }

        // Valid Content-Range with wrong body length still throws unexpectedPieceSize.
        injectedHeader.set((true, "bytes 4-7/16", Data("45".utf8)))
        do {
            _ = try await store.download(type: "Clip", id: "ranged")
            XCTFail("Expected unexpectedPieceSize when 206 Content-Range matches but body is short")
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .unexpectedPieceSize(expected: 4, actual: 2))
        }
        XCTAssertEqual(try Data(contentsOf: partialURL), Data("0123".utf8))

        // Case-insensitive RFC unit ("BYTES 4-7/16") is accepted and resumes cleanly to completion.
        injectedHeader.set((true, "BYTES 4-7/16", Data("4567".utf8)))
        let finished = try await store.open(type: "Clip", id: "ranged")
        XCTAssertEqual(finished, payload)
    }

    func testResumingPartialDownloadPreservesPartialOnNoRoomAndOpenStillFallsBack() async throws {
        let payload = Data("0123456789abcdef".utf8)
        let server = FakeFilesServer(chunkSize: 4)
        server.hold(type: "Clip", id: "part", data: payload)
        server.hold(type: "Clip", id: "brand-new", data: payload)

        // Download first 8 bytes (HEAD + 2 GETs), then cut off.
        let initialStore = try makeStore(server: server, chunkSize: 16, budget: 30)
        server.failAfter = 3
        do {
            _ = try await initialStore.download(type: "Clip", id: "part")
            XCTFail("Expected network failure after 2 chunks")
        } catch {
            // Expected URLError.notConnectedToInternet
        }
        let partialURL = initialStore.root.appendingPathComponent("type-Clip/part/partial")
        XCTAssertEqual(try Data(contentsOf: partialURL), Data("01234567".utf8))

        // Keep an unsent 10-byte file so a tighter 20-byte budget has no room for the 16-byte partial (10 + 16 > 20).
        try await initialStore.attach(type: "Clip", id: "unsent", data: Data("abcdefghij".utf8))

        server.failAfter = .max
        server.clearRequests()
        let tightStore = try makeStore(server: server, chunkSize: 16, budget: 20)

        // Resuming download throws noRoom(needed: 8) and preserves the partial bytes and metadata on disk.
        do {
            _ = try await tightStore.download(type: "Clip", id: "part")
            XCTFail("Expected noRoom when resuming partial under tight budget")
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .noRoom(needed: 8))
        }
        let preservedStat = await tightStore.stat(type: "Clip", id: "part")
        XCTAssertEqual(preservedStat?.local, false)
        XCTAssertEqual(preservedStat?.size, 16)
        XCTAssertEqual(try Data(contentsOf: partialURL), Data("01234567".utf8))

        // open() still falls back to uncached whole fetch under tight budget without wiping the existing partial.
        let opened = try await tightStore.open(type: "Clip", id: "part")
        XCTAssertEqual(opened, payload)
        let statAfterOpen = await tightStore.stat(type: "Clip", id: "part")
        XCTAssertEqual(statAfterOpen?.local, false)
        XCTAssertEqual(try Data(contentsOf: partialURL), Data("01234567".utf8))

        // Once room frees up, resuming downloads only the remaining 8 bytes without re-fetching HEAD or 0-7.
        await tightStore.remove(type: "Clip", id: "unsent")
        server.clearRequests()
        let resumedURL = try await tightStore.download(type: "Clip", id: "part")
        XCTAssertEqual(try Data(contentsOf: resumedURL), payload)
        XCTAssertTrue(server.asked("HEAD").isEmpty)
        XCTAssertEqual(server.asked("GET").compactMap(\.range), ["bytes=8-11", "bytes=12-15"])

        // Brand-new over-budget download still cleans up and leaves no record folder behind.
        _ = try await tightStore.pin(type: "Clip", id: "part")
        do {
            _ = try await tightStore.download(type: "Clip", id: "brand-new")
            XCTFail("Expected noRoom for brand-new over-budget download")
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .noRoom(needed: 16))
        }
        let brandNewStat = await tightStore.stat(type: "Clip", id: "brand-new")
        XCTAssertNil(brandNewStat)
        let brandNewFolder = tightStore.root.appendingPathComponent("type-Clip/brand-new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: brandNewFolder.path))
    }

    func testDownloadTaskUsesWeakSelfAndCleansUpOnCancellationAndDeinit() async throws {
        let payload = Data("0123456789abcdef".utf8)

        // Part 1: A cancelled download whose HTTP request is still suspended must not retain FileStore.
        do {
            let slowGate = AsyncGate()
            let client = ScriptedFileHTTPClient { request in
                let url = request.url!
                if request.httpMethod == "HEAD" {
                    let http = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: [
                            "Content-Type": "application/octet-stream",
                            "Content-Length": String(payload.count),
                        ]
                    )!
                    return (Data(), http)
                }
                await slowGate.enterAndWait()
                return rangeResponse(url: url, request: request, payload: payload)
            }
            var store: FileStore? = try FileStore(
                directory: root.appendingPathComponent("download-weak-self"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: client
            )
            weak let weakStore = store

            do {
                let targetStore = store!
                let caller = Task { try await targetStore.download(type: "Clip", id: "slow") }
                await slowGate.waitUntilEntered()
                caller.cancel()
                do {
                    _ = try await caller.value
                    XCTFail("Expected CancellationError")
                } catch is CancellationError {
                    // Expected
                }
            }

            store = nil
            XCTAssertNil(weakStore, "In-flight download task must not strongly retain FileStore after caller cancellation")
            await slowGate.release()
        }

        // Part 2: Shared download cancels underlying HTTP only when the last waiter cancels, then leaves clean state.
        do {
            let getGate = CancellableGate()
            let client = ScriptedFileHTTPClient { request in
                let url = request.url!
                if request.httpMethod == "HEAD" {
                    let http = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: [
                            "Content-Type": "application/octet-stream",
                            "Content-Length": String(payload.count),
                        ]
                    )!
                    return (Data(), http)
                }
                try await getGate.enterAndWait()
                return rangeResponse(url: url, request: request, payload: payload)
            }
            var store: FileStore? = try FileStore(
                directory: root.appendingPathComponent("download-cancel-cleanup"),
                endpoint: "http://rails.test/instant_record",
                chunkSize: 4,
                client: client
            )
            weak let weakStore = store

            do {
                let targetStore = store!
                let first = Task { try await targetStore.download(type: "Clip", id: "shared") }
                let second = Task { try await targetStore.download(type: "Clip", id: "shared") }
                await getGate.waitUntilEntered()
                while await targetStore.downloads["Clip/shared"]?.waiters.count != 2 {
                    await Task.yield()
                }

                first.cancel()
                do {
                    _ = try await first.value
                    XCTFail("Expected CancellationError for first waiter")
                } catch is CancellationError {
                    // Expected
                }
                let cancelledAfterFirst = await getGate.isCancelled
                XCTAssertFalse(cancelledAfterFirst)

                second.cancel()
                do {
                    _ = try await second.value
                    XCTFail("Expected CancellationError for second waiter")
                } catch is CancellationError {
                    // Expected
                }
                await getGate.waitUntilCancelled()

                while await hasPendingDownloadState(in: targetStore) {
                    await Task.yield()
                }
            }

            store = nil
            XCTAssertNil(weakStore)
        }
    }

    func testKeepPartialReplacesContentAtomicallyAndPreservesExistingOnFailure() async throws {
        let store = try makeStore()
        let folder = try await store.createRecordFolder(type: "Clip", id: "atomic")
        let contentURL = await store.contentURL(in: folder)
        let partialURL = await store.partialURL(in: folder)

        // Existing content must remain intact when partial is missing and keepPartial fails.
        try Data("existing-content".utf8).write(to: contentURL)
        do {
            _ = try await store.keepPartial(partialURL, in: folder)
            XCTFail("Expected keepPartial to fail when partial is missing")
        } catch let error as POSIXError {
            XCTAssertEqual(error.code, .ENOENT)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain {
            XCTAssertEqual(error.code, Int(ENOENT))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: contentURL.path))
        XCTAssertEqual(try Data(contentsOf: contentURL), Data("existing-content".utf8))

        // When partial exists, keepPartial atomically replaces content and removes partial.
        try Data("updated-content".utf8).write(to: partialURL)
        let keptURL = try await store.keepPartial(partialURL, in: folder)
        XCTAssertEqual(keptURL, contentURL)
        XCTAssertEqual(try Data(contentsOf: contentURL), Data("updated-content".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: partialURL.path))
    }

    func testAttachFileURLResolvesSymlinksAndRejectsNonRegularFiles() async throws {
        let server = FakeFilesServer(records: ["Clip/cached"])
        let store = try makeStore(server: server, chunkSize: 4, budget: 15)

        // Create a target file in a deeply nested folder so the symlink path string (> 40 bytes)
        // exceeds the 15-byte budget while the actual target file (10 bytes) fits cleanly.
        let deepDir = root.appendingPathComponent("deeply/nested/target/directory/for/symlink/size/test", isDirectory: true)
        try FileManager.default.createDirectory(at: deepDir, withIntermediateDirectories: true)
        let targetFile = deepDir.appendingPathComponent("real-target.bin")
        try Data("0123456789".utf8).write(to: targetFile)
        XCTAssertGreaterThan(targetFile.path.utf8.count, 15)

        let symlinkURL = root.appendingPathComponent("alias-take.wav")
        try FileManager.default.createSymbolicLink(atPath: symlinkURL.path, withDestinationPath: targetFile.path)

        let attached = try await store.attach(type: "Clip", id: "sym-fit", fileURL: symlinkURL, contentType: "audio/wav")
        XCTAssertEqual(attached.filename, "alias-take.wav")
        XCTAssertEqual(attached.byteSize, 10)
        let symBytes = try await store.get(type: "Clip", id: "sym-fit")
        XCTAssertEqual(symBytes, Data("0123456789".utf8))
        await store.remove(type: "Clip", id: "sym-fit")

        // Explicit filename overrides the symlink's lastPathComponent.
        let renamed = try await store.attach(type: "Clip", id: "sym-named", fileURL: symlinkURL, filename: "custom.wav")
        XCTAssertEqual(renamed.filename, "custom.wav")
        await store.remove(type: "Clip", id: "sym-named")

        // Symlink whose target exceeds budget (20 bytes > 15) is rejected upfront even when the
        // relative symlink path string ("b") is only 1 byte.
        let bigTarget = root.appendingPathComponent("b")
        try Data("01234567890123456789".utf8).write(to: bigTarget)
        let shortSymlink = root.appendingPathComponent("short-link.bin")
        try FileManager.default.createSymbolicLink(atPath: shortSymlink.path, withDestinationPath: "b")
        do {
            _ = try await store.attach(type: "Clip", id: "sym-big", fileURL: shortSymlink)
            XCTFail("Expected noRoom for symlink targeting over-budget file")
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .noRoom(needed: 20))
        }
        let bigStat = await store.stat(type: "Clip", id: "sym-big")
        XCTAssertNil(bigStat)

        // Symlink to an empty file is rejected upfront with .emptyFile without evicting cached files.
        try await store.attach(type: "Clip", id: "cached", data: Data("0123456789".utf8))
        _ = await store.sync()
        let emptyTarget = deepDir.appendingPathComponent("empty-target.bin")
        try Data().write(to: emptyTarget)
        let emptySymlink = root.appendingPathComponent("empty-link.bin")
        try FileManager.default.createSymbolicLink(atPath: emptySymlink.path, withDestinationPath: emptyTarget.path)
        do {
            _ = try await store.attach(type: "Clip", id: "sym-empty", fileURL: emptySymlink)
            XCTFail("Expected emptyFile for symlink to empty file")
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .emptyFile)
        }
        let cachedStillPresent = try await store.get(type: "Clip", id: "cached")
        XCTAssertEqual(cachedStillPresent, Data("0123456789".utf8), "empty symlink must fail before evicting cached files")

        // Direct directory and symlink-to-directory are both rejected cleanly without mutating the store.
        let dirURL = root.appendingPathComponent("not-a-file", isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let dirSymlink = root.appendingPathComponent("dir-link")
        try FileManager.default.createSymbolicLink(atPath: dirSymlink.path, withDestinationPath: dirURL.path)
        for (id, url) in [("dir", dirURL), ("dir-sym", dirSymlink)] {
            do {
                _ = try await store.attach(type: "Clip", id: id, fileURL: url)
                XCTFail("Expected directory rejection for \(id)")
            } catch let error as POSIXError {
                XCTAssertEqual(error.code, .EISDIR, id)
            } catch let error as NSError where error.domain == NSPOSIXErrorDomain {
                XCTAssertEqual(error.code, Int(EISDIR), id)
            }
            let dirStat = await store.stat(type: "Clip", id: id)
            XCTAssertNil(dirStat, id)
        }

        // Dangling symlink fails cleanly and leaves no record behind.
        let danglingSymlink = root.appendingPathComponent("dangling-link.bin")
        try FileManager.default.createSymbolicLink(atPath: danglingSymlink.path, withDestinationPath: root.appendingPathComponent("missing-target.bin").path)
        do {
            _ = try await store.attach(type: "Clip", id: "dangling", fileURL: danglingSymlink)
            XCTFail("Expected failure for dangling symlink")
        } catch {
            // Expected missing target error
        }
        let danglingStat = await store.stat(type: "Clip", id: "dangling")
        XCTAssertNil(danglingStat)
    }

    func testStreamFileHardeningUnreadableSourceCreateFailureAndCancellation() async throws {
        let store = try makeStore(chunkSize: 4)

        // 1. Missing/unreadable source fails before creating partialURL, leaving no stray partial file.
        let missingSource = root.appendingPathComponent("does-not-exist.bin")
        let strayPartial = root.appendingPathComponent("stray-partial")
        XCTAssertThrowsError(try store.streamFile(from: missingSource, to: strayPartial))
        XCTAssertFalse(FileManager.default.fileExists(atPath: strayPartial.path), "unreadable source must not leave a stray partial")

        // 2. Directory source fails before creating partialURL.
        let dirSource = root.appendingPathComponent("dir-source", isDirectory: true)
        try FileManager.default.createDirectory(at: dirSource, withIntermediateDirectories: true)
        let dirPartial = root.appendingPathComponent("dir-partial")
        XCTAssertThrowsError(try store.streamFile(from: dirSource, to: dirPartial))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirPartial.path))

        // 2b. Named FIFO source fails immediately without blocking (O_NONBLOCK before fstat) and leaves no partial.
        let fifoSource = root.appendingPathComponent("named-pipe")
        let fifoPartial = root.appendingPathComponent("fifo-partial")
        XCTAssertEqual(mkfifo(fifoSource.path, 0o600), 0)
        do {
            _ = try store.streamFile(from: fifoSource, to: fifoPartial)
            XCTFail("Expected POSIXError(.EINVAL) for FIFO source")
        } catch let error as POSIXError {
            XCTAssertEqual(error.code, .EINVAL)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fifoPartial.path))

        // 3. Failure to create partialURL (non-existent parent directory) throws cleanly.
        let validSource = root.appendingPathComponent("valid-source.bin")
        try Data("0123456789abcdef".utf8).write(to: validSource)
        let badPartial = root.appendingPathComponent("missing-parent/partial")
        XCTAssertThrowsError(try store.streamFile(from: validSource, to: badPartial))

        // 4. Cancelled task throws CancellationError in streamFile and leaves no stray partial or record.
        let cancelledPartial = root.appendingPathComponent("cancelled-partial")
        let cancelledTask = Task { () throws -> Int64 in
            withUnsafeCurrentTask { $0?.cancel() }
            return try store.streamFile(from: validSource, to: cancelledPartial)
        }
        do {
            _ = try await cancelledTask.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelledPartial.path))

        let cancelledAttach = Task { () throws -> AttachedFile in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.attach(type: "Clip", id: "cancelled", fileURL: validSource)
        }
        do {
            _ = try await cancelledAttach.value
            XCTFail("Expected CancellationError from cancelled attach(fileURL:)")
        } catch is CancellationError {
            // Expected
        }
        let cancelledStat = await store.stat(type: "Clip", id: "cancelled")
        XCTAssertNil(cancelledStat)
    }

    func testBudgetAndUsageMathClampsNegativeSizesAndAvoidsInt64Overflow() async throws {
        // Helper to plant metadata directly on disk with arbitrary/corrupted sizes.
        func plantMeta(
            in store: FileStore,
            type: String = "Clip",
            id: String,
            size: Int64,
            complete: Bool = true,
            uploaded: Bool = true,
            pinned: Bool = false,
            usedAt: TimeInterval = 1
        ) throws {
            let folder = store.root
                .appendingPathComponent("type-\(type)", isDirectory: true)
                .appendingPathComponent(id, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let json = """
            {"type":"\(type)","id":"\(id)","name":"\(id)","contentType":"application/octet-stream","size":\(size),"piece":4,"received":\(max(0, size)),"complete":\(complete),"uploaded":\(uploaded),"pinned":\(pinned),"addedAt":\(usedAt),"usedAt":\(usedAt)}
            """
            try Data(json.utf8).write(to: folder.appendingPathComponent("meta.json"))
            if complete {
                try Data("x".utf8).write(to: folder.appendingPathComponent("content"))
            }
        }

        // 1. Zero and negative budgets clamp safely and reject writes with .noRoom without overflowing.
        for rawBudget in [Int64(0), -1, -100, Int64.min] {
            let store = try makeStore(budget: rawBudget, name: "budget-\(rawBudget)")
            XCTAssertEqual(store.budget, 0)
            do {
                _ = try await store.attach(type: "Clip", id: "one", data: Data("hello".utf8))
                XCTFail("Expected noRoom for budget \(rawBudget)")
            } catch let error as FileStoreError {
                XCTAssertEqual(error, .noRoom(needed: 5), "budget \(rawBudget)")
            }
        }

        // 2. Corrupted negative meta.size does not create phantom free budget or negative usage.
        do {
            let store = try makeStore(budget: 15, name: "neg-meta")
            try plantMeta(in: store, id: "neg", size: -100, uploaded: true, pinned: true, usedAt: 1)
            try plantMeta(in: store, id: "pin", size: 10, uploaded: true, pinned: true, usedAt: 2)

            let usage = await store.usage()
            XCTAssertEqual(usage, StorageUsage(files: 2, bytes: 10, waiting: 0, waitingBytes: 0))

            do {
                _ = try await store.attach(type: "Clip", id: "over", data: Data("0123456789".utf8))
                XCTFail("Expected noRoom when pinned 10 + new 10 exceeds 15-byte budget")
            } catch let error as FileStoreError {
                XCTAssertEqual(error, .noRoom(needed: 10))
            }
        }

        // 3. Extreme Int64.max-scale sizes saturate cleanly in usage() and evict/ensureRoom without trapping.
        do {
            let store = try makeStore(budget: 100, name: "overflow-pinned")
            try plantMeta(in: store, id: "huge-evictable", size: Int64.max - 5, uploaded: true, pinned: false, usedAt: 1)
            try plantMeta(in: store, id: "huge-pinned", size: Int64.max - 5, uploaded: false, pinned: true, usedAt: 2)

            let usage = await store.usage()
            XCTAssertEqual(usage.files, 2)
            XCTAssertEqual(usage.bytes, Int64.max)
            XCTAssertEqual(usage.waiting, 1)
            XCTAssertEqual(usage.waitingBytes, Int64.max - 5)

            // Evicting huge-evictable still leaves huge-pinned > budget, so attach must throw noRoom.
            do {
                _ = try await store.attach(type: "Clip", id: "new", data: Data("0123456789".utf8))
                XCTFail("Expected noRoom when huge pinned record still exceeds budget")
            } catch let error as FileStoreError {
                XCTAssertEqual(error, .noRoom(needed: 10))
            }
        }

        // 4. Overflowing evictable records can be reclaimed to fit a new file without dropping newer small cache entries.
        do {
            let store = try makeStore(budget: 100, name: "overflow-reclaim")
            try plantMeta(in: store, id: "huge-1", size: Int64.max - 1, uploaded: true, pinned: false, usedAt: 1)
            try plantMeta(in: store, id: "huge-2", size: Int64.max - 1, uploaded: true, pinned: false, usedAt: 2)
            try plantMeta(in: store, id: "small", size: 10, uploaded: true, pinned: false, usedAt: 3)

            let attached = try await store.attach(type: "Clip", id: "fits", data: Data("0123456789".utf8))
            XCTAssertEqual(attached.byteSize, 10)
            let huge1 = await store.stat(type: "Clip", id: "huge-1")
            let huge2 = await store.stat(type: "Clip", id: "huge-2")
            let small = await store.stat(type: "Clip", id: "small")
            XCTAssertNil(huge1)
            XCTAssertNil(huge2)
            XCTAssertNotNil(small)
        }

        // 5. free(bytes:) saturates freed byte sum without trapping on Int64 overflow.
        do {
            let store = try makeStore(name: "overflow-free")
            try plantMeta(in: store, id: "a", size: Int64.max - 1, uploaded: true, pinned: false, usedAt: 1)
            try plantMeta(in: store, id: "b", size: 10, uploaded: true, pinned: false, usedAt: 2)
            let freed = await store.free(bytes: Int64.max)
            XCTAssertEqual(freed, Int64.max)
        }

        // 6. Unremovable overflowing evictable record terminates ensureRoom with .noRoom instead of spinning forever.
        if geteuid() != 0 {
            let store = try makeStore(budget: 100, name: "overflow-unremovable")
            let recorder = EventRecorder()
            _ = await store.subscribe { recorder.record($0) }
            try plantMeta(in: store, id: "stuck-1", size: Int64.max - 1, uploaded: true, pinned: false, usedAt: 1)
            try plantMeta(in: store, id: "stuck-2", size: Int64.max - 1, uploaded: true, pinned: false, usedAt: 2)
            let typeFolder = store.root.appendingPathComponent("type-Clip", isDirectory: true)
            let stuck1 = typeFolder.appendingPathComponent("stuck-1", isDirectory: true)
            let stuck2 = typeFolder.appendingPathComponent("stuck-2", isDirectory: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: stuck1.path)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: stuck2.path)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: typeFolder.path)
            defer {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: typeFolder.path)
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck1.path)
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck2.path)
            }
            do {
                _ = try await store.attach(type: "Other", id: "new", data: Data("0123456789".utf8))
                XCTFail("Expected noRoom when overflowing records cannot be removed")
            } catch let error as FileStoreError {
                XCTAssertEqual(error, .noRoom(needed: 10))
            }
            XCTAssertTrue(recorder.events.isEmpty, "failed dropRecord must not emit .evicted")
        }
    }

    #if DEBUG
    private func waitForLockWaiters(
        in store: FileStore,
        type: String,
        id: String,
        atLeast expected: Int,
        timeoutSeconds: TimeInterval = 5
    ) async throws -> Int {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var waiters = await store.lockWaiterCount(type: type, id: id)
        while waiters < expected && Date() < deadline {
            try await Task.sleep(nanoseconds: 1_000_000)
            waiters = await store.lockWaiterCount(type: type, id: id)
        }
        return waiters
    }

    func testAttachFileURLStreamsOffActorKeepingStoreResponsiveAndPreservingRecordLock() async throws {
        let store = try makeStore(chunkSize: 4)
        let sourceURL = root.appendingPathComponent("off-actor-source.bin")
        let payload = Data("0123456789abcdef".utf8)
        try payload.write(to: sourceURL)

        let gate = SyncStreamGate()
        let pausedOnce = LockedFlag()
        store.setStreamChunkHook { written in
            if written == 4, pausedOnce.testAndSet() {
                gate.enterAndBlock()
            }
        }
        defer {
            gate.release()
            store.setStreamChunkHook(nil)
        }

        let streamingAttach = Task {
            try await store.attach(type: "Clip", id: "slow", fileURL: sourceURL, contentType: "audio/wav")
        }
        await gate.waitUntilEntered()

        let partialPath = store.root.appendingPathComponent("type-Clip/slow/partial").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: partialPath))

        // While streamFile is blocked on the background queue, the FileStore actor must stay
        // responsive for reads and writes on unrelated records.
        let slowStatDuringStream = await store.stat(type: "Clip", id: "slow")
        XCTAssertNil(slowStatDuringStream)
        let listDuringStream = await store.list()
        XCTAssertTrue(listDuringStream.isEmpty)

        let unrelated = try await store.attach(type: "Clip", id: "quick", data: Data("fast".utf8))
        XCTAssertEqual(unrelated.byteSize, 4)

        // Operations targeting the same record still serialize behind the per-record lock.
        let removeDone = LockedBox(false)
        let concurrentRemove = Task {
            await store.remove(type: "Clip", id: "slow")
            removeDone.set(true)
        }
        let waiters = try await waitForLockWaiters(in: store, type: "Clip", id: "slow", atLeast: 1)
        XCTAssertEqual(waiters, 1, "remove should queue on the per-record lock while streaming")
        XCTAssertFalse(removeDone.get(), "remove must wait for the per-record lock while streaming")
        XCTAssertTrue(FileManager.default.fileExists(atPath: partialPath), "record lock must protect partial while streaming")

        // A queued attach(fileURL:) cancelled before acquiring the per-record lock aborts cleanly.
        let queuedAttach = Task {
            try await store.attach(type: "Clip", id: "slow", fileURL: sourceURL, contentType: "audio/wav")
        }
        let queuedWaiters = try await waitForLockWaiters(in: store, type: "Clip", id: "slow", atLeast: 2)
        XCTAssertEqual(queuedWaiters, 2)
        queuedAttach.cancel()

        gate.release()
        let attached = try await streamingAttach.value
        XCTAssertEqual(attached.byteSize, Int64(payload.count))

        await concurrentRemove.value
        XCTAssertTrue(removeDone.get())
        do {
            _ = try await queuedAttach.value
            XCTFail("Expected CancellationError for attach cancelled while awaiting record lock")
        } catch is CancellationError {
            // Expected
        }
        let slowAfterRemove = try await store.get(type: "Clip", id: "slow")
        XCTAssertNil(slowAfterRemove)
        let quickBytes = try await store.get(type: "Clip", id: "quick")
        XCTAssertEqual(quickBytes, Data("fast".utf8))
    }

    func testAttachFileURLMidStreamCancellationInterruptsOffActorCopyAndCleansPartial() async throws {
        let store = try makeStore(chunkSize: 4)
        let sourceURL = root.appendingPathComponent("cancel-mid-source.bin")
        let payload = Data("0123456789abcdef".utf8)
        try payload.write(to: sourceURL)

        let gate = SyncStreamGate()
        let chunksObserved = LockedCounter()
        store.setStreamChunkHook { _ in
            if chunksObserved.increment() == 1 {
                gate.enterAndBlock()
            }
        }
        defer {
            gate.release()
            store.setStreamChunkHook(nil)
        }

        let attachTask = Task {
            try await store.attach(type: "Clip", id: "cancel-mid", fileURL: sourceURL, contentType: "audio/wav")
        }
        await gate.waitUntilEntered()

        let folderURL = store.root.appendingPathComponent("type-Clip/cancel-mid", isDirectory: true)
        let partialURL = folderURL.appendingPathComponent("partial")
        XCTAssertTrue(FileManager.default.fileExists(atPath: partialURL.path))

        attachTask.cancel()
        gate.release()

        do {
            _ = try await attachTask.value
            XCTFail("Expected CancellationError for mid-stream cancellation")
        } catch is CancellationError {
            // Expected
        }

        XCTAssertEqual(chunksObserved.value, 1, "cancelled off-actor stream must stop before reading further chunks")
        XCTAssertFalse(FileManager.default.fileExists(atPath: partialURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folderURL.path))
        let cancelledStat = await store.stat(type: "Clip", id: "cancel-mid")
        XCTAssertNil(cancelledStat)

        // Lock was released cleanly, so attaching the same record again succeeds.
        store.setStreamChunkHook(nil)
        let retry = try await store.attach(type: "Clip", id: "cancel-mid", fileURL: sourceURL, contentType: "audio/wav")
        XCTAssertEqual(retry.byteSize, Int64(payload.count))
        let retryBytes = try await store.get(type: "Clip", id: "cancel-mid")
        XCTAssertEqual(retryBytes, payload)
    }

    func testStreamFileMidStreamCancellationRemovesPartialFile() async throws {
        let store = try makeStore(chunkSize: 4)
        let sourceURL = root.appendingPathComponent("direct-cancel-source.bin")
        try Data("0123456789abcdef".utf8).write(to: sourceURL)
        let partialURL = root.appendingPathComponent("direct-cancel-partial")

        let cancelled = LockedBox(false)
        store.setStreamChunkHook { _ in
            cancelled.set(true)
        }
        defer { store.setStreamChunkHook(nil) }

        do {
            _ = try store.streamFile(from: sourceURL, to: partialURL, isCancelled: { cancelled.get() })
            XCTFail("Expected CancellationError when streamFile is cancelled mid-stream")
        } catch is CancellationError {
            // Expected
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: partialURL.path))
    }

    func testCancelledQueuedAttachFileURLSkipsEvictionAndReturnsCancellationError() async throws {
        // 1. When the prior lock holder cancels (so readMeta == nil when the queued attach runs),
        // a cancelled queued attach whose size exceeds the budget must abort before ensureRoom
        // without evicting cached files.
        do {
            let server = FakeFilesServer(records: ["Clip/cached"])
            let store = try makeStore(server: server, chunkSize: 4, budget: 24, name: "cancel-skip-eviction")
            // Occupy 16 of 24 bytes: 8B uploaded/evictable ("cached") + 8B unuploaded/non-evictable ("held").
            try await store.attach(type: "Clip", id: "cached", data: Data("01234567".utf8))
            _ = await store.sync()
            try await store.attach(type: "Clip", id: "held", data: Data("abcdefgh".utf8))

            let recorder = EventRecorder()
            let token = await store.subscribe { recorder.record($0) }
            defer { Task { await store.unsubscribe(token) } }

            let smallURL = root.appendingPathComponent("budget-small-8b.bin")
            try Data("12345678".utf8).write(to: smallURL) // 8 + 8 + 8 == 24 fits without eviction
            let largeURL = root.appendingPathComponent("budget-large-16b.bin")
            try Data("0123456789abcdef".utf8).write(to: largeURL) // 8 + 8 + 16 == 32 > 24 would evict "cached"

            let gate = SyncStreamGate()
            let pausedOnce = LockedFlag()
            store.setStreamChunkHook { written in
                if written == 4, pausedOnce.testAndSet() {
                    gate.enterAndBlock()
                }
            }
            defer {
                gate.release()
                store.setStreamChunkHook(nil)
            }

            let firstAttach = Task {
                try await store.attach(type: "Clip", id: "target", fileURL: smallURL, contentType: "audio/wav")
            }
            await gate.waitUntilEntered()

            let queuedAttach = Task {
                try await store.attach(type: "Clip", id: "target", fileURL: largeURL, contentType: "audio/wav")
            }
            let waiters = try await waitForLockWaiters(in: store, type: "Clip", id: "target", atLeast: 1)
            XCTAssertEqual(waiters, 1)

            // Cancel both before releasing so Clip/target is dropped (readMeta == nil) before queuedAttach resumes.
            queuedAttach.cancel()
            firstAttach.cancel()
            gate.release()

            do {
                _ = try await firstAttach.value
                XCTFail("Expected CancellationError for cancelled firstAttach")
            } catch is CancellationError {
                // Expected
            }
            do {
                _ = try await queuedAttach.value
                XCTFail("Expected CancellationError for cancelled queuedAttach")
            } catch is CancellationError {
                // Expected
            }

            let targetStat = await store.stat(type: "Clip", id: "target")
            XCTAssertNil(targetStat)
            let cachedAfter = try await store.get(type: "Clip", id: "cached")
            XCTAssertEqual(cachedAfter, Data("01234567".utf8), "cancelled queued attach must not evict cached files")
            XCTAssertFalse(
                recorder.events.contains(where: {
                    if case .evicted = $0 { return true }
                    return false
                }),
                "cancelled queued attach must not emit .evicted"
            )
        }

        // 2. When the prior lock holder commits, a cancelled queued attach throws CancellationError
        // rather than FileStoreError.alreadyAttached.
        do {
            let store = try makeStore(chunkSize: 4, name: "cancel-before-already-attached")
            let sourceURL = root.appendingPathComponent("cancel-commit-source.bin")
            let payload = Data("0123456789abcdef".utf8)
            try payload.write(to: sourceURL)

            let gate = SyncStreamGate()
            let pausedOnce = LockedFlag()
            store.setStreamChunkHook { written in
                if written == 4, pausedOnce.testAndSet() {
                    gate.enterAndBlock()
                }
            }
            defer {
                gate.release()
                store.setStreamChunkHook(nil)
            }

            let firstAttach = Task {
                try await store.attach(type: "Clip", id: "target", fileURL: sourceURL, contentType: "audio/wav")
            }
            await gate.waitUntilEntered()

            let queuedAttach = Task {
                try await store.attach(type: "Clip", id: "target", fileURL: sourceURL, contentType: "audio/wav")
            }
            let waiters = try await waitForLockWaiters(in: store, type: "Clip", id: "target", atLeast: 1)
            XCTAssertEqual(waiters, 1)

            queuedAttach.cancel()
            gate.release()

            let committed = try await firstAttach.value
            XCTAssertEqual(committed.byteSize, Int64(payload.count))
            do {
                _ = try await queuedAttach.value
                XCTFail("Expected CancellationError rather than alreadyAttached")
            } catch is CancellationError {
                // Expected
            }
        }

        // 3. Cancellation arriving after writePartial returns aborts before keepPartial commits the record.
        do {
            let store = try makeStore(chunkSize: 4, name: "cancel-post-write-partial")
            let enteredWrite = AsyncGate()
            let allowReturn = AsyncGate()
            let postWriteTask = Task {
                try await store.attachStream(
                    type: "Clip",
                    id: "post-write",
                    size: 4,
                    filename: "a.bin",
                    contentType: "application/octet-stream",
                    pinned: false,
                    checkCancellation: true
                ) { partialURL in
                    try Data("1234".utf8).write(to: partialURL)
                    await enteredWrite.enterAndWait()
                    await allowReturn.enterAndWait()
                    return 4
                }
            }
            await enteredWrite.waitUntilEntered()
            postWriteTask.cancel()
            await enteredWrite.release()
            await allowReturn.release()
            do {
                _ = try await postWriteTask.value
                XCTFail("Expected CancellationError after writePartial before keepPartial")
            } catch is CancellationError {
                // Expected
            }
            let postWriteStat = await store.stat(type: "Clip", id: "post-write")
            XCTAssertNil(postWriteStat)
        }
    }
    #endif

    func testPrepareDownloadFilesRejectsNonRegularPartialAndChecksCreateFileFailure() async throws {
        func plantResumableMeta(in store: FileStore, id: String, received: Int64 = 4, size: Int64 = 16) throws -> URL {
            let folder = store.root
                .appendingPathComponent("type-Clip", isDirectory: true)
                .appendingPathComponent(id, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let json = """
            {"type":"Clip","id":"\(id)","name":"","contentType":"application/octet-stream","size":\(size),"piece":4,"received":\(received),"complete":false,"uploaded":true,"pinned":false,"addedAt":1,"usedAt":1}
            """
            try Data(json.utf8).write(to: folder.appendingPathComponent("meta.json"))
            return folder
        }

        let server = FakeFilesServer(records: ["Clip/cached"])
        let remotePayload = Data("0123456789abcdef".utf8)
        for id in ["bad-dir", "bad-symlink", "bad-dangling", "bad-fifo", "readonly-dir"] {
            server.hold(type: "Clip", id: id, data: remotePayload)
        }
        let store = try makeStore(server: server, chunkSize: 4, budget: 20)
        try await store.attach(type: "Clip", id: "cached", data: Data("0123456789".utf8))
        _ = await store.sync()
        server.clearRequests()

        // 1. Directory occupying partialURL is rejected with EISDIR before evicting cached files.
        let dirFolder = try plantResumableMeta(in: store, id: "bad-dir")
        let dirPartial = dirFolder.appendingPathComponent("partial", isDirectory: true)
        try FileManager.default.createDirectory(at: dirPartial, withIntermediateDirectories: true)
        do {
            _ = try await store.download(type: "Clip", id: "bad-dir")
            XCTFail("Expected EISDIR when partial is a directory")
        } catch let error as POSIXError {
            XCTAssertEqual(error.code, .EISDIR)
        }
        let cachedAfterDir = try await store.get(type: "Clip", id: "cached")
        XCTAssertEqual(cachedAfterDir, Data("0123456789".utf8), "non-regular partial must fail before evicting cache")
        XCTAssertTrue(server.asked("GET").isEmpty)

        // 2. Symlink to an external regular file is rejected with EINVAL without modifying the target.
        let outsideTarget = root.appendingPathComponent("outside-target.bin")
        let outsideData = Data("outside-untouched-data".utf8)
        try outsideData.write(to: outsideTarget)
        let symFolder = try plantResumableMeta(in: store, id: "bad-symlink")
        let symPartial = symFolder.appendingPathComponent("partial")
        try FileManager.default.createSymbolicLink(atPath: symPartial.path, withDestinationPath: outsideTarget.path)
        do {
            _ = try await store.download(type: "Clip", id: "bad-symlink")
            XCTFail("Expected EINVAL when partial is a symlink")
        } catch let error as POSIXError {
            XCTAssertEqual(error.code, .EINVAL)
        }
        XCTAssertEqual(try Data(contentsOf: outsideTarget), outsideData, "symlink target must remain untouched")

        // 2b. createEmptyFile itself uses O_NOFOLLOW and refuses an existing symlink without truncating its target.
        do {
            try FileStore.createEmptyFile(at: symPartial)
            XCTFail("Expected POSIXError(.ELOOP) when createEmptyFile targets a symlink")
        } catch let error as POSIXError {
            XCTAssertEqual(error.code, .ELOOP)
        }
        XCTAssertEqual(try Data(contentsOf: outsideTarget), outsideData, "createEmptyFile must not follow symlinks")

        // 3. Dangling symlink at partialURL is rejected with EINVAL without creating its target.
        let missingTarget = root.appendingPathComponent("must-not-be-created.bin")
        let danglingFolder = try plantResumableMeta(in: store, id: "bad-dangling")
        let danglingPartial = danglingFolder.appendingPathComponent("partial")
        try FileManager.default.createSymbolicLink(atPath: danglingPartial.path, withDestinationPath: missingTarget.path)
        do {
            _ = try await store.download(type: "Clip", id: "bad-dangling")
            XCTFail("Expected EINVAL when partial is a dangling symlink")
        } catch let error as POSIXError {
            XCTAssertEqual(error.code, .EINVAL)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingTarget.path))

        // 4. Named FIFO at partialURL is rejected immediately with EINVAL without blocking.
        let fifoFolder = try plantResumableMeta(in: store, id: "bad-fifo")
        let fifoPartial = fifoFolder.appendingPathComponent("partial")
        XCTAssertEqual(mkfifo(fifoPartial.path, 0o600), 0)
        do {
            _ = try await store.download(type: "Clip", id: "bad-fifo")
            XCTFail("Expected EINVAL when partial is a FIFO")
        } catch let error as POSIXError {
            XCTAssertEqual(error.code, .EINVAL)
        }

        // 5. createFile failure (read-only record folder with missing partial) throws a POSIXError
        // instead of silently returning .ready and sending GET requests.
        if geteuid() != 0 {
            let roStore = try makeStore(server: server, chunkSize: 4, name: "ro-partial")
            let roFolder = try plantResumableMeta(in: roStore, id: "readonly-dir", received: 0, size: 16)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roFolder.path)
            defer {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roFolder.path)
            }
            server.clearRequests()
            do {
                _ = try await roStore.download(type: "Clip", id: "readonly-dir")
                XCTFail("Expected POSIXError when partial file cannot be created")
            } catch let error as POSIXError {
                XCTAssertEqual(error.code, .EACCES)
            } catch let error as NSError where error.domain == NSPOSIXErrorDomain {
                XCTAssertEqual(error.code, Int(EACCES))
            }
            XCTAssertTrue(server.asked("GET").isEmpty, "failed createFile must abort before requesting chunks")
        }
    }

    func testAttachRejectsRecordWhileDownloadIsInFlightIncludingDuringHead() async throws {
        let remotePayload = Data("0123456789abcdef".utf8)
        let headGate = AsyncGate()
        let getGate = AsyncGate()
        let pausedFirstGet = LockedFlag()

        let client = ScriptedFileHTTPClient { request in
            let url = request.url!
            if request.httpMethod == "HEAD" {
                await headGate.enterAndWait()
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/octet-stream",
                        "Content-Length": String(remotePayload.count),
                    ]
                )!
                return (Data(), http)
            }
            if pausedFirstGet.testAndSet() {
                await getGate.enterAndWait()
            }
            return rangeResponse(url: url, request: request, payload: remotePayload)
        }

        let store = try FileStore(
            directory: root.appendingPathComponent("attach-vs-download"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 4,
            client: client
        )

        let sourceURL = root.appendingPathComponent("local-attach.bin")
        try Data("local-file-bytes".utf8).write(to: sourceURL)

        let downloadTask = Task { try await store.download(type: "Clip", id: "race") }
        await headGate.waitUntilEntered()

        // During HEAD, meta.json does not exist on disk yet, but attach must still reject.
        let metaURL = store.root.appendingPathComponent("type-Clip/race/meta.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: metaURL.path))

        do {
            _ = try await store.attach(type: "Clip", id: "race", data: Data("local-data".utf8))
            await headGate.release()
            await getGate.release()
            _ = try? await downloadTask.value
            XCTFail("Expected alreadyAttached during in-flight HEAD")
            return
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .alreadyAttached(type: "Clip", id: "race"))
        }

        do {
            _ = try await store.attach(type: "Clip", id: "race", fileURL: sourceURL)
            await headGate.release()
            await getGate.release()
            _ = try? await downloadTask.value
            XCTFail("Expected alreadyAttached for attach(fileURL:) during in-flight HEAD")
            return
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .alreadyAttached(type: "Clip", id: "race"))
        }

        // Unrelated records can still be attached concurrently.
        let unrelated = try await store.attach(type: "Clip", id: "other", data: Data("other".utf8))
        XCTAssertEqual(unrelated.byteSize, 5)

        // Advance past HEAD into chunk GET: attach must still reject.
        await headGate.release()
        await getGate.waitUntilEntered()
        do {
            _ = try await store.attach(type: "Clip", id: "race", data: Data("local-mid-get".utf8))
            XCTFail("Expected alreadyAttached during chunk GET")
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .alreadyAttached(type: "Clip", id: "race"))
        }

        await getGate.release()
        let downloadedURL = try await downloadTask.value
        XCTAssertEqual(try Data(contentsOf: downloadedURL), remotePayload)

        // After a failed or cancelled HEAD finishes, attaching the same record succeeds cleanly.
        let failingHeadGate = AsyncGate()
        let failingClient = ScriptedFileHTTPClient { request in
            await failingHeadGate.enterAndWait()
            let http = HTTPURLResponse(
                url: request.url!,
                statusCode: 404,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            return (Data(), http)
        }
        let recoveryStore = try FileStore(
            directory: root.appendingPathComponent("attach-after-head-end"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 4,
            client: failingClient
        )

        let missingDownload = Task { try await recoveryStore.download(type: "Clip", id: "missing") }
        await failingHeadGate.waitUntilEntered()
        do {
            _ = try await recoveryStore.attach(type: "Clip", id: "missing", data: Data("blocked".utf8))
            XCTFail("Expected alreadyAttached while missing HEAD is in flight")
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .alreadyAttached(type: "Clip", id: "missing"))
        }

        await failingHeadGate.release()
        do {
            _ = try await missingDownload.value
            XCTFail("Expected fileMissing after 404 HEAD")
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .fileMissing(type: "Clip", id: "missing"))
        }

        let attachedAfterFailure = try await recoveryStore.attach(type: "Clip", id: "missing", data: Data("now-local".utf8))
        XCTAssertEqual(attachedAfterFailure.byteSize, 9)
        let storedAfterFailure = try await recoveryStore.get(type: "Clip", id: "missing")
        XCTAssertEqual(storedAfterFailure, Data("now-local".utf8))

        // Cancelling an in-flight download during HEAD also clears active download state for attach.
        let cancelHeadGate = CancellableGate()
        let cancellingClient = ScriptedFileHTTPClient { request in
            try await cancelHeadGate.enterAndWait()
            let http = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "4"]
            )!
            return (Data(), http)
        }
        let cancelStore = try FileStore(
            directory: root.appendingPathComponent("attach-after-head-cancel"),
            endpoint: "http://rails.test/instant_record",
            chunkSize: 4,
            client: cancellingClient
        )
        let cancelledDownload = Task { try await cancelStore.download(type: "Clip", id: "aborted") }
        await cancelHeadGate.waitUntilEntered()
        cancelledDownload.cancel()
        do {
            _ = try await cancelledDownload.value
            XCTFail("Expected CancellationError for cancelled HEAD download")
        } catch is CancellationError {
            // Expected
        }
        let attachedAfterCancel = try await cancelStore.attach(type: "Clip", id: "aborted", data: Data("after-cancel".utf8))
        XCTAssertEqual(attachedAfterCancel.byteSize, 12)
        let storedAfterCancel = try await cancelStore.get(type: "Clip", id: "aborted")
        XCTAssertEqual(storedAfterCancel, Data("after-cancel".utf8))
    }

    func testServerURLHardensEndpointsKeysAndSuffixes() async throws {
        let server = FakeFilesServer()

        let rejectedEndpoints = [
            "",
            "/",
            "https://example.com//",
            "https://example.com/instant_record//",
            "example.com",
            "//example.com",
            "ftp://example.com/instant_record",
            "file:///tmp",
            "http://user@example.com",
            "http://user:pass@example.com/instant_record",
            "http://@example.com",
            "https://example.com/instant_record?x=1",
            "https://example.com/instant_record?",
            "https://example.com/instant_record#frag",
            "https://example.com/instant_record#",
            "https://example.com/instant record",
            "https://example.com/instant\nrecord",
            "https://example.com/instant\0record",
            "https://example.com:0/instant_record",
            "https://example.com:70000/instant_record",
            "https://example.com:bad/instant_record",
            "https://example.com%2F/instant_record",
            "https://example.com/a%ZZ",
            "https://example.com/a%2",
            "https://example.com/a%",
            "https://example.com/a%FF",
            "https://example.com/a%00",
            "https://example.com/a%0A",
            "https://example.com/a%7F",
            "https://example.com/a%C2%85",
            "https://example.com/a/../b",
            "https://example.com/a/.",
            "https://example.com/a/%2e%2e/b",
            "https://example.com/a//b",
            "https://example.com/a\\b",
            "https://example.com/a%5Cb",
            "https://example.com/a%2Fb",
            "https://example.com/a%2F%CC%81b",
            "https://example.com/a%2F%CD%8Fb",
            "https://example.com/a%2F%E2%80%8Db",
            "https://example.com/a%5C%CC%81b",
            "https://example.com/a%23%CC%81b",
            "https://example.com/a%3F%CC%81b",
        ]

        for (index, endpoint) in rejectedEndpoints.enumerated() {
            let badStore = try FileStore(
                directory: root.appendingPathComponent("bad-endpoint-\(index)"),
                endpoint: endpoint,
                client: server
            )
            let url = await badStore.serverURL(type: "Clip", id: "one")
            XCTAssertNil(url, "malformed endpoint \(endpoint.debugDescription) must return nil")
        }

        let doubleSlashStore = try FileStore(
            directory: root.appendingPathComponent("double-slash-download"),
            endpoint: "https://example.com//",
            client: server
        )
        do {
            _ = try await doubleSlashStore.download(type: "Clip", id: "one")
            XCTFail("Expected invalidURL for double trailing slash endpoint")
        } catch let error as FileStoreError {
            XCTAssertEqual(error, .invalidURL)
        }
        XCTAssertTrue(server.requests.isEmpty)

        let store = try FileStore(
            directory: root.appendingPathComponent("valid-hardening"),
            endpoint: "https://example.com/instant_record",
            scope: "acct-1",
            client: server
        )

        for (type, id) in [(".", "one"), ("..", "one"), ("Clip", "."), ("Clip", ".."), (".", ".."), ("..", ".")] {
            let url = await store.serverURL(type: type, id: id)
            XCTAssertNil(url, "dot-segment key (\(type), \(id)) must be rejected")
        }

        let rejectedSuffixes = [
            "upload",
            "/",
            "/upload/",
            "/upload//part",
            "//evil.test/upload",
            "/upload?extra=1",
            "/upload#frag",
            "/upload@evil.test",
            "/@evil.test",
            "/upload%40evil",
            "/upload\\x",
            "/upload%5Cx",
            "/upload%5cx",
            "/upload%2Fx",
            "/upload%2fx",
            "/upload%2F%CC%81x",
            "/upload%2F%CD%8Fx",
            "/upload%2F%E2%80%8Dx",
            "/upload%5C%CC%81x",
            "/upload%23%CC%81x",
            "/upload%3F%CC%81x",
            "/upload%40%CC%81x",
            "/upload%40%CD%8Fx",
            "/upload/.",
            "/upload/..",
            "/.",
            "/..",
            "/upload/%2e",
            "/upload/%2E",
            "/upload/%2e%2e",
            "/upload/.%2e",
            "/upload/%2e.",
            "/upload/%ZZ",
            "/upload/%2",
            "/upload/%",
            "/upload/%FF",
            "/upload/%00",
            "/upload/%0A",
            "/upload/%0D",
            "/upload/%1F",
            "/upload/%7F",
            "/upload/%C2%85",
            "/upload/%23frag",
            "/upload/%3Fquery",
            "/upload space",
            "/upload\nline",
            "/upload\0nul",
            "/upload/café",
        ]

        for suffix in rejectedSuffixes {
            let url = await store.serverURL(type: "Clip", id: "one", suffix: suffix)
            XCTAssertNil(url, "unsafe suffix \(suffix.debugDescription) must be rejected")
        }

        let uploadURL = await store.serverURL(
            type: "Clip",
            id: "one",
            query: [("upload", "u1"), ("offset", "0")],
            suffix: "/upload"
        )
        XCTAssertEqual(
            uploadURL?.absoluteString,
            "https://example.com/instant_record/files/Clip/one/upload?scope=acct-1&upload=u1&offset=0"
        )

        let percentSuffixURL = await store.serverURL(type: "Clip.V2", id: ".hidden", suffix: "/part%20one")
        XCTAssertEqual(
            percentSuffixURL?.absoluteString,
            "https://example.com/instant_record/files/Clip.V2/.hidden/part%20one?scope=acct-1"
        )

        let validEndpointCases: [(endpoint: String, suffix: String, query: [(String, String)], expected: String)] = [
            ("https://example.com/instant_record/", "", [], "https://example.com/instant_record/files/Clip/one"),
            ("https://example.com", "", [], "https://example.com/files/Clip/one"),
            ("https://example.com/", "", [], "https://example.com/files/Clip/one"),
            ("https://example.com:8443/instant_record", "", [], "https://example.com:8443/instant_record/files/Clip/one"),
            ("http://[::1]:3000/instant_record", "/upload", [("upload", "tok")], "http://[::1]:3000/instant_record/files/Clip/one/upload?upload=tok"),
            ("https://[2001:db8::1]", "", [], "https://[2001:db8::1]/files/Clip/one"),
            ("https://example.com/my%20app/instant_record", "", [], "https://example.com/my%20app/instant_record/files/Clip/one"),
            ("https://example.com/@team/instant_record", "", [], "https://example.com/@team/instant_record/files/Clip/one"),
            ("https://example.com/user%40org/instant_record", "", [], "https://example.com/user%40org/instant_record/files/Clip/one"),
        ]

        for (index, testCase) in validEndpointCases.enumerated() {
            let validStore = try FileStore(
                directory: root.appendingPathComponent("valid-endpoint-\(index)"),
                endpoint: testCase.endpoint,
                client: server
            )
            let url = await validStore.serverURL(type: "Clip", id: "one", query: testCase.query, suffix: testCase.suffix)
            XCTAssertEqual(url?.absoluteString, testCase.expected, "endpoint \(testCase.endpoint) must produce expected URL")
        }
    }

    private func hasPendingDownloadState(in store: FileStore) async -> Bool {
        let hasActive = await !store.downloads.isEmpty
        let hasInvalidated = await !store.invalidatedDownloadTokens.isEmpty
        return hasActive || hasInvalidated
    }

    private func hasPendingUploadState(in store: FileStore) async -> Bool {
        let syncActive = await store.activeSync != nil
        let uploadActive = await store.activeUpload != nil
        let hasInvalidated = await !store.invalidatedUploadTokens.isEmpty
        return syncActive || uploadActive || hasInvalidated
    }
}

private func rangeResponse(url: URL, request: URLRequest, payload: Data) -> (Data, HTTPURLResponse) {
    let range = request.value(forHTTPHeaderField: "Range") ?? ""
    let bounds = range.dropFirst("bytes=".count).split(separator: "-")
    let from = Int(bounds[0]) ?? 0
    let to = min(Int(bounds[1]) ?? (payload.count - 1), payload.count - 1)
    let slice = payload.subdata(in: from..<(to + 1))
    let http = HTTPURLResponse(
        url: url,
        statusCode: 206,
        httpVersion: "HTTP/1.1",
        headerFields: [
            "Content-Type": "application/octet-stream",
            "Content-Length": String(slice.count),
            "Content-Range": "bytes \(from)-\(to)/\(payload.count)",
        ]
    )!
    return (slice, http)
}

private struct ScriptedFileHTTPClient: FileHTTPClient {
    let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await handler(request)
    }
}

private actor AsyncGate {
    private var entered = false
    private var released = false
    private var enterWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        entered = true
        for waiter in enterWaiters { waiter.resume() }
        enterWaiters.removeAll()
        if released { return }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { continuation in
            enterWaiters.append(continuation)
        }
    }

    func release() {
        released = true
        for waiter in releaseWaiters { waiter.resume() }
        releaseWaiters.removeAll()
    }
}

private actor CancellableGate {
    private var entered = false
    private var released = false
    private var cancelled = false
    private var enterWaiters: [CheckedContinuation<Void, Never>] = []
    private var cancelWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]

    var isCancelled: Bool { cancelled }

    func enterAndWait() async throws {
        let token = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                entered = true
                for waiter in enterWaiters { waiter.resume() }
                enterWaiters.removeAll()
                if Task.isCancelled {
                    markCancelled()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if released {
                    continuation.resume()
                    return
                }
                releaseWaiters[token] = continuation
            }
        } onCancel: {
            Task { await self.cancelWaiter(token) }
        }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { continuation in
            enterWaiters.append(continuation)
        }
    }

    func waitUntilCancelled() async {
        if cancelled { return }
        await withCheckedContinuation { continuation in
            cancelWaiters.append(continuation)
        }
    }

    func release() {
        released = true
        let waiters = releaseWaiters.values
        releaseWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func cancelWaiter(_ token: UUID) {
        markCancelled()
        if let waiter = releaseWaiters.removeValue(forKey: token) {
            waiter.resume(throwing: CancellationError())
        }
    }

    private func markCancelled() {
        cancelled = true
        for waiter in cancelWaiters { waiter.resume() }
        cancelWaiters.removeAll()
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func testAndSet() -> Bool {
        lock.withLock {
            if flag { return false }
            flag = true
            return true
        }
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }

    var value: Int {
        lock.withLock { count }
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T

    init(_ value: T) {
        self.storage = value
    }

    func set(_ value: T) {
        lock.withLock { storage = value }
    }

    func get() -> T {
        lock.withLock { storage }
    }

    func mutate(_ transform: (inout T) -> Void) {
        lock.withLock { transform(&storage) }
    }

    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.withLock { body(&storage) }
    }
}

private final class ConditionBarrier: @unchecked Sendable {
    private let condition = NSCondition()
    private let target: Int
    private var arrived = 0

    init(count: Int) {
        self.target = count
    }

    func arriveAndWait(timeout: TimeInterval) {
        let deadline = Date(timeIntervalSinceNow: timeout)
        condition.lock()
        defer { condition.unlock() }
        arrived += 1
        if arrived >= target {
            condition.broadcast()
            return
        }
        while arrived < target {
            if !condition.wait(until: deadline) {
                break
            }
        }
    }
}

#if DEBUG
private final class SyncStreamGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var entered = false
    private var released = false
    private var enterWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndBlock(timeout: TimeInterval = 5) {
        let waiters: [CheckedContinuation<Void, Never>]
        condition.lock()
        entered = true
        waiters = enterWaiters
        enterWaiters.removeAll()
        condition.unlock()
        for waiter in waiters { waiter.resume() }

        let deadline = Date(timeIntervalSinceNow: timeout)
        condition.lock()
        while !released {
            if !condition.wait(until: deadline) { break }
        }
        condition.unlock()
    }

    func waitUntilEntered() async {
        await withCheckedContinuation { continuation in
            var shouldResumeNow = false
            condition.lock()
            if entered {
                shouldResumeNow = true
            } else {
                enterWaiters.append(continuation)
            }
            condition.unlock()
            if shouldResumeNow {
                continuation.resume()
            }
        }
    }

    func release() {
        condition.lock()
        released = true
        condition.broadcast()
        condition.unlock()
    }
}
#endif

private final class FileSessionInvalidationSpy: NSObject, URLSessionDelegate, @unchecked Sendable {
    private struct TagWaiter {
        let required: Set<String>
        let expectation: XCTestExpectation
    }

    private let lock = NSLock()
    private var tags: [String] = []
    private var tagWaiters: [TagWaiter] = []

    var invalidatedTags: [String] {
        lock.withLock { tags }
    }

    func expectInvalidation(ofTags requiredTags: Set<String>, fulfilling expectation: XCTestExpectation) {
        let alreadySatisfied: Bool = lock.withLock {
            if requiredTags.isSubset(of: tags) {
                return true
            }
            tagWaiters.append(TagWaiter(required: requiredTags, expectation: expectation))
            return false
        }
        if alreadySatisfied {
            expectation.fulfill()
        }
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        let tag = session.sessionDescription
        let ready: [XCTestExpectation] = lock.withLock {
            if let tag, !tag.isEmpty {
                tags.append(tag)
            }
            var matched: [XCTestExpectation] = []
            tagWaiters.removeAll { waiter in
                if waiter.required.isSubset(of: tags) {
                    matched.append(waiter.expectation)
                    return true
                }
                return false
            }
            return matched
        }
        for expectation in ready {
            expectation.fulfill()
        }
    }
}

private final class LockedRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var value: URLRequest?

    func store(_ request: URLRequest) { lock.withLock { value = request } }
    func load() -> URLRequest? { lock.withLock { value } }
}

private final class SessionInvalidationDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let onInvalidate: @Sendable () -> Void

    init(onInvalidate: @escaping @Sendable () -> Void) {
        self.onInvalidate = onInvalidate
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        onInvalidate()
    }
}

private final class FileHTTPStubRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [String: FileHTTPStubURLProtocol.Handler] = [:]

    func register(host: String, handler: @escaping FileHTTPStubURLProtocol.Handler) {
        lock.withLock { handlers[host] = handler }
    }

    func unregister(host: String) {
        _ = lock.withLock { handlers.removeValue(forKey: host) }
    }

    func hasHandler(for host: String) -> Bool {
        lock.withLock { handlers[host] != nil }
    }

    func handler(for host: String) -> FileHTTPStubURLProtocol.Handler? {
        lock.withLock { handlers[host] }
    }
}

private final class FileHTTPStubURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) -> (URLResponse, Data)

    private static let registry = FileHTTPStubRegistry()

    static func register(host: String, handler: @escaping Handler) {
        registry.register(host: host, handler: handler)
    }

    static func unregister(host: String) {
        registry.unregister(host: host)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return registry.hasHandler(for: host)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let host = request.url?.host,
              let handler = Self.registry.handler(for: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let (response, data) = handler(request)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty {
            client?.urlProtocol(self, didLoad: data)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
