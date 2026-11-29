@testable import InstantRecordNative
import CryptoKit
import WebKit
import XCTest

/// Staged releases, with what Ruby signed (test/native_release_stages_test.rb)
/// and with lists of a hostile server's.
final class ReleaseStagesTests: XCTestCase {
    private final class Served: @unchecked Sendable {
        var files: [String: Data] = [:], asked: [String] = [], time = Date(timeIntervalSince1970: 1_795_867_200), offline = false
    }
    private let served = Served()
    private var folder: URL!
    private let fixtures = Bundle.module.resourceURL!.appending(path: "Fixtures/releases")
    private let mine = Curve25519.Signing.PrivateKey()
    private let page = "<body><p>x</p><script>window.__spinel = { role: 'leader', marks: { firstResponse: 1 }, call: async () => ({ pending: 0 }) }</script></body>"

    override func setUp() { folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }

    private func releases(key: String? = nil, channel: String? = "stable", built: Int = 0, outcomes: URL? = nil) throws -> Releases {
        let served = served
        return try XCTUnwrap(Releases(source: URL(string: "https://app.test/r")!, key: key ?? mine.publicKey.rawRepresentation.base64EncodedString(), built: built, channel: channel, outcomes: outcomes, folder: folder, now: { served.time }) { url in
            let path = url.path.replacingOccurrences(of: "/r/", with: "")
            served.asked.append(path)
            if served.offline { throw URLError(.notConnectedToInternet) }
            guard let data = served.files[path] else { throw Releases.Trouble.unreachable }
            return data
        })
    }

    private func trouble(_ work: () async throws -> Void) async -> Releases.Trouble? {
        do { try await work(); return nil } catch { return error as? Releases.Trouble }
    }

    // Ruby's.
    private func serveRuby(_ seen: String) throws {
        for folder in ["files", "lists"] {
            for name in try FileManager.default.contentsOfDirectory(atPath: fixtures.appending(path: folder).path) {
                served.files["\(folder)/\(name)"] = try Data(contentsOf: fixtures.appending(path: folder).appending(path: name))
            }
        }
        served.files["release.json"] = try Data(contentsOf: fixtures.appending(path: "release.json"))
        served.files["channels/stable.json"] = try Data(contentsOf: fixtures.appending(path: "seen/\(seen).json"))
    }
    private func ruby() throws -> Releases { try releases(key: String(contentsOf: fixtures.appending(path: "key.pub"), encoding: .utf8)) }

    // This test's own, in the server's place.
    private func sign(_ list: Data, by key: Curve25519.Signing.PrivateKey? = nil) throws -> Data {
        try JSONEncoder().encode(["list": String(decoding: list, as: UTF8.self), "signature": (key ?? mine).signature(for: list).base64EncodedString()])
    }

    private func publish(_ numbers: Int...) throws {
        for number in numbers {
            let text = page + "<!-- \(number) -->"
            let digest = Releases.sum(Data(text.utf8))
            served.files["files/\(digest)"] = Data(text.utf8)
            served.files["lists/\(number).json"] = try sign(JSONEncoder().encode(Releases.List(number: number, requires: 1, routes: ["GET /todo"], files: ["index.html": digest])))
        }
    }

    @discardableResult
    private func list(_ sequence: Int, _ releases: [(Int, Int)], recalled: [Int] = [], channel: String = "stable", kind: String = "stages", requires: Int = 2, days: Int = 90, by key: Curve25519.Signing.PrivateKey? = nil) throws -> Data {
        let issued = Int(served.time.timeIntervalSince1970)
        let list = Releases.Stages(kind: kind, requires: requires, channel: channel, sequence: sequence, issued: issued, until: issued + days * 86_400,
                                   releases: releases.map { .init(number: $0.0, percent: $0.1, requires: 1) }, recalled: recalled)
        let signed = try sign(JSONEncoder().encode(list), by: key)
        served.files["channels/stable.json"] = signed
        return signed
    }

    private func takeAndUse(_ releases: Releases) async throws -> Int {
        let taken = try await releases.take()
        try await releases.use(taken.list.number)
        await releases.opened()
        return taken.list.number
    }

    private func now(_ releases: Releases) async -> Int? { await releases.current()?.list.number }

