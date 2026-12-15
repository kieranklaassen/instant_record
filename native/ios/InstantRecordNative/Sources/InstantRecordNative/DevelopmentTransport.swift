#if DEBUG
import Foundation
import os

extension DevelopmentEngine {
    private struct Event: Decodable {
        var type: String?
        var offline: Bool?
        var on: Bool?
        var number: Int?
    }

    // MARK: the connection kept open

    func listen() {
        let delay = reconnectDelay
        let find = find
        let server = server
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
                    if Task.isCancelled || self == nil { return }
                    let found = await Self.findAgain(find: find, server: server)
                    if Task.isCancelled { return }
                    if let found {
                        self?.keep(found, generation: next)
                    }
                }
            }
        }
    }

    static func findAgain(find: @escaping @Sendable (String) -> Link?, server: String) async -> Link? {
        guard !Task.isCancelled else { return nil }
        let waiter = AppHost.OneShotWaiter<Link?>()
        // It waits, and tasks have few threads.
        DispatchQueue.global().async {
            guard !waiter.isCancelled else { return }
            waiter.resolve(find(server))
        }
        return await waiter.wait(cancellingWith: nil)
    }

    private func keep(_ found: Link, generation: UInt64) {
        lock.withLock {
            guard !Task.isCancelled, listenGeneration == generation else { return }
            kept = found
        }
    }

    static func endpoint(_ base: String, _ path: String) -> URL? {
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

    static func json(_ object: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8) }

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

    static func send(_ request: URLRequest) -> Sent {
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
