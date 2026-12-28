import Foundation
import XCTest
@testable import InstantRecordNative

final class AppHostShellTests: XCTestCase {
    private let mailbox = Route("mailbox", ["member": "maya", "inbox": "support"])
    private let billing = Route("mailbox", ["member": "maya", "inbox": "billing"])
    private let broken = Route("mailbox", ["member": "maya", "inbox": "broken"])
    private let sqliteBytes = Data("SQLite format 3\0prebuilt-shell-payload".utf8)
    private let fingerprint = "fp-shell-rollback"
    private let companions = ["-wal", "-shm", "-journal"]

    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ir-shell-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private func dbPath(_ name: String) -> String {
        tempDir.appendingPathComponent("\(name).sqlite3").path
    }

    private func writeFile(_ path: String, text: String) throws {
        try Data(text.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    private func readText(_ path: String) -> String? {
        FileManager.default.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) }
    }

    private func shellLeftovers() -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: tempDir.path)) ?? []
        return items.filter { $0.contains(".shell.") || $0.contains(".shell-backup.") }
    }

    private func pass(_ host: AppHost, clock: ManualClock) {
        host.settle()
        clock.fire()
        host.settle()
    }

    // An async test holds the main queue, where the host puts its notices,
    // until it waits.
    @MainActor
    private func mainQueue() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    @MainActor
    private func drain(_ host: AppHost) async {
        for _ in 0..<3 {
            await mainQueue()
            host.thread.wait()
            host.network.sync(flags: .barrier) {}
        }
        host.thread.wait()
        await mainQueue()
    }

    private func makeHost(
        engine: SpyEngine,
        clock: ManualClock,
        reachability: ManualReachability = ManualReachability(),
        fetched: LockedArray<String>? = nil,
        offline: LockedFlag? = nil,
        resets: LockedFlag? = nil,
        grantCursor: Int = 42,
        grantIdentity: String = "id-ada"
    ) -> AppHost {
        let supportPath = dbPath("support")
        let billingPath = dbPath("billing")
        let brokenPath = dbPath("broken")
        let fp = fingerprint
        let shellData = sqliteBytes

        return AppHost(
            engine: engine,
            root: mailbox,
            store: { route in
                let inbox = route.params["inbox"] ?? "support"
                let path: String
                switch inbox {
                case "billing": path = billingPath
                case "broken": path = brokenPath
                default: path = supportPath
                }
                return AppHost.Store(database: path, endpoint: "http://example.test/maya-\(inbox)")
            },
            follows: false,
            exchange: { request in
                let line = String(request.prefix { $0 != "\n" }).replacingOccurrences(of: "http://example.test", with: "")
                fetched?.append(line)
                if offline?.value == true {
                    return Transport.offline
                }
                if line.contains("/shell?fingerprint=\(fp)") {
                    return "200\n{\"cursor\":\(grantCursor),\"identity\":\"\(grantIdentity)\",\"path\":\"/shell/file?token=signed\"}"
                }
                if resets?.value == true, line.contains("/events?") {
                    resets?.value = false
                    return "200\nevent: reset\ndata: {}\n\n"
                }
                return "200\n"
            },
            download: { _ in
                if offline?.value == true {
                    return nil
                }
                return (200, shellData)
            },
            clock: clock,
            reachability: reachability
        )
    }

    // MARK: - Tests

    func testSuccessfulShellPromotionCleansUpStagedAndBackupFilesWithCompanions() throws {
        let target = dbPath("support")
        try writeFile(target, text: "orig-db")
        try writeFile(target + "-wal", text: "orig-wal")
        try writeFile(target + "-shm", text: "orig-shm")
        try writeFile(target + "-journal", text: "orig-journal")

        let engine = SpyEngine()
        engine.shellFingerprint = fingerprint
        engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: [])

        let stagedPathBox = LockedBox<String?>(nil)
        let stagedExistedDuringPromoteOpen = LockedFlag(false)
        engine.onUse = { path, _ in
            if path.contains(".shell.") {
                stagedPathBox.value = path
                // Simulate SQLite creating companion files when opening the staged shell.
                try? Data("staged-wal".utf8).write(to: URL(fileURLWithPath: path + "-wal"))
                try? Data("staged-shm".utf8).write(to: URL(fileURLWithPath: path + "-shm"))
                engine.setState(for: path, bootstrapped: true, cursor: 42, identity: "id-ada", rows: ["shell-1", "shell-2"])
                return .ok
            }
            if path == target, let staged = stagedPathBox.value {
                // Copy-on-write keeps `staged` on disk while `engine.open(target)` runs.
                stagedExistedDuringPromoteOpen.value = FileManager.default.fileExists(atPath: staged)
                engine.setState(for: path, bootstrapped: true, cursor: 42, identity: "id-ada", rows: ["shell-1", "shell-2"])
            }
            return .ok
        }

        let clock = ManualClock()
        let fetched = LockedArray<String>()
        let host = makeHost(engine: engine, clock: clock, fetched: fetched)
        let replaced = LockedFlag(false)
        host.replaced = { replaced.value = true }

        host.start()
        host.settle()
        XCTAssertTrue(host.fetchingFirst)

        pass(host, clock: clock)

        XCTAssertTrue(stagedExistedDuringPromoteOpen.value, "staged shell must stay on disk while engine.open(target) runs")
        XCTAssertTrue(replaced.value)
        XCTAssertFalse(host.fetchingFirst)
        XCTAssertNil(host.status.message)
        XCTAssertEqual(host.screens[mailbox]?.children.map(\.id), ["shell-1", "shell-2"])
        XCTAssertEqual(FileManager.default.contents(atPath: target), sqliteBytes)
        XCTAssertEqual(shellLeftovers(), [], "staged and backup files (and their companions) must be removed after promotion")
        for suffix in companions {
            XCTAssertFalse(FileManager.default.fileExists(atPath: target + suffix), "old target companion \(suffix) must not survive promotion")
        }
        XCTAssertFalse(fetched.values.contains { $0.contains("/bootstrap") })

        // Catch-up pass continues from the shell's cursor and identity.
        pass(host, clock: clock)
        XCTAssertEqual(
            fetched.values,
            ["GET /maya-support/shell?fingerprint=\(fingerprint)", "GET /maya-support/events?after=42&window=0&identity=id-ada"]
        )
    }

    private let refused = """
    {"id":"n-1","mutation_id":"m-1","kind":"rejected","record_type":"AuthNote","record_id":"a-1","operation":"destroy","reason":"Not yours","attempted_changes":{},"server_attributes":{"title":"Payroll"},"server_version":1}
    """

    // A reset takes out what one person was sent and keeps the rest of the
    // file, so the bootstrap after it must not swap the file for a shell.
    func testAResetInAPassStartsOverAtOnceAndInTheSameFile() {
        let engine = SpyEngine()
        engine.shellFingerprint = fingerprint
        let clock = ManualClock()
        let fetched = LockedArray<String>()
        let resets = LockedFlag(true)
        let host = makeHost(engine: engine, clock: clock, fetched: fetched, resets: resets)
        host.start()

        engine.told = ["sync": "records_changed\nsync_notice:" + refused]
        pass(host, clock: clock)
        XCTAssertEqual(fetched.values, ["GET /maya-support/events?after=7&window=0"])
        XCTAssertEqual(host.notices, [], "a notice of the last person's outlived their rows")
        pass(host, clock: clock)

        XCTAssertEqual(fetched.values.last, "GET /maya-support/bootstrap")
        XCTAssertEqual(fetched.values.count, 2)
        XCTAssertEqual(engine.openCalls, [])
    }

    @MainActor
    func testAResetOnTheStreamStartsOverAtOnceAndInTheSameFile() async {
        let engine = SpyEngine()
        engine.shellFingerprint = fingerprint
        let clock = ManualClock()
        let fetched = LockedArray<String>()
        let host = makeHost(engine: engine, clock: clock, fetched: fetched)
        host.start()
        engine.told = ["sync": "records_changed\nsync_notice:" + refused]
        pass(host, clock: clock)
        await mainQueue()
        XCTAssertEqual(host.notices.map(\.id), ["n-1"])
        engine.told = [:]
        let before = fetched.values.count

        await host.feed("event: reset\ndata: {}\n\n", from: AppHost.Store(database: dbPath("support"), endpoint: "http://example.test/maya-support"))
        pass(host, clock: clock)
        await mainQueue()

        XCTAssertEqual(Array(fetched.values.dropFirst(before)), ["GET /maya-support/bootstrap"])
        XCTAssertEqual(host.notices, [], "a notice of the last person's outlived their rows")
        XCTAssertEqual(engine.openCalls, [])
    }

    func testPromotionFailureRollsBackTargetAndAllCompanionsWithLiveStagedForRescue() throws {
        let target = dbPath("support")
        try writeFile(target, text: "orig-db")
        try writeFile(target + "-wal", text: "orig-wal")
        try writeFile(target + "-shm", text: "orig-shm")
        try writeFile(target + "-journal", text: "orig-journal")

        let engine = SpyEngine()
        engine.shellFingerprint = fingerprint
        engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: ["orig-row"])

        let stagedPathBox = LockedBox<String?>(nil)
        let targetOpenAttempt = LockedBox<Int>(0)
        let restoredBytesMatchDuringReopen = LockedFlag(false)

        engine.onUse = { path, _ in
            if path.contains(".shell.") {
                stagedPathBox.value = path
                engine.setState(for: path, bootstrapped: true, cursor: 42, identity: "id-ada", rows: ["shell-1"])
                return .ok
            }
            if path == target {
                let attempt = targetOpenAttempt.withLock { count -> Int in
                    count += 1
                    return count
                }
                if attempt == 1 {
                    // Simulate SQLite writing new companions onto the copied target before failing.
                    try? Data("new-wal".utf8).write(to: URL(fileURLWithPath: target + "-wal"))
                    try? Data("new-shm".utf8).write(to: URL(fileURLWithPath: target + "-shm"))
                    try? Data("new-journal".utf8).write(to: URL(fileURLWithPath: target + "-journal"))
                    return .fail("SQLITE_CANTOPEN: promoted shell failed")
                }
                if attempt == 2 {
                    let allRestored =
                        FileManager.default.contents(atPath: target) == Data("orig-db".utf8) &&
                        FileManager.default.contents(atPath: target + "-wal") == Data("orig-wal".utf8) &&
                        FileManager.default.contents(atPath: target + "-shm") == Data("orig-shm".utf8) &&
                        FileManager.default.contents(atPath: target + "-journal") == Data("orig-journal".utf8)
                    restoredBytesMatchDuringReopen.value = allRestored
                    return .ok
                }
            }
            return .ok
        }

        let clock = ManualClock()
        let fetched = LockedArray<String>()
        let host = makeHost(engine: engine, clock: clock, fetched: fetched)
        host.start()
        pass(host, clock: clock)

        let staged = try XCTUnwrap(stagedPathBox.value)
        XCTAssertEqual(engine.rescueAttempts, [SpyEngine.RescueAttempt(path: staged, existed: true)])
        XCTAssertTrue(restoredBytesMatchDuringReopen.value, "original DB and all companions must be restored before reopen")
        XCTAssertEqual(readText(target), "orig-db")
        XCTAssertEqual(readText(target + "-wal"), "orig-wal")
        XCTAssertEqual(readText(target + "-shm"), "orig-shm")
        XCTAssertEqual(readText(target + "-journal"), "orig-journal")
        XCTAssertEqual(shellLeftovers(), [], "no staged or backup leftovers may remain after clean rollback")
        XCTAssertEqual(
            fetched.values,
            ["GET /maya-support/shell?fingerprint=\(fingerprint)", "GET /maya-support/bootstrap"]
        )
        XCTAssertNil(host.status.message)
        XCTAssertFalse(host.fetchingFirst)
    }

    func testPromotionFailureRemovesNewlyCreatedTargetCompanionsWhenOriginalHadNone() throws {
        let target = dbPath("support")
        try writeFile(target, text: "orig-only-db")

        let engine = SpyEngine()
        engine.shellFingerprint = fingerprint
        engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: ["orig-row"])

        let targetOpenAttempt = LockedBox<Int>(0)
        let companionsAbsentDuringReopen = LockedFlag(false)
        engine.onUse = { path, _ in
            if path.contains(".shell.") {
                engine.setState(for: path, bootstrapped: true, cursor: 42, identity: "id-ada", rows: ["shell-1"])
                return .ok
            }
            if path == target {
                let attempt = targetOpenAttempt.withLock { count -> Int in
                    count += 1
                    return count
                }
                if attempt == 1 {
                    try? Data("stale-wal".utf8).write(to: URL(fileURLWithPath: target + "-wal"))
                    try? Data("stale-shm".utf8).write(to: URL(fileURLWithPath: target + "-shm"))
                    try? Data("stale-journal".utf8).write(to: URL(fileURLWithPath: target + "-journal"))
                    return .fail("SQLITE_IOERR: open promoted failed")
                }
                if attempt == 2 {
                    companionsAbsentDuringReopen.value = self.companions.allSatisfy {
                        !FileManager.default.fileExists(atPath: target + $0)
                    }
                    return .ok
                }
            }
            return .ok
        }

        let clock = ManualClock()
        let host = makeHost(engine: engine, clock: clock)
        host.start()
        pass(host, clock: clock)

        XCTAssertTrue(companionsAbsentDuringReopen.value, "newly created companions must be removed before reopening original DB")
        XCTAssertEqual(readText(target), "orig-only-db")
        for suffix in companions {
            XCTAssertFalse(FileManager.default.fileExists(atPath: target + suffix), "stale companion \(suffix) remained after rollback")
        }
        XCTAssertEqual(shellLeftovers(), [])
    }

    func testPartialBackupRestoreFailureTriggersUndoRestoredWithNoStaleTargetCompanions() throws {
        let target = dbPath("support")
        try writeFile(target, text: "orig-db")
        try writeFile(target + "-wal", text: "orig-wal")

        let engine = SpyEngine()
        engine.shellFingerprint = fingerprint
        engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: ["orig-row"])

        let stagedPathBox = LockedBox<String?>(nil)
        let backupPathBox = LockedBox<String?>(nil)
        engine.onUse = { path, _ in
            if path.contains(".shell.") {
                stagedPathBox.value = path
                engine.setState(for: path, bootstrapped: true, cursor: 42, identity: "id-ada", rows: ["shell-1"])
                return .ok
            }
            if path == target {
                // Create newly spawned target companions, and remove the backed-up `-wal`
                // so restoring `backup` succeeds while restoring `backup-wal` throws and invokes `undoRestored`.
                try? Data("stale-shm".utf8).write(to: URL(fileURLWithPath: target + "-shm"))
                try? Data("stale-journal".utf8).write(to: URL(fileURLWithPath: target + "-journal"))
                let items = (try? FileManager.default.contentsOfDirectory(atPath: self.tempDir.path)) ?? []
                if let backupWal = items.first(where: { $0.contains(".shell-backup.") && $0.hasSuffix("-wal") }) {
                    let backupMain = String(backupWal.dropLast("-wal".count))
                    backupPathBox.value = self.tempDir.appendingPathComponent(backupMain).path
                    try? FileManager.default.removeItem(atPath: self.tempDir.appendingPathComponent(backupWal).path)
                }
                return .fail("SQLITE_CANTOPEN: promoted shell failed")
            }
            return .ok
        }

        let clock = ManualClock()
        let host = makeHost(engine: engine, clock: clock)
        host.start()
        pass(host, clock: clock)

        let staged = try XCTUnwrap(stagedPathBox.value)
        let backup = try XCTUnwrap(backupPathBox.value)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target), "undoRestored must move partially restored main DB back to backup")
        for suffix in companions {
            XCTAssertFalse(FileManager.default.fileExists(atPath: target + suffix), "no stale companion \(suffix) may remain after undoRestored")
        }
        XCTAssertEqual(readText(backup), "orig-db", "undoRestored must preserve the original DB in backup")
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged), "staged shell must stay retained while unavailable")
        XCTAssertEqual(
            host.status.error,
            "Could not restore local database after shell promotion failed: SQLITE_CANTOPEN: promoted shell failed"
        )
        XCTAssertEqual(host.status.syncError, host.status.error)
        XCTAssertFalse(host.fetchingFirst)
    }

    func testDoubleFailureTransitionsToUnavailableRetainsStagedSuppressesNonGetPageSyncAndSurfacesExactMessage() async throws {
        let target = dbPath("support")
        try writeFile(target, text: "orig-db")

        let engine = SpyEngine()
        engine.shellFingerprint = fingerprint
        engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: ["orig-row"])

        let stagedPathBox = LockedBox<String?>(nil)
        let targetOpenAttempt = LockedBox<Int>(0)
        engine.onUse = { path, _ in
            if path.contains(".shell.") {
                stagedPathBox.value = path
                engine.setState(for: path, bootstrapped: true, cursor: 42, identity: "id-ada", rows: ["shell-1"])
                return .ok
            }
            if path == target {
                let attempt = targetOpenAttempt.withLock { count -> Int in
                    count += 1
                    return count
                }
                if attempt == 1 {
                    return .fail("SQLITE_CANTOPEN: promoted shell failed")
                }
                return .fail("SQLITE_CORRUPT: rollback reopen failed")
            }
            return .ok
        }

        let clock = ManualClock()
        let fetched = LockedArray<String>()
        let host = makeHost(engine: engine, clock: clock, fetched: fetched)
        host.start()
        pass(host, clock: clock)

        let staged = try XCTUnwrap(stagedPathBox.value)
        let expected = "Could not reopen local database after shell promotion failed: SQLITE_CORRUPT: rollback reopen failed"

        XCTAssertEqual(
            engine.rescueAttempts,
            [
                SpyEngine.RescueAttempt(path: staged, existed: true),
                SpyEngine.RescueAttempt(path: staged, existed: true),
            ]
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged), "staged shell must be retained until recovery")
        XCTAssertEqual(host.status.error, expected)
        XCTAssertEqual(host.status.syncError, expected)
        XCTAssertEqual(host.status.message, expected)
        XCTAssertFalse(host.fetchingFirst)
        XCTAssertFalse(clock.waiting, "unavailable state must not spin a sync retry timer")
        XCTAssertFalse(fetched.values.contains { $0.contains("/bootstrap") })

        // Verify all subsequent operations while unavailable avoid the engine,
        // suppress sync scheduling, and surface the exact unavailable message.
        engine.resetCalls()
        await MainActor.run { host.dismissError() }
        XCTAssertNil(host.status.message)

        let postReply = await host.page("POST /items HTTP/1.1\r\n\r\ntitle=Test")
        host.settle()
        XCTAssertNil(postReply)
        XCTAssertFalse(clock.waiting, "non-GET page() must suppress sync when database is unavailable")
        XCTAssertEqual(host.status.error, expected)
        XCTAssertEqual(engine.calls, [])

        await MainActor.run { host.dismissError() }
        let getReply = await host.page("GET /items HTTP/1.1\r\n\r\n")
        host.settle()
        XCTAssertNil(getReply)
        XCTAssertFalse(clock.waiting)
        XCTAssertEqual(host.status.error, expected)
        XCTAssertEqual(engine.calls, [])

        await MainActor.run { host.dismissError() }
        let form = try XCTUnwrap(WriteForm(
            path: "/ir/sync_notices/writes/retry",
            mount: "/ir",
            body: "record_type=Note&record_id=n-1"
        ))
        let takeProblem = await host.take(form, of: target)
        host.settle()
        XCTAssertEqual(takeProblem, expected, "take() must surface the exact unavailable error message")
        XCTAssertEqual(host.status.error, expected)
        XCTAssertFalse(clock.waiting, "take() must suppress sync when database is unavailable")
        XCTAssertEqual(engine.calls, [])

        await MainActor.run { host.dismissError() }
        let changeDone = LockedBox<String?>(nil)
        host.changeWrite(.retry, type: "Note", id: "n-1") { changeDone.value = $0 }
        host.settle()
        XCTAssertEqual(changeDone.value, expected)
        XCTAssertEqual(host.status.error, expected)
        XCTAssertFalse(clock.waiting)
        XCTAssertEqual(engine.calls, [])

        await MainActor.run { host.dismissError() }
        host.perform("archive", args: ["id": "m1"], on: mailbox)
        host.settle()
        XCTAssertEqual(host.status.error, expected)
        XCTAssertFalse(clock.waiting)
        XCTAssertEqual(engine.calls, [])

        let routes = await host.routes()
        host.settle()
        XCTAssertNil(routes)
        XCTAssertEqual(engine.calls, [])

        host.sync()
        pass(host, clock: clock)
        XCTAssertEqual(host.status.error, expected)
        XCTAssertEqual(host.status.syncError, expected)
        XCTAssertFalse(clock.waiting)
        XCTAssertEqual(engine.calls, [])
    }

    func testFailedReplacePreservesUnavailableMessageAndOfflineReplaceRecoveryClearsSyncErrorAndRetainedStagedShell() throws {
        let target = dbPath("support")
        let billingDB = dbPath("billing")
        let brokenDB = dbPath("broken")
        try writeFile(target, text: "orig-db")
        try writeFile(billingDB, text: "billing-db")

        let engine = SpyEngine()
        engine.shellFingerprint = fingerprint
        engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: ["orig-row"])
        engine.setState(for: billingDB, bootstrapped: true, cursor: 9, identity: "id-billing", rows: ["b1"])

        let stagedPathBox = LockedBox<String?>(nil)
        engine.onUse = { path, _ in
            if path.contains(".shell.") {
                stagedPathBox.value = path
                engine.setState(for: path, bootstrapped: true, cursor: 42, identity: "id-ada", rows: ["shell-1"])
                return .ok
            }
            if path == target {
                return .fail("SQLITE_CORRUPT: cannot open target")
            }
            if path == brokenDB {
                // Return an empty error string to ensure failed replace(with:) preserves
                // the exact unavailable message instead of wiping status.error.
                return .fail("")
            }
            return .ok
        }

        let clock = ManualClock()
        let offline = LockedFlag(false)
        let host = makeHost(engine: engine, clock: clock, offline: offline)
        host.start()
        pass(host, clock: clock)

        let staged = try XCTUnwrap(stagedPathBox.value)
        let expected = "Could not reopen local database after shell promotion failed: SQLITE_CORRUPT: cannot open target"
        XCTAssertEqual(host.status.error, expected)
        XCTAssertEqual(host.status.syncError, expected)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged))

        // Failed replace(with:) with an empty engine.error() must:
        // 1. Let NativeDatabase.open rescue back onto the still-retained staged file.
        // 2. Keep staged retained on disk.
        // 3. Preserve the exact unavailable error message in status.error and status.syncError.
        host.replace(with: broken)
        host.settle()
        XCTAssertEqual(engine.rescueAttempts.last, SpyEngine.RescueAttempt(path: staged, existed: true))
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged))
        XCTAssertEqual(host.status.error, expected)
        XCTAssertEqual(host.status.syncError, expected)
        XCTAssertEqual(host.root, mailbox)

        // Even after dismissing the banner, another failed replace(with:) re-surfaces the exact unavailable message.
        host.dismissError()
        host.replace(with: broken)
        host.settle()
        XCTAssertEqual(host.status.error, expected)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged))

        // Now recover via replace(with: billing) while OFFLINE.
        // Recovery must clear stale status.syncError and status.error and delete retainedStagedShell.
        offline.value = true
        host.replace(with: billing)
        pass(host, clock: clock)

        XCTAssertEqual(host.root, billing)
        XCTAssertEqual(host.screens[billing]?.children.map(\.id), ["b1"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged), "retainedStagedShell must be deleted after recovery")
        XCTAssertEqual(shellLeftovers(), [])
        XCTAssertEqual(host.status.error, "")
        XCTAssertEqual(host.status.syncError, "")
        XCTAssertTrue(host.status.offline)
        XCTAssertEqual(host.status.message, "Offline. Changes will send when you are back.")
    }

    func testRejectedShellReopenFailureEntersUnavailableAndCleansUpOnRecovery() throws {
        let target = dbPath("support")
        let billingDB = dbPath("billing")
        try writeFile(target, text: "orig-db")
        try writeFile(billingDB, text: "billing-db")

        let engine = SpyEngine()
        engine.shellFingerprint = fingerprint
        engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: ["orig-row"])
        engine.setState(for: billingDB, bootstrapped: true, cursor: 5, identity: "id-billing", rows: ["b1"])

        let stagedPathBox = LockedBox<String?>(nil)
        engine.onUse = { path, _ in
            if path.contains(".shell.") {
                stagedPathBox.value = path
                // Wrong cursor (999 != 42) rejects the shell before promotion.
                engine.setState(for: path, bootstrapped: true, cursor: 999, identity: "id-ada", rows: ["bad-shell"])
                return .ok
            }
            if path == target {
                return .fail("SQLITE_IOERR: original unreadable")
            }
            return .ok
        }

        let clock = ManualClock()
        let fetched = LockedArray<String>()
        let host = makeHost(engine: engine, clock: clock, fetched: fetched)
        host.start()
        pass(host, clock: clock)

        let staged = try XCTUnwrap(stagedPathBox.value)
        let expected = "Could not reopen local database after rejecting shell: SQLITE_IOERR: original unreadable"
        XCTAssertEqual(engine.rescueAttempts, [SpyEngine.RescueAttempt(path: staged, existed: true)])
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged))
        XCTAssertEqual(host.status.error, expected)
        XCTAssertEqual(host.status.syncError, expected)
        XCTAssertFalse(host.fetchingFirst)
        XCTAssertFalse(fetched.values.contains { $0.contains("/bootstrap") })

        host.replace(with: billing)
        pass(host, clock: clock)

        XCTAssertEqual(host.root, billing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged))
        XCTAssertEqual(host.status.error, "")
        XCTAssertEqual(host.status.syncError, "")
    }

    func testDeinitCleansUpRetainedStagedShell() throws {
        let target = dbPath("support")
        try writeFile(target, text: "orig-db")

        let engine = SpyEngine()
        engine.shellFingerprint = fingerprint
        engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: [])

        let stagedPathBox = LockedBox<String?>(nil)
        engine.onUse = { path, _ in
            if path.contains(".shell.") {
                stagedPathBox.value = path
                engine.setState(for: path, bootstrapped: true, cursor: 42, identity: "id-ada", rows: ["shell-1"])
                return .ok
            }
            if path == target {
                return .fail("SQLITE_CANTOPEN: failed")
            }
            return .ok
        }

        let clock = ManualClock()
        do {
            let host = makeHost(engine: engine, clock: clock)
            host.start()
            pass(host, clock: clock)
            let staged = try XCTUnwrap(stagedPathBox.value)
            XCTAssertTrue(FileManager.default.fileExists(atPath: staged))
        }

        let staged = try XCTUnwrap(stagedPathBox.value)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged), "AppHost.deinit must remove retainedStagedShell")
    }

    func testStaleUnavailableDrawDoesNotOverwriteRecoveredStoreError() throws {
        let target = dbPath("support")
        let billingDB = dbPath("billing")
        try writeFile(target, text: "orig-db")
        try writeFile(billingDB, text: "billing-db")

        let engine = SpyEngine()
        engine.shellFingerprint = fingerprint
        engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: ["orig-row"])
        engine.setState(for: billingDB, bootstrapped: true, cursor: 9, identity: "id-billing", rows: ["b1"])

        engine.onUse = { path, _ in
            if path.contains(".shell.") {
                engine.setState(for: path, bootstrapped: true, cursor: 42, identity: "id-ada", rows: ["shell-1"])
                return .ok
            }
            if path == target {
                return .fail("SQLITE_CORRUPT: cannot open target")
            }
            return .ok
        }

        let clock = ManualClock()
        let host = makeHost(engine: engine, clock: clock)
        host.start()
        pass(host, clock: clock)
        XCTAssertFalse(host.status.error.isEmpty)

        // Dismiss the current banner, queue a draw() while unavailable so its
        // main-queue say(message) is pending, then recover via replace(with: billing)
        // before main drains. The stale unavailable draw() must never republish the error.
        host.dismissError()
        XCTAssertEqual("", host.status.error)
        var observedErrors: [String] = []
        let cancellable = host.$status.dropFirst().sink { observedErrors.append($0.error) }
        defer { cancellable.cancel() }

        host.thread.run { host.draw() }
        host.thread.wait()

        host.replace(with: billing)
        host.thread.wait()
        host.settle()

        XCTAssertEqual(billing, host.root)
        XCTAssertEqual(["b1"], host.screens[billing]?.children.map(\.id))
        XCTAssertEqual("", host.status.error, "stale unavailable draw() must not overwrite recovered store's cleared error")
        XCTAssertEqual([], observedErrors.filter { !$0.isEmpty }, "stale unavailable draw() must not transiently republish error after recovery")
        XCTAssertEqual("", host.status.syncError)
    }

    func testStoreSwitchDuringOfflineShellGrantPreservesNewStoreFetchingFirstAndStatus() throws {
        let supportDB = dbPath("support")
        let billingDB = dbPath("billing")
        try writeFile(supportDB, text: "support-db")
        try writeFile(billingDB, text: "billing-db")

        let engine = SpyEngine()
        engine.shellFingerprint = fingerprint
        engine.setState(for: supportDB, bootstrapped: false, cursor: 0, identity: "", rows: [])
        engine.setState(for: billingDB, bootstrapped: false, cursor: 0, identity: "", rows: [])

        let grantEntered = DispatchSemaphore(value: 0)
        let releaseGrant = DispatchSemaphore(value: 0)
        let holdSupportGrant = LockedFlag(true)
        let fetched = LockedArray<String>()
        let clock = ManualClock()

        let host = AppHost(
            engine: engine,
            root: mailbox,
            store: { route in
                let inbox = route.params["inbox"] ?? "support"
                let path = inbox == "billing" ? billingDB : supportDB
                return AppHost.Store(database: path, endpoint: "http://example.test/maya-\(inbox)")
            },
            follows: false,
            exchange: { request in
                let line = String(request.prefix { $0 != "\n" }).replacingOccurrences(of: "http://example.test", with: "")
                fetched.append(line)
                if line.contains("/maya-support/shell?fingerprint="), holdSupportGrant.value {
                    grantEntered.signal()
                    releaseGrant.wait()
                    return Transport.offline
                }
                if line.contains("/maya-billing/shell?fingerprint=") {
                    return "204\n"
                }
                return "200\n"
            },
            download: { _ in nil },
            clock: clock,
            reachability: ManualReachability()
        )

        host.start()
        host.settle()
        XCTAssertTrue(host.fetchingFirst)

        clock.fire()
        XCTAssertEqual(grantEntered.wait(timeout: .now() + 2), .success)

        host.replace(with: billing)
        let limit = Date().addingTimeInterval(3)
        while !(host.root == billing && host.fetchingFirst), Date() < limit {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        XCTAssertEqual(billing, host.root)
        XCTAssertTrue(host.fetchingFirst)

        holdSupportGrant.value = false
        releaseGrant.signal()
        host.settle()

        XCTAssertTrue(host.fetchingFirst, "stale offline shell grant must not clear store B fetchingFirst")
        XCTAssertFalse(host.status.offline, "stale offline shell grant must not leak offline status onto store B")
        XCTAssertEqual(AppHost.Status(), host.status)
        XCTAssertTrue(clock.waiting)
        XCTAssertEqual(0, clock.planned.last, "stale offline shell grant must not trigger retry backoff")

        pass(host, clock: clock)
        XCTAssertFalse(host.fetchingFirst)
        XCTAssertEqual(AppHost.Status(), host.status)
        XCTAssertTrue(fetched.values.contains("GET /maya-billing/bootstrap"))
    }

    func testStoreSwitchDuringShellFallbackAndDownloadedShellFencesStaleCompletionAndCleansStagedFile() throws {
        // Case 1: Non-200 shell grant fallback (204) after switching stores.
        do {
            let supportDB = dbPath("support-fallback")
            let billingDB = dbPath("billing-fallback")
            try writeFile(supportDB, text: "support-db")
            try writeFile(billingDB, text: "billing-db")

            let engine = SpyEngine()
            engine.shellFingerprint = fingerprint
            engine.setState(for: supportDB, bootstrapped: false, cursor: 0, identity: "", rows: [])
            engine.setState(for: billingDB, bootstrapped: false, cursor: 0, identity: "", rows: [])

            let grantEntered = DispatchSemaphore(value: 0)
            let releaseGrant = DispatchSemaphore(value: 0)
            let holdSupportGrant = LockedFlag(true)
            let fetched = LockedArray<String>()
            let clock = ManualClock()

            let host = AppHost(
                engine: engine,
                root: mailbox,
                store: { route in
                    let inbox = route.params["inbox"] ?? "support"
                    let path = inbox == "billing" ? billingDB : supportDB
                    return AppHost.Store(database: path, endpoint: "http://example.test/maya-\(inbox)")
                },
                follows: false,
                exchange: { request in
                    let line = String(request.prefix { $0 != "\n" }).replacingOccurrences(of: "http://example.test", with: "")
                    fetched.append(line)
                    if line.contains("/maya-support/shell?fingerprint="), holdSupportGrant.value {
                        grantEntered.signal()
                        releaseGrant.wait()
                        return "204\n"
                    }
                    if line.contains("/maya-billing/shell?fingerprint=") {
                        return "204\n"
                    }
                    return "200\n"
                },
                download: { _ in nil },
                clock: clock,
                reachability: ManualReachability()
            )

            host.start()
            host.settle()
            clock.fire()
            XCTAssertEqual(grantEntered.wait(timeout: .now() + 2), .success)

            host.replace(with: billing)
            let limit = Date().addingTimeInterval(3)
            while !(host.root == billing && host.fetchingFirst), Date() < limit {
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }

            holdSupportGrant.value = false
            releaseGrant.signal()
            host.settle()

            XCTAssertTrue(host.fetchingFirst, "stale 204 shell fallback must not clear store B fetchingFirst")
            XCTAssertEqual(AppHost.Status(), host.status)
            XCTAssertFalse(fetched.values.contains("GET /maya-support/bootstrap"), "stale shell fallback must not run store A bootstrap")
            XCTAssertTrue(clock.waiting)
            XCTAssertEqual(0, clock.planned.last)

            pass(host, clock: clock)
            XCTAssertFalse(host.fetchingFirst)
            XCTAssertTrue(fetched.values.contains("GET /maya-billing/bootstrap"))
        }

        // Case 2: Downloaded shell file arrives after switching stores.
        do {
            let supportDB = dbPath("support-download")
            let billingDB = dbPath("billing-download")
            try writeFile(supportDB, text: "support-db")
            try writeFile(billingDB, text: "billing-db")

            let engine = SpyEngine()
            engine.shellFingerprint = fingerprint
            engine.setState(for: supportDB, bootstrapped: false, cursor: 0, identity: "", rows: [])
            engine.setState(for: billingDB, bootstrapped: false, cursor: 0, identity: "", rows: [])

            let downloadEntered = DispatchSemaphore(value: 0)
            let releaseDownload = DispatchSemaphore(value: 0)
            let holdDownload = LockedFlag(true)
            let fetched = LockedArray<String>()
            let clock = ManualClock()
            let fp = fingerprint
            let shellData = sqliteBytes

            let host = AppHost(
                engine: engine,
                root: mailbox,
                store: { route in
                    let inbox = route.params["inbox"] ?? "support"
                    let path = inbox == "billing" ? billingDB : supportDB
                    return AppHost.Store(database: path, endpoint: "http://example.test/maya-\(inbox)")
                },
                follows: false,
                exchange: { request in
                    let line = String(request.prefix { $0 != "\n" }).replacingOccurrences(of: "http://example.test", with: "")
                    fetched.append(line)
                    if line.contains("/maya-support/shell?fingerprint=\(fp)") {
                        return "200\n{\"cursor\":42,\"identity\":\"id-ada\",\"path\":\"/shell/file?token=signed\"}"
                    }
                    if line.contains("/maya-billing/shell?fingerprint=\(fp)") {
                        return "204\n"
                    }
                    return "200\n"
                },
                download: { _ in
                    if holdDownload.value {
                        downloadEntered.signal()
                        releaseDownload.wait()
                    }
                    return (200, shellData)
                },
                clock: clock,
                reachability: ManualReachability()
            )

            host.start()
            host.settle()
            clock.fire()
            XCTAssertEqual(downloadEntered.wait(timeout: .now() + 2), .success)

            host.replace(with: billing)
            let limit = Date().addingTimeInterval(3)
            while !(host.root == billing && host.fetchingFirst), Date() < limit {
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }

            holdDownload.value = false
            releaseDownload.signal()
            host.settle()

            XCTAssertTrue(host.fetchingFirst, "stale downloaded shell must not clear store B fetchingFirst")
            XCTAssertEqual(AppHost.Status(), host.status)
            XCTAssertEqual(shellLeftovers(), [], "stale staged shell temp file must be cleaned up")
            XCTAssertFalse(engine.openCalls.contains { $0.contains(".shell.") }, "stale downloaded shell must not be opened on store B")
            XCTAssertFalse(fetched.values.contains("GET /maya-support/bootstrap"))
            XCTAssertTrue(clock.waiting)
            XCTAssertEqual(0, clock.planned.last)

            pass(host, clock: clock)
            XCTAssertFalse(host.fetchingFirst)
            XCTAssertTrue(fetched.values.contains("GET /maya-billing/bootstrap"))
        }
    }

    func testPromotedShellReplacedCallbackIsFencedAgainstStaleSyncEpoch() throws {
        // Case 1: askerChanged() on main before promoted shell's main-thread replaced?() drains suppresses it.
        do {
            let target = dbPath("support-replaced-stale")
            try writeFile(target, text: "orig-db")

            let engine = SpyEngine()
            engine.shellFingerprint = fingerprint
            engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: [])
            engine.onUse = { path, _ in
                if path.contains(".shell.") {
                    engine.setState(for: path, bootstrapped: true, cursor: 42, identity: "id-ada", rows: ["shell-1"])
                }
                return .ok
            }

            let clock = ManualClock()
            let fp = fingerprint
            let shellData = sqliteBytes
            let host = AppHost(
                engine: engine,
                root: mailbox,
                store: { _ in AppHost.Store(database: target, endpoint: "http://example.test/maya-support") },
                follows: false,
                exchange: { request in
                    request.contains("/shell?fingerprint=\(fp)")
                        ? "200\n{\"cursor\":42,\"identity\":\"id-ada\",\"path\":\"/shell/file?token=signed\"}"
                        : "200\n"
                },
                download: { _ in (200, shellData) },
                clock: clock,
                reachability: ManualReachability()
            )
            host.start()
            host.settle()

            var replacedCalls = 0
            host.replaced = { replacedCalls += 1 }

            let promoted = DispatchSemaphore(value: 0)
            let store = AppHost.Store(database: target, endpoint: "http://example.test/maya-support")
            host.thread.run {
                let epoch = host.currentSyncEpoch()
                host.hydrateFromShell(store, fingerprint: fp, syncEpoch: epoch) { _ in
                    promoted.signal()
                }
            }
            XCTAssertEqual(promoted.wait(timeout: .now() + 2), .success)

            // Advance syncEpoch on main before the promoted shell's queued replaced?() block runs.
            host.askerChanged()
            host.settle()

            XCTAssertEqual(0, replacedCalls, "stale promoted shell must not fire replaced?() after askerChanged()")
        }

        // Case 2: current-epoch shell promotion still fires replaced?().
        do {
            let target = dbPath("support-replaced-fresh")
            try writeFile(target, text: "orig-db")

            let engine = SpyEngine()
            engine.shellFingerprint = fingerprint
            engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: [])
            engine.onUse = { path, _ in
                if path.contains(".shell.") {
                    engine.setState(for: path, bootstrapped: true, cursor: 42, identity: "id-ada", rows: ["shell-1"])
                }
                return .ok
            }

            let clock = ManualClock()
            let fp = fingerprint
            let shellData = sqliteBytes
            let host = AppHost(
                engine: engine,
                root: mailbox,
                store: { _ in AppHost.Store(database: target, endpoint: "http://example.test/maya-support") },
                follows: false,
                exchange: { request in
                    request.contains("/shell?fingerprint=\(fp)")
                        ? "200\n{\"cursor\":42,\"identity\":\"id-ada\",\"path\":\"/shell/file?token=signed\"}"
                        : "200\n"
                },
                download: { _ in (200, shellData) },
                clock: clock,
                reachability: ManualReachability()
            )
            host.start()
            host.settle()

            var replacedCalls = 0
            host.replaced = { replacedCalls += 1 }

            let promoted = DispatchSemaphore(value: 0)
            let store = AppHost.Store(database: target, endpoint: "http://example.test/maya-support")
            host.thread.run {
                let epoch = host.currentSyncEpoch()
                host.hydrateFromShell(store, fingerprint: fp, syncEpoch: epoch) { _ in
                    promoted.signal()
                }
            }
            XCTAssertEqual(promoted.wait(timeout: .now() + 2), .success)
            host.settle()

            XCTAssertEqual(1, replacedCalls, "current-epoch promoted shell must fire replaced?()")
        }
    }

    func testStoppedEngineThreadDuringShellHydrationCleansStagedFileAndResolvesStale() throws {
        // Case 1: EngineThread stops while shell download is in flight; staged temp file must be removed and `then` invoked with stale.
        do {
            let target = dbPath("support-stopped-download")
            try writeFile(target, text: "orig-db")

            let engine = SpyEngine()
            engine.shellFingerprint = fingerprint
            engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: [])

            let downloadEntered = DispatchSemaphore(value: 0)
            let releaseDownload = DispatchSemaphore(value: 0)
            let completionCalled = DispatchSemaphore(value: 0)
            let receivedOutcome = LockedBox<AppHost.Outcome?>(nil)
            let clock = ManualClock()
            let fp = fingerprint
            let shellData = sqliteBytes

            let host = AppHost(
                engine: engine,
                root: mailbox,
                store: { _ in AppHost.Store(database: target, endpoint: "http://example.test/maya-support") },
                follows: false,
                exchange: { request in
                    request.contains("/shell?fingerprint=\(fp)")
                        ? "200\n{\"cursor\":42,\"identity\":\"id-ada\",\"path\":\"/shell/file?token=signed\"}"
                        : "200\n"
                },
                download: { _ in
                    downloadEntered.signal()
                    releaseDownload.wait()
                    return (200, shellData)
                },
                clock: clock,
                reachability: ManualReachability()
            )
            host.start()
            host.settle()

            let store = AppHost.Store(database: target, endpoint: "http://example.test/maya-support")
            host.thread.run {
                let epoch = host.currentSyncEpoch()
                host.hydrateFromShell(store, fingerprint: fp, syncEpoch: epoch) { outcome in
                    receivedOutcome.value = outcome
                    completionCalled.signal()
                }
            }

            XCTAssertEqual(downloadEntered.wait(timeout: .now() + 2), .success)
            host.thread.stop()
            host.thread.wait()
            releaseDownload.signal()

            XCTAssertEqual(
                completionCalled.wait(timeout: .now() + 2),
                .success,
                "hydrateFromShell must invoke completion when EngineThread stops after download"
            )
            XCTAssertEqual(receivedOutcome.value?.stale, true)
            XCTAssertEqual(shellLeftovers(), [], "staged shell temp file must be deleted when EngineThread stops before promotion")
        }

        // Case 2: EngineThread stops while shell grant returns offline (status 0) or fallback (204).
        for grantResponse in [Transport.offline, "204\n"] {
            let target = dbPath("support-stopped-grant-\(grantResponse.hasPrefix("0") ? "offline" : "fallback")")
            try writeFile(target, text: "orig-db")

            let engine = SpyEngine()
            engine.shellFingerprint = fingerprint
            engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: [])

            let grantEntered = DispatchSemaphore(value: 0)
            let releaseGrant = DispatchSemaphore(value: 0)
            let completionCalled = DispatchSemaphore(value: 0)
            let receivedOutcome = LockedBox<AppHost.Outcome?>(nil)
            let clock = ManualClock()
            let fp = fingerprint

            let host = AppHost(
                engine: engine,
                root: mailbox,
                store: { _ in AppHost.Store(database: target, endpoint: "http://example.test/maya-support") },
                follows: false,
                exchange: { _ in
                    grantEntered.signal()
                    releaseGrant.wait()
                    return grantResponse
                },
                download: { _ in nil },
                clock: clock,
                reachability: ManualReachability()
            )
            host.start()
            host.settle()

            let store = AppHost.Store(database: target, endpoint: "http://example.test/maya-support")
            host.thread.run {
                let epoch = host.currentSyncEpoch()
                host.hydrateFromShell(store, fingerprint: fp, syncEpoch: epoch) { outcome in
                    receivedOutcome.value = outcome
                    completionCalled.signal()
                }
            }

            XCTAssertEqual(grantEntered.wait(timeout: .now() + 2), .success)
            host.thread.stop()
            host.thread.wait()
            releaseGrant.signal()

            XCTAssertEqual(
                completionCalled.wait(timeout: .now() + 2),
                .success,
                "hydrateFromShell must invoke completion when EngineThread stops during grant response \(grantResponse.debugDescription)"
            )
            XCTAssertEqual(receivedOutcome.value?.stale, true)
        }
    }

    func testShellGrantRejectsMaliciousOrAmbiguousPathsAndFallsBackToBootstrap() throws {
        let rejectedCases: [(endpoint: String, path: String)] = [
            ("http://example.test/maya-support", "/shell/file_other"),
            ("http://example.test/maya-support", "/shell/file_other?token=signed"),
            ("http://example.test/maya-support", "/shell/file/../secret"),
            ("http://example.test/maya-support", "/shell/file/.."),
            ("http://example.test/maya-support", "/shell/file/a/../b"),
            ("http://example.test/maya-support", "/shell/file/%2e%2e/secret"),
            ("http://example.test/maya-support", "/shell/file#frag"),
            ("http://example.test/maya-support", "/shell/file?token=signed#frag"),
            ("http://example.test/maya-support", "https://evil.test/shell/file?token=signed"),
            ("http://example.test/maya-support", "//evil.test/shell/file?token=signed"),
            ("ftp://example.test/maya-support", "/shell/file?token=signed"),
            ("http://example.test/maya-support/", "/shell/file?token=signed"),
            ("http://user:pass@example.test/maya-support", "/shell/file?token=signed"),
            ("http://example.test/maya-support?q=1", "/shell/file?token=signed"),
            ("http://example.test/maya-support", "/shell/file/."),
            ("http://example.test/maya-support", "/shell/file/%2e"),
            ("http://example.test/maya-support", "/shell/file//bundle"),
            ("http://example.test/maya-support", "/shell/file/%00"),
            ("http://example.test/maya-support", "/shell/file?token=%ZZ"),
            ("http://example.test/maya-support", "/shell/file?token=%0A"),
            ("http://example.test/maya-support", "/shell/file/a%5Cb"),
            ("http://example.test/maya-support", "/shell/file/a%2Fb"),
            ("http://example.test/maya-support", "/shell/file/a%23frag"),
        ]

        for (index, testCase) in rejectedCases.enumerated() {
            let target = dbPath("support-bad-grant-\(index)")
            try writeFile(target, text: "orig-db")

            let engine = SpyEngine()
            engine.shellFingerprint = fingerprint
            engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: [])

            let clock = ManualClock()
            let fetched = LockedArray<String>()
            let downloads = LockedArray<String>()
            let fp = fingerprint
            let shellData = sqliteBytes

            let host = AppHost(
                engine: engine,
                root: mailbox,
                store: { _ in AppHost.Store(database: target, endpoint: testCase.endpoint) },
                follows: false,
                exchange: { request in
                    let line = String(request.prefix { $0 != "\n" })
                    fetched.append(line)
                    if line.contains("/shell?fingerprint=\(fp)") {
                        return "200\n{\"cursor\":42,\"identity\":\"id-ada\",\"path\":\"\(testCase.path)\"}"
                    }
                    return "200\n"
                },
                download: { address in
                    downloads.append(address)
                    return (200, shellData)
                },
                clock: clock,
                reachability: ManualReachability()
            )
            host.start()
            pass(host, clock: clock)

            XCTAssertEqual(
                downloads.values,
                [],
                "rejected grant path \(testCase.path) for endpoint \(testCase.endpoint) must never call download"
            )
            XCTAssertTrue(
                fetched.values.contains { $0.contains("/bootstrap") },
                "rejected grant path \(testCase.path) for endpoint \(testCase.endpoint) must fall back to /bootstrap"
            )
        }

        // Legitimate /shell/file, /shell/file?..., and /shell/file/... paths remain valid.
        for (index, validPath) in ["/shell/file", "/shell/file?token=signed", "/shell/file/v1/bundle.sqlite3?token=signed"].enumerated() {
            let target = dbPath("support-valid-grant-\(index)")
            try writeFile(target, text: "orig-db")

            let engine = SpyEngine()
            engine.shellFingerprint = fingerprint
            engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: [])
            engine.onUse = { path, _ in
                if path.contains(".shell.") || path == target {
                    engine.setState(for: path, bootstrapped: true, cursor: 42, identity: "id-ada", rows: ["shell-ok"])
                }
                return .ok
            }

            let clock = ManualClock()
            let fetched = LockedArray<String>()
            let downloads = LockedArray<String>()
            let fp = fingerprint
            let shellData = sqliteBytes

            let host = AppHost(
                engine: engine,
                root: mailbox,
                store: { _ in AppHost.Store(database: target, endpoint: "http://example.test/maya-support") },
                follows: false,
                exchange: { request in
                    let line = String(request.prefix { $0 != "\n" })
                    fetched.append(line)
                    if line.contains("/shell?fingerprint=\(fp)") {
                        return "200\n{\"cursor\":42,\"identity\":\"id-ada\",\"path\":\"\(validPath)\"}"
                    }
                    return "200\n"
                },
                download: { address in
                    downloads.append(address)
                    return (200, shellData)
                },
                clock: clock,
                reachability: ManualReachability()
            )
            host.start()
            pass(host, clock: clock)

            XCTAssertEqual(
                downloads.values,
                ["http://example.test/maya-support" + validPath],
                "valid grant path \(validPath) must download and promote"
            )
            XCTAssertFalse(fetched.values.contains { $0.contains("/bootstrap") })
            XCTAssertEqual(host.screens[mailbox]?.children.map(\.id), ["shell-ok"])
            XCTAssertEqual(shellLeftovers(), [])
        }
    }

    @MainActor
    func testFirstLaunchUnavailableClearsFetchingFirstFencesPreUnavailableEpochAndFencesStreamStop() async throws {
        // Case 1: First-launch shell failure enters .unavailable -> clears fetchingFirst,
        // sets status.error and status.syncError, advances syncEpoch to fence stale callbacks,
        // stops the stream, and resumes awaiting refresh() waiters.
        do {
            let target = dbPath("support-unavail-first")
            try writeFile(target, text: "orig-db")

            let engine = SpyEngine()
            engine.shellFingerprint = fingerprint
            engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: [])
            engine.onUse = { path, _ in
                if path.contains(".shell.") {
                    engine.setState(for: path, bootstrapped: true, cursor: 42, identity: "id-ada", rows: ["shell-1"])
                    return .ok
                }
                if path == target {
                    return .fail("SQLITE_CORRUPT: cannot open target")
                }
                return .ok
            }

            let clock = ManualClock()
            let fp = fingerprint
            let shellData = sqliteBytes
            let store = AppHost.Store(database: target, endpoint: "http://example.test/maya-support")
            let host = AppHost(
                engine: engine,
                root: mailbox,
                store: { _ in store },
                follows: true,
                exchange: { request in
                    request.contains("/shell?fingerprint=\(fp)")
                        ? "200\n{\"cursor\":42,\"identity\":\"id-ada\",\"path\":\"/shell/file?token=signed\"}"
                        : "200\n"
                },
                download: { _ in (200, shellData) },
                clock: clock,
                reachability: ManualReachability()
            )

            let streamStarted = DispatchSemaphore(value: 0)
            let streamCancelled = DispatchSemaphore(value: 0)
            host.stream = StreamClient(
                transport: Transport(),
                address: {
                    streamStarted.signal()
                    return nil
                },
                feed: { _, _, _ in },
                sleep: { _ in
                    try await withTaskCancellationHandler {
                        try await Task.sleep(nanoseconds: 60_000_000_000)
                    } onCancel: {
                        streamCancelled.signal()
                    }
                }
            )

            host.start()
            host.front(true)
            await drain(host)
            XCTAssertEqual(streamStarted.wait(timeout: .now() + 2), .success)
            XCTAssertTrue(host.fetchingFirst)
            let preEpoch = host.currentSyncEpoch()

            let refreshDone = expectation(description: "refresh completes when entering unavailable")
            let refreshTask = Task { @MainActor in
                await host.refresh()
                refreshDone.fulfill()
            }
            await mainQueue()
            clock.fire()
            await fulfillment(of: [refreshDone], timeout: 2)
            _ = await refreshTask.value
            await drain(host)

            let expected = "Could not reopen local database after shell promotion failed: SQLITE_CORRUPT: cannot open target"
            XCTAssertFalse(host.fetchingFirst, "entering unavailable on first launch must clear fetchingFirst")
            XCTAssertEqual(host.status.error, expected)
            XCTAssertEqual(host.status.syncError, expected)
            XCTAssertEqual(host.status.message, expected)
            XCTAssertFalse(clock.waiting, "unavailable state must not spin retry timer")
            XCTAssertEqual(streamCancelled.wait(timeout: .now() + 2), .success, "entering unavailable must stop the active stream")
            XCTAssertNotEqual(host.currentSyncEpoch(), preEpoch, "entering unavailable must advance syncEpoch to fence pre-unavailable callbacks")

            // Stale callbacks carrying the superseded pre-unavailable epoch must be ignored.
            engine.resetCalls()
            host.report("stale pre-unavailable error", epoch: preEpoch)
            await host.feed("id: 1\nevent: change\ndata: {}\n\n", from: store, epoch: preEpoch)
            await drain(host)
            XCTAssertEqual(host.status.error, expected, "stale pre-unavailable report() must not overwrite unavailable error")
            XCTAssertEqual(engine.calls, [], "stale pre-unavailable feed() must not touch engine")
        }

        // Case 2: Rapid recovery before enterUnavailable's queued main block drains must not have
        // its stream stopped, fetchingFirst cleared, or status overwritten by the stale unavailable block.
        do {
            let supportDB = dbPath("support-unavail-race")
            let billingDB = dbPath("billing-unavail-race")
            try writeFile(supportDB, text: "orig-db")
            try writeFile(billingDB, text: "billing-db")

            let engine = SpyEngine()
            engine.shellFingerprint = fingerprint
            engine.setState(for: supportDB, bootstrapped: false, cursor: 0, identity: "", rows: [])
            engine.setState(for: billingDB, bootstrapped: false, cursor: 0, identity: "", rows: [])
            engine.onUse = { path, _ in
                if path.contains(".shell.") {
                    engine.setState(for: path, bootstrapped: true, cursor: 42, identity: "id-ada", rows: ["shell-1"])
                    return .ok
                }
                if path == supportDB {
                    return .fail("SQLITE_CORRUPT: cannot open target")
                }
                return .ok
            }

            let clock = ManualClock()
            let fp = fingerprint
            let shellData = sqliteBytes
            let useBilling = LockedFlag(false)
            let host = AppHost(
                engine: engine,
                root: mailbox,
                store: { _ in
                    let path = useBilling.value ? billingDB : supportDB
                    let suffix = useBilling.value ? "billing" : "support"
                    return AppHost.Store(database: path, endpoint: "http://example.test/maya-\(suffix)")
                },
                follows: true,
                exchange: { request in
                    request.contains("/shell?fingerprint=\(fp)")
                        ? "200\n{\"cursor\":42,\"identity\":\"id-ada\",\"path\":\"/shell/file?token=signed\"}"
                        : "200\n"
                },
                download: { _ in (200, shellData) },
                clock: clock,
                reachability: ManualReachability()
            )

            let streamPolled = DispatchSemaphore(value: 0)
            let streamSleeping = DispatchSemaphore(value: 0)
            let streamCancelled = LockedBox<Int>(0)
            let streamStopSignal = DispatchSemaphore(value: 0)
            host.stream = StreamClient(
                transport: Transport(),
                address: {
                    streamPolled.signal()
                    return nil
                },
                feed: { _, _, _ in },
                sleep: { _ in
                    try await withTaskCancellationHandler {
                        streamSleeping.signal()
                        try await Task.sleep(nanoseconds: 60_000_000_000)
                    } onCancel: {
                        streamCancelled.withLock { $0 += 1 }
                        streamStopSignal.signal()
                    }
                }
            )

            host.start()
            host.front(true)
            await drain(host)
            XCTAssertEqual(streamPolled.wait(timeout: .now() + 2), .success)
            XCTAssertEqual(streamSleeping.wait(timeout: .now() + 2), .success)

            // Run hydrateFromShell directly on the engine thread while staying on the main actor so
            // enterUnavailable's DispatchQueue.main.async block stays pending until after recovery.
            let unavailableDone = DispatchSemaphore(value: 0)
            let supportStore = AppHost.Store(database: supportDB, endpoint: "http://example.test/maya-support")
            host.thread.run {
                let epoch = host.currentSyncEpoch()
                host.hydrateFromShell(supportStore, fingerprint: fp, syncEpoch: epoch) { _ in
                    unavailableDone.signal()
                }
            }
            XCTAssertEqual(unavailableDone.wait(timeout: .now() + 2), .success)

            // Recover synchronously on main -> engine thread boots billingDB and advances storeEpoch/syncEpoch
            // before enterUnavailable's queued main block has executed.
            useBilling.value = true
            host.start()
            host.thread.wait()

            // Start the recovered store's stream right now on main (before queued unavailable block drains),
            // draining the pre-recovery stream task's cancellation before resetting the probe counter.
            host.follow()
            XCTAssertEqual(streamStopSignal.wait(timeout: .now() + 2), .success)
            XCTAssertEqual(streamPolled.wait(timeout: .now() + 2), .success)
            XCTAssertEqual(streamSleeping.wait(timeout: .now() + 2), .success)
            streamCancelled.value = 0

            // Observe published status and fetchingFirst across drain so any transient overwrite from the
            // stale enterUnavailable main block is caught before start()'s main block runs behind it.
            var observedErrors: [String] = []
            var observedSyncErrors: [String] = []
            var observedFetchingFirst: [Bool] = []
            let statusSub = host.$status.dropFirst().sink {
                observedErrors.append($0.error)
                observedSyncErrors.append($0.syncError)
            }
            let fetchingSub = host.$fetchingFirst.dropFirst().sink {
                observedFetchingFirst.append($0)
            }
            defer {
                statusSub.cancel()
                fetchingSub.cancel()
            }

            // Now drain main: the stale enterUnavailable main block runs, followed by start()'s main block.
            await drain(host)

            XCTAssertEqual(streamCancelled.value, 0, "stale enterUnavailable stream.stop() must not stop a recovered store's stream")
            XCTAssertEqual(observedErrors.filter { !$0.isEmpty }, [], "stale enterUnavailable must not transiently publish status.error after recovery")
            XCTAssertEqual(observedSyncErrors.filter { !$0.isEmpty }, [], "stale enterUnavailable must not transiently publish status.syncError after recovery")
            XCTAssertFalse(observedFetchingFirst.contains(false), "stale enterUnavailable must not transiently clear fetchingFirst after recovery")
            XCTAssertTrue(host.fetchingFirst, "stale enterUnavailable must not clear recovered unbootstrapped store's fetchingFirst")
            XCTAssertEqual(host.status.error, "", "stale enterUnavailable must not overwrite recovered store's status.error")
            XCTAssertEqual(host.status.syncError, "", "stale enterUnavailable must not overwrite recovered store's status.syncError")

            // Confirm our stream cancellation probe works when stopped explicitly.
            host.front(false)
            XCTAssertEqual(streamStopSignal.wait(timeout: .now() + 2), .success)
            XCTAssertEqual(streamCancelled.value, 1)
        }
    }

    func testShellGrantPercentEncodesFingerprintQueryValue() throws {
        let target = dbPath("support-encoded-fp")
        try writeFile(target, text: "orig-db")

        let rawFingerprint = "fp a&b=c#d?e+f%20~._-é"
        let encodedFingerprint = "fp%20a%26b%3Dc%23d%3Fe%2Bf%2520~._-%C3%A9"

        let engine = SpyEngine()
        engine.shellFingerprint = rawFingerprint
        engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: [])
        engine.onUse = { path, _ in
            if path.contains(".shell.") || path == target {
                engine.setState(for: path, bootstrapped: true, cursor: 42, identity: "id-ada", rows: ["shell-encoded"])
            }
            return .ok
        }

        let clock = ManualClock()
        let fetched = LockedArray<String>()
        let shellData = sqliteBytes
        let host = AppHost(
            engine: engine,
            root: mailbox,
            store: { _ in AppHost.Store(database: target, endpoint: "http://example.test/maya-support") },
            follows: false,
            exchange: { request in
                let line = String(request.prefix { $0 != "\n" }).replacingOccurrences(of: "http://example.test", with: "")
                fetched.append(line)
                if line == "GET /maya-support/shell?fingerprint=\(encodedFingerprint)" {
                    return "200\n{\"cursor\":42,\"identity\":\"id-ada\",\"path\":\"/shell/file?token=signed\"}"
                }
                return "200\n"
            },
            download: { _ in (200, shellData) },
            clock: clock,
            reachability: ManualReachability()
        )

        host.start()
        pass(host, clock: clock)

        XCTAssertEqual(fetched.values, ["GET /maya-support/shell?fingerprint=\(encodedFingerprint)"])
        XCTAssertFalse(fetched.values.contains { $0.contains("/bootstrap") }, "encoded shell grant must not fail validation and fall back to /bootstrap")
        XCTAssertEqual(host.screens[mailbox]?.children.map(\.id), ["shell-encoded"])
        XCTAssertFalse(host.fetchingFirst)
        XCTAssertNil(host.status.message)
    }

    @MainActor
    func testStartRestartsStreamAfterUnavailableRecoveryAndStoreSwitchWhileInFront() async throws {
        let supportDB = dbPath("support-stream-recovery")
        let billingDB = dbPath("billing-stream-recovery")
        let archiveDB = dbPath("archive-stream-recovery")
        try writeFile(supportDB, text: "support-db")
        try writeFile(billingDB, text: "billing-db")
        try writeFile(archiveDB, text: "archive-db")

        let engine = SpyEngine()
        engine.shellFingerprint = fingerprint
        engine.setState(for: supportDB, bootstrapped: false, cursor: 0, identity: "", rows: [])
        engine.setState(for: billingDB, bootstrapped: true, cursor: 10, identity: "id-billing", rows: ["b-1"])
        engine.setState(for: archiveDB, bootstrapped: true, cursor: 20, identity: "id-archive", rows: ["a-1"])
        engine.onUse = { path, _ in
            if path.contains(".shell.") {
                engine.setState(for: path, bootstrapped: true, cursor: 42, identity: "id-ada", rows: ["shell-1"])
                return .ok
            }
            if path == supportDB {
                return .fail("SQLITE_CORRUPT: cannot open target")
            }
            return .ok
        }

        let clock = ManualClock()
        let fp = fingerprint
        let shellData = sqliteBytes
        let selectedStore = LockedBox<String>("support")
        let host = AppHost(
            engine: engine,
            root: mailbox,
            store: { _ in
                switch selectedStore.value {
                case "billing":
                    return AppHost.Store(database: billingDB, endpoint: "http://example.test/maya-billing")
                case "archive":
                    return AppHost.Store(database: archiveDB, endpoint: "http://example.test/maya-archive")
                default:
                    return AppHost.Store(database: supportDB, endpoint: "http://example.test/maya-support")
                }
            },
            follows: true,
            exchange: { request in
                request.contains("/shell?fingerprint=\(fp)")
                    ? "200\n{\"cursor\":42,\"identity\":\"id-ada\",\"path\":\"/shell/file?token=signed\"}"
                    : "200\n"
            },
            download: { _ in (200, shellData) },
            clock: clock,
            reachability: ManualReachability()
        )

        let streamPolled = DispatchSemaphore(value: 0)
        let streamSleeping = DispatchSemaphore(value: 0)
        let streamStopSignal = DispatchSemaphore(value: 0)
        let observedEndpoints = LockedArray<String>()
        host.stream = StreamClient(
            transport: Transport(),
            address: { [weak host] in
                if let target = await host?.streamAddress() {
                    observedEndpoints.append(target.store.endpoint)
                }
                streamPolled.signal()
                return nil
            },
            feed: { _, _, _ in },
            sleep: { _ in
                try await withTaskCancellationHandler {
                    streamSleeping.signal()
                    try await Task.sleep(nanoseconds: 60_000_000_000)
                } onCancel: {
                    streamStopSignal.signal()
                }
            }
        )

        host.start()
        host.front(true)
        await drain(host)
        XCTAssertEqual(streamPolled.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(streamSleeping.wait(timeout: .now() + 2), .success)

        // Trigger .unavailable via shell promotion failure: stream stops.
        clock.fire()
        await drain(host)
        XCTAssertEqual(streamStopSignal.wait(timeout: .now() + 2), .success)
        XCTAssertFalse(host.status.error.isEmpty)

        // Recover via start() while already in front: stream must restart automatically.
        selectedStore.value = "billing"
        host.start()
        await drain(host)
        XCTAssertEqual(streamPolled.wait(timeout: .now() + 2), .success, "start() recovery while in front must restart StreamClient")
        XCTAssertEqual(streamSleeping.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(observedEndpoints.values.last, "http://example.test/maya-billing")
        XCTAssertEqual(host.status.error, "")
        XCTAssertEqual(host.status.syncError, "")

        // Switch to another store via start() while already open and in front:
        // prior stream must stop and reconnect for the new store.
        selectedStore.value = "archive"
        host.start()
        await drain(host)
        XCTAssertEqual(streamStopSignal.wait(timeout: .now() + 2), .success, "start() switching stores while in front must stop prior stream")
        XCTAssertEqual(streamPolled.wait(timeout: .now() + 2), .success, "start() switching stores while in front must start stream for new store")
        XCTAssertEqual(streamSleeping.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(observedEndpoints.values.last, "http://example.test/maya-archive")

        host.front(false)
        XCTAssertEqual(streamStopSignal.wait(timeout: .now() + 2), .success)
    }

    func testIsValidShellGrantPathRejectsMalformedEndpointsAndUnsafePaths() {
        let rejectedEndpoints = [
            "",
            "/",
            "example.test",
            "//example.test",
            "ftp://example.test/maya-support",
            "file:///tmp",
            "javascript://example.test",
            "http://example.test/",
            "http://example.test/maya-support/",
            "http://example.test//",
            "http://user@example.test/maya-support",
            "http://user:pass@example.test/maya-support",
            "http://@example.test/maya-support",
            "http://example.test/maya-support?q=1",
            "http://example.test/maya-support?",
            "http://example.test/maya-support#frag",
            "http://example.test/maya-support#",
            "http://example.test/maya support",
            "http://example.test/maya\nsupport",
            "http://example.test/maya\0support",
            "http://example.test:0/maya-support",
            "http://example.test:70000/maya-support",
            "http://example.test:bad/maya-support",
            "http://example.test%2F/maya-support",
            "http://example.test/maya%ZZ",
            "http://example.test/maya%2",
            "http://example.test/maya%",
            "http://example.test/maya%FF",
            "http://example.test/maya%00",
            "http://example.test/maya%0A",
            "http://example.test/maya%7F",
            "http://example.test/maya%C2%85",
            "http://example.test/a/../b",
            "http://example.test/a/.",
            "http://example.test/a/%2e%2e/b",
            "http://example.test/a//b",
            "http://example.test/a\\b",
            "http://example.test/a%5Cb",
            "http://example.test/a%2Fb",
            "http://example.test/a%2F%CC%81b",
            "http://example.test/a%2F%CD%8Fb",
            "http://example.test/a%2F%E2%80%8Db",
            "http://example.test/a%5C%CC%81b",
            "http://example.test/a%23%CC%81b",
            "http://example.test/a%3F%CC%81b",
        ]

        for endpoint in rejectedEndpoints {
            XCTAssertFalse(
                AppHost.isValidShellGrantPath("/shell/file?token=signed", endpoint: endpoint),
                "malformed endpoint \(endpoint.debugDescription) must be rejected"
            )
        }

        let validEndpoint = "https://example.com/instant_record"
        let rejectedPaths = [
            "",
            "/",
            "/shell",
            "/shell/file_other",
            "/shell/file/",
            "/shell/file//bundle",
            "/shell/file/.",
            "/shell/file/..",
            "/shell/file/a/./b",
            "/shell/file/a/../b",
            "/shell/file/%2e",
            "/shell/file/%2E",
            "/shell/file/%2e%2e",
            "/shell/file/.%2e",
            "/shell/file/%2e.",
            "/shell/file/a\\b",
            "/shell/file/a%5Cb",
            "/shell/file/a%5cb",
            "/shell/file/a%2Fb",
            "/shell/file/a%2fb",
            "/shell/file/a%2F%CC%81b",
            "/shell/file/a%2F%CD%8Fb",
            "/shell/file/a%2F%E2%80%8Db",
            "/shell/file/a%5C%CC%81b",
            "/shell/file/a%23%CC%81b",
            "/shell/file/a%3F%CC%81b",
            "/shell/file#frag",
            "/shell/file?token=signed#frag",
            "/shell/file#",
            "/shell/file/a%23b",
            "/shell/file/a%3Fb",
            "/shell/file/%ZZ",
            "/shell/file/%2",
            "/shell/file/%",
            "/shell/file/%FF",
            "/shell/file?token=%ZZ",
            "/shell/file?token=%2",
            "/shell/file?token=%",
            "/shell/file?token=%FF",
            "/shell/file/%00",
            "/shell/file/%0A",
            "/shell/file/%1F",
            "/shell/file/%7F",
            "/shell/file/%C2%85",
            "/shell/file?token=%00",
            "/shell/file?token=%0A",
            "/shell/file?token=%0D",
            "/shell/file?token=%1F",
            "/shell/file?token=%7F",
            "/shell/file?token=%C2%85",
            "/shell/file?token=a\\b",
            "/shell/file?token=a b",
            "/shell/file?token=a\nb",
            "/shell/file/café",
            "https://evil.test/shell/file?token=signed",
            "//evil.test/shell/file?token=signed",
            "@evil.test/shell/file",
        ]

        for path in rejectedPaths {
            XCTAssertFalse(
                AppHost.isValidShellGrantPath(path, endpoint: validEndpoint),
                "unsafe grant path \(path.debugDescription) must be rejected"
            )
        }

        let validCases: [(endpoint: String, path: String)] = [
            ("https://example.com", "/shell/file"),
            ("https://example.com", "/shell/file?token=signed"),
            ("https://example.com/instant_record", "/shell/file?token=signed"),
            ("https://example.com/instant_record", "/shell/file/v1/bundle.sqlite3?token=signed&sig=a%2Bb%3Dc%23d"),
            ("https://example.com:8443/instant_record", "/shell/file/bundle%20v1.sqlite3?token=signed"),
            ("http://[::1]:3000/instant_record", "/shell/file?token=signed"),
            ("https://[2001:db8::1]/instant_record", "/shell/file/v1/caf%C3%A9.sqlite3?token=signed"),
            ("https://example.com/instant_record", "/shell/file/bundle%2Esqlite3?token=signed"),
            ("https://example.com/instant_record", "/shell/file/@v1/bundle%402x.sqlite3?token=signed"),
            ("https://example.com/my%20app/instant_record", "/shell/file?token=signed"),
            ("https://example.com/@team/instant_record", "/shell/file?token=signed"),
        ]

        for testCase in validCases {
            XCTAssertTrue(
                AppHost.isValidShellGrantPath(testCase.path, endpoint: testCase.endpoint),
                "valid pair (\(testCase.endpoint), \(testCase.path)) must be accepted"
            )
        }
    }

    func testHydrateFromShellFallsBackToBootstrapWithoutRequestingShellForMalformedEndpoints() throws {
        let malformedEndpoints = [
            "http://example.test/maya-support/",
            "http://user:pass@example.test/maya-support",
            "ftp://example.test/maya-support",
            "http://example.test/maya-support?q=1",
            "http://example.test/a%2F%CC%81b",
        ]

        for (index, endpoint) in malformedEndpoints.enumerated() {
            let target = dbPath("support-malformed-endpoint-\(index)")
            try writeFile(target, text: "orig-db")

            let engine = SpyEngine()
            engine.shellFingerprint = fingerprint
            engine.setState(for: target, bootstrapped: false, cursor: 0, identity: "", rows: [])

            let clock = ManualClock()
            let fetched = LockedArray<String>()
            let downloads = LockedArray<String>()
            let shellData = sqliteBytes

            let host = AppHost(
                engine: engine,
                root: mailbox,
                store: { _ in
                    AppHost.Store(
                        database: target,
                        endpoint: endpoint,
                        headers: ["Authorization": "Bearer secret-token"]
                    )
                },
                follows: false,
                exchange: { request in
                    let line = String(request.prefix { $0 != "\n" })
                    fetched.append(line)
                    return "200\n"
                },
                download: { address in
                    downloads.append(address)
                    return (200, shellData)
                },
                clock: clock,
                reachability: ManualReachability()
            )
            host.start()
            pass(host, clock: clock)

            XCTAssertEqual(
                fetched.values.filter { $0.contains("/shell") },
                [],
                "malformed endpoint \(endpoint) must never dispatch a /shell request"
            )
            XCTAssertEqual(
                downloads.values,
                [],
                "malformed endpoint \(endpoint) must never call download"
            )
            XCTAssertTrue(
                fetched.values.contains { $0.contains("/bootstrap") },
                "malformed endpoint \(endpoint) must fall back directly to /bootstrap"
            )
        }
    }
}

// MARK: - Test Doubles

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Bool

    init(_ value: Bool) { self.storage = value }

    var value: Bool {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) { self.storage = value }

    var value: Value {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }

    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.withLock { body(&storage) }
    }
}

