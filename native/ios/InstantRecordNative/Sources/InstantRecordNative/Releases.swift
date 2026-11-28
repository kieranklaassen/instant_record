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
/// opened is used, and from the next page on. What fails is not tried again.
public actor Releases {
    public struct List: Codable, Equatable, Sendable {
        public let number: Int
        /// The least version of this package that can run it.
        public let requires: Int
        public let routes: [String]
        public let files: [String: String]
    }

    public enum Trouble: Error, Equatable { case signature, list, file(String), old, needsNewerApp, refused, unreachable, tooLarge }

    /// What releases may ask of this package.
    public static let version = 1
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
            let (data, response) = try await URLSession.shared.data(from: url)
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

    /// The release in use, if one is, and it is newer than the app.
    public func current() -> (folder: URL, list: List)? {
        guard let number = (try? String(contentsOf: pointer, encoding: .utf8)).flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }), number > built,
              let list = try? kept(number) else { return nil }
        return (place(number), list)
    }

    /// Fetch what is newer, whole, and say where it is. It is not in use yet.
    public func take() async throws -> (folder: URL, list: List) {
        let text = try await fetch(source.appending(path: "release.json"))
        let signature = try await fetch(source.appending(path: "release.sig"))
        guard let raw = Data(base64Encoded: signature), key.isValidSignature(raw, for: text) else { throw Trouble.signature }
        guard let list = try? JSONDecoder().decode(List.self, from: text), list.files["index.html"] != nil, list.files.allSatisfy({ Self.plain($0.key) && Self.digest($0.value) }) else { throw Trouble.list }
        guard list.number > max(built, current()?.list.number ?? 0) else { throw Trouble.old }
        guard list.requires <= Self.version else { throw Trouble.needsNewerApp }
        guard !refused().contains(list.number) else { throw Trouble.refused }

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
    public func use(_ number: Int) throws {
        _ = try kept(number)
        try Data(String(number).utf8).write(to: pointer, options: .atomic)
        tidy(keeping: number)
    }

    /// Do not use one again, and go back to what there was.
    public func refuse(_ number: Int) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let all = refused().union([number]).sorted().map(String.init).joined(separator: "\n")
        try? Data(all.utf8).write(to: refusals, options: .atomic)
        if current()?.list.number == number { try? FileManager.default.removeItem(at: pointer) }
        try? FileManager.default.removeItem(at: place(number))
    }

    private func refused() -> Set<Int> {
        Set(((try? String(contentsOf: refusals, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { Int($0) })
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

    private func tidy(keeping number: Int) {
        for entry in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where entry != String(number) && (Int(entry) != nil || entry.hasSuffix(".part")) {
            try? FileManager.default.removeItem(at: folder.appending(path: entry))
        }
    }

    static func plain(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.contains("\\") && !path.contains("\0")
            && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
    }

    private static func digest(_ text: String) -> Bool { text.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil }
}
