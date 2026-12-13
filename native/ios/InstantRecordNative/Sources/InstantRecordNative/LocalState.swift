import Observation
import SwiftUI

/// The values a Ruby screen keeps in its view, by name: what a tap, a control
/// or a carousel writes and other elements read, with no call into Ruby.
/// Each has a box of its own, so that only what reads it is drawn again.
///
/// Thread-safe (`@unchecked Sendable`): `lock` serializes dictionary and value
/// mutations, while SwiftUI `@Observable` notifications for off-main writes are
/// marshaled onto `DispatchQueue.main.async` without blocking the caller.
final class LocalState: @unchecked Sendable {
    @Observable final class Box: @unchecked Sendable {
        @ObservationIgnored private let lock = NSLock()
        @ObservationIgnored private var storage: String

        var value: String {
            get {
                access(keyPath: \.value)
                return lock.withLock { storage }
            }
            set {
                if Thread.isMainThread {
                    withMutation(keyPath: \.value) {
                        lock.withLock { storage = newValue }
                    }
                } else {
                    let changed = lock.withLock { () -> Bool in
                        guard storage != newValue else { return false }
                        storage = newValue
                        return true
                    }
                    if changed {
                        DispatchQueue.main.async { [self] in
                            self.withMutation(keyPath: \.value) {}
                        }
                    }
                }
            }
        }

        /// Reads the latest value without registering SwiftUI observation tracking.
        var current: String { lock.withLock { storage } }

        /// Writes storage directly without firing observation notifications; returns whether storage changed.
        @discardableResult
        func store(_ newValue: String) -> Bool {
            lock.withLock {
                guard storage != newValue else { return false }
                storage = newValue
                return true
            }
        }

        func mutateOnMain<T>(_ body: () -> T) -> T {
            withMutation(keyPath: \.value, body)
        }

        func notifyMutationOnMain() {
            withMutation(keyPath: \.value) {}
        }

        init(_ value: String) {
            self.storage = value
        }
    }

    private let lock = NSLock()
    private var boxes: [String: Box] = [:]
    private var declared: [String: String] = [:]
    private var written: Set<String> = []

    func declares(_ name: String) -> Bool {
        lock.withLock { declared[name] != nil }
    }

    func hasValue(_ name: String) -> Bool {
        lock.withLock { declared[name] != nil || written.contains(name) }
    }

    func box(_ name: String) -> Box {
        lock.withLock { boxLocked(name) }
    }

    private func boxLocked(_ name: String) -> Box {
        if let box = boxes[name] { return box }
        let box = Box(declared[name] ?? "")
        boxes[name] = box
        return box
    }

    /// "name value" a line, as Screen#local_value writes them. A value that
    /// is another than it was last time is Ruby's word, and wins.
    func declare(_ text: String) {
        let now = Dictionary(Modified.parse(text).map { ($0.name, $0.value) }) { $1 }
        let updates: [(Box, String)] = lock.withLock {
            var pending: [(Box, String)] = []
            for (name, value) in now where declared[name] != value {
                pending.append((boxLocked(name), value))
            }
            declared = now
            return pending
        }
        for (box, value) in updates {
            box.value = value
        }
    }

    func write(_ value: String, to name: String) {
        let target = lock.withLock { () -> Box in
            written.insert(name)
            return boxLocked(name)
        }
        target.value = value
    }

    func currentValue(_ name: String) -> String {
        let result: (box: Box?, fallback: String) = lock.withLock {
            (boxes[name], declared[name] ?? "")
        }
        return result.box?.current ?? result.fallback
    }

    func store(_ value: String, to name: String) -> (box: Box, changed: Bool) {
        let target = lock.withLock { () -> Box in
            written.insert(name)
            return boxLocked(name)
        }
        let changed = target.store(value)
        return (target, changed)
    }

    /// What `perform` is told of them.
    var values: [String: String] {
        let targets: [(String, Box)] = lock.withLock {
            written.union(declared.keys).map { ($0, boxLocked($0)) }
        }
        return targets.reduce(into: [:]) { $0[$1.0] = $1.1.current }
    }
}