    func testWhatRubySignedIsTakenPatchedAndRecalled() async throws {
        let releases = try ruby()
        try serveRuby("one")
        var used = try await takeAndUse(releases)
        XCTAssertEqual(used, 1)
        try serveRuby("two")
        served.asked = []
        used = try await takeAndUse(releases)
        XCTAssertEqual(used, 2)
        let text = try JSONDecoder().decode([String: String].self, from: served.files["lists/2.json"]!)["list"]!
        let list = try JSONDecoder().decode(Releases.List.self, from: Data(text.utf8))
        let (digest, patch) = try XCTUnwrap(list.patches?.first)
        XCTAssertTrue(served.asked.contains("files/\(patch.patch)"))
        XCTAssertFalse(served.asked.contains("files/\(digest)"), "made from the one before, and not fetched")
        XCTAssertEqual(Releases.sum(try Data(contentsOf: folder.appending(path: "2/app-4567cdef.wasm"))), digest)
        try serveRuby("recalled")
        let word = await releases.check()
        XCTAssertEqual(word, .recalled)
        await releases.leave(word)
        let left = await now(releases)
        XCTAssertEqual(left, 1)
        let again = await trouble { _ = try await releases.take() }
        XCTAssertEqual(again, .old)
        try serveRuby("two")
        let replayed = await trouble { _ = try await releases.take() }
        XCTAssertEqual(replayed, .stale, "the list from before the recall")
    }

    func testAPatchThatIsMissingOrBadIsDoneWithout() async throws {
        for harm in ["missing", "other", "wrong file"] {
            folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try serveRuby("one")
            let releases = try ruby()
            _ = try await takeAndUse(releases)
            try serveRuby("two")
            let text = try JSONDecoder().decode([String: String].self, from: served.files["lists/2.json"]!)["list"]!
            let (digest, patch) = try XCTUnwrap(JSONDecoder().decode(Releases.List.self, from: Data(text.utf8)).patches?.first)
            if harm == "missing" { served.files["files/\(patch.patch)"] = nil }
            if harm == "other" { served.files["files/\(patch.patch)"] = Data("IRP1".utf8) }
            if harm == "wrong file" { try Data("edited".utf8).write(to: folder.appending(path: "1/app-0123abcd.wasm")) }
            _ = try await releases.take()
            XCTAssertTrue(served.asked.contains("files/\(digest)"), harm)
            XCTAssertEqual(Releases.sum(try Data(contentsOf: folder.appending(path: "2/app-4567cdef.wasm"))), digest)
        }
    }

