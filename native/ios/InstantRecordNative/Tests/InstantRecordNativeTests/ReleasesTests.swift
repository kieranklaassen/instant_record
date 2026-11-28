@testable import InstantRecordNative
import CryptoKit
import WebKit
import XCTest

final class ReleasesTests: XCTestCase {
    private let key = Curve25519.Signing.PrivateKey()
    private var folder: URL!
    private final class Served: @unchecked Sendable { var files: [String: Data] = [:]; var asked: [String] = [] }
    private let served = Served()

    override func setUp() { folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }

    private func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private func signed(_ list: Data, _ key: Curve25519.Signing.PrivateKey) throws -> Data {
        try JSONEncoder().encode(["list": String(decoding: list, as: UTF8.self), "signature": key.signature(for: list).base64EncodedString()])
    }

    private func publish(_ number: Int, _ files: [String: String], requires: Int = 1, signer: Curve25519.Signing.PrivateKey? = nil) throws {
        let digests = files.mapValues { sha(Data($0.utf8)) }
        let list = try JSONEncoder().encode(Releases.List(number: number, requires: requires, routes: ["GET /todo"], files: digests))
        served.files["release.json"] = try signed(list, signer ?? key)
        for (_, text) in files { served.files["files/" + sha(Data(text.utf8))] = Data(text.utf8) }
    }

    private func releases(built: Int = 0) throws -> Releases {
        let served = served
        return try XCTUnwrap(Releases(source: URL(string: "https://app.test/native_release")!, key: key.publicKey.rawRepresentation.base64EncodedString(), built: built, folder: folder) { url in
            let path = url.path.replacingOccurrences(of: "/native_release/", with: "")
            served.asked.append(path)
            guard let data = served.files[path] else { throw Releases.Trouble.unreachable }
            return data
        })
    }

    private func trouble(_ work: () async throws -> Void) async -> Releases.Trouble? {
        do { try await work(); return nil } catch { return error as? Releases.Trouble }
    }

    func testATakenReleaseIsWholeAndIsUsedOnlyWhenToldTo() async throws {
        try publish(2, ["index.html": "<h1>two</h1>", "assets/a.css": "a{}"])
        let releases = try releases()
        let taken = try await releases.take()
        XCTAssertEqual(try String(contentsOf: taken.folder.appending(path: "assets/a.css"), encoding: .utf8), "a{}")
        var current = await releases.current()
        XCTAssertNil(current)
        try await releases.use(2)
        current = await releases.current()
        XCTAssertEqual(current?.list.number, 2)
        let again = await trouble { _ = try await releases.take() }
        XCTAssertEqual(again, .old)
    }

