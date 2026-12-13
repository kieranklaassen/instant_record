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

    private func inboxRowJSON(_ n: Int, note: String) -> String {
        let unread = n.isMultiple(of: 3)
            ? "{\"kind\":\"image\",\"id\":\"\",\"text\":\"unread\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{\"tone\":\"accent\"},\"children\":[]},"
            : ""
        let day = 1 + (n % 28)
        let hour = n % 24
        let minute = (n * 7) % 60
        let stamp = String(format: "2026-11-%02dT%02d:%02d:00.123456Z", day, hour, minute)
        return """
        {"kind":"row","id":"m\(n)","text":"","action":"","params":{"member":"maya","inbox":"support","thread":"m\(n)"},"args":{},"props":{"link":"thread"},"children":[\
        {"kind":"stack","id":"","text":"","action":"","params":{},"args":{},"props":{"axis":"horizontal"},"children":[\
        \(unread)\
        {"kind":"text","id":"","text":"Person \(n)","action":"","params":{},"args":{},"props":{"style":"headline","lines":"1"},"children":[]},\
        {"kind":"spacer","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":[]},\
        {"kind":"date","id":"","text":"\(stamp)","action":"","params":{},"args":{},"props":{"style":"caption","tone":"secondary"},"children":[]}]},\
        {"kind":"text","id":"","text":"Subject \(n) \(note)","action":"","params":{},"args":{},"props":{"lines":"1"},"children":[]},\
        {"kind":"text","id":"","text":"Preview body for message \(n) in the inbox","action":"","params":{},"args":{},"props":{"style":"subheadline","tone":"secondary","lines":"2"},"children":[]},\
        {"kind":"swipe","id":"","text":"Archive","action":"archive","params":{},"args":{"id":"m\(n)"},"props":{"role":"destructive","image":"archive"},"children":[]}]}
        """
    }

    private func inboxJSON(_ rows: Int, note: String) -> String {
        return "{\"kind\":\"stack\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[" + (0..<rows).map { inboxRowJSON($0, note: note) }.joined(separator: ",") + "]}"
    }

    private func mailboxChildrenJSON(_ rows: Int, noteFor: (Int) -> String, unreadCount: Int) -> String {
        let summary = """
        {"kind":"swift","id":"","text":"InboxSummary","action":"","params":{},"args":{},"props":{},"children":[\
        {"kind":"prop","id":"","text":"Support","action":"","params":{},"args":{},"props":{"name":"inbox","type":"string"},"children":[]},\
        {"kind":"prop","id":"","text":"\(unreadCount)","action":"","params":{},"args":{},"props":{"name":"unread","type":"int"},"children":[]},\
        {"kind":"prop","id":"","text":"\(rows)","action":"","params":{},"args":{},"props":{"name":"showing","type":"int"},"children":[]},\
        {"kind":"prop","id":"","text":"false","action":"","params":{},"args":{},"props":{"name":"filtered","type":"bool"},"children":[]},\
        {"kind":"prop","id":"","text":"true","action":"","params":{},"args":{},"props":{"name":"more","type":"bool"},"children":[]}]}
        """
        let more = """
        {"kind":"more","id":"older:support","text":"","action":"","params":{},"args":{},"props":{"query":"type=MailEntry&before_id=m\(rows - 1)"},"children":[]}
        """
        var items: [String] = []
        items.reserveCapacity(rows + 2)
        items.append(summary)
        for n in 0..<rows {
            items.append(inboxRowJSON(n, note: noteFor(n)))
        }
        items.append(more)
        return items.joined(separator: ",")
    }

    private func mailboxListJSON(_ rows: Int, noteFor: (Int) -> String, unreadCount: Int) -> String {
        "{\"kind\":\"list\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{\"refresh\":\"true\"},\"children\":[" + mailboxChildrenJSON(rows, noteFor: noteFor, unreadCount: unreadCount) + "]}"
    }

    private func mixedInboxStackJSON(_ rows: Int, noteFor: (Int) -> String, unreadCount: Int) -> String {
        "{\"kind\":\"stack\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[" + mailboxChildrenJSON(rows, noteFor: noteFor, unreadCount: unreadCount) + "]}"
    }

    private func sectionedListJSON(_ rows: Int, noteFor: (Int) -> String) -> String {
        let half = rows / 2
        let firstSection = "{\"kind\":\"section\",\"id\":\"s0\",\"text\":\"Unread\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[" + (0..<half).map { inboxRowJSON($0, note: noteFor($0)) }.joined(separator: ",") + "]}"
        let secondSection = "{\"kind\":\"section\",\"id\":\"s1\",\"text\":\"Earlier\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[" + (half..<rows).map { inboxRowJSON($0, note: noteFor($0)) }.joined(separator: ",") + "]}"
        return "{\"kind\":\"list\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{\"refresh\":\"true\"},\"children\":[\(firstSection),\(secondSection)]}"
    }

    private func styledInboxJSON(_ rows: Int, note: String) -> String {
        let row = { (n: Int) in
            let unread = n.isMultiple(of: 3)
            let indicator = unread
                ? "{\"kind\":\"image\",\"id\":\"\",\"text\":\"unread\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{\"with\":\"color accent\"},\"children\":[]},"
                : ""
            let rowWith = unread
                ? "padding 10\\nbackground surface\\ncorner 12\\nbadge \((n % 9) + 1)"
                : "padding 10\\nbackground surface\\ncorner 12\\nopacity 0.85"
            let day = 1 + (n % 28)
            let hour = n % 24
            let minute = (n * 7) % 60
            let stamp = String(format: "2026-11-%02dT%02d:%02d:00.123456Z", day, hour, minute)
            return """
            {"kind":"row","id":"m\(n)","text":"","action":"","params":{"member":"maya","inbox":"support","thread":"m\(n)"},"args":{},"props":{"link":"thread","with":"\(rowWith)"},"children":[\
            {"kind":"stack","id":"","text":"","action":"","params":{},"args":{},"props":{"axis":"horizontal"},"children":[\
            \(indicator)\
            {"kind":"text","id":"","text":"Person \(n)","action":"","params":{},"args":{},"props":{"with":"font headline\\ncolor ink\\nlines 1"},"children":[]},\
            {"kind":"spacer","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":[]},\
            {"kind":"text","id":"","text":"Support","action":"","params":{},"args":{},"props":{"with":"font caption2\\nbold\\ncolor white\\npadding-x 6\\npadding-y 2\\nbackground tint\\ncorner 6"},"children":[]},\
            {"kind":"date","id":"","text":"\(stamp)","action":"","params":{},"args":{},"props":{"with":"font caption\\ncolor muted\\nmonospaced"},"children":[]}]},\
            {"kind":"text","id":"","text":"Subject \(n) \(note)","action":"","params":{},"args":{},"props":{"with":"font subheadline\\nweight semibold\\nlines 1"},"children":[]},\
            {"kind":"text","id":"","text":"Preview body for message \(n) in the inbox","action":"","params":{},"args":{},"props":{"with":"color secondary\\nopacity 0.9\\nlines 2"},"children":[]},\
            {"kind":"swipe","id":"","text":"Archive","action":"archive","params":{},"args":{"id":"m\(n)"},"props":{"role":"destructive","image":"archive"},"children":[]}]}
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
    private func measure(prefix: String = "", first: String, second: String, root: Route) throws {
        let host = AppHost(engine: FakeEngine(), root: root, store: { _ in AppHost.Store(database: "", endpoint: "") },
                           exchange: { _ in "200\n" }, clock: ManualClock(), reachability: ManualReachability())
        var read: [Double] = [], drawn: [Double] = [], again: [Double] = []
        for turn in 0..<25 {
            try autoreleasepool {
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
        }
        told(prefix + "read", read)
        told(prefix + "draw", drawn)
        told(prefix + "draw again", again)
    }

    @MainActor
    func testFiveHundredRows() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IR_MEASURE"] != nil, "a measurement, run by hand")
        try measure(first: json(500, note: "a"), second: json(500, note: "b"), root: Route("mailbox"))
    }

    @MainActor
    func testFiveHundredInboxRows() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IR_MEASURE"] != nil, "a measurement, run by hand")
        try measure(prefix: "inbox ", first: inboxJSON(500, note: "a"), second: inboxJSON(500, note: "b"),
                    root: Route("mailbox", ["member": "maya", "inbox": "support"]))
    }

    @MainActor
    func testFiveHundredStyledInboxRows() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IR_MEASURE"] != nil, "a measurement, run by hand")
        try measure(prefix: "styled ", first: styledInboxJSON(500, note: "a"), second: styledInboxJSON(500, note: "b"),
                    root: Route("mailbox", ["member": "maya", "inbox": "support"]))
    }
    @MainActor
    private func mailboxViews() -> Screens {
        var views = Screens()
        views.register("InboxSummary") { props, _ in
            HStack(spacing: 14) {
                Text("\(props["unread"])+").font(.system(.largeTitle, design: .rounded).bold())
                VStack(alignment: .leading, spacing: 2) {
                    Text("unread in \(props["inbox"])").font(.headline)
                    Text("\(props["showing"]) on this phone, more on the server").font(.subheadline)
                }
                Spacer()
                Image(systemName: "tray.full").font(.title2)
            }
            .padding(.vertical, 6)
        }
        return views
    }

    @MainActor
    private func measurePartial(prefix: String, initial: String, singleChange: String, allChange: String, root: Route, fixedHeight: CGFloat? = nil) throws {
        let host = AppHost(engine: FakeEngine(), root: root, views: mailboxViews(), store: { _ in AppHost.Store(database: "", endpoint: "") },
                           syncs: false, exchange: { _ in "200\n" }, clock: ManualClock(), reachability: ManualReachability())
        var drawn: [Double] = [], single: [Double] = [], all: [Double] = []
        let one = try Node(json: initial)
        let oneRowChanged = try Node(json: singleChange)
        let allRowsChanged = try Node(json: allChange)
        for turn in 0..<25 {
            autoreleasepool {
                let makeView: (Node) -> AnyView = { node in
                    if let fixedHeight {
                        AnyView(NodeView(node: node, route: host.root, host: host).frame(width: 390, height: fixedHeight))
                    } else {
                        AnyView(NodeView(node: node, route: host.root, host: host).frame(width: 390))
                    }
                }
                var hosting: NSHostingView<AnyView>!
                let drawing = milliseconds {
                    hosting = NSHostingView(rootView: makeView(one))
                    hosting.frame = NSRect(x: 0, y: 0, width: 390, height: fixedHeight ?? 800)
                    hosting.layoutSubtreeIfNeeded()
                }
                let redrawOne = milliseconds {
                    hosting.rootView = makeView(oneRowChanged)
                    hosting.layoutSubtreeIfNeeded()
                }
                let redrawAll = milliseconds {
                    hosting.rootView = makeView(allRowsChanged)
                    hosting.layoutSubtreeIfNeeded()
                }
                if turn >= 5 { drawn.append(drawing); single.append(redrawOne); all.append(redrawAll) }
            }
        }
        told(prefix + "draw", drawn)
        told(prefix + "draw 1", single)
        told(prefix + "draw all", all)
    }

    @MainActor
    func testFiveHundredMailboxList() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IR_MEASURE"] != nil, "a measurement, run by hand")
        try measurePartial(
            prefix: "list ",
            initial: mailboxListJSON(500, noteFor: { _ in "a" }, unreadCount: 167),
            singleChange: mailboxListJSON(500, noteFor: { $0 == 0 ? "b" : "a" }, unreadCount: 166),
            allChange: mailboxListJSON(500, noteFor: { _ in "c" }, unreadCount: 165),
            root: Route("mailbox", ["member": "maya", "inbox": "support"]),
            fixedHeight: 800
        )
    }

    @MainActor
    func testFiveHundredSectionedList() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IR_MEASURE"] != nil, "a measurement, run by hand")
        try measurePartial(
            prefix: "section ",
            initial: sectionedListJSON(500, noteFor: { _ in "a" }),
            singleChange: sectionedListJSON(500, noteFor: { $0 == 0 ? "b" : "a" }),
            allChange: sectionedListJSON(500, noteFor: { _ in "c" }),
            root: Route("mailbox", ["member": "maya", "inbox": "support"]),
            fixedHeight: 800
        )
    }

    @MainActor
    func testFiveHundredMixedInboxStack() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IR_MEASURE"] != nil, "a measurement, run by hand")
        try measurePartial(
            prefix: "mixed ",
            initial: mixedInboxStackJSON(500, noteFor: { _ in "a" }, unreadCount: 167),
            singleChange: mixedInboxStackJSON(500, noteFor: { $0 == 0 ? "b" : "a" }, unreadCount: 166),
            allChange: mixedInboxStackJSON(500, noteFor: { _ in "c" }, unreadCount: 165),
            root: Route("mailbox", ["member": "maya", "inbox": "support"])
        )
    }
    #endif
}
