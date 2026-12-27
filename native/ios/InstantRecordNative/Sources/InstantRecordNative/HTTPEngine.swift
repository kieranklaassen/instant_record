import Foundation

/// The app's screens, asked of a running Rails server: for development, so
/// that editing a screen's Ruby shows on the phone after a pull, with no
/// rebuild. The server runs the same screen classes and answers with the same
/// JSON as the compiled library (config.instant_record.native_dev). There is
/// no database on the phone in this mode and nothing to sync.
public final class HTTPEngine: Engine {
    private let server: String
    private let renderEndpoint: String?
    private let actionEndpoint: String?
    private let exchange: (String) -> String
    private let lock = NSLock()
    private var problem = ""

    /// `server` is where the gem's engine is mounted, such as
    /// http://localhost:3000/instant_record.
    public convenience init(server: String, transport: Transport = Transport()) {
        self.init(server: server, exchange: transport.exchange)
    }

    init(server: String, exchange: @escaping (String) -> String) {
        var trimmed = server.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        self.server = trimmed
        self.renderEndpoint = Self.validatedEndpoint(server: trimmed, entry: "render")
        self.actionEndpoint = Self.validatedEndpoint(server: trimmed, entry: "action")
        self.exchange = exchange
    }

    public var syncs: Bool { false }
    public func boot(database: String) -> Bool { true }
    public func open(database: String) -> Bool { true }
    public func notice() -> String { "" }
    public func error() -> String { lock.withLock { problem } }
    public func onExchange(_ answer: @escaping (String) -> String) {}

    public func call(_ entry: String, _ input: String) -> String? {
        // Nothing is kept on the phone in this mode: only screens and taps go to the server.
        let endpoint: String?
        switch entry {
        case "render": endpoint = renderEndpoint
        case "action": endpoint = actionEndpoint
        default: return ""
        }
        guard let endpoint else {
            lock.withLock { problem = "Invalid server address." }
            return nil
        }
        guard Self.firstLineCannotBeParsedAsHeader(input) else {
            lock.withLock { problem = "Invalid request body." }
            return nil
        }
        let reply = Reply(exchange("POST \(endpoint)\n\(input)"))
        // An action answers with no content, a render with the screen.
        if reply.ok {
            lock.withLock { problem = "" }
            return reply.body
        }
        let message: String
        if reply.status == 0 {
            message = "The server at \(server) did not answer."
        } else if reply.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            message = "The server at \(server) answered \(reply.status)."
        } else {
            message = reply.body
        }
        lock.withLock { problem = message }
        return nil
    }

    private static func validatedOrigin(for address: String) -> Origin? {
        guard HTTPHeader.isAddress(address),
              let components = URLComponents(string: address, encodingInvalidCharacters: false),
              components.percentEncodedUser == nil,
              components.percentEncodedPassword == nil,
              components.percentEncodedQuery == nil,
              components.percentEncodedFragment == nil,
              let url = URL(string: address, encodingInvalidCharacters: false)
        else { return nil }
        return Origin(url)
    }

    private static func validatedEndpoint(server: String, entry: String) -> String? {
        guard let serverOrigin = validatedOrigin(for: server) else { return nil }
        let endpoint = "\(server)/native/\(entry)"
        guard Origin.matches(validatedOrigin(for: endpoint), serverOrigin) else { return nil }
        return endpoint
    }

    private static func firstLineCannotBeParsedAsHeader(_ input: String) -> Bool {
        if Transport.isBodyOnlyPrefix(input[...]) { return true }
        let (firstLine, _) = Transport.splitLine(input[...])
        return firstLine.range(of: ": ") == nil
    }
}
