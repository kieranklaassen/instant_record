import CoreGraphics
import Foundation
import ImageIO
import SceneKit
import SwiftUI
import XCTest
@testable import InstantRecordNative

final class MoreElementsTests: XCTestCase {
    // MARK: - Avatar URL & Initials

    func testURLWebResolvesAndGuardsEmptyAndUnsafeInputs() {
        let server = URL(string: "https://example.invalid")!

        XCTAssertNil(URL.web("", relativeTo: server))
        XCTAssertNil(URL.web("   \t\n ", relativeTo: server))
        XCTAssertNil(URL.web(""))
        XCTAssertEqual(
            URL.web("/avatars/maya.png", relativeTo: server)?.absoluteString,
            "https://example.invalid/avatars/maya.png"
        )
        XCTAssertEqual(
            URL.web("  /avatars/maya.png  ", relativeTo: server)?.absoluteString,
            "https://example.invalid/avatars/maya.png"
        )
        XCTAssertNil(URL.web("/avatars/maya.png", relativeTo: nil))
        XCTAssertEqual(
            URL.web("HTTPS://cdn.example.invalid/pic.jpg", relativeTo: server)?.absoluteString,
            "HTTPS://cdn.example.invalid/pic.jpg"
        )
        XCTAssertEqual(
            URL.web("  HTTP://cdn.example.invalid/pic.jpg\n")?.absoluteString,
            "HTTP://cdn.example.invalid/pic.jpg"
        )

        for unsafe in ["file:///etc/passwd", "javascript:alert(1)", "ftp://example.invalid/a.png", "data:image/png;base64,AAAA"] {
            XCTAssertNil(URL.web(unsafe, relativeTo: server), "Expected nil for \(unsafe)")
        }
    }

    func testAvatarInitialsHandlesEmptyWhitespaceAndMultiWordNames() {
        XCTAssertEqual(MoreElementView.initials(""), "")
        XCTAssertEqual(MoreElementView.initials("    "), "")
        XCTAssertEqual(MoreElementView.initials("\t \n  "), "")
        XCTAssertEqual(MoreElementView.initials("Ada"), "A")
        XCTAssertEqual(MoreElementView.initials("Ada Lovelace"), "AL")
        XCTAssertEqual(MoreElementView.initials("  Ada   Byron   Lovelace  "), "AB")
        XCTAssertEqual(MoreElementView.initials("\tAda\nLovelace "), "AL")
        XCTAssertEqual(MoreElementView.initials("Élodie Åstrand"), "ÉÅ")
    }

    // MARK: - Picture.small

