import AVFoundation
import Foundation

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