    func testOnlyWhatTheKeySignedIsTaken() async throws {
        let releases = try releases()
        try publish(2, ["index.html": "x"], signer: Curve25519.Signing.PrivateKey())
        let other = await trouble { _ = try await releases.take() }
        XCTAssertEqual(other, .signature)
        try publish(2, ["index.html": "x"])
        served.files["files/" + sha(Data("x".utf8))] = Data("evil".utf8)
        let swapped = await trouble { _ = try await releases.take() }
        XCTAssertEqual(swapped, .file("index.html"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "2").path))
        for path in ["../evil", "/etc/x", "a//b", ".hidden", "a/.b", "a\\b"] {
            try publish(2, ["index.html": "x", path: "y"])
            let hostile = await trouble { _ = try await releases.take() }
            XCTAssertEqual(hostile, .list, path)
        }
    }

    func testAnEditedCopyIsNotUsed() async throws {
        try publish(2, ["index.html": "x"])
        let releases = try releases()
        _ = try await releases.take()
        try await releases.use(2)
        try Data(#"{"number":2,"requires":1,"routes":[],"files":{}}"#.utf8).write(to: folder.appending(path: "2/.release.json"))
        let current = await releases.current()
        XCTAssertNil(current)
    }

    func testOlderNewerThanTheAppAndRefusedOnesAreLeft() async throws {
        try publish(5, ["index.html": "x"])
        let builtLater = try releases(built: 5)
        let old = await trouble { _ = try await builtLater.take() }
        XCTAssertEqual(old, .old)
        try publish(6, ["index.html": "x"], requires: 99)
        let newer = await trouble { _ = try await builtLater.take() }
        XCTAssertEqual(newer, .needsNewerApp)
        try publish(7, ["index.html": "x"])
        let taken = try await builtLater.take()
        await builtLater.refuse(taken.list.number)
        let refused = await trouble { _ = try await builtLater.take() }
        XCTAssertEqual(refused, .refused)
    }

    func testWhatTheReleaseInUseHasIsNotFetchedAgain() async throws {
        let releases = try releases()
        try publish(2, ["index.html": "two", "big.wasm": "same"])
        _ = try await releases.take()
        try await releases.use(2)
        served.asked = []
        try publish(3, ["index.html": "three", "big.wasm": "same"])
        _ = try await releases.take()
        XCTAssertEqual(served.asked.filter { $0.hasPrefix("files/") }.count, 1)
        try await releases.use(3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "2").path), "a page of it may be on show")
        try publish(4, ["index.html": "four", "big.wasm": "same"])
        _ = try await releases.take()
        try await releases.use(4)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "2").path))
    }

    func testOneThatNeverOpensIsLeftForTheOneBefore() async throws {
        let releases = try releases()
        try publish(2, ["index.html": "two"])
        _ = try await releases.take()
        try await releases.use(2)
        await releases.opened()
        try publish(3, ["index.html": "three"])
        _ = try await releases.take()
        try await releases.use(3)
        for _ in 0..<3 {
            let now = await releases.start()
            XCTAssertEqual(now?.list.number, 3)
        }
        let after = await releases.start()
        XCTAssertEqual(after?.list.number, 2)
        let again = await trouble { _ = try await releases.take() }
        XCTAssertEqual(again, .refused)
    }

    func testALaunchTheLibraryDrewIsNoTryOfTheReleases() async throws {
        let releases = try releases()
        try publish(2, ["index.html": "two"])
        _ = try await releases.take()
        try await releases.use(2, shares: true)
        for _ in 0..<9 {
            let now = await releases.start()
            XCTAssertEqual(now?.list.number, 2)
            await releases.left()
        }
    }

    func testOneThatSharedIsNotLeftForOneWithAnOldDatabaseOfItsOwn() async throws {
        let releases = try releases()
        for number in [2, 3] {
            try publish(number, ["index.html": "\(number)"])
            _ = try await releases.take()
            try await releases.use(number, shares: number == 3)
        }
        let sharers = await releases.sharers()
        XCTAssertEqual(sharers, [3])
        await releases.refuse(3)
        let now = await releases.current()
        XCTAssertNil(now, "the library has its records, and draws")
    }

    func testOneTheAppHasCaughtUpWithStaysUntilItIsRetired() async throws {
        try publish(2, ["index.html": "two"])
        let before = try releases()
        _ = try await before.take()
        try await before.use(2)
        let after = try releases(built: 9)
        let kept = await after.current(), caught = await after.caughtUp()
        XCTAssertEqual(kept?.list.number, 2)
        XCTAssertTrue(caught)
        await after.retire()
        let gone = await after.current()
        XCTAssertNil(gone)
    }

    @MainActor func testWithNoServerAFirstReleaseIsLeftForLaterAndNotRefused() async throws {
        try publish(2, ["index.html": "<body><p>x</p><script>window.__spinel = { role: 'leader', marks: { firstResponse: 1 }, call: async () => ({ offline: true }) }</script></body>"])
        let releases = try releases()
        let release = try await releases.take()
        let trial = ReleaseTrial(release: release, server: URL(string: "http://localhost:1")!, mount: "/instant_record", prepare: { _ in }, data: .nonPersistent())
        let outcome = await trial.run(path: "/todo", synced: true, within: 2)
        XCTAssertEqual(outcome, .untried)
        try publish(3, ["index.html": "<body><p>x</p><script>window.__spinel = { role: 'leader', marks: { firstResponse: 1, firstStatus: 500 } }</script></body>"])
        let broken = try await releases.take()
        let second = await ReleaseTrial(release: broken, server: URL(string: "http://localhost:1")!, mount: "/instant_record", prepare: { _ in }, data: .nonPersistent()).run(path: "/todo", synced: false, within: 5)
        XCTAssertEqual(second, .broken)
    }

    func testHostileValuesStopNothing() {
        XCTAssertEqual(Modified.parse(" \nbold\n\n x y").map(\.name), ["bold", "x"])
    }

    /// What the rake task wrote, when RELEASE_DIR and RELEASE_PUBLIC name it.
    func testAReleaseSignedByRubyIsTaken() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["RELEASE_DIR"], let key = environment["RELEASE_PUBLIC"] else { throw XCTSkip("Set RELEASE_DIR and RELEASE_PUBLIC to run this.") }
        let releases = try XCTUnwrap(Releases(source: URL(fileURLWithPath: path), key: key, built: 0, folder: folder) { try Data(contentsOf: $0) })
        let taken = try await releases.take()
        XCTAssertTrue(FileManager.default.fileExists(atPath: taken.folder.appending(path: "index.html").path))
        XCTAssertTrue(taken.list.routes.contains("GET /todo"), "\(taken.list.routes)")
    }

    /// The demo compiled to WebAssembly, when COMPILED_SITE names its folder:
    /// taken, tried, used, and a page drawn and written to with no server.
    @MainActor func testACompiledSiteIsTakenAndDrawsPagesWithNoServer() async throws {
        guard let path = ProcessInfo.processInfo.environment["COMPILED_SITE"] else { throw XCTSkip("Set COMPILED_SITE to run this.") }
        let site = URL(fileURLWithPath: path)
        var files: [String: String] = [:]
        for case let file as URL in FileManager.default.enumerator(at: site, includingPropertiesForKeys: [.isRegularFileKey])! where (try file.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true && !["br", "gz"].contains(file.pathExtension) {
            let name = String(file.standardizedFileURL.path.dropFirst(site.standardizedFileURL.path.count + 1))
            guard Releases.plain(name) else { continue }
            let data = try Data(contentsOf: file)
            files[name] = sha(data)
            served.files["files/" + sha(data)] = data
        }
        let list = try JSONEncoder().encode(Releases.List(number: 2, requires: 1, routes: ["GET /todo"], files: files))
        served.files["release.json"] = try signed(list, key)

        let hybrid = HybridSite(server: URL(string: "http://localhost:1")!, data: .nonPersistent(), outside: { _ in })
        hybrid.draw(with: nil, pages: LocalPages(app: nil, server: hybrid.server, bundled: nil))
        let began = Date()
        let result = await hybrid.update(from: try releases(), mount: "/instant_record", prepare: { _ in }, waiting: { 0 }, synced: false)
        print("IRTIME update", Date().timeIntervalSince(began))
        XCTAssertEqual(try? result.get(), 2, "\(result)")
        let tab = HybridTab(site: hybrid, path: "/todo")
        let opened = Date()
        tab.load()
        func js(_ script: String) async throws -> Any? { try await tab.web.callAsyncJavaScript(script, contentWorld: .page) }
        func wait(_ what: String, _ until: () async throws -> Bool) async throws {
            for _ in 0..<800 {
                if (try? await until()) == true { return }
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            let shown = try? await js("return location.href + ' ' + document.body?.innerText?.slice(0, 300) + JSON.stringify(window.__spinel?.lastFault ?? null)")
            XCTFail("Waited in vain: \(what) \(shown ?? "")")
        }
        try await wait("the page") { try await js("return document.querySelectorAll('form input').length > 0 && !!window.__spinel?.role") as? Bool == true }
        print("IRTIME open", Date().timeIntervalSince(opened))
        _ = try await js("""
        const form = [...document.forms].find(form => [...form.elements].some(field => field.name.includes('[title]')))
        const field = [...form.elements].find(field => field.name.includes('[title]'))
        field.value = 'Over the air'
        form.requestSubmit()
        """)
        try await wait("the new record") { (try await js("return document.body.innerText") as? String ?? "").contains("Over the air") }
    }
}