private final class LockedArray<Element>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Element] = []

    func append(_ element: Element) { lock.withLock { storage.append(element) } }
    var values: [Element] { lock.withLock { storage } }
}

/// Faithfully mirrors `NativeDatabase.open` in `entry_builder.rb`:
/// opening a database closes the previously open one, attempts `use(dbPath)`,
/// and on failure rescues by reopening `previous` from disk before returning false.
private final class SpyEngine: Engine, @unchecked Sendable {
    enum UseOutcome: Sendable {
        case ok
        case fail(String)
    }

    struct RescueAttempt: Equatable, Sendable {
        let path: String
        let existed: Bool
    }

    private struct DBState {
        var bootstrapped: Bool = true
        var cursor: Int = 7
        var identity: String = ""
        var rows: [String] = ["m1"]
        var push: String = ""
        var reset: Bool = false
    }

    private let lock = NSLock()
    private var opened = false
    private var currentPath: String?
    private var states: [String: DBState] = [:]
    private var recordedCalls: [String] = []
    private var recordedOpenCalls: [String] = []
    private var recordedRescues: [RescueAttempt] = []
    private var useCount = 0
    private var lastError = ""
    private var exchangeHandler: (String) -> String = { _ in Transport.offline }
    private var useHandler: ((String, Int) -> UseOutcome)?
    private var fingerprintStorage = ""
    private var lastEntry = ""
    private var toldStorage: [String: String] = [:]