    func testPictureSmallResizesValidImageAndRejectsInvalidInputs() throws {
        let widePNG = try makePNG(width: 240, height: 120)

        let shrunk = try XCTUnwrap(Picture.small(widePNG, side: 64))
        XCTAssertEqual(Array(shrunk.prefix(2)), [0xFF, 0xD8], "Expected JPEG output")

        let source = try XCTUnwrap(CGImageSourceCreateWithData(shrunk as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertLessThanOrEqual(max(image.width, image.height), 64)
        XCTAssertGreaterThan(image.width, image.height)

        XCTAssertNil(Picture.small(Data()))
        XCTAssertNil(Picture.small(Data("not an image".utf8)))
        XCTAssertNil(Picture.small(widePNG, side: 0))
        XCTAssertNil(Picture.small(widePNG, side: -10))
        XCTAssertNil(Picture.small(widePNG, side: .nan))
        XCTAssertNil(Picture.small(widePNG, side: .infinity))
    }

    // MARK: - Code.image

    @MainActor
    func testCodeImageGeneratesQRCodeAndReturnsNilForEmptyInput() {
        XCTAssertNil(Code.image(""))

        let first = Code.image("https://example.com/ticket/42")
        let second = Code.image("hello world")
        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        XCTAssertGreaterThan(first?.width ?? 0, 0)
        XCTAssertGreaterThan(first?.height ?? 0, 0)
        XCTAssertGreaterThan(second?.width ?? 0, 0)
    }

    @MainActor
    func testCodeImageCachesRepeatedInputsSeparatesDistinctAndBoundsEviction() throws {
        Code.clearCache()
        defer { Code.clearCache() }

        XCTAssertNil(Code.image(""))

        let first = try XCTUnwrap(Code.image("qr-cache-hit-alpha"))
        let repeated = try XCTUnwrap(Code.image("qr-cache-hit-alpha"))
        let distinct = try XCTUnwrap(Code.image("qr-cache-hit-beta"))
        XCTAssertTrue(first === repeated, "Repeated Code.image calls must return the cached CGImage instance")
        XCTAssertFalse(first === distinct, "Distinct QR inputs must return distinct CGImage instances")

        // Fill all cache slots then insert additional entries beyond cacheLimit.
        // NSCache eviction order is implementation-defined, so assert bounded eviction
        // rather than exact single-slot LRU ordering.
        let limit = Code.cacheLimit
        var filled: [CGImage] = []
        filled.reserveCapacity(limit)
        for index in 0..<limit {
            filled.append(try XCTUnwrap(Code.image("qr-evict-\(index)")))
        }

        for index in 0..<limit {
            let overflow = try XCTUnwrap(Code.image("qr-evict-overflow-\(index)"))
            XCTAssertTrue(try XCTUnwrap(Code.image("qr-evict-overflow-\(index)")) === overflow)
        }

        let survivingCount = try (0..<limit).reduce(into: 0) { count, index in
            let current = try XCTUnwrap(Code.image("qr-evict-\(index)"))
            if current === filled[index] {
                count += 1
            }
        }
        XCTAssertLessThan(survivingCount, limit, "Inserting beyond cacheLimit must evict earlier cached entries")

        // Oversized inputs render without being cached and without disturbing a freshly cached entry.
        let probeKey = "qr-oversized-probe"
        let probe = try XCTUnwrap(Code.image(probeKey))
        let largeInput = String(repeating: "A", count: Code.maxCachedTextBytes + 64)
        let largeFirst = try XCTUnwrap(Code.image(largeInput))
        let largeSecond = try XCTUnwrap(Code.image(largeInput))
        XCTAssertGreaterThan(largeFirst.width, 0)
        XCTAssertFalse(largeFirst === largeSecond, "Inputs exceeding maxCachedTextBytes must not be cached")
        XCTAssertTrue(try XCTUnwrap(Code.image(probeKey)) === probe, "Uncached oversized inputs must not evict cached entries")
    }

    @MainActor
    func testCodeClearCacheEvictsCachedImagesAndPreservesUTF8SizeGuard() throws {
        Code.clearCache()
        defer { Code.clearCache() }

        XCTAssertNil(Code.image(""))

        let token = "https://example.invalid/invite/qr-secret-token"
        let first = try XCTUnwrap(Code.image(token))
        XCTAssertTrue(try XCTUnwrap(Code.image(token)) === first, "Repeated payload must hit the QR cache")

        // Exact UTF-8 byte boundary is cached; multi-byte UTF-8 exceeding maxCachedTextBytes is not.
        let atLimit = String(repeating: "a", count: Code.maxCachedTextBytes)
        let atLimitFirst = try XCTUnwrap(Code.image(atLimit))
        XCTAssertTrue(try XCTUnwrap(Code.image(atLimit)) === atLimitFirst, "Payload at exact maxCachedTextBytes must be cached")

        let overLimit = String(repeating: "é", count: (Code.maxCachedTextBytes / 2) + 1)
        XCTAssertGreaterThan(overLimit.utf8.count, Code.maxCachedTextBytes)
        let overFirst = try XCTUnwrap(Code.image(overLimit))
        let overSecond = try XCTUnwrap(Code.image(overLimit))
        XCTAssertFalse(overFirst === overSecond, "Payload exceeding maxCachedTextBytes UTF-8 bytes must not be cached")
        XCTAssertTrue(try XCTUnwrap(Code.image(atLimit)) === atLimitFirst, "Uncached oversized payload must not evict cached entries")

        Code.clearCache()

        let regenerated = try XCTUnwrap(Code.image(token))
        XCTAssertFalse(regenerated === first, "Code.clearCache() must evict cached QR images")
        XCTAssertTrue(try XCTUnwrap(Code.image(token)) === regenerated, "Code.image must cache again after clearCache()")

        let atLimitRegenerated = try XCTUnwrap(Code.image(atLimit))
        XCTAssertFalse(atLimitRegenerated === atLimitFirst, "Code.clearCache() must evict all cached QR entries")
    }

    @MainActor
    func testAccountAndDatabaseTransitionsClearCodeCache() throws {
        Code.clearCache()
        defer { Code.clearCache() }

        func seedQR(_ label: String) throws -> (payload: String, image: CGImage) {
            let payload = "https://example.invalid/qr/\(label)/\(UUID().uuidString)"
            let image = try XCTUnwrap(Code.image(payload))
            XCTAssertTrue(try XCTUnwrap(Code.image(payload)) === image)
            return (payload, image)
        }

        // 1. AppHost.askerChanged() clears cached QR images.
        let host = makeHost()
        let beforeAsker = try seedQR("asker")
        host.askerChanged()
        XCTAssertFalse(
            try XCTUnwrap(Code.image(beforeAsker.payload)) === beforeAsker.image,
            "AppHost.askerChanged() must clear Code cache"
        )

        // 2. AppHost.start() clears when opening or switching to a different store,
        //    and preserves cache when re-starting on the already-open store.
        var activeDB = "account-a.sqlite"
        let startHost = AppHost(
            engine: FakeEngine(),
            root: Route("home"),
            views: Screens(),
            store: { _ in AppHost.Store(database: activeDB, endpoint: "https://example.invalid") },
            syncs: false,
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        let beforeFirstStart = try seedQR("start-open")
        startHost.start()
        startHost.settle()
        XCTAssertFalse(
            try XCTUnwrap(Code.image(beforeFirstStart.payload)) === beforeFirstStart.image,
            "AppHost.start() opening a store must clear Code cache"
        )

        let beforeSameStart = try seedQR("start-same")
        startHost.start()
        startHost.settle()
        XCTAssertTrue(
            try XCTUnwrap(Code.image(beforeSameStart.payload)) === beforeSameStart.image,
            "AppHost.start() on the already-open store must not spuriously evict Code cache"
        )

        activeDB = "account-b.sqlite"
        let beforeSwitchedStart = try seedQR("start-switch")
        startHost.start()
        startHost.settle()
        XCTAssertFalse(
            try XCTUnwrap(Code.image(beforeSwitchedStart.payload)) === beforeSwitchedStart.image,
            "AppHost.start() switching to a different store must clear Code cache"
        )

        // 3. AppHost.replace(with:) switching to another database clears Code cache,
        //    while staying on the same database/store preserves it.
        let switchHost = AppHost(
            engine: FakeEngine(),
            root: Route("account_a"),
            views: Screens(),
            store: { route in
                let db = route.screen == "account_b" ? "switch-b.sqlite" : "switch-a.sqlite"
                return AppHost.Store(database: db, endpoint: "https://example.invalid")
            },
            syncs: false,
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        switchHost.start()
        switchHost.settle()

        let beforeReplaceAnother = try seedQR("replace-another")
        switchHost.replace(with: Route("account_b"))
        switchHost.settle()
        XCTAssertFalse(
            try XCTUnwrap(Code.image(beforeReplaceAnother.payload)) === beforeReplaceAnother.image,
            "AppHost.replace(with:) switching to another database must clear Code cache"
        )

        let beforeReplaceSame = try seedQR("replace-same")
        switchHost.replace(with: Route("account_b", ["tab": "2"]))
        switchHost.settle()
        XCTAssertTrue(
            try XCTUnwrap(Code.image(beforeReplaceSame.payload)) === beforeReplaceSame.image,
            "AppHost.replace(with:) within the same store must not spuriously evict Code cache"
        )

        // 4. HybridSite.accountChanged() clears Code cache.
        let site = HybridSite(server: URL(string: "https://example.invalid")!, data: .nonPersistent(), outside: { _ in })
        let beforeAccountChanged = try seedQR("hybrid-account")
        site.accountChanged()
        XCTAssertFalse(
            try XCTUnwrap(Code.image(beforeAccountChanged.payload)) === beforeAccountChanged.image,
            "HybridSite.accountChanged() must clear Code cache"
        )

        // 5. HybridSite.notifyDatabaseReplaced() clears Code cache.
        let beforeDBReplaced = try seedQR("hybrid-db-replaced")
        site.notifyDatabaseReplaced()
        XCTAssertFalse(
            try XCTUnwrap(Code.image(beforeDBReplaced.payload)) === beforeDBReplaced.image,
            "HybridSite.notifyDatabaseReplaced() must clear Code cache"
        )
    }

    // MARK: - Model.load

    @MainActor
    func testModelLoadRunsOffMainThreadHandlesErrorsAndCleansUpTempFiles() async throws {
        struct ParseFailure: Error {}

        let host = "more-model-test-\(UUID().uuidString.lowercased()).invalid"
        defer { MoreModelStubURLProtocol.unregister(host: host) }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MoreModelStubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let requestCount = LockedBox(0)
        let hangingStarted = AsyncGate<Void>()
        let hangingStopped = AsyncGate<Void>()

        MoreModelStubURLProtocol.register(host: host) { request, protocolClient in
            requestCount.set(requestCount.get() + 1)
            switch request.url?.path {
            case "/ok.usdz":
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                protocolClient.finish(response: response, data: Data("fake-usdz".utf8))
            case "/not-found.usdz":
                let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
                protocolClient.finish(response: response, data: Data("Not Found".utf8))
            case "/server-error.usdz":
                let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)!
                protocolClient.finish(response: response, data: Data("Server Error".utf8))
            case "/non-http.usdz":
                let response = URLResponse(url: request.url!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil)
                protocolClient.finish(response: response, data: Data("nope".utf8))
            case "/hanging.usdz":
                protocolClient.onStop {
                    hangingStopped.resume(returning: ())
                }
                hangingStarted.resume(returning: ())
            default:
                let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: "HTTP/1.1", headerFields: nil)!
                protocolClient.finish(response: response, data: Data())
            }
        }

        let tempDir = FileManager.default.temporaryDirectory
        func snapshotUSDZFiles() -> Set<String> {
            Set(
                (try? FileManager.default.contentsOfDirectory(atPath: tempDir.path))?
                    .filter { $0.hasSuffix(".usdz") } ?? []
            )
        }
        let usdzFilesBefore = snapshotUSDZFiles()

        // 1. Successful load executes move + parse off the main thread and deletes temp .usdz file afterward.
        let parseOnMain = LockedBox<Bool?>(nil)
        let parsedURL = LockedBox<URL?>(nil)
        let parsedFileExisted = LockedBox(false)
        let okURL = URL(string: "https://\(host)/ok.usdz")!

        let scene = try await Model.load(from: okURL, session: session) { url in
            parseOnMain.set(Self.isMainThreadNow())
            parsedURL.set(url)
            parsedFileExisted.set(FileManager.default.fileExists(atPath: url.path))
            let built = SCNScene()
            let node = SCNNode()
            node.name = "loaded-off-main"
            built.rootNode.addChildNode(node)
            return built
        }
        XCTAssertTrue(Self.isMainThreadNow(), "Caller resumes on @MainActor")
        XCTAssertEqual(parseOnMain.get(), false, "Model.load must execute file move and USDZ parsing off the main thread")
        XCTAssertTrue(parsedFileExisted.get(), "Moved .usdz temp file must exist during parse")
        let movedURL = try XCTUnwrap(parsedURL.get())
        XCTAssertEqual(movedURL.pathExtension, "usdz")
        XCTAssertFalse(FileManager.default.fileExists(atPath: movedURL.path), "Model.load must remove temp .usdz file after success")
        XCTAssertNotNil(scene.rootNode.childNode(withName: "loaded-off-main", recursively: true))

        // 2. Parse failure cleans up the moved .usdz temp file (custom parser and real SCNScene on corrupt bytes).
        let failedURL = LockedBox<URL?>(nil)
        do {
            _ = try await Model.load(from: okURL, session: session) { url in
                failedURL.set(url)
                XCTAssertFalse(Self.isMainThreadNow())
                XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
                throw ParseFailure()
            }
            XCTFail("Expected ParseFailure")
        } catch is ParseFailure {
            let url = try XCTUnwrap(failedURL.get())
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "Model.load must remove temp .usdz file when parsing throws")
        }

        // 3. Non-2xx and non-HTTP responses reject with URLError.badServerResponse without invoking parse.
        let rejectedParseCalls = LockedBox(0)
        for path in ["/not-found.usdz", "/server-error.usdz", "/non-http.usdz"] {
            let url = URL(string: "https://\(host)\(path)")!
            do {
                _ = try await Model.load(from: url, session: session) { _ in
                    rejectedParseCalls.set(rejectedParseCalls.get() + 1)
                    return SCNScene()
                }
                XCTFail("Expected URLError.badServerResponse for \(path)")
            } catch let error as URLError {
                XCTAssertEqual(error.code, .badServerResponse, "Wrong URLError code for \(path)")
            }
        }
        XCTAssertEqual(rejectedParseCalls.get(), 0, "Non-2xx/non-HTTP responses must not invoke USDZ parser")

        // 4. Pre-cancelled task throws CancellationError before touching network or parser.
        let requestsBeforeCancel = requestCount.get()
        let cancelledParseCalls = LockedBox(0)
        let preCancelGate = AsyncGate<Void>()
        let preCancelled = Task { () throws -> Void in
            try? await preCancelGate.wait()
            _ = try await Model.load(from: okURL, session: session) { _ in
                cancelledParseCalls.set(cancelledParseCalls.get() + 1)
                return SCNScene()
            }
        }
        await preCancelGate.waitUntilStarted()
        preCancelled.cancel()
        await preCancelGate.waitUntilCancelled()
        preCancelGate.resume(returning: ())
        do {
            try await preCancelled.value
            XCTFail("Expected CancellationError for pre-cancelled Model.load")
        } catch is CancellationError {
            // Expected before download starts.
        }
        XCTAssertEqual(requestCount.get(), requestsBeforeCancel, "Pre-cancelled Model.load must not start a network download")
        XCTAssertEqual(cancelledParseCalls.get(), 0, "Cancelled Model.load must not parse USDZ")

        // 5. Cancelling an in-flight download aborts without invoking parse and cleans up temp files.
        let hangingURL = URL(string: "https://\(host)/hanging.usdz")!
        let inFlightTask = Task { () throws -> Void in
            _ = try await Model.load(from: hangingURL, session: session) { _ in
                cancelledParseCalls.set(cancelledParseCalls.get() + 1)
                return SCNScene()
            }
        }
        try await hangingStarted.wait()
        inFlightTask.cancel()
        try await hangingStopped.wait()
        do {
            try await inFlightTask.value
            XCTFail("Expected cancellation error for in-flight Model.load")
        } catch is CancellationError {
            // Expected.
        } catch let error as URLError where error.code == .cancelled {
            // Expected.
        }
        XCTAssertEqual(cancelledParseCalls.get(), 0, "Cancelled in-flight Model.load must not parse USDZ")

        // 6. Cancellation arriving just as download completes skips parsing and removes downloaded temp file.
        let raceHost = "more-model-race-\(UUID().uuidString.lowercased()).invalid"
        defer { MoreModelStubURLProtocol.unregister(host: raceHost) }
        let raceTaskBox = LockedBox<Task<Void, Error>?>(nil)
        let raceReady = AsyncGate<Void>()
        let raceParseCalls = LockedBox(0)
        MoreModelStubURLProtocol.register(host: raceHost) { request, protocolClient in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            Task {
                try? await raceReady.wait()
                raceTaskBox.get()?.cancel()
                protocolClient.finish(response: response, data: Data("race-usdz".utf8))
            }
        }
        let raceURL = URL(string: "https://\(raceHost)/race.usdz")!
        let raceTask = Task { () throws -> Void in
            _ = try await Model.load(from: raceURL, session: session) { _ in
                raceParseCalls.set(raceParseCalls.get() + 1)
                return SCNScene()
            }
        }
        raceTaskBox.set(raceTask)
        raceReady.resume(returning: ())
        do {
            try await raceTask.value
            XCTFail("Expected cancellation error when cancelled at download completion")
        } catch is CancellationError {
            // Expected from post-download Task.checkCancellation().
        } catch let error as URLError where error.code == .cancelled {
            // Expected when URLSession observes cancellation first.
        }
        XCTAssertEqual(raceParseCalls.get(), 0, "Post-download cancelled Model.load must not parse USDZ")

        XCTAssertEqual(
            snapshotUSDZFiles().subtracting(usdzFilesBefore),
            [],
            "Model.load must not leak temporary .usdz files across success, error, or cancellation"
        )
    }

    // MARK: - Signature

    func testSignatureStrokesSeparatesConsecutiveStrokesAndIgnoresNonFinitePoints() {
        var strokes = Signature.Strokes()

        strokes.add(CGPoint(x: 10, y: 20))
        strokes.add(CGPoint(x: 30, y: 40))
        strokes.add(CGPoint(x: Double.nan, y: 50))
        strokes.add(CGPoint(x: 60, y: Double.infinity))
        strokes.end()

        // Starting a second stroke after end() must begin a new line even without translation == .zero.
        strokes.add(CGPoint(x: 100, y: 120))
        strokes.add(CGPoint(x: 140, y: 160))
        strokes.end()

        XCTAssertEqual(strokes.lines, [
            [CGPoint(x: 10, y: 20), CGPoint(x: 30, y: 40)],
            [CGPoint(x: 100, y: 120), CGPoint(x: 140, y: 160)],
        ])
        XCTAssertFalse(strokes.drawing)
        XCTAssertEqual(Signature.svg(strokes.lines), "M10 20 L30 40 M100 120 L140 160")
    }

    func testSignatureStrokesEndOnCancelledDragSeparatesNextStroke() {
        var strokes = Signature.Strokes()

        strokes.add(CGPoint(x: 5, y: 10))
        strokes.add(CGPoint(x: 15, y: 25))
        XCTAssertTrue(strokes.drawing)

        // Gesture cancellation resets activeDrag and invokes strokes.end() without calling onEnded.
        strokes.end()
        XCTAssertFalse(strokes.drawing)
        // A redundant end() call (e.g., onEnded followed by activeDrag reset) is idempotent.
        strokes.end()
        XCTAssertFalse(strokes.drawing)

        strokes.add(CGPoint(x: 80, y: 90))
        strokes.end()

        XCTAssertEqual(strokes.lines, [
            [CGPoint(x: 5, y: 10), CGPoint(x: 15, y: 25)],
            [CGPoint(x: 80, y: 90)],
        ])
        XCTAssertEqual(Signature.svg(strokes.lines), "M5 10 L15 25 M80 90")
    }

    func testSignatureSVGFiltersEmptyLinesAndNonFiniteCoordinates() {
        XCTAssertEqual(Signature.svg([]), "")
        XCTAssertEqual(Signature.svg([[], []]), "")
        XCTAssertEqual(
            Signature.svg([
                [],
                [CGPoint(x: 1.9, y: 2.1)],
                [],
                [CGPoint(x: 5, y: 6), CGPoint(x: Double.nan, y: 7), CGPoint(x: 1e20, y: 8), CGPoint(x: 9, y: 10)],
                [CGPoint(x: Double.infinity, y: -Double.infinity)],
            ]),
            "M1 2 M5 6 L9 10"
        )
    }

    // MARK: - Reorder

    func testReorderPendingFallsBackOnMismatchAndProtectsSecondDragFromStaleTimer() {
        let given = ["a", "b", "c"]
        var pending = Reorder.Pending()

        XCTAssertEqual(pending.displayed(given: given), given)

        let first = pending.move(given: given, from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(first.order, ["c", "a", "b"])
        XCTAssertEqual(pending.displayed(given: given), ["c", "a", "b"])

        // Mismatched counts, elements, or duplicate multiplicities must fall back to given.
        XCTAssertEqual(pending.displayed(given: ["a", "b"]), ["a", "b"])
        XCTAssertEqual(pending.displayed(given: ["a", "b", "d"]), ["a", "b", "d"])
        var mismatched = Reorder.Pending(order: ["a", "b"])
        XCTAssertEqual(mismatched.displayed(given: ["a", "b", "a"]), ["a", "b", "a"])
        mismatched = Reorder.Pending(order: ["a", "a", "b"])
        XCTAssertEqual(mismatched.displayed(given: ["a", "b", "b"]), ["a", "b", "b"])

        // A second drag within 1s must not be wiped when the first drag's timer fires.
        let second = pending.move(given: given, from: IndexSet(integer: 0), to: 2)
        XCTAssertEqual(second.order, ["a", "c", "b"])
        pending.expire(first.generation)
        XCTAssertEqual(pending.order, ["a", "c", "b"])
        XCTAssertEqual(pending.displayed(given: given), ["a", "c", "b"])

        pending.expire(second.generation)
        XCTAssertTrue(pending.order.isEmpty)
        XCTAssertEqual(pending.displayed(given: given), given)

        // External sync invalidates earlier pending timers.
        let third = pending.move(given: given, from: IndexSet(integer: 0), to: 3)
        pending.sync()
        XCTAssertTrue(pending.order.isEmpty)
        let fourth = pending.move(given: given, from: IndexSet(integer: 1), to: 0)
        pending.expire(third.generation)
        XCTAssertEqual(pending.order, fourth.order)
    }

    @MainActor
    func testReorderControllerCancelsPreviousExpiryOnSecondMoveSyncCancelAndDeinit() {
        let given = ["a", "b", "c"]
        let scheduler = ManualReorderScheduler()
        let controller = Reorder.Controller(schedule: scheduler.schedule)

        // First move schedules an expiry callback.
        let firstOrder = controller.move(given: given, from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(firstOrder, ["c", "a", "b"])
        XCTAssertEqual(controller.displayed(given: given), ["c", "a", "b"])
        XCTAssertEqual(scheduler.entries.count, 1)
        XCTAssertEqual(scheduler.entries[0].delay, 1)
        XCTAssertFalse(scheduler.entries[0].cancelled)

        // Second move cancels the first expiry work item and guards against stale firing.
        let secondOrder = controller.move(given: given, from: IndexSet(integer: 0), to: 2)
        XCTAssertEqual(secondOrder, ["a", "c", "b"])
        XCTAssertEqual(scheduler.entries.count, 2)
        XCTAssertTrue(scheduler.entries[0].cancelled, "Second move must cancel the previous expiry timer")
        XCTAssertFalse(scheduler.entries[1].cancelled)

        scheduler.entries[0].action()
        XCTAssertEqual(controller.displayed(given: given), ["a", "c", "b"], "Stale first expiry callback must not clear the second move")

        scheduler.entries[1].action()
        XCTAssertTrue(controller.pending.order.isEmpty)
        XCTAssertEqual(controller.displayed(given: given), given)

        // External given sync cancels an active expiry timer and clears pending state.
        _ = controller.move(given: given, from: IndexSet(integer: 0), to: 3)
        XCTAssertEqual(scheduler.entries.count, 3)
        XCTAssertFalse(scheduler.entries[2].cancelled)
        controller.sync()
        XCTAssertTrue(scheduler.entries[2].cancelled, "Syncing given must cancel the active expiry timer")
        XCTAssertTrue(controller.pending.order.isEmpty)

        // Disappear/cancel cancels an active expiry timer and ignores stale callbacks.
        let fourthOrder = controller.move(given: given, from: IndexSet(integer: 1), to: 0)
        XCTAssertEqual(scheduler.entries.count, 4)
        scheduler.entries[2].action()
        XCTAssertEqual(controller.displayed(given: given), fourthOrder)

        controller.cancel()
        XCTAssertTrue(scheduler.entries[3].cancelled, "Disappear/cancel must cancel the active expiry timer")
        XCTAssertTrue(controller.pending.order.isEmpty)
        scheduler.entries[3].action()
        XCTAssertTrue(controller.pending.order.isEmpty)

        // Deallocation cancels any lingering expiry timer.
        var scoped: Reorder.Controller? = Reorder.Controller(schedule: scheduler.schedule)
        _ = scoped?.move(given: given, from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(scheduler.entries.count, 5)
        XCTAssertFalse(scheduler.entries[4].cancelled)
        scoped = nil
        XCTAssertTrue(scheduler.entries[4].cancelled, "Deinit must cancel any pending expiry timer")
        scheduler.entries[4].action()
    }

    @MainActor
    func testReorderControllerRowVisibilityCancelsOnlyWhenLastVisibleRowDisappears() {
        let given = ["a", "b", "c"]
        let scheduler = ManualReorderScheduler()
        let controller = Reorder.Controller(schedule: scheduler.schedule)

        controller.rowAppeared("a")
        controller.rowAppeared("b")
        // Duplicate appear callback is idempotent.
        controller.rowAppeared("a")

        _ = controller.move(given: given, from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(controller.displayed(given: given), ["c", "a", "b"])
        XCTAssertFalse(scheduler.entries[0].cancelled)

        // Scrolling one row offscreen must NOT cancel the optimistic reorder.
        controller.rowDisappeared("a")
        XCTAssertFalse(scheduler.entries[0].cancelled, "Single row scrolling offscreen must not cancel pending reorder")
        XCTAssertEqual(controller.displayed(given: given), ["c", "a", "b"])

        // Duplicate/unknown rowDisappeared must be ignored while another row remains visible.
        controller.rowDisappeared("a")
        controller.rowDisappeared("unknown")
        XCTAssertFalse(scheduler.entries[0].cancelled)
        XCTAssertEqual(controller.displayed(given: given), ["c", "a", "b"])

        // When the last visible row disappears (screen/tab disappear), pending reorder is cancelled.
        controller.rowDisappeared("b")
        XCTAssertTrue(scheduler.entries[0].cancelled, "Last visible row disappearing must cancel expiry timer")
        XCTAssertTrue(controller.pending.order.isEmpty)
        XCTAssertEqual(controller.displayed(given: given), given)

        // sync(given:) prunes removed row IDs from visibleRows even if SwiftUI omits onDisappear.
        controller.rowAppeared("a")
        controller.rowAppeared("b")
        controller.rowAppeared("c")
        controller.sync(given: ["a", "b"])
        _ = controller.move(given: ["a", "b"], from: IndexSet(integer: 1), to: 0)
        controller.rowDisappeared("a")
        XCTAssertFalse(scheduler.entries[1].cancelled)
        controller.rowDisappeared("b")
        XCTAssertTrue(scheduler.entries[1].cancelled, "Pruned removed row must not keep visibleRows non-empty")
        // Late onDisappear for already-pruned row is a harmless no-op.
        controller.rowDisappeared("c")
        XCTAssertTrue(controller.pending.order.isEmpty)
    }

    @MainActor
    func testReorderControllerMainQueueScheduleFiresAndCancelsOnMainActor() async {
        let firedGate = AsyncGate<Void>()
        var firedOnMain = false
        _ = Reorder.Controller.mainQueueSchedule(0) {
            firedOnMain = Thread.isMainThread
            firedGate.resume(returning: ())
        }
        try? await firedGate.wait()
        XCTAssertTrue(firedOnMain, "mainQueueSchedule action must execute on the main actor")

        var cancelledActionFired = false
        let stopImmediate = Reorder.Controller.mainQueueSchedule(0) {
            cancelledActionFired = true
        }
        stopImmediate()
        let stopLong = Reorder.Controller.mainQueueSchedule(60) {
            cancelledActionFired = true
        }
        stopLong()

        let barrier = AsyncGate<Void>()
        _ = Reorder.Controller.mainQueueSchedule(0) {
            barrier.resume(returning: ())
        }
        try? await barrier.wait()
        XCTAssertFalse(cancelledActionFired, "Cancelled mainQueueSchedule tasks must not invoke their actions")
    }

    // MARK: - Photo.Loader

    @MainActor
    func testPhotoLoaderCancelsSupersededLoadAndIgnoresOutOfOrderCompletion() async throws {
        let pngA = try makePNG(width: 240, height: 120)
        let pngB = try makePNG(width: 120, height: 240)
        let expectedA = try XCTUnwrap(Picture.small(pngA)).base64EncodedString()
        let expectedB = try XCTUnwrap(Picture.small(pngB)).base64EncodedString()
        XCTAssertNotEqual(expectedA, expectedB)

        let loader = Photo.Loader()
        let gateA = AsyncGate<Data?>()
        var delivered: [String] = []

        let taskA = loader.select({ try await gateA.wait() }, put: { delivered.append($0) })
        await gateA.waitUntilStarted()

        let taskB = loader.select({ pngB }, put: { delivered.append($0) })
        XCTAssertTrue(gateA.wasCancelled, "Selecting Photo B must cancel the in-flight Photo A load")

        await taskB?.value
        XCTAssertEqual(delivered, [expectedB])

        // Non-cooperative Photo A finishes after Photo B: must not overwrite Photo B.
        gateA.resume(returning: pngA)
        await taskA?.value
        XCTAssertEqual(delivered, [expectedB])
    }

    @MainActor
    func testPhotoLoaderNilSelectionCancelAndDeinitStopNonCooperativeDelivery() async throws {
        let png = try makePNG(width: 160, height: 120)
        var delivered: [String] = []

        // Nil selection cancels in-flight load.
        let loader = Photo.Loader()
        let nilGate = AsyncGate<Data?>()
        let nilTask = loader.select({ try await nilGate.wait() }, put: { delivered.append($0) })
        await nilGate.waitUntilStarted()

        XCTAssertNil(loader.select(nil, put: { delivered.append($0) }))
        XCTAssertTrue(nilGate.wasCancelled, "Nil selection must cancel the in-flight load")
        nilGate.resume(returning: png)
        await nilTask?.value
        XCTAssertTrue(delivered.isEmpty)

        // Cancel returns false when idle, and true only when pending or active work was cancelled.
        XCTAssertFalse(loader.cancel(), "Cancel must return false when loader is idle")

        // Disappear/cancel stops delivery even when the loader ignores cancellation.
        let cancelGate = AsyncGate<Data?>()
        let cancelTask = loader.select({ try await cancelGate.wait() }, put: { delivered.append($0) })
        await cancelGate.waitUntilStarted()

        XCTAssertTrue(loader.cancel(), "Cancel must return true when cancelling an active load")
        XCTAssertFalse(loader.cancel(), "Second cancel on already-cancelled loader must return false")
        XCTAssertTrue(cancelGate.wasCancelled, "Disappear/cancel must cancel the in-flight load")
        cancelGate.resume(returning: png)
        await cancelTask?.value
        XCTAssertTrue(delivered.isEmpty)

        // Completed load leaves loader idle so a subsequent disappear cancel returns false.
        let completedTask = loader.select({ png }, put: { delivered.append($0) })
        await completedTask?.value
        XCTAssertEqual(delivered.count, 1)
        XCTAssertFalse(loader.cancel(), "Cancel must return false after a load has already finished")
        delivered.removeAll()

        // Deinit cancels any in-flight load and prevents delivery.
        var scoped: Photo.Loader? = Photo.Loader()
        let deinitGate = AsyncGate<Data?>()
        let deinitTask = scoped?.select({ try await deinitGate.wait() }, put: { delivered.append($0) })
        await deinitGate.waitUntilStarted()

        scoped = nil
        XCTAssertTrue(deinitGate.wasCancelled, "Deinit must cancel the in-flight load")
        deinitGate.resume(returning: png)
        await deinitTask?.value
        XCTAssertTrue(delivered.isEmpty)
    }

    @MainActor
    func testPhotoLoaderSkipsPutForNilEmptyInvalidAndThrowingData() async throws {
        let validPNG = try makePNG(width: 80, height: 80)
        let expected = try XCTUnwrap(Picture.small(validPNG)).base64EncodedString()
        let loader = Photo.Loader()
        var delivered: [String] = []

        await loader.select({ nil }, put: { delivered.append($0) })?.value
        await loader.select({ Data() }, put: { delivered.append($0) })?.value
        await loader.select({ Data("not an image".utf8) }, put: { delivered.append($0) })?.value
        await loader.select({ throw Capabilities.Failure("load failed") }, put: { delivered.append($0) })?.value
        XCTAssertTrue(delivered.isEmpty)

        await loader.select({ validPNG }, put: { delivered.append($0) })?.value
        XCTAssertEqual(delivered, [expected])
    }

    @MainActor
    func testPhotoLoaderEncodesOffMainThreadAndDeliversOnMainActor() async throws {
        let validPNG = try makePNG(width: 160, height: 120)
        let expected = try XCTUnwrap(Picture.small(validPNG)).base64EncodedString()
        let encodedOnMain = LockedBox<Bool?>(nil)
        var putOnMain: Bool?
        var delivered: [String] = []

        let loader = Photo.Loader { data in
            encodedOnMain.set(Self.isMainThreadNow())
            return Photo.Loader.encodePhoto(data)
        }

        await loader.select({ validPNG }, put: { value in
            putOnMain = Self.isMainThreadNow()
            delivered.append(value)
        })?.value

        XCTAssertEqual(encodedOnMain.get(), false, "Photo thumbnailing and base64 encoding must run off the main thread")
        XCTAssertEqual(putOnMain, true, "Photo.Loader must deliver the encoded value on the main actor")
        XCTAssertEqual(delivered, [expected])
    }

    @MainActor
    func testPhotoLoaderCancelsSupersededCancelledAndDeallocatedWorkDuringEncoding() async throws {
        let pngA = try makePNG(width: 240, height: 120)
        let pngB = try makePNG(width: 120, height: 240)
        let expectedB = try XCTUnwrap(Picture.small(pngB)).base64EncodedString()
        var delivered: [String] = []

        // 1. Explicit cancel during off-main encoding cancels the encoding task and prevents delivery.
        let cancelGate = AsyncGate<Void>()
        let cancelEncodeOnMain = LockedBox<Bool?>(nil)
        let cancelledEncodeResult = LockedBox<String?>("unset")
        let cancelLoader = Photo.Loader { data in
            cancelEncodeOnMain.set(Self.isMainThreadNow())
            try? await cancelGate.wait()
            let result = Photo.Loader.encodePhoto(data)
            cancelledEncodeResult.set(result)
            return result
        }
        let cancelTask = cancelLoader.select({ pngA }, put: { delivered.append($0) })
        await cancelGate.waitUntilStarted()
        XCTAssertEqual(cancelEncodeOnMain.get(), false, "Encoding must run off the main thread")

        XCTAssertTrue(cancelLoader.cancel(), "Cancel must report active work while encoding is in flight")
        await cancelGate.waitUntilCancelled()
        XCTAssertTrue(cancelGate.wasCancelled, "Cancelling during encoding must cancel the background encode task")
        cancelGate.resume(returning: ())
        await cancelTask?.value
        XCTAssertNil(cancelledEncodeResult.get(), "Photo.Loader.encodePhoto must bail out when Task.isCancelled is true")
        XCTAssertTrue(delivered.isEmpty)

        // 2. Selecting a newer photo while encoding Photo A cancels Photo A and ignores non-cooperative completion.
        let encodeGateA = AsyncGate<Void>()
        let firstCall = LockedBox<Bool>(true)
        let supersedeLoader = Photo.Loader { data in
            let isFirst = firstCall.exchange(false)
            if isFirst {
                try? await encodeGateA.wait()
                return "stale-photo-a"
            }
            return Photo.Loader.encodePhoto(data)
        }
        let taskA = supersedeLoader.select({ pngA }, put: { delivered.append($0) })
        await encodeGateA.waitUntilStarted()

        let taskB = supersedeLoader.select({ pngB }, put: { delivered.append($0) })
        await encodeGateA.waitUntilCancelled()
        XCTAssertTrue(encodeGateA.wasCancelled, "Selecting Photo B during Photo A encoding must cancel Photo A")
        await taskB?.value
        XCTAssertEqual(delivered, [expectedB])

        encodeGateA.resume(returning: ())
        await taskA?.value
        XCTAssertEqual(delivered, [expectedB], "Non-cooperative superseded encoding must not overwrite Photo B")
        delivered.removeAll()

        // 3. Deallocating Photo.Loader while encoding cancels the background task and prevents delivery.
        let deinitGate = AsyncGate<Void>()
        var scoped: Photo.Loader? = Photo.Loader { _ in
            try? await deinitGate.wait()
            return "stale-after-deinit"
        }
        let deinitTask = scoped?.select({ pngA }, put: { delivered.append($0) })
        await deinitGate.waitUntilStarted()

        scoped = nil
        await deinitGate.waitUntilCancelled()
        XCTAssertTrue(deinitGate.wasCancelled, "Deallocating Photo.Loader during encoding must cancel the background task")
        deinitGate.resume(returning: ())
        await deinitTask?.value
        XCTAssertTrue(delivered.isEmpty, "Deallocated Photo.Loader must never call put after encoding finishes")
    }

    // MARK: - AudioBar

    @MainActor
    func testAudioBarPlaybackGuardsNilCapabilitiesAndInvalidURLs() async {
        let server = URL(string: "https://example.invalid")!
        var playback = AudioBar.Playback()

        // Nil capabilities resets playing, bumps generation, and emits no command.
        XCTAssertNil(playback.tap(url: "/clips/intro.mp3", server: server, capabilities: nil))
        XCTAssertFalse(playback.playing)
        XCTAssertEqual(playback.generation, 1)

        // Capabilities present: invalid/empty/relative-without-server URLs return nil without calling audio.play.
        var recordedCalls: [(String, [String: String])] = []
        let capabilities = Capabilities(standard: false)
        capabilities.add("audio.play") { args in
            recordedCalls.append(("audio.play", args))
            return [:]
        }
        capabilities.add("audio.stop") { args in
            recordedCalls.append(("audio.stop", args))
            return [:]
        }

        XCTAssertNil(playback.tap(url: "", server: server, capabilities: capabilities))
        XCTAssertNil(playback.tap(url: "file:///etc/passwd", server: server, capabilities: capabilities))
        XCTAssertNil(playback.tap(url: "/clips/intro.mp3", server: nil, capabilities: capabilities))
        XCTAssertFalse(playback.playing)
        XCTAssertEqual(playback.generation, 4)
        XCTAssertTrue(recordedCalls.isEmpty)

        // Valid URL starts playback and runs audio.play, then second tap runs audio.stop.
        let playStep = try! XCTUnwrap(playback.tap(url: "/clips/intro.mp3", server: server, capabilities: capabilities))
        XCTAssertTrue(playback.playing)
        let started = await AudioBar.Playback.run(playStep.command)
        playback.finish(playStep.generation, playing: started)
        XCTAssertTrue(started)
        XCTAssertTrue(playback.playing)
        XCTAssertEqual(recordedCalls.count, 1)
        XCTAssertEqual(recordedCalls[0].0, "audio.play")
        XCTAssertEqual(recordedCalls[0].1["url"], "https://example.invalid/clips/intro.mp3")

        let stopStep = try! XCTUnwrap(playback.tap(url: "/clips/intro.mp3", server: server, capabilities: capabilities))
        XCTAssertFalse(playback.playing)
        let stopped = await AudioBar.Playback.run(stopStep.command)
        playback.finish(stopStep.generation, playing: stopped)
        XCTAssertFalse(stopped)
        XCTAssertFalse(playback.playing)
        XCTAssertEqual(recordedCalls.count, 2)
        XCTAssertEqual(recordedCalls[1].0, "audio.stop")

        // Failing audio.play resets playing to false when its generation finishes.
        capabilities.add("audio.play") { _ in throw Capabilities.Failure("broken") }
        let failStep = try! XCTUnwrap(playback.tap(url: "/clips/intro.mp3", server: server, capabilities: capabilities))
        XCTAssertTrue(playback.playing)
        let failed = await AudioBar.Playback.run(failStep.command)
        playback.finish(failStep.generation, playing: failed)
        XCTAssertFalse(failed)
        XCTAssertFalse(playback.playing)
    }

    @MainActor
    func testAudioBarPlaybackIgnoresStaleCompletionsAfterStopNilCapabilitiesOrInvalidURL() async throws {
        let server = URL(string: "https://example.invalid")!
        let capabilities = Capabilities(standard: false)
        capabilities.add("audio.play") { _ in [:] }
        capabilities.add("audio.stop") { _ in [:] }

        var playback = AudioBar.Playback()

        // 1. Out-of-order completion: user taps play, then taps stop before play's task finishes.
        let firstPlay = try XCTUnwrap(playback.tap(url: "/clips/a.mp3", server: server, capabilities: capabilities))
        let stopTap = try XCTUnwrap(playback.tap(url: "/clips/a.mp3", server: server, capabilities: capabilities))
        XCTAssertFalse(playback.playing)
        let stopResult = await AudioBar.Playback.run(stopTap.command)
        playback.finish(stopTap.generation, playing: stopResult)
        let stalePlayResult = await AudioBar.Playback.run(firstPlay.command)
        XCTAssertTrue(stalePlayResult)
        playback.finish(firstPlay.generation, playing: stalePlayResult)
        XCTAssertFalse(playback.playing, "Stale play completion must not overwrite newer stop state")

        // 2. Capabilities become nil while a play task is in-flight: tap must still bump generation.
        let secondPlay = try XCTUnwrap(playback.tap(url: "/clips/b.mp3", server: server, capabilities: capabilities))
        XCTAssertTrue(playback.playing)
        let beforeNilCapGeneration = playback.generation
        XCTAssertNil(playback.tap(url: "/clips/b.mp3", server: server, capabilities: nil))
        XCTAssertFalse(playback.playing)
        XCTAssertGreaterThan(playback.generation, beforeNilCapGeneration)
        playback.finish(secondPlay.generation, playing: true)
        XCTAssertFalse(playback.playing, "Stale play completion must not flip playing back to true after nil-capabilities tap")

        // 3. Invalid URL tap bumps generation and invalidates any earlier generation token.
        let staleGeneration = playback.generation
        XCTAssertNil(playback.tap(url: "file:///etc/passwd", server: server, capabilities: capabilities))
        XCTAssertFalse(playback.playing)
        XCTAssertGreaterThan(playback.generation, staleGeneration)
        playback.finish(staleGeneration, playing: true)
        XCTAssertFalse(playback.playing, "Stale completion must not flip playing back to true after invalid-URL tap")
    }

    @MainActor
    func testAudioBarRunnerRapidTapCancelsFirstTaskAndAppliesOnlyLatestCompletion() async {
        let server = URL(string: "https://example.invalid")!
        let capabilities = Capabilities(standard: false)
        let firstPlayGate = AsyncGate<Void>()
        let stopGate = AsyncGate<Void>()
        var playCalls = 0
        var stopCalls = 0

        capabilities.add("audio.play") { _ in
            playCalls += 1
            try await firstPlayGate.wait()
            return [:]
        }
        capabilities.add("audio.stop") { _ in
            stopCalls += 1
            try await stopGate.wait()
            return [:]
        }

        let runner = AudioBar.Runner()
        let playTask = runner.tap(url: "/clips/a.mp3", server: server, capabilities: capabilities)
        await firstPlayGate.waitUntilStarted()
        XCTAssertTrue(runner.playing)
        XCTAssertEqual(playCalls, 1)

        // Rapid second tap cancels the in-flight play task before running stop.
        let stopTask = runner.tap(url: "/clips/a.mp3", server: server, capabilities: capabilities)
        XCTAssertTrue(firstPlayGate.wasCancelled, "Rapid second tap must cancel the superseded play task")
        XCTAssertFalse(runner.playing)

        await stopGate.waitUntilStarted()
        stopGate.resume(returning: ())
        await stopTask?.value
        XCTAssertEqual(stopCalls, 1)
        XCTAssertFalse(runner.playing)

        // Non-cooperative first play finishes after stop: must not flip playing back to true.
        firstPlayGate.resume(returning: ())
        await playTask?.value
        XCTAssertFalse(runner.playing)

        // A tap that becomes invalid (e.g. nil capabilities) while a play task is in-flight also cancels it.
        let secondPlayGate = AsyncGate<Void>()
        capabilities.add("audio.play") { _ in
            try await secondPlayGate.wait()
            return [:]
        }
        let supersededTask = runner.tap(url: "/clips/b.mp3", server: server, capabilities: capabilities)
        await secondPlayGate.waitUntilStarted()
        XCTAssertTrue(runner.playing)

        XCTAssertNil(runner.tap(url: "/clips/b.mp3", server: server, capabilities: nil))
        XCTAssertTrue(secondPlayGate.wasCancelled, "Nil-capabilities tap must cancel the superseded play task")
        XCTAssertFalse(runner.playing)

        secondPlayGate.resume(returning: ())
        await supersededTask?.value
        XCTAssertFalse(runner.playing)
    }

    @MainActor
    func testAudioBarRunnerCommitsSuccessfulPlayStopAndRevertsOnFailingPlay() async {
        let server = URL(string: "https://example.invalid")!
        let capabilities = Capabilities(standard: false)
        var calls: [String] = []
        capabilities.add("audio.play") { _ in
            calls.append("play")
            return [:]
        }
        capabilities.add("audio.stop") { _ in
            calls.append("stop")
            return [:]
        }

        let runner = AudioBar.Runner()
        let playTask = runner.tap(url: "/clips/ok.mp3", server: server, capabilities: capabilities)
        XCTAssertTrue(runner.playing)
        await playTask?.value
        XCTAssertTrue(runner.playing, "Uncancelled succeeding audio.play must keep runner.playing true")

        let stopTask = runner.tap(url: "/clips/ok.mp3", server: server, capabilities: capabilities)
        XCTAssertFalse(runner.playing)
        await stopTask?.value
        XCTAssertFalse(runner.playing, "Uncancelled audio.stop must keep runner.playing false")
        XCTAssertEqual(calls, ["play", "stop"])

        // Uncancelled failing audio.play starts optimistic playing = true then flips back to false via playback.finish.
        let failingCapabilities = Capabilities(standard: false)
        failingCapabilities.add("audio.play") { _ in
            throw Capabilities.Failure("broken")
        }
        let failTask = runner.tap(url: "/clips/broken.mp3", server: server, capabilities: failingCapabilities)
        XCTAssertTrue(runner.playing, "tap must set playing optimistically before audio.play settles")
        await failTask?.value
        XCTAssertFalse(runner.playing, "Failing audio.play must flip runner.playing back to false via playback.finish")
    }

    @MainActor
    func testAudioBarRunnerCancelAndDeinitCancelInFlightTaskWithoutApplyingStaleState() async {
        let server = URL(string: "https://example.invalid")!
        let capabilities = Capabilities(standard: false)
        let playGate = AsyncGate<Void>()
        let stopGate = AsyncGate<Void>()
        var playCalls = 0
        var stopCalls = 0

        capabilities.add("audio.play") { _ in
            playCalls += 1
            try await playGate.wait()
            return [:]
        }
        capabilities.add("audio.stop") { _ in
            stopCalls += 1
            try await stopGate.wait()
            return [:]
        }

        // Cancel/disappear while play is in-flight cancels the task and reconciles playing back to false.
        let runner = AudioBar.Runner()
        let playTask = runner.tap(url: "/clips/a.mp3", server: server, capabilities: capabilities)
        await playGate.waitUntilStarted()
        XCTAssertTrue(runner.playing)
        XCTAssertEqual(playCalls, 1)

        runner.cancel()
        XCTAssertTrue(playGate.wasCancelled, "Disappear/cancel must cancel an in-flight play task")
        XCTAssertFalse(runner.playing, "Cancelling an in-flight play must reset playing back to false")
        playGate.resume(returning: ())
        await playTask?.value
        XCTAssertFalse(runner.playing, "Non-cooperative cancelled play must not flip playing back to true")

        // Subsequent tap starts playback again (sending audio.play), and cancel while idle leaves playing true.
        let instantCapabilities = Capabilities(standard: false)
        var instantPlayCalls = 0
        instantCapabilities.add("audio.play") { _ in
            instantPlayCalls += 1
            return [:]
        }
        instantCapabilities.add("audio.stop") { _ in
            stopCalls += 1
            try await stopGate.wait()
            return [:]
        }
        let resumedPlay = runner.tap(url: "/clips/a.mp3", server: server, capabilities: instantCapabilities)
        await resumedPlay?.value
        XCTAssertEqual(instantPlayCalls, 1)
        XCTAssertTrue(runner.playing)
        runner.cancel()
        XCTAssertTrue(runner.playing, "Disappear after play already settled must keep playing true")

        // Cancel/disappear while stop is queued or in-flight must NOT abort audio.stop.
        let stopTask = runner.tap(url: "/clips/a.mp3", server: server, capabilities: instantCapabilities)
        XCTAssertFalse(runner.playing)
        runner.cancel()
        await stopGate.waitUntilStarted()
        XCTAssertFalse(stopGate.wasCancelled, "Disappear/cancel must not abort a pending audio.stop")
        stopGate.resume(returning: ())
        await stopTask?.value
        XCTAssertEqual(stopCalls, 1)
        XCTAssertFalse(runner.playing)

        // Two synchronous taps cancel the first task before it even invokes audio.play.
        var queuedPlayCalls = 0
        var queuedStopCalls = 0
        let queuedCapabilities = Capabilities(standard: false)
        queuedCapabilities.add("audio.play") { _ in
            queuedPlayCalls += 1
            return [:]
        }
        queuedCapabilities.add("audio.stop") { _ in
            queuedStopCalls += 1
            return [:]
        }
        let queuedRunner = AudioBar.Runner()
        let firstQueued = queuedRunner.tap(url: "/clips/q.mp3", server: server, capabilities: queuedCapabilities)
        let secondQueued = queuedRunner.tap(url: "/clips/q.mp3", server: server, capabilities: queuedCapabilities)
        await firstQueued?.value
        await secondQueued?.value
        XCTAssertEqual(queuedPlayCalls, 0, "Superseded queued task must exit before invoking audio.play")
        XCTAssertEqual(queuedStopCalls, 1)
        XCTAssertFalse(queuedRunner.playing)

        // Deinit cancels any in-flight play capability task.
        let deinitGate = AsyncGate<Void>()
        let deinitCapabilities = Capabilities(standard: false)
        deinitCapabilities.add("audio.play") { _ in
            try await deinitGate.wait()
            return [:]
        }
        var scoped: AudioBar.Runner? = AudioBar.Runner()
        let deinitTask = scoped?.tap(url: "/clips/d.mp3", server: server, capabilities: deinitCapabilities)
        await deinitGate.waitUntilStarted()

        scoped = nil
        XCTAssertTrue(deinitGate.wasCancelled, "Deinit must cancel an in-flight audio capability task")
        deinitGate.resume(returning: ())
        await deinitTask?.value

        // Deinit must NOT cancel a queued audio.stop task (e.g. view pops right after tapping Stop).
        var queuedDeinitStopCalls = 0
        let queuedDeinitStopGate = AsyncGate<Void>()
        let queuedDeinitStopCapabilities = Capabilities(standard: false)
        queuedDeinitStopCapabilities.add("audio.play") { _ in [:] }
        queuedDeinitStopCapabilities.add("audio.stop") { _ in
            queuedDeinitStopCalls += 1
            try await queuedDeinitStopGate.wait()
            return [:]
        }
        var queuedStopRunner: AudioBar.Runner? = AudioBar.Runner()
        let initialPlay = queuedStopRunner?.tap(url: "/clips/s1.mp3", server: server, capabilities: queuedDeinitStopCapabilities)
        await initialPlay?.value
        XCTAssertEqual(queuedStopRunner?.playing, true)

        let queuedStopTask = queuedStopRunner?.tap(url: "/clips/s1.mp3", server: server, capabilities: queuedDeinitStopCapabilities)
        queuedStopRunner?.cancel()
        queuedStopRunner = nil
        await queuedDeinitStopGate.waitUntilStarted()
        XCTAssertFalse(queuedDeinitStopGate.wasCancelled, "Deinit while audio.stop is queued must not cancel audio.stop")
        queuedDeinitStopGate.resume(returning: ())
        await queuedStopTask?.value
        XCTAssertEqual(queuedDeinitStopCalls, 1)

        // Deinit must NOT cancel an already in-flight audio.stop task either.
        var inFlightDeinitStopCalls = 0
        let inFlightDeinitStopGate = AsyncGate<Void>()
        let inFlightDeinitStopCapabilities = Capabilities(standard: false)
        inFlightDeinitStopCapabilities.add("audio.play") { _ in [:] }
        inFlightDeinitStopCapabilities.add("audio.stop") { _ in
            inFlightDeinitStopCalls += 1
            try await inFlightDeinitStopGate.wait()
            return [:]
        }
        var inFlightStopRunner: AudioBar.Runner? = AudioBar.Runner()
        let initialPlay2 = inFlightStopRunner?.tap(url: "/clips/s2.mp3", server: server, capabilities: inFlightDeinitStopCapabilities)
        await initialPlay2?.value
        let inFlightStopTask = inFlightStopRunner?.tap(url: "/clips/s2.mp3", server: server, capabilities: inFlightDeinitStopCapabilities)
        await inFlightDeinitStopGate.waitUntilStarted()
        inFlightStopRunner?.cancel()
        inFlightStopRunner = nil
        XCTAssertFalse(inFlightDeinitStopGate.wasCancelled, "Deinit while audio.stop is in-flight must not cancel audio.stop")
        inFlightDeinitStopGate.resume(returning: ())
        await inFlightStopTask?.value
        XCTAssertEqual(inFlightDeinitStopCalls, 1)
    }

    // MARK: - Rating, Skeleton & Gradient Helpers

    @MainActor
    func testRatingSkeletonAndGradientHelpers() {
        XCTAssertEqual(MoreElementView.amount(""), 0)
        XCTAssertEqual(MoreElementView.amount("   \t\n "), 0)
        XCTAssertEqual(MoreElementView.amount("120"), 120)
        XCTAssertEqual(MoreElementView.amount(" 120 "), 120)
        XCTAssertEqual(MoreElementView.amount("\t42.5\n"), 42.5)
        XCTAssertEqual(MoreElementView.amount(" -12 "), -12)
        XCTAssertEqual(MoreElementView.amount(" nan "), 0)
        XCTAssertEqual(MoreElementView.amount(" inf "), 0)
        XCTAssertEqual(MoreElementView.amount(" -inf "), 0)
        XCTAssertEqual(MoreElementView.amount(" 1e999 "), 0)
        XCTAssertEqual(MoreElementView.amount("abc"), 0)

        XCTAssertEqual(MoreElementView.clampedRating(""), 0)
        XCTAssertEqual(MoreElementView.clampedRating("abc"), 0)
        XCTAssertEqual(MoreElementView.clampedRating("-3"), 0)
        XCTAssertEqual(MoreElementView.clampedRating("3"), 3)
        XCTAssertEqual(MoreElementView.clampedRating(" 4 "), 4)
        XCTAssertEqual(MoreElementView.clampedRating("\t2\n"), 2)
        XCTAssertEqual(MoreElementView.clampedRating("99"), 5)

        XCTAssertEqual(MoreElementView.adjustedRating("", increment: true), 1)
        XCTAssertEqual(MoreElementView.adjustedRating("", increment: false), 1)
        XCTAssertEqual(MoreElementView.adjustedRating("3", increment: true), 4)
        XCTAssertEqual(MoreElementView.adjustedRating("3", increment: false), 2)
        XCTAssertEqual(MoreElementView.adjustedRating(" 4 ", increment: true), 5)
        XCTAssertEqual(MoreElementView.adjustedRating(" 4 ", increment: false), 3)
        XCTAssertEqual(MoreElementView.adjustedRating("5", increment: true), 5)
        XCTAssertEqual(MoreElementView.adjustedRating("99", increment: false), 4)

        XCTAssertEqual(MoreElementView.skeletonLines(""), 1)
        XCTAssertEqual(MoreElementView.skeletonLines("0"), 1)
        XCTAssertEqual(MoreElementView.skeletonLines("-5"), 1)
        XCTAssertEqual(MoreElementView.skeletonLines("nan"), 1)
        XCTAssertEqual(MoreElementView.skeletonLines("inf"), 1)
        XCTAssertEqual(MoreElementView.skeletonLines("4"), 4)
        XCTAssertEqual(MoreElementView.skeletonLines(" 5 "), 5)
        XCTAssertEqual(MoreElementView.skeletonLines("\t7\n"), 7)
        XCTAssertEqual(MoreElementView.skeletonLines(" 50 "), 20)
        XCTAssertEqual(MoreElementView.skeletonLines("50"), 20)

        XCTAssertEqual(MoreElementView.gradientColors("", theme: .system).count, 1)
        XCTAssertEqual(MoreElementView.gradientColors("   \t ", theme: .system).count, 1)
        XCTAssertEqual(MoreElementView.gradientColors("red   blue\n#00FF00", theme: .system).count, 3)
    }

    // MARK: - MoreElementView Rendering

    @MainActor
    func testMoreElementViewRendersAllKindsAndEdgeCasesSafely() {
        let host = makeHost(server: URL(string: "https://example.com"))
        let route = Route("more")

        let nodes: [Node] = [
            node("secure", text: "Password", props: ["name": "pw"]),
            node("editor", text: "Notes", props: ["name": "notes", "height": "nan"]),
            node("editor", text: "Padded", props: ["name": "padded", "height": " 120 "]),
            node("editor", text: "Tall", props: ["name": "tall", "height": "-20"]),
            node("search", text: "Search", props: ["name": "q", "value": "mail"]),
            node("context", children: [
                node("content", children: [node("text", text: "Hold me")]),
                node("menu", children: [node("button", text: "Delete", action: "del")]),
            ]),
            node("confirm", text: "Delete", action: "del", props: ["title": "Sure?", "yes": "Yes", "note": "Cannot undo", "role": "destructive"]),
            node("confirm", text: "Quiet Delete", action: "del", props: ["title": "Sure?", "yes": "Yes", "suppress": "skip_delete", "suppress_label": "Don't ask again"]),
            node("alert", text: "Erase", action: "erase", props: ["title": "Erase all?", "yes": "Erase", "note": "Cannot be undone", "role": "destructive", "cancel": "Keep"]),
            node("alert", text: "Reset", action: "reset", props: ["title": "Reset?", "yes": "Reset", "suppress": "skip_reset"]),
            node("popover", text: "Info", props: ["image": "info.circle"], children: [node("text", text: "Details")]),
            node("popover", text: "Plain", children: [node("text", text: "Details")]),
            node("full-screen", text: "Cover", props: ["image": "photo", "close": "Done"], children: [node("text", text: "Cover body")]),
            node("full-screen", text: "Linked", params: ["id": "1"], props: ["link": "compose", "presented": "cover_open"]),
            node("inspector", props: ["presented": "inspecting"], children: [
                node("text", text: "Main"),
                node("inspector-content", children: [node("text", text: "Inspector panel")]),
            ]),
            node("inspector-content", children: [node("text", text: "Standalone panel")]),
            node("canvas", props: ["width": "80", "height": "40"], children: [
                node("canvas-rect", props: ["x": "2", "y": "2", "width": "20", "height": "12", "fill": "tint", "corner": "3"]),
                node("canvas-oval", props: ["x": "26", "y": "2", "width": "14", "height": "14", "stroke": "blue", "line_width": "1.5"]),
                node("canvas-line", props: ["from_x": "2", "from_y": "28", "to_x": "70", "to_y": "28", "color": "muted", "line_width": "1"]),
                node("canvas-path", text: "M 46 4 L 66 4 L 56 20 Z", props: ["fill": "red"]),
            ]),
            node("path", text: "M 0 0 L 20 20 Q 30 0 40 20 Z", props: ["fill": "tint", "stroke": "ink", "line_width": "1.5", "width": "40", "height": "20"]),
            node("path", text: "invalid"),
            node("empty", text: "Nothing here", props: ["image": "inbox", "note": "All caught up"], children: [node("button", text: "Reload", action: "reload")]),
            node("group", text: "Summary", children: [node("text", text: "Body")]),
            node("labeled", text: "Status", props: ["value": "Open"]),
            node("labeled", text: "Custom", children: [node("text", text: "Child")]),
            node("web-link", text: "Docs", props: ["url": "https://example.com/docs"]),
            node("web-link", text: "Bad", props: ["url": "javascript:alert(1)"]),
            node("layers", props: ["align": "topLeading"], children: [node("text", text: "Back"), node("text", text: "Front")]),
            node("shape", props: ["style": "circle", "color": "red", "width": "24", "height": "24"]),
            node("shape", props: ["style": "capsule", "color": "blue", "width": "nan", "height": "-5"]),
            node("shape", props: ["style": "ellipse", "color": "green"]),
            node("shape", props: ["style": "rounded", "color": "#112233"]),
            node("shape", props: ["style": "container", "color": "tint", "width": "48", "height": "48"]),
            node("shape", props: ["style": "concentric", "color": "green", "width": "48", "height": "48"]),
            node("shape", props: ["style": "rectangle"]),
            node("gradient", props: ["colors": "", "style": "linear", "height": "40"]),
            node("gradient", props: ["colors": "red blue", "style": "radial", "height": "40"]),
            node("gradient", props: ["colors": "mint teal", "style": "elliptical", "height": "40"]),
            node("gradient", props: ["colors": "orange purple", "style": "angular", "height": "nan"]),
            node("mesh", props: ["colors": "red orange yellow blue", "columns": "2", "rows": "2", "height": "40"]),
            node("mesh", props: ["colors": "red blue", "columns": "1", "rows": "0", "smooth": "false", "height": "40"]),
            node("clock"),
            node("countdown", props: ["value": "2099-01-01T00:00:00Z"]),
            node("countdown", props: ["value": "2000-01-01T00:00:00Z"]),
            node("countdown", props: ["value": "not-a-date"]),
            node("table", props: ["head": "true"], children: [
                node("line", children: [node("text", text: "Col A"), node("text", text: "Col B")]),
                node("line", children: [node("text", text: "1"), node("text", text: "2")]),
            ]),
            node("days", text: "Dates", props: ["name": "days", "value": "2026-11-28,2026-11-29"]),
            node("paste", props: ["name": "clip"]),
            node("reorder", action: "sort", children: [
                node("text", id: "1", text: "First"),
                node("text", id: "2", text: "Second"),
            ]),
            node("split", children: [
                node("primary", children: [node("text", text: "Left")]),
                node("secondary", children: [node("text", text: "Right")]),
            ]),
            node("split-navigation", props: ["visibility": "all"], children: [
                node("split-sidebar", children: [node("text", text: "Sidebar")]),
                node("split-content", children: [node("text", text: "Middle")]),
                node("split-detail", children: [node("text", text: "Detail")]),
            ]),
            node("split-navigation", children: [
                node("split-sidebar", children: [node("text", text: "Two Sidebar")]),
                node("split-detail", children: [node("text", text: "Two Detail")]),
            ]),
            node("split-navigation"),
            node("split-sidebar", children: [node("text", text: "Standalone Sidebar")]),
            node("split-content", children: [node("text", text: "Standalone Content")]),
            node("split-detail", children: [node("text", text: "Standalone Detail")]),
            node("fit", children: [node("text", text: "Long version"), node("text", text: "Short")]),
            node("fit", props: ["axis": "horizontal"], children: [node("text", text: "Long across"), node("text", text: "Short across")]),
            node("controls", children: [node("button", text: "One", action: "a"), node("button", text: "Two", action: "b")]),
            node("form", children: [node("text", text: "Setting")]),
            node("photo", text: "Choose", props: ["name": "pic"]),
            node("code", text: "https://example.com", props: ["width": "80"]),
            node("code", text: "", props: ["width": "nan"]),
            node("audio", text: "Play", props: ["url": "/clip.mp3"]),
            node("rating", text: "Score", props: ["name": "rate", "value": "99"]),
            node("rating", text: "", props: ["name": "rate2", "value": "bad"]),
            node("avatar", text: "Ada Lovelace", props: ["url": "", "width": "48"]),
            node("avatar", text: "   ", props: ["url": "file:///etc/hosts", "width": "inf"]),
            node("chip", text: "Selected", action: "pick", props: ["selected": "true"]),
            node("chip", text: "Plain", action: "pick"),
            node("banner", text: "Heads up", props: ["image": "info.circle", "color": "orange"]),
            node("skeleton", props: ["lines": "nan"]),
            node("skeleton", props: ["lines": "30"]),
            node("signature", props: ["name": "sig", "height": "120"]),
            node("copy", text: "Copy", props: ["value": "secret"]),
            node("glass", children: [node("text", text: "Pane")]),
            node("edit"),
            node("rename"),
            node("outline", children: [
                node("outline-branch", id: "mail", text: "Mailboxes", props: ["image": "tray"], children: [
                    node("outline-branch", id: "inbox", text: "Inbox", props: ["image": "inbox"]),
                    node("outline-branch", id: "folders", text: "Folders", children: [
                        node("outline-branch", id: "work", text: "Work"),
                    ]),
                    node("text", text: "Direct Leaf"),
                ]),
                node("outline-branch", text: "Archive"),
            ]),
            node("outline"),
            node("outline-branch", text: "Standalone Leaf"),
            node("outline-branch", text: "Standalone Icon Leaf", props: ["image": "folder"]),
            node("section-actions", children: [node("button", text: "Clear", action: "clear")]),
            node("content-toolbar", children: [node("button", text: "Filter", action: "filter")]),
            node("toolbar-overflow-menu", children: [node("button", text: "Export", action: "export")]),
            node("safe-area-bar", props: ["edge": "bottom", "alignment": "center", "spacing": "8"], children: [
                node("text", text: "Summary"),
                node("button", text: "Go", action: "go"),
            ]),
            node("safe-area-bar", props: ["edge": "trailing", "alignment": "top"], children: [
                node("text", text: "Rail"),
                node("text", text: "Item"),
            ]),
            node("safe-area-bar", props: ["edge": "top"], children: [node("text", text: "Single")]),
            node("tab-sidebar-header", children: [node("text", text: "Workspace")]),
            node("tab-sidebar-footer", children: [node("text", text: "Status"), node("text", text: "Online")]),
            node("tab-sidebar-bottom-bar", children: [node("button", text: "Settings", action: "settings")]),
            node("tab-bottom-accessory", children: [node("text", text: "Playing"), node("button", text: "Pause", action: "pause")]),
            node("tab-bar", children: [node("button", text: "Menu", action: "menu")]),
            node("phase-animator", props: ["phases": "idle; pulse", "duration": "0.4", "animation": "spring"], children: [node("text", text: "Pulse")]),
            node("keyframe-animator", props: ["keyframes": "0.15 spring scale=1.2; 0.2 linear scale=1", "repeating": "true"], children: [node("text", text: "Keyframed")]),
            node("accessibility-children", children: [
                node("text", text: "Visual"),
                node("accessibility-content", children: [node("button", text: "Action", action: "act")]),
            ]),
            node("accessibility-representation", children: [
                node("text", text: "Meter"),
                node("accessibility-content", children: [node("progress", text: "Load", props: ["value": "0.5", "total": "1"])]),
            ]),
            node("accessibility-content", children: [node("text", text: "Standalone A11y")]),
            node("unknown-more"),
        ]

        let coveredKinds = Set(nodes.map(\.kind))
        XCTAssertTrue(MoreElementView.kinds.isSubset(of: coveredKinds), "Missing kinds: \(MoreElementView.kinds.subtracting(coveredKinds))")

        for item in nodes {
            let view = MoreElementView(node: item, route: route, host: host).frame(width: 240, height: 120)
            let renderer = ImageRenderer(content: view)
            XCTAssertNotNil(renderer.cgImage, "Failed to render more-element kind '\(item.kind)' (\(item.text))")
        }

        func shapePixels(style: String) -> Data? {
            let item = node("shape", props: ["style": style, "color": "blue", "width": "64", "height": "64"])
            let view = MoreElementView(node: item, route: route, host: host)
                .containerShape(Circle())
            return ImageRenderer(content: view).cgImage?.dataProvider?.data as Data?
        }

        let rectPixels = shapePixels(style: "rectangle")
        let containerPixels = shapePixels(style: "container")
        let concentricPixels = shapePixels(style: "concentric")
        XCTAssertNotNil(rectPixels)
        XCTAssertNotNil(containerPixels)
        XCTAssertNotNil(concentricPixels)
        XCTAssertNotEqual(rectPixels, containerPixels)
    }

    // MARK: - AlertButton & MeshSpec

    func testAlertButtonResolvesRoleAndCancelLabel() {
        XCTAssertEqual(AlertButton.cancelLabel(""), "Cancel")
        XCTAssertEqual(AlertButton.cancelLabel("Keep"), "Keep")
        XCTAssertEqual(AlertButton.role("destructive"), .destructive)
        XCTAssertNil(AlertButton.role(""))
        XCTAssertNil(AlertButton.role("cancel"))
    }

    @MainActor
    func testMeshSpecValidatesDimensionsClampsUpperBoundAndNormalizesColors() throws {
        let theme = Theme.system

        let twoByTwo = try XCTUnwrap(MeshSpec.parse(columns: "2", rows: "2", palette: MoreElementView.gradientColors("red blue", theme: theme), smooth: "", fallback: theme.tint))
        XCTAssertEqual(twoByTwo.columns, 2)
        XCTAssertEqual(twoByTwo.rows, 2)
        XCTAssertEqual(twoByTwo.points, [
            SIMD2<Float>(0, 0), SIMD2<Float>(1, 0),
            SIMD2<Float>(0, 1), SIMD2<Float>(1, 1),
        ])
        XCTAssertEqual(twoByTwo.colors, [.red, .blue, .red, .blue])
        XCTAssertTrue(twoByTwo.smooth)

        let threeByTwo = try XCTUnwrap(MeshSpec.parse(columns: " 3 ", rows: " 2 ", palette: MoreElementView.gradientColors("red orange yellow green blue purple pink", theme: theme), smooth: "false", fallback: theme.tint))
        XCTAssertEqual(threeByTwo.columns, 3)
        XCTAssertEqual(threeByTwo.rows, 2)
        XCTAssertEqual(threeByTwo.points.count, 6)
        XCTAssertEqual(threeByTwo.points[1], SIMD2<Float>(0.5, 0))
        XCTAssertEqual(threeByTwo.colors, [.red, .orange, .yellow, .green, .blue, .purple])
        XCTAssertFalse(threeByTwo.smooth)

        let emptyColors = try XCTUnwrap(MeshSpec.parse(columns: "2", rows: "2", palette: [], smooth: "true", fallback: theme.tint))
        XCTAssertEqual(emptyColors.colors, [theme.tint, theme.tint, theme.tint, theme.tint])

        let clamped = try XCTUnwrap(MeshSpec.parse(columns: "99", rows: "40", palette: [.red], smooth: "true", fallback: theme.tint))
        XCTAssertEqual(clamped.columns, MeshSpec.maxDimension)
        XCTAssertEqual(clamped.rows, MeshSpec.maxDimension)
        XCTAssertEqual(clamped.points.count, MeshSpec.maxDimension * MeshSpec.maxDimension)
        XCTAssertEqual(clamped.colors.count, MeshSpec.maxDimension * MeshSpec.maxDimension)

        for (cols, rows) in [("1", "2"), ("2", "1"), ("0", "2"), ("-2", "2"), ("abc", "2"), ("", "2"), ("2", "")] {
            XCTAssertNil(MeshSpec.parse(columns: cols, rows: rows, palette: [.red, .blue], smooth: "true", fallback: theme.tint), "Expected nil for \(cols)x\(rows)")
        }
    }

    // MARK: - OutlineEntry & OutlineGroup

    func testOutlineEntryBuildsRecursiveTreeWithNilChildrenForLeavesAndUniqueIDs() throws {
        XCTAssertEqual(OutlineEntry.build([]), [])

        let tree = OutlineEntry.build([
            node("outline-branch", id: "root", text: "Root", children: [
                node("outline-branch", id: "leaf", text: "Leaf A"),
                node("outline-branch", id: "leaf", text: "Leaf B"),
                node("outline-branch", id: "leaf#1", text: "Explicit Hash Leaf"),
                node("outline-branch", text: "Nested", children: [
                    node("outline-branch", text: "Deep"),
                ]),
                node("text", text: "Plain child", children: [
                    node("text", text: "Ignored by outline keypath"),
                ]),
            ]),
            node("outline-branch", id: "root", text: "Duplicate Root"),
            node("outline-branch", id: "root/leaf", text: "Slash Top-Level Leaf"),
            node("outline-branch", text: "Unnamed Leaf"),
            node("outline-branch", id: "#3", text: "Explicit Position-Shaped ID"),
        ])

        XCTAssertEqual(tree.map(\.id), [
            OutlineEntry.PathID(steps: [.init(key: .id("root"), occurrence: 0)]),
            OutlineEntry.PathID(steps: [.init(key: .id("root"), occurrence: 1)]),
            OutlineEntry.PathID(steps: [.init(key: .id("root/leaf"), occurrence: 0)]),
            OutlineEntry.PathID(steps: [.init(key: .position(3), occurrence: 0)]),
            OutlineEntry.PathID(steps: [.init(key: .id("#3"), occurrence: 0)]),
        ])
        XCTAssertNil(tree[1].children, "Empty outline-branch must have nil children so OutlineGroup draws a leaf")
        XCTAssertNil(tree[2].children)
        XCTAssertNil(tree[3].children)
        XCTAssertNil(tree[4].children)

        let firstChildren = try XCTUnwrap(tree[0].children)
        XCTAssertEqual(firstChildren.map(\.id), [
            OutlineEntry.PathID(steps: [.init(key: .id("root"), occurrence: 0), .init(key: .id("leaf"), occurrence: 0)]),
            OutlineEntry.PathID(steps: [.init(key: .id("root"), occurrence: 0), .init(key: .id("leaf"), occurrence: 1)]),
            OutlineEntry.PathID(steps: [.init(key: .id("root"), occurrence: 0), .init(key: .id("leaf#1"), occurrence: 0)]),
            OutlineEntry.PathID(steps: [.init(key: .id("root"), occurrence: 0), .init(key: .position(3), occurrence: 0)]),
            OutlineEntry.PathID(steps: [.init(key: .id("root"), occurrence: 0), .init(key: .position(4), occurrence: 0)]),
        ])
        XCTAssertNil(firstChildren[0].children)
        XCTAssertNil(firstChildren[1].children)
        XCTAssertNil(firstChildren[2].children)
        XCTAssertNil(firstChildren[4].children, "Non-outline-branch nodes must remain leaves in OutlineGroup")

        let deepChildren = try XCTUnwrap(firstChildren[3].children)
        XCTAssertEqual(deepChildren.map(\.id), [
            OutlineEntry.PathID(steps: [.init(key: .id("root"), occurrence: 0), .init(key: .position(3), occurrence: 0), .init(key: .position(0), occurrence: 0)]),
        ])
        XCTAssertNil(deepChildren[0].children)

        // All IDs across the flattened tree are unique even with '/', '#1', duplicates, and unnamed siblings.
        func collect(_ entries: [OutlineEntry]) -> [OutlineEntry.PathID] {
            entries.flatMap { [$0.id] + ($0.children.map(collect) ?? []) }
        }
        let allIDs = collect(tree)
        XCTAssertEqual(Set(allIDs).count, allIDs.count)
    }

    #if os(macOS)
    @MainActor
    func testOutlineGroupRendersStandaloneAndInsideListInWindow() {
        let host = makeHost()
        let route = Route("outline")
        let outlineNode = node("outline", children: [
            node("outline-branch", id: "boxes", text: "Mailboxes", props: ["image": "tray"], children: [
                node("outline-branch", id: "inbox", text: "Inbox", props: ["image": "inbox", "with": "color tint"]),
                node("outline-branch", id: "folders", text: "Folders", children: [
                    node("outline-branch", id: "work", text: "Work"),
                ]),
            ]),
            node("outline-branch", id: "archive", text: "Archive", props: ["image": "archive"]),
        ])

        let (standaloneWindow, standaloneHosting) = hostInWindow(
            MoreElementView(node: outlineNode, route: route, host: host),
            width: 260,
            height: 200,
            fixedHeight: true
        )
        defer { standaloneWindow.orderOut(nil) }
        XCTAssertGreaterThan(standaloneHosting.fittingSize.height, 0)

        let listNode = node("list", children: [outlineNode])
        let (listWindow, listHosting) = hostInWindow(
            NodeView(node: listNode, route: route, host: host),
            width: 260,
            height: 200,
            fixedHeight: true
        )
        defer { listWindow.orderOut(nil) }
        XCTAssertGreaterThan(listHosting.fittingSize.height, 0)
    }

    @MainActor
    func testSplitNavigationAndDialogSuppressionHostSafelyInWindow() {
        let host = makeHost()
        let route = Route("split")
        host.locals.of(route).declare("skip_delete true")

        let split3 = node("split-navigation", props: ["visibility": "all"], children: [
            node("split-sidebar", props: ["with": "navigation-split-view-column-width - 180 -"], children: [node("text", text: "Sidebar")]),
            node("split-content", children: [node("text", text: "Middle")]),
            node("split-detail", children: [
                node("alert", text: "Erase", action: "erase", props: ["title": "Erase?", "yes": "Erase", "suppress": "skip_delete", "suppress_label": "Don't ask again"]),
                node("confirm", text: "Delete", action: "delete", props: ["title": "Delete?", "yes": "Delete", "suppress": "skip_delete"]),
            ]),
        ])

        let (window, hosting) = hostInWindow(
            MoreElementView(node: split3, route: route, host: host),
            width: 640,
            height: 320,
            fixedHeight: true
        )
        defer { window.orderOut(nil) }
        XCTAssertGreaterThan(hosting.fittingSize.width, 0)

        let split2 = node("split-navigation", props: ["visibility": "double"], children: [
            node("split-sidebar", children: [node("text", text: "Sidebar")]),
            node("split-detail", children: [node("text", text: "Detail")]),
        ])
        let (window2, hosting2) = hostInWindow(
            MoreElementView(node: split2, route: route, host: host),
            width: 480,
            height: 280,
            fixedHeight: true
        )
        defer { window2.orderOut(nil) }
        XCTAssertGreaterThan(hosting2.fittingSize.width, 0)
    }
    #endif

    // MARK: - SplitNavigation & DialogSuppression Helpers

    @MainActor
    func testSplitNavigationAndDialogSuppressionHelpers() {
        XCTAssertEqual(SplitNavigation.visibility(""), .automatic)
        XCTAssertEqual(SplitNavigation.visibility("automatic"), .automatic)
        XCTAssertEqual(SplitNavigation.visibility("all"), .all)
        XCTAssertEqual(SplitNavigation.visibility("  double  "), .doubleColumn)
        XCTAssertEqual(SplitNavigation.visibility("doubleColumn"), .doubleColumn)
        XCTAssertEqual(SplitNavigation.visibility("detail"), .detailOnly)
        XCTAssertEqual(SplitNavigation.visibility("detailOnly"), .detailOnly)
        XCTAssertEqual(SplitNavigation.visibility("unknown"), .automatic)

        let twoCol = node("split-navigation", children: [
            node("split-sidebar", children: [node("text", text: "Side")]),
            node("split-detail", children: [node("text", text: "Detail")]),
        ])
        let threeCol = node("split-navigation", children: [
            node("split-sidebar", children: [node("text", text: "Side")]),
            node("split-content", children: [node("text", text: "Middle")]),
            node("split-detail", children: [node("text", text: "Detail")]),
        ])
        XCTAssertFalse(SplitNavigation.hasContentColumn(twoCol))
        XCTAssertTrue(SplitNavigation.hasContentColumn(threeCol))

        XCTAssertEqual(DialogSuppression.key("skip_delete"), "skip_delete")
        XCTAssertEqual(DialogSuppression.key("  skip_delete  "), "skip_delete")
        XCTAssertNil(DialogSuppression.key(""))
        XCTAssertNil(DialogSuppression.key("  \n "))
        XCTAssertEqual(DialogSuppression.label("Don't ask again"), "Don't ask again")
        XCTAssertNil(DialogSuppression.label(""))
        XCTAssertNil(DialogSuppression.label("   "))

        let host = makeHost()
        let route = Route("alerts")
        let unsuppressed = node("alert", text: "Erase", action: "erase", props: ["title": "Erase?", "yes": "Erase"])
        let suppressible = node("alert", text: "Erase", action: "erase", props: ["title": "Erase?", "yes": "Erase", "suppress": "skip_erase"])
        XCTAssertFalse(DialogSuppression.isSuppressed(unsuppressed, on: route, host: host))
        XCTAssertFalse(DialogSuppression.isSuppressed(suppressible, on: route, host: host))

        host.write("true", to: "skip_erase", on: route, moving: false)
        XCTAssertFalse(DialogSuppression.isSuppressed(unsuppressed, on: route, host: host))
        XCTAssertTrue(DialogSuppression.isSuppressed(suppressible, on: route, host: host))

        host.write("false", to: "skip_erase", on: route, moving: false)
        XCTAssertFalse(DialogSuppression.isSuppressed(suppressible, on: route, host: host))

        // F5: single full-bleed column child stays unwrapped; multiple or non-full-bleed children wrap in VStack.
        XCTAssertFalse(SplitNavigation.shouldUnwrapColumnChildren([]))
        for fullBleedKind in ["list", "scroll", "form", "empty", "navigation", "split", "split-navigation", "swift", "web"] {
            XCTAssertTrue(SplitNavigation.shouldUnwrapColumnChildren([node(fullBleedKind)]), "Single \(fullBleedKind) should remain unwrapped")
        }
        XCTAssertFalse(SplitNavigation.shouldUnwrapColumnChildren([node("text", text: "Single")]))
        XCTAssertFalse(SplitNavigation.shouldUnwrapColumnChildren([node("text", text: "One"), node("text", text: "Two")]))
        XCTAssertFalse(SplitNavigation.shouldUnwrapColumnChildren([node("list"), node("text", text: "Footer")]))
    }

    #if os(macOS)
    private final class SplitScreenEngine: Engine {
        private let base = FakeEngine()
        private let lock = NSLock()
        private var screens: [String: String] = [:]

        var calls: [String] {
            get { base.calls }
            set { base.calls = newValue }
        }

        func serve(_ screen: String, json: String) {
            lock.withLock { screens[screen] = json }
        }

        func boot(database: String) -> Bool { base.boot(database: database) }
        func open(database: String) -> Bool { base.open(database: database) }
        func notice() -> String { base.notice() }
        func error() -> String { base.error() }
        func onExchange(_ answer: @escaping (String) -> String) { base.onExchange(answer) }

        func call(_ entry: String, _ input: String) -> String? {
            let fallback = base.call(entry, input)
            guard entry == "render",
                  let object = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any],
                  let screen = object["screen"] as? String,
                  let custom = lock.withLock({ screens[screen] }) else {
                return fallback
            }
            return custom
        }
    }

    private struct SplitOpensProbe: View {
        @Environment(\.opens) private var opens
        let capture: (Opens) -> Void

        var body: some View {
            Color.clear
                .frame(width: 10, height: 10)
                .onAppear { capture(opens) }
                .task { capture(opens) }
        }
    }

    private struct SplitDismissProbe: View {
        @Environment(\.dismiss) private var dismiss
        let capture: (@escaping @MainActor () -> Void) -> Void

        var body: some View {
            Color.clear
                .frame(width: 10, height: 10)
                .onAppear { capture { dismiss() } }
        }
    }

    private static func jsonNode(
        _ kind: String,
        text: String = "",
        props: [String: String] = [:],
        _ children: [String] = []
    ) -> String {
        let encodedProps = String(decoding: (try? JSONSerialization.data(withJSONObject: props, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
        let quoted = [kind, text].map {
            String(decoding: (try? JSONSerialization.data(withJSONObject: [$0])) ?? Data(), as: UTF8.self).dropFirst().dropLast()
        }
        return "{\"kind\":\(quoted[0]),\"id\":\"\",\"text\":\(quoted[1]),\"action\":\"\",\"params\":{},\"args\":{},\"props\":\(encodedProps),\"children\":[\(children.joined(separator: ","))]}"
    }

    private static func splitScreenJSON(
        sidebarProbe: String? = nil,
        contentProbe: String? = nil,
        detailProbe: String? = nil
    ) -> String {
        let sidebarChild = sidebarProbe.map { [jsonNode("swift", text: $0)] } ?? [jsonNode("text", text: "Sidebar")]
        let detailChild = detailProbe.map { [jsonNode("swift", text: $0)] } ?? [jsonNode("text", text: "Detail")]
        var columns = [jsonNode("split-sidebar", sidebarChild)]
        if let contentProbe {
            columns.append(jsonNode("split-content", [jsonNode("swift", text: contentProbe)]))
        }
        columns.append(jsonNode("split-detail", detailChild))
        return jsonNode("screen", [
            jsonNode("split-navigation", props: ["visibility": "all"], columns),
        ])
    }

    @MainActor
    private func makeSplitHost(engine: SplitScreenEngine, views: Screens = Screens(), root: Route = Route("home")) -> AppHost {
        AppHost(
            engine: engine,
            root: root,
            views: views,
            store: { route in AppHost.Store(database: "/tmp/\(route.screen).sqlite3", endpoint: "http://example.test/\(route.screen)") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
    }

    @MainActor
    private func pump(_ host: AppHost, rounds: Int = 6) {
        for _ in 0..<rounds {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            host.settle()
        }
    }

    @MainActor
    func testSplitNavigationPushesPopAndDisappearTrackVisitedRoutesAndOpenActions() throws {
        let engine = SplitScreenEngine()
        engine.serve("home", json: Self.splitScreenJSON(sidebarProbe: "SidebarProbe", detailProbe: "DetailProbe"))
        engine.serve("thread", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Thread"], [Self.jsonNode("swift", text: "DismissProbe")]),
        ]))
        engine.serve("other", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Other"], [Self.jsonNode("text", text: "Plain")]),
        ]))

        var sidebarOpens: Opens?
        var detailOpens: Opens?
        var dismissDestination: (@MainActor () -> Void)?
        var views = Screens()
        views.register("SidebarProbe") { _, _ in SplitOpensProbe { sidebarOpens = $0 } }
        views.register("DetailProbe") { _, _ in SplitOpensProbe { detailOpens = $0 } }
        views.register("DismissProbe") { _, _ in SplitDismissProbe { dismissDestination = $0 } }

        let host = makeSplitHost(engine: engine, views: views)
        host.start()
        host.settle()

        let (window, _) = hostInWindow(AppView(host: host), width: 640, height: 420, fixedHeight: true)
        defer { window.orderOut(nil) }
        pump(host)

        let pushedFromDetail = Route("thread", ["id": "1"])
        let detail = try XCTUnwrap(detailOpens, "detail column should expose overridden Opens")
        engine.calls = []
        try XCTUnwrap(detail.push)(pushedFromDetail)
        pump(host)

        XCTAssertNotNil(host.screens[pushedFromDetail], "pushing from detail must register and draw the route")
        XCTAssertTrue(engine.calls.contains("action thread id=1 open"), "pushing must invoke open: \(engine.calls)")
        XCTAssertEqual([], host.path, "SplitNavigation push must stay inside its managed column stack")

        // Sheet opening continues to work through preserved outer Opens.
        let compose = Route("compose")
        try XCTUnwrap(detail.sheet)(compose)
        pump(host)
        XCTAssertEqual(compose, host.sheet)
        host.sheet = nil
        pump(host)

        // Popping via dismiss clears the visited route from AppHost.
        let pop = try XCTUnwrap(dismissDestination, "pushed destination should mount DismissProbe")
        pop()
        pump(host, rounds: 8)
        XCTAssertNil(host.screens[pushedFromDetail], "popping from SplitNavigation must evict visited route")

        // Pushing from sidebar also opens and registers in the detail stack, then clears on disappear.
        let pushedFromSidebar = Route("thread", ["id": "2"])
        let sidebar = try XCTUnwrap(sidebarOpens, "sidebar column should expose overridden Opens")
        engine.calls = []
        try XCTUnwrap(sidebar.push)(pushedFromSidebar)
        pump(host)
        XCTAssertNotNil(host.screens[pushedFromSidebar])
        XCTAssertTrue(engine.calls.contains("action thread id=2 open"), "sidebar push must invoke open: \(engine.calls)")

        host.replace(with: Route("other"))
        pump(host, rounds: 8)
        engine.calls = []
        host.perform("ping", on: host.root)
        pump(host)
        XCTAssertNil(host.screens[pushedFromSidebar], "replacing root split-navigation must clear visited routes on disappear")
        XCTAssertFalse(engine.calls.contains("render thread id=2"), "evicted split route must stop rendering: \(engine.calls)")
    }

    @MainActor
    func testRootSplitNavigationAbsorbsDeepLinksAndInitialHostPath() throws {
        let engine = SplitScreenEngine()
        engine.serve("home", json: Self.splitScreenJSON(detailProbe: "DetailProbe"))

        var views = Screens()
        views.register("DetailProbe") { _, _ in Text("Detail") }

        // Initial non-empty host.path is absorbed on mount.
        let initialHost = makeSplitHost(engine: engine, views: views)
        initialHost.start()
        initialHost.settle()

        let initialLink = Route("thread", ["id": "42"])
        initialHost.go(to: initialLink)
        XCTAssertEqual([initialLink], initialHost.path)

        let (initialWindow, _) = hostInWindow(AppView(host: initialHost), width: 640, height: 420, fixedHeight: true)
        defer { initialWindow.orderOut(nil) }
        pump(initialHost)

        XCTAssertEqual([], initialHost.path, "root split-navigation must absorb initial host.path")
        XCTAssertNotNil(initialHost.screens[initialLink], "absorbed initial deep link must stay drawn")

        // Subsequent deep link while mounted absorbs host.path and fires open with from=link once.
        let liveLink = Route("thread", ["id": "99"])
        engine.calls = []
        initialHost.go(to: liveLink)
        pump(initialHost)

        XCTAssertEqual([], initialHost.path)
        XCTAssertNotNil(initialHost.screens[liveLink])
        XCTAssertNil(initialHost.screens[initialLink], "replacing detail path with deep link evicts previous route")
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action thread id=99 open") }, ["action thread id=99 open from=link"])
    }

    @MainActor
    func testSplitTokensAndDestinationTrackerManageLifecycleAndPreserveOuterReplace() {
        let engine = SplitScreenEngine()
        let host = makeSplitHost(engine: engine)
        host.start()
        host.settle()

        let tokens = SplitTokens()
        let first = Route("thread", ["id": "10"])
        let second = Route("thread", ["id": "11"])
        let tracker = tokens.tracker(for: "split-sidebar")
        let instance = UUID()

        engine.calls = []
        tracker.enter(instance, route: first, on: host)
        host.settle()
        XCTAssertNotNil(host.screens[first])
        XCTAssertTrue(engine.calls.contains("action thread id=10 open"), "\(engine.calls)")

        engine.calls = []
        tracker.replace(instance, with: second, on: host)
        host.settle()
        XCTAssertNil(host.screens[first])
        XCTAssertNotNil(host.screens[second])
        XCTAssertTrue(engine.calls.contains("action thread id=11 open"), "\(engine.calls)")

        tracker.leave(instance, on: host)
        host.settle()
        XCTAssertNil(host.screens[second])

        // Re-entering with opening: false restores host.screens without re-firing open.
        engine.calls = []
        tracker.enter(instance, route: second, on: host, opening: false)
        host.settle()
        XCTAssertNotNil(host.screens[second])
        XCTAssertFalse(engine.calls.contains("action thread id=11 open"), "\(engine.calls)")

        tracker.leave(instance, on: host)
        host.settle()
        XCTAssertNil(host.screens[second])

        // Live SplitColumnDestination re-appearing after onDisappear (e.g. tab switch)
        // restores host.screens without re-firing perform("open").
        final class TabDriver: ObservableObject {
            @Published var route: Route
            @Published var tab = 0

            init(route: Route) { self.route = route }
        }
        struct TabbedDestinationHost: View {
            @ObservedObject var driver: TabDriver
            let host: AppHost
            let tracker: SplitTokens.DestinationTracker

            var body: some View {
                TabView(selection: $driver.tab) {
                    SplitColumnDestination(route: driver.route, host: host, tracker: tracker)
                        .tabItem { Text("One") }
                        .tag(0)
                    Text("Other")
                        .tabItem { Text("Two") }
                        .tag(1)
                }
            }
        }
        let reenterRoute = Route("thread", ["id": "13"])
        let reenterTracker = tokens.tracker(for: "split-reenter")
        let driver = TabDriver(route: reenterRoute)
        engine.calls = []
        let (reenterWindow, _) = hostInWindow(
            TabbedDestinationHost(driver: driver, host: host, tracker: reenterTracker),
            width: 320,
            height: 200,
            fixedHeight: true
        )
        defer { reenterWindow.orderOut(nil) }
        pump(host)
        XCTAssertEqual(reenterTracker.routes, [reenterRoute])
        XCTAssertNotNil(host.screens[reenterRoute])
        XCTAssertEqual(engine.calls.filter { $0 == "action thread id=13 open" }.count, 1)

        // Switch away (triggers onDisappear) then switch back (triggers onAppear on the same destination).
        engine.calls = []
        driver.tab = 1
        pump(host)
        XCTAssertEqual(reenterTracker.routes, [], "switching away must trigger onDisappear")
        driver.tab = 0
        pump(host)
        XCTAssertEqual(reenterTracker.routes, [reenterRoute])
        XCTAssertNotNil(host.screens[reenterRoute])
        XCTAssertEqual(engine.calls.filter { $0 == "action thread id=13 open" }.count, 0, "\(engine.calls)")

        // Changing route on the same mounted destination still opens the new route once.
        let changedRoute = Route("thread", ["id": "14"])
        engine.calls = []
        driver.route = changedRoute
        pump(host)
        XCTAssertNotNil(host.screens[changedRoute])
        XCTAssertEqual(engine.calls.filter { $0 == "action thread id=14 open" }.count, 1, "\(engine.calls)")

        // Removing a column clears its tracked destinations.
        let contentRoute = Route("thread", ["id": "12"])
        let contentTracker = tokens.tracker(for: "split-content")
        contentTracker.enter(UUID(), route: contentRoute, on: host)
        host.settle()
        XCTAssertNotNil(host.screens[contentRoute])

        tokens.clearColumn("split-content", from: host)
        host.settle()
        XCTAssertNil(host.screens[contentRoute])

        // Preserves outer Opens.sheet and Opens.replace (e.g., inside a sheet).
        var replaced: Route?
        var sheeted: Route?
        var captured: Opens?
        var views = Screens()
        views.register("Probe") { _, _ in SplitOpensProbe { captured = $0 } }
        let sheetHost = makeSplitHost(engine: engine, views: views)
        sheetHost.start()
        sheetHost.settle()

        let splitNode = node("split-navigation", props: ["visibility": "all"], children: [
            node("split-sidebar", children: [node("swift", text: "Probe")]),
            node("split-detail", children: [node("text", text: "Detail")]),
        ])
        let (window, _) = hostInWindow(
            SplitNavigation(node: splitNode, route: sheetHost.root, host: sheetHost)
                .environment(\.opens, Opens(push: { _ in }, sheet: { sheeted = $0 }, replace: { replaced = $0 })),
            width: 520,
            height: 320,
            fixedHeight: true
        )
        defer { window.orderOut(nil) }
        pump(sheetHost)

        let target = Route("compose")
        captured?.sheet?(target)
        captured?.replace?(target)
        XCTAssertEqual(sheeted, target)
        XCTAssertEqual(replaced, target)
    }

    @MainActor
    func testSplitNavigationColumnOpensReplaceSwapsDetailTopInPlaceAndRespectsOuterCanReplace() throws {
        let engine = SplitScreenEngine()
        engine.serve("home", json: Self.splitScreenJSON(sidebarProbe: "SidebarProbe", detailProbe: "DetailProbe"))

        var detailOpens: Opens?
        var views = Screens()
        views.register("SidebarProbe") { _, _ in Text("Sidebar") }
        views.register("DetailProbe") { _, _ in SplitOpensProbe { detailOpens = $0 } }

        let host = makeSplitHost(engine: engine, views: views)
        host.start()
        host.settle()

        // 1. Inside root AppView (outer canReplace == false when host.path is empty):
        //    empty detailPath reports canReplace == false and replace is a no-op.
        let (window, _) = hostInWindow(AppView(host: host), width: 640, height: 420, fixedHeight: true)
        defer { window.orderOut(nil) }
        pump(host)

        let opens = try XCTUnwrap(detailOpens, "SplitNavigation detail column must expose Opens")
        let canReplace = try XCTUnwrap(opens.canReplace, "SplitNavigation must expose canReplace")
        let replace = try XCTUnwrap(opens.replace, "SplitNavigation must expose replace")

        XCTAssertFalse(canReplace(), "empty detailPath with non-replaceable outer Opens must report canReplace == false")
        let ignored = Route("thread", ["id": "0"])
        engine.calls = []
        replace(ignored)
        pump(host)
        XCTAssertNil(host.screens[ignored], "replace on empty detailPath without replaceable outer must not push or open")
        XCTAssertEqual(engine.calls.filter { $0.contains(" open") }, [])

        // Push onto detailPath, then replace top in place: swaps detailPath top, evicts old, draws new, fires open once.
        let thread1 = Route("thread", ["id": "1"])
        let thread2 = Route("thread", ["id": "2"])
        let thread3 = Route("thread", ["id": "3"])
        try XCTUnwrap(opens.push)(thread1)
        pump(host)
        try XCTUnwrap(opens.push)(thread2)
        pump(host)
        XCTAssertTrue(canReplace())

        engine.calls = []
        replace(thread3)
        pump(host)
        XCTAssertEqual([], host.path, "SplitNavigation detail replace must stay inside detailPath")
        XCTAssertNotNil(host.screens[thread1], "lower detailPath route must stay tracked")
        XCTAssertNil(host.screens[thread2], "replaced detailPath top route must be evicted")
        XCTAssertNotNil(host.screens[thread3], "replacement detailPath route must be registered and drawn")
        XCTAssertEqual(engine.calls.filter { $0 == "action thread id=3 open" }.count, 1, "\(engine.calls)")

        // Same-route replace is a no-op and does not re-fire open.
        engine.calls = []
        replace(thread3)
        pump(host)
        XCTAssertEqual(engine.calls.filter { $0.contains(" open") }, [], "\(engine.calls)")

        // 2. When outer Opens has replace with canReplace == false, empty detailPath does NOT delegate to outer replace.
        var outerReplaced: Route?
        var gatedOpens: Opens?
        var gatedViews = Screens()
        gatedViews.register("GatedProbe") { _, _ in SplitOpensProbe { gatedOpens = $0 } }
        let gatedHost = makeSplitHost(engine: engine, views: gatedViews)
        gatedHost.start()
        gatedHost.settle()

        let splitNode = node("split-navigation", props: ["visibility": "all"], children: [
            node("split-sidebar", children: [node("swift", text: "GatedProbe")]),
            node("split-detail", children: [node("text", text: "Detail")]),
        ])
        let (gatedWindow, _) = hostInWindow(
            SplitNavigation(node: splitNode, route: gatedHost.root, host: gatedHost)
                .environment(\.opens, Opens(
                    push: { _ in },
                    sheet: { _ in },
                    replace: { outerReplaced = $0 },
                    canReplace: { false }
                )),
            width: 520,
            height: 320,
            fixedHeight: true
        )
        defer { gatedWindow.orderOut(nil) }
        pump(gatedHost)

        let gated = try XCTUnwrap(gatedOpens)
        XCTAssertFalse(try XCTUnwrap(gated.canReplace)())
        gated.replace?(Route("compose"))
        XCTAssertNil(outerReplaced, "SplitNavigation must not invoke outerOpens.replace when outerOpens.canReplace() is false")

        // Once detailPath is non-empty, replacing swaps detailPath top without invoking outerOpens.replace.
        let detailFirst = Route("thread", ["id": "20"])
        let detailSecond = Route("thread", ["id": "21"])
        try XCTUnwrap(gated.push)(detailFirst)
        pump(gatedHost)
        XCTAssertTrue(try XCTUnwrap(gated.canReplace)())
        engine.calls = []
        gated.replace?(detailSecond)
        pump(gatedHost)
        XCTAssertNil(outerReplaced, "non-empty detailPath replace must stay local and not delegate to outer")
        XCTAssertNil(gatedHost.screens[detailFirst])
        XCTAssertNotNil(gatedHost.screens[detailSecond])
        XCTAssertEqual(engine.calls.filter { $0 == "action thread id=21 open" }.count, 1, "\(engine.calls)")
    }

    @MainActor
    func testSplitTokensClearsVisitedRoutesOnDeinitAndHostRebind() throws {
        let engineA = SplitScreenEngine()
        let engineB = SplitScreenEngine()
        let detailRoute = Route("thread", ["id": "31"])
        let sidebarRoute = Route("thread", ["id": "32"])

        let hostA = makeSplitHost(engine: engineA)
        hostA.start()
        hostA.settle()

        // 1. Deallocating SplitTokens without clear(from:) must evict detail and column routes on hostA.
        do {
            let scoped = SplitTokens()
            scoped.detail.record([detailRoute], on: hostA)
            scoped.tracker(for: "split-sidebar").enter(UUID(), route: sidebarRoute, on: hostA)
            hostA.settle()
            XCTAssertNotNil(hostA.screens[detailRoute])
            XCTAssertNotNil(hostA.screens[sidebarRoute])
        }
        hostA.settle()
        XCTAssertNil(hostA.screens[detailRoute], "SplitTokens.deinit must clear visited detail routes")
        XCTAssertNil(hostA.screens[sidebarRoute], "SplitTokens.deinit must clear visited column routes")

        // 2. Re-binding SplitTokens from hostA to hostB clears hostA and registers active routes on hostB.
        let hostB = makeSplitHost(engine: engineB)
        hostB.start()
        hostB.settle()

        let tokens = SplitTokens()
        tokens.detail.record([detailRoute], on: hostA)
        tokens.tracker(for: "split-sidebar").enter(UUID(), route: sidebarRoute, on: hostA)
        hostA.settle()
        XCTAssertNotNil(hostA.screens[detailRoute])
        XCTAssertNotNil(hostA.screens[sidebarRoute])

        engineB.calls = []
        tokens.restore(to: hostB)
        hostA.settle()
        hostB.settle()
        XCTAssertNil(hostA.screens[detailRoute], "Rebinding SplitTokens to hostB must clear detail routes from hostA")
        XCTAssertNil(hostA.screens[sidebarRoute], "Rebinding SplitTokens to hostB must clear column routes from hostA")
        XCTAssertNotNil(hostB.screens[detailRoute], "Rebinding SplitTokens to hostB must register detail routes on hostB")
        XCTAssertNotNil(hostB.screens[sidebarRoute], "Rebinding SplitTokens to hostB must register column routes on hostB")
        XCTAssertEqual(engineB.calls.filter { $0.contains(" open") }, [], "Restoring onto hostB must not spuriously fire open")

        tokens.clear(from: hostB)
        hostB.settle()
        XCTAssertNil(hostB.screens[detailRoute])
        XCTAssertNil(hostB.screens[sidebarRoute])

        // 3. Live SplitNavigation re-bound to another AppHost transfers active detail routes off old host.
        final class HostSwitchDriver: ObservableObject {
            @Published var host: AppHost
            init(host: AppHost) { self.host = host }
        }
        struct HostSwitchSplitView: View {
            @ObservedObject var driver: HostSwitchDriver
            let node: Node
            var body: some View {
                SplitNavigation(node: node, route: driver.host.root, host: driver.host)
            }
        }

        var capturedOpens: Opens?
        var views = Screens()
        views.register("RebindProbe") { _, _ in SplitOpensProbe { capturedOpens = $0 } }
        let liveHostA = makeSplitHost(engine: engineA, views: views)
        let liveHostB = makeSplitHost(engine: engineB, views: views)
        liveHostA.start()
        liveHostA.settle()
        liveHostB.start()
        liveHostB.settle()

        let splitNode = node("split-navigation", props: ["visibility": "all"], children: [
            node("split-sidebar", children: [node("text", text: "Sidebar")]),
            node("split-detail", children: [node("swift", text: "RebindProbe")]),
        ])
        let driver = HostSwitchDriver(host: liveHostA)
        let (window, _) = hostInWindow(
            HostSwitchSplitView(driver: driver, node: splitNode),
            width: 520,
            height: 320,
            fixedHeight: true
        )
        defer { window.orderOut(nil) }
        pump(liveHostA)

        let pushed = Route("thread", ["id": "33"])
        try XCTUnwrap(capturedOpens?.push)(pushed)
        pump(liveHostA)
        XCTAssertNotNil(liveHostA.screens[pushed])

        driver.host = liveHostB
        pump(liveHostA)
        pump(liveHostB)
        XCTAssertNil(liveHostA.screens[pushed], "Re-binding live SplitNavigation to hostB must evict routes from hostA")
        XCTAssertNotNil(liveHostB.screens[pushed], "Re-binding live SplitNavigation to hostB must register routes on hostB")
    }

    @MainActor
    func testSplitTokensOffMainDeinitClearsVisitedRoutesWithoutReusingFreedIdentifier() {
        final class UncheckedBox<Value>: @unchecked Sendable {
            var value: Value?
            init(_ value: Value) { self.value = value }
        }

        let engine = SplitScreenEngine()
        let host = makeSplitHost(engine: engine)
        host.start()
        host.settle()

        let detailRoute = Route("thread", ["id": "41"])
        let sidebarRoute = Route("thread", ["id": "42"])
        let survivingRoute = Route("thread", ["id": "43"])

        let box = UncheckedBox(SplitTokens())
        box.value?.detail.record([detailRoute], on: host)
        box.value?.tracker(for: "split-sidebar").enter(UUID(), route: sidebarRoute, on: host)
        host.settle()
        XCTAssertNotNil(host.screens[detailRoute])
        XCTAssertNotNil(host.screens[sidebarRoute])

        let releasedOffMain = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            box.value = nil
            releasedOffMain.signal()
        }
        XCTAssertEqual(releasedOffMain.wait(timeout: .now() + 2), .success)

        // Allocate fresh tokens immediately before the queued MainActor cleanup runs.
        let survivor = SplitTokens()
        survivor.detail.record([survivingRoute], on: host)
        host.settle()
        XCTAssertNotNil(host.screens[survivingRoute])

        // Drain the MainActor cleanup Task enqueued by off-main deinit.
        let deadline = Date().addingTimeInterval(2)
        while (host.screens[detailRoute] != nil || host.screens[sidebarRoute] != nil) && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            host.settle()
        }

        XCTAssertNil(host.screens[detailRoute], "Off-main SplitTokens.deinit must evict detail routes")
        XCTAssertNil(host.screens[sidebarRoute], "Off-main SplitTokens.deinit must evict sidebar routes")
        XCTAssertNotNil(host.screens[survivingRoute], "Off-main cleanup must not evict routes owned by a newly allocated SplitTokens")
        survivor.clear(from: host)
    }

    @MainActor
    func testSplitColumnDestinationIgnoresRouteChangeWhileDisappearedAndHandlesHostChange() {
        let engineA = SplitScreenEngine()
        let engineB = SplitScreenEngine()
        let hostA = makeSplitHost(engine: engineA)
        let hostB = makeSplitHost(engine: engineB)
        hostA.start()
        hostA.settle()
        hostB.start()
        hostB.settle()

        final class DestinationDriver: ObservableObject {
            @Published var route: Route
            @Published var host: AppHost
            @Published var tab = 0
            init(route: Route, host: AppHost) {
                self.route = route
                self.host = host
            }
        }
        struct TabbedHostDestination: View {
            @ObservedObject var driver: DestinationDriver
            let tracker: SplitTokens.DestinationTracker

            var body: some View {
                TabView(selection: $driver.tab) {
                    SplitColumnDestination(route: driver.route, host: driver.host, tracker: tracker)
                        .tabItem { Text("One") }
                        .tag(0)
                    Text("Other")
                        .tabItem { Text("Two") }
                        .tag(1)
                }
            }
        }

        let tokens = SplitTokens()
        let tracker = tokens.tracker(for: "split-sidebar")
        let route1 = Route("thread", ["id": "41"])
        let route2 = Route("thread", ["id": "42"])
        let driver = DestinationDriver(route: route1, host: hostA)

        engineA.calls = []
        let (window, _) = hostInWindow(
            TabbedHostDestination(driver: driver, tracker: tracker),
            width: 320,
            height: 200,
            fixedHeight: true
        )
        defer { window.orderOut(nil) }
        pump(hostA)
        XCTAssertEqual(tracker.routes, [route1])
        XCTAssertNotNil(hostA.screens[route1])
        XCTAssertEqual(engineA.calls.filter { $0 == "action thread id=41 open" }.count, 1)

        // Disappear (switch to another tab), then change route while disappeared: must NOT register or open.
        driver.tab = 1
        pump(hostA)
        XCTAssertEqual(tracker.routes, [])
        XCTAssertNil(hostA.screens[route1])

        engineA.calls = []
        driver.route = route2
        pump(hostA)
        XCTAssertEqual(tracker.routes, [], "Changing route while SplitColumnDestination is disappeared must not register in tracker")
        XCTAssertNil(hostA.screens[route2], "Changing route while SplitColumnDestination is disappeared must not register on host")
        XCTAssertEqual(engineA.calls.filter { $0 == "action thread id=42 open" }.count, 0, "Changing route while disappeared must not fire open")

        // Re-appearing with the updated route registers and opens it once.
        driver.tab = 0
        pump(hostA)
        XCTAssertEqual(tracker.routes, [route2])
        XCTAssertNotNil(hostA.screens[route2])
        XCTAssertEqual(engineA.calls.filter { $0 == "action thread id=42 open" }.count, 1)

        // Switching host while appeared clears old host and registers on new host without re-firing open.
        engineB.calls = []
        driver.host = hostB
        pump(hostA)
        pump(hostB)
        XCTAssertNil(hostA.screens[route2], "Switching SplitColumnDestination host must evict route from old host")
        XCTAssertNotNil(hostB.screens[route2], "Switching SplitColumnDestination host must register route on new host")
        XCTAssertEqual(engineB.calls.filter { $0.contains(" open") }, [], "Host transfer must not spuriously fire open")

        // Switching host while disappeared must NOT register on the new host.
        driver.tab = 1
        pump(hostB)
        XCTAssertEqual(tracker.routes, [])
        XCTAssertNil(hostB.screens[route2])

        driver.host = hostA
        pump(hostA)
        pump(hostB)
        XCTAssertEqual(tracker.routes, [])
        XCTAssertNil(hostA.screens[route2], "Switching host while disappeared must not register route on new host")
    }

    @MainActor
    func testSplitTokensDetailRecordSkipsRedundantVisitedCallsForMatchingRoutes() {
        let engineA = SplitScreenEngine()
        let engineB = SplitScreenEngine()
        let hostA = makeSplitHost(engine: engineA)
        let hostB = makeSplitHost(engine: engineB)
        hostA.start()
        hostA.settle()
        hostB.start()
        hostB.settle()

        let tokens = SplitTokens()
        let route1 = Route("thread", ["id": "51"])
        let route2 = Route("thread", ["id": "52"])

        // Recording via openingRoute (as columnOpens.replace does) followed by record(sameRoutes) (as onChange(detailPath) does)
        // must skip redundant host.visited calls.
        engineA.calls = []
        tokens.detail.record([route1], on: hostA, openingRoute: route1)
        hostA.settle()
        XCTAssertNotNil(hostA.screens[route1])
        XCTAssertEqual(engineA.calls.filter { $0 == "action thread id=51 open" }.count, 1)

        // Remove the guest entry directly on hostA to detect whether a duplicate record() touches hostA.visited.
        hostA.visited([], in: tokens.detail.id, opening: false)
        hostA.settle()
        XCTAssertNil(hostA.screens[route1])

        tokens.detail.record([route1], on: hostA)
        hostA.settle()
        XCTAssertNil(hostA.screens[route1], "StackEntry.record must skip redundant host.visited when routes and host already match")

        // Recording the same routes on a different host still clears old host and registers on the new host.
        tokens.detail.record([route1], on: hostB)
        hostB.settle()
        XCTAssertNotNil(hostB.screens[route1], "StackEntry.record must register routes when host changes")

        // Recording a different route updates and opens the new route once.
        engineB.calls = []
        tokens.detail.record([route2], on: hostB)
        hostB.settle()
        XCTAssertNil(hostB.screens[route1])
        XCTAssertNotNil(hostB.screens[route2])
        XCTAssertEqual(engineB.calls.filter { $0 == "action thread id=52 open" }.count, 1)

        // After clear(from:), recording the same routes again re-registers them.
        tokens.detail.clear(from: hostB)
        hostB.settle()
        XCTAssertNil(hostB.screens[route2])
        tokens.detail.record([route2], on: hostB, opening: false)
        hostB.settle()
        XCTAssertNotNil(hostB.screens[route2])
    }

    @MainActor
    func testSplitColumnWrapsMultipleChildrenSoStylesApplyToContainerOnce() throws {
        let host = makeHost()
        let route = Route("split")

        let styledMulti = node("split-detail", props: ["with": "padding 12\nbackground blue"], children: [
            node("text", text: "First"),
            node("text", text: "Second"),
        ])
        let expectedWrapped = VStack(alignment: .leading, spacing: 8) {
            NodeView(node: node("text", text: "First"), route: route, host: host)
            NodeView(node: node("text", text: "Second"), route: route, host: host)
        }
        .padding(12)
        .background(Color.blue)

        func renderColumn<V: View>(_ view: V) -> Data? {
            let canvas = view
                .frame(width: 180, height: 100, alignment: .topLeading)
                .background(Color.white)
                .environment(\.theme, .system)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: canvas)
            renderer.scale = 1
            return renderer.cgImage?.dataProvider?.data as Data?
        }

        let actualPixels = try XCTUnwrap(renderColumn(NodeView(node: styledMulti, route: route, host: host)))
        let expectedPixels = try XCTUnwrap(renderColumn(expectedWrapped))
        XCTAssertEqual(actualPixels, expectedPixels, "Multi-child split column must wrap children in VStack so column styles apply once to the container")

        // Single full-bleed child (List) renders cleanly unwrapped inside a hosted SplitNavigation.
        let sidebarList = node("split-navigation", props: ["visibility": "all"], children: [
            node("split-sidebar", children: [
                node("list", children: [node("row", id: "r1", children: [node("text", text: "Inbox")])]),
            ]),
            node("split-detail", children: [node("text", text: "Body")]),
        ])
        let (window, hosting) = hostInWindow(
            MoreElementView(node: sidebarList, route: route, host: host),
            width: 520,
            height: 320,
            fixedHeight: true
        )
        defer { window.orderOut(nil) }
        XCTAssertGreaterThan(hosting.fittingSize.width, 0)
    }
    #endif

    @MainActor
    func testPathSpecParsingValidationAndRendering() throws {
        // Absolute and relative M/L/H/V/Q/C/Z commands plus compact syntax without spaces.
        let full = try XCTUnwrap(PathSpec.parse("M10 20L30,40 H50 V60 Q60 70 80 60 C90 50 100 40 110 30 Z"))
        XCTAssertEqual(full.segments, [
            .move(CGPoint(x: 10, y: 20)),
            .line(CGPoint(x: 30, y: 40)),
            .line(CGPoint(x: 50, y: 40)),
            .line(CGPoint(x: 50, y: 60)),
            .quad(control: CGPoint(x: 60, y: 70), to: CGPoint(x: 80, y: 60)),
            .curve(control1: CGPoint(x: 90, y: 50), control2: CGPoint(x: 100, y: 40), to: CGPoint(x: 110, y: 30)),
            .close,
        ])

        let relative = try XCTUnwrap(PathSpec.parse("m 10 10 5 -2 l 5 10 h -4 v 6 q 2 4 6 0 c 1 2 3 4 5 6 z"))
        XCTAssertEqual(relative.segments, [
            .move(CGPoint(x: 10, y: 10)),
            .line(CGPoint(x: 15, y: 8)),
            .line(CGPoint(x: 20, y: 18)),
            .line(CGPoint(x: 16, y: 18)),
            .line(CGPoint(x: 16, y: 24)),
            .quad(control: CGPoint(x: 18, y: 28), to: CGPoint(x: 22, y: 24)),
            .curve(control1: CGPoint(x: 23, y: 26), control2: CGPoint(x: 25, y: 28), to: CGPoint(x: 27, y: 30)),
            .close,
        ])

        // Compact negative numbers and Signature.svg output parse cleanly.
        let compact = try XCTUnwrap(PathSpec.parse("M-5.5-10.5L.5 1e1"))
        XCTAssertEqual(compact.segments, [
            .move(CGPoint(x: -5.5, y: -10.5)),
            .line(CGPoint(x: 0.5, y: 10)),
        ])
        XCTAssertNotNil(PathSpec.parse(Signature.svg([[CGPoint(x: 2, y: 3), CGPoint(x: 14, y: 18)]])))

        // Malformed, empty, non-finite, and overflow inputs return nil with zero crashes.
        for bad in [
            "", "   ", "L 10 10", "Z", "M 10", "M 0 0 L 10", "M 0 0 Q 1 2 3",
            "M 0 0 C 1 2 3 4 5", "M 0 0 Z 10", "M 0 0 X 10 10",
            "M nan 0 L 10 10", "M 0 inf L 10 10", "M 1e309 0 L 10 10",
            "M 1e308 0 l 1e308 0", "10 20", "M 0 0 L 1e",
        ] {
            XCTAssertNil(PathSpec.parse(bad), "Expected nil for malformed path '\(bad)'")
        }

        // Segment cap rejects excessive input cleanly.
        let huge = "M 0 0 " + Array(repeating: "L 1 1", count: PathSpec.maxSegments + 5).joined(separator: " ")
        XCTAssertNil(PathSpec.parse(huge))

        // Pixel rendering differentiates filled, stroked, fill+stroke, and malformed paths.
        func pathPixels(_ pathNode: Node) -> Data? {
            let host = makeHost()
            let view = MoreElementView(node: pathNode, route: Route("draw"), host: host)
                .frame(width: 60, height: 60, alignment: .topLeading)
                .background(Color.white)
                .environment(\.theme, .system)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            return renderer.cgImage?.dataProvider?.data as Data?
        }

        let emptyPixels = try XCTUnwrap(pathPixels(node("path", text: "invalid")))
        let defaultStrokePixels = try XCTUnwrap(pathPixels(node("path", text: "M 6 6 L 54 6 L 30 54 Z", props: ["width": "60", "height": "60"])))
        let filledPixels = try XCTUnwrap(pathPixels(node("path", text: "M 6 6 L 54 6 L 30 54 Z", props: ["fill": "#CC3322", "width": "60", "height": "60"])))
        let fillAndStrokePixels = try XCTUnwrap(pathPixels(node("path", text: "M 6 6 L 54 6 L 30 54 Z", props: ["fill": "#CC3322", "stroke": "blue", "line_width": "4", "width": "60", "height": "60"])))
        let badLineWidthPixels = try XCTUnwrap(pathPixels(node("path", text: "M 6 6 L 54 54", props: ["stroke": "red", "line_width": "-3"])))

        XCTAssertNotEqual(emptyPixels, defaultStrokePixels)
        XCTAssertNotEqual(defaultStrokePixels, filledPixels)
        XCTAssertNotEqual(filledPixels, fillAndStrokePixels)
        XCTAssertEqual(emptyPixels, badLineWidthPixels)
    }

    func testPathSpecStreamingBoundsStrictASCIIAndEdgeCases() throws {
        // Exact maxSegments boundary succeeds; maxSegments + 1 fails cleanly.
        let exactLimit = "M 0 0 " + Array(repeating: "L 1 1", count: PathSpec.maxSegments - 1).joined(separator: " ")
        let parsedLimit = try XCTUnwrap(PathSpec.parse(exactLimit))
        XCTAssertEqual(parsedLimit.segments.count, PathSpec.maxSegments)

        let oneOverLimit = "M 0 0 " + Array(repeating: "L 1 1", count: PathSpec.maxSegments).joined(separator: " ")
        XCTAssertNil(PathSpec.parse(oneOverLimit))

        // Implicit repeated line pairs after M and huge adversarial strings fail fast.
        let implicitOverLimit = "M 0 0" + String(repeating: " 1 1", count: PathSpec.maxSegments)
        XCTAssertNil(PathSpec.parse(implicitOverLimit))
        let hugeEarlyInvalid = "L 0 0 " + String(repeating: "L 1 1 ", count: 100_000)
        XCTAssertNil(PathSpec.parse(hugeEarlyInvalid))
        let hugeValidPrefix = "M 0 0 " + String(repeating: "L 1 1 ", count: 100_000)
        XCTAssertNil(PathSpec.parse(hugeValidPrefix))

        // ASCII whitespace and signed/compact numeric forms parse cleanly.
        let asciiSeparators = try XCTUnwrap(PathSpec.parse("M\t+1.e+2\r\n-2.5e-1,\u{0C}L 1.2.3"))
        XCTAssertEqual(asciiSeparators.segments, [
            .move(CGPoint(x: 100, y: -0.25)),
            .line(CGPoint(x: 1.2, y: 0.3)),
        ])

        // Z resets current point to subpathStart for subsequent relative commands without a new M.
        let afterClose = try XCTUnwrap(PathSpec.parse("M 10 20 L 30 40 Z l 5 -5 m 2 3 L 20 20"))
        XCTAssertEqual(afterClose.segments, [
            .move(CGPoint(x: 10, y: 20)),
            .line(CGPoint(x: 30, y: 40)),
            .close,
            .line(CGPoint(x: 15, y: 15)),
            .move(CGPoint(x: 17, y: 18)),
            .line(CGPoint(x: 20, y: 20)),
        ])

        // Unicode combining digit/command clusters, non-ASCII whitespace/digits, and malformed numbers are rejected.
        for bad in [
            "M 0\u{0301} 0",
            "M 0 1\u{0300}",
            "M 0 0 L 1e0\u{0301} 2",
            "M\u{0301} 0 0",
            "M\u{00A0}0 0",
            "M 0\u{2003}0",
            "M \u{0660} 0",
            "M 0x1p2 0",
            "M 1_000 0",
            "M 0 0 L 1e+-2 0",
            "M 0 0 L .e2 0",
            "M 0 0 L . 0",
            "M 0 0 L + 0",
            "M 0 0 L - 0",
            "M 0 0 L 1e2e3 0",
            "M 0 0 Z foo",
        ] {
            XCTAssertNil(PathSpec.parse(bad), "Expected nil for invalid path '\(bad)'")
        }
    }

    @MainActor
    func testCanvasCommandParsingValidationAndRendering() throws {
        // DrawingPaint defaults and validation.
        let defaultFill = DrawingPaint.resolve(fill: "", stroke: "", lineWidth: "", defaultWhenBothEmpty: .fill, theme: .system)
        XCTAssertNotNil(defaultFill?.fill)
        XCTAssertNil(defaultFill?.stroke)

        let defaultStroke = DrawingPaint.resolve(fill: "", stroke: "", lineWidth: "", defaultWhenBothEmpty: .stroke, theme: .system)
        XCTAssertNil(defaultStroke?.fill)
        XCTAssertNotNil(defaultStroke?.stroke)
        XCTAssertEqual(defaultStroke?.lineWidth, 1)

        let strokeOnly = DrawingPaint.resolve(fill: "", stroke: "blue", lineWidth: "3", defaultWhenBothEmpty: .fill, theme: .system)
        XCTAssertNil(strokeOnly?.fill)
        XCTAssertEqual(strokeOnly?.stroke, .blue)
        XCTAssertEqual(strokeOnly?.lineWidth, 3)

        XCTAssertNil(DrawingPaint.resolve(fill: "bogus", stroke: "", lineWidth: "1", defaultWhenBothEmpty: .fill, theme: .system))
        XCTAssertNil(DrawingPaint.resolve(fill: "", stroke: "blue", lineWidth: "nan", defaultWhenBothEmpty: .fill, theme: .system))
        XCTAssertNil(DrawingPaint.resolve(fill: "", stroke: "blue", lineWidth: "0", defaultWhenBothEmpty: .fill, theme: .system))

        // Valid and invalid CanvasCommand children.
        let canvasNode = node("canvas", props: ["width": "80", "height": "80"], children: [
            node("canvas-rect", props: ["x": "4", "y": "4", "width": "30", "height": "20", "fill": "red", "corner": "4"]),
            node("canvas-oval", props: ["x": "40", "y": "6", "width": "24", "height": "24", "stroke": "#2244AA", "line_width": "2"]),
            node("canvas-line", props: ["from_x": "4", "from_y": "44", "to_x": "74", "to_y": "44", "color": "green", "line_width": "3"]),
            node("canvas-path", text: "M 10 55 L 70 55 L 40 74 Z", props: ["fill": "tint"]),
            // Invalid commands must be ignored cleanly:
            node("canvas-rect", props: ["x": "nan", "y": "0", "width": "10", "height": "10", "fill": "red"]),
            node("canvas-rect", props: ["x": "0", "y": "0", "width": "-5", "height": "10", "fill": "red"]),
            node("canvas-rect", props: ["x": "0", "y": "0", "width": "10", "height": "10", "corner": "-1"]),
            node("canvas-rect", props: ["x": "1e308", "y": "0", "width": "1e308", "height": "10", "fill": "red"]),
            node("canvas-rect", props: ["x": "0", "y": "1e308", "width": "10", "height": "1e308", "fill": "red"]),
            node("canvas-oval", props: ["x": "0", "y": "0", "width": "0", "height": "10"]),
            node("canvas-oval", props: ["x": "1e308", "y": "0", "width": "1e308", "height": "10"]),
            node("canvas-oval", props: ["x": "0", "y": "1e308", "width": "10", "height": "1e308"]),
            node("canvas-line", props: ["from_x": "0", "from_y": "inf", "to_x": "10", "to_y": "10"]),
            node("canvas-line", props: ["from_x": "0", "from_y": "0", "to_x": "10", "to_y": "10", "line_width": "-2"]),
            node("canvas-path", text: "invalid path"),
            node("text", text: "ignored"),
        ])

        let parsed = CanvasCommand.commands(from: canvasNode)
        XCTAssertEqual(parsed.count, 4)

        // Whitespace-padded numeric coordinates and dimensions parse cleanly across all primitives.
        let paddedRect = CanvasCommand.parse(node("canvas-rect", props: [
            "x": " 4 ", "y": "\t6\n", "width": " 30 ", "height": " 20 ", "corner": " 5 ", "fill": "red",
        ]))
        XCTAssertEqual(paddedRect, .rect(CGRect(x: 4, y: 6, width: 30, height: 20), cornerRadius: 5, fill: "red", stroke: "", lineWidth: ""))

        let paddedOval = CanvasCommand.parse(node("canvas-oval", props: [
            "x": " 10 ", "y": " 12 ", "width": " 24 ", "height": " 18 ", "stroke": "blue",
        ]))
        XCTAssertEqual(paddedOval, .oval(CGRect(x: 10, y: 12, width: 24, height: 18), fill: "", stroke: "blue", lineWidth: ""))

        let paddedLine = CanvasCommand.parse(node("canvas-line", props: [
            "from_x": " 1 ", "from_y": " 2 ", "to_x": " 30 ", "to_y": " 40 ", "color": "green", "line_width": " 2.5 ",
        ]))
        XCTAssertEqual(paddedLine, .line(from: CGPoint(x: 1, y: 2), to: CGPoint(x: 30, y: 40), color: "green", lineWidth: 2.5))

        func canvasPixels(_ target: Node) -> Data? {
            let host = makeHost()
            let view = MoreElementView(node: target, route: Route("canvas"), host: host)
                .frame(width: 80, height: 80, alignment: .topLeading)
                .background(Color.white)
                .environment(\.theme, .system)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            return renderer.cgImage?.dataProvider?.data as Data?
        }

        let emptyCanvas = try XCTUnwrap(canvasPixels(node("canvas", props: ["width": "80", "height": "80"])))
        let drawnCanvas = try XCTUnwrap(canvasPixels(canvasNode))
        XCTAssertNotEqual(emptyCanvas, drawnCanvas)
    }

    @MainActor
    func testDrawingCanvasResolvesPrebuiltPathsAndPaint() throws {
        let spec = try XCTUnwrap(PathSpec.parse("M 2 4 L 18 4 L 10 20 Z"))
        let canvas = DrawingCanvas(node: node("canvas"), theme: .system)
        let resolved = canvas.resolve([
            .rect(CGRect(x: 4, y: 6, width: 30, height: 20), cornerRadius: 0, fill: "red", stroke: "", lineWidth: ""),
            .rect(CGRect(x: 4, y: 6, width: 30, height: 20), cornerRadius: 99, fill: "red", stroke: "blue", lineWidth: "3"),
            .oval(CGRect(x: 10, y: 12, width: 24, height: 18), fill: "", stroke: "", lineWidth: ""),
            .line(from: CGPoint(x: 1, y: 2), to: CGPoint(x: 20, y: 14), color: "   ", lineWidth: 2.5),
            .path(spec, fill: "", stroke: "", lineWidth: "4"),
            .rect(CGRect(x: 0, y: 0, width: 10, height: 10), cornerRadius: 0, fill: "bogus", stroke: "", lineWidth: ""),
            .oval(CGRect(x: 0, y: 0, width: 10, height: 10), fill: "", stroke: "blue", lineWidth: "0"),
            .line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 10, y: 10), color: "bogus", lineWidth: 2),
            .path(spec, fill: "", stroke: "bogus", lineWidth: "2"),
        ])

        XCTAssertEqual(resolved.count, 5)

        XCTAssertEqual(resolved[0].path, Path(CGRect(x: 4, y: 6, width: 30, height: 20)))
        XCTAssertEqual(resolved[0].fill, .red)
        XCTAssertNil(resolved[0].stroke)

        XCTAssertEqual(resolved[1].path, Path(roundedRect: CGRect(x: 4, y: 6, width: 30, height: 20), cornerRadius: 10))
        XCTAssertEqual(resolved[1].fill, .red)
        XCTAssertEqual(resolved[1].stroke, .blue)
        XCTAssertEqual(resolved[1].strokeStyle, StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))

