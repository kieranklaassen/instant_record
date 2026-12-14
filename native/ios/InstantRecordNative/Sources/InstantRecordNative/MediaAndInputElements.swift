import CoreImage.CIFilterBuiltins
import PhotosUI
import SwiftUI

struct Days: View {
    let name: String
    let value: String
    let put: (String) -> Void
    var body: some View {
        #if os(iOS)
        MultiDatePicker(name, selection: Binding(
            get: { Set(value.split(separator: ",").compactMap { Day.date(String($0)) }.map { Calendar.current.dateComponents([.calendar, .era, .year, .month, .day], from: $0) }) },
            set: { put($0.compactMap { Calendar.current.date(from: $0) }.sorted().map { Day.written($0) }.joined(separator: ",")) }))
        #else
        Text(value)
        #endif
    }
}

/// Rows that a finger puts in another order. Ruby hears the ids as they are.
struct Reorder: View {
    struct Pending: Equatable {
        var order: [String] = []
        var generation = 0

        func displayed(given: [String]) -> [String] {
            guard !order.isEmpty, order.count == given.count, order.sorted() == given.sorted() else { return given }
            return order
        }

        mutating func move(given: [String], from: IndexSet, to: Int) -> (order: [String], generation: Int) {
            var now = displayed(given: given)
            now.move(fromOffsets: from, toOffset: to)
            order = now
            generation += 1
            return (now, generation)
        }

        mutating func expire(_ mine: Int) {
            if mine == generation { order = [] }
        }

        mutating func sync() {
            generation += 1
            order = []
        }
    }

    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @State private var pending = Pending()

    var body: some View {
        let rows = Dictionary(node.children.map { ($0.id, $0) }) { first, _ in first }
        let given = node.children.map(\.id)
        ForEach(pending.displayed(given: given), id: \.self) { id in
            if let row = rows[id] { NodeView(node: row, route: route, host: host) }
        }
        .onMove { from, to in
            let moved = pending.move(given: given, from: from, to: to)
            host.perform(node.action, args: node.args.merging(["order": moved.order.joined(separator: ",")]) { _, new in new }, on: route)
            // Ruby's order is the one that counts, also when it said no.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                pending.expire(moved.generation)
            }
        }
        .onChange(of: given) { pending.sync() }
    }
}

/// One photo, as a small JPEG in base64, which is what a value can hold. A
/// large file is sync_file's.
struct Photo: View {
    let label: String
    let put: (String) -> Void
    @State private var chosen: PhotosPickerItem?
    var body: some View {
        PhotosPicker(selection: $chosen, matching: .images) { Label(label, systemImage: "photo.on.rectangle") }
            .onChange(of: chosen) { _, item in
                Task {
                    guard let data = try? await item?.loadTransferable(type: Data.self), let small = Picture.small(data) else { return }
                    put(small.base64EncodedString())
                }
            }
    }
}

enum Picture {
    /// At most `side` points a side.
    static func small(_ data: Data, side: CGFloat = 1024) -> Data? {
        guard side.isFinite, side > 0 else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(file) ? out as Data : nil
    }
}

struct Code: View {
    @MainActor private static let context = CIContext()
    let text: String
    var body: some View {
        if let image = Self.image(text) { Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit() }
    }

    @MainActor
    static func image(_ text: String) -> CGImage? {
        guard !text.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        return filter.outputImage.flatMap { context.createCGImage($0, from: $0.extent) }
    }
}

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

    let node: Node
    let host: AppHost
    @State private var playback = Playback()

    var body: some View {
        Button {
            guard let step = playback.tap(url: node.prop("url"), server: host.site?.server, capabilities: host.capabilities) else { return }
            Task {
                let next = await Playback.run(step.command)
                playback.finish(step.generation, playing: next)
            }
        } label: { Label(node.text, systemImage: playback.playing ? "stop.circle.fill" : "play.circle.fill").font(.title3) }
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
