import Foundation

/// The pages of a database the engine has open, for another SQLite to read and
/// write (`ir_pages` in instant_record_native.h). Called on the engine's thread.
public protocol EnginePages: AnyObject {
    /// Begin a write transaction. Nil when there is another.
    func begin() -> (size: Int, count: Int, version: Int)?
    func read(first: Int, count: Int) -> Data?
    /// Write whole pages and end the transaction: all of them, or none.
    func commit(_ numbers: [UInt32], _ data: Data, count: Int) -> Bool
    func rollback()
    func copy(to path: String) -> Bool
    func close()
}

/// Lends the phone's database to a release's worker, one call into its WASM
/// module at a time. While it is lent the engine's thread waits here and does
/// what the worker asks, so nothing of the library's runs beside it. A lease
/// that is not used is taken back, and what it had written is not kept.
final class DatabaseLender: @unchecked Sendable {
    struct Answer: Equatable, Sendable {
        var status: Int
        var body = Data()
        /// Of the lease it gives.
        var token: String?
        static func json(_ fields: [String: Any]) -> Answer {
            Answer(status: 200, body: (try? JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)) ?? Data())
        }
        static let busy = Answer(status: 503), gone = Answer(status: 410), refused = Answer(status: 409), wrong = Answer(status: 400)
    }
    typealias Reply = @Sendable (Answer) -> Void
    enum Ask { case read(first: Int, count: Int), commit([UInt32], Data, count: Int), end }

    /// Carries a client's identity and weak reference across threads without
    /// retaining or deallocating `@MainActor` objects (such as `WKWebView`)
    /// off their owning thread.
    final class ClientHandle: @unchecked Sendable {
        let id: ObjectIdentifier
        private weak var object: AnyObject?

        init(_ client: AnyObject) {
            self.id = ObjectIdentifier(client)
            self.object = client
        }

        /// Dereferences the client weakly. Must only be called on the client's
        /// owning thread (e.g. the main thread for `WKWebView`).
        func resolve() -> AnyObject? { object }
    }

    /// Transfers ownership of engine-thread-only `EnginePages` back to the
    /// engine thread during `deinit`.
    private struct PagesBox: @unchecked Sendable {
        let pages: EnginePages
    }

    private let run: (@escaping @Sendable () -> Void) -> Bool
    private let path: @Sendable () -> String?
    private let open: @Sendable (String) -> EnginePages?
    private let idle: TimeInterval
    private let most: TimeInterval
    private var wroteCallback: (@Sendable (ClientHandle?) -> Void)?
    /// Told on the engine's thread, with who asked for the lease.
    var wrote: (@Sendable (ClientHandle?) -> Void)? {
        get { lock.withLock { wroteCallback } }
        set { lock.withLock { wroteCallback = newValue } }
    }

    // On the engine's thread.
    private var pages: EnginePages?
    private var opened: (path: String, file: UInt64)?
    private var known: (path: String, file: UInt64, id: String)?
    private var generation = 0

    private let lock = NSCondition()
    private var id: String?
    private var token: String?
    private var holder: ObjectIdentifier?
    private var closed = false
    private var asked: [(ask: Ask, reply: Reply)] = []

    /// - run: runs a block on the engine's thread, returning `false` if the thread has stopped.
    /// - path: the database open now, on that thread.
    init(run: @escaping (@escaping @Sendable () -> Void) -> Bool, path: @escaping @Sendable () -> String?, open: @escaping @Sendable (String) -> EnginePages?, idle: TimeInterval = 3, most: TimeInterval = 15) {
        self.run = run
        self.path = path
        self.open = open
        let safeMost = most.isFinite && most > 0 ? most : 15
        self.idle = min(idle.isFinite && idle > 0 ? idle : 3, safeMost)
        self.most = safeMost
    }

    deinit {
        let left: [(ask: Ask, reply: Reply)] = lock.withLock {
            closed = true
            id = nil
            let drained = clearLeaseLocked()
            lock.broadcast()
            return drained
        }
        if let openPages = pages {
            pages = nil
            opened = nil
            let run = self.run
            let box = PagesBox(pages: openPages)
            if !run({ box.pages.close() }) {
                box.pages.close()
            }
        }
        left.forEach { $0.reply(.refused) }
    }

    /// The database on loan now. A page that says another is not answered.
    var database: String? { lock.withLock { id } }

    private var isClosed: Bool { lock.withLock { closed } }

    /// Which database a page is to use.
    func open(_ reply: @escaping Reply) {
        let enqueued = run {
            guard !self.isClosed, self.ensure(), let id = self.database else { return reply(.busy) }
            reply(.json(["shared": true, "database": id]))
        }
        if !enqueued { reply(.busy) }
    }

    /// Whether the engine can lend at all, on its thread.
    func able() -> Bool { ensure() }

    /// `wanted` says whether whoever asked is still there when its turn comes.
    func lease(_ database: String, for client: ClientHandle? = nil, wanted: @escaping @Sendable () -> Bool = { true }, _ reply: @escaping Reply) {
        let enqueued = run {
            guard wanted() else { return }
            guard !self.isClosed else { return reply(.gone) }
            guard self.ensure(), self.database == database else { return reply(.gone) }
            guard let pages = self.pages, let state = pages.begin() else { return reply(.busy) }
            let token = UUID().uuidString
            let installed: Bool = self.lock.withLock {
                guard !self.closed else { return false }
                (self.token, self.holder) = (token, client?.id)
                return true
            }
            guard installed else {
                pages.rollback()
                return reply(.gone)
            }
            var lent = Answer.json(["token": token, "size": state.size, "count": state.count, "version": "\(state.version).\(self.generation)"])
            lent.token = token
            reply(lent)
            if self.serve(pages, state) { self.wrote?(client) }
        }
        if !enqueued, wanted() { reply(.gone) }
    }

    /// What the worker asks of its lease.
    func ask(_ token: String, _ ask: Ask, _ reply: @escaping Reply) {
        let accepted: Bool = lock.withLock {
            guard token == self.token else { return false }
            asked.append((ask, reply))
            lock.signal()
            return true
        }
        if !accepted { reply(.refused) }
    }

    /// Whoever has the lease is gone. Another's is left alone.
    func revoke(from client: AnyObject) {
        revoke(clientID: ObjectIdentifier(client))
    }

    func revoke(from client: ClientHandle) {
        revoke(clientID: client.id)
    }

    private func revoke(clientID: ObjectIdentifier) {
        lock.withLock {
            guard holder == clientID else { return }
            token = nil
            holder = nil
            lock.signal()
        }
    }

    func revoke(_ token: String?) {
        lock.withLock {
            guard token != nil, token == self.token else { return }
            self.token = nil
            holder = nil
            lock.signal()
        }
    }

    /// Permanently closes this lender and revokes any active lease so the engine
    /// thread finishes serving immediately and no in-flight lease can start after teardown.
    func close() {
        lock.withLock {
            closed = true
            guard token != nil else { return }
            token = nil
            holder = nil
            lock.signal()
        }
    }

    /// Another database is about to be opened in this one's place. On the
    /// engine's thread.
    func letGo() {
        pages?.close()
        pages = nil
        opened = nil
        lock.withLock { id = nil }
    }

    /// A copy, for a release to be tried on.
    func copy(to path: String) async -> Bool {
        await withCheckedContinuation { done in
            let enqueued = run {
                guard !self.isClosed else { return done.resume(returning: false) }
                done.resume(returning: self.ensure() && self.pages?.copy(to: path) == true)
            }
            if !enqueued { done.resume(returning: false) }
        }
    }

    private static func file(_ path: String) -> UInt64? {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.systemFileNumber] as? NSNumber)?.uint64Value
    }

    // The file open now, which may be another than at the last lease.
    private func ensure() -> Bool {
        guard let now = path(), let file = Self.file(now) else {
            letGo()
            return false
        }
        if pages != nil, let opened, opened == (now, file) { return true }
        letGo()
        guard let fresh = open(now) else { return false }
        pages = fresh
        // A connection counts others' changes from its own beginning, so what a
        // page has kept may be older than this one can tell.
        generation += 1
        opened = (now, file)
        // The library may have let go of a file and taken it up again.
        if known?.path != now || known?.file != file { known = (now, file, UUID().uuidString) }
        lock.withLock { id = known?.id }
        return true
    }

    // True when something was written. The lease is over when this returns.
    private func serve(_ pages: EnginePages, _ state: (size: Int, count: Int, version: Int)) -> Bool {
        enum Next {
            case work(Ask, Reply)
            case expired([(ask: Ask, reply: Reply)])
        }
        let last = ProcessInfo.processInfo.systemUptime + most
        while true {
            let next: Next = lock.withLock {
                let until = min(last, ProcessInfo.processInfo.systemUptime + idle)
                while asked.isEmpty, token != nil {
                    let remaining = until - ProcessInfo.processInfo.systemUptime
                    guard remaining > 0 else { break }
                    if !lock.wait(until: Date(timeIntervalSinceNow: remaining)),
                       ProcessInfo.processInfo.systemUptime >= until {
                        break
                    }
                }
                guard token != nil, !asked.isEmpty, ProcessInfo.processInfo.systemUptime < last else {
                    return .expired(clearLeaseLocked())
                }
                let item = asked.removeFirst()
                return .work(item.ask, item.reply)
            }
            switch next {
            case let .expired(left):
                pages.rollback()
                left.forEach { $0.reply(.refused) }
                return false
            case let .work(ask, reply):
                switch ask {
                case let .read(first, count):
                    reply(Self.validRead(first: first, count: count) ? pages.read(first: first, count: count).map { Answer(status: 200, body: $0) } ?? .refused : .wrong)
                case let .commit(numbers, data, count):
                    let whole = Self.validCommit(numbers: numbers, data: data, count: count, pageSize: state.size)
                    let done = whole && pages.commit(numbers, data, count: count)
                    if !done { pages.rollback() } else { generation += 1 }
                    let version = "\(state.version).\(generation)"
                    let left = lock.withLock { clearLeaseLocked() }
                    reply(done ? .json(["version": version]) : .refused)
                    left.forEach { $0.reply(.refused) }
                    return done
                case .end:
                    pages.rollback()
                    let left = lock.withLock { clearLeaseLocked() }
                    reply(Answer(status: 200))
                    left.forEach { $0.reply(.refused) }
                    return false
                }
            }
        }
    }

    private func clearLeaseLocked() -> [(ask: Ask, reply: Reply)] {
        token = nil
        holder = nil
        let left = asked
        asked = []
        return left
    }

    private static func validCommit(numbers: [UInt32], data: Data, count: Int, pageSize: Int) -> Bool {
        guard pageSize > 0,
              (1...Int(UInt32.max)).contains(count),
              !numbers.isEmpty,
              numbers.count <= count else { return false }
        let expected = numbers.count.multipliedReportingOverflow(by: pageSize)
        guard !expected.overflow, data.count == expected.partialValue else { return false }
        var seen = Set<UInt32>(minimumCapacity: numbers.count)
        for number in numbers {
            guard number >= 1, Int(number) <= count, seen.insert(number).inserted else { return false }
        }
        return true
    }
}

