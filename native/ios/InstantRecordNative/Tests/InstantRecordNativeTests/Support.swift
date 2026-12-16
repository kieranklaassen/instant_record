import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#endif
@testable import InstantRecordNative

/// A clock the test turns by hand. It holds at most one planned block, as the
/// schedule plans one pass at a time.
final class ManualClock: Timekeeper {
    private(set) var planned: [TimeInterval] = []
    private var block: (() -> Void)?

    func after(_ seconds: TimeInterval, _ block: @escaping () -> Void) -> () -> Void {
        planned.append(seconds)
        self.block = block
        return { self.block = nil }
    }

    var waiting: Bool { block != nil }

    /// Let the planned time pass.
    func fire() {
        let due = block
        block = nil
        due?()
    }
}

/// A yes or no that one thread sets and another reads.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var on: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

final class ManualReachability: Reachability {
    private var reachable: () -> Void = {}
    func watch(_ reachable: @escaping () -> Void) { self.reachable = reachable }
    func comeBack() { reachable() }
}

/// Stands where the compiled app would be and keeps what it was asked, each
/// call as "entry screen name=value,... [action args [values]]". It syncs as
/// the library does: it asks the host for each answer from inside `sync`.
///
/// The engine's thread writes what a test's thread reads, so everything a
/// test looks at is kept behind one lock and read as a copy.
final class FakeEngine: Engine {
    private let lock = NSLock()
    private var kept: (calls: [String], answered: [String], push: String, rows: [String], lent: [String]) = ([], [], "", ["m2", "m1"], [])
    var calls: [String] {
        get { lock.withLock { kept.calls } }
        set { lock.withLock { kept.calls = newValue } }
    }
    /// What the host answered each request the library made during `sync`.
    var answered: [String] {
        get { lock.withLock { kept.answered } }
        set { lock.withLock { kept.answered = newValue } }
    }
    var push: String {
        get { lock.withLock { kept.push } }
        set { lock.withLock { kept.push = newValue } }
    }
    var rows: [String] {
        get { lock.withLock { kept.rows } }
        set { lock.withLock { kept.rows = newValue } }
    }
    /// The databases whose pages were asked for.
    var lent: [String] {
        get { lock.withLock { kept.lent } }
        set { lock.withLock { kept.lent = newValue } }
    }
    var noticeAfter: [String: String] = [:]
    var noticesCount = 0
    var noticesResponses: [String: String] = [:]
    /// What every page request is answered with.
    var pageBody = ""
    var raises: Set<String> = []
    var unreadable = false
    var bootstrapped = true
    var boots = true
    var syncs = true
    var nextReleaseMs: Int? = nil
    var shellFingerprint = ""
    var cursorValue = 7
    var identityValue = ""
    var onOpen: ((String) -> Bool)?
    /// Its pages of any database.
    var lends: EnginePages?
    private var last = ""
    private var endpoint = ""
    private var answer: (String) -> String = { _ in Transport.offline }

    func boot(database: String) -> Bool {
        note("boot " + database)
        return boots
    }

    func open(database: String) -> Bool {
        note("open " + database)
        if let onOpen { return onOpen(database) }
        guard !database.contains("locked") else { return false }
        rows = database.contains("billing") ? ["b1"] : ["m2", "m1"]
        return true
    }

    func pages(of database: String) -> EnginePages? {
        lock.withLock { kept.lent.append(database) }
        return lends
    }

