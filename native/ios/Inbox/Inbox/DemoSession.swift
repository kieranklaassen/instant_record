import Foundation
import InstantRecordNative

/// Who this phone is to the demo server: a visitor, by an id made once, which
/// is what keeps its Assistant chats to itself, and whoever is signed in, by
/// Rails' own session cookie. The Auth demo's screen changes the session
/// (`native:session.*`, demo/app/screens/auth_screen.rb).
///
/// A `URLSession` keeps cookies by itself, in a jar of its own, and would go
/// on sending those of someone who signed out. So every request is told to
/// leave cookies alone, and the one kept here is put where it belongs.
final class DemoSession: @unchecked Sendable {
    /// Sent by the demos that share a database, for `sync_scope :visitor_id`.
    let visitor: String
    /// Someone else is signed in from now on, or nobody is.
    var changed: (@MainActor () -> Void)?

    private let server: String
    private let token: (value: String, member: String)
    private let session: URLSession
    private let lock = NSLock()
    private var cookie: String
    private var secret: String { "session " + server }

    /// `token` is for `member`'s inbox and is sent with no one else's.
    /// `fresh` forgets who this phone was.
    @MainActor
    init(server: String, token: String, member: String, fresh: Bool, defaults: UserDefaults = .standard) {
        self.server = server
        self.token = (token, member)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        session = URLSession(configuration: configuration)
        let kept = fresh ? nil : defaults.string(forKey: "visitor")
        visitor = kept ?? UUID().uuidString.lowercased()
        if kept == nil { defaults.set(visitor, forKey: "visitor") }
        if fresh { try? Keychain.delete("session " + server) }
        cookie = (try? Keychain.get("session " + server)) ?? ""
    }

    /// What says who is asking, on every request of the app's. An inbox is
    /// asked for as a member and never with the session: the two together are
    /// someone else to the server, which would start that inbox over.
    func prepare(_ request: inout URLRequest) {
        request.httpShouldHandleCookies = false
        if let member = request.value(forHTTPHeaderField: "X-Instant-Record-Member") {
            if !token.value.isEmpty, member == token.member { request.setValue("Bearer " + token.value, forHTTPHeaderField: "Authorization") }
        } else {
            let cookie = lock.withLock { self.cookie }
            if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        }
    }

    @MainActor
    func add(to capabilities: Capabilities) {
        capabilities.add("session.show") { _ in try await self.ask("GET", "/auth/session").facts }
        capabilities.add("session.sign_in") { arguments in
            let answer = try await self.ask("POST", "/auth/session", ["person": arguments["person"] ?? ""])
            guard !answer.cookie.isEmpty else { throw Capabilities.Failure("The server kept no session.") }
            try self.keep(answer.cookie)
            return answer.facts
        }
        capabilities.add("session.sign_out") { _ in
            let answer = try await self.ask("POST", "/auth/session/sign_out", [:])
            try self.keep("")
            return answer.facts
        }
    }

    @MainActor
    private func keep(_ cookie: String) throws {
        if cookie.isEmpty { try Keychain.delete(secret) } else { try Keychain.set(secret, cookie) }
        lock.withLock { self.cookie = cookie }
        changed?()
    }

    /// The session as the server tells it, as the strings the screen keeps,
    /// and the cookie that came with it.
    @MainActor
    private func ask(_ method: String, _ path: String, _ body: [String: String]? = nil) async throws -> (facts: [String: Any], cookie: String) {
        guard let url = URL(string: server + path) else { throw Capabilities.Failure("\(server) is not an address.") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        prepare(&request)
        guard let (data, response) = try? await session.data(for: request), let response = response as? HTTPURLResponse else {
            throw Capabilities.Failure("The server is out of reach. Signing in and out needs it.")
        }
        guard response.statusCode == 200, let said = try? JSONDecoder().decode(Said.self, from: data) else {
            throw Capabilities.Failure("The server answered \(response.statusCode).")
        }
        let headers = response.allHeaderFields as? [String: String] ?? [:]
        let cookie = HTTPCookie.requestHeaderFields(with: HTTPCookie.cookies(withResponseHeaderFields: headers, for: url))["Cookie"] ?? ""
        return (said.facts, cookie)
    }

    /// What Auth::SessionsController answers.
    private struct Said: Decodable {
        struct Person: Decodable { let id: String, role: String }
        let person: Person?
        let signed_in_at: String?
        let notes_on_server: Int
        let notes_for_you: Int

        var facts: [String: Any] {
            ["person": person?.id ?? "", "role": person?.role ?? "", "since": signed_in_at ?? "",
             "notes_on_server": notes_on_server, "notes_for_you": notes_for_you]
        }
    }
}
