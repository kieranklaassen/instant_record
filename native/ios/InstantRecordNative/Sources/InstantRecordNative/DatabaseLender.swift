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

    let run: (@escaping @Sendable () -> Void) -> Bool
    private let path: @Sendable () -> String?
    private let open: @Sendable (String) -> EnginePages?
    let idle: TimeInterval
    let most: TimeInterval
    private var wroteCallback: (@Sendable (ClientHandle?) -> Void)?
    /// Told on the engine's thread, with who asked for the lease.
    var wrote: (@Sendable (ClientHandle?) -> Void)? {
        get { lock.withLock { wroteCallback } }
        set { lock.withLock { wroteCallback = newValue } }
    }

    // On the engine's thread.
    var pages: EnginePages?
    private var opened: (path: String, file: UInt64)?
    private var known: (path: String, file: UInt64, id: String)?
    var generation = 0

    let lock = NSCondition()
    private var id: String?
    var token: String?
    var holder: ObjectIdentifier?
    var closed = false
    var asked: [(ask: Ask, reply: Reply)] = []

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

    var isClosed: Bool { lock.withLock { closed } }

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
    func ensure() -> Bool {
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

    func clearLeaseLocked() -> [(ask: Ask, reply: Reply)] {
        token = nil
        holder = nil
        let left = asked
        asked = []
        return left
    }
}
