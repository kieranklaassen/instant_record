#if DEBUG
import Foundation
import os

/// What is the same for the whole app while developing.
enum Development {
    private static let state = OSAllocatedUnfairLock(initialState: false)

    /// The developer is trying the app with no network (instant_record:dev:offline).
    static var offline: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

/// The app's Ruby on the developer's Mac, when it answers, and the compiled
/// library when it does not (bin/rails instant_record:dev). It is asked once,
/// as the app boots: the two have different databases, and what is on show
/// must not change under a person.
///
/// There is none of it in a release build.
public final class DevelopmentEngine: Engine, @unchecked Sendable {
    enum News: Equatable, Sendable {
        /// Files were saved: draw again, and say when that is on the screen.
        case redraw(Int)
        case offline(Bool)
        /// It went away. A redraw follows when it is back.
        case lost
    }

    /// Where it listens, and the key only this Mac's developer can read.
    struct Link: Equatable, Sendable {
        let url: String
        let key: String
    }

    enum Sent: Equatable, Sendable {
        case answered(Int, Data)
        /// Nothing was there to take it.
        case refused
        /// It was taken, or may have been, and no answer came.
        case lost
    }

    private struct Answer: Decodable {
        var ok: Bool?
        var out: String?
        var notice: String?
        var reads: String?
        var error: String?
        var offline: Bool?
        var call: String?
        var number: Int?
        var wants: String?
    }

    static let gone = "The development engine does not answer. Run bin/rails instant_record:dev again."
    static let marker = "dev.instantrecord.replica"
    static let maxExchanges = 64
    static let maxLinkFileBytes = 16 * 1024

    /// Who hears of saves. On a thread of its own.
    var heard: (News) -> Void {
        get { lock.withLock { onHeard } }
        set { lock.withLock { onHeard = newValue } }
    }

    let server: String
    private let library: Engine
    private let looks: Bool
    private let find: @Sendable (String) -> Link?
    let findForReconnect: @Sendable (String) async -> Link?
    private let post: @Sendable (Link, String, Data) -> Sent
    let urlSession: URLSession
    private let listens: Bool
    let reconnectDelay: UInt64
    private let maxExchanges: Int
    private let session = UUID().uuidString
    private let lock = NSLock()
    private let drawQueue = DispatchQueue(label: "instant-record.dev.drawn", qos: .utility)
    private var kept: Link?
    private var pendingDraw: (link: Link, number: Int)?
    private var drawing = false
    private var onHeard: (News) -> Void = { _ in }
    private var listener: Task<Void, Never>?
    private var listenGeneration: UInt64 = 0
    // On the engine's thread only.
    private var database = ""
    private var exchange: (String) -> String = { _ in Transport.offline }
    private var last = Answer()
    private var problem = ""

    /// `server` is where the gem's engine is mounted, such as
    /// http://localhost:3000/instant_record. Launch with `-dev NO` to use the
    /// library all the same.
    public convenience init(server: String, library: Engine) {
        let defaults = UserDefaults.standard
        self.init(server: server, library: library, looks: defaults.object(forKey: "dev") == nil || defaults.bool(forKey: "dev"))
    }

    init(server: String, library: Engine, looks: Bool,
         find: (@Sendable (String) -> Link?)? = nil,
         post: (@Sendable (Link, String, Data) -> Sent)? = nil,
         listens: Bool = true,
         reconnectDelay: UInt64 = 1_000_000_000,
         maxExchanges: Int = DevelopmentEngine.maxExchanges,
         session: URLSession = DevelopmentEngine.session) {
        self.server = server
        self.library = library
        self.looks = looks
        self.urlSession = session
        self.find = find ?? { DevelopmentEngine.find($0, session: session) }
        if let find {
            self.findForReconnect = { server in
                await DevelopmentEngine.findAgain(find: find, server: server)
            }
        } else {
            self.findForReconnect = { server in
                await DevelopmentEngine.findAgain(server: server, session: session)
            }
        }
        self.post = post ?? { DevelopmentEngine.post($0, $1, $2, session: session) }
        self.listens = listens
        self.reconnectDelay = reconnectDelay
        self.maxExchanges = max(1, maxExchanges)
    }

    deinit {
        replaceListener()
        lock.withLock {
            kept = nil
            pendingDraw = nil
            drawing = false
        }
    }

    var currentListener: Task<Void, Never>? {
        lock.withLock { listener }
    }

    @discardableResult
    func replaceListener(_ make: ((UInt64) -> Task<Void, Never>)? = nil) -> Task<Void, Never>? {
        let previous: Task<Void, Never>? = lock.withLock {
            listenGeneration &+= 1
            let old = listener
            listener = make?(listenGeneration)
            return old
        }
        previous?.cancel()
        return previous
    }

    private(set) var link: Link? {
        get { lock.withLock { kept } }
        set { lock.withLock { kept = newValue } }
    }

    func keep(_ found: Link, generation: UInt64) {
        lock.withLock {
            guard !Task.isCancelled, listenGeneration == generation else { return }
            kept = found
        }
    }

    /// Whether the Mac answers in the library's place.
    var developing: Bool { link != nil }

    public var syncs: Bool { true }

