import AVFoundation
import CoreLocation
import LocalAuthentication
import Network
import Security
import UserNotifications
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

extension Capabilities {
    func addStandard() {
        add("app.info") { _ in
            let info = Bundle.main.infoDictionary ?? [:]
            return ["id": Bundle.main.bundleIdentifier ?? "", "version": info["CFBundleShortVersionString"] as? String ?? "", "build": info["CFBundleVersion"] as? String ?? ""]
        }
        add("device.info") { _ in
            let os = ProcessInfo.processInfo.operatingSystemVersion
            #if os(iOS)
            let (system, kind) = ("ios", UIDevice.current.userInterfaceIdiom == .pad ? "pad" : "phone")
            #else
            let (system, kind) = ("macos", "mac")
            #endif
            return ["system": system, "kind": kind, "version": "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
                    "locale": Locale.current.identifier, "timeZone": TimeZone.current.identifier, "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled]
        }
        add("network.status") { _ in try await Network.status() }
        add("haptics.play") { arguments in
            Haptics.play(arguments["style"] ?? "success")
            return [:]
        }
        add("clipboard.write") { arguments in
            let text = arguments["text"] ?? ""
            #if os(iOS)
            UIPasteboard.general.string = text
            #else
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            #endif
            return [:]
        }
        let sound = self.sound
        add("speech.speak") { arguments in
            sound.speak(arguments["text"] ?? "", language: arguments["language"])
            return [:]
        }
        add("speech.stop") { _ in sound.hush(); return [:] }
        add("audio.play") { arguments in
            guard let url = URL.web(arguments["url"] ?? "") else { throw Failure("audio.play needs a url") }
            sound.play(url, loop: arguments["loop"] == "true")
            return [:]
        }
        add("audio.pause") { _ in sound.pause(); return [:] }
        add("audio.resume") { _ in sound.resume(); return [:] }
        add("audio.stop") { _ in sound.stop(); return [:] }
        add("audio.seek") { arguments in
            let time = CMTime(seconds: Self.seekSeconds(arguments["seconds"]), preferredTimescale: 600)
            await sound.seek(to: time)
            return [:]
        }
        add("audio.status") { _ in sound.status }
        #if os(iOS)
        add("battery.status") { _ in
            UIDevice.current.isBatteryMonitoringEnabled = true
            return ["level": Double(UIDevice.current.batteryLevel), "charging": [.charging, .full].contains(UIDevice.current.batteryState)]
        }
        add("screen.keepAwake") { arguments in
            UIApplication.shared.isIdleTimerDisabled = arguments["on"] != "false"
            return [:]
        }
        add("app.settings") { _ in
            if let url = URL(string: UIApplication.openSettingsURLString) { await UIApplication.shared.open(url) }
            return [:]
        }
        add("torch.set") { arguments in
            guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { throw Failure("This device has no torch") }
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.torchMode = arguments["on"] == "true" ? .on : .off
            return [:]
        }
        #endif
    }

    func addGroup(_ group: Group) {
        switch group {
        case .clipboardReading:
            add("clipboard.read") { _ in
                #if os(iOS)
                ["text": UIPasteboard.general.string ?? ""]
                #else
                ["text": NSPasteboard.general.string(forType: .string) ?? ""]
                #endif
            }
        case .biometrics:
            add("biometrics.check") { arguments in
                let context = LAContext()
                var problem: NSError?
                guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else { throw Failure(problem?.localizedDescription ?? "Not available") }
                return ["passed": try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: arguments["reason"] ?? "Confirm it is you")]
            }
        case .keychain:
            add("keychain.set") { try Keychain.set(Self.named($0), $0["value"] ?? "", for: .page); return [:] }
            add("keychain.get") { try Keychain.get(Self.named($0), for: .page).map { ["value": $0] } ?? [:] }
            add("keychain.delete") { try Keychain.delete(Self.named($0), for: .page); return [:] }
        case .location:
            add("location.current") { _ in
                let place = try await Locator().current()
                return ["latitude": place.coordinate.latitude, "longitude": place.coordinate.longitude, "accuracy": place.horizontalAccuracy]
            }
        case .notifications:
            add("notifications.request") { _ in
                ["allowed": try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])]
            }
            add("notifications.schedule") { arguments in
                let content = UNMutableNotificationContent()
                content.title = arguments["title"] ?? ""
                content.body = arguments["body"] ?? ""
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: Self.notificationDelay(arguments["seconds"]), repeats: false)
                let id = Self.scheduleNotificationID(arguments["id"])
                try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
                return ["id": id]
            }
            add("notifications.cancel") { arguments in
                let id = try Self.cancelNotificationID(arguments["id"])
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
                return [:]
            }
        case .recording:
            let sound = self.sound
            add("audio.record") { _ in try await sound.record(); return [:] }
            add("audio.finish") { _ in
                guard let file = sound.finish() else { throw Failure("Nothing is being recorded") }
                defer { try? FileManager.default.removeItem(at: file) }
                return ["data": try Data(contentsOf: file).base64EncodedString(), "type": "audio/mp4"]
            }
        }
    }

    static func seekSeconds(_ raw: String?) -> Double {
        guard let value = Double(raw ?? ""), value.isFinite, value >= 0 else { return 0 }
        return value
    }

    static func notificationDelay(_ raw: String?) -> TimeInterval {
        guard let value = Double(raw ?? ""), value.isFinite else { return 1 }
        return max(1, value)
    }

    static func scheduleNotificationID(_ raw: String?) -> String {
        nonBlank(raw) ?? UUID().uuidString
    }

    static func cancelNotificationID(_ raw: String?) throws -> String {
        guard let id = nonBlank(raw) else {
            throw Failure("notifications.cancel needs an id")
        }
        return id
    }

    private static func nonBlank(_ raw: String?) -> String? {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return raw
    }

    private static func named(_ arguments: Arguments) throws -> String {
        guard let name = arguments["name"], !name.isEmpty else { throw Failure("Give a name") }
        return name
    }
}