/// Every screen's, for as long as it is on show.
final class Locals: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [Route: LocalState] = [:]

    func of(_ route: Route) -> LocalState {
        lock.withLock {
            if let state = states[route] { return state }
            let state = LocalState()
            states[route] = state
            return state
        }
    }

    /// Most screens have none, and are given nothing.
    func declare(_ node: Node, on route: Route) {
        let text = node.prop("local")
        let target: LocalState? = lock.withLock {
            if !text.isEmpty {
                if let state = states[route] { return state }
                let state = LocalState()
                states[route] = state
                return state
            }
            return states[route]
        }
        target?.declare(text)
    }

    func values(_ route: Route) -> [String: String] {
        lock.withLock { states[route] }?.values ?? [:]
    }

    func declares(_ name: String, on route: Route) -> Bool {
        lock.withLock { states[route] }?.declares(name) ?? false
    }

    func hasValue(_ name: String, on route: Route) -> Bool {
        lock.withLock { states[route] }?.hasValue(name) ?? false
    }

    func forget(_ route: Route) {
        lock.withLock { states[route] = nil }
    }

    func forget(except routes: [Route]) {
        let keep = Set(routes)
        lock.withLock { states = states.filter { keep.contains($0.key) } }
    }
}

/// An action that writes a local: "local:set tab 2", "local:toggle open",
/// "local:step page 1 0 4".
enum LocalWrite: Equatable, Sendable {
    case set(String, String), toggle(String), step(String, Double, ClosedRange<Double>)

    init?(_ action: String) {
        guard action.hasPrefix("local:") else { return nil }
        let parts = action.dropFirst("local:".count).split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1, !parts[1].isEmpty else { return nil }
        switch parts[0] {
        case "set": self = .set(parts[1], parts.count > 2 ? parts[2] : "")
        case "toggle": self = .toggle(parts[1])
        case "step":
            let tokens = (parts.count > 2 ? parts[2] : "").split(separator: " ")
            let amounts = tokens.compactMap { Motion.number(String($0)) }
            guard tokens.count == 3, amounts.count == 3, amounts[1] <= amounts[2] else { return nil }
            self = .step(parts[1], amounts[0], amounts[1]...amounts[2])
        default: return nil
        }
    }

    var name: String {
        switch self {
        case .set(let name, _), .toggle(let name), .step(let name, _, _): name
        }
    }

    func after(_ now: String) -> String {
        switch self {
        case .set(_, let value): value
        case .toggle: now == "true" ? "false" : "true"
        case .step(_, let by, let range): ElementView.written(min(max((Motion.number(now) ?? range.lowerBound) + by, range.lowerBound), range.upperBound))
        }
    }
}

extension AppHost {
    /// What is typed under a name, or else the local by that name.
    func local(_ name: String, on route: Route) -> String {
        if Thread.isMainThread {
            return typed[route]?[name] ?? locals.of(route).box(name).value
        }
        return typedValue(name, on: route) ?? locals.of(route).box(name).current
    }

    /// What a control shows. One with an action is Ruby's, and shows what
    /// Ruby says once it has been performed.
    func held(_ node: Node, on route: Route, usual: String) -> String {
        let name = node.prop("name")
        if let typed = Thread.isMainThread ? typed[route]?[name] : typedValue(name, on: route) {
            return typed
        }
        guard node.action.isEmpty && locals.declares(name, on: route) else { return usual }
        let box = locals.of(route).box(name)
        return Thread.isMainThread ? box.value : box.current
    }

    /// What a control was set to: a local when it is one, and otherwise kept
    /// until the next action.
    func hold(_ value: String, _ node: Node, on route: Route) {
        let name = node.prop("name")
        if node.action.isEmpty, locals.declares(name, on: route) {
            write(value, to: name, on: route)
        } else if Thread.isMainThread {
            typed[route, default: [:]][name] = value
        } else {
            holdTypedOffMain(value, for: name, on: route)
        }
    }

    /// Writes a local, under the curve of what reads it.
    func write(_ value: String, to name: String, on route: Route, moving: Bool = true) {
        if Thread.isMainThread {
            let localState = locals.of(route)
            guard shouldWriteLocalOnMain(value, to: name, on: route, localState: localState) else { return }
            let animate = moving && !MainActor.assumeIsolated { Motion.reduced }
            withAnimation(animate ? .default : nil) {
                let box = localState.box(name)
                let token = box.mutateOnMain {
                    storeLocalAndTyped(value, to: name, on: route, localState: localState)
                }
                if let token {
                    flushTypedToMain(value, for: name, on: route, epoch: token.epoch, sequence: token.seq)
                }
            }
        } else {
            writeLocalOffMain(value, to: name, on: route)
        }
    }