        XCTAssertEqual(resolved[2].path, Path(ellipseIn: CGRect(x: 10, y: 12, width: 24, height: 18)))
        XCTAssertEqual(resolved[2].fill, Theme.system.tint)
        XCTAssertNil(resolved[2].stroke)

        var expectedLine = Path()
        expectedLine.move(to: CGPoint(x: 1, y: 2))
        expectedLine.addLine(to: CGPoint(x: 20, y: 14))
        XCTAssertEqual(resolved[3].path, expectedLine)
        XCTAssertNil(resolved[3].fill)
        XCTAssertEqual(resolved[3].stroke, Theme.system.tint)
        XCTAssertEqual(resolved[3].strokeStyle, StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))

        XCTAssertEqual(resolved[4].path, spec.makePath())
        XCTAssertNil(resolved[4].fill)
        XCTAssertEqual(resolved[4].stroke, Theme.system.tint)
        XCTAssertEqual(resolved[4].strokeStyle, StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
    }

    @MainActor
    func testInspectorAndFullScreenCoverHelpersAndModalRouteState() {
        XCTAssertEqual(InspectorView.presentedKey("inspecting"), "inspecting")
        XCTAssertEqual(InspectorView.presentedKey("  inspecting  "), "inspecting")
        XCTAssertNil(InspectorView.presentedKey(""))
        XCTAssertNil(InspectorView.presentedKey("   "))

        let inspectorNode = node("inspector", props: ["presented": "inspecting"], children: [
            node("text", text: "Main 1"),
            node("text", text: "Main 2"),
            node("inspector-content", children: [node("text", text: "Meta")]),
        ])
        XCTAssertEqual(InspectorView.mainChildren(of: inspectorNode).map(\.text), ["Main 1", "Main 2"])
        XCTAssertEqual(InspectorView.panelChildren(of: inspectorNode).count, 1)
        XCTAssertFalse(InspectorView.shouldUnwrapChildren([]))
        XCTAssertTrue(InspectorView.shouldUnwrapChildren([node("list")]))
        XCTAssertFalse(InspectorView.shouldUnwrapChildren([node("text", text: "Single")]))
        XCTAssertFalse(InspectorView.shouldUnwrapChildren([node("list"), node("text", text: "Footer")]))

        XCTAssertEqual(FullScreenCoverView.presentedKey("cover_open"), "cover_open")
        XCTAssertNil(FullScreenCoverView.presentedKey("  "))
        XCTAssertEqual(FullScreenCoverView.closeLabel("Done"), "Done")
        XCTAssertNil(FullScreenCoverView.closeLabel("   "))
        XCTAssertEqual(
            FullScreenCoverView.linkedRoute(of: node("full-screen", params: ["draft": "1"], props: ["link": "compose"])),
            Route("compose", ["draft": "1"])
        )
        XCTAssertNil(FullScreenCoverView.linkedRoute(of: node("full-screen", props: ["link": "   "])))
        XCTAssertTrue(FullScreenCoverView.wrapsInlineInNavigationStack([node("text", text: "Hi")]))
        XCTAssertTrue(FullScreenCoverView.wrapsInlineInNavigationStack([node("navigation")]))
        XCTAssertFalse(FullScreenCoverView.wrapsInlineInNavigationStack([node("split-navigation")]))
        XCTAssertFalse(FullScreenCoverView.wrapsInlineInNavigationStack([node("swift", text: "Custom")]))

        // Inline and linked cover close placement rules.
        XCTAssertEqual(FullScreenCoverView.inlineClosePlacement(children: [node("text", text: "Hi")], close: "Close"), .toolbar("Close"))
        XCTAssertEqual(FullScreenCoverView.inlineClosePlacement(children: [node("split-navigation")], close: "Close"), .overlay("Close"))
        XCTAssertEqual(FullScreenCoverView.inlineClosePlacement(children: [node("swift", text: "Custom")], close: "Close"), .overlay("Close"))
        XCTAssertEqual(FullScreenCoverView.inlineClosePlacement(children: [node("split-navigation")], close: "   "), .none)

        let normalScreen = node("screen", children: [node("navigation", props: ["title": "Compose"], children: [node("text", text: "Hi")])])
        let bareSwiftScreen = node("screen", children: [node("navigation", props: ["title": "Map"], children: [node("swift", text: "MapView")])])
        let splitScreen = node("screen", children: [node("split-navigation", children: [node("split-sidebar"), node("split-detail")])])
        let navSplitScreen = node("screen", children: [node("navigation", children: [node("split-navigation", children: [node("split-sidebar"), node("split-detail")])])])
        XCTAssertFalse(SheetView.isBareScreen(normalScreen))
        XCTAssertTrue(SheetView.isBareScreen(bareSwiftScreen))
        XCTAssertTrue(SheetView.isBareScreen(splitScreen))
        XCTAssertTrue(SheetView.isBareScreen(navSplitScreen))
        XCTAssertFalse(SheetView.isBareScreen(nil))

        XCTAssertEqual(SheetView.closePlacement(for: Route("compose"), screen: normalScreen, close: "Done"), .toolbar("Done"))
        XCTAssertEqual(SheetView.closePlacement(for: Route("compose"), screen: bareSwiftScreen, close: "Done"), .overlay("Done"))
        XCTAssertEqual(SheetView.closePlacement(for: Route("compose"), screen: splitScreen, close: "Done"), .overlay("Done"))
        XCTAssertEqual(SheetView.closePlacement(for: Route("compose"), screen: nil, close: "Done"), .overlay("Done"))
        XCTAssertEqual(SheetView.closePlacement(for: Route.view("MapView"), screen: nil, close: "Done"), .overlay("Done"))
        XCTAssertEqual(SheetView.closePlacement(for: Route.page("/help"), screen: nil, close: "Done"), .toolbar("Done"))
        XCTAssertEqual(SheetView.closePlacement(for: Route("compose"), screen: normalScreen, close: ""), .none)
        XCTAssertEqual(SheetView.closePlacement(for: Route("compose"), screen: splitScreen, close: "  "), .none)

        // ModalRouteState push / sheet / replace / routes tracking.
        let modalState = ModalRouteState(root: Route("root"))
        let modalOpens = modalState.opens(host: nil)
        XCTAssertEqual(modalState.routes, [Route("root")])
        modalOpens.push?(Route("step1"))
        modalOpens.sheet?(Route("nested"))
        XCTAssertEqual(modalState.routes, [Route("root"), Route("step1"), Route("nested")])
        modalOpens.replace?(Route("step2"))
        XCTAssertEqual(modalState.routes, [Route("root"), Route("step2"), Route("nested")])
        modalState.path = []
        modalOpens.replace?(Route("root2"))
        XCTAssertEqual(modalState.routes, [Route("root2"), Route("nested")])

        // ModalRouteState with opensRoot: true opens once, does not duplicate open on re-appear, replaces cleanly, and evicts on disappear.
        let engine = FakeEngine()
        let host = AppHost(
            engine: engine,
            root: Route("home"),
            views: Screens(),
            store: { _ in AppHost.Store(database: "", endpoint: "") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        host.start()
        host.settle()

        let first = Route("compose", ["id": "1"])
        let second = Route("compose", ["id": "2"])
        let coverState = ModalRouteState(root: first, opensRoot: true)

        engine.calls = []
        coverState.attach(to: host, parent: nil)
        host.settle()
        XCTAssertNotNil(host.screens[first])
        XCTAssertEqual(engine.calls.filter { $0 == "action compose id=1 open" }.count, 1)

        // Leave + re-attach on same route restores without re-firing open.
        engine.calls = []
        coverState.leave(from: host)
        host.settle()
        XCTAssertNil(host.screens[first])

        coverState.attach(to: host, parent: nil)
        host.settle()
        XCTAssertNotNil(host.screens[first])
        XCTAssertEqual(engine.calls.filter { $0 == "action compose id=1 open" }.count, 0)

        // Resetting to a new root evicts the old route and opens the new route once.
        engine.calls = []
        coverState.reset(root: second, on: host)
        host.settle()
        XCTAssertNil(host.screens[first])
        XCTAssertNotNil(host.screens[second])
        XCTAssertEqual(engine.calls.filter { $0 == "action compose id=2 open" }.count, 1)

        // Final leave cleans up completely.
        coverState.leave(from: host)
        host.settle()
        XCTAssertNil(host.screens[second])
    }

    #if os(macOS)
    @MainActor
    func testInspectorHostsWithLocalPresentedBindingAndWrapsMultiChildPanel() throws {
        let host = makeHost()
        let route = Route("inspect")
        var panelVisible = false
        var views = Screens()
        views.register("PanelProbe") { _, _ in
            Color.clear.frame(width: 10, height: 10)
                .onAppear { panelVisible = true }
                .onDisappear { panelVisible = false }
        }
        let probeHost = makeSplitHost(engine: SplitScreenEngine(), views: views, root: route)
        probeHost.locals.of(route).declare("inspecting false")

        let inspectorNode = node("inspector", props: ["presented": "inspecting"], children: [
            node("text", text: "Primary one"),
            node("text", text: "Primary two"),
            node("inspector-content", props: ["with": "inspector-column-width 220 260 320"], children: [
                node("swift", text: "PanelProbe"),
                node("text", text: "Detail one"),
                node("text", text: "Detail two"),
            ]),
        ])

        let (window, hosting) = hostInWindow(
            NavigationStack {
                MoreElementView(node: inspectorNode, route: route, host: probeHost)
            },
            width: 560,
            height: 320,
            fixedHeight: true
        )
        defer { window.orderOut(nil) }
        pump(probeHost)
        XCTAssertGreaterThan(hosting.fittingSize.width, 0)
        XCTAssertEqual(probeHost.local("inspecting", on: route), "false")

        probeHost.write("true", to: "inspecting", on: route, moving: false)
        pump(probeHost, rounds: 18)
        XCTAssertEqual(probeHost.local("inspecting", on: route), "true")
        XCTAssertTrue(panelVisible)

        probeHost.write("false", to: "inspecting", on: route, moving: false)
        pump(probeHost, rounds: 10)
        XCTAssertEqual(probeHost.local("inspecting", on: route), "false")

        // Multi-child inspector-content wraps in VStack so styles apply once to the panel container.
        let styledPanel = node("inspector-content", props: ["with": "padding 10\nbackground blue"], children: [
            node("text", text: "Alpha"),
            node("text", text: "Beta"),
        ])
        let expectedPanel = VStack(alignment: .leading, spacing: 8) {
            NodeView(node: node("text", text: "Alpha"), route: route, host: host)
            NodeView(node: node("text", text: "Beta"), route: route, host: host)
        }
        .padding(10)
        .background(Color.blue)

        func renderPanel<V: View>(_ view: V) -> Data? {
            let canvas = view
                .frame(width: 180, height: 100, alignment: .topLeading)
                .background(Color.white)
                .environment(\.theme, .system)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: canvas)
            renderer.scale = 1
            return renderer.cgImage?.dataProvider?.data as Data?
        }

        XCTAssertEqual(
            try XCTUnwrap(renderPanel(NodeView(node: styledPanel, route: route, host: host))),
            try XCTUnwrap(renderPanel(expectedPanel))
        )
    }

    @MainActor
    func testFullScreenCoverLinkedRouteOpensOncePushesAndCleansUpOnDismiss() throws {
        let engine = SplitScreenEngine()
        engine.serve("compose", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Compose"], [
                Self.jsonNode("swift", text: "CoverProbe"),
            ]),
        ]))
        engine.serve("preview", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Preview"], [
                Self.jsonNode("text", text: "Preview body"),
            ]),
        ]))

        var coverOpens: Opens?
        var views = Screens()
        views.register("CoverProbe") { _, _ in SplitOpensProbe { coverOpens = $0 } }

        let host = makeSplitHost(engine: engine, views: views)
        host.start()
        host.settle()
        host.locals.of(host.root).declare("show_cover false")

        let coverNode = node("full-screen", text: "Compose", params: ["draft": "1"], props: ["link": "compose", "presented": "show_cover"])
        let (window, _) = hostInWindow(
            MoreElementView(node: coverNode, route: host.root, host: host),
            width: 480,
            height: 320,
            fixedHeight: true
        )
        defer { window.orderOut(nil) }
        pump(host)

        let target = Route("compose", ["draft": "1"])
        XCTAssertNil(host.screens[target])

        // Present linked cover via local state: opens target once and exposes SheetView's Opens environment.
        engine.calls = []
        host.write("true", to: "show_cover", on: host.root, moving: false)
        pump(host, rounds: 8)
        XCTAssertNotNil(host.screens[target], "presenting linked full_screen must register and render target route")
        XCTAssertEqual(engine.calls.filter { $0 == "action compose draft=1 open" }.count, 1, "\(engine.calls)")

        // Pushing inside the cover via SheetView's Opens registers and opens the pushed route.
        let pushed = Route("preview")
        let opens = try XCTUnwrap(coverOpens, "linked full_screen must provide SheetView's Opens environment")
        engine.calls = []
        try XCTUnwrap(opens.push)(pushed)
        pump(host, rounds: 6)
        XCTAssertNotNil(host.screens[pushed])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action preview") && $0.hasSuffix("open") }.count, 1, "\(engine.calls)")

        host.write("false", to: "show_cover", on: host.root, moving: false)
        pump(host, rounds: 6)
        XCTAssertEqual(host.local("show_cover", on: host.root), "false")

        // Verify CoverRouteHost + SheetView teardown evicts both the cover route and any pushed route.
        let directTarget = Route("compose", ["draft": "direct"])
        let directPushed = Route("preview", ["from": "direct"])
        var directOpens: Opens?
        var directViews = Screens()
        directViews.register("CoverProbe") { _, _ in SplitOpensProbe { directOpens = $0 } }
        let directHost = makeSplitHost(engine: engine, views: directViews)
        directHost.start()
        directHost.settle()

        engine.calls = []
        let (coverWindow, coverHosting) = hostInWindow(
            CoverRouteHost(route: directTarget, host: directHost, theme: .system),
            width: 420,
            height: 280,
            fixedHeight: true
        )
        defer { coverWindow.orderOut(nil) }
        pump(directHost, rounds: 6)
        XCTAssertNotNil(directHost.screens[directTarget])
        XCTAssertEqual(engine.calls.filter { $0 == "action compose draft=direct open" }.count, 1, "\(engine.calls)")

        let mountedOpens = try XCTUnwrap(directOpens)
        engine.calls = []
        try XCTUnwrap(mountedOpens.push)(directPushed)
        pump(directHost, rounds: 6)
        XCTAssertNotNil(directHost.screens[directPushed])
        XCTAssertEqual(engine.calls.filter { $0 == "action preview from=direct open" }.count, 1, "\(engine.calls)")

        coverHosting.rootView = AnyView(EmptyView())
        coverHosting.layoutSubtreeIfNeeded()
        pump(directHost, rounds: 8)
        XCTAssertNil(directHost.screens[directTarget], "dismissing CoverRouteHost must evict linked route")
        XCTAssertNil(directHost.screens[directPushed], "dismissing CoverRouteHost must evict nested pushed route")

        // Live CoverRouteHost re-appearing after onDisappear restores without re-firing perform("open").
        final class CoverTabDriver: ObservableObject {
            @Published var route: Route
            @Published var tab = 0
            init(route: Route) { self.route = route }
        }
        struct TabbedCoverHost: View {
            @ObservedObject var driver: CoverTabDriver
            let host: AppHost
            var body: some View {
                TabView(selection: $driver.tab) {
                    CoverRouteHost(route: driver.route, host: host, theme: .system)
                        .tabItem { Text("Cover") }
                        .tag(0)
                    Text("Other")
                        .tabItem { Text("Other") }
                        .tag(1)
                }
            }
        }
        let reenterRoute = Route("compose", ["draft": "2"])
        let driver = CoverTabDriver(route: reenterRoute)
        engine.calls = []
        let (reenterWindow, _) = hostInWindow(
            TabbedCoverHost(driver: driver, host: host),
            width: 360,
            height: 240,
            fixedHeight: true
        )
        defer { reenterWindow.orderOut(nil) }
        pump(host, rounds: 6)
        XCTAssertNotNil(host.screens[reenterRoute])
        XCTAssertEqual(engine.calls.filter { $0 == "action compose draft=2 open" }.count, 1)

        engine.calls = []
        driver.tab = 1
        pump(host, rounds: 6)
        driver.tab = 0
        pump(host, rounds: 6)
        XCTAssertNotNil(host.screens[reenterRoute])
        XCTAssertEqual(engine.calls.filter { $0 == "action compose draft=2 open" }.count, 0, "re-appearing CoverRouteHost must not duplicate open")

        // Inline full_screen with local presented binding opens and dismisses cleanly.
        host.locals.of(host.root).declare("inline_open false")
        let inlineNode = node("full-screen", text: "Preview", props: ["presented": "inline_open", "image": "photo", "close": "Close"], children: [
            node("text", text: "Inline cover body"),
        ])
        let (inlineWindow, _) = hostInWindow(
            MoreElementView(node: inlineNode, route: host.root, host: host),
            width: 400,
            height: 260,
            fixedHeight: true
        )
        defer { inlineWindow.orderOut(nil) }
        pump(host)
        host.write("true", to: "inline_open", on: host.root, moving: false)
        pump(host, rounds: 6)
        host.write("false", to: "inline_open", on: host.root, moving: false)
        pump(host, rounds: 6)
    }

    @MainActor
    func testFullScreenCoverCloseControlsDismissLinkedAndInlineSplitCovers() throws {
        let engine = SplitScreenEngine()
        engine.serve("compose", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Compose"], [
                Self.jsonNode("text", text: "Draft body"),
            ]),
        ]))
        engine.serve("split_cover", json: Self.splitScreenJSON())

        var views = Screens()
        views.register("DirectSwift") { _, _ in Text("Direct Swift View") }

        let host = makeSplitHost(engine: engine, views: views)
        host.start()
        host.settle()

        // 1. Linked cover with regular Ruby screen attaches a .cancellationAction toolbar close
        // control and invoking it triggers dismissal.
        var dismissedRegular = false
        var regularApplied = AppliedCoverClose(placement: .none, hook: nil)
        let (regularWindow, _) = hostInWindow(
            CoverRouteHost(
                route: Route("compose"),
                host: host,
                theme: .system,
                close: "Close",
                onClose: { dismissedRegular = true }
            )
            .onPreferenceChange(AppliedCoverCloseKey.self) { regularApplied = $0 },
            width: 480,
            height: 320,
            fixedHeight: true
        )
        defer { regularWindow.orderOut(nil) }
        pump(host, rounds: 8)
        XCTAssertEqual(regularApplied.placement, .toolbar("Close"), "Linked full_screen cover with regular Ruby screen must attach toolbar close control")
        try XCTUnwrap(regularApplied.hook).perform()
        XCTAssertTrue(dismissedRegular, "Invoking linked cover toolbar close control must dismiss cover")

        // 2. Linked cover with split-navigation root screen attaches an accessible overlay close
        // control and invoking it triggers dismissal.
        var dismissedLinkedSplit = false
        var linkedSplitApplied = AppliedCoverClose(placement: .none, hook: nil)
        let (linkedSplitWindow, _) = hostInWindow(
            CoverRouteHost(
                route: Route("split_cover"),
                host: host,
                theme: .system,
                close: "Dismiss",
                onClose: { dismissedLinkedSplit = true }
            )
            .onPreferenceChange(AppliedCoverCloseKey.self) { linkedSplitApplied = $0 },
            width: 560,
            height: 320,
            fixedHeight: true
        )
        defer { linkedSplitWindow.orderOut(nil) }
        pump(host, rounds: 8)
        XCTAssertEqual(linkedSplitApplied.placement, .overlay("Dismiss"))
        try XCTUnwrap(linkedSplitApplied.hook).perform()
        XCTAssertTrue(dismissedLinkedSplit, "Invoking linked split-navigation cover close control must dismiss cover")

        // 3. Linked cover with direct swift: route attaches overlay close control, renders visible
        // button pixels, and invokes onClose.
        var dismissedDirectSwift = false
        var swiftApplied = AppliedCoverClose(placement: .none, hook: nil)
        let (swiftWindow, _) = hostInWindow(
            CoverRouteHost(
                route: Route.view("DirectSwift"),
                host: host,
                theme: .system,
                close: "Done",
                onClose: { dismissedDirectSwift = true }
            )
            .onPreferenceChange(AppliedCoverCloseKey.self) { swiftApplied = $0 },
            width: 420,
            height: 260,
            fixedHeight: true
        )
        defer { swiftWindow.orderOut(nil) }
        pump(host, rounds: 6)
        XCTAssertEqual(swiftApplied.placement, .overlay("Done"))
        try XCTUnwrap(swiftApplied.hook).perform()
        XCTAssertTrue(dismissedDirectSwift)

        func renderOverlayPixels(close: String?) -> Data? {
            let closeAction: (@MainActor () -> Void)? = close.map { _ in {} }
            let content = Text("Direct Swift View")
                .frame(width: 240, height: 120)
                .modifier(CoverCloseOverlay(label: close, action: closeAction))
                .background(Color.white)
                .environment(\.theme, .system)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 1
            return renderer.cgImage?.dataProvider?.data as Data?
        }
        XCTAssertNotEqual(
            try XCTUnwrap(renderOverlayPixels(close: "Done")),
            try XCTUnwrap(renderOverlayPixels(close: nil)),
            "CoverCloseOverlay must visibly render the dismiss button when close label is non-empty"
        )

        // 4. Linked cover with unloaded Ruby screen still exposes overlay close control so users are never trapped.
        final class UnloadedEngine: Engine {
            private let base = FakeEngine()
            func boot(database: String) -> Bool { base.boot(database: database) }
            func open(database: String) -> Bool { base.open(database: database) }
            func notice() -> String { base.notice() }
            func error() -> String { base.error() }
            func onExchange(_ answer: @escaping (String) -> String) { base.onExchange(answer) }
            func call(_ entry: String, _ input: String) -> String? {
                if entry == "render", input.contains("\"screen\":\"unloaded_screen\"") { return nil }
                return base.call(entry, input)
            }
        }
        let unloadedHost = AppHost(
            engine: UnloadedEngine(),
            root: Route("home"),
            views: views,
            store: { _ in AppHost.Store(database: "", endpoint: "") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        XCTAssertNil(unloadedHost.screens[Route("unloaded_screen")])
        var dismissedUnloaded = false
        var unloadedApplied = AppliedCoverClose(placement: .none, hook: nil)
        let (unloadedWindow, _) = hostInWindow(
            SheetView(
                route: Route("unloaded_screen"),
                host: unloadedHost,
                site: nil,
                views: views,
                theme: .system,
                close: "Cancel",
                onClose: { dismissedUnloaded = true }
            )
            .onPreferenceChange(AppliedCoverCloseKey.self) { unloadedApplied = $0 },
            width: 420,
            height: 260,
            fixedHeight: true
        )
        defer { unloadedWindow.orderOut(nil) }
        pump(unloadedHost, rounds: 4)
        XCTAssertNil(unloadedHost.screens[Route("unloaded_screen")])
        XCTAssertEqual(unloadedApplied.placement, .overlay("Cancel"))
        try XCTUnwrap(unloadedApplied.hook).perform()
        XCTAssertTrue(dismissedUnloaded)

        // 5. Linked cover with empty close label attaches no close control.
        var noCloseApplied = AppliedCoverClose(placement: .none, hook: nil)
        let (noCloseWindow, _) = hostInWindow(
            CoverRouteHost(
                route: Route.view("DirectSwift"),
                host: host,
                theme: .system,
                close: "",
                onClose: { XCTFail("Empty close label should not invoke onClose") }
            )
            .onPreferenceChange(AppliedCoverCloseKey.self) { noCloseApplied = $0 },
            width: 420,
            height: 260,
            fixedHeight: true
        )
        defer { noCloseWindow.orderOut(nil) }
        pump(host, rounds: 6)
        XCTAssertEqual(noCloseApplied.placement, .none)
        XCTAssertNil(noCloseApplied.hook)

        // 6. Non-wrapped inline split-navigation cover preserves overlay dismiss control when close is non-empty.
        let inlineSplitNode = node("full-screen", text: "Workspace", props: ["close": "Leave"], children: [
            node("split-navigation", props: ["visibility": "all"], children: [
                node("split-sidebar", children: [node("text", text: "Sidebar")]),
                node("split-detail", children: [node("text", text: "Detail")]),
            ]),
        ])
        var dismissedInlineSplit = false
        var inlineSplitApplied = AppliedCoverClose(placement: .none, hook: nil)
        let (inlineSplitWindow, _) = hostInWindow(
            InlineCoverHost(
                node: inlineSplitNode,
                route: host.root,
                host: host,
                theme: .system,
                close: "Leave",
                onClose: { dismissedInlineSplit = true }
            )
            .onPreferenceChange(AppliedCoverCloseKey.self) { inlineSplitApplied = $0 },
            width: 560,
            height: 320,
            fixedHeight: true
        )
        defer { inlineSplitWindow.orderOut(nil) }
        pump(host, rounds: 8)
        XCTAssertEqual(inlineSplitApplied.placement, .overlay("Leave"))
        try XCTUnwrap(inlineSplitApplied.hook).perform()
        XCTAssertTrue(dismissedInlineSplit, "Invoking inline split-navigation cover dismiss control must call onClose")

        // 7. Non-wrapped inline split-navigation cover with empty close omits the dismiss control.
        var inlineNoCloseApplied = AppliedCoverClose(placement: .none, hook: nil)
        let (inlineNoCloseWindow, _) = hostInWindow(
            InlineCoverHost(
                node: inlineSplitNode,
                route: host.root,
                host: host,
                theme: .system,
                close: "",
                onClose: nil
            )
            .onPreferenceChange(AppliedCoverCloseKey.self) { inlineNoCloseApplied = $0 },
            width: 560,
            height: 320,
            fixedHeight: true
        )
        defer { inlineNoCloseWindow.orderOut(nil) }
        pump(host, rounds: 6)
        XCTAssertEqual(inlineNoCloseApplied.placement, .none)
        XCTAssertNil(inlineNoCloseApplied.hook)

        // 8. Wrapped inline cover attaches .cancellationAction toolbar close control and invokes onClose.
        let inlineTextNode = node("full-screen", text: "Preview", props: ["close": "Close"], children: [
            node("text", text: "Hello cover"),
        ])
        var dismissedInlineText = false
        var inlineTextApplied = AppliedCoverClose(placement: .none, hook: nil)
        let (inlineTextWindow, _) = hostInWindow(
            InlineCoverHost(
                node: inlineTextNode,
                route: host.root,
                host: host,
                theme: .system,
                close: "Close",
                onClose: { dismissedInlineText = true }
            )
            .onPreferenceChange(AppliedCoverCloseKey.self) { inlineTextApplied = $0 },
            width: 420,
            height: 260,
            fixedHeight: true
        )
        defer { inlineTextWindow.orderOut(nil) }
        pump(host, rounds: 6)
        XCTAssertEqual(inlineTextApplied.placement, .toolbar("Close"))
        try XCTUnwrap(inlineTextApplied.hook).perform()
        XCTAssertTrue(dismissedInlineText)
    }

    @MainActor
    func testInlineFullScreenCoverNavigationStackPushesSheetsAndTracksVisitedRoutes() throws {
        let engine = SplitScreenEngine()
        engine.serve("detail", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Detail"], [
                Self.jsonNode("text", text: "Pushed detail"),
            ]),
        ]))
        engine.serve("alternate", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Alternate"], [
                Self.jsonNode("text", text: "Replaced detail"),
            ]),
        ]))
        engine.serve("modal", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Modal"], [
                Self.jsonNode("text", text: "Nested sheet"),
            ]),
        ]))

        var capturedOpens: Opens?
        var splitOpens: Opens?
        var views = Screens()
        views.register("InlineOpensProbe") { _, _ in SplitOpensProbe { capturedOpens = $0 } }
        views.register("InlineSplitOpensProbe") { _, _ in SplitOpensProbe { splitOpens = $0 } }

        let host = makeSplitHost(engine: engine, views: views)
        host.start()
        host.settle()

        // Inline cover wrapped in NavigationStack exposes Opens, pushes Route destinations,
        // presents nested sheets, replaces pushed routes, and evicts all visited routes on disappear.
        let inlineNode = node("full-screen", text: "Preview", props: ["close": "Done"], children: [
            node("text", text: "Inline header"),
            node("swift", text: "InlineOpensProbe"),
        ])

        let (window, hosting) = hostInWindow(
            InlineCoverHost(
                node: inlineNode,
                route: host.root,
                host: host,
                theme: .system,
                close: "Done",
                onClose: {}
            ),
            width: 480,
            height: 320,
            fixedHeight: true
        )
        defer { window.orderOut(nil) }
        pump(host, rounds: 8)

        let opens = try XCTUnwrap(capturedOpens, "Inline full_screen cover must expose \\.opens environment")
        let pushed = Route("detail", ["id": "1"])
        let replaced = Route("alternate", ["id": "2"])
        let nestedSheet = Route("modal", ["id": "3"])

        engine.calls = []
        try XCTUnwrap(opens.push)(pushed)
        pump(host, rounds: 8)
        XCTAssertNotNil(host.screens[pushed], "Pushing a Route inside inline full_screen cover must register and render it")
        XCTAssertEqual(engine.calls.filter { $0 == "action detail id=1 open" }.count, 1, "\(engine.calls)")

        engine.calls = []
        try XCTUnwrap(opens.replace)(replaced)
        pump(host, rounds: 8)
        XCTAssertNil(host.screens[pushed], "Replacing pushed route in inline cover must evict the previous route")
        XCTAssertNotNil(host.screens[replaced], "Replacing pushed route in inline cover must register and render the new route")
        XCTAssertEqual(engine.calls.filter { $0 == "action alternate id=2 open" }.count, 1, "\(engine.calls)")

        engine.calls = []
        try XCTUnwrap(opens.sheet)(nestedSheet)
        pump(host, rounds: 8)
        XCTAssertNotNil(host.screens[nestedSheet], "Presenting a nested sheet from inline full_screen cover must register and render it")
        XCTAssertEqual(engine.calls.filter { $0 == "action modal id=3 open" }.count, 1, "\(engine.calls)")

        // Dismissing the nested sheet and tearing down the inline cover evicts all visited routes cleanly.
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        hosting.rootView = AnyView(EmptyView())
        hosting.layoutSubtreeIfNeeded()
        pump(host, rounds: 8)
        XCTAssertNil(host.screens[replaced], "Tearing down inline cover must evict pushed routes")
        XCTAssertNil(host.screens[nestedSheet], "Tearing down inline cover must evict nested sheet routes")

        // Non-wrapped inline split-navigation cover also inherits Opens.sheet from ModalPresentation.
        let inlineSplitNode = node("full-screen", text: "Split", props: ["close": "Done"], children: [
            node("split-navigation", props: ["visibility": "all"], children: [
                node("split-sidebar", children: [node("swift", text: "InlineSplitOpensProbe")]),
                node("split-detail", children: [node("text", text: "Detail")]),
            ]),
        ])
        let (splitWindow, splitHosting) = hostInWindow(
            InlineCoverHost(
                node: inlineSplitNode,
                route: host.root,
                host: host,
                theme: .system,
                close: "Done",
                onClose: {}
            ),
            width: 560,
            height: 320,
            fixedHeight: true
        )
        defer {
            if let sheet = splitWindow.attachedSheet { splitWindow.endSheet(sheet) }
            splitWindow.orderOut(nil)
        }
        pump(host, rounds: 8)

        let capturedSplitOpens = try XCTUnwrap(splitOpens)
        let splitModal = Route("modal", ["id": "split"])
        engine.calls = []
        try XCTUnwrap(capturedSplitOpens.sheet)(splitModal)
        pump(host, rounds: 8)
        XCTAssertNotNil(host.screens[splitModal], "Nested sheet inside inline split-navigation cover must register on AppHost.visited")
        XCTAssertEqual(engine.calls.filter { $0 == "action modal id=split open" }.count, 1, "\(engine.calls)")

        if let sheet = splitWindow.attachedSheet { splitWindow.endSheet(sheet) }
        splitHosting.rootView = AnyView(EmptyView())
        splitHosting.layoutSubtreeIfNeeded()
        pump(host, rounds: 8)
        XCTAssertNil(host.screens[splitModal])
    }
    #endif

    // MARK: - Helpers

    @MainActor
    private func makeHost(server: URL? = nil) -> AppHost {
        let host = AppHost(
            engine: FakeEngine(),
            root: Route("more"),
            views: Screens(),
            store: { _ in AppHost.Store(database: "", endpoint: "") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        if let server {
            host.site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        }
        return host
    }

    private func node(
        _ kind: String,
        id: String = "",
        text: String = "",
        action: String = "",
        params: [String: String] = [:],
        args: [String: String] = [:],
        props: [String: String] = [:],
        children: [Node] = []
    ) -> Node {
        Node(kind: kind, id: id, text: text, action: action, params: params, args: args, props: props, children: children)
    }

    private func makePNG(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())

        let out = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return out as Data
    }

    private nonisolated static func isMainThreadNow() -> Bool {
        Thread.isMainThread
    }

    private final class LockedBox<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value

        init(_ initial: Value) {
            self.value = initial
        }

        func get() -> Value {
            lock.withLock { value }
        }

        func set(_ next: Value) {
            lock.withLock { value = next }
        }

        func exchange(_ next: Value) -> Value {
            lock.withLock {
                let previous = value
                value = next
                return previous
            }
        }
    }

    private final class AsyncGate<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var started = false
        private var cancelled = false
        private var startWaiters: [CheckedContinuation<Void, Never>] = []
        private var cancelWaiters: [CheckedContinuation<Void, Never>] = []
        private var valueContinuation: CheckedContinuation<Result<Value, Error>, Never>?
        private var pendingResult: Result<Value, Error>?

        var wasCancelled: Bool { lock.withLock { cancelled } }

        func waitUntilStarted() async {
            await withCheckedContinuation { continuation in
                let alreadyStarted = lock.withLock { () -> Bool in
                    if started { return true }
                    startWaiters.append(continuation)
                    return false
                }
                if alreadyStarted { continuation.resume() }
            }
        }

        func waitUntilCancelled() async {
            await withCheckedContinuation { continuation in
                let alreadyCancelled = lock.withLock { () -> Bool in
                    if cancelled { return true }
                    cancelWaiters.append(continuation)
                    return false
                }
                if alreadyCancelled { continuation.resume() }
            }
        }

        func wait() async throws -> Value {
            let result: Result<Value, Error> = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let (immediate, waiters): (Result<Value, Error>?, [CheckedContinuation<Void, Never>]) = lock.withLock {
                        started = true
                        let ready = startWaiters
                        startWaiters = []
                        if let result = pendingResult {
                            pendingResult = nil
                            return (result, ready)
                        }
                        valueContinuation = continuation
                        return (nil, ready)
                    }
                    for waiter in waiters { waiter.resume() }
                    if let immediate { continuation.resume(returning: immediate) }
                }
            } onCancel: {
                let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                    cancelled = true
                    let ready = cancelWaiters
                    cancelWaiters = []
                    return ready
                }
                for waiter in waiters { waiter.resume() }
            }
            return try result.get()
        }

        func resume(returning value: Value) {
            resume(with: .success(value))
        }

        func resume(throwing error: Error) {
            resume(with: .failure(error))
        }

        private func resume(with result: Result<Value, Error>) {
            let continuation = lock.withLock { () -> CheckedContinuation<Result<Value, Error>, Never>? in
                if let existing = valueContinuation {
                    valueContinuation = nil
                    return existing
                }
                pendingResult = result
                return nil
            }
            continuation?.resume(returning: result)
        }
    }

    @MainActor
    private final class ManualReorderScheduler {
        final class Entry: @unchecked Sendable {
            let delay: TimeInterval
            let action: @MainActor @Sendable () -> Void
            private let lock = NSLock()
            private var isCancelled = false

            init(delay: TimeInterval, action: @escaping @MainActor @Sendable () -> Void) {
                self.delay = delay
                self.action = action
            }

            var cancelled: Bool { lock.withLock { isCancelled } }
            func cancel() { lock.withLock { isCancelled = true } }
        }

        private(set) var entries: [Entry] = []

        func schedule(_ delay: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> @Sendable () -> Void {
            let entry = Entry(delay: delay, action: action)
            entries.append(entry)
            return { entry.cancel() }
        }
    }
}