    func testPatchesOfRubysAndHostileOnes() throws {
        let files = fixtures.appending(path: "files")
        let envelope = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: fixtures.appending(path: "lists/2.json")))
        let (digest, patch) = try XCTUnwrap(JSONDecoder().decode(Releases.List.self, from: Data(envelope["list"]!.utf8)).patches?.first)
        let old = try Data(contentsOf: files.appending(path: patch.from)), good = try Data(contentsOf: files.appending(path: patch.patch))
        XCTAssertEqual(ReleasePatch.apply(good, to: old).map(Releases.sum), digest)
        XCTAssertNil(ReleasePatch.apply(good, to: Data("short".utf8)), "a copy past the end")
        XCTAssertNil(ReleasePatch.apply(good, to: old, most: 100), "more than is allowed")
        for cut in 0..<good.count { XCTAssertNil(ReleasePatch.apply(good.prefix(cut), to: old)) }
        // Any byte wrong: refused, or a file whose digest is not the one. Never a crash.
        for at in 0..<good.count {
            for bit in 0..<8 {
                var bad = good
                bad[at] ^= 1 << bit
                if let made = ReleasePatch.apply(bad, to: old) { XCTAssertTrue(bad == good || Releases.sum(made) != digest || at >= 12) }
            }
        }
        func steps(_ bytes: [UInt8], size: UInt64) -> Data {
            let deflated = (try? (Data(bytes) as NSData).compressed(using: .zlib)) as Data? ?? Data()
            return Data("IRP1".utf8) + withUnsafeBytes(of: size.littleEndian) { Data($0) } + deflated
        }
        XCTAssertEqual(ReleasePatch.apply(steps([1, 97, 2, 0], size: 3), to: Data("xyz".utf8)), Data("axy".utf8))
        for bad: [UInt8] in [[0, 0], [5, 1], [0, 2, 1], [0, 255, 255, 255, 255, 255, 255, 255, 255, 127, 0], [0, 1, 255, 255, 255, 255, 255, 255, 255, 255, 255, 1], [1, 97, 0, 9, 9]] {
            XCTAssertNil(ReleasePatch.apply(steps(bad, size: 1), to: Data("xyz".utf8)), "\(bad)")
        }
        XCTAssertNil(ReleasePatch.apply(steps([1, 97, 0], size: .max), to: Data("xyz".utf8)))
    }

    func testRubyAndSwiftAgreeWhoIsAmongTheFirst() throws {
        let said = try JSONDecoder().decode([String: Bool].self, from: Data(contentsOf: fixtures.appending(path: "among.json")))
        XCTAssertEqual(said.count, 40)
        for (id, among) in said { XCTAssertEqual(Releases.among(id, 20_261_128_120_000, 30), among, id) }
    }

    func testAShareIsTheSamePhonesEachTimeAndGrows() async throws {
        try publish(2, 3)
        let releases = try releases()
        let id = await releases.install()
        let again = await (try self.releases()).install()
        XCTAssertEqual(id, again)
        let least = try XCTUnwrap((1...100).first { Releases.among(id, 3, $0) })
        // It is among the first by the share it needs, and not by one less.
        if least > 1 {
            try list(1, [(3, least - 1)])
            let before = await trouble { _ = try await releases.take() }
            XCTAssertEqual(before, .notYet)
            try list(2, [(3, least - 1), (2, 100)])
            let other = try await releases.take()
            XCTAssertEqual(other.list.number, 2, "the one offered to all")
        }
        try list(3, [(3, least), (2, 100)])
        let taken = try await releases.take()
        XCTAssertEqual(taken.list.number, 3)
        try await releases.use(3)
        // A smaller share takes it from nobody.
        try list(4, [(3, 1), (2, 100)])
        let word = await releases.check()
        XCTAssertEqual(word, .stay)
    }

    func testOnlyThisChannelsListOfThisKeysIsRead() async throws {
        try publish(2)
        let releases = try releases()
        try list(1, [(2, 100)], channel: "beta")
        var said = await trouble { _ = try await releases.take() }
        XCTAssertEqual(said, .signature)
        try list(1, [(2, 100)], kind: "other")
        said = await trouble { _ = try await releases.take() }
        XCTAssertEqual(said, .signature)
        try list(1, [(2, 100)], by: Curve25519.Signing.PrivateKey())
        said = await trouble { _ = try await releases.take() }
        XCTAssertEqual(said, .signature)
        try list(1, [(2, 100)], requires: 99)
        said = await trouble { _ = try await releases.take() }
        XCTAssertEqual(said, .needsNewerApp)
        // A release's list is no channel's, and a channel's is no release's.
        served.files["channels/stable.json"] = served.files["lists/2.json"]
        said = await trouble { _ = try await releases.take() }
        XCTAssertEqual(said, .signature)
        served.files["release.json"] = try list(1, [(2, 100)])
        let plain = try self.releases(channel: nil)
        said = await trouble { _ = try await plain.take() }
        XCTAssertEqual(said, .list)
        // Another release in the named one's place.
        try publish(9)
        served.files["lists/2.json"] = served.files["lists/9.json"]
        said = await trouble { _ = try await releases.take() }
        XCTAssertEqual(said, .list)
        // A server that hides the channel's list does not get release.json read.
        served.files["channels/stable.json"] = nil
        served.files["release.json"] = served.files["lists/9.json"]
        said = await trouble { _ = try await releases.take() }
        XCTAssertEqual(said, .unreachable)
        for name in ["", "../x", "A", "a/b", "a\n"] { XCTAssertFalse(Releases.named(name), name) }
    }

    func testAnAppThatNamesNoChannelReadsWhatWasPublishedBefore() async throws {
        try publish(2)
        served.files["release.json"] = served.files["lists/2.json"]
        let releases = try releases(channel: nil)
        let used = try await takeAndUse(releases)
        XCTAssertEqual(used, 2)
        XCTAssertFalse(served.asked.contains { $0.hasPrefix("channels") })
        let word = await releases.check()
        XCTAssertEqual(word, .stay)
    }

    func testARecallGoesToTheOneBeforeAndThenToTheLibraryAndIsNotTakenBack() async throws {
        try publish(2, 3)
        let releases = try releases()
        try list(1, [(2, 100)])
        _ = try await takeAndUse(releases)
        try list(2, [(3, 100)])
        _ = try await takeAndUse(releases)
        try list(3, [(2, 100)], recalled: [3])
        var word = await releases.check()
        await releases.leave(word)
        var used = await now(releases)
        XCTAssertEqual(used, 2)
        // A later list that forgets the recall does not bring it back.
        try list(4, [(3, 100)])
        let again = await trouble { _ = try await releases.take() }
        XCTAssertEqual(again, .refused)
        try list(5, [], recalled: [2, 3])
        word = await releases.check()
        XCTAssertEqual(word, .recalled)
        await releases.leave(word)
        used = await now(releases)
        XCTAssertNil(used)
    }

    func testBothRecalledGoesStraightToTheLibrary() async throws {
        try publish(2, 3)
        let releases = try releases()
        try list(1, [(2, 100)])
        _ = try await takeAndUse(releases)
        try list(2, [(3, 100)])
        _ = try await takeAndUse(releases)
        try list(3, [], recalled: [2, 3])
        await releases.leave(await releases.check())
        let used = await now(releases)
        XCTAssertNil(used)
    }

    func testARecallThatWasReadIsHeededAtTheNextLaunchWithNoNetwork() async throws {
        try publish(2)
        let releases = try releases()
        try list(1, [(2, 100)])
        _ = try await takeAndUse(releases)
        try list(2, [], recalled: [2])
        _ = await releases.check()
        served.offline = true
        let next = try self.releases()
        let start = await next.start()
        XCTAssertNil(start?.list.number)
    }

    func testAServerThatReplaysOldListsHoldsAPhoneOnlyUntilTheListsDate() async throws {
        try publish(2)
        let releases = try releases()
        let old = try list(1, [(2, 100)])
        _ = try await takeAndUse(releases)
        served.time += 89 * 86_400
        var word = await releases.check()
        XCTAssertEqual(word, .stay)
        served.time += 2 * 86_400
        // Offline it stays: that cannot be told from a phone with no network.
        served.offline = true
        word = await releases.check()
        XCTAssertEqual(word, .stay)
        served.offline = false
        // One bad answer is not reason enough, nor are several in an hour.
        for (answer, days, expected) in [(old, 0.0, Releases.Word.stay), (Data("{}".utf8), 0, .stay), (nil, 0, .stay), (old, 3, .stale)] as [(Data?, Double, Releases.Word)] {
            served.time += days * 86_400
            served.files["channels/stable.json"] = answer
            word = await releases.check()
            XCTAssertEqual(word, expected)
        }
        served.files["channels/stable.json"] = nil
        let taken = await trouble { _ = try await releases.take() }
        XCTAssertEqual(taken, .unreachable)
        await releases.leave(word)
        let used = await now(releases)
        XCTAssertNil(used)
        // It was not recalled: a list in date may offer it again.
        try list(2, [(2, 100)])
        let again = try await takeAndUse(releases)
        XCTAssertEqual(again, 2)
        // A clock set back does not make the old one good, nor does its sequence.
        served.time -= 300 * 86_400
        served.files["channels/stable.json"] = old
        let replayed = await trouble { _ = try await releases.read() }
        XCTAssertEqual(replayed, .stale)
    }

    func testAPhoneThatHadAReleaseBeforeItsAppNamedAChannelIsBoundedToo() async throws {
        try publish(2)
        served.files["release.json"] = served.files["lists/2.json"]
        _ = try await takeAndUse(try releases(channel: nil))
        let releases = try releases()
        var word = await releases.check()
        XCTAssertEqual(word, .stay)
        served.time += 91 * 86_400
        for expected in [Releases.Word.stay, .stay, .stale] {
            word = await releases.check()
            XCTAssertEqual(word, expected)
            served.time += 2 * 86_400
        }
    }

    func testAGoodListEndsTheDoubt() async throws {
        try publish(2)
        let releases = try releases()
        try list(1, [(2, 100)])
        _ = try await takeAndUse(releases)
        served.files["channels/stable.json"] = nil
        for _ in 0..<2 { _ = await releases.check() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "doubt").path), "not while the list seen is in date")
        served.time += 91 * 86_400
        for _ in 0..<2 { _ = await releases.check() }
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "doubt").path))
        try list(2, [(2, 100)])
        let word = await releases.check()
        XCTAssertEqual(word, .stay)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "doubt").path))
    }

    func testAReleaseThatWasLeftIsRememberedUntilItsWritesAreSent() async throws {
        try publish(2)
        let releases = try releases()
        try list(1, [(2, 100)])
        _ = try await takeAndUse(releases)
        try list(2, [], recalled: [2])
        await releases.leave(await releases.check())
        // Also by an app that was put away in between.
        let again = try self.releases()
        let left = await again.draining()
        XCTAssertEqual(left?.list.number, 2)
        let used = await now(again)
        XCTAssertNil(used)
        let folder = try XCTUnwrap(left?.folder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        await again.drained()
        let sent = await again.draining()
        XCTAssertNil(sent)
    }

    func testARecalledReleaseWithOneBeforeItHasNothingLeftBehind() async throws {
        try publish(2, 3)
        let releases = try releases()
        try list(1, [(2, 100)])
        _ = try await takeAndUse(releases)
        try list(2, [(3, 100)])
        _ = try await takeAndUse(releases)
        try list(3, [], recalled: [3])
        await releases.leave(await releases.check())
        let used = await now(releases)
        XCTAssertEqual(used, 2)
        let left = await releases.draining()
        XCTAssertNil(left, "the one before opens the same records")
    }

    func testARefusedReleaseFallsBackToNeitherARecalledOneNorOneOlderThanTheLibrary() async throws {
        try publish(2, 3)
        for built in [0, 2] {
            folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            let first = try releases()
            try list(1, [(2, 100)])
            _ = try await takeAndUse(first)
            try list(2, [(3, 100)])
            _ = try await takeAndUse(first)
            let now = try releases(built: built)
            if built == 0 {
                try list(3, [(3, 100)], recalled: [2])
                let word = await now.check()
                XCTAssertEqual(word, .stay)
            }
            await now.refuse(3)
            let used = await self.now(now)
            XCTAssertNil(used)
        }
    }

    func testOneRecalledWhileItIsTriedIsNotUsedAndAnOlderOneIsNotTaken() async throws {
        try publish(2, 3)
        let releases = try releases()
        try list(1, [(3, 100)])
        _ = try await releases.take()
        try list(2, [(2, 100)], recalled: [3])
        _ = try await releases.read()
        let said = await trouble { try await releases.use(3) }
        XCTAssertEqual(said, .refused)
        // Never in use here, so the one before may be.
        let used = try await takeAndUse(releases)
        XCTAssertEqual(used, 2)
        try publish(4)
        try list(3, [(4, 100)])
        _ = try await takeAndUse(releases)
        await releases.retire()
        try list(4, [(2, 100)])
        let older = await trouble { _ = try await releases.take() }
        XCTAssertEqual(older, .old)
    }

    func testWhatWasAskedInVainIsOneChannelsAndForgottenOnceAnswered() async throws {
        try publish(2)
        let stable = try releases()
        served.files["release.json"] = served.files["lists/2.json"]
        _ = try await takeAndUse(try releases(channel: nil))
        _ = await stable.check()
        served.time += 91 * 86_400
        var word = await (try releases(channel: "beta")).check()
        XCTAssertEqual(word, .stay)
        try list(1, [(2, 100)])
        word = await stable.check()
        XCTAssertEqual(word, .stay)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "asked-stable").path))
    }

    /// What a server does that answers and does not give a list is an answer.
    func testAnAnswerThatCannotBeUsedIsNoPhoneWithNoNetwork() async throws {
        for answer in ["HTTP/1.1 200 OK\r\nContent-Length: 900\r\n\r\n{", "HTTP/1.1 302 Found\r\nLocation: /channels/stable.json\r\nContent-Length: 0\r\n\r\n", "HTTP/1.1 503 No\r\nContent-Length: 0\r\n\r\n"] {
            let server = try AnsweringServer(answer)
            defer { server.stop() }
            do {
                _ = try await ReleaseFetch.get(URL(string: "http://127.0.0.1:\(server.port)/channels/stable.json")!)
                XCTFail(answer)
            } catch { XCTAssertTrue(error is Releases.Trouble, "\(answer): \(error)") }
        }
        let whole = try AnsweringServer("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}")
        defer { whole.stop() }
        let read = try await ReleaseFetch.get(URL(string: "http://127.0.0.1:\(whole.port)/channels/stable.json")!)
        XCTAssertEqual(read, Data("{}".utf8))
        do {
            _ = try await ReleaseFetch.get(URL(string: "http://127.0.0.1:1/channels/stable.json")!)
            XCTFail("no server")
        } catch { XCTAssertTrue(error is URLError, "\(error)") }
    }

    private func takeAndUse(_ releases: Releases, shares: Bool) async throws {
        let taken = try await releases.take()
        try await releases.use(taken.list.number, shares: shares)
    }

    func testOneThatSharedIsNotFollowedByOneWithOldRecordsAndOneThatDidNotIsDrained() async throws {
        for (first, second, left, drains) in [(false, true, nil, nil), (true, false, 2, 3), (true, true, 2, nil), (false, false, 2, nil)] as [(Bool, Bool, Int?, Int?)] {
            folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try publish(2, 3)
            let releases = try releases()
            try list(1, [(2, 100)])
            try await takeAndUse(releases, shares: first)
            try list(2, [(3, 100)])
            try await takeAndUse(releases, shares: second)
            try list(3, [], recalled: [3])
            await releases.leave(await releases.check())
            let used = await now(releases)
            XCTAssertEqual(used, left, "\(first) \(second)")
            let waiting = await releases.draining()
            XCTAssertEqual(waiting?.list.number, drains, "\(first) \(second)")
        }
    }

    func testOneTakenAgainWithRecordsOfItsOwnIsNoSharer() async throws {
        try publish(2)
        let releases = try releases()
        try list(1, [(2, 100)])
        try await takeAndUse(releases, shares: true)
        try await releases.use(2, shares: false)
        let all = await releases.sharers()
        XCTAssertEqual(all, [])
    }

    @MainActor func testOneThatSharedIsNotOpenedOnADatabaseOfItsOwn() async throws {
        try publish(2, 3)
        let releases = try releases()
        let site = HybridSite(server: URL(string: "http://localhost:1")!, data: .nonPersistent(), outside: { _ in })
        site.draw(with: nil, pages: LocalPages(app: nil, server: site.server, bundled: nil))
        try list(1, [(2, 100)])
        try await takeAndUse(releases, shares: true)
        try list(2, [(3, 100)])
        try await takeAndUse(releases, shares: true)
        let three = await releases.current()
        site.turn(to: three, shares: true)
        try list(3, [], recalled: [3])
        // No app here can lend a database.
        await site.heed(releases, mount: "/instant_record", prepare: { _ in }, within: 1)
        XCTAssertNil(site.local?.release)
        let kept = await now(releases)
        XCTAssertEqual(kept, 2, "it is for an app that can")
    }

    @MainActor func testAReleaseCountsAsOpenedOnlyOnceItHasDrawnAPage() async throws {
        try publish(2)
        let releases = try releases()
        try list(1, [(2, 100)])
        _ = try await takeAndUse(releases)
        // That helper says it opened. Here it has yet to.
        try await releases.use(2)
        let index = folder.appending(path: "2/index.html")
        // Its WebAssembly did not start: the page is there, and empty.
        try Data("<title>x</title><body>Loading<script>window.__spinel = { marks: {} }</script></body>".utf8).write(to: index)
        let site = HybridSite(server: URL(string: "http://localhost:1")!, data: .nonPersistent(), outside: { _ in })
        site.draw(with: nil, pages: LocalPages(app: nil, server: site.server, bundled: nil))
        await site.start(with: releases)
        let tab = HybridTab(site: site, path: "/todo")
        tab.load()
        func wait(_ until: () -> Bool) async throws {
            for _ in 0..<200 where !until() { try await Task.sleep(nanoseconds: 50_000_000) }
            XCTAssertTrue(until())
        }
        try await wait { tab.signals != nil && !tab.web.isLoading }
        XCTAssertNotNil(site.opening)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "opening").path))
        try Data(page.utf8).write(to: index)
        tab.reload()
        try await wait { site.opening == nil }
        try await wait { !FileManager.default.fileExists(atPath: self.folder.appending(path: "opening").path) }
    }

    @MainActor func testARecalledReleaseIsLeftByTheSiteAndPagesAreTheOnesBefore() async throws {
        try publish(2, 3)
        let releases = try releases()
        let site = HybridSite(server: URL(string: "http://localhost:1")!, data: .nonPersistent(), outside: { _ in })
        site.draw(with: nil, pages: LocalPages(app: nil, server: site.server, bundled: nil))
        try list(1, [(2, 100)])
        var result = await site.update(from: releases, mount: "/instant_record", prepare: { _ in }, waiting: { 0 }, synced: false)
        XCTAssertEqual(try? result.get(), 2, "\(result)")
        try list(2, [(3, 100)])
        result = await site.update(from: releases, mount: "/instant_record", prepare: { _ in }, waiting: { 0 }, synced: false)
        XCTAssertEqual(try? result.get(), 3, "\(result)")
        try list(3, [], recalled: [3])
        await site.heed(releases, mount: "/instant_record", prepare: { _ in }, within: 1)
        XCTAssertEqual(site.local?.release?.list.number, 2)
        try list(4, [], recalled: [2, 3])
        await site.heed(releases, mount: "/instant_record", prepare: { _ in }, within: 1)
        XCTAssertNil(site.local?.release)
        let waiting = await releases.draining()
        XCTAssertNil(waiting, "nothing waited in it")
        XCTAssertEqual(site.local?.has(URL(string: "instantrecord://app/todo")!), false)
    }

    private final class Sent: @unchecked Sendable { var requests: [URLRequest] = []; var answers = true }

    func testOutcomesSayLittleAndOnceAndWaitForANetwork() async throws {
        try publish(2)
        let releases = try releases(outcomes: URL(string: "https://app.test/instant_record/native/outcomes"))
        try list(1, [(2, 100)])
        _ = try await takeAndUse(releases)
        await releases.wasSeen()
        await releases.wasSeen()
        let sent = Sent()
        sent.answers = false
        let send: @Sendable (URLRequest) async -> Bool = { sent.requests.append($0); return sent.answers }
        await releases.tell(send)
        sent.answers = true
        await releases.tell(send)
        await releases.tell(send)
        XCTAssertEqual(sent.requests.count, 2, "once in vain, and once")
        await releases.wasSeen()
        await releases.tell(send)
        XCTAssertEqual(sent.requests.count, 2)
        let request = try XCTUnwrap(sent.requests.last)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["install", "channel", "number", "outcome", "why"])
        let id = await releases.install()
        XCTAssertEqual(fields["install"] as? String, id)
        XCTAssertEqual(fields["outcome"] as? String, "opened")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        try list(2, [], recalled: [2])
        await releases.leave(await releases.check())
        await releases.tell(send)
        let last = try XCTUnwrap(JSONSerialization.jsonObject(with: sent.requests.last?.httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(last["outcome"] as? String, "left")
        XCTAssertEqual(last["why"] as? String, "recalled")
    }

    func testNothingIsSaidUnlessTheAppGivesAnAddress() async throws {
        try publish(2)
        let releases = try releases()
        try list(1, [(2, 100)])
        _ = try await takeAndUse(releases)
        await releases.wasSeen()
        let sent = Sent()
        await releases.tell { sent.requests.append($0); return true }
        XCTAssertTrue(sent.requests.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "outcomes.json").path))
    }
}

/// Says one thing to whoever asks, and hangs up.
private final class AnsweringServer: @unchecked Sendable {
    let port: UInt16
    private let listening: Int32

    init(_ answer: String) throws {
        let listening = socket(AF_INET, SOCK_STREAM, 0)
        self.listening = listening
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let port = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { at -> Bool in bind(listening, at, length) == 0 && listen(listening, 64) == 0 && getsockname(listening, at, &length) == 0 }
        } ? UInt16(bigEndian: address.sin_port) : 0
        guard port != 0 else { throw URLError(.cannotConnectToHost) }
        self.port = port
        Thread.detachNewThread {
            while true {
                let asking = accept(listening, nil, nil)
                guard asking >= 0 else { return }
                var room = [UInt8](repeating: 0, count: 4096)
                _ = recv(asking, &room, room.count, 0)
                var off: Int32 = 1
                setsockopt(asking, SOL_SOCKET, SO_NOSIGPIPE, &off, socklen_t(MemoryLayout<Int32>.size))
                let bytes = Array(answer.utf8)
                _ = send(asking, bytes, bytes.count, 0)
                shutdown(asking, SHUT_WR)
                close(asking)
            }
        }
    }

    func stop() { close(listening) }
}