    func call(_ entry: String, _ input: String) -> String? {
        last = entry
        switch entry {
        case "render", "action":
            let object = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] ?? [:]
            let screen = object["screen"] as? String ?? "?"
            var line = entry + " " + screen + " " + FakeEngine.flat(object["params"])
            if let action = object["action"] as? String {
                line += " " + action + " " + FakeEngine.flat(object["args"])
                if !FakeEngine.flat(object["values"]).isEmpty { line += " values " + FakeEngine.flat(object["values"]) }
            }
            note(line.trimmingCharacters(in: .whitespaces))
            if raises.contains(entry) { return nil }
            if entry == "action" {
                if let id = (object["args"] as? [String: String])?["id"] { lock.withLock { kept.rows.removeAll { $0 == id } } }
                push = "{\"mutations\":[\"" + (object["action"] as? String ?? "") + "\"]}"
                return ""
            }
            return unreadable ? "{\"kind\":" : FakeEngine.screen(screen, rows)
        case "sync_plan":
            note("sync_plan")
            if raises.contains(entry) { return nil }
            let fp = shellFingerprint.isEmpty ? "" : ",\"fingerprint\":\(FakeEngine.quoted(shellFingerprint))"
            return "{\"push\":\(FakeEngine.quoted(push)),\"bootstrap\":\(!bootstrapped)\(fp)}"
        case "cursor":
            let release = nextReleaseMs.map { " next_release_ms=\($0)" } ?? ""
            return "cursor=\(cursorValue) pending=\(push.isEmpty ? 0 : 1) bootstrap=\(bootstrapped ? "ready" : "needed") identity=\(identityValue) notices=\(noticesCount)\(release)"
        case "notices":
            let object = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] ?? [:]
            let action = object["action"] as? String ?? "list"
            let id = object["id"] as? String ?? ""
            note(id.isEmpty ? "notices \(action)" : "notices \(action) \(id)")
            if raises.contains(entry) { return nil }
            return noticesResponses[action] ?? "{\"ok\":true,\"notices\":[]}"
        case "sync":
            note("sync " + input)
            if raises.contains(entry) { return nil }
            if !push.isEmpty {
                let reply = ask("POST \(input)/mutations\n\(push)")
                if reply.hasPrefix("2") { push = "" } else { return "unchanged" }
            }
            let who = identityValue.isEmpty ? "" : "&identity=\(identityValue)"
            if ask(bootstrapped ? "GET \(input)/events?after=\(cursorValue)&window=0\(who)\n" : "GET \(input)/bootstrap\n").hasPrefix("2") { bootstrapped = true }
            return "changed"
        case "request" where !pageBody.isEmpty: return "200\n\n" + pageBody
        default:
            note(entry + " " + input)
            return raises.contains(entry) ? nil : ""
        }
    }

    func notice() -> String { noticeAfter[last] ?? "" }
    func error() -> String { "ArgumentError: No screen named nowhere" }
    func onExchange(_ answer: @escaping (String) -> String) { self.answer = answer }

    private func note(_ call: String) { lock.withLock { kept.calls.append(call) } }
    private func heard(_ answer: String) { lock.withLock { kept.answered.append(answer) } }

    private func ask(_ request: String) -> String {
        let reply = answer(request)
        heard(String(request.prefix { $0 != "\n" }) + " -> " + String(reply.prefix { $0 != "\n" }))
        return reply
    }

    private static func flat(_ value: Any?) -> String {
        ((value as? [String: String]) ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
    }

    private static func quoted(_ text: String) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: [text])) ?? Data(), as: UTF8.self).dropFirst().dropLast().description
    }

    private static func screen(_ name: String, _ rows: [String]) -> String {
        let items = rows.map { "{\"kind\":\"row\",\"id\":\"\($0)\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[]}" }
        return "{\"kind\":\"screen\",\"id\":\"\",\"text\":\"\(name)\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(items.joined(separator: ","))]}"
    }
}

func makeNode(
    _ kind: String,
    id: String = "",
    text: String = "",
    action: String = "",
    params: [String: String] = [:],
    args: [String: String] = [:],
    props: [String: String] = [:],
    children: [Node] = []
) -> Node {
    Node(kind: kind, id: id, text: text, action: action, params: params, args: args, props: props, children: children)
}

func makeHost(views: Screens = Screens(), engine: Engine = FakeEngine()) -> AppHost {
    AppHost(
        engine: engine,
        root: Route("mailbox", ["member": "maya", "inbox": "support"]),
        views: views,
        store: { _ in AppHost.Store(database: "", endpoint: "") },
        exchange: { _ in "200\n" },
        clock: ManualClock(),
        reachability: ManualReachability()
    )
}

