import CryptoKit
import Foundation

/// Staged releases, for an app that names its channel. The channel's list says
/// which releases are offered, to what share of the phones, and which are
/// recalled. A phone decides for itself, from a random id it made.
///
/// The list is signed, has a sequence a phone never goes back from, and is good
/// until a date. A server that answers with an old one, or with none, can hold
/// a phone where it is until that date, and then the release is left.
extension Releases {
    struct Stages: Codable, Equatable, Sendable {
        struct Entry: Codable, Equatable, Sendable {
            let number: Int
            let percent: Int
            let requires: Int
        }

        let kind: String
        let requires: Int
        let channel: String
        let sequence: Int
        let issued: Int
        let until: Int
        let releases: [Entry]
        let recalled: [Int]
    }

    static func named(_ channel: String) -> Bool { channel.range(of: "^[a-z0-9][a-z0-9-]{0,31}\\z", options: .regularExpression) != nil }

    static func sum(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// Whether this phone is among the first `percent` for a release. As
    /// Ruby's ReleaseStages.among? has it.
    static func among(_ install: String, _ number: Int, _ percent: Int) -> Bool {
        let first = SHA256.hash(data: Data("\(install):\(number)".utf8)).prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return Int(first % 100) < percent
    }

    /// A random id, made once. It is this copy of the app's alone: it is in no
    /// backup, and a reinstalled app has another.
    func install() -> String {
        var file = folder.appending(path: "install")
        if let kept = (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines), UUID(uuidString: kept) != nil { return kept }
        let made = UUID().uuidString.lowercased()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data(made.utf8).write(to: file, options: .atomic)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
        return made
    }

    private var stagesFile: URL { folder.appending(path: "stages-\(channel ?? "").json") }

    private func stages(in envelope: Data) -> Stages? {
        guard let signed = try? JSONDecoder().decode([String: String].self, from: envelope), let text = signed["list"].map({ Data($0.utf8) }),
              let raw = signed["signature"].flatMap({ Data(base64Encoded: $0) }), key.isValidSignature(raw, for: text),
              let list = try? JSONDecoder().decode(Stages.self, from: text), list.kind == "stages", list.channel == channel else { return nil }
        return list
    }

    /// The newest list this phone has seen. Its signature is checked each time.
    func seen() -> Stages? { (try? Data(contentsOf: stagesFile)).flatMap { stages(in: $0) } }

    /// A clock set back does not make an old list good again.
    private func time(_ list: Stages?) -> Int { max(Int(now().timeIntervalSince1970), list?.issued ?? 0) }

    /// The channel's list, if it is in date and no older than one seen before.
    func read() async throws -> Stages {
        guard let channel else { throw Trouble.list }
        let envelope = try await fetch(source.appending(path: "channels").appending(path: "\(channel).json"))
        guard let list = stages(in: envelope) else { throw Trouble.signature }
        let last = seen()
        guard list.requires <= Self.version else { throw Trouble.needsNewerApp }
        guard list.sequence >= last?.sequence ?? 0, list.until > time(last) else { throw Trouble.stale }
        // What it recalls is kept before the list is, and is not taken back by
        // a later list that leaves it out.
        remember(list.recalled)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try envelope.write(to: stagesFile, options: .atomic)
        return list
    }

    /// The signed list of the release to take, and its number if a channel
    /// named it.
    func offered() async throws -> (Data, Int?) {
        guard channel != nil else { return (try await fetch(source.appending(path: "release.json")), nil) }
        let list = try await read()
        let least = max(built, current()?.list.number ?? 0), left = refused()
        let newer = list.releases.filter { $0.number > least && !list.recalled.contains($0.number) }
        guard !newer.isEmpty else { throw Trouble.old }
        let able = newer.filter { $0.requires <= Self.version }
        guard !able.isEmpty else { throw Trouble.needsNewerApp }
        let whole = able.filter { !left.contains($0.number) }
        guard !whole.isEmpty else { throw Trouble.refused }
        let id = install()
        guard let entry = whole.filter({ Self.among(id, $0.number, $0.percent) }).max(by: { $0.number < $1.number }) else { throw Trouble.notYet }
        return (try await fetch(source.appending(path: "lists").appending(path: "\(entry.number).json")), entry.number)
    }

    enum Word: Equatable, Sendable { case stay, recalled, stale }

    /// Whether the release in use is to be left: it is recalled, or the server
    /// answers and has had no list in date to show. A phone that is not
    /// answered is offline, and stays.
    func check() async -> Word {
        guard channel != nil, let now = current()?.list.number else { return .stay }
        do {
            _ = try await read()
        } catch is Trouble {
            if refused().contains(now) { return .recalled }
            // One that was never shown a list is given as long as a list is.
            return (seen()?.until ?? asked() + 90 * 86_400) <= time(seen()) ? .stale : .stay
        } catch { return .stay }
        return refused().contains(now) ? .recalled : .stay
    }

    /// When a list was first asked for in vain.
    private func asked() -> Int {
        if let first = number("asked") { return first }
        try? Data(String(time(nil)).utf8).write(to: folder.appending(path: "asked"), options: .atomic)
        return time(nil)
    }

    private func remember(_ recalled: [Int]) {
        let all = refused().union(recalled)
        guard all != refused() else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data(all.sorted().map(String.init).joined(separator: "\n").utf8).write(to: refusals, options: .atomic)
    }

    /// Leave a release that may not be used for the one before, if that may,
    /// and for the library otherwise. Its files stay until the next release is
    /// in use: a page on show may ask for them.
    func stepBack() {
        guard let now = number("current"), refused().contains(now) else { return }
        let before = number("previous").flatMap { $0 != now && !refused().contains($0) && (try? kept($0)) != nil ? $0 : nil }
        try? FileManager.default.removeItem(at: folder.appending(path: "previous"))
        if let before {
            try? Data("0".utf8).write(to: folder.appending(path: "opening"), options: .atomic)
            try? Data(String(before).utf8).write(to: pointer, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: folder.appending(path: "opening"))
            try? FileManager.default.removeItem(at: pointer)
        }
    }

    /// Leave it as a word of the server's asks.
    func leave(_ word: Word) {
        guard let now = number("current"), word != .stay else { return }
        if word == .recalled {
            note(now, .left, "recalled")
            return stepBack()
        }
        // The one before is as old. A list in date may offer either again.
        note(now, .left, "stale")
        for name in ["current", "previous", "opening"] { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
    }
}

extension HybridSite {
    /// Ask whether the release in use may be used, and leave it if not. What
    /// waits in it is sent first, if it can be: it would wait in the web view's
    /// storage until a release is in use again.
    func heed(_ releases: Releases, mount: String, prepare: @escaping (inout URLRequest) -> Void, within seconds: TimeInterval = 20) async {
        guard let local, !heeding else { return }
        heeding = true
        defer { heeding = false }
        let word = await releases.check()
        guard word != .stay, let release = await releases.current() else { return }
        let path = release.list.routes.first { $0.hasPrefix("GET /") && !$0.contains(":") }.map { String($0.dropFirst(4)) } ?? "/"
        _ = await ReleaseTrial(release: release, server: server, mount: mount, prepare: prepare, data: data).drained(path: path, within: seconds)
        // Another took its place meanwhile.
        guard await releases.current()?.list.number == release.list.number else { return }
        await releases.leave(word)
        let now = await releases.current()
        opening = now == nil ? nil : releases
        turn(to: now, before: release.folder)
        if now == nil {
            await local.learn()
            tellRoutes()
        }
    }
}