/// The lender as a release's worker speaks to it: POST, at paths of the
/// device's scheme that only this app's own pages may use.
extension DatabaseLender {
    static let bridge = "/instant_record_database/"

    /// The literal route segment after `bridge`, rejecting percent-encoded
    /// bridge prefixes and preserving trailing slashes or encoded route names.
    static func route(for url: URL) -> Substring? {
        guard let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              path.hasPrefix(bridge) else { return nil }
        return path.dropFirst(bridge.count)
    }

    /// What a commit carries: the database's length in pages, how many are
    /// written, and for each its number and its bytes, in network order.
    static func pages(_ body: Data) -> (numbers: [UInt32], data: Data, count: Int)? {
        guard body.count >= 8 else { return nil }
        return body.withUnsafeBytes { raw -> (numbers: [UInt32], data: Data, count: Int)? in
            func word(_ at: Int) -> UInt32 { UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
            guard let count = Int(exactly: word(0)), let written = Int(exactly: word(4)),
                  count > 0, written > 0, written <= count, (body.count - 8) % written == 0 else { return nil }
            let step = (body.count - 8) / written
            guard step > 4 else { return nil }
            let expectedBytes = written.multipliedReportingOverflow(by: step - 4)
            guard !expectedBytes.overflow else { return nil }
            var numbers: [UInt32] = []
            var seen = Set<UInt32>(minimumCapacity: written)
            var data = Data(capacity: expectedBytes.partialValue)
            numbers.reserveCapacity(written)
            for at in stride(from: 8, to: body.count, by: step) {
                let number = word(at)
                guard number >= 1, Int(number) <= count, seen.insert(number).inserted else { return nil }
                numbers.append(number)
                data.append(contentsOf: raw[(at + 4)..<(at + step)])
            }
            return (numbers, data, count)
        }
    }

    private static func validRead(first: Int, count: Int) -> Bool {
        (1...Int(UInt32.max)).contains(first) && (1...256).contains(count) && first <= Int(UInt32.max) - count + 1
    }

    /// False when it is nothing of the lender's.
    func answer(_ url: URL, body: Data, from client: ClientHandle?, wanted: @escaping @Sendable () -> Bool, _ reply: @escaping Reply) -> Bool {
        guard let route = Self.route(for: url) else { return false }
        if route == "open" {
            open(reply)
            return true
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func singleValue(_ name: String) -> String? {
            var found: String?
            for item in query where item.name == name {
                guard found == nil, let value = item.value, !value.isEmpty else { return nil }
                found = value
            }
            return found
        }
        switch route {
        case "lease":
            guard let database = singleValue("database") else { reply(.wrong); break }
            lease(database, for: client, wanted: wanted, reply)
        case "read":
            guard let firstText = singleValue("first"), let countText = singleValue("count"),
                  let first = Int(firstText), let count = Int(countText),
                  Self.validRead(first: first, count: count) else { reply(.wrong); break }
            guard let token = singleValue("token") else { reply(.refused); break }
            ask(token, .read(first: first, count: count), reply)
        case "commit":
            guard let token = singleValue("token") else { reply(.refused); break }
            // What cannot be read is no commit, and the lease is over.
            guard let said = Self.pages(body) else {
                ask(token, .end) { _ in reply(.refused) }
                break
            }
            ask(token, .commit(said.numbers, said.data, count: said.count), reply)
        case "end":
            guard let token = singleValue("token") else { reply(.refused); break }
            ask(token, .end, reply)
        default:
            return false
        }
        return true
    }
}
