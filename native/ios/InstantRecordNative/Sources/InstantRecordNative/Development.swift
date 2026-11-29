#if DEBUG
import Foundation

/// What is the same for the whole app while developing.
enum Development {
    private static let lock = NSLock()
    private static var isOffline = false

    /// The developer is trying the app with no network (instant_record:dev:offline).
    static var offline: Bool {
        get { lock.withLock { isOffline } }
        set { lock.withLock { isOffline = newValue } }
    }
}

/// The app's Ruby on the developer's Mac, when it answers, and the compiled
/// library when it does not (bin/rails instant_record:dev). It is asked once,
/// as the app boots: the two have different databases, and what is on show
/// must not change under a person.
///
/// There is none of it in a release build.
public final class DevelopmentEngine: Engine {
    enum News: Equatable {
        /// Files were saved: draw again, and say when that is on the screen.
        case redraw(Int)
        case offline(Bool)
        /// It went away. A redraw follows when it is back.
        case lost
    }

    /// Where it listens, and the key only this Mac's developer can read.
    struct Link: Equatable {
        let url: String
        let key: String
    }

    enum Sent {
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
    private static let marker = "dev.instantrecord.replica"

    /// Who hears of saves. On a thread of its own.
    var heard: (News) -> Void = { _ in }

    private let server: String
    private let library: Engine
    private let looks: Bool
    private let find: (String) -> Link?
    private let post: (Link, String, Data) -> Sent
    private let listens: Bool
    private let session = UUID().uuidString
    private let lock = NSLock()
    private var kept: Link?
    private var answering = true
    // On the engine's thread only.
    private var database = ""
    private var exchange: (String) -> String = { _ in Transport.offline }
    private var last = Answer()
    private var problem = ""
    private var listener: Task<Void, Never>?

    /// `server` is where the gem's engine is mounted, such as
    /// http://localhost:3000/instant_record. Launch with `-dev NO` to use the
    /// library all the same.
    public convenience init(server: String, library: Engine) {
        let defaults = UserDefaults.standard
        self.init(server: server, library: library, looks: defaults.object(forKey: "dev") == nil || defaults.bool(forKey: "dev"))
    }

    init(server: String, library: Engine, looks: Bool, find: @escaping (String) -> Link? = DevelopmentEngine.find,
         post: @escaping (Link, String, Data) -> Sent = DevelopmentEngine.post, listens: Bool = true) {
        self.server = server
        self.library = library
        self.looks = looks
        self.find = find
        self.post = post
        self.listens = listens
    }

    deinit { listener?.cancel() }

    private var link: Link? {
        get { lock.withLock { kept } }
        set { lock.withLock { kept = newValue } }
    }

    /// Whether the Mac answers in the library's place.
    var developing: Bool { link != nil }

    public var syncs: Bool { true }

    public func boot(database: String) -> Bool {
        if looks, Self.loopback(server), let found = find(server) {
            link = found
            self.database = database
            if start() {
                if listens { listen() }
                return true
            }
            link = nil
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
        guard let link, number > 0 else { return }
        let post = post
        DispatchQueue.global().async { _ = post(link, "/drawn", Self.json(["redraw": number])) }
    }

    private func start() -> Bool {
        problem = ""
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "This Mac"
        let name = Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "An app"
        guard case .answered(200, let data)? = send(["session": session, "entry": "boot", "input": Self.replica(of: database), "label": "\(name) on \(device)"]),
              let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return false }
        problem = answer.error ?? ""
        // Before anything is sent.
        if let offline = answer.offline { Development.offline = offline }
        // It has no database for this app, which no save puts right.
        if answer.reads == "none" { return false }
        // One that is there, and whose app does not load yet, is there.
        return answer.ok == true || !problem.isEmpty
    }

    private func send(_ body: [String: Any], to path: String = "/call") -> Sent? {
        link.map { post($0, path, Self.json(body)) }
    }

