#if DEBUG && os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import InstantRecordNative

private final class TroubleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var message: String?

    func get() -> String? { lock.withLock { message } }
    func set(_ value: String?) { lock.withLock { message = value } }
}

final class DevelopmentViewTests: XCTestCase {
    private let screenJSON = #"{"kind":"screen","id":"","text":"mailbox","action":"","params":{},"args":{},"props":{},"children":[]}"#
    private var revision = 0
    private var folder = ""

    override func setUp() {
        super.setUp()
        Development.offline = false
        revision = 0
        folder = NSTemporaryDirectory() + "DevelopmentViewTests-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        Development.offline = false
        try? FileManager.default.removeItem(atPath: folder)
        super.tearDown()
    }

    private func makeDevHost(trouble: TroubleBox) -> (host: AppHost, engine: DevelopmentEngine) {
        let json = screenJSON
        let database = folder + "/app.sqlite3"
        let engine = DevelopmentEngine(
            server: "http://localhost:3000/instant_record",
            library: FakeEngine(),
            looks: true,
            find: { _ in .init(url: "http://127.0.0.1:1", key: "k") },
            post: { _, path, data in
                let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                let entry = body["entry"] as? String ?? path
                func reply(_ payload: [String: Any]) -> DevelopmentEngine.Sent {
                    .answered(200, (try? JSONSerialization.data(withJSONObject: payload)) ?? Data())
                }
                if entry == "boot" || entry == "open" || entry == "/drawn" {
                    return reply(["ok": true, "out": "", "notice": "", "error": ""])
                }
                if entry == "render" {
                    if let error = trouble.get() {
                        return reply(["ok": false, "error": error])
                    }
                    return reply(["ok": true, "out": json, "notice": "", "error": ""])
                }
                return reply(["ok": true, "out": "", "notice": "", "error": ""])
            },
            listens: false
        )
        let host = AppHost(
            engine: engine,
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: database, endpoint: "http://example.test/ir") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        host.start()
        host.settle()
        return (host, engine)
    }

    @MainActor
    private func redraw(_ engine: DevelopmentEngine, host: AppHost, hosting: NSHostingView<AnyView>) {
        revision += 1
        engine.heard(.redraw(revision))
        host.settle()
        host.settle()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        hosting.layoutSubtreeIfNeeded()
    }

    @MainActor
    private func snapshotPixels(_ hosting: NSHostingView<AnyView>) -> Data? {
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        return rep.cgImage?.dataProvider?.data as Data?
    }

    @MainActor
    func testNilHostRendersCleanlyWithoutTroubleCard() throws {
        let base = Color.white.frame(width: 320, height: 240)
        let (baseWindow, baseHosting) = hostInWindow(base, width: 320, height: 240, fixedHeight: true)
        defer { baseWindow.orderOut(nil) }

        let (nilWindow, nilHosting) = hostInWindow(base.developmentTrouble(nil), width: 320, height: 240, fixedHeight: true)
        defer { nilWindow.orderOut(nil) }

        XCTAssertEqual(nilHosting.fittingSize.height, 240, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(snapshotPixels(baseHosting)), try XCTUnwrap(snapshotPixels(nilHosting)), "nil host must not draw an error card")
    }

    @MainActor
    func testNonNilHostWithNoTroubleRendersCleanlyWithoutCard() throws {
        let trouble = TroubleBox()
        let (host, _) = makeDevHost(trouble: trouble)
        XCTAssertNil(host.trouble)

        let base = Color.white.frame(width: 320, height: 240)
        let (baseWindow, baseHosting) = hostInWindow(base, width: 320, height: 240, fixedHeight: true)
        defer { baseWindow.orderOut(nil) }

        let (hostWindow, hostHosting) = hostInWindow(base.developmentTrouble(host), width: 320, height: 240, fixedHeight: true)
        defer { hostWindow.orderOut(nil) }

        XCTAssertEqual(hostHosting.fittingSize.height, 240, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(snapshotPixels(baseHosting)), try XCTUnwrap(snapshotPixels(hostHosting)), "host with nil trouble must not draw an error card")
    }

    @MainActor
    func testSingleLineAndMultiLineTroubleRenderAndReappearAfterClear() throws {
        let trouble = TroubleBox()
        let (host, engine) = makeDevHost(trouble: trouble)

        let view = Color.white
            .frame(width: 360, height: 300)
            .developmentTrouble(host)
        let (window, hosting) = hostInWindow(view, width: 360, height: 300, fixedHeight: true)
        defer { window.orderOut(nil) }

        XCTAssertNil(host.trouble)
        let cleanSnapshot = try XCTUnwrap(snapshotPixels(hosting))

        // Single-line trouble renders the card.
        let singleLine = "SyntaxError: unexpected end"
        trouble.set(singleLine)
        redraw(engine, host: host, hosting: hosting)
        XCTAssertEqual(host.trouble, singleLine)
        let singleLineSnapshot = try XCTUnwrap(snapshotPixels(hosting))
        XCTAssertNotEqual(cleanSnapshot, singleLineSnapshot, "single-line trouble must draw the card in hosted window")

        // Multi-line trouble renders both the headline and detail lines.
        let multiLine = "NameError: undefined local variable\napp/screens/mailbox_screen.rb:12\nin `body'"
        trouble.set(multiLine)
        redraw(engine, host: host, hosting: hosting)
        XCTAssertEqual(host.trouble, multiLine)
        let multiLineSnapshot = try XCTUnwrap(snapshotPixels(hosting))
        XCTAssertNotEqual(cleanSnapshot, multiLineSnapshot)
        XCTAssertNotEqual(singleLineSnapshot, multiLineSnapshot, "multi-line trouble must render additional detail lines")

        // Clearing host.trouble removes the card cleanly.
        trouble.set(nil)
        redraw(engine, host: host, hosting: hosting)
        XCTAssertNil(host.trouble)
        XCTAssertEqual(cleanSnapshot, try XCTUnwrap(snapshotPixels(hosting)), "clearing trouble removes the card")

        // Re-setting the exact same trouble message renders the card cleanly again.
        trouble.set(multiLine)
        redraw(engine, host: host, hosting: hosting)
        XCTAssertEqual(host.trouble, multiLine)
        XCTAssertEqual(multiLineSnapshot, try XCTUnwrap(snapshotPixels(hosting)), "re-setting the same message shows the card again")
    }
}
#endif