    /// What each entry leaves to be told.
    var told: [String: String] {
        get { lock.withLock { toldStorage } }
        set { lock.withLock { toldStorage = newValue } }
    }

    var shellFingerprint: String {
        get { lock.withLock { fingerprintStorage } }
        set { lock.withLock { fingerprintStorage = newValue } }
    }

    var onUse: ((String, Int) -> UseOutcome)? {
        get { lock.withLock { useHandler } }
        set { lock.withLock { useHandler = newValue } }
    }

    var calls: [String] { lock.withLock { recordedCalls } }
    var openCalls: [String] { lock.withLock { recordedOpenCalls } }
    var rescueAttempts: [RescueAttempt] { lock.withLock { recordedRescues } }

    func resetCalls() {
        lock.withLock { recordedCalls = [] }
    }

    func setState(for path: String, bootstrapped: Bool, cursor: Int, identity: String, rows: [String], push: String = "") {
        lock.withLock {
            states[path] = DBState(bootstrapped: bootstrapped, cursor: cursor, identity: identity, rows: rows, push: push)
        }
    }

    func boot(database: String) -> Bool {
        lock.withLock {
            opened = true
            currentPath = database
            lastError = ""
            if states[database] == nil { states[database] = DBState() }
        }
        return true
    }

    func open(database: String) -> Bool {
        let (wasOpened, previous, attempt, handler) = lock.withLock { () -> (Bool, String?, Int, ((String, Int) -> UseOutcome)?) in
            recordedOpenCalls.append(database)
            useCount += 1
            return (opened, currentPath, useCount, useHandler)
        }

        let outcome = handler?(database, attempt) ?? .ok
        switch outcome {
        case .ok:
            lock.withLock {
                opened = true
                currentPath = database
                lastError = ""
                if states[database] == nil { states[database] = DBState() }
            }
            return true
        case .fail(let message):
            if wasOpened, let previous {
                let existed = FileManager.default.fileExists(atPath: previous)
                lock.withLock {
                    recordedRescues.append(RescueAttempt(path: previous, existed: existed))
                    if existed {
                        opened = true
                        currentPath = previous
                        lastError = message
                    } else {
                        opened = false
                        currentPath = nil
                        lastError = "Rescue failed: missing previous database at \(previous)"
                    }
                }
            } else {
                lock.withLock { lastError = message }
            }
            return false
        }
    }