    /// False when the action is none of these.
    func performLocal(_ action: String, on route: Route) -> Bool {
        guard action.hasPrefix("local:") else { return false }
        if let write = LocalWrite(action) { self.write(write.after(local(write.name, on: route)), to: write.name, on: route) }
        return true
    }
}

/// The elements that read or write a local.
struct LocalElementView: View {
    static let kinds: Set<String> = ["local-text", "carousel", "dots", "drag-order"]
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost

    private var name: String { node.prop("name") }

    var body: some View {
        switch node.kind {
        case "local-text": NodeView(node: node.as("text", saying: node.prop("before") + Self.said(node, host.local(name, on: route)) + node.prop("after")), route: route, host: host, styled: node.prop("with"))
        case "carousel": Carousel(node: node, route: route, host: host)
        case "dots": dots
        case "drag-order": DragOrder(node: node, route: route, host: host)
        default: EmptyView()
        }
    }

    nonisolated static func said(_ node: Node, _ value: String) -> String {
        switch node.prop("shows") {
        case "length": String(value.count)
        case "left": String((Int(node.prop("limit")) ?? 0) - value.count)
        default: value
        }
    }

    nonisolated static func dotsValue(page: Int, count: Int) -> String {
        let total = min(50, max(0, count))
        guard total > 0 else { return "0 of 0" }
        let current = min(max(page, 0), total - 1)
        return "\(current + 1) of \(total)"
    }

    private var count: Int { min(50, max(0, Int(node.prop("count")) ?? 0)) }
    private var page: Int { min(max(Int(host.local(name, on: route)) ?? 0, 0), max(count - 1, 0)) }
    private func go(_ to: Int) { if (0..<count).contains(to) { host.write(String(to), to: name, on: route) } }

    private var dots: some View {
        HStack(spacing: 8) {
            ForEach(0..<count, id: \.self) { dot in
                Circle().fill(dot == page ? AnyShapeStyle(.tint) : AnyShapeStyle(.gray.opacity(0.35))).frame(width: 8, height: 8)
                    .contentShape(Rectangle().inset(by: -8)).onTapGesture { go(dot) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(node.text)
        .accessibilityValue(Self.dotsValue(page: page, count: count))
        .accessibilityAdjustableAction { go(page + ($0 == .increment ? 1 : -1)) }
    }
}

extension Node {
    /// The same element as another kind, with no styles: whoever asks has them.
    func `as`(_ kind: String, saying text: String) -> Node {
        Node(kind: kind, id: id, text: text, action: "", params: [:], args: [:], props: props.filter { $0.key != "with" }, children: [])
    }
}

/// Pages a finger swipes between. The page on show is a local.
struct Carousel: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost

    struct Place: Equatable, Sendable { let page: Int?, keys: [String] }

    nonisolated static func page(_ was: Place, _ now: Place) -> Int? {
        guard let page = now.page, page == was.page, was.keys.indices.contains(page), !now.keys.isEmpty else { return now.page }
        return now.keys.firstIndex(of: was.keys[page]) ?? min(page, now.keys.count - 1)
    }

    nonisolated static func peek(_ raw: String) -> CGFloat {
        Motion.number(raw).map { CGFloat(max(0, $0)) } ?? 0
    }

    nonisolated static func height(_ raw: String) -> CGFloat? {
        Motion.number(raw).flatMap { $0 > 0 ? CGFloat($0) : nil }
    }

    var body: some View {
        let pages = node.keyed
        let name = node.prop("name")
        let peek = Self.peek(node.prop("peek"))
        ScrollView(.horizontal) {
            LazyHStack(spacing: 12) {
                ForEach(pages) { NodeView(node: $0.node, route: route, host: host).containerRelativeFrame(.horizontal) }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, peek, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .scrollPosition(id: Binding(
            get: { Int(host.local(name, on: route)).flatMap { pages.indices.contains($0) ? pages[$0].key : nil } },
            set: { key in if let page = pages.firstIndex(where: { $0.key == key }) { host.write(String(page), to: name, on: route, moving: false) } }))
        // The page on show stays when others come and go around it, unless
        // Ruby or a tap says otherwise at the same time.
        .onChange(of: Place(page: Int(host.local(name, on: route)), keys: pages.map(\.key))) { was, now in
            guard let page = Self.page(was, now), page != now.page else { return }
            host.write(String(page), to: name, on: route, moving: false)
        }
        .frame(height: Self.height(node.prop("height")))
    }
}