enum Haptics {
    @MainActor static func play(_ style: String) {
        #if os(iOS)
        switch style {
        case "warning": UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case "error": UINotificationFeedbackGenerator().notificationOccurred(.error)
        case "selection": UISelectionFeedbackGenerator().selectionChanged()
        case "light": UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case "medium": UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case "heavy": UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        default: UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        #endif
    }
}

enum Network {
    struct Snapshot: Sendable, Equatable {
        let satisfied: Bool
        let kind: String
        let expensive: Bool

        static let offline = Snapshot(satisfied: false, kind: "other", expensive: false)

        init(satisfied: Bool, kind: String, expensive: Bool) {
            self.satisfied = satisfied
            self.kind = kind
            self.expensive = expensive
        }

        init(path: NWPath) {
            self.satisfied = path.status == .satisfied
            self.kind = path.usesInterfaceType(.wifi) ? "wifi" : path.usesInterfaceType(.cellular) ? "cellular" : "other"
            self.expensive = path.isExpensive
        }

        var dictionary: [String: Any] {
            ["online": satisfied, "kind": kind, "expensive": expensive]
        }
    }

    @MainActor
    static func status() async throws -> [String: Any] {
        try Task.checkCancellation()
        let monitor = NWPathMonitor()
        return try await firstSnapshot(from: monitor, cancel: { monitor.cancel() }, map: { Snapshot(path: $0) }).dictionary
    }

    @MainActor
    static func status<S: AsyncSequence & Sendable>(
        stream: S,
        cancel: @escaping @Sendable () -> Void
    ) async throws -> [String: Any] where S.Element == Snapshot {
        try await firstSnapshot(from: stream, cancel: cancel, map: { $0 }).dictionary
    }

    private static func firstSnapshot<S: AsyncSequence & Sendable>(
        from stream: S,
        cancel: @escaping @Sendable () -> Void,
        map: @Sendable (S.Element) -> Snapshot
    ) async throws -> Snapshot {
        if Task.isCancelled {
            cancel()
            throw CancellationError()
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            defer { cancel() }
            for try await element in stream {
                return map(element)
            }
            try Task.checkCancellation()
            return .offline
        } onCancel: {
            cancel()
        }
    }
}

/// What the app plays, says and records.
@MainActor
final class Sound {
    @MainActor
    protocol Player: AnyObject {
        var status: [String: Any] { get }
        func play()
        func pause()
        func seek(to time: CMTime) async
    }

    @MainActor
    protocol Recorder: AnyObject {
        var url: URL { get }
        func record() -> Bool
        func stop()
    }

    private final class QueuePlayer: Player {
        private let player: AVQueuePlayer
        private var looper: AVPlayerLooper?

        init(url: URL, loop: Bool) {
            let item = AVPlayerItem(url: url)
            let player = loop ? AVQueuePlayer() : AVQueuePlayer(playerItem: item)
            if loop { looper = AVPlayerLooper(player: player, templateItem: item) }
            self.player = player
        }

