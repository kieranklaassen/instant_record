#if DEBUG
import Foundation
import os

extension DevelopmentEngine {
    private final class NoDevRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private struct Event: Decodable {
        var type: String?
        var offline: Bool?
        var on: Bool?
        var number: Int?
    }

    static let maxEventLineBytes = 64 * 1024
    static let callTimeout: TimeInterval = 120
    static let drawnTimeout: TimeInterval = 5

    // MARK: the connection kept open

    func listen() {
        let delay = reconnectDelay
        let findAgain = findForReconnect
        let server = server
        let session = urlSession
        replaceListener { [weak self] next in
            Task.detached { [weak self] in
                var was = true
                while !Task.isCancelled, let link = self?.link {
                    await Self.follow(link, session: session) { news in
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
                    let found = await findAgain(server)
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

    static func endpoint(_ base: String, _ path: String) -> URL? {
        guard let parsedBase = Origin.validatedComponents(for: base),
              HTTPHeader.isAddress(path),
              path.hasPrefix("/"),
              !path.hasPrefix("//"),
              !path.contains("\\"),
              let pathComponents = URLComponents(string: path, encodingInvalidCharacters: false),
              pathComponents.scheme == nil,
              pathComponents.percentEncodedHost == nil,
              pathComponents.percentEncodedUser == nil,
              pathComponents.percentEncodedPassword == nil,
              pathComponents.rangeOfPort == nil,
              pathComponents.percentEncodedQuery == nil,
              pathComponents.percentEncodedFragment == nil,
              pathComponents.percentEncodedPath == path else { return nil }
        var root = base
        while root.hasSuffix("/") { root.removeLast() }
        guard let parsed = Origin.validatedComponents(for: root + path),
              parsed.origin == parsedBase.origin else { return nil }
        return parsed.url
    }

    static func follow(_ link: Link, session: URLSession = DevelopmentEngine.session, _ tell: (News) -> Void) async {
        guard !Task.isCancelled, let url = endpoint(link.url, "/events") else { return }
        var request = URLRequest(url: url)
        // It says something every few seconds.
        request.timeoutInterval = 20
        sign(&request, link)
        guard let (bytes, response) = try? await session.bytes(for: request) else { return }
        let task = bytes.task
        defer { task.cancel() }
        guard !Task.isCancelled, (response as? HTTPURLResponse)?.statusCode == 200 else { return }
        await withTaskCancellationHandler {
            do {
                var line: [UInt8] = []
                var skipLF = false
                for try await byte in bytes {
                    if Task.isCancelled { return }
                    if skipLF {
                        skipLF = false
                        if byte == 0x0A { continue }
                    }
                    if byte == 0x0D || byte == 0x0A {
                        skipLF = byte == 0x0D
                        if !line.isEmpty {
                            if let news = news(String(decoding: line, as: UTF8.self)) { tell(news) }
                            line.removeAll(keepingCapacity: true)
                        }
                        continue
                    }
                    if line.count >= maxEventLineBytes {
                        task.cancel()
                        return
                    }
                    line.append(byte)
                }
                if !Task.isCancelled, !line.isEmpty,
                   let news = news(String(decoding: line, as: UTF8.self)) {
                    tell(news)
                }
            } catch {}
        } onCancel: {
            task.cancel()
        }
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

    static func makeSession(configuration: URLSessionConfiguration = .ephemeral) -> URLSession {
        let copy = (configuration.copy() as? URLSessionConfiguration) ?? configuration
        copy.httpShouldSetCookies = false
        copy.httpCookieAcceptPolicy = .never
        copy.urlCredentialStorage = nil
        copy.waitsForConnectivity = false
        return URLSession(configuration: copy, delegate: NoDevRedirects(), delegateQueue: nil)
    }

    static let session: URLSession = makeSession()

    private static func sign(_ request: inout URLRequest, _ link: Link) {
        request.setValue("1", forHTTPHeaderField: "X-Instant-Record-Development")
        request.setValue(link.key, forHTTPHeaderField: "X-Instant-Record-Key")
    }

    static func json(_ object: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8) }

    static func post(_ link: Link, _ path: String, _ body: Data, session: URLSession = DevelopmentEngine.session) -> Sent {
        guard let url = endpoint(link.url, path) else { return .refused }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        // A breakpoint in a screen may hold /call or /answer, while /drawn is a heartbeat.
        request.timeoutInterval = path == "/drawn" ? drawnTimeout : callTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        sign(&request, link)
        return send(request, session: session)
    }

    static func send(_ request: URLRequest, session: URLSession = DevelopmentEngine.session) -> Sent {
        let sent = OSAllocatedUnfairLock(initialState: Sent.lost)
        let done = DispatchSemaphore(value: 0)
        session.dataTask(with: request) { data, response, error in
            if error == nil, let response = response as? HTTPURLResponse, let data {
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
