import SwiftUI

struct AudioBar: View {
    struct Playback {
        enum Command: Sendable {
            case play(Capabilities, URL)
            case stop(Capabilities)
        }

        private(set) var playing = false
        private(set) var generation = 0

        @MainActor
        mutating func tap(url raw: String, server: URL?, capabilities: Capabilities?) -> (command: Command, generation: Int)? {
            generation += 1
            guard let capabilities else {
                playing = false
                return nil
            }
            if playing {
                playing = false
                return (.stop(capabilities), generation)
            }
            guard let url = URL.web(raw, relativeTo: server) else {
                playing = false
                return nil
            }
            playing = true
            return (.play(capabilities, url), generation)
        }

        mutating func finish(_ mine: Int, playing next: Bool) {
            if mine == generation { playing = next }
        }

        mutating func cancelPlay() {
            generation += 1
            playing = false
        }

        @MainActor
        static func run(_ command: Command) async -> Bool {
            switch command {
            case let .play(capabilities, url):
                do {
                    _ = try await capabilities.call("audio.play", ["url": url.absoluteString])
                    return true
                } catch {
                    return false
                }
            case let .stop(capabilities):
                _ = try? await capabilities.call("audio.stop", [:])
                return false
            }
        }
    }

    @MainActor
    final class Runner: ObservableObject {
        private enum ActiveCommand {
            case play
            case stop
        }

        @Published private(set) var playback = Playback()
        private let active = CancellationSlot()
        private var activeCommand: ActiveCommand?

        var playing: Bool { playback.playing }

        @discardableResult
        func tap(url raw: String, server: URL?, capabilities: Capabilities?) -> Task<Void, Never>? {
            guard let step = playback.tap(url: raw, server: server, capabilities: capabilities) else {
                activeCommand = nil
                active.cancel()
                return nil
            }
            let kind: ActiveCommand = switch step.command {
            case .play: .play
            case .stop: .stop
            }
            activeCommand = kind
            return active.start(cancelOnDeinit: kind == .play) { [weak self] slot in
                let next = await Playback.run(step.command)
                guard let self, self.active.isCurrent(slot), !Task.isCancelled else { return }
                self.activeCommand = nil
                self.playback.finish(step.generation, playing: next)
            }
        }

        func cancel() {
            guard activeCommand == .play else { return }
            activeCommand = nil
            active.cancel()
            playback.cancelPlay()
        }
    }

    let node: Node
    let host: AppHost
    @StateObject private var runner = Runner()

    var body: some View {
        Button {
            runner.tap(url: node.prop("url"), server: host.site?.server, capabilities: host.capabilities)
        } label: { Label(node.text, systemImage: runner.playing ? "stop.circle.fill" : "play.circle.fill").font(.title3) }
        .onDisappear { runner.cancel() }
    }
}

/// What a finger draws, as an SVG path.
struct Signature: View {
    struct Strokes: Equatable {
        var lines: [[CGPoint]] = []
        var drawing = false

        mutating func add(_ point: CGPoint) {
            guard point.x.isFinite, point.y.isFinite else { return }
            if !drawing || lines.isEmpty {
                lines.append([point])
                drawing = true
            } else {
                lines[lines.count - 1].append(point)
            }
        }

        mutating func end() {
            drawing = false
        }
    }

    let put: (String) -> Void
    @State private var strokes = Strokes()
    @GestureState private var activeDrag = false
    var body: some View {
        Canvas { context, _ in
            for line in strokes.lines {
                var path = Path()
                path.addLines(line)
                context.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
        }
        .background(.gray.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        .gesture(DragGesture(minimumDistance: 0)
            .updating($activeDrag) { _, state, _ in
                state = true
            }
            .onChanged { touch in
                strokes.add(touch.location)
            }
            .onEnded { _ in
                strokes.end()
                put(Self.svg(strokes.lines))
            })
        .onChange(of: activeDrag) { _, active in
            if !active { strokes.end() }
        }
        .accessibilityLabel("Signature")
    }

    nonisolated static func svg(_ lines: [[CGPoint]]) -> String {
        lines.compactMap { line in
            let finite = line.filter { $0.x.isFinite && $0.y.isFinite && abs($0.x) < 1e15 && abs($0.y) < 1e15 }
            guard !finite.isEmpty else { return nil }
            return finite.enumerated().map { "\($0 == 0 ? "M" : "L")\(Int($1.x)) \(Int($1.y))" }.joined(separator: " ")
        }.joined(separator: " ")
    }
}
