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
        for file in [askedFile, doubtFile] { try? FileManager.default.removeItem(at: file) }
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
        // Also of one that was left: its records are newer than an older
        // release can read. It may itself be taken again, if not recalled.
        let reached = number("highest") ?? 0
        let newer = list.releases.filter { $0.number > least && $0.number >= reached && !list.recalled.contains($0.number) }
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
            return (seen()?.until ?? asked() + 90 * 86_400) <= time(seen()) && doubted() ? .stale : .stay
        } catch { return .stay }
        return refused().contains(now) ? .recalled : .stay
    }

    private var doubtFile: URL { folder.appending(path: "doubt") }

    /// One bad answer after a long time away is no reason to leave: three, the
    /// first of them three days ago or more, are.
    private func doubted() -> Bool {
        let now = time(seen())
        let parts = ((try? String(contentsOf: doubtFile, encoding: .utf8)) ?? "").split(separator: " ").compactMap { Int($0) }
        let (since, times) = parts.count == 2 && parts[0] <= now ? (parts[0], min(parts[1], 1000) + 1) : (now, 1)
        try? Data("\(since) \(times)".utf8).write(to: doubtFile, options: .atomic)
        return times >= 3 && now - since >= 3 * 86_400
    }

    /// A release that was left and may have writes that were not sent.
    func draining() -> (folder: URL, list: List)? {
        guard let number = number("draining"), let list = try? kept(number) else { return nil }
        return (place(number), list)
    }

    func drained() { try? FileManager.default.removeItem(at: folder.appending(path: "draining")) }

    // Said before the release is left, so that it is known also to an app that
    // was put away in between.
    // The library sends what one that shared its database wrote.
    func drain(_ number: Int) {
        guard !sharers().contains(number) else { return }
        try? Data(String(number).utf8).write(to: folder.appending(path: "draining"), options: .atomic)
    }

    /// The highest that was ever in use here.
    func reached(_ number: Int) {
        guard number > self.number("highest") ?? 0 else { return }
        try? Data(String(number).utf8).write(to: folder.appending(path: "highest"), options: .atomic)
    }

    private var askedFile: URL { folder.appending(path: "asked-\(channel ?? "")") }

    /// When this channel's list was first asked for in vain.
    private func asked() -> Int {
        let now = time(nil)
        if let first = number(askedFile.lastPathComponent), first <= now { return first }
        try? Data(String(now).utf8).write(to: askedFile, options: .atomic)
        return now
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
        reached(now)
        // Nor one the app's own library is newer than.
        // One with records of its own would open on old ones after one that
        // shared the phone's: the library has those.
        let sharing = sharers()
        let before = number("previous").flatMap { $0 != now && $0 > built && !refused().contains($0) && (sharing.contains($0) || !sharing.contains(now)) && (try? kept($0)) != nil ? $0 : nil }
        if let before {
            if sharing.contains(before) { drain(now) }
            try? Data("0".utf8).write(to: folder.appending(path: "opening"), options: .atomic)
            try? Data(String(before).utf8).write(to: pointer, options: .atomic)
            // Last: an app put away before this has one to go back to.
            try? FileManager.default.removeItem(at: folder.appending(path: "previous"))
        } else {
            drain(now)
            try? FileManager.default.removeItem(at: folder.appending(path: "previous"))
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
        reached(now)
        // The one before is as old. A list in date may offer either again.
        note(now, .left, "stale")
        drain(now)
        for name in ["current", "previous", "opening"] { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
    }
}

extension HybridSite {
    /// Ask whether the release in use may be used, and leave it if not. That is
    /// written down first: the app may be put away. What waits in the release
    /// is then sent, and tried again each time until it has been.
    func heed(_ releases: Releases, mount: String, prepare: @escaping (inout URLRequest) -> Void, within seconds: TimeInterval = 20) async {
        await settled()
        guard let local, !heeding else { return }
        heeding = true
        defer { heeding = false }
        let word = await releases.check()
        let left = word == .stay ? nil : await releases.current()
        if left != nil { await releases.leave(word) }
        await send(releases, mount: mount, prepare: prepare, within: seconds)
        guard let left, local.release?.list.number == left.list.number else { return }
        let now = await releases.current()
        opening = nil
        // One that shared the phone's database goes on with it, or not at all.
        var shown = now, shares = false
        if let next = now, await releases.sharers().contains(next.list.number) {
            shares = await app?.shares(next.list) == true
            if !shares { shown = nil }
        }
        turn(to: shown, before: left.folder, shares: shares)
        if shown != nil { opening = releases }
        if shown == nil { await local.learn() }
        // A page of the one left could no longer speak to the server.
        tellRoutes(reloading: true)
    }

    // What waits in a release that was left. One in use that keeps records of
    // its own opens the same ones and sends them itself.
    private func send(_ releases: Releases, mount: String, prepare: @escaping (inout URLRequest) -> Void, within seconds: TimeInterval) async {
        guard let left = await releases.draining() else { return }
        if let now = await releases.current()?.list.number, await !releases.sharers().contains(now) { return await releases.drained() }
        // After a change of account what waits is another's, and is not sent as this one's.
        guard !switched else { return }
        let path = left.list.routes.first { $0.hasPrefix("GET /") && !$0.contains(":") }.map { String($0.dropFirst(4)) } ?? "/"
        if await ReleaseTrial(release: left, server: server, mount: mount, prepare: prepare, data: data).drained(path: path, within: seconds) { await releases.drained() }
    }
}