    public func boot(database: String) -> Bool {
        replaceListener()
        lock.withLock {
            kept = nil
            pendingDraw = nil
        }
        last = Answer()
        problem = ""
        if looks, Self.loopback(server), let found = find(server) {
            self.database = database
            if start(over: found) {
                link = found
                if listens { listen() }
                return true
            }
        }
        Development.offline = false
        if looks { NSLog("[instant_record] The compiled library draws this app: %@.", problem.isEmpty ? "no development engine answered for \(server)" : problem) }
        return library.boot(database: database)
    }

    public func open(database: String) -> Bool {
        guard developing else { return library.open(database: database) }
        guard ask("open", Self.replica(of: database)) != nil else { return false }
        self.database = database
        return true
    }

    public func call(_ entry: String, _ input: String) -> String? {
        guard developing else { return library.call(entry, input) }
        return ask(entry, input)?.out ?? nil
    }

    public func notice() -> String { developing ? last.notice ?? "" : library.notice() }
    public func error() -> String { developing ? problem : library.error() }

    /// The library's while it draws. The engine's database is on the Mac, so
    /// no release may be lent the phone's beside it.
    public func pages(of database: String) -> EnginePages? { developing ? nil : library.pages(of: database) }

    public func onExchange(_ answer: @escaping (String) -> String) {
        exchange = answer
        library.onExchange(answer)
    }

    /// A redraw is on the screen.
    func drew(_ number: Int) {
        guard number > 0 else { return }
        let shouldStart: Bool = lock.withLock {
            guard let current = kept else { return false }
            if let pending = pendingDraw, pending.link == current {
                pendingDraw = (current, max(pending.number, number))
            } else {
                pendingDraw = (current, number)
            }
            if drawing { return false }
            drawing = true
            return true
        }
        guard shouldStart else { return }
        let post = self.post
        drawQueue.async { [weak self] in
            while true {
                guard let next = self?.takePendingDraw() else { return }
                _ = post(next.link, "/drawn", Self.json(["redraw": next.number]))
            }
        }
    }

    private func takePendingDraw() -> (link: Link, number: Int)? {
        lock.withLock {
            guard let item = pendingDraw else {
                drawing = false
                return nil
            }
            pendingDraw = nil
            guard item.link == kept else {
                drawing = false
                return nil
            }
            return item
        }
    }

    private func start(over current: Link) -> Bool {
        problem = ""
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "This Mac"
        let name = Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "An app"
        guard case .answered(200, let data) = send(["session": session, "entry": "boot", "input": Self.replica(of: database), "label": "\(name) on \(device)"], over: current),
              let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return false }
        problem = answer.error ?? ""
        // Before anything is sent.
        if let offline = answer.offline { Development.offline = offline }
        // It has no database for this app, which no save puts right.
        if answer.reads == "none" { return false }
        // One that is there, and whose app does not load yet, is there.
        return answer.ok == true || !problem.isEmpty
    }

    private func send(_ body: [String: Any], to path: String = "/call", over link: Link) -> Sent {
        post(link, path, Self.json(body))
    }

    // One call, answered, or nil with `problem` saying why not. One that was
    // not run is asked again of an engine that was started again. One that
    // may have been run is, only if running it twice is running it once.
    private func ask(_ entry: String, _ input: String, over fixed: Link? = nil, again: Bool = true) -> Answer? {
        last = Answer()
        guard let current = fixed ?? link else { return nil }
        let body: [String: Any] = ["session": session, "entry": entry, "input": input]
        let decoder = JSONDecoder()
        var sent = send(body, over: current)
        var exchanges = 0
        while true {
            let began = exchanges > 0
            switch sent {
            case .answered(200, let data):
                guard let answer = try? decoder.decode(Answer.self, from: data) else {
                    problem = "The development engine could not be read."
                    return nil
                }
                // The app wants the network in the middle of the call.
                if let call = answer.call, let wants = answer.wants {
                    guard exchanges < maxExchanges else {
                        problem = "The development engine asked for too many network exchanges."
                        return nil
                    }
                    exchanges += 1
                    sent = send(["call": call, "number": answer.number ?? 0, "answer": exchange(wants)], to: "/answer", over: current)
                    continue
                }
                if answer.ok != true, answer.reads == "unknown" {
                    if !began || Self.repeatable(entry, input) { return restarted(entry, input, again) }
                    problem = Self.gone
                    return nil
                }
                last = answer
                problem = answer.error ?? ""
                return answer.ok == true ? answer : nil
            case .refused where !began, .answered(403, _) where !began:
                return restarted(entry, input, again)
            case .lost, .refused, .answered:
                if Self.repeatable(entry, input) { return restarted(entry, input, again) }
                problem = Self.gone
                return nil
            }
        }
    }

    private func restarted(_ entry: String, _ input: String, _ again: Bool) -> Answer? {
        guard again else {
            // Why it would not start, when it said.
            if problem.isEmpty { problem = Self.gone }
            return nil
        }
        let current: Link?
        if let found = find(server) {
            link = found
            current = found
        } else {
            current = link
        }
        guard let current, start(over: current) else {
            if problem.isEmpty { problem = Self.gone }
            return nil
        }
        return ask(entry, input, over: current, again: false)
    }

    /// Whether a call that may have run can be made again. A tap, a form and
    /// a notice's retry each write.
    static func repeatable(_ entry: String, _ input: String) -> Bool {
        switch entry {
        case "action": false
        case "request": input.hasPrefix("GET ") || input.hasPrefix("HEAD ")
        case "notices": ((try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any])?["action"] as? String == "list"
        // What the server sent is applied by its own version, and once.
        default: true
        }
    }
}
#endif