private final class MoreModelStubResponder: @unchecked Sendable {
    private let lock = NSLock()
    private weak var proto: MoreModelStubURLProtocol?
    private var stopHandler: (@Sendable () -> Void)?
    private var stopped = false

    init(_ proto: MoreModelStubURLProtocol) {
        self.proto = proto
    }

    func finish(response: URLResponse, data: Data) {
        let target = lock.withLock { () -> MoreModelStubURLProtocol? in
            guard !stopped else { return nil }
            return proto
        }
        guard let target, let client = target.client else { return }
        client.urlProtocol(target, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty {
            client.urlProtocol(target, didLoad: data)
        }
        client.urlProtocolDidFinishLoading(target)
    }

    func onStop(_ handler: @escaping @Sendable () -> Void) {
        let alreadyStopped = lock.withLock { () -> Bool in
            if stopped { return true }
            stopHandler = handler
            return false
        }
        if alreadyStopped { handler() }
    }

    func markStopped() {
        let handler = lock.withLock { () -> (@Sendable () -> Void)? in
            stopped = true
            let pending = stopHandler
            stopHandler = nil
            return pending
        }
        handler?()
    }
}

private final class MoreModelStubRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [String: MoreModelStubURLProtocol.Handler] = [:]

    func register(host: String, handler: @escaping MoreModelStubURLProtocol.Handler) {
        lock.withLock { handlers[host] = handler }
    }

    func unregister(host: String) {
        _ = lock.withLock { handlers.removeValue(forKey: host) }
    }

    func hasHandler(for host: String) -> Bool {
        lock.withLock { handlers[host] != nil }
    }

    func handler(for host: String) -> MoreModelStubURLProtocol.Handler? {
        lock.withLock { handlers[host] }
    }
}

private final class MoreModelStubURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest, MoreModelStubResponder) -> Void

    private static let registry = MoreModelStubRegistry()
    private let lock = NSLock()
    private var responder: MoreModelStubResponder?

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
        let responder = MoreModelStubResponder(self)
        lock.withLock { self.responder = responder }
        handler(request, responder)
    }

    override func stopLoading() {
        let active = lock.withLock { () -> MoreModelStubResponder? in
            let current = responder
            responder = nil
            return current
        }
        active?.markStopped()
    }
}
