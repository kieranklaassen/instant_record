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
        ]

        for (type, id) in invalidPairs {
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

        // Attempt 1: caller cancels while HEAD is in flight, then HEAD fails.
        let cancelledCaller = Task {
            try await store.download(type: "Clip", id: "retry")
        }
        await firstAttemptGate.waitUntilEntered()
        cancelledCaller.cancel()
        await firstAttemptGate.release()
        do {
            _ = try await cancelledCaller.value
            XCTFail("Expected attempt 1 to fail")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }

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
