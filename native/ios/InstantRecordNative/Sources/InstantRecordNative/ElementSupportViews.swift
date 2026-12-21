import AVKit
import SceneKit
import SwiftUI

/// A day with no time, as the calendar on the wall has it.
enum Day {
    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private let formatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter
        }()

        func date(_ text: String, zone: TimeZone) -> Date? {
            lock.withLock {
                if formatter.timeZone != zone { formatter.timeZone = zone }
                guard let parsed = formatter.date(from: text),
                      formatter.string(from: parsed) == text else { return nil }
                return parsed
            }
        }

        func written(_ date: Date, zone: TimeZone) -> String {
            lock.withLock {
                if formatter.timeZone != zone { formatter.timeZone = zone }
                return formatter.string(from: date)
            }
        }
    }

    private static let cache = Cache()

    static func date(_ text: String, zone: TimeZone = .current) -> Date? { cache.date(text, zone: zone) }
    static func written(_ date: Date, zone: TimeZone = .current) -> String { cache.written(date, zone: zone) }
}

struct SliderView: View {
    let label: String
    let range: ClosedRange<Double>
    let step: Double
    @Binding var number: Double
    @State private var moving: Double?

    nonisolated static func hasValidSpan(range: ClosedRange<Double>, step: Double) -> Bool {
        range.upperBound > range.lowerBound
            && (range.upperBound - range.lowerBound).isFinite
            && step.isFinite
            && step > 0
    }

    var body: some View {
        if Self.hasValidSpan(range: range, step: step) {
            Slider(value: Binding(get: { moving ?? number }, set: { moving = $0 }), in: range, step: step) { Text(label) } onEditingChanged: { began in
                if !began, let end = moving {
                    moving = nil
                    number = end
                }
            }
        }
    }
}

struct Film: View {
    let url: URL
    @State private var player: AVPlayer?
    var body: some View {
        VideoPlayer(player: player)
            .onAppear { if player == nil { player = AVPlayer(url: url) } }
            .onChange(of: url) { _, next in
                player?.pause()
                player = AVPlayer(url: next)
            }
            .onDisappear { player?.pause() }
    }
}

/// A 3D model that a finger turns: a USDZ, fetched once.
struct Model: View {
    let url: URL
    @State private var scene: SCNScene?
    @State private var failed = false

    var body: some View {
        Group {
            if let scene {
                SceneView(scene: scene, options: [.allowsCameraControl, .autoenablesDefaultLighting])
            } else if failed {
                Label("The model could not be loaded", systemImage: "cube.transparent")
            } else {
                ProgressView()
            }
        }
        .task(id: url) {
            scene = nil
            failed = false
            do {
                scene = try await Self.load(from: url)
            } catch { failed = !Task.isCancelled }
        }
    }

    private struct SceneTransfer: @unchecked Sendable {
        let scene: SCNScene
    }

    nonisolated static func load(
        from url: URL,
        session: URLSession = .shared,
        parse: @escaping @Sendable (URL) throws -> SCNScene = { try SCNScene(url: $0) }
    ) async throws -> sending SCNScene {
        try Task.checkCancellation()
        let (file, response) = try await session.download(from: url)
        do {
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        let work = Task.detached(priority: Task.currentPriority) { () throws -> SceneTransfer in
            var cleanup = file
            defer { try? FileManager.default.removeItem(at: cleanup) }
            try Task.checkCancellation()
            let named = file.deletingLastPathComponent()
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension("usdz")
            try FileManager.default.moveItem(at: file, to: named)
            cleanup = named
            try Task.checkCancellation()
            return SceneTransfer(scene: try parse(named))
        }
        return try await withTaskCancellationHandler {
            try await work.value.scene
        } onCancel: {
            work.cancel()
        }
    }
}

extension URL {
    /// Itself when it is the web's. A screen names no file of the phone's.
    var web: URL? {
        guard ["http", "https"].contains(scheme?.lowercased() ?? ""),
              let host, !host.isEmpty else { return nil }
        return self
    }

    /// Resolves a trimmed string (optionally against `base`) and accepts only http/https URLs.
    static func web(_ raw: String, relativeTo base: URL? = nil) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed, relativeTo: base)?.absoluteURL.web
    }
}

extension Color {
    init?(hex: String) {
        guard let value = HybridConfig.hex(hex) else { return nil }
        self.init(Theme.Shade(light: value, dark: value))
    }

    var hex: String {
        let parts = resolve(in: EnvironmentValues())
        let byte = { (part: Float) in part.isNaN ? 0 : Int((min(max(part, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(parts.red), byte(parts.green), byte(parts.blue))
    }
}
