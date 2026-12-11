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

    private let run: (@escaping () -> Void) -> Void
    private let path: () -> String?
    private let open: (String) -> EnginePages?
    private let idle: TimeInterval
    private let most: TimeInterval
    /// Told on the engine's thread, with who asked for the lease.
    var wrote: ((AnyObject?) -> Void)?

    // On the engine's thread.
    private var pages: EnginePages?
    private var opened: (path: String, file: UInt64)?
    private var known: (path: String, file: UInt64, id: String)?
    private var generation = 0

    private let lock = NSCondition()
    private var id: String?
    private var token: String?
    private weak var holder: AnyObject?
    private var asked: [(ask: Ask, reply: Reply)] = []

    /// - run: runs a block on the engine's thread.
    /// - path: the database open now, on that thread.
    init(run: @escaping (@escaping () -> Void) -> Void, path: @escaping () -> String?, open: @escaping (String) -> EnginePages?, idle: TimeInterval = 3, most: TimeInterval = 15) {
        self.run = run
        self.path = path
        self.open = open
        let safeMost = most.isFinite && most > 0 ? most : 15
        self.idle = min(idle.isFinite && idle > 0 ? idle : 3, safeMost)
        self.most = safeMost
    }

    /// The database on loan now. A page that says another is not answered.
    var database: String? { lock.withLock { id } }

    /// Which database a page is to use.
    func open(_ reply: @escaping Reply) {
        run {
            guard self.ensure(), let id = self.database else { return reply(.busy) }
            reply(.json(["shared": true, "database": id]))
        }
    }

    /// Whether the engine can lend at all, on its thread.
    func able() -> Bool { ensure() }

    /// `wanted` says whether whoever asked is still there when its turn comes.
    func lease(_ database: String, for client: AnyObject? = nil, wanted: @escaping () -> Bool = { true }, _ reply: @escaping Reply) {
        run { [weak client] in
            guard wanted() else { return }
            guard self.ensure(), self.database == database else { return reply(.gone) }
            guard let pages = self.pages, let state = pages.begin() else { return reply(.busy) }
            let token = UUID().uuidString
            self.lock.withLock { (self.token, self.holder) = (token, client) }
            var lent = Answer.json(["token": token, "size": state.size, "count": state.count, "version": "\(state.version).\(self.generation)"])
            lent.token = token
            reply(lent)
            if self.serve(pages, state) { self.wrote?(client) }
        }
    }

    /// What the worker asks of its lease.
    func ask(_ token: String, _ ask: Ask, _ reply: @escaping Reply) {
        lock.lock()
        guard token == self.token else {
            lock.unlock()
            return reply(.refused)
        }
        asked.append((ask, reply))
        lock.signal()
        lock.unlock()
    }

    /// Whoever has the lease is gone. Another's is left alone.
    func revoke(from client: AnyObject) {
        lock.withLock {
            guard holder === client else { return }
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
        await withCheckedContinuation { done in run { done.resume(returning: self.ensure() && self.pages?.copy(to: path) == true) } }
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
        let last = Date() + most
        while true {
            lock.lock()
            let until = min(last, Date() + idle)
            while asked.isEmpty, token != nil, lock.wait(until: until) {}
            guard token != nil, !asked.isEmpty, Date() < last else {
                pages.rollback()
                finish()
                return false
            }
            let (ask, reply) = asked.removeFirst()
            lock.unlock()
            switch ask {
            case let .read(first, count):
                reply(Self.validRead(first: first, count: count) ? pages.read(first: first, count: count).map { Answer(status: 200, body: $0) } ?? .refused : .wrong)
            case let .commit(numbers, data, count):
                let expected = numbers.count.multipliedReportingOverflow(by: state.size)
                let whole = state.size > 0
                    && !numbers.isEmpty
                    && (1...Int(UInt32.max)).contains(count)
                    && numbers.count <= Int(UInt32.max)
                    && !expected.overflow
                    && data.count == expected.partialValue
                let done = whole && pages.commit(numbers, data, count: count)
                if !done { pages.rollback() } else { generation += 1 }
                let version = "\(state.version).\(generation)"
                lock.lock()
                finish()
                reply(done ? .json(["version": version]) : .refused)
                return done
            case .end:
                pages.rollback()
                lock.lock()
                finish()
                reply(Answer(status: 200))
                return false
            }
        }
    }

    // Holds the lock, and lets it go.
    private func finish() {
        token = nil
        holder = nil
        let left = asked
        asked = []
        lock.unlock()
        left.forEach { $0.reply(.refused) }
    }
}

/// The lender as a release's worker speaks to it: POST, at paths of the
/// device's scheme that only this app's own pages may use.
extension DatabaseLender {
    static let bridge = "/instant_record_database/"

    /// What a commit carries: the database's length in pages, how many are
    /// written, and for each its number and its bytes, in network order.
    static func pages(_ body: Data) -> (numbers: [UInt32], data: Data, count: Int)? {
        guard body.count >= 8 else { return nil }
        return body.withUnsafeBytes { raw -> (numbers: [UInt32], data: Data, count: Int)? in
            func word(_ at: Int) -> UInt32 { UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
            let count = Int(word(0)), written = Int(word(4))
            guard count > 0, written > 0, (body.count - 8) % written == 0 else { return nil }
            let step = (body.count - 8) / written
            guard step > 4 else { return nil }
            var numbers: [UInt32] = [], data = Data(capacity: written * (step - 4))
            numbers.reserveCapacity(written)
            for at in stride(from: 8, to: body.count, by: step) {
                let number = word(at)
                guard number >= 1, Int(number) <= count else { return nil }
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
    func answer(_ url: URL, body: Data, from client: AnyObject?, wanted: @escaping () -> Bool, _ reply: @escaping Reply) -> Bool {
        guard url.path.hasPrefix(Self.bridge) else { return false }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String { query.first { $0.name == name }?.value ?? "" }
        switch String(url.path.dropFirst(Self.bridge.count)) {
        case "open": open(reply)
        case "lease": lease(value("database"), for: client, wanted: wanted, reply)
        case "read":
            guard let first = Int(value("first")), let count = Int(value("count")),
                  Self.validRead(first: first, count: count) else { reply(.wrong); break }
            ask(value("token"), .read(first: first, count: count), reply)
        case "commit":
            // What cannot be read is no commit, and the lease is over.
            guard let said = Self.pages(body) else {
                ask(value("token"), .end) { _ in reply(.refused) }
                break
            }
            ask(value("token"), .commit(said.numbers, said.data, count: said.count), reply)
        case "end": ask(value("token"), .end, reply)
        default: return false
        }
        return true
    }
}
