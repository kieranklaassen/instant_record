import CoreImage.CIFilterBuiltins
import PhotosUI
import SwiftUI

/// Thread-safe single-slot cancellation handle whose `deinit` cancels any live
/// work without touching `@MainActor`-isolated state.
private final class CancellationSlot: @unchecked Sendable {
    private enum State {
        case idle
        case pending
        case active(@Sendable () -> Void, cancelOnDeinit: Bool)
    }

    private let lock = NSLock()
    private var generation = 0
    private var state: State = .idle

    deinit {
        let stop = lock.withLock { () -> (@Sendable () -> Void)? in
            let current = state
            generation += 1
            state = .idle
            if case let .active(stop, true) = current { return stop }
            return nil
        }
        stop?()
    }

    @discardableResult
    func begin() -> Int {
        let (previous, next) = lock.withLock { transitionLocked(to: .pending) }
        previous?()
        return next
    }

    @discardableResult
    func cancel() -> Bool {
        let (previous, hadWork) = lock.withLock { () -> ((@Sendable () -> Void)?, Bool) in
            let wasBusy: Bool
            if case .idle = state { wasBusy = false } else { wasBusy = true }
            let (old, _) = transitionLocked(to: .idle)
            return (old, wasBusy)
        }
        previous?()
        return hadWork
    }

    func store(_ stop: @escaping @Sendable () -> Void, for expected: Int, cancelOnDeinit: Bool = true) {
        let shouldCancel = lock.withLock { () -> Bool in
            guard generation == expected else { return true }
            guard case .pending = state else { return false }
            state = .active(stop, cancelOnDeinit: cancelOnDeinit)
            return false
        }
        if shouldCancel { stop() }
    }

    @discardableResult
    func finish(ifGeneration expected: Int) -> Bool {
        lock.withLock {
            guard generation == expected else { return false }
            if case .idle = state { return false }
            state = .idle
            return true
        }
    }

    func isCurrent(_ expected: Int) -> Bool {
        lock.withLock {
            guard generation == expected else { return false }
            if case .idle = state { return false }
            return true
        }
    }

    @MainActor
    func start(cancelOnDeinit: Bool = true, _ work: @escaping @MainActor (Int) async -> Void) -> Task<Void, Never> {
        let slot = begin()
        let task = Task { @MainActor [weak self] in
            defer { _ = self?.finish(ifGeneration: slot) }
            guard !Task.isCancelled else { return }
            await work(slot)
        }
        store({ task.cancel() }, for: slot, cancelOnDeinit: cancelOnDeinit)
        return task
    }

    private func transitionLocked(to nextState: State) -> ((@Sendable () -> Void)?, Int) {
        let old: (@Sendable () -> Void)?
        if case let .active(stop, _) = state { old = stop } else { old = nil }
        generation += 1
        state = nextState
        return (old, generation)
    }
}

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

    @MainActor
    final class Controller: ObservableObject {
        typealias Schedule = (_ delay: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> @Sendable () -> Void

        @Published private(set) var pending = Pending()
        private let schedule: Schedule
        private let active = CancellationSlot()
        private var visibleRows: Set<String> = []

        init(schedule: @escaping Schedule = Controller.mainQueueSchedule) {
            self.schedule = schedule
        }

        func displayed(given: [String]) -> [String] {
            pending.displayed(given: given)
        }

        @discardableResult
        func move(given: [String], from: IndexSet, to: Int) -> [String] {
            let slot = active.begin()
            let moved = pending.move(given: given, from: from, to: to)
            // Ruby's order is the one that counts, also when it said no.
            let stop = schedule(1) { [weak self] in
                guard let self, self.active.finish(ifGeneration: slot) else { return }
                self.pending.expire(moved.generation)
            }
            active.store(stop, for: slot)
            return moved.order
        }

        func rowAppeared(_ id: String) {
            visibleRows.insert(id)
        }

        func rowDisappeared(_ id: String) {
            guard visibleRows.remove(id) != nil else { return }
            if visibleRows.isEmpty {
                cancel()
            }
        }

        func sync(given: [String]? = nil) {
            if let given {
                visibleRows.formIntersection(given)
            }
            active.cancel()
            if !pending.order.isEmpty {
                pending.sync()
            }
        }

        func cancel() {
            sync()
        }

        nonisolated static func mainQueueSchedule(
            _ delay: TimeInterval,
            _ action: @escaping @MainActor @Sendable () -> Void
        ) -> @Sendable () -> Void {
            let task = Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                action()
            }
            return { task.cancel() }
        }
    }

    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @StateObject private var controller = Controller()

    var body: some View {
        let rows = Dictionary(node.children.map { ($0.id, $0) }) { first, _ in first }
        let given = node.children.map(\.id)
        ForEach(controller.displayed(given: given), id: \.self) { id in
            if let row = rows[id] {
                NodeView(node: row, route: route, host: host)
                    .onAppear { controller.rowAppeared(id) }
                    .onDisappear { controller.rowDisappeared(id) }
            }
        }
        .onMove { from, to in
            let order = controller.move(given: given, from: from, to: to)
            host.perform(node.action, args: node.args.merging(["order": order.joined(separator: ",")]) { _, new in new }, on: route)
        }
        .onChange(of: given) { _, next in controller.sync(given: next) }
    }
}

/// One photo, as a small JPEG in base64, which is what a value can hold. A
/// large file is sync_file's.
struct Photo: View {
    @MainActor
    final class Loader: ObservableObject {
        typealias Load = @MainActor () async throws -> Data?

        private let active = CancellationSlot()

        @discardableResult
        func select(_ load: Load?, put: @escaping @MainActor (String) -> Void) -> Task<Void, Never>? {
            guard let load else {
                active.cancel()
                return nil
            }
            return active.start { [weak self] slot in
                let data = try? await load()
                guard let self, self.active.isCurrent(slot), !Task.isCancelled else { return }
                guard let data, let small = Picture.small(data), self.active.isCurrent(slot), !Task.isCancelled else { return }
                put(small.base64EncodedString())
            }
        }

        @discardableResult
        func cancel() -> Bool {
            active.cancel()
        }
    }

    let label: String
    let put: (String) -> Void
    @State private var chosen: PhotosPickerItem?
    @StateObject private var loader = Loader()
    var body: some View {
        PhotosPicker(selection: $chosen, matching: .images) { Label(label, systemImage: "photo.on.rectangle") }
            .onChange(of: chosen) { _, item in
                loader.select(item.map { selected in { try await selected.loadTransferable(type: Data.self) } }, put: put)
            }
            .onDisappear {
                if loader.cancel() {
                    chosen = nil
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
