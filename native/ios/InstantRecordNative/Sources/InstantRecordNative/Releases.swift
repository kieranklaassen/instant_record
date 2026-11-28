import CryptoKit
import Foundation
import WebKit

/// Newer versions of an app's pages, taken over the air: the Rails app
/// compiled to WebAssembly, which a web view may run, kept on the phone and
/// used with or without a network.
///
/// A release is a list of files with their digests, signed by a key the app
/// holds the public half of. Its files are fetched and checked one by one,
/// put in place whole, and tried in a web view nobody sees. Only one that
/// opened is used, and from the next page on. One that is broken is not
/// tried again, and one that could not be tried, with no network, is.
public actor Releases {
    public struct List: Codable, Equatable, Sendable {
        public let number: Int
        /// The least version of this package that can run it.
        public let requires: Int
        public let routes: [String]
        public let files: [String: String]
        /// How the release keeps records, and its schema. One that says what
        /// the app's library also says uses the phone's database, and any
        /// other keeps one of its own.
        public var database: String?
    }

    public enum Trouble: Error, Equatable { case signature, list, file(String), old, needsNewerApp, refused, unreachable, tooLarge, untried }

    /// What releases may ask of this package.
    public static let version = 1
    /// How records are kept in a database that a release shares.
    static let database = 1
    static let most = 200_000_000

    private let source: URL
    private let key: Curve25519.Signing.PublicKey
    private let folder: URL
    private let built: Int
    private let fetch: @Sendable (URL) async throws -> Data

    /// - source: where `release.json`, `release.sig` and `files/` are served.
    /// - key: the public key, as `instant_record:release_key` prints it.
    /// - built: the number of the release the app was built with. Only a
    ///   higher one is taken.
    public init?(source: URL, key: String, built: Int = 0, folder: URL = URL.applicationSupportDirectory.appending(path: "instant-record-releases")) {
        self.init(source: source, key: key, built: built, folder: folder) { url in
            // A copy kept on the way would hide what is new.
            let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: url.lastPathComponent == "release.json" ? .reloadIgnoringLocalAndRemoteCacheData : .useProtocolCachePolicy))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Trouble.unreachable }
            return data
        }
    }

    init?(source: URL, key: String, built: Int, folder: URL, fetch: @escaping @Sendable (URL) async throws -> Data) {
        guard let raw = Data(base64Encoded: key), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return nil }
        self.source = source
        self.key = key
        self.built = built
        self.folder = folder
        self.fetch = fetch
    }

    private var pointer: URL { folder.appending(path: "current") }
    private var refusals: URL { folder.appending(path: "refused") }
    private func place(_ number: Int) -> URL { folder.appending(path: String(number)) }

    private func number(_ name: String) -> Int? {
        (try? String(contentsOf: folder.appending(path: name), encoding: .utf8)).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// The release in use, if one is. One the app's own build has caught up
    /// with stays in use until its writes have been sent (`retire`).
    public func current() -> (folder: URL, list: List)? {
        guard let number = number("current"), let list = try? kept(number) else { return nil }
        return (place(number), list)
    }

    /// Whether the app's own library is as new as the release in use.
    public func caughtUp() -> Bool { (number("current") ?? .max) <= built }

    /// The one before, whose files a page still on show may ask for.
    func previous() -> URL? { number("previous").map(place) }

    /// The release to open with at launch. One that was never seen to open
    /// is given three launches, and then left for the one before.
    public func start() -> (folder: URL, list: List)? {
        guard let now = current() else { return nil }
        guard let tries = number("opening") else { return now }
        guard tries >= 3 else {
            try? Data(String(tries + 1).utf8).write(to: folder.appending(path: "opening"), options: .atomic)
            return now
        }
        refuse(now.list.number)
        return current()
    }

    /// The release was not opened with after all, which was not one of its tries.
    func left() {
        guard let tries = number("opening"), tries > 0 else { return }
        try? Data(String(tries - 1).utf8).write(to: folder.appending(path: "opening"), options: .atomic)
    }

    /// A page of the release in use was seen to open.
    public func opened() { try? FileManager.default.removeItem(at: folder.appending(path: "opening")) }

    /// Leave releases for the app's own library, once nothing waits in one.
    public func retire() {
        for name in ["current", "previous", "opening"] { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
        tidy(keeping: [])
    }

    /// Fetch what is newer, whole, and say where it is. It is not in use yet.
    public func take() async throws -> (folder: URL, list: List) {
        let file = try await fetch(source.appending(path: "release.json"))
        guard let signed = try? JSONDecoder().decode([String: String].self, from: file), let text = signed["list"].map({ Data($0.utf8) }),
              let raw = signed["signature"].flatMap({ Data(base64Encoded: $0) }), key.isValidSignature(raw, for: text) else { throw Trouble.signature }
        guard let list = try? JSONDecoder().decode(List.self, from: text), list.files["index.html"] != nil, list.files.allSatisfy({ Self.plain($0.key) && Self.digest($0.value) }) else { throw Trouble.list }
        guard list.number > max(built, current()?.list.number ?? 0) else { throw Trouble.old }
        guard list.requires <= Self.version else { throw Trouble.needsNewerApp }
        guard !refused().contains(list.number) else { throw Trouble.refused }

        // Fetched before, and not yet tried through.
        if let whole = try? kept(list.number), whole == list { return (place(list.number), list) }
        let staged = folder.appending(path: "\(list.number).part")
        try? FileManager.default.removeItem(at: staged)
        let before = current()
        var bytes = 0
        for (path, digest) in list.files.sorted(by: { $0.key < $1.key }) {
            // What the release in use has already is not fetched again.
            var data: Data?
            if let old = before?.list.files.first(where: { $0.value == digest })?.key, let folder = before?.folder { data = try? Data(contentsOf: folder.appending(path: old)) }
            let file: Data
            if let data { file = data } else { file = try await fetch(source.appending(path: "files").appending(path: digest)) }
            guard SHA256.hash(data: file).map({ String(format: "%02x", $0) }).joined() == digest else { throw Trouble.file(path) }
            bytes += file.count
            guard bytes <= Self.most else { throw Trouble.tooLarge }
            let target = staged.appending(path: path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.write(to: target)
        }
        try text.write(to: staged.appending(path: ".release.json"))
        try raw.write(to: staged.appending(path: ".release.sig"))
        try? FileManager.default.removeItem(at: place(list.number))
        try FileManager.default.moveItem(at: staged, to: place(list.number))
        return (place(list.number), list)
    }

    /// Use one that was tried and opened.
    public func use(_ number: Int, shares: Bool = false) throws {
        _ = try kept(number)
        if shares {
            let all = sharers().union([number]).sorted().map(String.init).joined(separator: "\n")
            try Data(all.utf8).write(to: folder.appending(path: "shares"), options: .atomic)
        }
        let before = self.number("current")
        if let before, before != number { try Data(String(before).utf8).write(to: folder.appending(path: "previous"), options: .atomic) }
        try Data("0".utf8).write(to: folder.appending(path: "opening"), options: .atomic)
        try Data(String(number).utf8).write(to: pointer, options: .atomic)
        tidy(keeping: [number, before ?? number])
    }

    /// Do not use one again, and go back to what there was.
    public func refuse(_ number: Int) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let all = refused().union([number]).sorted().map(String.init).joined(separator: "\n")
        try? Data(all.utf8).write(to: refusals, options: .atomic)
        if self.number("current") == number {
            opened()
            // One with a database of its own opens on an old one, or none. The
            // library has the records of one that shared.
            let all = sharers()
            if let before = self.number("previous"), before != number, all.contains(before) || !all.contains(number), (try? kept(before)) != nil {
                try? Data(String(before).utf8).write(to: pointer, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: pointer)
            }
            try? FileManager.default.removeItem(at: folder.appending(path: "previous"))
        }
        try? FileManager.default.removeItem(at: place(number))
    }

    private func refused() -> Set<Int> { numbers(refusals) }

    /// Those that used the phone's database, and have none of their own.
    func sharers() -> Set<Int> { numbers(folder.appending(path: "shares")) }

    private func numbers(_ file: URL) -> Set<Int> {
        Set(((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { Int($0) })
    }

    // The signature is checked each time: the files lie where a backup or a
    // jailbreak could reach.
    private func kept(_ number: Int) throws -> List {
        let text = try Data(contentsOf: place(number).appending(path: ".release.json"))
        let raw = try Data(contentsOf: place(number).appending(path: ".release.sig"))
        guard key.isValidSignature(raw, for: text) else { throw Trouble.signature }
        let list = try JSONDecoder().decode(List.self, from: text)
        guard list.number == number else { throw Trouble.list }
        return list
    }

    private func tidy(keeping numbers: [Int]) {
        for entry in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !numbers.map(String.init).contains(entry) && (Int(entry) != nil || entry.hasSuffix(".part")) {
            try? FileManager.default.removeItem(at: folder.appending(path: entry))
        }
    }

    static func plain(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.contains("\\") && !path.contains("\0")
            && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
    }

    private static func digest(_ text: String) -> Bool { text.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil }
}
