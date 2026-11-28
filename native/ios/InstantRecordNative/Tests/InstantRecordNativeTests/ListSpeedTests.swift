import SwiftUI
import XCTest
@testable import InstantRecordNative

/// How long 500 rows with no motion take: to read, to draw for the first time
/// and to draw again. Run by hand, to compare two commits:
///
///     IR_MEASURE=1 swift test --filter ListSpeedTests
final class ListSpeedTests: XCTestCase {
    private func json(_ rows: Int, note: String) -> String {
        let row = { (n: Int) in
            """
            {"kind":"row","id":"r\(n)","text":"","action":"","params":{"id":"\(n)"},"args":{},"props":{"link":"letter"},"children":[\
            {"kind":"text","id":"","text":"Person \(n)","action":"","params":{},"args":{},"props":{"style":"headline","lines":"1"},"children":[]},\
            {"kind":"text","id":"","text":"Subject \(n) \(note)","action":"","params":{},"args":{},"props":{"tone":"secondary","lines":"2"},"children":[]}]}
            """
        }
        return "{\"kind\":\"stack\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[" + (0..<rows).map(row).joined(separator: ",") + "]}"
    }

    private func milliseconds(_ work: () throws -> Void) rethrows -> Double {
        // This thread's own time, which a busy machine hardly changes.
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        try work()
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6
    }

    private func told(_ name: String, _ times: [Double]) {
        let sorted = times.sorted()
        print(String(format: "MEASURE %@ median %.2f ms, least %.2f ms, of %d", name, sorted[sorted.count / 2], sorted[0], sorted.count))
    }

    #if os(macOS)
    @MainActor
    func testFiveHundredRows() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IR_MEASURE"] != nil, "a measurement, run by hand")
        let first = json(500, note: "a"), second = json(500, note: "b")
        let host = AppHost(engine: FakeEngine(), root: Route("mailbox"), store: { _ in AppHost.Store(database: "", endpoint: "") },
                           exchange: { _ in "200\n" }, clock: ManualClock(), reachability: ManualReachability())
        var read: [Double] = [], drawn: [Double] = [], again: [Double] = []
        for turn in 0..<25 {
            var one: Node!
            let reading = try milliseconds { one = try Node(json: first) }
            let two = try Node(json: second)
            // All 500 are drawn: a stack is not lazy.
            let view = { (node: Node) in NodeView(node: node, route: host.root, host: host).frame(width: 390) }
            var hosting: NSHostingView<AnyView>!
            let drawing = milliseconds {
                hosting = NSHostingView(rootView: AnyView(view(one)))
                hosting.frame = NSRect(x: 0, y: 0, width: 390, height: 800)
                hosting.layoutSubtreeIfNeeded()
            }
            let redrawing = milliseconds {
                hosting.rootView = AnyView(view(two))
                hosting.layoutSubtreeIfNeeded()
            }
            if turn >= 5 { read.append(reading); drawn.append(drawing); again.append(redrawing) }
        }
        told("read", read)
        told("draw", drawn)
        told("draw again", again)
    }
    #endif
}
