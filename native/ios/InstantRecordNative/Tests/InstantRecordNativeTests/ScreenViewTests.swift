import SwiftUI
import XCTest
@testable import InstantRecordNative

final class ScreenViewTests: XCTestCase {
    private static func makeNode(
        _ kind: String,
        id: String = "",
        text: String = "",
        action: String = "",
        params: [String: String] = [:],
        args: [String: String] = [:],
        props: [String: String] = [:],
        children: [Node] = []
    ) -> Node {
        Node(kind: kind, id: id, text: text, action: action, params: params, args: args, props: props, children: children)
    }

    private func makeHost(views: Screens = Screens(), engine: FakeEngine = FakeEngine()) -> AppHost {
        AppHost(
            engine: engine,
            root: Route("mailbox", ["member": "maya", "inbox": "support"]),
            views: views,
            store: { _ in AppHost.Store(database: "", endpoint: "") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
    }

    #if os(macOS)
    @MainActor
    private func hostInWindow<V: View>(_ view: V, width: CGFloat = 390, height: CGFloat = 600) -> (window: NSWindow, hosting: NSHostingView<AnyView>) {
        let hosting = NSHostingView(rootView: AnyView(view.frame(width: width)))
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        hosting.layoutSubtreeIfNeeded()
        return (window, hosting)
    }

    @MainActor
    private func render<V: View>(_ view: V, width: CGFloat = 390, height: CGFloat? = nil) -> CGImage? {
        let sized: AnyView = if let height {
            AnyView(view.frame(width: width, height: height))
        } else {
            AnyView(view.frame(width: width))
        }
        return ImageRenderer(content: sized).cgImage
    }
    #endif

    // MARK: - Moment

    private static func expectedMoment(_ date: Date, sameDay: Bool, calendar: Calendar) -> String {
        let locale = calendar.locale ?? Locale.current
        if sameDay {
            return Date.FormatStyle(
                date: .omitted,
                time: .shortened,
                locale: locale,
                calendar: calendar,
                timeZone: calendar.timeZone
            ).format(date)
        }
        return Date.FormatStyle(
            locale: locale,
            calendar: calendar,
            timeZone: calendar.timeZone
        ).month(.abbreviated).day().format(date)
    }

    func testMomentDateMatchesISO8601FormatterAcrossStandardAndEdgeForms() {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let whole = ISO8601DateFormatter()

        let samples = [
            "2026-11-19T06:21:00Z",
            "2026-11-19T06:21:00z",
            "2026-11-19T06:21:00.1Z",
            "2026-11-19T06:21:00.05Z",
            "2026-11-19T06:21:00.123Z",
            "2026-11-19T06:21:00.123456Z",
            "2026-11-19T06:21:00.123999Z",
            "2026-11-19T06:21:00.123456789Z",
            "2026-11-19T06:21:00.000000Z",
            "2026-11-19T06:21:00+02:30",
            "2026-11-19T06:21:00.5-05:00",
            "2026-11-19T06:21:00+00:00",
            "2026-11-19T06:21:00-00:00",
            "2026-11-19T06:21:00+23:59",
            "2026-11-19T06:21:00+0000",
            "2026-11-19T06:21:00+05",
            "2024-02-29T12:34:56.789Z",
            "2000-02-29T00:00:00Z",
            "1900-02-28T23:59:59Z",
            "2100-03-01T00:00:00Z",
            "1970-01-01T00:00:00Z",
            "1969-12-31T23:59:59.500Z",
            "1582-10-04T00:00:00Z",
            "2026-11-19T06:21:00.1234567890Z",
            "1900-02-29T00:00:00Z",
            "2026-02-29T00:00:00Z",
            "2026-04-31T00:00:00Z",
            "2026-11-19T06:21:00+24:00",
            "2026-11-19T06:21:00+00:60",
            "2026-11-19T06:21:00Z!",
        ]

        for sample in samples {
            let expected = fractional.date(from: sample) ?? whole.date(from: sample)
            let actual = Moment.date(sample)
            XCTAssertNotNil(actual, "Expected valid date for \(sample)")
            XCTAssertEqual(actual, expected, "Mismatch for \(sample)")
        }
    }

    func testMomentDateASCIIEdgeCasesOffsetsFractionalSecondsAndLeapYears() throws {
        // Offsets resolving to the exact same instant as 2026-11-19T06:21:00Z.
        let reference = try XCTUnwrap(Moment.date("2026-11-19T06:21:00Z"))
        for equivalent in [
            "2026-11-19T06:21:00z",
            "2026-11-19T06:21:00+00:00",
            "2026-11-19T06:21:00-00:00",
            "2026-11-19T08:51:00+02:30",
            "2026-11-19T01:21:00-05:00",
            "2026-11-20T06:20:00+23:59",
            "2026-11-18T06:22:00-23:59",
        ] {
            XCTAssertEqual(Moment.date(equivalent), reference, "Offset mismatch for \(equivalent)")
        }

        // Fractional seconds (1..9 digits truncate to milliseconds; 10+ digits use fallback parser).
        let base = reference.timeIntervalSince1970
        for (iso, expectedDelta) in [
            ("2026-11-19T06:21:00.1Z", 0.1),
            ("2026-11-19T06:21:00.05Z", 0.05),
            ("2026-11-19T06:21:00.007Z", 0.007),
            ("2026-11-19T06:21:00.123Z", 0.123),
            ("2026-11-19T06:21:00.123999999Z", 0.123),
            ("2026-11-19T06:21:00.987654321-04:00", 4 * 3600 + 0.987),
        ] {
            let parsed = try XCTUnwrap(Moment.date(iso), "Expected parse for \(iso)")
            XCTAssertEqual(parsed.timeIntervalSince1970, base + expectedDelta, accuracy: 0.0001, "Fractional mismatch for \(iso)")
        }

        // Leap years (divisible by 400, divisible by 4 not 100) vs century non-leap years (1900, 2100).
        let leap2000Feb28 = try XCTUnwrap(Moment.date("2000-02-28T00:00:00Z"))
        let leap2000Feb29 = try XCTUnwrap(Moment.date("2000-02-29T00:00:00Z"))
        let leap2000Mar01 = try XCTUnwrap(Moment.date("2000-03-01T00:00:00Z"))
        XCTAssertEqual(leap2000Feb29.timeIntervalSince(leap2000Feb28), 86_400)
        XCTAssertEqual(leap2000Mar01.timeIntervalSince(leap2000Feb29), 86_400)

        let leap2024Feb28 = try XCTUnwrap(Moment.date("2024-02-28T00:00:00Z"))
        let leap2024Mar01 = try XCTUnwrap(Moment.date("2024-03-01T00:00:00Z"))
        XCTAssertEqual(leap2024Mar01.timeIntervalSince(leap2024Feb28), 2 * 86_400)

        let nonLeap1900Feb28 = try XCTUnwrap(Moment.date("1900-02-28T00:00:00Z"))
        let nonLeap1900Mar01 = try XCTUnwrap(Moment.date("1900-03-01T00:00:00Z"))
        XCTAssertEqual(nonLeap1900Mar01.timeIntervalSince(nonLeap1900Feb28), 86_400)

        let nonLeap2100Feb28 = try XCTUnwrap(Moment.date("2100-02-28T00:00:00Z"))
        let nonLeap2100Mar01 = try XCTUnwrap(Moment.date("2100-03-01T00:00:00Z"))
        XCTAssertEqual(nonLeap2100Mar01.timeIntervalSince(nonLeap2100Feb28), 86_400)

        // Non-leap Feb 29 and ISO 24:00 end-of-day are rejected by the ASCII fast path and fall back to ISO8601DateFormatter.
        let fallbackFormatter = ISO8601DateFormatter()
        for fallbackSample in ["1900-02-29T00:00:00Z", "2026-02-29T00:00:00Z", "2026-11-19T24:00:00Z"] {
            XCTAssertEqual(Moment.date(fallbackSample), fallbackFormatter.date(from: fallbackSample), "Fallback mismatch for \(fallbackSample)")
        }
    }

    func testMomentDateRejectsInvalidStrings() {
        let invalid = [
            "",
            "soon",
            "not-a-date",
            "2026-11-19",
            "2026-11-19 06:21:00Z",
            "2026-11-19T06:21:00.Z",
            "2026-11-19T06:21:60Z",
            "2026-11-19T25:00:00Z",
            "2026-11-19T06:21:00",
            "2026-11-19t06:21:00Z",
            "2026-11-19T06:21:00.123",
            "2026-13-01T00:00:00Z",
            "2026-00-10T00:00:00Z",
        ]
        for sample in invalid {
            XCTAssertNil(Moment.date(sample), "Expected nil for \(sample)")
            XCTAssertEqual(sample, Moment.written(sample), "Invalid input must be returned verbatim for \(sample)")
        }
    }

    func testMomentWrittenFormatsSameDayAndOtherDayWithExplicitCalendarAndNow() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let now = try XCTUnwrap(Moment.date("2026-11-19T12:00:00Z"))

        let sameDay = try XCTUnwrap(Moment.date("2026-11-19T06:21:00.123456Z"))
        let otherDay = try XCTUnwrap(Moment.date("2026-01-07T12:00:00.123456Z"))
        let withOffsetSameDay = try XCTUnwrap(Moment.date("2026-11-19T08:21:00+02:00"))
        let withOffsetPriorDay = try XCTUnwrap(Moment.date("2026-11-19T01:00:00+03:00")) // 2026-11-18T22:00:00Z

        XCTAssertEqual(
            Self.expectedMoment(sameDay, sameDay: true, calendar: utc),
            Moment.written("2026-11-19T06:21:00.123456Z", now: now, calendar: utc)
        )
        XCTAssertEqual(
            Self.expectedMoment(otherDay, sameDay: false, calendar: utc),
            Moment.written("2026-01-07T12:00:00.123456Z", now: now, calendar: utc)
        )
        XCTAssertEqual(
            Self.expectedMoment(withOffsetSameDay, sameDay: true, calendar: utc),
            Moment.written("2026-11-19T08:21:00+02:00", now: now, calendar: utc)
        )
        XCTAssertEqual(
            Self.expectedMoment(withOffsetPriorDay, sameDay: false, calendar: utc),
            Moment.written("2026-11-19T01:00:00+03:00", now: now, calendar: utc)
        )

        // Switching calendar timezone with the same `now` must refresh both day bounds and formatter timezone.
        var utcUS = utc
        utcUS.locale = Locale(identifier: "en_US")
        var tokyoUS = Calendar(identifier: .gregorian)
        tokyoUS.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        tokyoUS.locale = Locale(identifier: "en_US")

        let tokyoNow = try XCTUnwrap(Moment.date("2026-11-19T16:00:00Z")) // 2026-11-20 01:00 JST
        let jstSameDayISO = "2026-11-19T15:30:00Z" // 2026-11-20 00:30 JST (same day in both UTC and JST, different hours)
        let jstOtherDayISO = "2026-11-19T14:30:00Z" // 2026-11-19 23:30 JST (same day in UTC, previous day in JST)
        let jstSameDayDate = try XCTUnwrap(Moment.date(jstSameDayISO))
        let jstOtherDayDate = try XCTUnwrap(Moment.date(jstOtherDayISO))

        // Prime cache with UTC, then switch to Tokyo.
        let utcSameDayText = Moment.written(jstSameDayISO, now: tokyoNow, calendar: utcUS)
        let tokyoSameDayText = Moment.written(jstSameDayISO, now: tokyoNow, calendar: tokyoUS)
        XCTAssertEqual(utcSameDayText, Self.expectedMoment(jstSameDayDate, sameDay: true, calendar: utcUS))
        XCTAssertEqual(tokyoSameDayText, Self.expectedMoment(jstSameDayDate, sameDay: true, calendar: tokyoUS))
        XCTAssertNotEqual(utcSameDayText, tokyoSameDayText)

        let utcOtherDayText = Moment.written(jstOtherDayISO, now: tokyoNow, calendar: utcUS)
        let tokyoOtherDayText = Moment.written(jstOtherDayISO, now: tokyoNow, calendar: tokyoUS)
        XCTAssertEqual(utcOtherDayText, Self.expectedMoment(jstOtherDayDate, sameDay: true, calendar: utcUS))
        XCTAssertEqual(tokyoOtherDayText, Self.expectedMoment(jstOtherDayDate, sameDay: false, calendar: tokyoUS))
        XCTAssertNotEqual(utcOtherDayText, tokyoOtherDayText)

        // Exact midnight boundaries (interval.start inclusive, interval.end exclusive),
        // DST 23h/25h days (including the 25th hour and 1s before start/end), and backward cache invalidation.
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!
        for (nowISO, beforeStartISO, startISO, lastSecondISO, endISO) in [
            (
                "2026-03-08T12:00:00-04:00",
                "2026-03-07T23:59:59-05:00",
                "2026-03-08T00:00:00-05:00",
                "2026-03-08T23:59:59-04:00",
                "2026-03-09T00:00:00-04:00"
            ), // 23h spring-forward
            (
                "2026-11-01T12:00:00-05:00",
                "2026-10-31T23:59:59-04:00",
                "2026-11-01T00:00:00-04:00",
                "2026-11-01T23:59:59-05:00",
                "2026-11-02T00:00:00-05:00"
            ), // 25h fall-back (lastSecondISO is in the 25th hour)
        ] {
            let ref = try XCTUnwrap(Moment.date(nowISO))
            let beforeStart = try XCTUnwrap(Moment.date(beforeStartISO))
            let start = try XCTUnwrap(Moment.date(startISO))
            let lastSecond = try XCTUnwrap(Moment.date(lastSecondISO))
            let end = try XCTUnwrap(Moment.date(endISO))
            XCTAssertEqual(Self.expectedMoment(beforeStart, sameDay: false, calendar: ny), Moment.written(beforeStartISO, now: ref, calendar: ny))
            XCTAssertEqual(Self.expectedMoment(start, sameDay: true, calendar: ny), Moment.written(startISO, now: ref, calendar: ny))
            XCTAssertEqual(Self.expectedMoment(lastSecond, sameDay: true, calendar: ny), Moment.written(lastSecondISO, now: ref, calendar: ny))
            XCTAssertEqual(Self.expectedMoment(end, sameDay: false, calendar: ny), Moment.written(endISO, now: ref, calendar: ny))
        }

        // Stepping `now` backward on the same cached calendar must invalidate `now < dayStart`.
        let earlierRef = try XCTUnwrap(Moment.date("2026-10-31T12:00:00-04:00"))
        let oct31ISO = "2026-10-31T08:15:00-04:00"
        let nov01ISO = "2026-11-01T08:15:00-05:00"
        let oct31Date = try XCTUnwrap(Moment.date(oct31ISO))
        let nov01Date = try XCTUnwrap(Moment.date(nov01ISO))
        XCTAssertEqual(Self.expectedMoment(oct31Date, sameDay: true, calendar: ny), Moment.written(oct31ISO, now: earlierRef, calendar: ny))
        XCTAssertEqual(Self.expectedMoment(nov01Date, sameDay: false, calendar: ny), Moment.written(nov01ISO, now: earlierRef, calendar: ny))
    }

    func testMomentWrittenInvalidatesCacheWhenCalendarIdentifierChanges() throws {
        let locale = Locale(identifier: "en_US")
        let utc = TimeZone(identifier: "UTC")!

        var gregorian = Calendar(identifier: .gregorian)
        gregorian.locale = locale
        gregorian.timeZone = utc

        var islamic = Calendar(identifier: .islamicCivil)
        islamic.locale = locale
        islamic.timeZone = utc

        let now = try XCTUnwrap(Moment.date("2026-11-19T12:00:00Z"))
        let otherDayISO = "2026-01-07T12:00:00Z"
        let otherDay = try XCTUnwrap(Moment.date(otherDayISO))

        let gregorianText = Moment.written(otherDayISO, now: now, calendar: gregorian)
        let islamicText = Moment.written(otherDayISO, now: now, calendar: islamic)
        let gregorianAgain = Moment.written(otherDayISO, now: now, calendar: gregorian)

        XCTAssertEqual(gregorianText, Self.expectedMoment(otherDay, sameDay: false, calendar: gregorian))
        XCTAssertEqual(islamicText, Self.expectedMoment(otherDay, sameDay: false, calendar: islamic))
        XCTAssertNotEqual(gregorianText, islamicText, "Switching calendar.identifier with identical locale and timeZone must invalidate cached formatters")
        XCTAssertEqual(gregorianAgain, gregorianText)
    }

    func testMomentIsThreadSafeUnderConcurrentFallbackParsingAndCalendarSwitches() async throws {
        let samples = [
            "2026-11-19T06:21:00.123456Z",
            "2026-11-19T06:21:00+05",
            "2026-11-19T06:21:00.1234567890Z",
            "1582-10-04T00:00:00Z",
        ]
        let zones = [
            TimeZone(identifier: "UTC")!,
            TimeZone(identifier: "America/New_York")!,
            TimeZone(identifier: "Asia/Tokyo")!,
        ]
        let ref = try XCTUnwrap(Moment.date("2026-11-19T12:00:00Z"))

        await withTaskGroup(of: Bool.self) { group in
            for idx in 0..<60 {
                let sample = samples[idx % samples.count]
                let zone = zones[idx % zones.count]
                group.addTask {
                    var cal = Calendar(identifier: .gregorian)
                    cal.timeZone = zone
                    guard let date = Moment.date(sample) else { return false }
                    let expected = Self.expectedMoment(date, sameDay: cal.isDate(date, inSameDayAs: ref), calendar: cal)
                    return Moment.written(sample, now: ref, calendar: cal) == expected
                }
            }
            for await ok in group {
                XCTAssertTrue(ok)
            }
        }
    }

    // MARK: - RowNodeView & NodeView

    func testRowNodeViewPartitionHandlesSwipeFreeLeadingTrailingInterleavedAndLeadingIndexZero() {
        // Swipe-free rows return nil (zero-allocation fast path).
        XCTAssertNil(RowNodeView.partition([]))
        XCTAssertNil(RowNodeView.partition([
            Self.makeNode("text", id: "a", text: "One"),
            Self.makeNode("text", text: "Two"),
        ]))

        // Trailing-only swipe (default edge when omitted, plus explicit trailing edge).
        let trailingOnly = RowNodeView.partition([
            Self.makeNode("text", id: "title", text: "Subject"),
            Self.makeNode("text", text: "Preview"),
            Self.makeNode("swipe", id: "sw-archive", text: "Archive", action: "archive"),
        ])
        XCTAssertEqual(trailingOnly, RowNodeView.SwipePartition(
            content: [KeyedIndex(id: "title", index: 0), KeyedIndex(id: "#1", index: 1)],
            trailing: [KeyedIndex(id: "sw-archive", index: 2)],
            leading: []
        ))

        // Leading-only swipe.
        let leadingOnly = RowNodeView.partition([
            Self.makeNode("text", text: "Hello"),
            Self.makeNode("swipe", text: "Read", action: "read", props: ["edge": "leading"]),
        ])
        XCTAssertEqual(leadingOnly, RowNodeView.SwipePartition(
            content: [KeyedIndex(id: "#0", index: 0)],
            trailing: [],
            leading: [KeyedIndex(id: "#1", index: 1)]
        ))

        // Interleaved content + both swipe edges + swipe at index 0.
        let mixed = RowNodeView.partition([
            Self.makeNode("swipe", id: "lead-0", text: "Pin", action: "pin", props: ["edge": "leading"]),
            Self.makeNode("text", id: "row-head", text: "Header"),
            Self.makeNode("swipe", text: "Archive", action: "archive"),
            Self.makeNode("text", text: "Body"),
            Self.makeNode("swipe", id: "lead-4", text: "Snooze", action: "snooze", props: ["edge": "leading"]),
            Self.makeNode("swipe", id: "trail-5", text: "Mute", action: "mute", props: ["edge": "trailing"]),
        ])
        XCTAssertEqual(mixed, RowNodeView.SwipePartition(
            content: [KeyedIndex(id: "row-head", index: 1), KeyedIndex(id: "#3", index: 3)],
            trailing: [KeyedIndex(id: "#2", index: 2), KeyedIndex(id: "trail-5", index: 5)],
            leading: [KeyedIndex(id: "lead-0", index: 0), KeyedIndex(id: "lead-4", index: 4)]
        ))
    }

    func testRowNodeViewPartitionIsCallableFromNonisolatedContext() async {
        let nodes = [
            Self.makeNode("text", id: "subject", text: "Hello"),
            Self.makeNode("swipe", id: "archive", text: "Archive", action: "archive"),
        ]
        let partition = await Task.detached {
            RowNodeView.partition(nodes)
        }.value
        XCTAssertEqual(partition, RowNodeView.SwipePartition(
            content: [KeyedIndex(id: "subject", index: 0)],
            trailing: [KeyedIndex(id: "archive", index: 1)],
            leading: []
        ))
    }

    #if os(macOS)
    @MainActor
    func testRowsRenderPlainLinkedSwipeEdgesAndInboxShape() {
        let host = makeHost()

        let oneLineRow = Self.makeNode("row", id: "one-line", children: [
            Self.makeNode("text", text: "Single line"),
        ])
        let plainRow = Self.makeNode("row", id: "plain-row", children: [
            Self.makeNode("text", text: "One"),
            Self.makeNode("text", text: "Two", props: ["tone": "secondary"]),
        ])
        let linkedRow = Self.makeNode("row", id: "linked-row", params: ["id": "42"], props: ["link": "thread"], children: [
            Self.makeNode("text", text: "Open thread", props: ["style": "headline"]),
        ])
        let trailingSwipeRow = Self.makeNode("row", id: "trailing-swipe", children: [
            Self.makeNode("text", text: "Trailing only"),
            Self.makeNode("swipe", text: "Archive", action: "archive", args: ["id": "1"], props: ["role": "destructive", "image": "archive"]),
        ])
        let leadingSwipeRow = Self.makeNode("row", id: "leading-swipe", children: [
            Self.makeNode("text", text: "Leading only"),
            Self.makeNode("swipe", text: "Read", action: "read", args: ["id": "2"], props: ["edge": "leading", "image": "read"]),
        ])
        let bothSwipesRow = Self.makeNode("row", id: "both-swipes", children: [
            Self.makeNode("text", text: "Before swipe"),
            Self.makeNode("swipe", text: "Read", action: "read", props: ["edge": "leading"]),
            Self.makeNode("text", text: "After swipe", props: ["tone": "secondary"]),
            Self.makeNode("swipe", text: "Archive", action: "archive", props: ["edge": "trailing", "role": "destructive"]),
        ])
        let inboxRow = Self.makeNode("row", id: "inbox-row", params: ["member": "maya", "inbox": "support", "thread": "m9"], props: ["link": "thread"], children: [
            Self.makeNode("stack", props: ["axis": "horizontal"], children: [
                Self.makeNode("image", text: "unread", props: ["tone": "accent"]),
                Self.makeNode("text", text: "Sam Ortiz", props: ["style": "headline", "lines": "1"]),
                Self.makeNode("spacer"),
                Self.makeNode("date", text: "2026-11-19T06:21:00.123456Z", props: ["style": "caption", "tone": "secondary"]),
            ]),
            Self.makeNode("text", text: "Quarterly review", props: ["lines": "1"]),
            Self.makeNode("text", text: "Everything is ready for tomorrow.", props: ["style": "subheadline", "tone": "secondary", "lines": "2"]),
            Self.makeNode("swipe", text: "Archive", action: "archive", args: ["id": "m9"], props: ["role": "destructive", "image": "archive"]),
        ])

        for row in [oneLineRow, plainRow, trailingSwipeRow, leadingSwipeRow, bothSwipesRow] {
            XCTAssertNotNil(render(NodeView(node: row, route: host.root, host: host)), "Expected row \(row.id) to render")
        }

        // Linked rows and Inbox rows lay out cleanly in a NavigationStack.
        for row in [linkedRow, inboxRow] {
            let (win, hosting) = hostInWindow(NavigationStack { NodeView(node: row, route: host.root, host: host) }, height: 140)
            defer { win.orderOut(nil) }
            XCTAssertGreaterThan(hosting.fittingSize.height, 0, "Expected linked row \(row.id) to lay out")
        }

        // Partitioning a row with swipe children preserves content children both before and after the swipe.
        let (oneWin, oneHost) = hostInWindow(NodeView(node: trailingSwipeRow, route: host.root, host: host), height: 120)
        defer { oneWin.orderOut(nil) }
        let (twoWin, twoHost) = hostInWindow(NodeView(node: bothSwipesRow, route: host.root, host: host), height: 120)
        defer { twoWin.orderOut(nil) }
        XCTAssertGreaterThan(twoHost.fittingSize.height, oneHost.fittingSize.height)
    }

    // MARK: - TextNodeView

    @MainActor
    func testTextNodeViewCoversStylesTonesLineLimitsAndWithOverrides() {
        let host = makeHost()
        let styles = ["", "body", "title", "headline", "subheadline", "caption", "unknown"]
        let tones = ["", "primary", "secondary", "accent"]
        var customTheme = Theme.cora
        customTheme.titleFont = "HelveticaNeue-Bold"
        customTheme.uiFont = "HelveticaNeue"
        customTheme.readingFont = "Georgia"

        var children: [Node] = []
        for style in styles {
            for tone in tones {
                children.append(Self.makeNode(
                    "text",
                    text: "Sample \(style)-\(tone)",
                    props: ["style": style, "tone": tone, "lines": "2"]
                ))
            }
        }

        let overrides = [
            "font title2",
            "design monospaced",
            "color orange",
            "lines 3",
            "face title",
            "face ui",
            "face reading",
            "when compact font caption\nwhen compact design serif\nwhen compact color red\nwhen compact lines 1",
            "font headline\ndesign rounded\ncolor tint\nlines 1",
        ]
        for rawWith in overrides {
            children.append(Self.makeNode(
                "text",
                text: "Override \(rawWith)",
                props: ["style": "body", "tone": "secondary", "lines": "2", "with": rawWith]
            ))
        }

        let stack = Self.makeNode("stack", children: children)
        XCTAssertNotNil(render(NodeView(node: stack, route: host.root, host: host).environment(\.theme, .system), height: 800))
        XCTAssertNotNil(render(NodeView(node: stack, route: host.root, host: host).environment(\.theme, customTheme), height: 800))

        // `lines` prop clamps multi-line text height, and `with: "lines 1"` overrides a larger `lines` prop.
        let longCopy = String(repeating: "SwiftUI wraps long paragraphs across several lines. ", count: 6)
        let unlimited = Self.makeNode("text", text: longCopy)
        let oneLine = Self.makeNode("text", text: longCopy, props: ["lines": "1"])
        let overriddenToOne = Self.makeNode("text", text: longCopy, props: ["lines": "4", "with": "lines 1"])

        let (uWin, uHost) = hostInWindow(NodeView(node: unlimited, route: host.root, host: host), width: 180, height: 400)
        defer { uWin.orderOut(nil) }
        let (oWin, oHost) = hostInWindow(NodeView(node: oneLine, route: host.root, host: host), width: 180, height: 400)
        defer { oWin.orderOut(nil) }
        let (wWin, wHost) = hostInWindow(NodeView(node: overriddenToOne, route: host.root, host: host), width: 180, height: 400)
        defer { wWin.orderOut(nil) }

        XCTAssertGreaterThan(uHost.fittingSize.height, oHost.fittingSize.height)
        XCTAssertEqual(oHost.fittingSize.height, wHost.fittingSize.height, accuracy: 1.0)
    }

    // MARK: - StackNodeView

    @MainActor
    func testStackNodeViewRendersVerticalAndHorizontalAxes() {
        let host = makeHost()
        let vertical = Self.makeNode("stack", children: [
            Self.makeNode("text", text: "Top"),
            Self.makeNode("text", text: "Bottom", props: ["tone": "secondary"]),
        ])
        let horizontal = Self.makeNode("stack", props: ["axis": "horizontal"], children: [
            Self.makeNode("image", text: "inbox", props: ["tone": "accent"]),
            Self.makeNode("text", text: "Left", props: ["style": "headline"]),
            Self.makeNode("spacer"),
            Self.makeNode("date", text: "2026-11-19T06:21:00Z", props: ["style": "caption", "tone": "secondary"]),
        ])

        let (vWin, vHost) = hostInWindow(NodeView(node: vertical, route: host.root, host: host), height: 120)
        defer { vWin.orderOut(nil) }
        let (hWin, hHost) = hostInWindow(NodeView(node: horizontal, route: host.root, host: host), height: 120)
        defer { hWin.orderOut(nil) }

        XCTAssertGreaterThan(vHost.fittingSize.height, hHost.fittingSize.height)
        XCTAssertNotNil(render(NodeView(node: vertical, route: host.root, host: host)))
        XCTAssertNotNil(render(NodeView(node: horizontal, route: host.root, host: host)))
    }

    // MARK: - Date, Image, Unregistered Swift & Unknown Nodes

    @MainActor
    func testDateImageAndUnregisteredSwiftNodesRender() {
        let host = makeHost()
        let validDate = Self.makeNode("date", text: "2026-11-19T06:21:00.123456Z", props: ["style": "caption", "tone": "secondary"])
        let invalidDate = Self.makeNode("date", text: "yesterday", props: ["style": "", "tone": "accent"])
        let spokenImage = Self.makeNode("image", text: "unread", props: ["tone": "accent"])
        let decorativeImage = Self.makeNode("image", text: "star.fill", props: ["with": "color yellow"])
        let missingSwift = Self.makeNode("swift", text: "NotRegisteredView")
        let unknown = Self.makeNode("nonexistent_kind")

        XCTAssertEqual("No Swift view is registered as NotRegisteredView", NodeView.unregistered("NotRegisteredView"))
        XCTAssertNotNil(render(NodeView(node: validDate, route: host.root, host: host)))
        XCTAssertNotNil(render(NodeView(node: invalidDate, route: host.root, host: host)))
        XCTAssertNotNil(render(NodeView(node: spokenImage, route: host.root, host: host)))
        XCTAssertNotNil(render(NodeView(node: decorativeImage, route: host.root, host: host)))
        XCTAssertNotNil(render(NodeView(node: missingSwift, route: host.root, host: host)))
        XCTAssertNil(ImageRenderer(content: NodeView(node: unknown, route: host.root, host: host)).cgImage)
    }

    // MARK: - PageNodeView

    @MainActor
    func testPageNodeViewCoversFullBleedPaddedToolbarAndBottomBarIdleState() throws {
        let host = makeHost()

        let fullBleedScreen = Self.makeNode("screen", children: [
            Self.makeNode("navigation", props: ["title": "Support"], children: [
                Self.makeNode("list", props: ["refresh": "true"], children: [
                    Self.makeNode("section", text: "Open", children: [
                        Self.makeNode("row", id: "r1", children: [
                            Self.makeNode("text", text: "Row 1"),
                        ]),
                    ]),
                ]),
                Self.makeNode("toolbar", children: [
                    Self.makeNode("button", text: "Inboxes", props: ["image": "person", "position": "leading"], children: [
                        Self.makeNode("item", text: "Support", params: ["inbox": "support"], props: ["replace": "mailbox", "selected": "true"]),
                        Self.makeNode("item", text: "Billing", params: ["inbox": "billing"], props: ["replace": "mailbox"]),
                    ]),
                    Self.makeNode("button", text: "Compose", action: "compose", props: ["image": "compose", "position": "trailing"]),
                ]),
            ]),
        ])

        let paddedWithBottomBar = Self.makeNode("navigation", props: ["title": "Feedback"], children: [
            Self.makeNode("text", text: "Share a note with the team."),
            Self.makeNode("bottom", children: [
                Self.makeNode("field", text: "   ", props: ["name": "note", "label": "What should we know?", "multiline": "true"]),
                Self.makeNode("button", text: "Send", action: "send", props: ["image": "send"]),
            ]),
        ])

        XCTAssertNotNil(render(NodeView(node: fullBleedScreen, route: host.root, host: host, first: true), height: 500))

        // Whitespace-only field keeps the bottom bar button idle (disabled),
        // then non-blank text enables it and updates the rendered bar.
        let idleImage = try XCTUnwrap(render(
            NodeView(node: paddedWithBottomBar, route: host.root, host: host, first: false).environment(\.theme, .cora),
            height: 400
        ))
        let (win, hosting) = hostInWindow(
            NodeView(node: paddedWithBottomBar, route: host.root, host: host, first: false).environment(\.theme, .cora),
            height: 400
        )
        defer { win.orderOut(nil) }
        XCTAssertGreaterThan(hosting.fittingSize.height, 0)

        host.typed[host.root] = ["note": "Looks great!"]
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        hosting.layoutSubtreeIfNeeded()

        let activeImage = try XCTUnwrap(render(
            NodeView(node: paddedWithBottomBar, route: host.root, host: host, first: false).environment(\.theme, .cora),
            height: 400
        ))
        XCTAssertNotEqual(idleImage.dataProvider?.data as Data?, activeImage.dataProvider?.data as Data?, "Enabling the bottom bar Send button should change its rendered appearance")
    }

    // MARK: - AppView & AppBanners

    @MainActor
    func testAppViewAndAppBannersSmokeRenderAcrossStates() throws {
        let engine = FakeEngine()
        let host = makeHost(engine: engine)
        host.start()
        host.settle()

        // Loaded AppView with both system and Cora themes.
        let (sysWin, sysHost) = hostInWindow(AppView(host: host, waiting: "Getting your mail", theme: .system), height: 500)
        defer { sysWin.orderOut(nil) }
        XCTAssertGreaterThan(sysHost.fittingSize.height, 0)

        let (coraWin, coraHost) = hostInWindow(AppView(host: host, waiting: "Getting your mail", theme: .cora), height: 500)
        defer { coraWin.orderOut(nil) }
        XCTAssertGreaterThan(coraHost.fittingSize.height, 0)

        // AppBanners renders empty when there is no status message and no notices.
        XCTAssertNil(render(AppBanners(host: host, theme: .system)))

        // Trigger a tap error so AppBanners renders the failed status banner.
        engine.raises = ["action"]
        host.perform("archive", args: ["id": "m1"], on: host.root)
        host.settle()
        XCTAssertFalse(host.status.error.isEmpty)
        XCTAssertNotNil(render(AppBanners(host: host, theme: .cora)))
        let (errWin, errHost) = hostInWindow(AppBanners(host: host, theme: .cora), height: 120)
        defer { errWin.orderOut(nil) }
        XCTAssertGreaterThan(errHost.fittingSize.height, 0)

        // Offline status banner renders cleanly.
        let offlineClock = ManualClock()
        let offlineHost = AppHost(
            engine: FakeEngine(),
            root: Route("mailbox", ["member": "maya", "inbox": "support"]),
            store: { _ in AppHost.Store(database: "/tmp/offline-banner.sqlite3", endpoint: "http://example.test/offline") },
            exchange: { _ in Transport.offline },
            clock: offlineClock,
            reachability: ManualReachability()
        )
        offlineHost.start()
        offlineHost.settle()
        offlineClock.fire()
        offlineHost.settle()
        XCTAssertTrue(offlineHost.status.offline)
        XCTAssertNotNil(render(AppBanners(host: offlineHost, theme: .system)))

        // Hydrate notices on boot so AppBanners renders single-conflict, single-rejected, and multi-notice banners.
        for payload in [
            """
            {"ok":true,"notices":[{"id":"n1","kind":"conflict","record_type":"MailEntry","record_id":"m1","operation":"update","reason":"Conflict"}]}
            """,
            """
            {"ok":true,"notices":[{"id":"n2","kind":"rejected","record_type":"MailEntry","record_id":"m2","operation":"update","reason":"Rejected"}]}
            """,
            """
            {"ok":true,"notices":[
              {"id":"n1","kind":"conflict","record_type":"MailEntry","record_id":"m1","operation":"update","reason":"Conflict"},
              {"id":"n2","kind":"rejected","record_type":"MailEntry","record_id":"m2","operation":"update","reason":"Rejected"}
            ]}
            """,
        ] {
            let noticeEngine = FakeEngine()
            noticeEngine.noticesCount = 1
            noticeEngine.noticesResponses["list"] = payload
            let noticeHost = makeHost(engine: noticeEngine)
            noticeHost.start()
            noticeHost.settle()
            XCTAssertFalse(noticeHost.notices.isEmpty)
            XCTAssertNil(noticeHost.status.message)
            let noticesOnlyImage = try XCTUnwrap(render(AppBanners(host: noticeHost, theme: .system)))
            XCTAssertGreaterThan(noticesOnlyImage.height, 0)

            // Combining a status error with notices stacks both banners.
            noticeEngine.raises = ["action"]
            noticeHost.perform("archive", args: ["id": "m1"], on: noticeHost.root)
            noticeHost.settle()
            XCTAssertFalse(noticeHost.status.error.isEmpty)
            let bothBannersImage = try XCTUnwrap(render(AppBanners(host: noticeHost, theme: .cora)))
            XCTAssertGreaterThan(bothBannersImage.height, noticesOnlyImage.height)
        }
    }

    private struct SheetOpensProbe: View {
        @Environment(\.opens) private var opens
        let capture: (Opens) -> Void

        var body: some View {
            Color.clear
                .frame(width: 10, height: 10)
                .onAppear { capture(opens) }
        }
    }

    private final class SheetProbeEngine: Engine {
        private let base = FakeEngine()
        private let probeJSON = #"{"kind":"screen","id":"","text":"feedback","action":"","params":{},"args":{},"props":{},"children":[{"kind":"navigation","id":"","text":"","action":"","params":{},"args":{},"props":{"title":"Feedback"},"children":[{"kind":"text","id":"","text":"Body","action":"","params":{},"args":{},"props":{},"children":[]},{"kind":"swift","id":"","text":"SheetProbe","action":"","params":{},"args":{},"props":{},"children":[]}]}]}"#

        var calls: [String] {
            get { base.calls }
            set { base.calls = newValue }
        }

        func boot(database: String) -> Bool { base.boot(database: database) }
        func open(database: String) -> Bool { base.open(database: database) }
        func notice() -> String { base.notice() }
        func error() -> String { base.error() }
        func onExchange(_ answer: @escaping (String) -> String) { base.onExchange(answer) }

        func call(_ entry: String, _ input: String) -> String? {
            let fallback = base.call(entry, input)
            if entry == "render", input.contains("\"screen\":\"feedback\"") {
                return probeJSON
            }
            return fallback
        }
    }

    @MainActor
    func testSheetViewRegistersInitialRouteWithoutDoubleOpeningSoFirstPushedChildOpens() throws {
        let engine = SheetProbeEngine()
        var capturedOpens: Opens?
        var views = Screens()
        views.register("SheetProbe") { _, _ in SheetOpensProbe { capturedOpens = $0 } }

        let host = AppHost(
            engine: engine,
            root: Route("mailbox", ["member": "maya", "inbox": "support"]),
            views: views,
            store: { _ in AppHost.Store(database: "", endpoint: "") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        host.start()
        host.settle()

        let feedback = Route("feedback", ["member": "maya", "inbox": "support"])
        host.sheet = feedback
        host.settle()
        XCTAssertEqual(1, engine.calls.filter { $0.hasPrefix("action feedback") && $0.contains("open") }.count)

        engine.calls = []
        let (window, hosting) = hostInWindow(
            SheetView(route: feedback, host: host, site: nil, views: views, theme: .system),
            height: 400
        )
        defer { window.orderOut(nil) }
        host.settle()

        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("action ") }, "SheetView onAppear must register the initial route without double-firing open")
        XCTAssertEqual([], engine.calls.filter { $0.hasPrefix("render ") }, "SheetView onAppear must not trigger a redundant draw when host.sheet already holds the root route")
        let opens = try XCTUnwrap(capturedOpens, "SheetView should expose Opens to its root screen")

        let detail = Route("detail", ["id": "9"])
        engine.calls = []
        try XCTUnwrap(opens.push)(detail)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        host.settle()

        XCTAssertEqual(["action detail id=9 open"], engine.calls.filter { $0.hasPrefix("action ") })
        XCTAssertEqual(1, engine.calls.filter { $0.hasPrefix("render feedback") }.count, "Sheet root route must be rendered once per draw, not duplicated in showing")
        XCTAssertEqual(1, engine.calls.filter { $0.hasPrefix("render detail") }.count)
        XCTAssertNotNil(host.screens[detail])
    }

    private final class DetentsSheetEngine: Engine {
        private let base = FakeEngine()
        private let sheetJSON = #"{"kind":"screen","id":"","text":"options","action":"","params":{},"args":{},"props":{},"children":[{"kind":"navigation","id":"","text":"","action":"","params":{},"args":{},"props":{"title":"Options","with":"detents medium large"},"children":[{"kind":"text","id":"","text":"Pick one","action":"","params":{},"args":{},"props":{},"children":[]}]}]}"#

        func boot(database: String) -> Bool { base.boot(database: database) }
        func open(database: String) -> Bool { base.open(database: database) }
        func notice() -> String { base.notice() }
        func error() -> String { base.error() }
        func onExchange(_ answer: @escaping (String) -> String) { base.onExchange(answer) }

        func call(_ entry: String, _ input: String) -> String? {
            if entry == "render", input.contains("\"screen\":\"options\"") {
                return sheetJSON
            }
            return base.call(entry, input)
        }
    }

    @MainActor
    func testSheetViewRendersRubyScreenWithPresentationDetents() {
        let host = AppHost(
            engine: DetentsSheetEngine(),
            root: Route("mailbox", ["member": "maya", "inbox": "support"]),
            views: Screens(),
            store: { _ in AppHost.Store(database: "", endpoint: "") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        host.start()
        host.settle()

        let sheetRoute = Route("options")
        host.sheet = sheetRoute
        host.settle()
        XCTAssertNotNil(host.screens[sheetRoute])

        let (window, hosting) = hostInWindow(
            SheetView(route: sheetRoute, host: host, site: nil, views: Screens(), theme: .system),
            height: 400
        )
        defer { window.orderOut(nil) }
        XCTAssertGreaterThan(hosting.fittingSize.height, 0)
    }

    func testSearchableBarPromptAndClearPredicate() {
        XCTAssertEqual(SearchableBar.prompt(""), "Search")
        XCTAssertEqual(SearchableBar.prompt("Search catalog"), "Search catalog")

        XCTAssertTrue(SearchableBar.shouldPerformOnClear(from: "mug", to: "", committed: "mug", action: "find"))
        XCTAssertFalse(SearchableBar.shouldPerformOnClear(from: "mug", to: "", committed: "", action: "find"))
        XCTAssertFalse(SearchableBar.shouldPerformOnClear(from: "", to: "", committed: "mug", action: "find"))
        XCTAssertFalse(SearchableBar.shouldPerformOnClear(from: "mug", to: "mu", committed: "mug", action: "find"))
        XCTAssertFalse(SearchableBar.shouldPerformOnClear(from: "mug", to: "", committed: "mug", action: ""))
    }

    @MainActor
    func testNavigationScreenWithSearchBarRendersCleanly() {
        let host = makeHost()
        let route = Route("catalog")
        let fullBleedTree = Self.makeNode("screen", children: [
            Self.makeNode("navigation", props: ["title": "Catalog"], children: [
                Self.makeNode("search-bar", text: "Search catalog", action: "find", props: ["name": "q", "value": "mug"]),
                Self.makeNode("list", children: [
                    Self.makeNode("row", id: "1", children: [Self.makeNode("text", text: "Ceramic mug")]),
                ]),
            ]),
        ])
        XCTAssertNotNil(render(NodeView(node: fullBleedTree, route: route, host: host, first: true), height: 400))

        let paddedTree = Self.makeNode("navigation", props: ["title": "Catalog"], children: [
            Self.makeNode("search-bar", text: "Search catalog", action: "find", props: ["name": "q"]),
            Self.makeNode("text", text: "Ceramic mug"),
        ])
        let (window, hosting) = hostInWindow(
            NodeView(node: paddedTree, route: route, host: host, first: false),
            height: 400
        )
        defer { window.orderOut(nil) }
        XCTAssertGreaterThan(hosting.fittingSize.height, 0)
    }

    @MainActor
    func testNodeViewUpdatesWhenThemeEnvironmentChangesAndRendersMultipleSwipesPerEdge() throws {
        let host = makeHost()
        let node = Self.makeNode("row", id: "multi-swipe", children: [
            Self.makeNode("text", text: "Subject", props: ["style": "headline", "lines": "1"]),
            Self.makeNode("swipe", text: "Read", action: "read", props: ["edge": "leading", "image": "read"]),
            Self.makeNode("swipe", text: "Pin", action: "pin", props: ["edge": "leading"]),
            Self.makeNode("swipe", text: "Mute", action: "mute", props: ["edge": "trailing"]),
            Self.makeNode("swipe", text: "Archive", action: "archive", props: ["edge": "trailing", "role": "destructive", "image": "archive"]),
        ])

        XCTAssertNotNil(render(NodeView(node: node, route: host.root, host: host)))

        // ContextCache reuses the exact RenderContext instance when inputs match and invalidates on theme/route/idle changes.
        let cache = ContextCache()
        let first = cache.resolve(route: host.root, host: host, first: false, idle: false, styled: "", theme: .system)
        let same = cache.resolve(route: host.root, host: host, first: false, idle: false, styled: "", theme: .system)
        XCTAssertTrue(first === same)

        let cora = cache.resolve(route: host.root, host: host, first: false, idle: false, styled: "", theme: .cora)
        XCTAssertFalse(first === cora)
        XCTAssertEqual(cora.theme, .cora)

        var redTheme = Theme.system
        redTheme.ink = .red
        let systemImg = try XCTUnwrap(render(NodeView(node: Self.makeNode("text", text: "Hello", props: ["style": "headline"]), route: host.root, host: host).environment(\.theme, .system)))
        let redImg = try XCTUnwrap(render(NodeView(node: Self.makeNode("text", text: "Hello", props: ["style": "headline"]), route: host.root, host: host).environment(\.theme, redTheme)))
        XCTAssertNotEqual(systemImg.dataProvider?.data as Data?, redImg.dataProvider?.data as Data?, "Theme environment changes must affect rendered text")
    }
    #endif
}
