import CoreMedia
@testable import InstantRecordNative
import UserNotifications
import WebKit
import XCTest

@MainActor
final class CapabilitiesTests: XCTestCase {
    private func wait(_ what: String, _ until: () async throws -> Bool) async throws {
        for _ in 0..<200 {
            if try await until() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Waited in vain: \(what)")
    }

    func testWhatIsTheirsIsNotThereUntilItIsAllowed() async throws {
        let standard = Capabilities()
        let sensitive = ["biometrics.check", "clipboard.read", "keychain.get", "location.current", "notifications.schedule", "audio.record"]
        XCTAssertTrue(Set(standard.names).isDisjoint(with: sensitive), "\(standard.names)")
        standard.allow(.location)
        XCTAssertEqual(Set(standard.names).intersection(sensitive), ["location.current"])
        Capabilities.Group.allCases.forEach { standard.allow($0) }
        XCTAssertTrue(Set(standard.names).isSuperset(of: sensitive))
        XCTAssertEqual(Capabilities(standard: false).names, ["capabilities.list"])
    }

    func testAnAppAddsItsOwnAndAnUnknownNameIsRefused() async throws {
        let capabilities = Capabilities(standard: false)
        capabilities.add("steps.count") { ["count": Int($0["days"] ?? "")! * 10] }
        let answer = try await capabilities.call("steps.count", ["days": "3"])
        XCTAssertEqual(answer["count"] as? Int, 30)
        do {
            try await capabilities.call("other")
            XCTFail("called")
        } catch { XCTAssertEqual(error as? Capabilities.Failure, .init("This app has no other")) }
    }

    func testValuesCrossAsStrings() {
        XCTAssertEqual(Capabilities.arguments(["a": "x", "b": true, "c": 2, "d": 1.5, "e": ["no"], "f": NSNull()]), ["a": "x", "b": "true", "c": "2", "d": "1.5"])
        XCTAssertEqual(Capabilities.strings(["names": ["a"], "ok": false]), ["names": #"["a"]"#, "ok": "false"])
    }

    func testStandardAnswers() async throws {
        let device = try await Capabilities().call("device.info")
        XCTAssertEqual(device["system"] as? String, "macos")
        for url in ["file:///etc/hosts", "", "javascript:1"] {
            do { try await Capabilities().call("audio.play", ["url": url]); XCTFail(url) } catch {}
        }
    }

    func testAudioPlayAcceptsCaseInsensitiveWebSchemes() async throws {
        var playedURLs: [String] = []
        var players: [StubPlayer] = []
        let sound = Sound(makePlayer: { url, _ in
            playedURLs.append(url.absoluteString)
            let player = StubPlayer()
            players.append(player)
            return player
        })
        let capabilities = Capabilities(sound: sound)
        let urls = ["HTTPS://audio.invalid/clip.mp3", "HTTP://audio.invalid/clip.mp3", "HtTpS://audio.invalid/clip.mp3"]
        do {
            for url in urls {
                _ = try await capabilities.call("audio.play", ["url": url])
                _ = try await capabilities.call("audio.stop")
            }
        } catch {
            _ = try? await capabilities.call("audio.stop")
            throw error
        }
        _ = try? await capabilities.call("audio.stop")

        XCTAssertEqual(playedURLs, urls)
        XCTAssertEqual(players.count, urls.count)
        XCTAssertTrue(players.allSatisfy { $0.playCount == 1 && $0.pauseCount == 1 })
        XCTAssertNil(sound.player)
    }

    func testAudioSeekClampsNonFiniteAndNegativeSeconds() async throws {
        XCTAssertEqual(Capabilities.seekSeconds(nil), 0)
        XCTAssertEqual(Capabilities.seekSeconds(""), 0)
        XCTAssertEqual(Capabilities.seekSeconds("abc"), 0)
        XCTAssertEqual(Capabilities.seekSeconds("-5"), 0)
        XCTAssertEqual(Capabilities.seekSeconds("nan"), 0)
        XCTAssertEqual(Capabilities.seekSeconds("inf"), 0)
        XCTAssertEqual(Capabilities.seekSeconds("-inf"), 0)
        XCTAssertEqual(Capabilities.seekSeconds("0"), 0)
        XCTAssertEqual(Capabilities.seekSeconds("12.5"), 12.5)

        let player = StubPlayer()
        let sound = Sound(makePlayer: { _, _ in player })
        let capabilities = Capabilities(sound: sound)

        do {
            _ = try await capabilities.call("audio.play", ["url": "https://audio.invalid/clip.mp3"])
            let inputs: [(String, Double)] = [
                ("nan", 0),
                ("inf", 0),
                ("-inf", 0),
                ("-10", 0),
                ("", 0),
                ("3.5", 3.5),
            ]
            for (raw, _) in inputs {
                let answer = try await capabilities.call("audio.seek", ["seconds": raw])
                XCTAssertTrue(answer.isEmpty)
            }
            XCTAssertEqual(player.soughtTimes.count, inputs.count)
            for (time, (raw, expected)) in zip(player.soughtTimes, inputs) {
                XCTAssertTrue(time.isNumeric, "Expected numeric CMTime for '\(raw)'")
                XCTAssertEqual(time.timescale, 600, "Expected timescale 600 for '\(raw)'")
                XCTAssertEqual(time.seconds, expected, accuracy: 0.001, "Wrong seek seconds for '\(raw)'")
            }
        } catch {
            _ = try? await capabilities.call("audio.stop")
            throw error
        }
        _ = try? await capabilities.call("audio.stop")
    }

    func testNotificationDelayGuardsNonFiniteAndSubSecondValues() {
        XCTAssertEqual(Capabilities.notificationDelay(nil), 1)
        XCTAssertEqual(Capabilities.notificationDelay(""), 1)
        XCTAssertEqual(Capabilities.notificationDelay("abc"), 1)
        XCTAssertEqual(Capabilities.notificationDelay("0"), 1)
        XCTAssertEqual(Capabilities.notificationDelay("-10"), 1)
        XCTAssertEqual(Capabilities.notificationDelay("0.25"), 1)
        XCTAssertEqual(Capabilities.notificationDelay("nan"), 1)
        XCTAssertEqual(Capabilities.notificationDelay("inf"), 1)
        XCTAssertEqual(Capabilities.notificationDelay("-inf"), 1)
        XCTAssertEqual(Capabilities.notificationDelay("30.5"), 30.5)

        for raw in ["nan", "inf", "-inf", "-5", "0", "15"] {
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: Capabilities.notificationDelay(raw), repeats: false)
            XCTAssertGreaterThanOrEqual(trigger.timeInterval, 1)
            XCTAssertTrue(trigger.timeInterval.isFinite)
        }
    }

    func testAudioFinishFailsWhenNothingIsRecording() async {
        let capabilities = Capabilities(standard: false, sound: Sound()).allow(.recording)
        do {
            _ = try await capabilities.call("audio.finish")
            XCTFail("Expected audio.finish to throw when nothing is recording")
        } catch {
            XCTAssertEqual(error as? Capabilities.Failure, .init("Nothing is being recorded"))
        }
    }

    func testSoundRecordWhileRecordingStopsAndDeletesPriorTempFile() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("sound-record-discard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var recorders: [StubRecorder] = []
        let sound = Sound(
            requestAudioAccess: { true },
            makeRecorder: { url, _ in
                try Data("rec-\(recorders.count)".utf8).write(to: url)
                let recorder = StubRecorder(url: url, shouldStart: true)
                recorders.append(recorder)
                return recorder
            },
            temporaryDirectory: { tempDir }
        )

        try await sound.record()
        XCTAssertEqual(recorders.count, 1)
        let first = recorders[0]
        XCTAssertFalse(first.stopped)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.url.path))

        try await sound.record()
        XCTAssertEqual(recorders.count, 2)
        let second = recorders[1]
        XCTAssertTrue(first.stopped)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.url.path))
        XCTAssertFalse(second.stopped)
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.url.path))

        let finishedURL = sound.finish()
        XCTAssertEqual(finishedURL, second.url)
        XCTAssertTrue(second.stopped)
    }

    func testSoundRecordDeletesTempFileWhenRecorderInitThrowsOrRecordReturnsFalse() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("sound-record-fail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Recorder initialization throws after touching the temp file.
        struct InitError: Error {}
        var thrownURL: URL?
        let throwingSound = Sound(
            requestAudioAccess: { true },
            makeRecorder: { url, _ in
                try Data("partial".utf8).write(to: url)
                thrownURL = url
                throw InitError()
            },
            temporaryDirectory: { tempDir }
        )
        do {
            try await throwingSound.record()
            XCTFail("Expected record() to rethrow recorder init error")
        } catch is InitError {}
        let createdBeforeThrow = try XCTUnwrap(thrownURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: createdBeforeThrow.path))
        XCTAssertNil(throwingSound.finish())

        // 2. Recorder starts with record() returning false.
        var failedURL: URL?
        let failingSound = Sound(
            requestAudioAccess: { true },
            makeRecorder: { url, _ in
                try Data("partial".utf8).write(to: url)
                failedURL = url
                return StubRecorder(url: url, shouldStart: false)
            },
            temporaryDirectory: { tempDir }
        )
        do {
            try await failingSound.record()
            XCTFail("Expected record() to throw when recorder.record() returns false")
        } catch {
            XCTAssertEqual(error as? Capabilities.Failure, .init("Could not record"))
        }
        let createdBeforeFalse = try XCTUnwrap(failedURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: createdBeforeFalse.path))
        XCTAssertNil(failingSound.finish())
    }

    func testAudioFinishEncodesAndDeletesTempFileOnSuccessAndReadFailure() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("sound-finish-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Success path: reads bytes, returns base64 + audio/mp4, deletes temp file.
        let payload = Data("recorded-m4a-bytes".utf8)
        var recordedURL: URL?
        var createdRecorder: StubRecorder?
        let okSound = Sound(
            requestAudioAccess: { true },
            makeRecorder: { url, _ in
                try payload.write(to: url)
                recordedURL = url
                let recorder = StubRecorder(url: url, shouldStart: true)
                createdRecorder = recorder
                return recorder
            },
            temporaryDirectory: { tempDir }
        )
        let okCapabilities = Capabilities(standard: false, sound: okSound).allow(.recording)
        _ = try await okCapabilities.call("audio.record")
        let file = try XCTUnwrap(recordedURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        let answer = try await okCapabilities.call("audio.finish")
        XCTAssertEqual(answer["type"] as? String, "audio/mp4")
        XCTAssertEqual(answer["data"] as? String, payload.base64EncodedString())
        XCTAssertEqual(createdRecorder?.stopped, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))

        // 2. Read failure path: temp entry exists as a directory so Data(contentsOf:) throws, and defer still removes it.
        var unreadableURL: URL?
        var unreadableRecorder: StubRecorder?
        let failReadSound = Sound(
            requestAudioAccess: { true },
            makeRecorder: { url, _ in
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                unreadableURL = url
                let recorder = StubRecorder(url: url, shouldStart: true)
                unreadableRecorder = recorder
                return recorder
            },
            temporaryDirectory: { tempDir }
        )
        let failReadCapabilities = Capabilities(standard: false, sound: failReadSound).allow(.recording)
        _ = try await failReadCapabilities.call("audio.record")
        let unreadable = try XCTUnwrap(unreadableURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: unreadable.path))

        do {
            _ = try await failReadCapabilities.call("audio.finish")
            XCTFail("Expected audio.finish to throw when reading temp file fails")
        } catch {}
        XCTAssertEqual(unreadableRecorder?.stopped, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: unreadable.path))
    }

    func testAPageCallsAndIsAnsweredAndAnotherServersIsNot() async throws {
        func page(at base: String) -> HybridTab {
            let site = HybridSite(server: URL(string: "http://localhost:3999")!, data: .nonPersistent(), outside: { _ in })
            let capabilities = Capabilities(standard: false)
            capabilities.add("add") { ["sum": Int($0["a"]!)! + 1] }
            site.capabilities = capabilities
            let tab = HybridTab(site: site, path: "/")
            tab.web.navigationDelegate = nil
            tab.web.loadSimulatedRequest(URLRequest(url: URL(string: base)!), responseHTML: "<body></body>")
            return tab
        }
        let call = "try { return JSON.stringify(await InstantRecord.call(name, { a: 2 })) } catch (error) { return 'refused ' + error.message }"
        func said(_ tab: HybridTab, _ name: String) async throws -> String? {
            try await wait("the page") { try await tab.web.callAsyncJavaScript("return !!window.InstantRecord", contentWorld: .page) as? Bool == true }
            return try await tab.web.callAsyncJavaScript(call, arguments: ["name": name], contentWorld: .page) as? String
        }
        let ours = page(at: "http://localhost:3999/"), theirs = page(at: "http://evil.test/")
        let answer = try await said(ours, "add"), unknown = try await said(ours, "none"), refused = try await said(theirs, "add")
        XCTAssertEqual(answer, #"{"sum":3}"#)
        XCTAssertEqual(unknown, "refused This app has no none")
        XCTAssertEqual(refused, "refused Not allowed")
    }

    func testARubyScreenCallsAndHearsWhatCameOfIt() async throws {
        let engine = FakeEngine()
        let app = AppHost(engine: engine, root: Route("mailbox"), store: { _ in AppHost.Store(database: "d", endpoint: "e") }, exchange: { _ in "0\n" }, reachability: ManualReachability())
        app.capabilities = Capabilities(standard: false)
        app.capabilities?.add("echo") { ["said": $0["word"] ?? ""] }
        app.start()
        app.perform("native:echo", args: ["word": "hi"], on: Route("mailbox"))
        try await wait("the answer") { engine.calls.contains { $0.contains("native:echo") && $0.contains("said=hi") } }
        app.perform("native:none", on: Route("mailbox"))
        try await wait("the refusal") { engine.calls.contains { $0.contains("native:none") && $0.contains("error=") } }
    }

    func testColoursAndNumbersAreWrittenPlainly() {
        XCTAssertEqual(ElementView.written(3), "3")
        XCTAssertEqual(ElementView.written(0.5), "0.5")
        XCTAssertNil(URL(string: "file:///etc/hosts")?.web)
    }
}

@MainActor
private final class StubPlayer: Sound.Player {
    var status: [String: Any] { ["playing": playing, "seconds": 0.0, "length": 0.0] }
    private(set) var playing = false
    private(set) var playCount = 0
    private(set) var pauseCount = 0
    private(set) var soughtTimes: [CMTime] = []

    func play() {
        playing = true
        playCount += 1
    }

    func pause() {
        playing = false
        pauseCount += 1
    }

    func seek(to time: CMTime) async {
        soughtTimes.append(time)
    }
}

@MainActor
private final class StubRecorder: Sound.Recorder {
    let url: URL
    let shouldStart: Bool
    private(set) var stopped = false

    init(url: URL, shouldStart: Bool) {
        self.url = url
        self.shouldStart = shouldStart
    }

    func record() -> Bool { shouldStart }
    func stop() { stopped = true }
}
