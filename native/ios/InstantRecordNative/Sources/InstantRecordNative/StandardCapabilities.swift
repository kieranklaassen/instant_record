import AVFoundation
import CoreLocation
import LocalAuthentication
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
            try Task.checkCancellation()
            let time = CMTime(seconds: Self.seekSeconds(arguments["seconds"]), preferredTimescale: 600)
            await sound.seek(to: time)
            try Task.checkCancellation()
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
            let readRecordedAudio = self.readRecordedAudio
            add("audio.record") { _ in try await sound.record(); return [:] }
            add("audio.finish") { _ in
                guard let file = sound.finish() else {
                    try Task.checkCancellation()
                    throw Failure("Nothing is being recorded")
                }
                let data = try await Self.encodeRecordedAudio(at: file, readData: readRecordedAudio)
                return ["data": data, "type": "audio/mp4"]
            }
        }
    }

    static let maxSeekSeconds: Double = 365 * 86_400
    static let maxNotificationDelay: TimeInterval = 365 * 86_400

    nonisolated static func encodeRecordedAudio(
        at file: URL,
        readData: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) }
    ) async throws -> String {
        let slot = CancellationSlot()
        let generation = slot.begin()
        let encoded = try await withTaskCancellationHandler {
            let initiallyCancelled = Task.isCancelled
            let work = Task.detached(priority: .userInitiated) { () throws -> String in
                defer { try? FileManager.default.removeItem(at: file) }
                if initiallyCancelled { throw CancellationError() }
                try Task.checkCancellation()
                let data = try readData(file)
                try Task.checkCancellation()
                let encoded = data.base64EncodedString()
                try Task.checkCancellation()
                return encoded
            }
            slot.store({ work.cancel() }, for: generation)
            defer { _ = slot.finish(ifGeneration: generation) }
            return try await work.value
        } onCancel: {
            slot.cancel()
        }
        try Task.checkCancellation()
        return encoded
    }

    static func seekSeconds(_ raw: String?) -> Double {
        guard let value = Double(raw ?? ""), value.isFinite, value > 0 else { return 0 }
        return min(value, maxSeekSeconds)
    }

    static func notificationDelay(_ raw: String?) -> TimeInterval {
        guard let value = Double(raw ?? ""), value.isFinite else { return 1 }
        return min(max(1, value), maxNotificationDelay)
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
