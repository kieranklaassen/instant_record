import CoreLocation
import CoreMedia
@testable import InstantRecordNative
import Security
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
        func page(at base: String, guarded: Bool = true) -> HybridTab {
            let site = HybridSite(server: URL(string: "http://localhost:3999")!, data: .nonPersistent(), outside: { _ in })
            let capabilities = Capabilities(standard: false)
            capabilities.add("add") { ["sum": Int($0["a"]!)! + 1] }
            site.capabilities = capabilities
            let tab = HybridTab(site: site, path: "/")
            if !guarded { tab.web.navigationDelegate = nil }
            tab.web.loadSimulatedRequest(URLRequest(url: URL(string: base)!), responseHTML: "<body></body>")
            return tab
        }
        let call = "try { return JSON.stringify(await InstantRecord.call(name, { a: 2 })) } catch (error) { return 'refused ' + error.message }"
        func said(_ tab: HybridTab, _ name: String) async throws -> String? {
            try await wait("the page") {
                guard !tab.web.isLoading else { return false }
                return try await tab.web.callAsyncJavaScript("return !!window.InstantRecord", contentWorld: .page) as? Bool == true
            }
            return try await tab.web.callAsyncJavaScript(call, arguments: ["name": name], contentWorld: .page) as? String
        }
        let ours = page(at: "http://localhost:3999/"), theirs = page(at: "http://evil.test/", guarded: false)
        try await wait("other server page") { !theirs.web.isLoading && theirs.web.url?.host == "evil.test" }
        theirs.webView(theirs.web, didCommit: nil)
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

    func testLocatorCurrentSuccessErrorDeniedAndAuthorizationTransitionClearDelegateAndReleaseSelf() async throws {
        let dummyManager = CLLocationManager()

        let okClient = FakeLocationClient(status: .authorizedAlways)
        weak var weakOk: Locator?
        let received: CLLocation = try await {
            let locator = Locator(client: okClient)
            weakOk = locator
            let task = Task { @MainActor in try await locator.current() }
            try await wait("location requested") { okClient.requestLocationCount == 1 }
            XCTAssertNotNil(okClient.delegate)
            okClient.delegate?.locationManager?(dummyManager, didUpdateLocations: [])
            let expected = CLLocation(latitude: 37.7749, longitude: -122.4194)
            okClient.delegate?.locationManager?(dummyManager, didUpdateLocations: [expected])
            return try await task.value
        }()
        XCTAssertEqual(received.coordinate.latitude, 37.7749, accuracy: 0.0001)
        XCTAssertNil(okClient.delegate)
        XCTAssertEqual(okClient.cancelLocationCount, 1)
        XCTAssertNil(weakOk)

        struct FakeLocationError: Error, Equatable {}
        let authClient = FakeLocationClient(status: .notDetermined)
        weak var weakAuth: Locator?
        do {
            let locator = Locator(client: authClient)
            weakAuth = locator
            let task = Task { @MainActor in try await locator.current() }
            try await wait("auth requested") { authClient.requestAuthCount == 1 }
            XCTAssertEqual(authClient.requestLocationCount, 0)
            authClient.authorizationStatus = .authorizedAlways
            authClient.delegate?.locationManagerDidChangeAuthorization?(dummyManager)
            XCTAssertEqual(authClient.requestLocationCount, 1)
            authClient.delegate?.locationManager?(dummyManager, didFailWithError: FakeLocationError())
            _ = try await task.value
            XCTFail("Expected location error")
        } catch is FakeLocationError {}
        XCTAssertNil(authClient.delegate)
        XCTAssertEqual(authClient.cancelLocationCount, 1)
        XCTAssertNil(weakAuth)

        for status in [CLAuthorizationStatus.denied, .restricted] {
            let deniedClient = FakeLocationClient(status: status)
            weak var weakDenied: Locator?
            do {
                let locator = Locator(client: deniedClient)
                weakDenied = locator
                _ = try await locator.current()
                XCTFail("Expected denied failure for \(status)")
            } catch {
                XCTAssertEqual(error as? Capabilities.Failure, .init("Location is not allowed"))
            }
            XCTAssertNil(deniedClient.delegate)
            XCTAssertEqual(deniedClient.requestLocationCount, 0)
            XCTAssertNil(weakDenied)
        }
    }

    func testLocatorCurrentTaskCancellationCleansUpDelegateCancelsLocationAndReleasesSelf() async throws {
        let dummyManager = CLLocationManager()
        let client = FakeLocationClient(status: .authorizedAlways)
        weak var weakLocator: Locator?

        let task: Task<CLLocation, Error> = {
            let locator = Locator(client: client)
            weakLocator = locator
            return Task { @MainActor in try await locator.current() }
        }()

        try await wait("location requested") { client.requestLocationCount == 1 }
        XCTAssertNotNil(client.delegate)
        var retainedDelegate = client.delegate

        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {}

        XCTAssertNil(client.delegate)
        XCTAssertEqual(client.cancelLocationCount, 1)

        retainedDelegate?.locationManager?(dummyManager, didUpdateLocations: [CLLocation(latitude: 1, longitude: 2)])
        retainedDelegate?.locationManager?(dummyManager, didFailWithError: Capabilities.Failure("late"))
        XCTAssertEqual(client.cancelLocationCount, 1)

        retainedDelegate = nil
        XCTAssertNil(weakLocator)

        let preClient = FakeLocationClient(status: .authorizedAlways)
        var reachedLocator = false
        let preTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 10_000_000)
            XCTAssertTrue(Task.isCancelled)
            reachedLocator = true
            return try await Locator(client: preClient).current()
        }
        preTask.cancel()
        do {
            _ = try await preTask.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {}
        XCTAssertTrue(reachedLocator)
        XCTAssertEqual(preClient.attachCount, 0)
        XCTAssertEqual(preClient.requestLocationCount, 0)
        XCTAssertEqual(preClient.cancelLocationCount, 0)

        let syncClient = FakeLocationClient(status: .authorizedAlways)
        let syncExpected = CLLocation(latitude: 51.5074, longitude: -0.1278)
        syncClient.onAttach = { delegate in
            delegate?.locationManagerDidChangeAuthorization?(dummyManager)
        }
        syncClient.onRequestLocation = { delegate in
            delegate?.locationManager?(dummyManager, didUpdateLocations: [syncExpected])
        }
        let syncResult = try await Locator(client: syncClient).current()
        XCTAssertEqual(syncResult.coordinate.latitude, 51.5074, accuracy: 0.0001)
        XCTAssertEqual(syncClient.requestLocationCount, 1)
        XCTAssertNil(syncClient.delegate)

        let dupAuthClient = FakeLocationClient(status: .authorizedAlways)
        let dupTask = Task { @MainActor in try await Locator(client: dupAuthClient).current() }
        try await wait("initial requestLocation") { dupAuthClient.requestLocationCount == 1 }
        dupAuthClient.delegate?.locationManagerDidChangeAuthorization?(dummyManager)
        XCTAssertEqual(dupAuthClient.requestLocationCount, 1)
        dupAuthClient.delegate?.locationManager?(dummyManager, didUpdateLocations: [syncExpected])
        _ = try await dupTask.value
    }

    func testSoundRecordRejectsOverlappingConcurrentCallsAndHandlesCancellationSafely() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("sound-record-concurrent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var permissionContinuations: [CheckedContinuation<Bool, Never>] = []
        var recorders: [StubRecorder] = []
        let sound = Sound(
            requestAudioAccess: {
                await withCheckedContinuation { continuation in
                    permissionContinuations.append(continuation)
                }
            },
            makeRecorder: { url, _ in
                try Data("rec-\(recorders.count)".utf8).write(to: url)
                let recorder = StubRecorder(url: url, shouldStart: true)
                recorders.append(recorder)
                return recorder
            },
            temporaryDirectory: { tempDir }
        )

        let first = Task { @MainActor in try await sound.record() }
        try await wait("first permission prompt") { permissionContinuations.count == 1 }

        do {
            try await sound.record()
            XCTFail("Expected overlapping record() call to fail")
        } catch {
            XCTAssertEqual(error as? Capabilities.Failure, .init("Recording is already starting"))
        }
        XCTAssertEqual(permissionContinuations.count, 1)
        XCTAssertEqual(recorders.count, 0)

        permissionContinuations.removeFirst().resume(returning: true)
        try await first.value
        XCTAssertEqual(recorders.count, 1)
        let activeRecorder = recorders[0]
        XCTAssertTrue(FileManager.default.fileExists(atPath: activeRecorder.url.path))

        let cancelledCall = Task { @MainActor in try await sound.record() }
        try await wait("second permission prompt") { permissionContinuations.count == 1 }
        cancelledCall.cancel()
        permissionContinuations.removeFirst().resume(returning: false)
        do {
            try await cancelledCall.value
            XCTFail("Expected cancelled record() to throw CancellationError")
        } catch is CancellationError {}

        XCTAssertEqual(recorders.count, 1)
        XCTAssertFalse(activeRecorder.stopped)
        XCTAssertTrue(FileManager.default.fileExists(atPath: activeRecorder.url.path))

        let grantedCancelledCall = Task { @MainActor in try await sound.record() }
        try await wait("granted cancelled permission prompt") { permissionContinuations.count == 1 }
        grantedCancelledCall.cancel()
        permissionContinuations.removeFirst().resume(returning: true)
        do {
            try await grantedCancelledCall.value
            XCTFail("Expected cancelled record() to throw CancellationError even when permission is granted")
        } catch is CancellationError {}

        XCTAssertEqual(recorders.count, 1)
        XCTAssertFalse(activeRecorder.stopped)
        XCTAssertTrue(FileManager.default.fileExists(atPath: activeRecorder.url.path))

        var preCancelledReached = false
        let preCancelledRecord = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000)
            XCTAssertTrue(Task.isCancelled)
            preCancelledReached = true
            try await sound.record()
        }
        preCancelledRecord.cancel()
        do {
            try await preCancelledRecord.value
            XCTFail("Expected pre-cancelled record() to throw CancellationError")
        } catch is CancellationError {}
        XCTAssertTrue(preCancelledReached)
        XCTAssertTrue(permissionContinuations.isEmpty)
        XCTAssertFalse(activeRecorder.stopped)

        let deniedCall = Task { @MainActor in try await sound.record() }
        try await wait("denied permission prompt") { permissionContinuations.count == 1 }
        permissionContinuations.removeFirst().resume(returning: false)
        do {
            try await deniedCall.value
            XCTFail("Expected permission denial to fail")
        } catch {
            XCTAssertEqual(error as? Capabilities.Failure, .init("The microphone is not allowed"))
        }
        XCTAssertEqual(recorders.count, 1)
        XCTAssertFalse(activeRecorder.stopped)

        let third = Task { @MainActor in try await sound.record() }
        try await wait("third permission prompt") { permissionContinuations.count == 1 }
        permissionContinuations.removeFirst().resume(returning: true)
        try await third.value
        XCTAssertEqual(recorders.count, 2)
        XCTAssertTrue(activeRecorder.stopped)
        XCTAssertFalse(FileManager.default.fileExists(atPath: activeRecorder.url.path))
        XCTAssertEqual(sound.finish(), recorders[1].url)
    }

    func testKeychainSetUpdatesInPlaceWithoutDeletingAndPreservesExistingValueOnFailure() throws {
        var storage: [String: Data] = [:]
        var deleteCount = 0
        var failUpdateWith: OSStatus?
        var failAddWith: OSStatus?
        var failCopyWith: OSStatus?

        let store = Keychain.Store(
            add: { item in
                if let status = failAddWith { return status }
                guard let account = item[kSecAttrAccount] as? String,
                      let data = item[kSecValueData] as? Data else { return errSecParam }
                if storage[account] != nil { return errSecDuplicateItem }
                storage[account] = data
                return errSecSuccess
            },
            update: { query, attributes in
                XCTAssertNil(attributes[kSecClass])
                XCTAssertNotNil(attributes[kSecValueData])
                XCTAssertNotNil(attributes[kSecAttrAccessible])
                if let status = failUpdateWith { return status }
                guard let account = query[kSecAttrAccount] as? String,
                      storage[account] != nil,
                      let data = attributes[kSecValueData] as? Data else { return errSecItemNotFound }
                storage[account] = data
                return errSecSuccess
            },
            copyMatching: { query in
                if let status = failCopyWith { return (status, nil) }
                guard let account = query[kSecAttrAccount] as? String,
                      let data = storage[account] else { return (errSecItemNotFound, nil) }
                return (errSecSuccess, data)
            },
            delete: { query in
                deleteCount += 1
                guard let account = query[kSecAttrAccount] as? String else { return errSecParam }
                return storage.removeValue(forKey: account) == nil ? errSecItemNotFound : errSecSuccess
            }
        )

        try Keychain.set("token", "v1", for: .page, store: store)
        XCTAssertEqual(try Keychain.get("token", for: .page, store: store), "v1")
        XCTAssertEqual(deleteCount, 0)

        try Keychain.set("token", "v2", for: .page, store: store)
        XCTAssertEqual(try Keychain.get("token", for: .page, store: store), "v2")
        XCTAssertEqual(deleteCount, 0)

        failCopyWith = errSecInteractionNotAllowed
        XCTAssertThrowsError(try Keychain.get("token", for: .page, store: store)) { error in
            XCTAssertEqual(error as? Capabilities.Failure, .init("The keychain answered \(errSecInteractionNotAllowed)"))
        }
        failCopyWith = nil

        failUpdateWith = errSecInteractionNotAllowed
        XCTAssertThrowsError(try Keychain.set("token", "v3", for: .page, store: store)) { error in
            XCTAssertEqual(error as? Capabilities.Failure, .init("The keychain answered \(errSecInteractionNotAllowed)"))
        }
        failUpdateWith = nil
        XCTAssertEqual(try Keychain.get("token", for: .page, store: store), "v2")
        XCTAssertEqual(deleteCount, 0)

        failAddWith = errSecAuthFailed
        XCTAssertThrowsError(try Keychain.set("other", "secret", for: .page, store: store)) { error in
            XCTAssertEqual(error as? Capabilities.Failure, .init("The keychain answered \(errSecAuthFailed)"))
        }
        failAddWith = nil
        XCTAssertNil(try Keychain.get("other", for: .page, store: store))
        XCTAssertEqual(deleteCount, 0)

        storage["raced"] = nil
        var forceDuplicateOnce = true
        let raceStore = Keychain.Store(
            add: { item in
                if forceDuplicateOnce {
                    forceDuplicateOnce = false
                    storage["raced"] = Data("concurrent".utf8)
                    return errSecDuplicateItem
                }
                return store.add(item)
            },
            update: store.update,
            copyMatching: store.copyMatching,
            delete: store.delete
        )
        try Keychain.set("raced", "final", for: .page, store: raceStore)
        XCTAssertEqual(try Keychain.get("raced", for: .page, store: raceStore), "final")
        XCTAssertEqual(deleteCount, 0)

        try Keychain.delete("token", for: .page, store: store)
        XCTAssertNil(try Keychain.get("token", for: .page, store: store))
        try Keychain.delete("token", for: .page, store: store)
        XCTAssertEqual(deleteCount, 2)
    }

    func testWhatTheAppKeepsIsNotWhatAPageReads() throws {
        var storage: [String: Data] = [:]
        let place: ([CFString: Any]) -> String = { "\($0[kSecAttrService] ?? "") \($0[kSecAttrAccount] ?? "")" }
        let store = Keychain.Store(
            add: { storage[place($0)] = $0[kSecValueData] as? Data; return errSecSuccess },
            update: { query, attributes in
                guard storage[place(query)] != nil else { return errSecItemNotFound }
                storage[place(query)] = attributes[kSecValueData] as? Data
                return errSecSuccess
            },
            copyMatching: { storage[place($0)].map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil) },
            delete: { storage.removeValue(forKey: place($0)) == nil ? errSecItemNotFound : errSecSuccess }
        )

        try Keychain.set("session", "the app's", for: .app, store: store)
        XCTAssertNil(try Keychain.get("session", for: .page, store: store))
        try Keychain.set("session", "a page's", for: .page, store: store)
        try Keychain.delete("session", for: .page, store: store)
        XCTAssertEqual(try Keychain.get("session", for: .app, store: store), "the app's")
    }

    func testNotificationsCancelRejectsMissingEmptyOrWhitespaceIDAndScheduleNormalizesID() async {
        let capabilities = Capabilities(standard: false).allow(.notifications)
        for args: Capabilities.Arguments in [[:], ["id": ""], ["id": "   \n\t  "]] {
            do {
                _ = try await capabilities.call("notifications.cancel", args)
                XCTFail("Expected notifications.cancel to reject \(args)")
            } catch {
                XCTAssertEqual(error as? Capabilities.Failure, .init("notifications.cancel needs an id"))
            }
        }
        XCTAssertEqual(try? Capabilities.cancelNotificationID("reminder-1"), "reminder-1")

        XCTAssertEqual(Capabilities.scheduleNotificationID("custom-id"), "custom-id")
        XCTAssertFalse(Capabilities.scheduleNotificationID(nil).isEmpty)
        XCTAssertFalse(Capabilities.scheduleNotificationID("").isEmpty)
        XCTAssertFalse(Capabilities.scheduleNotificationID("   ").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    func testNetworkStatusCleansUpOnValueCancellationAndErrors() async throws {
        let activeCancelled = LockedFlag()
        let activeStream = AsyncStream<Network.Snapshot> { continuation in
            continuation.yield(Network.Snapshot(satisfied: true, kind: "wifi", expensive: false))
        }
        let active = try await Network.status(stream: activeStream) { activeCancelled.mark() }
        XCTAssertEqual(active["online"] as? Bool, true)
        XCTAssertEqual(active["kind"] as? String, "wifi")
        XCTAssertEqual(active["expensive"] as? Bool, false)
        XCTAssertTrue(activeCancelled.isMarked)

        let emptyCancelled = LockedFlag()
        let emptyStream = AsyncStream<Network.Snapshot> { continuation in
            continuation.finish()
        }
        let empty = try await Network.status(stream: emptyStream) { emptyCancelled.mark() }
        XCTAssertEqual(empty["online"] as? Bool, false)
        XCTAssertEqual(empty["kind"] as? String, "other")
        XCTAssertEqual(empty["expensive"] as? Bool, false)
        XCTAssertTrue(emptyCancelled.isMarked)

        let cancelledFlag = LockedFlag()
        let startedFlag = LockedFlag()
        let gate = StreamGate()
        let pendingStream = AsyncStream<Network.Snapshot> {
            startedFlag.mark()
            return await gate.wait()
        }
        let task = Task { @MainActor () async throws -> Void in
            _ = try await Network.status(stream: pendingStream) {
                cancelledFlag.mark()
                gate.finish()
            }
        }
        try await wait("network stream suspended") { startedFlag.isMarked }
        task.cancel()
        do {
            try await task.value
            XCTFail("Expected CancellationError when cancelled mid-flight")
        } catch is CancellationError {}
        XCTAssertTrue(cancelledFlag.isMarked)

        let preStreamCancelled = LockedFlag()
        let preStream = AsyncStream<Network.Snapshot> { _ in }
        let preCancelled = Task { @MainActor () -> (Bool, Bool) in
            try? await Task.sleep(nanoseconds: 5_000_000)
            XCTAssertTrue(Task.isCancelled)
            let liveThrewCancellation: Bool
            do {
                _ = try await Network.status()
                liveThrewCancellation = false
            } catch is CancellationError {
                liveThrewCancellation = true
            } catch {
                liveThrewCancellation = false
            }
            let streamThrewCancellation: Bool
            do {
                _ = try await Network.status(stream: preStream) { preStreamCancelled.mark() }
                streamThrewCancellation = false
            } catch is CancellationError {
                streamThrewCancellation = true
            } catch {
                streamThrewCancellation = false
            }
            return (liveThrewCancellation, streamThrewCancellation)
        }
        preCancelled.cancel()
        let (liveThrewCancellation, streamThrewCancellation) = await preCancelled.value
        XCTAssertTrue(liveThrewCancellation)
        XCTAssertTrue(streamThrewCancellation)
        XCTAssertTrue(preStreamCancelled.isMarked)

        struct StreamFailure: Error, Equatable {}
        let errorCancelled = LockedFlag()
        let failingStream = AsyncThrowingStream<Network.Snapshot, Error> { continuation in
            continuation.finish(throwing: StreamFailure())
        }
        do {
            _ = try await Network.status(stream: failingStream) { errorCancelled.mark() }
            XCTFail("Expected stream error to propagate")
        } catch {
            XCTAssertEqual(error as? StreamFailure, StreamFailure())
        }
        XCTAssertTrue(errorCancelled.isMarked)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var marked = false
    func mark() { lock.withLock { marked = true } }
    var isMarked: Bool { lock.withLock { marked } }
}

private final class StreamGate: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var continuation: CheckedContinuation<Network.Snapshot?, Never>?

    func wait() async -> Network.Snapshot? {
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock { () -> Bool in
                if finished { return true }
                self.continuation = continuation
                return false
            }
            if resumeNow { continuation.resume(returning: nil) }
        }
    }

    func finish() {
        let pending = lock.withLock { () -> CheckedContinuation<Network.Snapshot?, Never>? in
            finished = true
            let current = continuation
            continuation = nil
            return current
        }
        pending?.resume(returning: nil)
    }
}

@MainActor
private final class FakeLocationClient: Locator.Client {
    var authorizationStatus: CLAuthorizationStatus
    weak var delegate: CLLocationManagerDelegate?
    var onAttach: ((CLLocationManagerDelegate?) -> Void)?
    var onRequestLocation: ((CLLocationManagerDelegate?) -> Void)?
    private(set) var attachCount = 0
    private(set) var requestAuthCount = 0
    private(set) var requestLocationCount = 0
    private(set) var cancelLocationCount = 0

    init(status: CLAuthorizationStatus) {
        self.authorizationStatus = status
    }

    func attach(_ delegate: CLLocationManagerDelegate?) {
        attachCount += 1
        self.delegate = delegate
        if delegate != nil { onAttach?(delegate) }
    }

    func requestWhenInUseAuthorization() { requestAuthCount += 1 }
    func requestLocation() {
        requestLocationCount += 1
        onRequestLocation?(delegate)
    }
    func cancelLocation() { cancelLocationCount += 1 }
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
