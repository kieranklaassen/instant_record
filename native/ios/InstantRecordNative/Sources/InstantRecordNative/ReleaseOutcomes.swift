import Foundation

/// How a release went, said to the app's own server if the app gives
/// `outcomes` an address. What is sent: the random install id, the channel, the
/// release's number, and one word for what happened and one for why. No cookie,
/// no sign-in, and no text of a page or of an error.
extension Releases {
    public enum Outcome: String, Codable, Sendable { case opened, refused, left }

    struct Note: Codable, Equatable, Sendable {
        let number: Int
        let outcome: Outcome
        let why: String
    }

    static let mostNotes = 20
    private var notesFile: URL { folder.appending(path: "outcomes.json") }
    private var toldFile: URL { folder.appending(path: "told.json") }

    private func notes(_ file: URL) -> [Note] { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Note].self, from: $0) } ?? [] }

    private func keep(_ notes: [Note], _ file: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(Array(notes.suffix(Self.mostNotes))).write(to: file, options: .atomic)
    }

    /// Keep it until it can be said. The same is said once.
    func note(_ number: Int, _ outcome: Outcome, _ why: String = "") {
        guard outcomes != nil else { return }
        let note = Note(number: number, outcome: outcome, why: why), waiting = notes(notesFile)
        guard !waiting.contains(note), !notes(toldFile).contains(note) else { return }
        keep(waiting + [note], notesFile)
    }

    /// A page of the release in use was seen to open.
    func wasSeen() {
        opened()
        if let number = number("current") { note(number, .opened) }
    }

    /// Say what waits to be said. What does not arrive is said another time.
    func tell(_ send: @Sendable (URLRequest) async -> Bool = Releases.send) async {
        guard let outcomes else { return }
        for note in notes(notesFile) {
            guard let request = report(note, to: outcomes), await send(request) else { return }
            keep(notes(toldFile) + [note], toldFile)
            keep(notes(notesFile).filter { $0 != note }, notesFile)
        }
    }

    private func report(_ note: Note, to address: URL) -> URLRequest? {
        var fields: [String: Any] = ["install": install(), "number": note.number, "outcome": note.outcome.rawValue, "why": note.why]
        fields["channel"] = channel
        guard let body = try? JSONSerialization.data(withJSONObject: fields) else { return nil }
        var request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.httpBody = body
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("instant-record", forHTTPHeaderField: "User-Agent")
        return request
    }

    // The id is for this server alone.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        // No one's language either.
        configuration.httpAdditionalHeaders = ["Accept-Language": "*"]
        return URLSession(configuration: configuration)
    }()

    /// A server that does not take them (4xx) is not asked again about one.
    @Sendable static func send(_ request: URLRequest) async -> Bool {
        guard let (_, response) = try? await session.data(for: request, delegate: NoRedirects()), let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        return status < 500 && ![408, 425, 429].contains(status)
    }
}