        var status: [String: Any] {
            let seconds = player.currentTime().seconds
            let length = player.currentItem?.duration.seconds ?? 0
            return [
                "playing": player.timeControlStatus == .playing,
                "seconds": seconds.isFinite ? seconds : 0,
                "length": length.isFinite ? length : 0,
            ]
        }

        func play() { player.play() }
        func pause() { player.pause() }
        func seek(to time: CMTime) async { await player.seek(to: time) }
    }

    private final class FileRecorder: Recorder {
        private let recorder: AVAudioRecorder

        init(url: URL, settings: [String: Any]) throws {
            recorder = try AVAudioRecorder(url: url, settings: settings)
        }

        var url: URL { recorder.url }
        func record() -> Bool { recorder.record() }
        func stop() { recorder.stop() }
    }

    static let shared = Sound()
    private(set) var player: (any Player)?
    private let voice = AVSpeechSynthesizer()
    private var recorder: (any Recorder)?
    private var startingRecording = false

    private let makePlayer: @MainActor (URL, Bool) -> any Player
    private let requestAudioAccess: @MainActor () async -> Bool
    private let makeRecorder: @MainActor (URL, [String: Any]) throws -> any Recorder
    private let temporaryDirectory: @MainActor () -> URL

    init(
        makePlayer: @escaping @MainActor (URL, Bool) -> any Player = { QueuePlayer(url: $0, loop: $1) },
        requestAudioAccess: @escaping @MainActor () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) },
        makeRecorder: @escaping @MainActor (URL, [String: Any]) throws -> any Recorder = { try FileRecorder(url: $0, settings: $1) },
        temporaryDirectory: @escaping @MainActor () -> URL = { FileManager.default.temporaryDirectory }
    ) {
        self.makePlayer = makePlayer
        self.requestAudioAccess = requestAudioAccess
        self.makeRecorder = makeRecorder
        self.temporaryDirectory = temporaryDirectory
    }

    func play(_ url: URL, loop: Bool) {
        stop()
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        let player = makePlayer(url, loop)
        self.player = player
        player.play()
    }

    func pause() {
        player?.pause()
    }

    func resume() {
        player?.play()
    }

    func stop() {
        player?.pause()
        player = nil
    }

    func seek(to time: CMTime) async {
        await player?.seek(to: time)
    }

    var status: [String: Any] {
        player?.status ?? ["playing": false, "seconds": 0.0, "length": 0.0]
    }

    func speak(_ text: String, language: String?) {
        let said = AVSpeechUtterance(string: text)
        if let language { said.voice = AVSpeechSynthesisVoice(language: language) }
        voice.speak(said)
    }

    func hush() { voice.stopSpeaking(at: .immediate) }

    func record() async throws {
        guard !startingRecording else { throw Capabilities.Failure("Recording is already starting") }
        try Task.checkCancellation()
        startingRecording = true
        defer { startingRecording = false }
        let allowed = await requestAudioAccess()
        try Task.checkCancellation()
        guard allowed else { throw Capabilities.Failure("The microphone is not allowed") }
        discardRecording()
        #if os(iOS)
        try AVAudioSession.sharedInstance().setCategory(.playAndRecord, options: .defaultToSpeaker)
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
        let file = temporaryDirectory().appending(path: "recording-\(UUID().uuidString).m4a")
        var started = false
        defer { if !started { try? FileManager.default.removeItem(at: file) } }
        let recorder = try makeRecorder(file, [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1])
        guard recorder.record() else { throw Capabilities.Failure("Could not record") }
        started = true
        self.recorder = recorder
    }

    func finish() -> URL? {
        defer { recorder = nil }
        recorder?.stop()
        return recorder?.url
    }

    private func discardRecording() {
        guard let existing = recorder else { return }
        recorder = nil
        existing.stop()
        try? FileManager.default.removeItem(at: existing.url)
    }
}

/// Small secrets by name, such as a session an app keeps between launches.
/// They stay on this device, and a page cannot read them: what the `keychain`
/// group keeps for pages is kept apart.
@MainActor
public enum Keychain {
    public static func set(_ name: String, _ value: String) throws { try set(name, value, for: .app) }
    public static func get(_ name: String) throws -> String? { try get(name, for: .app) }
    public static func delete(_ name: String) throws { try delete(name, for: .app) }

    /// Whose secrets, by the keychain service they are kept under.
    enum Keeper: String {
        case app = "instant-record-app"
        case page = "instant-record-capabilities"
    }

    struct Store {
        let add: ([CFString: Any]) -> OSStatus
        let update: ([CFString: Any], [CFString: Any]) -> OSStatus
        let copyMatching: ([CFString: Any]) -> (OSStatus, Data?)
        let delete: ([CFString: Any]) -> OSStatus

