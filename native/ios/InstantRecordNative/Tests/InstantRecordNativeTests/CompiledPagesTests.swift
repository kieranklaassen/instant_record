@testable import InstantRecordNative
import WebKit
import XCTest

/// The demo, compiled, drawing pages in a web view with no server. Runs when
/// INSTANT_RECORD_DYLIB names libinstant_record_app.dylib, which
/// `ruby compiled/pipeline/build_native.rb` builds.
final class DylibEngine: Engine {
    private typealias Text = @convention(c) () -> UnsafePointer<CChar>?
    private typealias Open = @convention(c) (UnsafePointer<CChar>) -> Int32
    private typealias Call = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafePointer<CChar>?
    private let library: UnsafeMutableRawPointer

    init?(path: String) {
        guard let library = dlopen(path, RTLD_NOW) else { return nil }
        self.library = library
    }

    private func find<T>(_ name: String, as type: T.Type) -> T { unsafeBitCast(dlsym(library, name), to: type) }
    private func text(_ name: String) -> String { find(name, as: Text.self)().map { String(cString: $0) } ?? "" }
    func boot(database: String) -> Bool { find("ir_boot", as: Open.self)(database) == 0 }
    func open(database: String) -> Bool { find("ir_open", as: Open.self)(database) == 0 }
    func call(_ entry: String, _ input: String) -> String? { find("ir_call", as: Call.self)(entry, input).map { String(cString: $0) } }
    func notice() -> String { text("ir_notice") }
    func error() -> String { text("ir_error") }
    private var answer: (String) -> String = { _ in "0\n" }
    private var response: UnsafeMutablePointer<CChar>?
    func onExchange(_ answer: @escaping (String) -> String) {
        self.answer = answer
        typealias Exchange = @convention(c) (UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> UnsafePointer<CChar>?
        typealias Set = @convention(c) (Exchange, UnsafeMutableRawPointer?) -> Void
        find("ir_set_exchange", as: Set.self)({ request, context in
            let engine = Unmanaged<DylibEngine>.fromOpaque(context!).takeUnretainedValue()
            free(engine.response)
            engine.response = strdup(engine.answer(request.map { String(cString: $0) } ?? ""))
            return UnsafePointer(engine.response)
        }, Unmanaged.passUnretained(self).toOpaque())
    }
    func pages(of database: String) -> EnginePages? { dlsym(library, "ir_pages_open") == nil ? nil : DylibPages(library, database) }
}

/// As LibraryPages of a generated app does it.
final class DylibPages: EnginePages {
    private typealias Begin = @convention(c) (OpaquePointer?, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>) -> Int32
    private typealias Read = @convention(c) (OpaquePointer?, UInt32, UInt32, UnsafeMutableRawPointer?) -> Int32
    private typealias Commit = @convention(c) (OpaquePointer?, UInt32, UnsafePointer<UInt32>, UnsafeRawPointer?, UInt32) -> Int32
    private typealias End = @convention(c) (OpaquePointer?) -> Void
    private typealias Copy = @convention(c) (OpaquePointer?, UnsafePointer<CChar>) -> Int32
    private let library: UnsafeMutableRawPointer
    private var pages: OpaquePointer?
    private var size = 0

    init?(_ library: UnsafeMutableRawPointer, _ database: String) {
        self.library = library
        pages = find("ir_pages_open", as: (@convention(c) (UnsafePointer<CChar>) -> OpaquePointer?).self)(database)
        if pages == nil { return nil }
    }

    private func find<T>(_ name: String, as type: T.Type) -> T { unsafeBitCast(dlsym(library, name), to: type) }
    func begin() -> (size: Int, count: Int, version: Int)? {
        var size: UInt32 = 0, count: UInt32 = 0, version: UInt32 = 0
        guard find("ir_pages_begin", as: Begin.self)(pages, &size, &count, &version) == 0 else { return nil }
        self.size = Int(size)
        return (Int(size), Int(count), Int(version))
    }
    func read(first: Int, count: Int) -> Data? {
        var data = Data(count: count * size)
        return data.withUnsafeMutableBytes { find("ir_pages_read", as: Read.self)(pages, UInt32(first), UInt32(count), $0.baseAddress) } == 0 ? data : nil
    }
    func commit(_ numbers: [UInt32], _ data: Data, count: Int) -> Bool {
        data.withUnsafeBytes { find("ir_pages_commit", as: Commit.self)(pages, UInt32(numbers.count), numbers, $0.baseAddress, UInt32(count)) == 0 }
    }
    func rollback() { find("ir_pages_rollback", as: End.self)(pages) }
    func copy(to path: String) -> Bool { find("ir_pages_copy", as: Copy.self)(pages, path) == 0 }
    func close() {
        find("ir_pages_close", as: End.self)(pages)
        pages = nil
    }
}

@MainActor
final class CompiledPagesTests: XCTestCase {
    private func wait(_ what: String, _ until: () async throws -> Bool) async throws {
        for _ in 0..<400 {
            if (try? await until()) == true { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Waited in vain: \(what)")
    }

    func testRailsDrawsAPageAndKeepsAFormsWriteWithNoServer() async throws {
        guard let path = ProcessInfo.processInfo.environment["INSTANT_RECORD_DYLIB"] else { throw XCTSkip("Set INSTANT_RECORD_DYLIB to run this.") }
        let engine = try XCTUnwrap(DylibEngine(path: path))
        let database = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).sqlite3").path
        let app = AppHost(engine: engine, root: Route("feedback"), store: { _ in AppHost.Store(database: database, endpoint: "http://localhost:1/instant_record") }, exchange: { _ in "0\n" }, reachability: ManualReachability())
        app.start()
        let site = HybridSite(server: URL(string: "http://localhost:1")!, data: .nonPersistent(), outside: { _ in })
        site.draw(with: app)
        let tab = HybridTab(site: site, path: "/todo")
        tab.load()
        func js(_ script: String) async throws -> Any? { try await tab.web.callAsyncJavaScript(script, contentWorld: .page) }
        try await wait("the page") { try await js("return document.querySelectorAll('form input').length > 0") as? Bool == true }
        XCTAssertEqual(tab.web.url?.absoluteString, "instant-record://app/todo")
        _ = try await js("""
        const form = [...document.forms].find(form => [...form.elements].some(field => field.name.includes('[title]')))
        const field = [...form.elements].find(field => field.name.includes('[title]'))
        field.value = 'Milk & tea, offline'
        form.submit()
        """)
        try await wait("the new record") { (try await js("return document.body.innerHTML") as? String ?? "").contains("Milk &amp; tea, offline") }
        app.sync()
        let again = await app.page("GET /todo HTTP/1.1\r\nHost: app\r\n\r\n")
        XCTAssertEqual(again?.status, 200)
    }
}