    func call(_ entry: String, _ input: String) -> String? {
        lock.withLock {
            recordedCalls.append("\(entry) \(input)".trimmingCharacters(in: .whitespaces))
            lastEntry = entry
        }
        let (path, state, fp) = lock.withLock { () -> (String, DBState, String) in
            let p = currentPath ?? ""
            return (p, states[p] ?? DBState(), fingerprintStorage)
        }
        switch entry {
        case "render":
            let object = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] ?? [:]
            let screen = object["screen"] as? String ?? "screen"
            let items = state.rows.map {
                "{\"kind\":\"row\",\"id\":\"\($0)\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[]}"
            }
            return "{\"kind\":\"screen\",\"id\":\"\",\"text\":\"\(screen)\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(items.joined(separator: ","))]}"
        case "sync_plan":
            let fpPart = fp.isEmpty ? "" : ",\"fingerprint\":\"\(fp)\""
            return "{\"push\":\"\(state.push)\",\"bootstrap\":\(!state.bootstrapped),\"reset\":\(state.reset)\(fpPart)}"
        case "cursor":
            return "cursor=\(state.cursor) pending=\(state.push.isEmpty ? 0 : 1) bootstrap=\(state.bootstrapped ? "ready" : "needed") identity=\(state.identity) notices=0"
        case "sync":
            let handler = lock.withLock { exchangeHandler }
            let who = state.identity.isEmpty ? "" : "&identity=\(state.identity)"
            let req = state.bootstrapped
                ? "GET \(input)/events?after=\(state.cursor)&window=0\(who)\n"
                : "GET \(input)/bootstrap\n"
            let reply = handler(req)
            if reply.hasPrefix("2") {
                lock.withLock {
                    var updated = states[path] ?? DBState()
                    updated.reset = reply.contains("event: reset")
                    updated.bootstrapped = !updated.reset
                    states[path] = updated
                }
            }
            return "changed"
        case "stream":
            let reset = input.contains("event: reset")
            lock.withLock {
                states[path]?.reset = reset
                if reset { states[path]?.bootstrapped = false }
            }
            return "applied=1 cursor=\(state.cursor) bootstrap=\(reset ? "needed" : "ready")"
        case "notices":
            return "{\"ok\":true,\"notices\":[]}"
        case "request":
            return "200\n\n<p>ok</p>"
        default:
            return ""
        }
    }

    func notice() -> String { lock.withLock { toldStorage[lastEntry] ?? "" } }
    func error() -> String { lock.withLock { lastError } }
    func onExchange(_ answer: @escaping (String) -> String) { lock.withLock { exchangeHandler = answer } }
}