        static var system: Store {
            Store(
                add: { SecItemAdd($0 as CFDictionary, nil) },
                update: { SecItemUpdate($0 as CFDictionary, $1 as CFDictionary) },
                copyMatching: { query in
                    var found: CFTypeRef?
                    let status = SecItemCopyMatching(query as CFDictionary, &found)
                    return (status, found as? Data)
                },
                delete: { SecItemDelete($0 as CFDictionary) }
            )
        }
    }

    private static func query(_ name: String, _ keeper: Keeper) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: keeper.rawValue, kSecAttrAccount: name]
    }

    static func set(_ name: String, _ value: String, for keeper: Keeper, store: Store = .system) throws {
        let match = query(name, keeper)
        let attributes: [CFString: Any] = [
            kSecValueData: Data(value.utf8),
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = store.update(match, attributes)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw Capabilities.Failure("The keychain answered \(updateStatus)")
        }
        let item = match.merging(attributes) { _, new in new }
        let addStatus = store.add(item)
        if addStatus == errSecSuccess { return }
        if addStatus == errSecDuplicateItem {
            let retryStatus = store.update(match, attributes)
            guard retryStatus == errSecSuccess else {
                throw Capabilities.Failure("The keychain answered \(retryStatus)")
            }
            return
        }
        throw Capabilities.Failure("The keychain answered \(addStatus)")
    }

    static func get(_ name: String, for keeper: Keeper, store: Store = .system) throws -> String? {
        var item = query(name, keeper)
        item[kSecReturnData] = true
        item[kSecMatchLimit] = kSecMatchLimitOne
        let (status, data) = store.copyMatching(item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw Capabilities.Failure("The keychain answered \(status)")
        }
        return data.map { String(decoding: $0, as: UTF8.self) }
    }

    static func delete(_ name: String, for keeper: Keeper, store: Store = .system) throws {
        let status = store.delete(query(name, keeper))
        guard [errSecSuccess, errSecItemNotFound].contains(status) else {
            throw Capabilities.Failure("The keychain answered \(status)")
        }
    }
}

/// Where the device is, once. It keeps itself until it has an answer.
@MainActor
final class Locator: NSObject, @preconcurrency CLLocationManagerDelegate {
    @MainActor
    protocol Client: AnyObject {
        var authorizationStatus: CLAuthorizationStatus { get }
        func attach(_ delegate: CLLocationManagerDelegate?)
        func requestWhenInUseAuthorization()
        func requestLocation()
        func cancelLocation()
    }

    @MainActor
    private final class SystemClient: Client {
        private let manager = CLLocationManager()
        var authorizationStatus: CLAuthorizationStatus { manager.authorizationStatus }
        func attach(_ delegate: CLLocationManagerDelegate?) { manager.delegate = delegate }
        func requestWhenInUseAuthorization() { manager.requestWhenInUseAuthorization() }
        func requestLocation() { manager.requestLocation() }
        func cancelLocation() { manager.stopUpdatingLocation() }
    }

    private let client: any Client
    private var answer: CheckedContinuation<CLLocation, Error>?
    private var kept: Locator?
    private var requestedLocation = false

    init(client: (any Client)? = nil) {
        self.client = client ?? SystemClient()
        super.init()
    }

    func current() async throws -> CLLocation {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { answer in
                if Task.isCancelled {
                    answer.resume(throwing: CancellationError())
                    return
                }
                self.answer = answer
                kept = self
                client.attach(self)
                guard self.answer != nil else { return }
                if client.authorizationStatus == .notDetermined {
                    client.requestWhenInUseAuthorization()
                } else {
                    begin()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.end(.failure(CancellationError()))
            }
        }
    }

    private func begin() {
        guard answer != nil else { return }
        switch client.authorizationStatus {
        case .notDetermined: break
        case .denied, .restricted: end(.failure(Capabilities.Failure("Location is not allowed")))
        default:
            guard !requestedLocation else { return }
            requestedLocation = true
            client.requestLocation()
        }
    }

    private func cleanup() {
        requestedLocation = false
        client.cancelLocation()
        client.attach(nil)
        kept = nil
    }

    private func end(_ result: Result<CLLocation, Error>) {
        guard let pending = answer else { return }
        answer = nil
        cleanup()
        pending.resume(with: result)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { if answer != nil { begin() } }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations places: [CLLocation]) { if let last = places.last { end(.success(last)) } }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { end(.failure(error)) }
}
