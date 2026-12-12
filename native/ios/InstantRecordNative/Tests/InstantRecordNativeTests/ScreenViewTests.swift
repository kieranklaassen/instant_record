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

    func testRowNodeViewScanSwipesCoversSwipeFreeEdgesMultipleIndexZeroAndInterleaved() {
        // Empty and swipe-free rows keep the zero-allocation prefix path (`interleaved == nil`).
        let emptyScan = RowNodeView.scanSwipes([])
        XCTAssertFalse(emptyScan.hasSwipes)
        XCTAssertEqual(emptyScan.contentPrefixCount, 0)
        XCTAssertNil(emptyScan.interleaved)
        XCTAssertEqual(emptyScan.trailing, RowNodeView.EdgeSwipes())
        XCTAssertEqual(emptyScan.leading, RowNodeView.EdgeSwipes())
        XCTAssertEqual(Array(emptyScan.contentIndices(in: [])), [])

        let plainChildren = [
            Self.makeNode("text", id: "a", text: "One"),
            Self.makeNode("text", text: "Two"),
        ]
        let plainScan = RowNodeView.scanSwipes(plainChildren)
        XCTAssertFalse(plainScan.hasSwipes)
        XCTAssertEqual(plainScan.contentPrefixCount, 2)
        XCTAssertNil(plainScan.interleaved)
        XCTAssertEqual(plainScan.trailing.count, 0)
        XCTAssertEqual(plainScan.leading.count, 0)
        XCTAssertEqual(Array(plainScan.contentIndices(in: plainChildren)), [
            KeyedIndex(id: "a", index: 0),
            KeyedIndex(id: "#1", index: 1),
        ])

        // Trailing-only single swipe (default edge when omitted) stays on the zero-allocation prefix path.
        let trailingSingleChildren = [
            Self.makeNode("text", id: "title", text: "Subject"),
            Self.makeNode("text", text: "Preview"),
            Self.makeNode("swipe", id: "sw-archive", text: "Archive", action: "archive"),
        ]
        let trailingSingle = RowNodeView.scanSwipes(trailingSingleChildren)
        XCTAssertEqual(trailingSingle, RowNodeView.SwipeScan(
            hasSwipes: true,
            contentPrefixCount: 2,
            interleaved: nil,
            trailing: RowNodeView.EdgeSwipes(first: 2, count: 1, multiple: nil),
            leading: RowNodeView.EdgeSwipes()
        ))
        XCTAssertEqual(Array(trailingSingle.contentIndices(in: trailingSingleChildren)), [
            KeyedIndex(id: "title", index: 0),
            KeyedIndex(id: "#1", index: 1),
        ])

        // Trailing-only multiple swipes (2nd and 3rd transition `multiple` cleanly).
        let trailingMultiChildren = [
            Self.makeNode("text", id: "item", text: "Invoice"),
            Self.makeNode("swipe", id: "sw-mute", text: "Mute", action: "mute"),
            Self.makeNode("swipe", text: "Flag", action: "flag", props: ["edge": "trailing"]),
            Self.makeNode("swipe", id: "sw-trash", text: "Trash", action: "trash", props: ["role": "destructive"]),
        ]
        let trailingMulti = RowNodeView.scanSwipes(trailingMultiChildren)
        XCTAssertEqual(trailingMulti, RowNodeView.SwipeScan(
            hasSwipes: true,
            contentPrefixCount: 1,
            interleaved: nil,
            trailing: RowNodeView.EdgeSwipes(
                first: 1,
                count: 3,
                multiple: [
                    KeyedIndex(id: "sw-mute", index: 1),
                    KeyedIndex(id: "#2", index: 2),
                    KeyedIndex(id: "sw-trash", index: 3),
                ]
            ),
            leading: RowNodeView.EdgeSwipes()
        ))
        XCTAssertEqual(Array(trailingMulti.contentIndices(in: trailingMultiChildren)), [
            KeyedIndex(id: "item", index: 0),
        ])

        // Leading-only single and multiple swipes.
        let leadingSingleChildren = [
            Self.makeNode("text", text: "Hello"),
            Self.makeNode("swipe", text: "Read", action: "read", props: ["edge": "leading"]),
        ]
        let leadingSingle = RowNodeView.scanSwipes(leadingSingleChildren)
        XCTAssertEqual(leadingSingle, RowNodeView.SwipeScan(
            hasSwipes: true,
            contentPrefixCount: 1,
            interleaved: nil,
            trailing: RowNodeView.EdgeSwipes(),
            leading: RowNodeView.EdgeSwipes(first: 1, count: 1, multiple: nil)
        ))
        XCTAssertEqual(Array(leadingSingle.contentIndices(in: leadingSingleChildren)), [
            KeyedIndex(id: "#0", index: 0),
        ])

        let leadingMultiChildren = [
            Self.makeNode("text", id: "note", text: "Note"),
            Self.makeNode("swipe", id: "sw-pin", text: "Pin", action: "pin", props: ["edge": "leading"]),
            Self.makeNode("swipe", id: "sw-read", text: "Read", action: "read", props: ["edge": "leading"]),
        ]
        let leadingMulti = RowNodeView.scanSwipes(leadingMultiChildren)
        XCTAssertEqual(leadingMulti, RowNodeView.SwipeScan(
            hasSwipes: true,
            contentPrefixCount: 1,
            interleaved: nil,
            trailing: RowNodeView.EdgeSwipes(),
            leading: RowNodeView.EdgeSwipes(
                first: 1,
                count: 2,
                multiple: [
                    KeyedIndex(id: "sw-pin", index: 1),
                    KeyedIndex(id: "sw-read", index: 2),
                ]
            )
        ))

        // Both edges without interleaving keeps `interleaved == nil`.
        let bothEdgesChildren = [
            Self.makeNode("text", id: "head", text: "Subject"),
            Self.makeNode("swipe", id: "sw-lead", text: "Pin", action: "pin", props: ["edge": "leading"]),
            Self.makeNode("swipe", id: "sw-trail", text: "Archive", action: "archive", props: ["edge": "trailing"]),
        ]
        let bothEdges = RowNodeView.scanSwipes(bothEdgesChildren)
        XCTAssertEqual(bothEdges, RowNodeView.SwipeScan(
            hasSwipes: true,
            contentPrefixCount: 1,
            interleaved: nil,
            trailing: RowNodeView.EdgeSwipes(first: 2, count: 1, multiple: nil),
            leading: RowNodeView.EdgeSwipes(first: 1, count: 1, multiple: nil)
        ))
        XCTAssertEqual(Array(bothEdges.contentIndices(in: bothEdgesChildren)), [
            KeyedIndex(id: "head", index: 0),
        ])

        // Swipe-only row at index 0 yields empty content indices without allocating `interleaved`.
        let swipeOnlyChildren = [
            Self.makeNode("swipe", id: "only-swipe", text: "Delete", action: "delete"),
        ]
        let swipeOnly = RowNodeView.scanSwipes(swipeOnlyChildren)
        XCTAssertEqual(swipeOnly, RowNodeView.SwipeScan(
            hasSwipes: true,
            contentPrefixCount: 0,
            interleaved: nil,
            trailing: RowNodeView.EdgeSwipes(first: 0, count: 1, multiple: nil),
            leading: RowNodeView.EdgeSwipes()
        ))
        XCTAssertEqual(Array(swipeOnly.contentIndices(in: swipeOnlyChildren)), [])

        // Swipe at index 0 + swipes interleaved between content nodes across both edges.
        let mixedChildren = [
            Self.makeNode("swipe", id: "lead-0", text: "Pin", action: "pin", props: ["edge": "leading"]),
            Self.makeNode("text", id: "row-head", text: "Header"),
            Self.makeNode("swipe", text: "Archive", action: "archive"),
            Self.makeNode("text", text: "Body"),
            Self.makeNode("swipe", id: "lead-4", text: "Snooze", action: "snooze", props: ["edge": "leading"]),
            Self.makeNode("swipe", id: "trail-5", text: "Mute", action: "mute", props: ["edge": "trailing"]),
            Self.makeNode("text", id: "row-foot", text: "Footer"),
        ]
        let mixed = RowNodeView.scanSwipes(mixedChildren)
        XCTAssertEqual(mixed, RowNodeView.SwipeScan(
            hasSwipes: true,
            contentPrefixCount: 0,
            interleaved: [
                KeyedIndex(id: "row-head", index: 1),
                KeyedIndex(id: "#3", index: 3),
                KeyedIndex(id: "row-foot", index: 6),
            ],
            trailing: RowNodeView.EdgeSwipes(
                first: 2,
                count: 2,
                multiple: [
                    KeyedIndex(id: "#2", index: 2),
                    KeyedIndex(id: "trail-5", index: 5),
                ]
            ),
            leading: RowNodeView.EdgeSwipes(
                first: 0,
                count: 2,
                multiple: [
                    KeyedIndex(id: "lead-0", index: 0),
                    KeyedIndex(id: "lead-4", index: 4),
                ]
            )
        ))
        XCTAssertEqual(Array(mixed.contentIndices(in: mixedChildren)), [
            KeyedIndex(id: "row-head", index: 1),
            KeyedIndex(id: "#3", index: 3),
            KeyedIndex(id: "row-foot", index: 6),
        ])

        // Prefix content followed by an interleaved swipe and trailing content preserves prefix + suffix order.
        let interleavedMiddleChildren = [
            Self.makeNode("text", id: "c0", text: "Line 1"),
            Self.makeNode("text", id: "c1", text: "Line 2"),
            Self.makeNode("swipe", id: "sw-mid", text: "Read", action: "read", props: ["edge": "leading"]),
            Self.makeNode("text", id: "c3", text: "Line 3"),
        ]
        let interleavedMiddle = RowNodeView.scanSwipes(interleavedMiddleChildren)
        XCTAssertEqual(interleavedMiddle.contentPrefixCount, 2)
        XCTAssertEqual(interleavedMiddle.interleaved, [
            KeyedIndex(id: "c0", index: 0),
            KeyedIndex(id: "c1", index: 1),
            KeyedIndex(id: "c3", index: 3),
        ])
        XCTAssertEqual(Array(interleavedMiddle.contentIndices(in: interleavedMiddleChildren)), [
            KeyedIndex(id: "c0", index: 0),
            KeyedIndex(id: "c1", index: 1),
            KeyedIndex(id: "c3", index: 3),
        ])
    }

    func testRowNodeViewScanSwipesIsCallableFromNonisolatedContext() async {
        let nodes = [
            Self.makeNode("swipe", id: "pin", text: "Pin", action: "pin", props: ["edge": "leading"]),
            Self.makeNode("text", id: "subject", text: "Hello"),
            Self.makeNode("swipe", id: "archive", text: "Archive", action: "archive"),
        ]
        let scan = await Task.detached {
            RowNodeView.scanSwipes(nodes)
        }.value
        XCTAssertEqual(scan, RowNodeView.SwipeScan(
            hasSwipes: true,
            contentPrefixCount: 0,
            interleaved: [KeyedIndex(id: "subject", index: 1)],
            trailing: RowNodeView.EdgeSwipes(first: 2, count: 1, multiple: nil),
            leading: RowNodeView.EdgeSwipes(first: 0, count: 1, multiple: nil)
        ))
        XCTAssertEqual(Array(scan.contentIndices(in: nodes)), [KeyedIndex(id: "subject", index: 1)])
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
        let trailingMultiSwipeRow = Self.makeNode("row", id: "trailing-multi-swipe", children: [
            Self.makeNode("text", text: "Trailing multi"),
            Self.makeNode("swipe", text: "Mute", action: "mute"),
            Self.makeNode("swipe", text: "Archive", action: "archive", props: ["role": "destructive"]),
        ])
        let leadingSwipeRow = Self.makeNode("row", id: "leading-swipe", children: [
            Self.makeNode("text", text: "Leading only"),
            Self.makeNode("swipe", text: "Read", action: "read", args: ["id": "2"], props: ["edge": "leading", "image": "read"]),
        ])
        let leadingMultiSwipeRow = Self.makeNode("row", id: "leading-multi-swipe", children: [
            Self.makeNode("text", text: "Leading multi"),
            Self.makeNode("swipe", text: "Pin", action: "pin", props: ["edge": "leading"]),
            Self.makeNode("swipe", text: "Read", action: "read", props: ["edge": "leading", "image": "read"]),
        ])
        let swipeAtZeroRow = Self.makeNode("row", id: "swipe-at-zero", children: [
            Self.makeNode("swipe", text: "Pin", action: "pin", props: ["edge": "leading"]),
            Self.makeNode("text", text: "First line after leading swipe"),
            Self.makeNode("swipe", text: "Archive", action: "archive", props: ["edge": "trailing"]),
            Self.makeNode("text", text: "Second line after trailing swipe", props: ["tone": "secondary"]),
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

        for row in [oneLineRow, plainRow, trailingSwipeRow, trailingMultiSwipeRow, leadingSwipeRow, leadingMultiSwipeRow, swipeAtZeroRow, bothSwipesRow] {
            XCTAssertNotNil(render(NodeView(node: row, route: host.root, host: host)), "Expected row \(row.id) to render")
        }

        // Linked rows and Inbox rows lay out cleanly in a NavigationStack.
        for row in [linkedRow, inboxRow] {
            let (win, hosting) = hostInWindow(NavigationStack { NodeView(node: row, route: host.root, host: host) }, height: 140)
            defer { win.orderOut(nil) }
            XCTAssertGreaterThan(hosting.fittingSize.height, 0, "Expected linked row \(row.id) to lay out")
        }

        // Scanning swipes preserves content children before and after swipes, including when index 0 is a swipe.
        let (oneWin, oneHost) = hostInWindow(NodeView(node: trailingSwipeRow, route: host.root, host: host), height: 120)
        defer { oneWin.orderOut(nil) }
        let (twoWin, twoHost) = hostInWindow(NodeView(node: bothSwipesRow, route: host.root, host: host), height: 120)
        defer { twoWin.orderOut(nil) }
        let (zeroWin, zeroHost) = hostInWindow(NodeView(node: swipeAtZeroRow, route: host.root, host: host), height: 120)
        defer { zeroWin.orderOut(nil) }
        XCTAssertGreaterThan(twoHost.fittingSize.height, oneHost.fittingSize.height)
        XCTAssertGreaterThan(zeroHost.fittingSize.height, oneHost.fittingSize.height)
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

        // Committed value clears even before a submit in this view instance.
        XCTAssertTrue(SearchableBar.shouldPerformOnClear(from: "mug", to: "", committed: "mug", submitted: false, action: "find"))
        XCTAssertTrue(SearchableBar.shouldPerformOnClear(from: "mug", to: "", committed: "mug", action: "find"))

        // Submitted query clears even when the screen omits `value:` (empty `committed`).
        XCTAssertTrue(SearchableBar.shouldPerformOnClear(from: "mug", to: "", committed: "", submitted: true, action: "find"))

        // Backspace before submit with no committed value does not perform.
        XCTAssertFalse(SearchableBar.shouldPerformOnClear(from: "mug", to: "", committed: "", submitted: false, action: "find"))
        XCTAssertFalse(SearchableBar.shouldPerformOnClear(from: "mug", to: "", committed: "", action: "find"))

        // Already-empty, non-empty edit, or missing action never perform on clear.
        XCTAssertFalse(SearchableBar.shouldPerformOnClear(from: "", to: "", committed: "mug", submitted: true, action: "find"))
        XCTAssertFalse(SearchableBar.shouldPerformOnClear(from: "mug", to: "mu", committed: "mug", submitted: true, action: "find"))
        XCTAssertFalse(SearchableBar.shouldPerformOnClear(from: "mug", to: "", committed: "mug", submitted: true, action: ""))
        XCTAssertFalse(SearchableBar.shouldPerformOnClear(from: "mug", to: "", committed: "", submitted: true, action: ""))
    }

    func testSearchableBarSubmissionHandlesSubmitClearWithoutValueBackspaceSuppressionAndRouteReset() async {
        let catalog = Route("catalog")
        let archive = Route("archive")
        var state = SearchableBar.Submission()

        // Typing and backspacing before any submit never performs `find`.
        XCTAssertFalse(state.change(from: "", to: "m", committed: "", action: "find", on: catalog))
        XCTAssertFalse(state.change(from: "m", to: "", committed: "", action: "find", on: catalog))
        XCTAssertFalse(state.submitted)

        // Submitting with no action does not mark the query submitted.
        XCTAssertFalse(state.submit(text: "mug", action: "", on: catalog))
        XCTAssertFalse(state.submitted)

        // Submitting an empty query performs the action without arming clear-on-empty.
        XCTAssertTrue(state.submit(text: "", action: "find", on: catalog))
        XCTAssertFalse(state.submitted)

        // Submitting a non-empty query when `value:` is omitted arms clear-on-empty,
        // partial edits keep it armed, and clearing performs once and disarms it.
        XCTAssertTrue(state.submit(text: "mug", action: "find", on: catalog))
        XCTAssertTrue(state.submitted)
        XCTAssertFalse(state.change(from: "mug", to: "mu", committed: "", action: "find", on: catalog))
        XCTAssertTrue(state.submitted)
        XCTAssertTrue(state.change(from: "mu", to: "", committed: "", action: "find", on: catalog))
        XCTAssertFalse(state.submitted)

        // After clearing, typing and backspacing before the next submit does not perform.
        XCTAssertFalse(state.change(from: "", to: "cup", committed: "", action: "find", on: catalog))
        XCTAssertFalse(state.change(from: "cup", to: "", committed: "", action: "find", on: catalog))
        XCTAssertFalse(state.submitted)

        // External clear of `currentText` (e.g. AppHost.perform clearing typed[route] or a server redraw
        // clearing `value:`) resets `submitted` so a later unsubmitted edit-and-backspace does not perform.
        XCTAssertTrue(state.submit(text: "mug", action: "find", on: catalog))
        XCTAssertTrue(state.submitted)
        state.sync(text: "mug", on: catalog)
        XCTAssertTrue(state.submitted)
        state.sync(text: "", on: catalog)
        XCTAssertFalse(state.submitted)
        XCTAssertFalse(state.change(from: "", to: "a", committed: "", action: "find", on: catalog))
        XCTAssertFalse(state.change(from: "a", to: "", committed: "", action: "find", on: catalog))

        // Route change via `.onChange(of: route)` resets `submitted` so a new screen starts clean.
        XCTAssertTrue(state.submit(text: "mug", action: "find", on: catalog))
        XCTAssertTrue(state.submitted)
        state.sync(route: archive)
        XCTAssertFalse(state.submitted)
        XCTAssertEqual(state.route, archive)
        XCTAssertFalse(state.change(from: "hat", to: "", committed: "", action: "find", on: archive))

        // Even if `change` runs on a new route before `.onChange(of: route)` flushes, `sync` resets `submitted`.
        XCTAssertTrue(state.submit(text: "hat", action: "find", on: archive))
        XCTAssertTrue(state.submitted)
        XCTAssertFalse(state.change(from: "cup", to: "", committed: "", action: "find", on: catalog))
        XCTAssertFalse(state.submitted)
        XCTAssertEqual(state.route, catalog)

        // A screen that opens with a server-committed `value:` still clears on a fresh route.
        XCTAssertTrue(state.change(from: "mug", to: "", committed: "mug", action: "find", on: archive))
        XCTAssertFalse(state.submitted)

        // Nonisolated concurrency safety under Swift 6 strict concurrency.
        let detachedResult = await Task.detached {
            var tracker = SearchableBar.Submission()
            _ = tracker.submit(text: "mug", action: "find", on: catalog)
            return tracker.change(from: "mug", to: "", committed: "", action: "find", on: catalog)
        }.value
        XCTAssertTrue(detachedResult)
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

        // External `currentText` transitions (typed text set then cleared by AppHost.perform) and route
        // updates through the hosted search bar render cleanly without crashing.
        host.typed[route] = ["q": "mug"]
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        host.typed[route] = nil
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))

        let nextRoute = Route("archive")
        hosting.rootView = AnyView(NodeView(node: paddedTree, route: nextRoute, host: host, first: false).frame(width: 390))
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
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

    @MainActor
    func testTextAndImageNodeStyleConsumeLeadingModifiersAndPreserveOrderAndState() throws {
        // TextNodeStyle single-parse + leading leaf consumption
        let fullTextNode = Self.makeNode("text", text: "Sender", props: ["with": "font headline\ncolor tint\nweight semibold\nlines 1"])
        let fullTextParsed = ParsedStyle.of(fullTextNode.prop("with"))
        let fullTextResolved = TextNodeStyle.resolve(node: fullTextNode, styled: "", parsedWith: fullTextParsed, consume: true, renderTheme: .system)
        XCTAssertEqual(fullTextResolved.consumedCount, 4, "All leaf text modifiers should be consumed so Modified is skipped")
        XCTAssertEqual(fullTextResolved.lines, 1)

        let pillNode = Self.makeNode("text", text: "Support", props: ["with": "font caption2\nbold\ncolor white\npadding-x 6\npadding-y 2\nbackground tint\ncorner 6"])
        let pillParsed = ParsedStyle.of(pillNode.prop("with"))
        let pillResolved = TextNodeStyle.resolve(node: pillNode, styled: "", parsedWith: pillParsed, consume: true, renderTheme: .system)
        XCTAssertEqual(pillResolved.consumedCount, 3, "Only leading text modifiers before padding-x should be consumed")

        let outOfOrderNode = Self.makeNode("text", text: "Boxed", props: ["with": "padding 8\ncolor red"])
        let outOfOrderResolved = TextNodeStyle.resolve(node: outOfOrderNode, styled: "", parsedWith: ParsedStyle.of(outOfOrderNode.prop("with")), consume: true, renderTheme: .system)
        XCTAssertEqual(outOfOrderResolved.consumedCount, 0, "Non-text leading modifier must stop consumption to preserve order")

        let duplicateColorNode = Self.makeNode("text", text: "Dup", props: ["with": "color red\ncolor blue"])
        let duplicateColorResolved = TextNodeStyle.resolve(node: duplicateColorNode, styled: "", parsedWith: ParsedStyle.of(duplicateColorNode.prop("with")), consume: true, renderTheme: .system)
        XCTAssertEqual(duplicateColorResolved.consumedCount, 1, "Duplicate modifier name must stop consumption to preserve inner-wins order")

        let invalidLinesNode = Self.makeNode("text", text: "Lines", props: ["lines": "3", "with": "lines invalid"])
        let invalidLinesResolved = TextNodeStyle.resolve(node: invalidLinesNode, styled: "", parsedWith: ParsedStyle.of(invalidLinesNode.prop("with")), consume: true, renderTheme: .system)
        XCTAssertEqual(invalidLinesResolved.consumedCount, 0)
        XCTAssertNil(invalidLinesResolved.lines)

        let unconsumedResolved = TextNodeStyle.resolve(node: fullTextNode, styled: "", parsedWith: fullTextParsed, consume: false, renderTheme: .system)
        XCTAssertEqual(unconsumedResolved.consumedCount, 0)

        // ImageNodeStyle single-parse + color consumption
        let accentImage = Self.makeNode("image", text: "unread", props: ["with": "color accent"])
        let accentResolved = ImageNodeStyle.resolve(node: accentImage, parsedWith: ParsedStyle.of(accentImage.prop("with")), consume: true, renderTheme: .system)
        XCTAssertEqual(accentResolved.consumedCount, 1, "Leading color on image should be consumed so Modified is skipped")
        XCTAssertEqual(accentResolved.color, Theme.system.accent)

        let unknownColorImage = Self.makeNode("image", text: "unread", props: ["with": "color nonexistent"])
        let unknownResolved = ImageNodeStyle.resolve(node: unknownColorImage, parsedWith: ParsedStyle.of(unknownColorImage.prop("with")), consume: true, renderTheme: .system)
        XCTAssertEqual(unknownResolved.consumedCount, 1)
        XCTAssertNil(unknownResolved.color)

        let paddedImage = Self.makeNode("image", text: "unread", props: ["with": "padding 6\ncolor accent"])
        let paddedResolved = ImageNodeStyle.resolve(node: paddedImage, parsedWith: ParsedStyle.of(paddedImage.prop("with")), consume: true, renderTheme: .system)
        XCTAssertEqual(paddedResolved.consumedCount, 0)
        XCTAssertNil(paddedResolved.color)

        let conditionalImage = Self.makeNode("image", text: "unread", props: ["with": "when active true color red else blue"])
        let conditionalResolved = ImageNodeStyle.resolve(node: conditionalImage, parsedWith: ParsedStyle.of(conditionalImage.prop("with")), consume: false, renderTheme: .system)
        XCTAssertEqual(conditionalResolved.consumedCount, 0)
        XCTAssertNil(conditionalResolved.color)

        // Visual verification through NodeView: duplicate color inner-wins and padding/background order
        let host = makeHost()
        let redOnlyText = try XCTUnwrap(render(NodeView(node: Self.makeNode("text", text: "Hello", props: ["with": "color red"]), route: host.root, host: host).background(Color.white), width: 120, height: 40))
        let redThenBlueText = try XCTUnwrap(render(NodeView(node: duplicateColorNode, route: host.root, host: host).background(Color.white), width: 120, height: 40))
        let blueThenRedText = try XCTUnwrap(render(NodeView(node: Self.makeNode("text", text: "Dup", props: ["with": "color blue\ncolor red"]), route: host.root, host: host).background(Color.white), width: 120, height: 40))
        let redDupText = try XCTUnwrap(render(NodeView(node: Self.makeNode("text", text: "Dup", props: ["with": "color red"]), route: host.root, host: host).background(Color.white), width: 120, height: 40))
        XCTAssertNotNil(redOnlyText)
        XCTAssertEqual(redThenBlueText.dataProvider?.data as Data?, redDupText.dataProvider?.data as Data?)
        XCTAssertNotEqual(redThenBlueText.dataProvider?.data as Data?, blueThenRedText.dataProvider?.data as Data?)

        // NodeView preserves @State of a child registered Swift view across style value updates
        final class SeenTokens { var values: [UUID] = [] }
        struct StatefulChild: View {
            let label: String
            let seen: SeenTokens
            @State private var id = UUID()
            var body: some View {
                let _ = seen.values.append(id)
                Text(label)
            }
        }

        let seen = SeenTokens()
        var views = Screens()
        views.register("StatefulChild") { props, _ in StatefulChild(label: props["label"], seen: seen) }
        let stateHost = makeHost(views: views)

        let firstNode = Self.makeNode("stack", props: ["with": "padding 8\nbackground red\ncorner 8\nopacity 0.6"], children: [
            Self.makeNode("swift", id: "probe", text: "StatefulChild", props: ["label": "first"]),
        ])
        let secondNode = Self.makeNode("stack", props: ["with": "padding 14\nbackground blue\ncorner 12\nopacity 1.0"], children: [
            Self.makeNode("swift", id: "probe", text: "StatefulChild", props: ["label": "second"]),
        ])

        let (window, hosting) = hostInWindow(NodeView(node: firstNode, route: stateHost.root, host: stateHost), width: 200, height: 100)
        defer { window.orderOut(nil) }
        XCTAssertFalse(seen.values.isEmpty)
        let firstID = seen.values[0]

        hosting.rootView = AnyView(NodeView(node: secondNode, route: stateHost.root, host: stateHost).frame(width: 200))
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        hosting.layoutSubtreeIfNeeded()

        XCTAssertGreaterThanOrEqual(seen.values.count, 2)
        XCTAssertTrue(seen.values.allSatisfy { $0 == firstID }, "NodeView must preserve child @State when styled container values change")
    }

    @MainActor
    func testPageNodeViewTreatsSplitNavigationAsFullBleedAndDetectsRootSplitScreens() {
        for kind in ["list", "navigation", "swift", "web", "scroll", "split", "split-navigation", "form", "empty"] {
            XCTAssertTrue(PageNodeView.fullBleed(kind), "Expected \(kind) to be full-bleed")
        }
        for kind in ["text", "button", "stack", "group", "card"] {
            XCTAssertFalse(PageNodeView.fullBleed(kind), "Expected \(kind) not to be full-bleed")
        }

        let splitNode = Self.makeNode("split-navigation", props: ["visibility": "all"], children: [
            Self.makeNode("split-sidebar", children: [Self.makeNode("text", text: "Sidebar")]),
            Self.makeNode("split-detail", children: [Self.makeNode("text", text: "Detail")]),
        ])
        let directRoot = Self.makeNode("screen", children: [splitNode])
        let navigationWrappedRoot = Self.makeNode("screen", children: [
            Self.makeNode("navigation", props: ["title": "Mail"], children: [splitNode]),
        ])
        let toolbarRoot = Self.makeNode("screen", children: [
            splitNode,
            Self.makeNode("toolbar", children: [Self.makeNode("button", text: "New", action: "new")]),
        ])
        let mixedRoot = Self.makeNode("screen", children: [Self.makeNode("text", text: "Header"), splitNode])
        let plainRoot = Self.makeNode("screen", children: [Self.makeNode("navigation", props: ["title": "Inbox"], children: [Self.makeNode("list")])])
        let tabsRoot = Self.makeNode("screen", children: [Self.makeNode("tabs", props: ["name": "tab"])])

        XCTAssertTrue(SplitNavigation.isRoot(directRoot))
        XCTAssertTrue(SplitNavigation.isRoot(navigationWrappedRoot))
        XCTAssertTrue(SplitNavigation.isRoot(toolbarRoot))
        XCTAssertFalse(SplitNavigation.isRoot(mixedRoot))
        XCTAssertFalse(SplitNavigation.isRoot(plainRoot))
        XCTAssertFalse(SplitNavigation.isRoot(tabsRoot))
        XCTAssertFalse(SplitNavigation.isRoot(nil))

        let host = makeHost()
        let (window, hosting) = hostInWindow(
            NodeView(node: directRoot, route: host.root, host: host, first: true),
            width: 640,
            height: 400
        )
        defer { window.orderOut(nil) }
        XCTAssertGreaterThan(hosting.fittingSize.width, 0)
    }
    #endif
}
