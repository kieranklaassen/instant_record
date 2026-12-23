import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import InstantRecordNative

final class FileDialogModifiersTests: XCTestCase {
    private final class LockedBox<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: Value

        init(_ initial: Value) {
            self.storage = initial
        }

        func withValue<T>(_ body: (inout Value) -> T) -> T {
            lock.withLock { body(&storage) }
        }
    }

    private final class BackgroundHookGate: @unchecked Sendable {
        private let lock = NSLock()
        private var entered = false
        private var enterWaiters: [CheckedContinuation<Void, Never>] = []
        private let release = DispatchSemaphore(value: 0)
        private var released = false

        func waitUntilEntered() async {
            await withCheckedContinuation { continuation in
                let alreadyEntered = lock.withLock { () -> Bool in
                    if entered { return true }
                    enterWaiters.append(continuation)
                    return false
                }
                if alreadyEntered { continuation.resume() }
            }
        }

        func pause() {
            let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                entered = true
                let ready = enterWaiters
                enterWaiters = []
                return ready
            }
            for waiter in waiters { waiter.resume() }
            release.wait()
        }

        func resume() {
            let shouldSignal = lock.withLock { () -> Bool in
                guard !released else { return false }
                released = true
                return true
            }
            if shouldSignal {
                release.signal()
            }
        }
    }

    private struct SampleError: LocalizedError {
        let errorDescription: String?
    }

    @MainActor
    private func makeHost(engine: FakeEngine = FakeEngine(), views: Screens = Screens()) -> AppHost {
        AppHost(
            engine: engine,
            root: Route("files"),
            views: views,
            store: { _ in AppHost.Store(database: "", endpoint: "") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
    }

    // MARK: - file-importer Parser Parity & Plan Resolution

    func testFileImporterSpecMatchesRubyVocabularyValidation() {
        XCTAssertEqual(
            FileDialogModifiers.fileImporterSpec("$importing; plain-text; imported"),
            FileDialogModifiers.FileImporterSpec(
                presented: "importing",
                contentTypes: [.plainText],
                allowsMultipleSelection: false,
                action: "imported"
            )
        )
        XCTAssertEqual(
            FileDialogModifiers.fileImporterSpec("$open ; json, csv, pdf ; multiple ; local:set imported yes"),
            FileDialogModifiers.FileImporterSpec(
                presented: "open",
                contentTypes: [.json, .csv, .pdf],
                allowsMultipleSelection: true,
                action: "local:set imported yes"
            )
        )
        XCTAssertEqual(
            FileDialogModifiers.fileImporterSpec("$open; data, item, folder; single; picked"),
            FileDialogModifiers.FileImporterSpec(
                presented: "open",
                contentTypes: [.data, .item, .folder],
                allowsMultipleSelection: false,
                action: "picked"
            )
        )

        for contentType in FileDialogModifiers.FileContentType.allCases {
            XCTAssertNotNil(
                FileDialogModifiers.fileImporterSpec("$open; \(contentType.rawValue); imported"),
                "expected fileImporterSpec to accept content type \(contentType.rawValue)"
            )
        }

        let invalid = [
            "",
            "   ",
            " $open; json; act",
            "$open; json; act ",
            "\u{00A0}$open; json; act",
            "$open; json; act\u{00A0}",
            "$open; json; act\u{2003}",
            "$open\n; json; act",
            "$open; json\r; act",
            "$open; json\u{000B}; act",
            "$open; json\u{000C}; act",
            "$open; json\u{0085}; act",
            "$open; json\u{2028}; act",
            "$open; json\u{2029}; act",
            "open; json; act",
            "$; json; act",
            "$ ; json; act",
            "$bad name; json; act",
            "$bad\u{00A0}name; json; act",
            "$open; json",
            "$open; ; act",
            "$open; json, ; act",
            "$open; , json; act",
            "$open; json, json; act",
            "$open; unknown; act",
            "$open; JSON; act",
            "$open; json; multi; act",
            "$open; json; ; act",
            "$open; json;",
            "$open; json;   ",
            "$open; json; \u{00A0}",
            "$open; json; multiple; act; extra",
        ]
        for raw in invalid {
            XCTAssertNil(
                FileDialogModifiers.fileImporterSpec(raw),
                "expected fileImporterSpec to reject \(raw.debugDescription)"
            )
        }
    }

    func testFileImporterStylePlanResolvesLastValidEntry() {
        let entries: [(name: String, value: String)] = [
            ("file-importer", "$a; plain-text; first"),
            ("file-importer", "$b; json, csv; multiple; second"),
            ("file-importer", "$bad; unknown; third"),
        ]
        let plan = FileDialogModifiers.FileImporterStylePlan.resolve(from: entries)
        XCTAssertEqual(
            plan,
            FileDialogModifiers.FileImporterStylePlan(
                spec: FileDialogModifiers.FileImporterSpec(
                    presented: "b",
                    contentTypes: [.json, .csv],
                    allowsMultipleSelection: true,
                    action: "second"
                ),
                anchorIndex: 1
            )
        )
        XCTAssertNil(FileDialogModifiers.FileImporterStylePlan.resolve(from: [("file-importer", "invalid")]))
    }

    // MARK: - file-importer Safe File Reading & Handlers

    func testReadImportedURLsHandlesTextBinaryDirectoriesLimitsAndErrorsSafely() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("instant-record-importer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let textFile = dir.appendingPathComponent("note.txt")
        try "Hello café ☕".write(to: textFile, atomically: true, encoding: .utf8)

        let jsonFile = dir.appendingPathComponent("data.json")
        try #"{"ok":true}"#.write(to: jsonFile, atomically: true, encoding: .utf8)

        let largeFile = dir.appendingPathComponent("large.txt")
        try String(repeating: "a", count: 64).write(to: largeFile, atomically: true, encoding: .utf8)

        let invalidUTF8File = dir.appendingPathComponent("bad-utf8.txt")
        try Data([0xFF, 0xFE, 0xFD]).write(to: invalidUTF8File)

        let binaryFile = dir.appendingPathComponent("pixel.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: binaryFile)

        let subDir = dir.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)

        let missingFile = dir.appendingPathComponent("does-not-exist.txt")

        let payload = FileDialogModifiers.readImportedURLs(
            [textFile, jsonFile, largeFile, invalidUTF8File, binaryFile, subDir, missingFile],
            maxInlineTextBytes: 32
        )

        XCTAssertEqual(payload["status"], "ok")
        XCTAssertEqual(payload["count"], "7")
        XCTAssertEqual(payload["name"], "note.txt")
        XCTAssertEqual(payload["text"], "Hello café ☕")
        XCTAssertEqual(payload["content_type"], UTType.plainText.identifier)
        XCTAssertNil(payload["error"])

        let filesData = try XCTUnwrap(payload["files"]?.data(using: .utf8))
        let files = try XCTUnwrap(JSONSerialization.jsonObject(with: filesData) as? [[String: Any]])
        XCTAssertEqual(files.count, 7)

        XCTAssertEqual(files[0]["name"] as? String, "note.txt")
        XCTAssertEqual(files[0]["text"] as? String, "Hello café ☕")
        XCTAssertEqual(files[0]["truncated"] as? Bool, false)
        XCTAssertEqual(files[0]["is_directory"] as? Bool, false)

        XCTAssertEqual(files[1]["name"] as? String, "data.json")
        XCTAssertEqual(files[1]["text"] as? String, #"{"ok":true}"#)

        XCTAssertEqual(files[2]["name"] as? String, "large.txt")
        XCTAssertNil(files[2]["text"])
        XCTAssertEqual(files[2]["truncated"] as? Bool, true)

        XCTAssertEqual(files[3]["name"] as? String, "bad-utf8.txt")
        XCTAssertNil(files[3]["text"])

        XCTAssertEqual(files[4]["name"] as? String, "pixel.png")
        XCTAssertNil(files[4]["text"])
        XCTAssertEqual(files[4]["size"] as? Int, 4)

        XCTAssertEqual(files[5]["name"] as? String, "folder")
        XCTAssertEqual(files[5]["is_directory"] as? Bool, true)
        XCTAssertNil(files[5]["text"])

        XCTAssertEqual(files[6]["name"] as? String, "does-not-exist.txt")
        XCTAssertNotNil(files[6]["error"] as? String)
    }

    func testReadImportedURLsFollowsSymlinksForRegularFilesAndDirectories() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("instant-record-importer-symlinks-\(UUID().uuidString)", isDirectory: true)
        let nested = dir.appendingPathComponent("deep/nested/subdir", isDirectory: true)
        let folder = dir.appendingPathComponent("real-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let smallTarget = nested.appendingPathComponent("real-note.txt")
        try "ok".write(to: smallTarget, atomically: true, encoding: .utf8)
        let smallLink = dir.appendingPathComponent("small-link.txt")
        try FileManager.default.createSymbolicLink(
            atPath: smallLink.path,
            withDestinationPath: "deep/nested/subdir/real-note.txt"
        )

        let largeTarget = dir.appendingPathComponent("big.txt")
        try String(repeating: "x", count: 64).write(to: largeTarget, atomically: true, encoding: .utf8)
        let largeLink = dir.appendingPathComponent("large-link.txt")
        try FileManager.default.createSymbolicLink(atPath: largeLink.path, withDestinationPath: "big.txt")

        let binaryTarget = nested.appendingPathComponent("pixel.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: binaryTarget)
        let binaryLink = dir.appendingPathComponent("pixel-link.png")
        try FileManager.default.createSymbolicLink(
            atPath: binaryLink.path,
            withDestinationPath: "deep/nested/subdir/pixel.png"
        )

        let dirLink = dir.appendingPathComponent("dir-link")
        try FileManager.default.createSymbolicLink(at: dirLink, withDestinationURL: folder)

        let dirLinkWithTextExt = dir.appendingPathComponent("dir-link.txt")
        try FileManager.default.createSymbolicLink(at: dirLinkWithTextExt, withDestinationURL: folder)

        let danglingLink = dir.appendingPathComponent("dangling.txt")
        try FileManager.default.createSymbolicLink(atPath: danglingLink.path, withDestinationPath: "missing.txt")

        let loopLink = dir.appendingPathComponent("loop.txt")
        try FileManager.default.createSymbolicLink(atPath: loopLink.path, withDestinationPath: "loop.txt")

        let noExtLinkToText = dir.appendingPathComponent("alias-without-ext")
        try FileManager.default.createSymbolicLink(at: noExtLinkToText, withDestinationURL: smallTarget)

        let noExtTarget = dir.appendingPathComponent("plain-without-ext")
        try "hello-no-ext".write(to: noExtTarget, atomically: true, encoding: .utf8)
        let textExtLinkToNoExt = dir.appendingPathComponent("alias-with-ext.txt")
        try FileManager.default.createSymbolicLink(at: textExtLinkToNoExt, withDestinationURL: noExtTarget)

        let payload = FileDialogModifiers.readImportedURLs(
            [smallLink, largeLink, binaryLink, dirLink, dirLinkWithTextExt, danglingLink, loopLink, noExtLinkToText, textExtLinkToNoExt],
            maxInlineTextBytes: 32
        )

        XCTAssertEqual(payload["status"], "ok")
        XCTAssertEqual(payload["count"], "9")
        XCTAssertEqual(payload["name"], "small-link.txt")
        XCTAssertEqual(payload["size"], "2")
        XCTAssertEqual(payload["content_type"], UTType.plainText.identifier)
        XCTAssertEqual(payload["text"], "ok")
        XCTAssertNil(payload["error"])

        let filesData = try XCTUnwrap(payload["files"]?.data(using: .utf8))
        let files = try XCTUnwrap(JSONSerialization.jsonObject(with: filesData) as? [[String: Any]])
        XCTAssertEqual(files.count, 9)

        XCTAssertEqual(files[0]["name"] as? String, "small-link.txt")
        XCTAssertEqual(files[0]["size"] as? Int, 2)
        XCTAssertEqual(files[0]["content_type"] as? String, UTType.plainText.identifier)
        XCTAssertEqual(files[0]["is_directory"] as? Bool, false)
        XCTAssertEqual(files[0]["text"] as? String, "ok")
        XCTAssertEqual(files[0]["truncated"] as? Bool, false)
        XCTAssertNil(files[0]["error"])

        XCTAssertEqual(files[1]["name"] as? String, "large-link.txt")
        XCTAssertEqual(files[1]["size"] as? Int, 64)
        XCTAssertEqual(files[1]["content_type"] as? String, UTType.plainText.identifier)
        XCTAssertEqual(files[1]["is_directory"] as? Bool, false)
        XCTAssertNil(files[1]["text"])
        XCTAssertEqual(files[1]["truncated"] as? Bool, true)
        XCTAssertNil(files[1]["error"])

        XCTAssertEqual(files[2]["name"] as? String, "pixel-link.png")
        XCTAssertEqual(files[2]["size"] as? Int, 4)
        XCTAssertEqual(files[2]["content_type"] as? String, UTType.png.identifier)
        XCTAssertEqual(files[2]["is_directory"] as? Bool, false)
        XCTAssertNil(files[2]["text"])
        XCTAssertNil(files[2]["error"])

        XCTAssertEqual(files[3]["name"] as? String, "dir-link")
        XCTAssertEqual(files[3]["is_directory"] as? Bool, true)
        XCTAssertEqual(files[3]["size"] as? Int, 0)
        XCTAssertEqual(files[3]["content_type"] as? String, UTType.folder.identifier)
        XCTAssertNil(files[3]["text"])
        XCTAssertNil(files[3]["error"])

        XCTAssertEqual(files[4]["name"] as? String, "dir-link.txt")
        XCTAssertEqual(files[4]["is_directory"] as? Bool, true)
        XCTAssertEqual(files[4]["size"] as? Int, 0)
        XCTAssertEqual(files[4]["content_type"] as? String, UTType.folder.identifier)
        XCTAssertNil(files[4]["text"])
        XCTAssertNil(files[4]["error"])

        XCTAssertEqual(files[5]["name"] as? String, "dangling.txt")
        XCTAssertEqual(files[5]["is_directory"] as? Bool, false)
        XCTAssertEqual(files[5]["size"] as? Int, 0)
        XCTAssertNil(files[5]["text"])
        XCTAssertNotNil(files[5]["error"] as? String)

        XCTAssertEqual(files[6]["name"] as? String, "loop.txt")
        XCTAssertEqual(files[6]["is_directory"] as? Bool, false)
        XCTAssertEqual(files[6]["size"] as? Int, 0)
        XCTAssertNil(files[6]["text"])
        XCTAssertNotNil(files[6]["error"] as? String)

        XCTAssertEqual(files[7]["name"] as? String, "alias-without-ext")
        XCTAssertEqual(files[7]["size"] as? Int, 2)
        XCTAssertEqual(files[7]["content_type"] as? String, UTType.plainText.identifier)
        XCTAssertEqual(files[7]["text"] as? String, "ok")
        XCTAssertEqual(files[7]["truncated"] as? Bool, false)
        XCTAssertNil(files[7]["error"])

        XCTAssertEqual(files[8]["name"] as? String, "alias-with-ext.txt")
        XCTAssertEqual(files[8]["size"] as? Int, 12)
        XCTAssertEqual(files[8]["content_type"] as? String, UTType.plainText.identifier)
        XCTAssertEqual(files[8]["text"] as? String, "hello-no-ext")
        XCTAssertEqual(files[8]["truncated"] as? Bool, false)
        XCTAssertNil(files[8]["error"])
    }

    func testReadImportedURLsRejectsNonRegularFilesWithoutBlockingAndHandlesByteLimitBounds() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("instant-record-importer-nonreg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fifoFile = dir.appendingPathComponent("stream.txt")
        XCTAssertEqual(mkfifo(fifoFile.path, 0o600), 0)

        let fifoLink = dir.appendingPathComponent("stream-link.txt")
        try FileManager.default.createSymbolicLink(at: fifoLink, withDestinationURL: fifoFile)

        let devZeroLink = dir.appendingPathComponent("zero.txt")
        try FileManager.default.createSymbolicLink(atPath: devZeroLink.path, withDestinationPath: "/dev/zero")

        let remoteURL = try XCTUnwrap(URL(string: "https://example.com/note.txt"))

        let nonRegPayload = FileDialogModifiers.readImportedURLs([fifoFile, fifoLink, devZeroLink, remoteURL])
        XCTAssertEqual(nonRegPayload["status"], "ok")
        XCTAssertEqual(nonRegPayload["count"], "4")
        XCTAssertNotNil(nonRegPayload["error"])
        XCTAssertNil(nonRegPayload["text"])

        let nonRegData = try XCTUnwrap(nonRegPayload["files"]?.data(using: .utf8))
        let nonRegFiles = try XCTUnwrap(JSONSerialization.jsonObject(with: nonRegData) as? [[String: Any]])
        XCTAssertEqual(nonRegFiles.count, 4)
        for entry in nonRegFiles {
            XCTAssertEqual(entry["is_directory"] as? Bool, false)
            XCTAssertEqual(entry["size"] as? Int, 0)
            XCTAssertNil(entry["text"])
            XCTAssertNotNil(entry["error"] as? String)
        }

        let smallFile = dir.appendingPathComponent("small.txt")
        try "hi".write(to: smallFile, atomically: true, encoding: .utf8)

        let emptyFile = dir.appendingPathComponent("empty.txt")
        try "".write(to: emptyFile, atomically: true, encoding: .utf8)

        let maxLimitPayload = FileDialogModifiers.readImportedURLs([smallFile], maxInlineTextBytes: Int.max)
        XCTAssertEqual(maxLimitPayload["status"], "ok")
        XCTAssertEqual(maxLimitPayload["text"], "hi")
        XCTAssertEqual(maxLimitPayload["size"], "2")
        XCTAssertNil(maxLimitPayload["error"])

        let zeroLimitPayload = FileDialogModifiers.readImportedURLs([emptyFile, smallFile], maxInlineTextBytes: 0)
        let zeroData = try XCTUnwrap(zeroLimitPayload["files"]?.data(using: .utf8))
        let zeroFiles = try XCTUnwrap(JSONSerialization.jsonObject(with: zeroData) as? [[String: Any]])
        XCTAssertEqual(zeroFiles[0]["text"] as? String, "")
        XCTAssertEqual(zeroFiles[0]["truncated"] as? Bool, false)
        XCTAssertNil(zeroFiles[1]["text"])
        XCTAssertEqual(zeroFiles[1]["truncated"] as? Bool, true)

        let negativeLimitPayload = FileDialogModifiers.readImportedURLs([emptyFile, smallFile], maxInlineTextBytes: -5)
        let negData = try XCTUnwrap(negativeLimitPayload["files"]?.data(using: .utf8))
        let negFiles = try XCTUnwrap(JSONSerialization.jsonObject(with: negData) as? [[String: Any]])
        XCTAssertEqual(negFiles[0]["text"] as? String, "")
        XCTAssertEqual(negFiles[0]["truncated"] as? Bool, false)
        XCTAssertNil(negFiles[1]["text"])
        XCTAssertEqual(negFiles[1]["truncated"] as? Bool, true)

        let multiChunkText = String(repeating: "a", count: 20 * 1024)
        let multiChunkFile = dir.appendingPathComponent("multi-chunk.txt")
        try multiChunkText.write(to: multiChunkFile, atomically: true, encoding: .utf8)

        let exactPayload = FileDialogModifiers.readImportedURLs([multiChunkFile], maxInlineTextBytes: 20 * 1024)
        XCTAssertEqual(exactPayload["text"], multiChunkText)
        XCTAssertEqual(exactPayload["size"], String(20 * 1024))
        XCTAssertNil(exactPayload["error"])

        let overByOnePayload = FileDialogModifiers.readImportedURLs([multiChunkFile], maxInlineTextBytes: 20 * 1024 - 1)
        XCTAssertNil(overByOnePayload["text"])
        let overData = try XCTUnwrap(overByOnePayload["files"]?.data(using: .utf8))
        let overFiles = try XCTUnwrap(JSONSerialization.jsonObject(with: overData) as? [[String: Any]])
        XCTAssertEqual(overFiles[0]["truncated"] as? Bool, true)
    }

    @MainActor
    func testFileImporterHandleDeliversSuccessErrorAndCancelOnMainActor() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("instant-record-importer-handle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("hello.txt")
        try "hi".write(to: file, atomically: true, encoding: .utf8)

        let spec = try XCTUnwrap(FileDialogModifiers.fileImporterSpec("$importing; plain-text; imported"))

        let successExp = expectation(description: "success delivered on MainActor")
        var successPayload: [String: String]?
        var onMain = false
        spec.handle(result: .success([file])) { action, payload in
            XCTAssertEqual(action, "imported")
            onMain = Thread.isMainThread
            successPayload = payload
            successExp.fulfill()
        }
        wait(for: [successExp], timeout: 2.0)
        XCTAssertTrue(onMain)
        XCTAssertEqual(successPayload?["status"], "ok")
        XCTAssertEqual(successPayload?["name"], "hello.txt")
        XCTAssertEqual(successPayload?["text"], "hi")

        let errorExp = expectation(description: "error delivered on MainActor")
        var errorPayload: [String: String]?
        spec.handle(result: .failure(SampleError(errorDescription: "Permission denied"))) { _, payload in
            errorPayload = payload
            errorExp.fulfill()
        }
        wait(for: [errorExp], timeout: 2.0)
        XCTAssertEqual(errorPayload?["status"], "error")
        XCTAssertEqual(errorPayload?["error"], "Permission denied")
        XCTAssertEqual(errorPayload?["count"], "0")

        let cancelExp = expectation(description: "cancel delivered on MainActor")
        var cancelPayload: [String: String]?
        spec.handleCancellation { _, payload in
            cancelPayload = payload
            cancelExp.fulfill()
        }
        wait(for: [cancelExp], timeout: 2.0)
        XCTAssertEqual(cancelPayload, ["status": "cancelled", "count": "0", "files": "[]"])
    }

    @MainActor
    func testFileImporterHandleRunsFileIOOffCooperativePoolAndSkipsWhenPreCancelled() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("instant-record-importer-off-pool-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = dir.appendingPathComponent("first.txt")
        let second = dir.appendingPathComponent("second.txt")
        try "one".write(to: first, atomically: true, encoding: .utf8)
        try "two".write(to: second, atomically: true, encoding: .utf8)

        let spec = try XCTUnwrap(FileDialogModifiers.fileImporterSpec("$importing; plain-text; multiple; imported"))

        // 1. Pre-cancelled handle skips reading any URL and never delivers.
        let preCancelledVisited = LockedBox<[String]>([])
        let preCancelledDelivered = LockedBox<Int>(0)
        let preCancelledTask = spec.handle(
            result: .success([first, second]),
            onBeforeReadURL: { url in
                preCancelledVisited.withValue { $0.append(url.lastPathComponent) }
            },
            perform: { _, _ in
                preCancelledDelivered.withValue { $0 += 1 }
            }
        )
        preCancelledTask.cancel()
        await preCancelledTask.value
        XCTAssertTrue(preCancelledVisited.withValue { $0.isEmpty }, "Pre-cancelled FileImporterSpec.handle must skip reading URLs")
        XCTAssertEqual(preCancelledDelivered.withValue { $0 }, 0)

        // 2. Active handle runs file I/O off the main thread and off Swift's cooperative pool,
        //    and cancellation unblocks task completion immediately via OneShotWaiter without
        //    waiting for a blocked GCD read to resume.
        let gate = BackgroundHookGate()
        defer { gate.resume() }
        let executionContext = LockedBox<(onMain: Bool?, insideSwiftTask: Bool?)>((nil, nil))
        let visited = LockedBox<[String]>([])
        let delivered = LockedBox<[(String, [String: String])]>([])

        let blockedTask = spec.handle(
            result: .success([first, second]),
            onBeforeReadURL: { url in
                visited.withValue { $0.append(url.lastPathComponent) }
                let onMain = Thread.isMainThread
                let insideSwiftTask = withUnsafeCurrentTask { $0 != nil }
                executionContext.withValue { $0 = (onMain, insideSwiftTask) }
                if url == first {
                    gate.pause()
                }
            },
            perform: { action, payload in
                delivered.withValue { $0.append((action, payload)) }
            }
        )
        await gate.waitUntilEntered()

        let observed = executionContext.withValue { $0 }
        XCTAssertEqual(observed.onMain, false, "FileImporterSpec.handle must read URLs off the main thread")
        XCTAssertEqual(observed.insideSwiftTask, false, "FileImporterSpec.handle must offload synchronous file I/O off Swift's cooperative pool")

        let cooperativeProbe = await Task.detached { 42 }.value
        XCTAssertEqual(cooperativeProbe, 42)

        blockedTask.cancel()
        let unblocked = AppHost.OneShotWaiter<Bool>()
        let observer = Task {
            await blockedTask.value
            unblocked.resolve(true)
        }
        let timer = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            unblocked.resolve(false)
        }
        let finishedWhilePaused = await unblocked.wait(cancellingWith: false)
        timer.cancel()
        gate.resume()
        await observer.value

        XCTAssertTrue(finishedWhilePaused, "Cancelling FileImporterSpec.handle must unblock immediately via OneShotWaiter while I/O is paused")
        XCTAssertEqual(visited.withValue { $0 }, ["first.txt"], "Cancelled read must abort before reading subsequent URLs")
        XCTAssertTrue(delivered.withValue { $0.isEmpty })

        // 3. Normal uncancelled read still executes off main / off cooperative pool and delivers on MainActor.
        let normalContext = LockedBox<(onMain: Bool?, insideSwiftTask: Bool?)>((nil, nil))
        let normalDelivered = LockedBox<[(Bool, String, [String: String])]>([])
        let normalTask = spec.handle(
            result: .success([first, second]),
            onBeforeReadURL: { _ in
                normalContext.withValue {
                    $0 = (Thread.isMainThread, withUnsafeCurrentTask { $0 != nil })
                }
            },
            perform: { action, payload in
                normalDelivered.withValue { $0.append((Thread.isMainThread, action, payload)) }
            }
        )
        await normalTask.value
        let normalObserved = normalContext.withValue { $0 }
        XCTAssertEqual(normalObserved.onMain, false)
        XCTAssertEqual(normalObserved.insideSwiftTask, false)
        let normalResults = normalDelivered.withValue { $0 }
        XCTAssertEqual(normalResults.count, 1)
        XCTAssertEqual(normalResults.first?.0, true)
        XCTAssertEqual(normalResults.first?.1, "imported")
        XCTAssertEqual(normalResults.first?.2["status"], "ok")
        XCTAssertEqual(normalResults.first?.2["name"], "first.txt")
        XCTAssertEqual(normalResults.first?.2["text"], "one")
        XCTAssertEqual(normalResults.first?.2["count"], "2")
    }

    func testReadImportedURLsIfActiveAbortsBeforeAndBetweenURLsWhenCancelled() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("instant-record-importer-cancel-loop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = dir.appendingPathComponent("first.txt")
        let second = dir.appendingPathComponent("second.txt")
        let third = dir.appendingPathComponent("third.txt")
        try "one".write(to: first, atomically: true, encoding: .utf8)
        try "two".write(to: second, atomically: true, encoding: .utf8)
        try "three".write(to: third, atomically: true, encoding: .utf8)

        // Already cancelled before loop starts: returns nil and reads zero URLs.
        var preCancelledVisited: [String] = []
        XCTAssertNil(
            FileDialogModifiers.readImportedURLsIfActive(
                [first, second, third],
                isCancelled: { true },
                onBeforeReadURL: { preCancelledVisited.append($0.lastPathComponent) }
            )
        )
        XCTAssertTrue(preCancelledVisited.isEmpty)

        // Cancelled between first.txt and second.txt: third.txt is never visited.
        var midLoopVisited: [String] = []
        var cancelled = false
        XCTAssertNil(
            FileDialogModifiers.readImportedURLsIfActive(
                [first, second, third],
                isCancelled: { cancelled },
                onBeforeReadURL: { url in
                    midLoopVisited.append(url.lastPathComponent)
                    if url == second {
                        cancelled = true
                    }
                }
            )
        )
        XCTAssertEqual(midLoopVisited, ["first.txt", "second.txt"])

        // Cancelled Swift Task aborts readImportedURLs via Task.isCancelled and returns cancelledImportPayload.
        let cancelledTask = Task<[String: String], Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            return FileDialogModifiers.readImportedURLs([first, second])
        }
        let cancelledResult = await cancelledTask.value
        XCTAssertEqual(cancelledResult, FileDialogModifiers.cancelledImportPayload)
    }

    @MainActor
    func testFileImporterControllerCancelsMidLoopOnReplacementDisappearAndDeinit() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("instant-record-importer-controller-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let firstA = dir.appendingPathComponent("first-a.txt")
        let firstB = dir.appendingPathComponent("first-b.txt")
        let second = dir.appendingPathComponent("second.txt")
        try "A".write(to: firstA, atomically: true, encoding: .utf8)
        try "B".write(to: firstB, atomically: true, encoding: .utf8)
        try "SECOND".write(to: second, atomically: true, encoding: .utf8)

        let spec = try XCTUnwrap(FileDialogModifiers.fileImporterSpec("$importing; plain-text; multiple; imported"))
        let controller = FileDialogModifiers.TaskController()
        let delivered = LockedBox<[(String, [String: String])]>([])

        // 1. Replacement cancels the older import mid-loop and delivers only the newer import.
        let replaceGate = BackgroundHookGate()
        defer { replaceGate.resume() }
        let replaceVisited = LockedBox<[String]>([])

        let task1 = controller.handleImport(
            spec: spec,
            result: .success([firstA, firstB]),
            onBeforeReadURL: { url in
                replaceVisited.withValue { $0.append(url.lastPathComponent) }
                if url == firstA {
                    replaceGate.pause()
                }
            },
            perform: { action, payload in
                delivered.withValue { $0.append((action, payload)) }
            }
        )
        await replaceGate.waitUntilEntered()

        let task2 = controller.handleImport(
            spec: spec,
            result: .success([second]),
            perform: { action, payload in
                delivered.withValue { $0.append((action, payload)) }
            }
        )
        replaceGate.resume()
        await task2.value
        await task1.value

        XCTAssertEqual(replaceVisited.withValue { $0 }, ["first-a.txt"], "Cancelled import must stop before reading second URL")
        let afterReplace = delivered.withValue { $0 }
        XCTAssertEqual(afterReplace.count, 1)
        XCTAssertEqual(afterReplace.first?.0, "imported")
        XCTAssertEqual(afterReplace.first?.1["name"], "second.txt")
        XCTAssertEqual(afterReplace.first?.1["text"], "SECOND")
        XCTAssertFalse(controller.cancel(), "Controller must be idle after latest import completes")

        // 2. Replacement by cancellation callback cancels an in-flight import and delivers only cancellation.
        delivered.withValue { $0.removeAll() }
        let cancelReplaceGate = BackgroundHookGate()
        defer { cancelReplaceGate.resume() }
        let cancelReplaceVisited = LockedBox<[String]>([])

        let supersededByCancel = controller.handleImport(
            spec: spec,
            result: .success([firstA, firstB]),
            onBeforeReadURL: { url in
                cancelReplaceVisited.withValue { $0.append(url.lastPathComponent) }
                if url == firstA {
                    cancelReplaceGate.pause()
                }
            },
            perform: { action, payload in
                delivered.withValue { $0.append((action, payload)) }
            }
        )
        await cancelReplaceGate.waitUntilEntered()

        let cancelCallbackTask = controller.handleImportCancellation(spec: spec) { action, payload in
            delivered.withValue { $0.append((action, payload)) }
        }
        await cancelCallbackTask.value
        cancelReplaceGate.resume()
        await supersededByCancel.value

        XCTAssertEqual(cancelReplaceVisited.withValue { $0 }, ["first-a.txt"])
        let afterCancelReplace = delivered.withValue { $0 }
        XCTAssertEqual(afterCancelReplace.count, 1)
        XCTAssertEqual(afterCancelReplace.first?.1, FileDialogModifiers.cancelledImportPayload)

        // 3. Disappear (`controller.cancel()`) aborts mid-loop and never delivers stale payload.
        delivered.withValue { $0.removeAll() }
        let disappearGate = BackgroundHookGate()
        defer { disappearGate.resume() }
        let disappearVisited = LockedBox<[String]>([])

        let disappearTask = controller.handleImport(
            spec: spec,
            result: .success([firstA, firstB]),
            onBeforeReadURL: { url in
                disappearVisited.withValue { $0.append(url.lastPathComponent) }
                if url == firstA {
                    disappearGate.pause()
                }
            },
            perform: { action, payload in
                delivered.withValue { $0.append((action, payload)) }
            }
        )
        await disappearGate.waitUntilEntered()

        XCTAssertTrue(controller.cancel(), "Disappear cancel must report active work was cancelled")
        XCTAssertFalse(controller.cancel(), "Second cancel on idle controller must return false")
        disappearGate.resume()
        await disappearTask.value

        XCTAssertEqual(disappearVisited.withValue { $0 }, ["first-a.txt"])
        XCTAssertTrue(delivered.withValue { $0.isEmpty }, "Disappearing view must never deliver stale import payload")

        // 4. Teardown (`deinit`) cancels active work outside locks without retaining controller or delivering payload.
        weak var weakScoped: FileDialogModifiers.TaskController?
        let deinitGate = BackgroundHookGate()
        defer { deinitGate.resume() }
        let deinitVisited = LockedBox<[String]>([])
        let deinitTask: Task<Void, Never>
        do {
            let scoped = FileDialogModifiers.TaskController()
            weakScoped = scoped
            deinitTask = scoped.handleImport(
                spec: spec,
                result: .success([firstA, firstB]),
                onBeforeReadURL: { url in
                    deinitVisited.withValue { $0.append(url.lastPathComponent) }
                    if url == firstA {
                        deinitGate.pause()
                    }
                },
                perform: { action, payload in
                    delivered.withValue { $0.append((action, payload)) }
                }
            )
            await deinitGate.waitUntilEntered()
        }

        XCTAssertNil(weakScoped, "In-flight import task must not retain TaskController")
        deinitGate.resume()
        await deinitTask.value

        XCTAssertEqual(deinitVisited.withValue { $0 }, ["first-a.txt"])
        XCTAssertTrue(delivered.withValue { $0.isEmpty }, "Deallocated controller must never deliver stale import payload")
    }

    @MainActor
    func testFileDialogActionDelivererDoesNotRetainAppHostAndCancelsExporterAndMoverOnTeardown() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("instant-record-weak-host-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("note.txt")
        try "hello".write(to: file, atomically: true, encoding: .utf8)

        let importerSpec = try XCTUnwrap(FileDialogModifiers.fileImporterSpec("$importing; plain-text; local:set imported_name ok"))
        let exporterSpec = try XCTUnwrap(FileDialogModifiers.fileExporterSpec("$exporting; $body; json; out.json; exported"))
        let moverSpec = try XCTUnwrap(FileDialogModifiers.fileMoverSpec("$moving; documents/a.txt; moved"))

        // 1. Live AppHost receives delivered actions through actionDeliverer.
        let liveEngine = FakeEngine()
        let liveHost = makeHost(engine: liveEngine)
        liveHost.locals.of(liveHost.root).declare("imported_name ")
        let liveDeliver = FileDialogModifiers.actionDeliverer(route: liveHost.root, host: liveHost, args: [:])
        let liveController = FileDialogModifiers.TaskController()
        let liveTask = liveController.handleImport(spec: importerSpec, result: .success([file]), perform: liveDeliver)
        await liveTask.value
        XCTAssertEqual(liveHost.locals.of(liveHost.root).box("imported_name").value, "ok")

        // 2. FileImporter in-flight task + actionDeliverer + presentedBinding must not retain AppHost.
        let importEngine = FakeEngine()
        weak var weakImportHost: AppHost?
        let importBinding: Binding<Bool>
        let importController = FileDialogModifiers.TaskController()
        let importGate = BackgroundHookGate()
        defer { importGate.resume() }
        let orphanImportTask: Task<Void, Never>
        do {
            let importHost = makeHost(engine: importEngine)
            weakImportHost = importHost
            importBinding = FileDialogModifiers.presentedBinding(local: "importing", route: importHost.root, host: importHost)
            let importDeliver = FileDialogModifiers.actionDeliverer(route: importHost.root, host: importHost, args: [:])
            orphanImportTask = importController.handleImport(
                spec: try XCTUnwrap(FileDialogModifiers.fileImporterSpec("$importing; plain-text; imported")),
                result: .success([file]),
                onBeforeReadURL: { _ in importGate.pause() },
                perform: importDeliver
            )
            await importGate.waitUntilEntered()
        }

        XCTAssertNil(weakImportHost, "In-flight FileImporter task, actionDeliverer, and presentedBinding must not retain AppHost")
        XCTAssertFalse(importBinding.wrappedValue)
        importBinding.wrappedValue = true

        importGate.resume()
        await orphanImportTask.value
        XCTAssertTrue(importEngine.calls.isEmpty, "Deallocated AppHost must not receive late FileImporter action")

        // 3. FileExporter: weak AppHost non-retention plus replacement, disappear, and deinit cancellation.
        let exportEngine = FakeEngine()
        weak var weakExportHost: AppHost?
        let exportController = FileDialogModifiers.TaskController()
        let queuedExportForDeadHost: Task<Void, Never>
        do {
            let exportHost = makeHost(engine: exportEngine)
            weakExportHost = exportHost
            let exportDeliver = FileDialogModifiers.actionDeliverer(route: exportHost.root, host: exportHost, args: [:])
            queuedExportForDeadHost = exportController.handleExport(
                spec: exporterSpec,
                result: .success(URL(fileURLWithPath: "/tmp/out.json")),
                perform: exportDeliver
            )
        }
        XCTAssertNil(weakExportHost, "Queued FileExporter task and actionDeliverer must not retain AppHost")
        await queuedExportForDeadHost.value
        XCTAssertTrue(exportEngine.calls.isEmpty, "Deallocated AppHost must not receive FileExporter action")

        let exportDelivered = LockedBox<[[String: String]]>([])
        let replacedExport1 = exportController.handleExport(
            spec: exporterSpec,
            result: .success(URL(fileURLWithPath: "/tmp/first.json"))
        ) { _, payload in
            exportDelivered.withValue { $0.append(payload) }
        }
        let replacedExport2 = exportController.handleExport(
            spec: exporterSpec,
            result: .success(URL(fileURLWithPath: "/tmp/second.json"))
        ) { _, payload in
            exportDelivered.withValue { $0.append(payload) }
        }
        await replacedExport1.value
        await replacedExport2.value
        XCTAssertEqual(exportDelivered.withValue { $0 }, [["status": "ok", "filename": "second.json"]])

        exportDelivered.withValue { $0.removeAll() }
        let cancelledExport = exportController.handleExport(
            spec: exporterSpec,
            result: .success(URL(fileURLWithPath: "/tmp/disappear.json"))
        ) { _, payload in
            exportDelivered.withValue { $0.append(payload) }
        }
        XCTAssertTrue(exportController.cancel(), "Disappear cancel must cancel queued FileExporter task")
        await cancelledExport.value
        XCTAssertTrue(exportDelivered.withValue { $0.isEmpty })

        let deinitExport: Task<Void, Never>
        do {
            let scopedExportController = FileDialogModifiers.TaskController()
            deinitExport = scopedExportController.handleExportCancellation(spec: exporterSpec) { _, payload in
                exportDelivered.withValue { $0.append(payload) }
            }
        }
        await deinitExport.value
        XCTAssertTrue(exportDelivered.withValue { $0.isEmpty }, "Deallocated FileExporter controller must cancel queued task")

        // 4. FileMover: weak AppHost non-retention plus replacement, disappear, and deinit cancellation.
        let moveEngine = FakeEngine()
        weak var weakMoveHost: AppHost?
        let moveController = FileDialogModifiers.TaskController()
        let queuedMoveForDeadHost: Task<Void, Never>
        do {
            let moveHost = makeHost(engine: moveEngine)
            weakMoveHost = moveHost
            let moveDeliver = FileDialogModifiers.actionDeliverer(route: moveHost.root, host: moveHost, args: [:])
            queuedMoveForDeadHost = moveController.handleMove(
                spec: moverSpec,
                result: .success(URL(fileURLWithPath: "/tmp/moved.txt")),
                perform: moveDeliver
            )
        }
        XCTAssertNil(weakMoveHost, "Queued FileMover task and actionDeliverer must not retain AppHost")
        await queuedMoveForDeadHost.value
        XCTAssertTrue(moveEngine.calls.isEmpty, "Deallocated AppHost must not receive FileMover action")

        let moveDelivered = LockedBox<[[String: String]]>([])
        let replacedMove1 = moveController.handleMove(
            spec: moverSpec,
            result: .success(URL(fileURLWithPath: "/tmp/first.txt"))
        ) { _, payload in
            moveDelivered.withValue { $0.append(payload) }
        }
        let replacedMove2 = moveController.handleMoveCancellation(spec: moverSpec) { _, payload in
            moveDelivered.withValue { $0.append(payload) }
        }
        await replacedMove1.value
        await replacedMove2.value
        XCTAssertEqual(moveDelivered.withValue { $0 }, [FileDialogModifiers.cancelledURLActionPayload])

        moveDelivered.withValue { $0.removeAll() }
        let cancelledMove = moveController.handleMove(
            spec: moverSpec,
            result: .success(URL(fileURLWithPath: "/tmp/disappear.txt"))
        ) { _, payload in
            moveDelivered.withValue { $0.append(payload) }
        }
        XCTAssertTrue(moveController.cancel(), "Disappear cancel must cancel queued FileMover task")
        await cancelledMove.value
        XCTAssertTrue(moveDelivered.withValue { $0.isEmpty })

        let deinitMove: Task<Void, Never>
        do {
            let scopedMoveController = FileDialogModifiers.TaskController()
            deinitMove = scopedMoveController.handleMove(
                spec: moverSpec,
                result: .success(URL(fileURLWithPath: "/tmp/deinit.txt"))
            ) { _, payload in
                moveDelivered.withValue { $0.append(payload) }
            }
        }
        await deinitMove.value
        XCTAssertTrue(moveDelivered.withValue { $0.isEmpty }, "Deallocated FileMover controller must cancel queued task")
    }

    // MARK: - file-exporter Parser Parity, Plan & Transferable

    func testFileExporterSpecMatchesRubyVocabularyValidation() {
        XCTAssertEqual(
            FileDialogModifiers.fileExporterSpec("$exporting; $body; plain-text; exported"),
            FileDialogModifiers.FileExporterSpec(
                presented: "exporting",
                contentLocal: "body",
                contentType: .plainText,
                defaultFilename: nil,
                action: "exported"
            )
        )
        XCTAssertEqual(
            FileDialogModifiers.fileExporterSpec("$exporting ; $csv_data ; csv ; report-2026.csv ; local:set done true"),
            FileDialogModifiers.FileExporterSpec(
                presented: "exporting",
                contentLocal: "csv_data",
                contentType: .csv,
                defaultFilename: "report-2026.csv",
                action: "local:set done true"
            )
        )

        for contentType in FileDialogModifiers.FileContentType.allCases {
            let parsed = FileDialogModifiers.fileExporterSpec("$e; $c; \(contentType.rawValue); act")
            if contentType.isExportable {
                XCTAssertNotNil(parsed, "expected exportable type \(contentType.rawValue) to succeed")
            } else {
                XCTAssertNil(parsed, "expected non-exportable type \(contentType.rawValue) to be rejected")
            }
        }

        let invalid = [
            "",
            "   ",
            " $e; $c; json; act",
            "$e; $c; json; act ",
            "$e; $c; json; act\u{00A0}",
            "$e\n; $c; json; act",
            "$e; $c; json; act\u{2028}",
            "e; $c; json; act",
            "$e; c; json; act",
            "$; $c; json; act",
            "$e; $; json; act",
            "$e; $a b; json; act",
            "$e; $c; pdf; act",
            "$e; $c; unknown; act",
            "$e; $c; json",
            "$e; $c; json;",
            "$e; $c; json; ; act",
            "$e; $c; json; .; act",
            "$e; $c; json; ..; act",
            "$e; $c; json; ../secret.json; act",
            "$e; $c; json; sub/file.json; act",
            "$e; $c; json; sub\\file.json; act",
            "$e; $c; json; bad:name.json; act",
            "$e; $c; json; bad\u{0000}name.json; act",
            "$e; $c; json; file.json; ",
            "$e; $c; json; file.json; act; extra",
        ]
        for raw in invalid {
            XCTAssertNil(
                FileDialogModifiers.fileExporterSpec(raw),
                "expected fileExporterSpec to reject \(raw.debugDescription)"
            )
        }
    }

    func testFileExporterStylePlanResolvesLastValidEntry() {
        let entries: [(name: String, value: String)] = [
            ("file-exporter", "$a; $b; plain-text; first"),
            ("file-exporter", "$x; $y; json; out.json; second"),
            ("file-exporter", "$x; $y; json; ../escape.json; third"),
        ]
        let plan = FileDialogModifiers.FileExporterStylePlan.resolve(from: entries)
        XCTAssertEqual(
            plan,
            FileDialogModifiers.FileExporterStylePlan(
                spec: FileDialogModifiers.FileExporterSpec(
                    presented: "x",
                    contentLocal: "y",
                    contentType: .json,
                    defaultFilename: "out.json",
                    action: "second"
                ),
                anchorIndex: 1
            )
        )
        XCTAssertNil(FileDialogModifiers.FileExporterStylePlan.resolve(from: [("file-exporter", "invalid")]))
    }

    func testExportedTextDocumentExportsUTF8AndAdvertisesOnlyRequestedContentType() async throws {
        for contentType in FileDialogModifiers.FileContentType.allCases where contentType.isExportable {
            let doc = FileDialogModifiers.ExportedTextDocument(
                text: "col1,col2\ncafé,42\n",
                contentType: contentType
            )
            XCTAssertEqual(String(data: doc.utf8Data, encoding: .utf8), "col1,col2\ncafé,42\n")

            let provider = NSItemProvider()
            provider.register(doc)
            XCTAssertEqual(
                provider.registeredContentTypes.map(\.identifier),
                [contentType.utType.identifier],
                "ExportedTextDocument(\(contentType.rawValue)) must advertise only \(contentType.utType.identifier)"
            )
            XCTAssertEqual(
                provider.registeredContentTypes(conformingTo: contentType.utType).map(\.identifier),
                [contentType.utType.identifier]
            )

            if #available(macOS 15.2, iOS 18.2, *) {
                let exported = try await doc.exported(as: contentType.utType)
                XCTAssertEqual(String(data: exported, encoding: .utf8), "col1,col2\ncafé,42\n")
            }
        }

        // Explicitly verify plain-text does not export as .csv and data does not export as .json.
        let plainProvider = NSItemProvider()
        plainProvider.register(
            FileDialogModifiers.ExportedTextDocument(text: "hello", contentType: .plainText)
        )
        XCTAssertEqual(
            plainProvider.registeredContentTypes(conformingTo: .plainText),
            [.plainText]
        )
        XCTAssertFalse(plainProvider.hasItemConformingToTypeIdentifier(UTType.commaSeparatedText.identifier))

        let dataProvider = NSItemProvider()
        dataProvider.register(
            FileDialogModifiers.ExportedTextDocument(text: "bytes", contentType: .data)
        )
        XCTAssertEqual(
            dataProvider.registeredContentTypes(conformingTo: .data),
            [.data]
        )
        XCTAssertFalse(dataProvider.hasItemConformingToTypeIdentifier(UTType.json.identifier))
    }

    @MainActor
    func testFileExporterHandleDeliversFilenameErrorAndCancel() throws {
        let spec = try XCTUnwrap(FileDialogModifiers.fileExporterSpec("$e; $c; json; out.json; exported"))

        let okExp = expectation(description: "export ok")
        var okPayload: [String: String]?
        spec.handle(result: .success(URL(fileURLWithPath: "/private/var/mobile/Documents/out.json"))) { action, payload in
            XCTAssertEqual(action, "exported")
            okPayload = payload
            okExp.fulfill()
        }
        wait(for: [okExp], timeout: 2.0)
        XCTAssertEqual(okPayload, ["status": "ok", "filename": "out.json"])

        let errExp = expectation(description: "export error")
        var errPayload: [String: String]?
        spec.handle(result: .failure(SampleError(errorDescription: "Disk full"))) { _, payload in
            errPayload = payload
            errExp.fulfill()
        }
        wait(for: [errExp], timeout: 2.0)
        XCTAssertEqual(errPayload, ["status": "error", "error": "Disk full"])

        let cancelExp = expectation(description: "export cancel")
        var cancelPayload: [String: String]?
        spec.handleCancellation { _, payload in
            cancelPayload = payload
            cancelExp.fulfill()
        }
        wait(for: [cancelExp], timeout: 2.0)
        XCTAssertEqual(cancelPayload, ["status": "cancelled"])
    }

    // MARK: - file-mover Parser Parity & Sandbox Security Boundaries

    func testFileMoverSpecMatchesRubyVocabularyValidationAndRejectsPathTraversal() {
        XCTAssertEqual(
            FileDialogModifiers.fileMoverSpec("$moving; documents/letters.txt; moved"),
            FileDialogModifiers.FileMoverSpec(
                presented: "moving",
                source: .path(FileDialogModifiers.SandboxFilePath(root: .documents, components: ["letters.txt"])),
                action: "moved"
            )
        )
        XCTAssertEqual(
            FileDialogModifiers.fileMoverSpec("$moving ; caches/exports/2026/summary.csv ; moved_nested"),
            FileDialogModifiers.FileMoverSpec(
                presented: "moving",
                source: .path(FileDialogModifiers.SandboxFilePath(root: .caches, components: ["exports", "2026", "summary.csv"])),
                action: "moved_nested"
            )
        )
        XCTAssertEqual(
            FileDialogModifiers.fileMoverSpec("$moving; temporary/draft.json; moved_tmp"),
            FileDialogModifiers.FileMoverSpec(
                presented: "moving",
                source: .path(FileDialogModifiers.SandboxFilePath(root: .temporary, components: ["draft.json"])),
                action: "moved_tmp"
            )
        )
        XCTAssertEqual(
            FileDialogModifiers.fileMoverSpec("$moving; $source_path; moved_dynamic"),
            FileDialogModifiers.FileMoverSpec(
                presented: "moving",
                source: .local("source_path"),
                action: "moved_dynamic"
            )
        )

        let invalid = [
            "",
            "   ",
            " $moving; documents/a.txt; moved",
            "$moving; documents/a.txt; moved ",
            "$moving; documents/a.txt; moved\u{00A0}",
            "$moving\n; documents/a.txt; moved",
            "$moving; documents/a.txt; moved\u{2028}",
            "moving; documents/a.txt; moved",
            "$; documents/a.txt; moved",
            "$moving; $; moved",
            "$moving; $bad path; moved",
            "$moving; documents; moved",
            "$moving; documents/; moved",
            "$moving; /documents/a.txt; moved",
            "$moving; /etc/passwd; moved",
            "$moving; file:///etc/passwd; moved",
            "$moving; ../etc/passwd; moved",
            "$moving; documents/../secret.txt; moved",
            "$moving; documents/a/../../secret.txt; moved",
            "$moving; documents/./a.txt; moved",
            "$moving; documents//a.txt; moved",
            "$moving; documents/a\\b.txt; moved",
            "$moving; documents/a:b.txt; moved",
            "$moving; documents/a\u{0000}b.txt; moved",
            "$moving; desktop/a.txt; moved",
            "$moving; Documents/a.txt; moved",
            "$moving; documents/a.txt;",
            "$moving; documents/a.txt;   ",
            "$moving; documents/a.txt; moved; extra",
        ]
        for raw in invalid {
            XCTAssertNil(
                FileDialogModifiers.fileMoverSpec(raw),
                "expected fileMoverSpec to reject \(raw.debugDescription)"
            )
        }
    }

    func testSandboxFilePathRejectsSymlinkEscapesAtLeafAndIntermediateDirectories() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("instant-record-sandbox-\(UUID().uuidString)", isDirectory: true)
        let sandbox = base.appendingPathComponent("documents", isDirectory: true)
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let safeFile = sandbox.appendingPathComponent("report.txt")
        try "ok".write(to: safeFile, atomically: true, encoding: .utf8)

        let outsideSecret = outside.appendingPathComponent("secret.txt")
        try "secret".write(to: outsideSecret, atomically: true, encoding: .utf8)

        let leafEscape = sandbox.appendingPathComponent("leaf-escape.txt")
        try FileManager.default.createSymbolicLink(at: leafEscape, withDestinationURL: outsideSecret)

        let dirEscape = sandbox.appendingPathComponent("dir-escape")
        try FileManager.default.createSymbolicLink(at: dirEscape, withDestinationURL: outside)

        let insideSymlink = sandbox.appendingPathComponent("inside-link.txt")
        try FileManager.default.createSymbolicLink(at: insideSymlink, withDestinationURL: safeFile)

        let canonicalSandbox: URL = try {
            guard let ptr = realpath(sandbox.path, nil) else {
                throw SampleError(errorDescription: "realpath failed for \(sandbox.path)")
            }
            defer { free(ptr) }
            return URL(fileURLWithPath: String(cString: ptr), isDirectory: true)
        }()
        let canonicalSafeFile = canonicalSandbox.appendingPathComponent("report.txt", isDirectory: false)

        // Normal in-sandbox file resolves cleanly to the true canonical path.
        let safePath = try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/report.txt"))
        let resolvedSafe = try XCTUnwrap(safePath.resolveURL(baseDirectoryOverride: sandbox))
        XCTAssertEqual(resolvedSafe, canonicalSafeFile)

        // In-sandbox symlink pointing inside the same root is allowed.
        let inSandboxLinkPath = try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/inside-link.txt"))
        XCTAssertEqual(
            inSandboxLinkPath.resolveURL(baseDirectoryOverride: sandbox),
            canonicalSafeFile
        )

        // Leaf symlink escaping sandbox root must be rejected.
        let leafEscapePath = try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/leaf-escape.txt"))
        XCTAssertNil(leafEscapePath.resolveURL(baseDirectoryOverride: sandbox))

        // Intermediate symlink directory escaping sandbox root must be rejected
        // both for existing and non-existing leaf filenames.
        let dirEscapeExisting = try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/dir-escape/secret.txt"))
        XCTAssertNil(dirEscapeExisting.resolveURL(baseDirectoryOverride: sandbox))

        let dirEscapeNonExisting = try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/dir-escape/future.txt"))
        XCTAssertNil(dirEscapeNonExisting.resolveURL(baseDirectoryOverride: sandbox))

        // Dynamic $local source also enforces full sandbox validation.
        let dynamicSpec = try XCTUnwrap(FileDialogModifiers.fileMoverSpec("$moving; $target; moved"))
        XCTAssertEqual(
            dynamicSpec.resolveURL(localValue: "documents/report.txt", baseDirectoryOverride: sandbox),
            canonicalSafeFile
        )
        XCTAssertNil(dynamicSpec.resolveURL(localValue: "../outside/secret.txt", baseDirectoryOverride: sandbox))
        XCTAssertNil(dynamicSpec.resolveURL(localValue: "/etc/passwd", baseDirectoryOverride: sandbox))
        XCTAssertNil(dynamicSpec.resolveURL(localValue: "documents/../outside/secret.txt", baseDirectoryOverride: sandbox))
        XCTAssertNil(dynamicSpec.resolveURL(localValue: "documents/leaf-escape.txt", baseDirectoryOverride: sandbox))
        XCTAssertNil(dynamicSpec.resolveURL(localValue: "", baseDirectoryOverride: sandbox))

        // Dangling leaf symlink escaping sandbox (relative & absolute) must be rejected.
        let danglingLeafRel = sandbox.appendingPathComponent("dangling-leaf-rel.txt")
        try FileManager.default.createSymbolicLink(
            atPath: danglingLeafRel.path,
            withDestinationPath: "../outside/does-not-exist.txt"
        )
        let danglingLeafAbs = sandbox.appendingPathComponent("dangling-leaf-abs.txt")
        try FileManager.default.createSymbolicLink(
            atPath: danglingLeafAbs.path,
            withDestinationPath: outside.appendingPathComponent("never-created.txt").path
        )
        let absEtcSymlink = sandbox.appendingPathComponent("abs-etc.txt")
        try FileManager.default.createSymbolicLink(
            atPath: absEtcSymlink.path,
            withDestinationPath: "/etc/does-not-exist"
        )
        XCTAssertNil(
            try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/dangling-leaf-rel.txt"))
                .resolveURL(baseDirectoryOverride: sandbox)
        )
        XCTAssertNil(
            try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/dangling-leaf-abs.txt"))
                .resolveURL(baseDirectoryOverride: sandbox)
        )
        XCTAssertNil(
            try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/abs-etc.txt"))
                .resolveURL(baseDirectoryOverride: sandbox)
        )

        // Dangling intermediate directory symlink escaping sandbox must be rejected.
        let danglingDir = sandbox.appendingPathComponent("dangling-dir")
        try FileManager.default.createSymbolicLink(
            atPath: danglingDir.path,
            withDestinationPath: "../outside/missing-dir"
        )
        XCTAssertNil(
            try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/dangling-dir/future.txt"))
                .resolveURL(baseDirectoryOverride: sandbox)
        )

        // Symlinks targeting root itself (relative or absolute) must be rejected.
        let subDir = sandbox.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let selfRootLink = sandbox.appendingPathComponent("self-root")
        try FileManager.default.createSymbolicLink(atPath: selfRootLink.path, withDestinationPath: ".")
        let upToRootLink = subDir.appendingPathComponent("up-root")
        try FileManager.default.createSymbolicLink(atPath: upToRootLink.path, withDestinationPath: "..")
        let absRootLink = sandbox.appendingPathComponent("abs-sandbox-root")
        try FileManager.default.createSymbolicLink(atPath: absRootLink.path, withDestinationPath: sandbox.path)
        XCTAssertNil(
            try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/self-root"))
                .resolveURL(baseDirectoryOverride: sandbox)
        )
        XCTAssertNil(
            try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/sub/up-root"))
                .resolveURL(baseDirectoryOverride: sandbox)
        )
        XCTAssertNil(
            try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/sub/up-root/report.txt"))
                .resolveURL(baseDirectoryOverride: sandbox)
        )
        XCTAssertNil(
            try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/abs-sandbox-root"))
                .resolveURL(baseDirectoryOverride: sandbox)
        )

        // Escape-and-bounce symlink (leaves sandbox into outside/ then points back) must be rejected.
        let outsideBounce = outside.appendingPathComponent("bounce-back.txt")
        try FileManager.default.createSymbolicLink(at: outsideBounce, withDestinationURL: safeFile)
        let sneakyBounce = sandbox.appendingPathComponent("sneaky-bounce.txt")
        try FileManager.default.createSymbolicLink(
            atPath: sneakyBounce.path,
            withDestinationPath: "../outside/bounce-back.txt"
        )
        XCTAssertNil(
            try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/sneaky-bounce.txt"))
                .resolveURL(baseDirectoryOverride: sandbox)
        )

        // Symlink loops (a -> b, b -> a and self -> self) must be rejected cleanly.
        let loopA = sandbox.appendingPathComponent("loop-a")
        let loopB = sandbox.appendingPathComponent("loop-b")
        try FileManager.default.createSymbolicLink(atPath: loopA.path, withDestinationPath: "loop-b")
        try FileManager.default.createSymbolicLink(atPath: loopB.path, withDestinationPath: "loop-a")
        let selfLoop = sandbox.appendingPathComponent("self-loop")
        try FileManager.default.createSymbolicLink(atPath: selfLoop.path, withDestinationPath: "self-loop")
        XCTAssertNil(
            try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/loop-a"))
                .resolveURL(baseDirectoryOverride: sandbox)
        )
        XCTAssertNil(
            try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/loop-a/child.txt"))
                .resolveURL(baseDirectoryOverride: sandbox)
        )
        XCTAssertNil(
            try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/self-loop"))
                .resolveURL(baseDirectoryOverride: sandbox)
        )

        // Valid relative in-sandbox symlinks and non-existent leaf paths inside valid directories succeed.
        let relInsideLink = subDir.appendingPathComponent("rel-report.txt")
        try FileManager.default.createSymbolicLink(atPath: relInsideLink.path, withDestinationPath: "../report.txt")
        XCTAssertEqual(
            try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/sub/rel-report.txt"))
                .resolveURL(baseDirectoryOverride: sandbox),
            canonicalSafeFile
        )

        let subDirLink = sandbox.appendingPathComponent("sub-link")
        try FileManager.default.createSymbolicLink(atPath: subDirLink.path, withDestinationPath: "sub")
        XCTAssertEqual(
            try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/sub-link/future.txt"))
                .resolveURL(baseDirectoryOverride: sandbox),
            canonicalSandbox.appendingPathComponent("sub/future.txt", isDirectory: false)
        )
        XCTAssertEqual(
            try XCTUnwrap(FileDialogModifiers.SandboxFilePath.parse("documents/new-leaf.txt"))
                .resolveURL(baseDirectoryOverride: sandbox),
            canonicalSandbox.appendingPathComponent("new-leaf.txt", isDirectory: false)
        )
    }

    func testFileMoverStylePlanResolvesLastValidEntry() {
        let entries: [(name: String, value: String)] = [
            ("file-mover", "$a; documents/first.txt; first"),
            ("file-mover", "$b; temporary/second.json; second"),
            ("file-mover", "$c; ../escape.txt; third"),
        ]
        let plan = FileDialogModifiers.FileMoverStylePlan.resolve(from: entries)
        XCTAssertEqual(
            plan,
            FileDialogModifiers.FileMoverStylePlan(
                spec: FileDialogModifiers.FileMoverSpec(
                    presented: "b",
                    source: .path(FileDialogModifiers.SandboxFilePath(root: .temporary, components: ["second.json"])),
                    action: "second"
                ),
                anchorIndex: 1
            )
        )
        XCTAssertNil(FileDialogModifiers.FileMoverStylePlan.resolve(from: [("file-mover", "$a; /etc/passwd; act")]))
    }

    // MARK: - file-dialog-url-enabled Parser Parity, Plan & Predicate Evaluation

    func testFileDialogURLEnabledSpecMatchesRubyVocabularyValidation() {
        XCTAssertEqual(
            FileDialogModifiers.fileDialogURLEnabledSpec("directories"),
            FileDialogModifiers.FileDialogURLEnabledSpec(
                extensions: [],
                prefixes: [],
                contains: [],
                allowDirectories: true
            )
        )
        XCTAssertEqual(
            FileDialogModifiers.fileDialogURLEnabledSpec("ext: txt, JSON, c++; prefix: report-, draft-; contains: 2026; directories"),
            FileDialogModifiers.FileDialogURLEnabledSpec(
                extensions: ["txt", "json", "c++"],
                prefixes: ["report-", "draft-"],
                contains: ["2026"],
                allowDirectories: true
            )
        )

        let invalid = [
            "",
            "   ",
            " directories",
            "directories ",
            "\u{00A0}directories",
            "directories\u{00A0}",
            "ext: txt\n",
            "ext: txt\u{2028}",
            "directories; directories",
            "ext: txt; ext: md",
            "prefix: a; prefix: b",
            "contains: a; contains: b",
            "ext:",
            "ext:   ",
            "ext: .txt",
            "ext: txt, ",
            "ext: , txt",
            "ext: txt, TXT",
            "ext: a/b",
            "ext: a b",
            "ext: *",
            "prefix:",
            "prefix: a, a",
            "prefix: a/b",
            "prefix: a\\b",
            "prefix: a:b",
            "contains:",
            "contains: x, x",
            "contains: x/y",
            "unknown: foo",
            "just-a-word",
            "ext: txt;",
            "; ext: txt",
        ]
        for raw in invalid {
            XCTAssertNil(
                FileDialogModifiers.fileDialogURLEnabledSpec(raw),
                "expected fileDialogURLEnabledSpec to reject \(raw.debugDescription)"
            )
        }
    }

    func testFileDialogURLEnabledStylePlanResolvesLastValidEntry() {
        let entries: [(name: String, value: String)] = [
            ("file-dialog-url-enabled", "ext: txt"),
            ("file-dialog-url-enabled", "ext: json, csv; directories"),
            ("file-dialog-url-enabled", "ext: .bad"),
        ]
        let plan = FileDialogModifiers.FileDialogURLEnabledStylePlan.resolve(from: entries)
        XCTAssertEqual(
            plan,
            FileDialogModifiers.FileDialogURLEnabledStylePlan(
                spec: FileDialogModifiers.FileDialogURLEnabledSpec(
                    extensions: ["json", "csv"],
                    prefixes: [],
                    contains: [],
                    allowDirectories: true
                ),
                anchorIndex: 1
            )
        )
        XCTAssertNil(FileDialogModifiers.FileDialogURLEnabledStylePlan.resolve(from: [("file-dialog-url-enabled", "")]))
    }

    func testFileDialogURLEnabledPredicateEvaluatesRulesAndEncodesForXPC() throws {
        let extAndDirs = try XCTUnwrap(FileDialogModifiers.fileDialogURLEnabledSpec("ext: json, csv, txt, ss, ini, gif, markdown; directories"))
        let pred1 = extAndDirs.predicate()

        XCTAssertTrue(try pred1.evaluate(URL(fileURLWithPath: "/tmp/export.json", isDirectory: false)))
        XCTAssertTrue(try pred1.evaluate(URL(fileURLWithPath: "/tmp/export.Json", isDirectory: false)))
        XCTAssertTrue(try pred1.evaluate(URL(fileURLWithPath: "/tmp/EXPORT.CSV", isDirectory: false)))
        XCTAssertTrue(try pred1.evaluate(URL(fileURLWithPath: "/tmp/config.INI", isDirectory: false)))
        XCTAssertTrue(try pred1.evaluate(URL(fileURLWithPath: "/tmp/anim.GIF", isDirectory: false)))
        XCTAssertTrue(try pred1.evaluate(URL(fileURLWithPath: "/tmp/readme.Markdown", isDirectory: false)))
        XCTAssertTrue(try pred1.evaluate(URL(fileURLWithPath: "/tmp/readme.MARKDOWN", isDirectory: false)))
        XCTAssertTrue(try pred1.evaluate(URL(fileURLWithPath: "/tmp/folder", isDirectory: true)))
        XCTAssertFalse(try pred1.evaluate(URL(fileURLWithPath: "/tmp/notes.md", isDirectory: false)))
        XCTAssertFalse(try pred1.evaluate(URL(fileURLWithPath: "/tmp/export.jsonl", isDirectory: false)))
        XCTAssertFalse(try pred1.evaluate(URL(fileURLWithPath: "/tmp/export.js", isDirectory: false)))
        XCTAssertFalse(try pred1.evaluate(URL(fileURLWithPath: "/tmp/noext", isDirectory: false)))

        // Reject diacritic and Unicode lookalikes that localizedStandardContains would falsely match.
        XCTAssertFalse(try pred1.evaluate(URL(fileURLWithPath: "/tmp/file.jsön", isDirectory: false)))
        XCTAssertFalse(try pred1.evaluate(URL(fileURLWithPath: "/tmp/file.çsv", isDirectory: false)))
        XCTAssertFalse(try pred1.evaluate(URL(fileURLWithPath: "/tmp/file.t\u{0301}xt", isDirectory: false)))
        XCTAssertFalse(try pred1.evaluate(URL(fileURLWithPath: "/tmp/file.ß", isDirectory: false)))
        XCTAssertFalse(try pred1.evaluate(URL(fileURLWithPath: "/tmp/file.\u{0130}ni", isDirectory: false)))
        XCTAssertFalse(try pred1.evaluate(URL(fileURLWithPath: "/tmp/file.\u{0131}ni", isDirectory: false)))

        let dirsOnly = try XCTUnwrap(FileDialogModifiers.fileDialogURLEnabledSpec("directories"))
        let pred2 = dirsOnly.predicate()
        XCTAssertTrue(try pred2.evaluate(URL(fileURLWithPath: "/tmp/folder", isDirectory: true)))
        XCTAssertFalse(try pred2.evaluate(URL(fileURLWithPath: "/tmp/export.json", isDirectory: false)))

        let combined = try XCTUnwrap(
            FileDialogModifiers.fileDialogURLEnabledSpec("ext: md; prefix: note-; contains: draft")
        )
        let pred3 = combined.predicate()
        XCTAssertTrue(try pred3.evaluate(URL(fileURLWithPath: "/tmp/note-2026-DRAFT.MD", isDirectory: false)))
        XCTAssertFalse(try pred3.evaluate(URL(fileURLWithPath: "/tmp/other-2026-draft.md", isDirectory: false)))
        XCTAssertFalse(try pred3.evaluate(URL(fileURLWithPath: "/tmp/note-2026-final.md", isDirectory: false)))
        XCTAssertFalse(try pred3.evaluate(URL(fileURLWithPath: "/tmp/note-2026-draft.txt", isDirectory: false)))
        XCTAssertFalse(try pred3.evaluate(URL(fileURLWithPath: "/tmp/note-draft.md", isDirectory: true)))

        let prefixOnly = try XCTUnwrap(FileDialogModifiers.fileDialogURLEnabledSpec("prefix: note-"))
        let pred4 = prefixOnly.predicate()
        XCTAssertTrue(try pred4.evaluate(URL(fileURLWithPath: "/tmp/note-summary.any", isDirectory: false)))
        XCTAssertFalse(try pred4.evaluate(URL(fileURLWithPath: "/tmp/other-summary.any", isDirectory: false)))
        XCTAssertFalse(try pred4.evaluate(URL(fileURLWithPath: "/tmp/note-folder", isDirectory: true)))

        // Verify the predicates BOTH encode AND decode cleanly with Foundation's
        // standard XPC configuration (required by out-of-process file pickers).
        // Independently specify the expected URL key paths so the test catches
        // any unexpected key path additions.
        #if hasFeature(InferSendableFromCaptures)
        let hasDirectoryPathKeyPath: any KeyPath<URL, Bool> & Sendable = \URL.hasDirectoryPath
        let pathExtensionKeyPath: any KeyPath<URL, String> & Sendable = \URL.pathExtension
        let lastPathComponentKeyPath: any KeyPath<URL, String> & Sendable = \URL.lastPathComponent
        #else
        let hasDirectoryPathKeyPath = unsafeBitCast(\URL.hasDirectoryPath, to: (any KeyPath<URL, Bool> & Sendable).self)
        let pathExtensionKeyPath = unsafeBitCast(\URL.pathExtension, to: (any KeyPath<URL, String> & Sendable).self)
        let lastPathComponentKeyPath = unsafeBitCast(\URL.lastPathComponent, to: (any KeyPath<URL, String> & Sendable).self)
        #endif

        var config = PredicateCodableConfiguration.standardConfiguration
        config.allowKeyPath(hasDirectoryPathKeyPath, identifier: "URL.hasDirectoryPath")
        config.allowKeyPath(pathExtensionKeyPath, identifier: "URL.pathExtension")
        config.allowKeyPath(lastPathComponentKeyPath, identifier: "URL.lastPathComponent")

        let encoded1 = try JSONEncoder().encode(pred1, configuration: config)
        XCTAssertFalse(encoded1.isEmpty)
        let decoded1 = try JSONDecoder().decode(Predicate<URL>.self, from: encoded1, configuration: config)
        XCTAssertTrue(try decoded1.evaluate(URL(fileURLWithPath: "/tmp/config.INI", isDirectory: false)))
        XCTAssertTrue(try decoded1.evaluate(URL(fileURLWithPath: "/tmp/export.Json", isDirectory: false)))
        XCTAssertFalse(try decoded1.evaluate(URL(fileURLWithPath: "/tmp/file.jsön", isDirectory: false)))
        XCTAssertFalse(try decoded1.evaluate(URL(fileURLWithPath: "/tmp/file.ß", isDirectory: false)))

        let encoded3 = try JSONEncoder().encode(pred3, configuration: config)
        XCTAssertFalse(encoded3.isEmpty)
        let decoded3 = try JSONDecoder().decode(Predicate<URL>.self, from: encoded3, configuration: config)
        XCTAssertTrue(try decoded3.evaluate(URL(fileURLWithPath: "/tmp/note-2026-DRAFT.MD", isDirectory: false)))
        XCTAssertFalse(try decoded3.evaluate(URL(fileURLWithPath: "/tmp/note-2026-draft.txt", isDirectory: false)))

        let encoded4 = try JSONEncoder().encode(pred4, configuration: config)
        XCTAssertFalse(encoded4.isEmpty)
        let decoded4 = try JSONDecoder().decode(Predicate<URL>.self, from: encoded4, configuration: config)
        XCTAssertTrue(try decoded4.evaluate(URL(fileURLWithPath: "/tmp/note-summary.any", isDirectory: false)))
        XCTAssertFalse(try decoded4.evaluate(URL(fileURLWithPath: "/tmp/other-summary.any", isDirectory: false)))
    }

    // MARK: - search-selection Parser Parity, Plan & TextSelection Codec

    func testSearchSelectionSpecMatchesRubyVocabularyValidation() {
        XCTAssertEqual(
            ScrollAndSearchModifiers.searchSelectionSpec("search_sel"),
            ScrollAndSearchModifiers.SearchSelectionSpec(local: "search_sel")
        )
        XCTAssertEqual(
            ScrollAndSearchModifiers.searchSelectionSpec("range-1"),
            ScrollAndSearchModifiers.SearchSelectionSpec(local: "range-1")
        )

        let invalid = [
            "",
            "   ",
            "\t",
            "\u{00A0}",
            " search_sel",
            "search_sel ",
            "\u{00A0}search_sel",
            "search_sel\u{00A0}",
            "two words",
            "two\u{00A0}words",
            "$search_sel",
            "line1\nline2",
            "line1\rline2",
            "line1\u{000B}line2",
            "line1\u{000C}line2",
            "line1\u{0085}line2",
            "line1\u{2028}line2",
            "line1\u{2029}line2",
        ]
        for raw in invalid {
            XCTAssertNil(
                ScrollAndSearchModifiers.searchSelectionSpec(raw),
                "expected searchSelectionSpec to reject \(raw.debugDescription)"
            )
        }
    }

    func testSearchSelectionStylePlanResolvesLastValidEntry() {
        let entries: [(name: String, value: String)] = [
            ("search-selection", "first_sel"),
            ("search-selection", "second_sel"),
            ("search-selection", "$bad_prefix"),
        ]
        let plan = ScrollAndSearchModifiers.SearchSelectionStylePlan.resolve(from: entries)
        XCTAssertEqual(
            plan,
            ScrollAndSearchModifiers.SearchSelectionStylePlan(
                spec: ScrollAndSearchModifiers.SearchSelectionSpec(local: "second_sel"),
                anchorIndex: 1
            )
        )
        XCTAssertNil(ScrollAndSearchModifiers.SearchSelectionStylePlan.resolve(from: [("search-selection", "bad name")]))
    }

    func testSearchSelectionRoundTripsRangesInsertionPointsEmojiAndStaleIndicesSafely() throws {
        guard #available(iOS 18, macOS 15, *) else { return }
        let spec = ScrollAndSearchModifiers.SearchSelectionSpec(local: "sel")
        let text = "Hi 👨‍👩‍👧‍👦 café" // 9 grapheme clusters

        // Empty -> nil -> ""
        XCTAssertNil(spec.resolvedSelection(storedValue: "", in: text))
        XCTAssertEqual(spec.encodeSelection(nil, in: text), "")

        // Shorthand insertion point "3" round-trips to "3..3" and does not trigger spurious writes.
        let caret = try XCTUnwrap(spec.resolvedSelection(storedValue: "3", in: text))
        XCTAssertTrue(caret.isInsertion)
        XCTAssertEqual(spec.encodeSelection(caret, in: text), "3..3")
        XCTAssertNil(spec.nextStoredValue(selection: caret, currentStoredValue: "3", in: text))
        XCTAssertEqual(spec.nextStoredValue(selection: caret, currentStoredValue: "0..2", in: text), "3..3")

        // Single range spanning multi-scalar emoji + accented chars.
        let rangeSel = try XCTUnwrap(spec.resolvedSelection(storedValue: "3..8", in: text))
        XCTAssertEqual(spec.encodeSelection(rangeSel, in: text), "3..8")

        // Multi-selection ranges.
        let multiSel = try XCTUnwrap(spec.resolvedSelection(storedValue: "0..2,5..9", in: text))
        XCTAssertEqual(spec.encodeSelection(multiSel, in: text), "0..2,5..9")

        // Out-of-bounds offsets clamp safely without trapping.
        let clamped = try XCTUnwrap(spec.resolvedSelection(storedValue: "0..999", in: text))
        XCTAssertEqual(spec.encodeSelection(clamped, in: text), "0..\(text.count)")

        // Invalid range strings return nil safely.
        for bad in ["-1..2", "5..2", "abc", "1..2..3", "1..", "..2", "1..2,", ",1..2"] {
            XCTAssertNil(spec.resolvedSelection(storedValue: bad, in: text), "expected \(bad) to resolve to nil")
        }

        // Stale TextSelection from a longer string must not trap when encoded against a shorter string.
        let longer = "a very long search query string"
        let staleSel = try XCTUnwrap(spec.resolvedSelection(storedValue: "20..25", in: longer))
        XCTAssertEqual(spec.encodeSelection(staleSel, in: "short"), "")
    }

    // MARK: - Fast-Path Exclusions & Structural Identity

    @MainActor
    func testNewModifiersAreExcludedFromBoxAndTypographyFastPaths() {
        for style in [
            "file-importer $importing; plain-text; imported",
            "file-exporter $exporting; $body; plain-text; exported",
            "file-mover $moving; documents/a.txt; moved",
            "file-dialog-url-enabled ext: json; directories",
            "search-selection search_sel",
        ] {
            let parsed = ParsedStyle.of(style)
            XCTAssertNil(parsed.boxSpec, "\(style) must not match StyledBox fast path")
            XCTAssertNil(parsed.typographySpec, "\(style) must not match StyledTypography fast path")
        }
    }

    #if os(macOS)
    private final class StateProbeBox {
        var tokens: [UUID] = []
        var appearCount = 0
    }

    private struct StatefulProbeView: View {
        @State private var token = UUID()
        let box: StateProbeBox

        var body: some View {
            let _ = record()
            Text("Probe \(token.uuidString.prefix(4))")
                .onAppear { box.appearCount += 1 }
        }

        private func record() {
            if box.tokens.last != token {
                box.tokens.append(token)
            }
        }
    }

    @MainActor
    func testFileDialogAndSearchSelectionStepsTrackLocalStateBoxesDirectly() throws {
        let host = makeHost()
        host.locals.of(host.root).declare("""
        importing false
        exporting false
        export_body initial
        moving false
        move_path documents/a.txt
        """)
        // Seed host.typed so we prove steps track LocalState.Box directly rather
        // than short-circuiting through unobserved host.typed.
        host.typed[host.root] = [
            "importing": "false",
            "exporting": "false",
            "moving": "false",
        ]

        let importerSpec = try XCTUnwrap(FileDialogModifiers.fileImporterSpec("$importing; plain-text; imported"))
        let importerStep = FileImporterStep(spec: importerSpec, route: host.root, host: host, args: [:])
        let importChanges = LockedBox(0)
        XCTAssertFalse(withObservationTracking { importerStep.isPresented } onChange: { importChanges.withValue { $0 += 1 } })
        host.write("true", to: "importing", on: host.root, moving: false)
        XCTAssertEqual(importChanges.withValue { $0 }, 1)
        XCTAssertTrue(importerStep.isPresented)

        let exporterSpec = try XCTUnwrap(FileDialogModifiers.fileExporterSpec("$exporting; $export_body; plain-text; exported"))
        let exporterStep = FileExporterStep(spec: exporterSpec, route: host.root, host: host, args: [:])
        let exportBodyChanges = LockedBox(0)
        XCTAssertEqual(
            withObservationTracking { exporterStep.contentText } onChange: { exportBodyChanges.withValue { $0 += 1 } },
            "initial"
        )
        host.write("updated", to: "export_body", on: host.root, moving: false)
        XCTAssertEqual(exportBodyChanges.withValue { $0 }, 1)
        XCTAssertEqual(exporterStep.contentText, "updated")

        let moverSpec = try XCTUnwrap(FileDialogModifiers.fileMoverSpec("$moving; $move_path; moved"))
        let moverStep = FileMoverStep(spec: moverSpec, route: host.root, host: host, args: [:])

        // While hidden (isPresented == false), presentedFileURL is nil and does not
        // evaluate resolvedFileURL or subscribe to move_path changes.
        let hiddenMoverChanges = LockedBox(0)
        XCTAssertNil(withObservationTracking { moverStep.presentedFileURL } onChange: { hiddenMoverChanges.withValue { $0 += 1 } })
        host.write("documents/b.txt", to: "move_path", on: host.root, moving: false)
        XCTAssertEqual(hiddenMoverChanges.withValue { $0 }, 0, "hidden FileMoverStep must not resolve or observe source path")

        // Transitioning to presented fires observation and resolves cleanly.
        host.write("true", to: "moving", on: host.root, moving: false)
        XCTAssertEqual(hiddenMoverChanges.withValue { $0 }, 1)
        let presentedMoverChanges = LockedBox(0)
        let presentedURL = withObservationTracking { moverStep.presentedFileURL } onChange: { presentedMoverChanges.withValue { $0 += 1 } }
        XCTAssertEqual(presentedURL?.lastPathComponent, "b.txt")

        // While presented, updating move_path notifies and invalid paths resolve to nil.
        host.write("../etc/passwd", to: "move_path", on: host.root, moving: false)
        XCTAssertEqual(presentedMoverChanges.withValue { $0 }, 1)
        XCTAssertNil(moverStep.presentedFileURL)
        XCTAssertNil(moverStep.resolvedFileURL)

        // Direct resolvedFileURL remains callable even when hidden.
        host.write("documents/a.txt", to: "move_path", on: host.root, moving: false)
        host.write("false", to: "moving", on: host.root, moving: false)
        XCTAssertNil(moverStep.presentedFileURL)
        let moverChanges = LockedBox(0)
        XCTAssertNotNil(withObservationTracking { moverStep.resolvedFileURL } onChange: { moverChanges.withValue { $0 += 1 } })
        host.write("../etc/passwd", to: "move_path", on: host.root, moving: false)
        XCTAssertEqual(moverChanges.withValue { $0 }, 1)
        XCTAssertNil(moverStep.resolvedFileURL)
    }

    @MainActor
    func testFileExporterStepDefersContentObservationAndDocumentConstructionUntilPresented() throws {
        let host = makeHost()
        host.locals.of(host.root).declare("""
        exporting false
        export_body initial
        """)

        let spec = try XCTUnwrap(FileDialogModifiers.fileExporterSpec("$exporting; $export_body; json; export.json; exported"))
        let step = FileExporterStep(spec: spec, route: host.root, host: host, args: [:])

        // While hidden (isPresented == false), presentedDocument is nil and does not
        // observe contentLocal changes.
        let hiddenChanges = LockedBox(0)
        XCTAssertNil(withObservationTracking { step.presentedDocument } onChange: { hiddenChanges.withValue { $0 += 1 } })
        host.write("{\"k\":1}", to: "export_body", on: host.root, moving: false)
        XCTAssertEqual(hiddenChanges.withValue { $0 }, 0, "hidden FileExporterStep must not observe contentLocal")
        XCTAssertNil(step.presentedDocument)

        // Transitioning to presented notifies the hidden observation and populates the document.
        host.write("true", to: "exporting", on: host.root, moving: false)
        XCTAssertEqual(hiddenChanges.withValue { $0 }, 1)

        let presentedChanges = LockedBox(0)
        let doc = withObservationTracking { step.presentedDocument } onChange: { presentedChanges.withValue { $0 += 1 } }
        XCTAssertEqual(
            doc,
            FileDialogModifiers.ExportedTextDocument(text: "{\"k\":1}", contentType: .json)
        )

        // While presented, updating contentLocal triggers observation and updates presentedDocument.
        host.write("{\"k\":2}", to: "export_body", on: host.root, moving: false)
        XCTAssertEqual(presentedChanges.withValue { $0 }, 1)
        XCTAssertEqual(
            step.presentedDocument,
            FileDialogModifiers.ExportedTextDocument(text: "{\"k\":2}", contentType: .json)
        )

        // Returning to hidden drops the document and stops observing contentLocal again.
        host.write("false", to: "exporting", on: host.root, moving: false)
        let hiddenAgainChanges = LockedBox(0)
        XCTAssertNil(withObservationTracking { step.presentedDocument } onChange: { hiddenAgainChanges.withValue { $0 += 1 } })
        host.write("{\"k\":3}", to: "export_body", on: host.root, moving: false)
        XCTAssertEqual(hiddenAgainChanges.withValue { $0 }, 0, "re-hidden FileExporterStep must not observe contentLocal")
        XCTAssertNil(step.presentedDocument)
    }

    @MainActor
    func testFileDialogAndSearchSelectionPreserveChildStateAcrossLocalWrites() throws {
        let box = StateProbeBox()
        var views = Screens()
        views.register("FileDialogStateProbe") { _, _ in StatefulProbeView(box: box) }
        let host = makeHost(views: views)
        host.locals.of(host.root).declare("""
        importing false
        exporting false
        export_body hello
        moving false
        move_path documents/draft.txt
        search_sel
        """)

        let node = Node(
            kind: "navigation",
            id: "files-root",
            text: "",
            action: "",
            params: [:],
            args: [:],
            props: [
                "title": "Files",
                "with": """
                file-dialog-url-enabled ext: txt, json; directories
                file-importer $importing; plain-text, json; imported
                file-exporter $exporting; $export_body; plain-text; draft.txt; exported
                file-mover $moving; $move_path; moved
                search-selection search_sel
                """,
            ],
            children: [
                Node(kind: "search-bar", id: "", text: "Search", action: "find", params: [:], args: [:], props: ["name": "q", "value": "hello world"], children: []),
                Node(kind: "swift", id: "", text: "FileDialogStateProbe", action: "", params: [:], args: [:], props: [:], children: []),
            ]
        )

        let hosting = NSHostingView(rootView: NodeView(node: node, route: host.root, host: host).frame(width: 280, height: 180))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 180),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        func pump() {
            for _ in 0..<3 {
                hosting.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                hosting.layoutSubtreeIfNeeded()
            }
        }

        pump()
        let initialToken = try XCTUnwrap(box.tokens.first, "state probe should mount")
        XCTAssertEqual(box.appearCount, 1)

        // Updating export content, move path, and search selection locals must preserve child @State.
        host.write("updated content", to: "export_body", on: host.root, moving: false)
        host.write("documents/other.txt", to: "move_path", on: host.root, moving: false)
        host.write("0..5", to: "search_sel", on: host.root, moving: false)
        pump()
        XCTAssertEqual(box.tokens, [initialToken], "updating file dialog and search selection locals must preserve child @State")
        XCTAssertEqual(box.appearCount, 1)
    }
    #endif
}
