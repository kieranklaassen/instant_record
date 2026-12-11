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

    enum Sent: Sendable {
        case answered(Int, Data)
        /// Nothing was there to take it.
        case refused
        /// It was taken, or may have been, and no answer came.
        case lost
    }

    private struct Event: Decodable {
        var type: String?
        var offline: Bool?
        var on: Bool?
        var number: Int?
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

    private static let replicaLock = NSLock()

    /// Who hears of saves. On a thread of its own.
    var heard: (News) -> Void {
        get { lock.withLock { onHeard } }
        set { lock.withLock { onHeard = newValue } }
    }

    private let server: String
    private let library: Engine
    private let looks: Bool
    private let find: @Sendable (String) -> Link?
    private let post: @Sendable (Link, String, Data) -> Sent
    private let listens: Bool
    private let reconnectDelay: UInt64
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

    init(server: String, library: Engine, looks: Bool, find: @escaping @Sendable (String) -> Link? = { DevelopmentEngine.find($0) },
         post: @escaping @Sendable (Link, String, Data) -> Sent = { DevelopmentEngine.post($0, $1, $2) }, listens: Bool = true,
         reconnectDelay: UInt64 = 1_000_000_000, maxExchanges: Int = DevelopmentEngine.maxExchanges) {
        self.server = server
        self.library = library
        self.looks = looks
        self.find = find
        self.post = post
        self.listens = listens
        self.reconnectDelay = reconnectDelay
        self.maxExchanges = max(1, maxExchanges)
    }

    deinit { replaceListener() }

    private func replaceListener(_ make: ((UInt64) -> Task<Void, Never>)? = nil) {
        let previous: Task<Void, Never>? = lock.withLock {
            listenGeneration &+= 1
            let old = listener
            listener = make?(listenGeneration)
            return old
        }
        previous?.cancel()
    }

    private var link: Link? {
        get { lock.withLock { kept } }
        set { lock.withLock { kept = newValue } }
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
        if looks, Self.loopback(server), let found = find(server) {
            self.database = database
            if start(over: found) {
                link = found
                if listens { listen() }
                return true
            }
        }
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
        drawQueue.async { [weak self] in
            self?.drainDraws()
        }
    }

    private func drainDraws() {
        while true {
            let next: (link: Link, number: Int)? = lock.withLock {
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
            guard let next else { return }
            _ = send(["redraw": next.number], to: "/drawn", over: next.link)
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

    // MARK: the connection kept open

    private func listen() {
        let delay = reconnectDelay
        replaceListener { [weak self] next in
            Task.detached { [weak self] in
                var was = true
                while !Task.isCancelled, let link = self?.link {
                    await Self.follow(link) { news in
                        if Task.isCancelled { return }
                        if !was {
                            was = true
                            self?.heard(.redraw(0))
                        }
                        self?.heard(news)
                    }
                    if Task.isCancelled { return }
                    if was {
                        was = false
                        self?.heard(.lost)
                    }
                    do {
                        try await Task.sleep(nanoseconds: delay)
                    } catch {
                        return
                    }
                    if Task.isCancelled { return }
                    await self?.findAgain(generation: next)
                }
            }
        }
    }

    private func findAgain(generation: UInt64) async {
        let (find, server) = (find, server)
        // It waits, and tasks have few threads.
        let found = await withCheckedContinuation { done in DispatchQueue.global().async { done.resume(returning: find(server)) } }
        guard let found else { return }
        lock.withLock {
            guard !Task.isCancelled, listenGeneration == generation else { return }
            kept = found
        }
    }

    private static func endpoint(_ base: String, _ path: String) -> URL? {
        var root = base
        while root.hasSuffix("/") { root.removeLast() }
        return URL(string: root + path)
    }

    private static func follow(_ link: Link, _ tell: (News) -> Void) async {
        guard let url = endpoint(link.url, "/events") else { return }
        var request = URLRequest(url: url)
        // It says something every few seconds.
        request.timeoutInterval = 20
        sign(&request, link)
        guard let (bytes, response) = try? await session.bytes(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else { return }
        if Task.isCancelled { return }
        do {
            for try await line in bytes.lines {
                if Task.isCancelled { return }
                if let news = news(line) { tell(news) }
            }
        } catch {}
    }

    static func news(_ line: String) -> News? {
        guard line.hasPrefix("data:") else { return nil }
        var payload = line.dropFirst(5)
        if payload.first == " " { payload = payload.dropFirst() }
        guard let event = try? JSONDecoder().decode(Event.self, from: Data(payload.utf8)) else { return nil }
        switch event.type {
        case "hello": return .offline(event.offline ?? false)
        case "offline": return .offline(event.on ?? false)
        case "redraw": return .redraw(event.number ?? 0)
        default: return nil
        }
    }

    // MARK: finding it

    /// A server of this Mac's own.
    static func loopback(_ address: String) -> Bool {
        guard let origin = URL(string: address).flatMap(Origin.init) else { return false }
        return ["localhost", "127.0.0.1", "[::1]", "::1"].contains(origin.host)
    }

    static func localEngine(_ address: String) -> Bool {
        guard let components = URLComponents(string: address),
              URL(string: address) != nil,
              components.scheme?.lowercased() == "http",
              components.host == "127.0.0.1",
              let port = components.port, (1...65535).contains(port),
              components.user == nil,
              components.password == nil,
              components.path.isEmpty,
              components.query == nil,
              components.fragment == nil else { return false }
        return true
    }

    static func readLink(at path: String) -> Link? {
        guard !path.isEmpty else { return nil }
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0,
              info.st_size <= Int64(maxLinkFileBytes) else { return nil }
        var data = Data()
        data.reserveCapacity(Int(info.st_size))
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let toRead = min(buffer.count, maxLinkFileBytes - data.count + 1)
            let n = buffer.withUnsafeMutableBytes { ptr in
                Darwin.read(fd, ptr.baseAddress, toRead)
            }
            if n > 0 {
                data.append(contentsOf: buffer[0..<n])
                if data.count > maxLinkFileBytes { return nil }
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let engine = object["url"] as? String,
              let key = object["key"] as? String,
              !key.isEmpty,
              localEngine(engine) else { return nil }
        return Link(url: engine, key: key)
    }

    /// The app's server says where the key is, and whoever runs a simulator
    /// can read it.
    static func find(_ server: String) -> Link? {
        #if os(iOS) && !targetEnvironment(simulator)
        return nil
        #else
        guard let url = endpoint(server, "/native/dev") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = json([:])
        // A Rails that has just been started loads at its first request.
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Instant-Record-Development")
        guard case .answered(200, let data) = send(request),
              let path = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["path"] as? String else { return nil }
        return readLink(at: path)
        #endif
    }

    private static func readMarker(_ read: (UnsafeMutablePointer<UInt8>, Int) -> Int) -> UUID? {
        var room = [UInt8](repeating: 0, count: 64)
        let size = read(&room, room.count)
        guard size > 0 else { return nil }
        return UUID(uuidString: String(decoding: room[0..<size], as: UTF8.self))
    }

    private static func readMarker(at path: String) -> UUID? {
        readMarker { getxattr(path, marker, $0, $1, 0, 0) }
    }

    private static func readMarker(fd: Int32) -> UUID? {
        readMarker { fgetxattr(fd, marker, $0, $1, 0, 0) }
    }

    /// The name of the replica that stands for a database file. It is kept on
    /// the file itself, so that a file that is deleted takes it along. Where
    /// there is no file an empty one is made, which the library takes for a
    /// new database.
    static func replica(of database: String) -> String {
        let simulator = ProcessInfo.processInfo.environment["SIMULATOR_UDID"]
        let device = (simulator?.isEmpty == false ? simulator : nil) ?? "mac"
        return replicaLock.withLock {
            if let uuid = readMarker(at: database) {
                return "\(device)-\(uuid.uuidString)"
            }
            let parent = (database as NSString).deletingLastPathComponent
            if !parent.isEmpty {
                do {
                    try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
                } catch {
                    NSLog("[instant_record] Could not create replica directory %@: %@", parent, error.localizedDescription)
                }
            }
            let fd = Darwin.open(database, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
            guard fd >= 0 else {
                let code = errno
                NSLog("[instant_record] Could not open database for replica marker %@: %@", database, String(cString: strerror(code)))
                return "\(device)-\(UUID().uuidString)"
            }
            defer { Darwin.close(fd) }
            if let uuid = readMarker(fd: fd) {
                return "\(device)-\(uuid.uuidString)"
            }
            let name = UUID().uuidString
            let written = name.withCString { fsetxattr(fd, marker, $0, strlen($0), 0, 0) }
            if written != 0 {
                let code = errno
                NSLog("[instant_record] Could not persist replica marker on %@: %@", database, String(cString: strerror(code)))
            }
            return "\(device)-\(name)"
        }
    }

    /// The file that stands in a database's place has its name too.
    static func carry(from old: String, to new: String) {
        replicaLock.withLock {
            guard let uuid = readMarker(at: old) else { return }
            let name = uuid.uuidString
            let written = name.withCString { setxattr(new, marker, $0, strlen($0), 0, 0) }
            if written != 0 {
                let code = errno
                NSLog("[instant_record] Could not carry replica marker from %@ to %@: %@", old, new, String(cString: strerror(code)))
            }
        }
    }

    // MARK: sending

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    private static func sign(_ request: inout URLRequest, _ link: Link) {
        request.setValue("1", forHTTPHeaderField: "X-Instant-Record-Development")
        request.setValue(link.key, forHTTPHeaderField: "X-Instant-Record-Key")
    }

    private static func json(_ object: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8) }

    static func post(_ link: Link, _ path: String, _ body: Data) -> Sent {
        guard let url = endpoint(link.url, path) else { return .refused }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        // A breakpoint in a screen may hold a call.
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        sign(&request, link)
        return send(request)
    }

    private static func send(_ request: URLRequest) -> Sent {
        let sent = OSAllocatedUnfairLock(initialState: Sent.lost)
        let done = DispatchSemaphore(value: 0)
        session.dataTask(with: request) { data, response, error in
            if let response = response as? HTTPURLResponse, let data {
                sent.withLock { $0 = .answered(response.statusCode, data) }
            } else if (error as? URLError)?.code == .cannotConnectToHost {
                sent.withLock { $0 = .refused }
            }
            done.signal()
        }.resume()
        done.wait()
        return sent.withLock { $0 }
    }
}
#endif