    // One call, answered, or nil with `problem` saying why not. One that was
    // not run is asked again of an engine that was started again. One that
    // may have been run is, only if running it twice is running it once.
    private func ask(_ entry: String, _ input: String, again: Bool = true) -> Answer? {
        last = Answer()
        let body: [String: Any] = ["session": session, "entry": entry, "input": input]
        guard var sent = send(body) else { return nil }
        var began = false
        // The app wants the network in the middle of the call.
        while case .answered(200, let data) = sent, let part = try? JSONDecoder().decode(Answer.self, from: data), let call = part.call, let wants = part.wants {
            guard let next = send(["call": call, "number": part.number ?? 0, "answer": exchange(wants)], to: "/answer") else { return nil }
            began = true
            sent = next
        }
        switch sent {
        case .answered(200, let data):
            guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else {
                problem = "The development engine could not be read."
                return nil
            }
            if answer.ok != true, answer.reads == "unknown" { return restarted(entry, input, again) }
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

    private func restarted(_ entry: String, _ input: String, _ again: Bool) -> Answer? {
        guard again else {
            // Why it would not start, when it said.
            if problem.isEmpty { problem = Self.gone }
            return nil
        }
        if let found = find(server) { link = found }
        guard start() else {
            if problem.isEmpty { problem = Self.gone }
            return nil
        }
        return ask(entry, input, again: false)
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
        listener = Task.detached { [weak self] in
            var was = true
            while !Task.isCancelled, let link = self?.link {
                await Self.follow(link) { news in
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
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                await self?.findAgain()
            }
        }
    }

    private func findAgain() async {
        let (find, server) = (find, server)
        // It waits, and tasks have few threads.
        let found = await withCheckedContinuation { done in DispatchQueue.global().async { done.resume(returning: find(server)) } }
        if let found { link = found }
    }

    private static func follow(_ link: Link, _ tell: (News) -> Void) async {
        guard let url = URL(string: link.url + "/events") else { return }
        var request = URLRequest(url: url)
        // It says something every few seconds.
        request.timeoutInterval = 20
        sign(&request, link)
        guard let (bytes, response) = try? await session.bytes(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else { return }
        do {
            for try await line in bytes.lines {
                if Task.isCancelled { return }
                if let news = news(line) { tell(news) }
            }
        } catch {}
    }

    static func news(_ line: String) -> News? {
        guard line.hasPrefix("data: "), let object = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(6).utf8))) as? [String: Any] else { return nil }
        switch object["type"] as? String {
        case "hello": return .offline(object["offline"] as? Bool ?? false)
        case "offline": return .offline(object["on"] as? Bool ?? false)
        case "redraw": return .redraw(object["number"] as? Int ?? 0)
        default: return nil
        }
    }

    // MARK: finding it

    /// A server of this Mac's own.
    static func loopback(_ address: String) -> Bool {
        ["localhost", "127.0.0.1", "[::1]", "::1"].contains(URL(string: address)?.host?.lowercased() ?? "")
    }

    /// The app's server says where the key is, and whoever runs a simulator
    /// can read it.
    static func find(_ server: String) -> Link? {
        #if os(iOS) && !targetEnvironment(simulator)
        return nil
        #else
        guard let url = URL(string: server + "/native/dev") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = json([:])
        // A Rails that has just been started loads at its first request.
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Instant-Record-Development")
        guard case .answered(200, let data) = send(request),
              let path = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["path"] as? String,
              let file = FileManager.default.contents(atPath: path),
              let object = (try? JSONSerialization.jsonObject(with: file)) as? [String: Any],
              let engine = object["url"] as? String, let key = object["key"] as? String, engine.hasPrefix("http://127.0.0.1:") else { return nil }
        return Link(url: engine, key: key)
        #endif
    }

    /// The name of the replica that stands for a database file. It is kept on
    /// the file itself, so that a file that is deleted takes it along. Where
    /// there is no file an empty one is made, which the library takes for a
    /// new database.
    static func replica(of database: String) -> String {
        let device = ProcessInfo.processInfo.environment["SIMULATOR_UDID"] ?? "mac"
        let files = FileManager.default
        if !files.fileExists(atPath: database) {
            try? files.createDirectory(atPath: (database as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            files.createFile(atPath: database, contents: nil)
        }
        var room = [UInt8](repeating: 0, count: 64)
        let size = getxattr(database, marker, &room, room.count, 0, 0)
        if size > 0, let name = UUID(uuidString: String(decoding: room[0..<size], as: UTF8.self)) { return "\(device)-\(name.uuidString)" }
        let name = UUID().uuidString
        _ = name.withCString { setxattr(database, marker, $0, strlen($0), 0, 0) }
        return "\(device)-\(name)"
    }

    /// The file that stands in a database's place has its name too.
    static func carry(from old: String, to new: String) {
        var room = [UInt8](repeating: 0, count: 64)
        let size = getxattr(old, marker, &room, room.count, 0, 0)
        if size > 0 { setxattr(new, marker, room, size, 0, 0) }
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
        guard let url = URL(string: link.url + path) else { return .refused }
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
        var sent = Sent.lost
        let done = DispatchSemaphore(value: 0)
        session.dataTask(with: request) { data, response, error in
            if let response = response as? HTTPURLResponse, let data {
                sent = .answered(response.statusCode, data)
            } else if (error as? URLError)?.code == .cannotConnectToHost {
                sent = .refused
            }
            done.signal()
        }.resume()
        done.wait()
        return sent
    }
}
#endif