#if os(macOS)
@MainActor
func hostInWindow<V: View>(
    _ view: V,
    width: CGFloat = 390,
    height: CGFloat = 600,
    fixedHeight: Bool = false
) -> (window: NSWindow, hosting: NSHostingView<AnyView>) {
    let sized = fixedHeight
        ? AnyView(view.frame(width: width, height: height))
        : AnyView(view.frame(width: width))
    let hosting = NSHostingView(rootView: sized)
    hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(
        contentRect: hosting.frame,
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    window.contentView = hosting
    hosting.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    hosting.layoutSubtreeIfNeeded()
    return (window, hosting)
}

@MainActor
func tearDownHostedWindow(_ window: NSWindow, hosting: NSHostingView<AnyView>) {
    hosting.rootView = AnyView(EmptyView())
    hosting.layoutSubtreeIfNeeded()
    window.contentView = nil
    window.isReleasedWhenClosed = false
    window.orderOut(nil)
    window.close()
}

@MainActor
func flushMainRunLoop(rounds: Int = 4) {
    for _ in 0..<rounds {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
}
#endif

@MainActor
func drainHost(_ host: AppHost) async {
    for _ in 0..<3 {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        host.thread.wait()
        host.network.sync(flags: .barrier) {}
    }
    host.thread.wait()
    await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
}

/// Deterministic continuation-based controller for `Opens.tellReplaced()` tests.
final class ReplaceAnnouncementGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [Int: CheckedContinuation<Void, Error>] = [:]
    private var nextID = 0
    private var parkedTotal = 0
    private var waitCallsTotal = 0
    private var cancelledTotal = 0
    private var announcedTotal = 0
    private var requestedDurationsStorage: [Duration] = []
    private var parkWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var announceWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []

    var waitCalls: Int { lock.withLock { waitCallsTotal } }
    var parkedCount: Int { lock.withLock { parkedTotal } }
    var cancelledCount: Int { lock.withLock { cancelledTotal } }
    var announcedCount: Int { lock.withLock { announcedTotal } }
    var requestedDurations: [Duration] { lock.withLock { requestedDurationsStorage } }

    @MainActor
    func install() {
        Opens.replaceAnnouncementWait = { [weak self] duration in
            guard let self else { return }
            try await self.park(duration: duration)
        }
        Opens.postReplaceAnnouncement = { [weak self] in
            self?.recordAnnouncement()
        }
    }

    @MainActor
    func reset() {
        Opens.resetReplaceAnnouncementHooks()
        let (pending, pendingPark, pendingAnnounce) = lock.withLock {
            () -> ([CheckedContinuation<Void, Error>], [CheckedContinuation<Void, Never>], [CheckedContinuation<Void, Never>]) in
            let p = Array(continuations.values)
            continuations.removeAll()
            let pw = parkWaiters.map(\.continuation)
            parkWaiters.removeAll()
            let aw = announceWaiters.map(\.continuation)
            announceWaiters.removeAll()
            return (p, pw, aw)
        }
        for continuation in pending { continuation.resume(throwing: CancellationError()) }
        for waiter in pendingPark { waiter.resume() }
        for waiter in pendingAnnounce { waiter.resume() }
    }

    private func park(duration: Duration) async throws {
        let id = lock.withLock { () -> Int in
            waitCallsTotal += 1
            requestedDurationsStorage.append(duration)
            nextID += 1
            return nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let (cancelledNow, readyWaiters) = lock.withLock { () -> (Bool, [CheckedContinuation<Void, Never>]) in
                    if Task.isCancelled {
                        return (true, [])
                    }
                    continuations[id] = continuation
                    parkedTotal += 1
                    let ready = parkWaiters.filter { parkedTotal >= $0.target }.map(\.continuation)
                    parkWaiters.removeAll { parkedTotal >= $0.target }
                    return (false, ready)
                }
                for waiter in readyWaiters { waiter.resume() }
                if cancelledNow {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let pending = lock.withLock { () -> CheckedContinuation<Void, Error>? in
                cancelledTotal += 1
                return continuations.removeValue(forKey: id)
            }
            pending?.resume(throwing: CancellationError())
        }
    }

    private func recordAnnouncement() {
        let readyWaiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            announcedTotal += 1
            let ready = announceWaiters.filter { announcedTotal >= $0.target }.map(\.continuation)
            announceWaiters.removeAll { announcedTotal >= $0.target }
            return ready
        }
        for waiter in readyWaiters { waiter.resume() }
    }

    func waitUntilParked(count: Int) async {
        await withCheckedContinuation { continuation in
            let alreadyReady = lock.withLock { () -> Bool in
                if parkedTotal >= count { return true }
                parkWaiters.append((target: count, continuation: continuation))
                return false
            }
            if alreadyReady { continuation.resume() }
        }
    }

    func releaseAndAwaitAnnouncement(target: Int) async {
        await withCheckedContinuation { continuation in
            let (alreadyReady, pending) = lock.withLock { () -> (Bool, [CheckedContinuation<Void, Error>]) in
                let all = Array(continuations.values)
                continuations.removeAll()
                if announcedTotal >= target {
                    return (true, all)
                }
                announceWaiters.append((target: target, continuation: continuation))
                return (false, all)
            }
            for parked in pending {
                parked.resume(returning: ())
            }
            if alreadyReady {
                continuation.resume()
            }
        }
    }

    @MainActor
    func drainMainActor() async {
        await Task { @MainActor in }.value
        await withCheckedContinuation { done in
            DispatchQueue.main.async { done.resume() }
        }
    }
}

@MainActor
final class ManualReadyClock {
    final class Entry: @unchecked Sendable {
        let delay: TimeInterval
        private let lock = NSLock()
        private var isCancelled = false
        private let action: @MainActor @Sendable () -> Void

        var cancelled: Bool { lock.withLock { isCancelled } }

        init(delay: TimeInterval, action: @escaping @MainActor @Sendable () -> Void) {
            self.delay = delay
            self.action = action
        }

        func cancel() {
            lock.withLock { isCancelled = true }
        }

        @MainActor
        func fireIfActive() {
            guard !cancelled else { return }
            action()
        }

        @MainActor
        func fireUnconditionally() {
            action()
        }
    }

    private(set) var entries: [Entry] = []

    func install(on host: AppHost) {
        host.scheduleReadyTimeout = { [weak self] delay, action in
            let entry = Entry(delay: delay, action: action)
            self?.entries.append(entry)
            return { entry.cancel() }
        }
    }
}
