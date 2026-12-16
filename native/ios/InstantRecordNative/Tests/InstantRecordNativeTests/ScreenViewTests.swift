import Combine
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

    func testMomentDayEpochTracksMidnightTimezoneLocaleAndCalendarChanges() throws {
        var utcUS = Calendar(identifier: .gregorian)
        utcUS.timeZone = TimeZone(identifier: "UTC")!
        utcUS.locale = Locale(identifier: "en_US")

        var utcFR = utcUS
        utcFR.locale = Locale(identifier: "fr_FR")

        var tokyoUS = utcUS
        tokyoUS.timeZone = TimeZone(identifier: "Asia/Tokyo")!

        var islamicUS = Calendar(identifier: .islamicCivil)
        islamicUS.timeZone = utcUS.timeZone
        islamicUS.locale = utcUS.locale

        let morning = try XCTUnwrap(Moment.date("2026-11-19T08:00:00Z"))
        let evening = try XCTUnwrap(Moment.date("2026-11-19T23:59:00Z"))
        let afterMidnight = try XCTUnwrap(Moment.date("2026-11-20T00:01:00Z"))

        let morningEpoch = Moment.dayEpoch(now: morning, calendar: utcUS)
        let eveningEpoch = Moment.dayEpoch(now: evening, calendar: utcUS)
        let nextDayEpoch = Moment.dayEpoch(now: afterMidnight, calendar: utcUS)
        let tokyoEpoch = Moment.dayEpoch(now: morning, calendar: tokyoUS)
        let frenchEpoch = Moment.dayEpoch(now: afterMidnight, calendar: utcFR)
        let islamicEpoch = Moment.dayEpoch(now: morning, calendar: islamicUS)

        XCTAssertEqual(morningEpoch, eveningEpoch)
        XCTAssertNotEqual(morningEpoch, nextDayEpoch)
        XCTAssertNotEqual(morningEpoch, tokyoEpoch)
        XCTAssertNotEqual(nextDayEpoch, frenchEpoch)
        XCTAssertNotEqual(morningEpoch, islamicEpoch)

        // Formatting with `in: epoch` must match `Moment.written(_:now:calendar:)` across every transition.
        let sample = "2026-11-19T06:21:00Z"
        XCTAssertEqual(Moment.written(sample, in: morningEpoch), Moment.written(sample, now: morning, calendar: utcUS))
        XCTAssertEqual(Moment.written(sample, in: nextDayEpoch), Moment.written(sample, now: afterMidnight, calendar: utcUS))
        XCTAssertEqual(Moment.written(sample, in: tokyoEpoch), Moment.written(sample, now: morning, calendar: tokyoUS))
        XCTAssertEqual(Moment.written(sample, in: frenchEpoch), Moment.written(sample, now: afterMidnight, calendar: utcFR))
        XCTAssertEqual(Moment.written(sample, in: islamicEpoch), Moment.written(sample, now: morning, calendar: islamicUS))
        XCTAssertNotEqual(Moment.written(sample, in: morningEpoch), Moment.written(sample, in: nextDayEpoch))
        XCTAssertNotEqual(Moment.written(sample, in: morningEpoch), Moment.written(sample, in: tokyoEpoch))
        XCTAssertNotEqual(Moment.written(sample, in: nextDayEpoch), Moment.written(sample, in: frenchEpoch))

        // Manual Epoch (nil token) equals a cached Epoch with identical bounds/locale/timezone/calendar.
        let interval = try XCTUnwrap(utcUS.dateInterval(of: .day, for: morning))
        let manual = Moment.Epoch(dayStart: interval.start, dayEnd: interval.end, locale: utcUS.locale!, timeZone: utcUS.timeZone, calendarID: utcUS.identifier)
        XCTAssertEqual(manual, morningEpoch)
        XCTAssertEqual(Moment.written(sample, in: manual), Moment.written(sample, in: morningEpoch))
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

    @MainActor
    func testPageNodeViewTreatsFullBleedInspectorAsFullBleedAndPadsPlainInspector() throws {
        // PageNodeView.fullBleed(kind) stays unchanged; node-aware isFullBleed delegates "inspector"
        // to InspectorView.shouldUnwrapChildren(InspectorView.mainChildren(of:)).
        XCTAssertFalse(PageNodeView.fullBleed("inspector"))

        let listInspector = Self.makeNode("inspector", props: ["presented": "open"], children: [
            Self.makeNode("list", children: [Self.makeNode("row", id: "r1", children: [Self.makeNode("text", text: "Row")])]),
            Self.makeNode("inspector-content", children: [Self.makeNode("text", text: "Meta")]),
        ])
        let scrollInspector = Self.makeNode("inspector", props: ["presented": "open"], children: [
            Self.makeNode("scroll", children: [Self.makeNode("text", text: "Edge to edge")]),
            Self.makeNode("inspector-content", children: [Self.makeNode("text", text: "Meta")]),
        ])
        let splitInspector = Self.makeNode("inspector", props: ["presented": "open"], children: [
            Self.makeNode("split-navigation", children: [
                Self.makeNode("split-sidebar", children: [Self.makeNode("text", text: "Left")]),
                Self.makeNode("split-detail", children: [Self.makeNode("text", text: "Right")]),
            ]),
            Self.makeNode("inspector-content", children: [Self.makeNode("text", text: "Meta")]),
        ])
        let plainInspector = Self.makeNode("inspector", props: ["presented": "open"], children: [
            Self.makeNode("text", text: "Plain body"),
            Self.makeNode("inspector-content", children: [Self.makeNode("text", text: "Meta")]),
        ])
        let multiChildInspector = Self.makeNode("inspector", props: ["presented": "open"], children: [
            Self.makeNode("list"),
            Self.makeNode("text", text: "Footer"),
            Self.makeNode("inspector-content", children: [Self.makeNode("text", text: "Meta")]),
        ])
        let emptyMainInspector = Self.makeNode("inspector", props: ["presented": "open"], children: [
            Self.makeNode("inspector-content", children: [Self.makeNode("text", text: "Meta")]),
        ])
        let nestedFullBleedInspector = Self.makeNode("inspector", props: ["presented": "outer"], children: [
            listInspector,
            Self.makeNode("inspector-content", children: [Self.makeNode("text", text: "Outer")]),
        ])

        XCTAssertTrue(PageNodeView.isFullBleed(listInspector))
        XCTAssertTrue(PageNodeView.isFullBleed(scrollInspector))
        XCTAssertTrue(PageNodeView.isFullBleed(splitInspector))
        XCTAssertTrue(PageNodeView.isFullBleed(nestedFullBleedInspector))
        XCTAssertFalse(PageNodeView.isFullBleed(plainInspector))
        XCTAssertFalse(PageNodeView.isFullBleed(multiChildInspector))
        XCTAssertFalse(PageNodeView.isFullBleed(emptyMainInspector))
        XCTAssertTrue(PageNodeView.isFullBleed(Self.makeNode("list")))
        XCTAssertFalse(PageNodeView.isFullBleed(Self.makeNode("text", text: "Plain")))

        XCTAssertTrue(FullScreenCoverView.shouldUnwrapChildren([listInspector]))
        XCTAssertFalse(FullScreenCoverView.shouldUnwrapChildren([plainInspector]))
        XCTAssertTrue(SplitNavigation.shouldUnwrapColumnChildren([listInspector]))
        XCTAssertFalse(SplitNavigation.shouldUnwrapColumnChildren([plainInspector]))

        // Verify PageNodeView skips the padded VStack for a full-bleed inspector and preserves
        // padding for a plain-text inspector.
        let host = makeHost()
        let fullBleedScreen = Self.makeNode("screen", children: [
            Self.makeNode("inspector", props: ["presented": "open"], children: [
                Self.makeNode("scroll", children: [
                    Self.makeNode("shape", props: ["style": "rectangle", "color": "blue", "width": "120", "height": "40"]),
                ]),
                Self.makeNode("inspector-content", children: [Self.makeNode("text", text: "Details")]),
            ]),
        ])
        let plainScreen = Self.makeNode("screen", children: [
            Self.makeNode("inspector", props: ["presented": "open"], children: [
                Self.makeNode("shape", props: ["style": "rectangle", "color": "blue", "width": "120", "height": "40"]),
                Self.makeNode("inspector-content", children: [Self.makeNode("text", text: "Details")]),
            ]),
        ])

        func renderPage<V: View>(_ view: V) -> Data? {
            let canvas = view
                .frame(width: 200, height: 100, alignment: .topLeading)
                .background(Color.white)
                .environment(\.theme, .system)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: canvas)
            renderer.scale = 1
            return renderer.cgImage?.dataProvider?.data as Data?
        }

        let fullBleedPagePixels = try XCTUnwrap(renderPage(NodeView(node: fullBleedScreen, route: host.root, host: host)))
        let unwrappedFullBleedPixels = try XCTUnwrap(renderPage(NodeView(node: fullBleedScreen.children[0], route: host.root, host: host)))
        XCTAssertEqual(fullBleedPagePixels, unwrappedFullBleedPixels, "PageNodeView must render a full-bleed inspector edge-to-edge without padding")

        let plainPagePixels = try XCTUnwrap(renderPage(NodeView(node: plainScreen, route: host.root, host: host)))
        let expectedPaddedPlain = VStack(alignment: .leading, spacing: 8) {
            NodeView(node: plainScreen.children[0], route: host.root, host: host)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        let paddedPlainPixels = try XCTUnwrap(renderPage(expectedPaddedPlain))
        XCTAssertEqual(plainPagePixels, paddedPlainPixels, "PageNodeView must preserve standard padding for a non-full-bleed inspector")
        XCTAssertNotEqual(fullBleedPagePixels, plainPagePixels)
    }

    @MainActor
    func testRenderThemeCachesCustomThemesAndMatchesThemeFonts() {
        XCTAssertTrue(RenderTheme.of(.system) === RenderTheme.system)
        XCTAssertTrue(RenderTheme.of(.cora) === RenderTheme.cora)

        var custom = Theme.system
        custom.titleFont = "Georgia-Bold"
        custom.uiFont = "HelveticaNeue"
        custom.readingFont = "Georgia"
        custom.ink = .blue
        custom.muted = .gray
        custom.tint = .orange

        let first = RenderTheme.of(custom)
        let second = RenderTheme.of(custom)
        XCTAssertTrue(first === second, "RenderTheme.of must cache custom themes")
        XCTAssertEqual(first, second)
        XCTAssertTrue(first.hasCustomFonts)
        XCTAssertEqual(first.textFont(""), custom.font(.body, reading: true))
        XCTAssertEqual(first.textFont("headline"), custom.font(.headline, reading: false))
        XCTAssertEqual(first.textFont("subheadline"), custom.font(.subheadline, reading: false))
        XCTAssertEqual(first.textFont("caption"), custom.font(.caption, reading: false))
        XCTAssertEqual(first.textFont("title"), custom.font(.title, reading: false))
        XCTAssertEqual(first.textFont("other"), custom.font(.body, reading: false))
        XCTAssertEqual(first.dateFont(""), custom.font(.body, reading: true))
        XCTAssertEqual(first.dateFont("caption"), custom.font(.caption, reading: false))
        XCTAssertEqual(first.tone("secondary"), custom.muted)
        XCTAssertEqual(first.tone("accent"), custom.tint)
        XCTAssertEqual(first.tone(""), custom.ink)

        // Eviction beyond cache limit remains valid and recreates cleanly.
        for i in 0..<12 {
            var variant = Theme.system
            variant.corner = CGFloat(10 + i)
            let resolved = RenderTheme.of(variant)
            XCTAssertEqual(resolved.theme, variant)
        }
    }

    @MainActor
    func testDateNodeStyleConsumesLeadingModifiersAndUsesEpoch() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        utc.locale = Locale(identifier: "en_US")
        let sameDayNow = try XCTUnwrap(Moment.date("2026-11-19T12:00:00Z"))
        let nextDayNow = try XCTUnwrap(Moment.date("2026-11-20T12:00:00Z"))
        let sameEpoch = Moment.dayEpoch(now: sameDayNow, calendar: utc)
        let nextEpoch = Moment.dayEpoch(now: nextDayNow, calendar: utc)

        let styledDate = Self.makeNode("date", text: "2026-11-19T06:21:00Z", props: ["with": "font caption\ncolor muted\nmonospaced"])
        let parsed = ParsedStyle.of(styledDate.prop("with"))
        let resolved = DateNodeStyle.resolve(node: styledDate, parsedWith: parsed, consume: true, renderTheme: .cora, dateEpoch: sameEpoch)
        XCTAssertEqual(resolved.consumedCount, 3, "All leading text modifiers on date should be consumed")

        let host = makeHost()
        let imgSame = try XCTUnwrap(render(NodeView(node: styledDate, route: host.root, host: host, dateEpoch: sameEpoch).background(Color.white), width: 120, height: 40))
        let imgNext = try XCTUnwrap(render(NodeView(node: styledDate, route: host.root, host: host, dateEpoch: nextEpoch).background(Color.white), width: 120, height: 40))
        XCTAssertNotEqual(imgSame.dataProvider?.data as Data?, imgNext.dataProvider?.data as Data?, "DateNodeStyle must redraw when Moment.Epoch crosses midnight")
    }

    @MainActor
    func testFastListClassificationAndMultiRowInterleavedSwipeHandling() throws {
        // Multi-row and interleaved swipe scan verification.
        let interleavedChildren = [
            Self.makeNode("text", text: "First"),
            Self.makeNode("swipe", text: "Pin", action: "pin", props: ["edge": "leading", "image": "pin"]),
            Self.makeNode("text", id: "second", text: "Second"),
            Self.makeNode("swipe", text: "Archive", action: "archive", props: ["edge": "trailing", "role": "destructive", "image": "archive"]),
            Self.makeNode("swipe", text: "Mute", action: "mute", props: ["edge": "trailing"]),
            Self.makeNode("swipe", text: "Flag", action: "flag", props: ["edge": "leading"]),
        ]
        let scan = RowNodeView.scanSwipes(interleavedChildren)
        XCTAssertTrue(scan.hasSwipes)
        XCTAssertEqual(scan.leading.count, 2)
        XCTAssertEqual(scan.trailing.count, 2)
        XCTAssertEqual(scan.interleaved?.map(\.id), ["#0", "second"])
        XCTAssertEqual(scan.contentIndices(in: interleavedChildren).map(\.index), [0, 2])

        let host = makeHost()
        let interleavedRow = Self.makeNode("row", id: "interleaved", props: ["link": "thread"], children: interleavedChildren)
        XCTAssertNotNil(render(NodeView(node: interleavedRow, route: host.root, host: host)))

        // Classification checks for linked two-text, plain inbox, styled card inbox, and general fallback.
        let twoTextRow = Self.makeNode("row", id: "r1", props: ["link": "letter"], children: [
            Self.makeNode("text", text: "Person", props: ["style": "headline", "lines": "1"]),
            Self.makeNode("text", text: "Subject", props: ["tone": "secondary", "lines": "2"]),
        ])
        XCTAssertEqual(FastListNode.classifyVertical([twoTextRow], theme: .system), .linkedTwoTextRows)

        let plainInboxRow = Self.makeNode("row", id: "m1", props: ["link": "thread"], children: [
            Self.makeNode("stack", props: ["axis": "horizontal"], children: [
                Self.makeNode("image", text: "unread", props: ["tone": "accent"]),
                Self.makeNode("text", text: "Person", props: ["style": "headline", "lines": "1"]),
                Self.makeNode("spacer"),
                Self.makeNode("date", text: "2026-11-19T06:21:00Z", props: ["style": "caption", "tone": "secondary"]),
            ]),
            Self.makeNode("text", text: "Subject", props: ["lines": "1"]),
            Self.makeNode("text", text: "Preview", props: ["style": "subheadline", "tone": "secondary", "lines": "2"]),
            Self.makeNode("swipe", text: "Archive", action: "archive", props: ["role": "destructive", "image": "archive"]),
        ])
        XCTAssertEqual(FastListNode.classifyVertical([plainInboxRow], theme: .system), .linkedHeaderTwoBodySwipeRows)

        let styledInboxRow = Self.makeNode("row", id: "s1", props: ["link": "thread", "with": "padding 10\nbackground surface\ncorner 12\nopacity 0.85"], children: [
            Self.makeNode("stack", props: ["axis": "horizontal"], children: [
                Self.makeNode("image", text: "unread", props: ["with": "color accent"]),
                Self.makeNode("text", text: "Person", props: ["with": "font headline\ncolor ink\nlines 1"]),
                Self.makeNode("spacer"),
                Self.makeNode("text", text: "Support", props: ["with": "font caption2\nbold\ncolor white\npadding-x 6\npadding-y 2\nbackground tint\ncorner 6"]),
                Self.makeNode("date", text: "2026-11-19T06:21:00Z", props: ["with": "font caption\ncolor muted\nmonospaced"]),
            ]),
            Self.makeNode("text", text: "Subject", props: ["with": "font subheadline\nweight semibold\nlines 1"]),
            Self.makeNode("text", text: "Preview", props: ["with": "color secondary\nopacity 0.9\nlines 2"]),
            Self.makeNode("swipe", text: "Archive", action: "archive", props: ["role": "destructive", "image": "archive"]),
        ])
        XCTAssertEqual(FastListNode.classifyVertical([styledInboxRow], theme: .system), .styledCardHeaderTwoBodySwipeRows)

        // Explicit child id or motion modifier or stateful child must force .general fallback.
        let keyedChildRow = Self.makeNode("row", id: "r2", props: ["link": "letter"], children: [
            Self.makeNode("text", id: "explicit", text: "Person"),
            Self.makeNode("text", text: "Subject"),
        ])
        XCTAssertEqual(FastListNode.classifyVertical([keyedChildRow], theme: .system), .general)

        let motionRow = Self.makeNode("row", id: "r3", props: ["link": "letter"], children: [
            Self.makeNode("text", text: "Person", props: ["with": "enter fade"]),
            Self.makeNode("text", text: "Subject"),
        ])
        XCTAssertEqual(FastListNode.classifyVertical([motionRow], theme: .system), .general)

        // Mixed list falls back to .general cleanly.
        XCTAssertEqual(FastListNode.classifyVertical([plainInboxRow, twoTextRow], theme: .system), .general)
        XCTAssertNotNil(render(NodeView(node: Self.makeNode("stack", children: [plainInboxRow, styledInboxRow, interleavedRow]), route: host.root, host: host)))
    }

    @MainActor
    func testFastPathVisualParityAcrossSystemCoraAndCustomFontThemes() throws {
        let host = makeHost()
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        utc.locale = Locale(identifier: "en_US")
        let epoch = Moment.dayEpoch(now: try XCTUnwrap(Moment.date("2026-11-20T12:00:00Z")), calendar: utc)

        var customFontTheme = Theme.cora
        customFontTheme.titleFont = "Georgia-Bold"
        customFontTheme.uiFont = "HelveticaNeue"
        customFontTheme.readingFont = "Georgia"

        let themes: [(String, Theme)] = [
            ("system", .system),
            ("cora", .cora),
            ("customFont", customFontTheme),
        ]

        let plainRow = Self.makeNode("row", id: "m1", params: ["thread": "m1"], props: ["link": "thread"], children: [
            Self.makeNode("stack", props: ["axis": "horizontal"], children: [
                Self.makeNode("image", text: "unread", props: ["tone": "accent"]),
                Self.makeNode("text", text: "Sam Ortiz", props: ["style": "headline", "lines": "1"]),
                Self.makeNode("spacer"),
                Self.makeNode("date", text: "2026-11-19T06:21:00Z", props: ["style": "caption", "tone": "secondary"]),
            ]),
            Self.makeNode("text", text: "Quarterly update", props: ["lines": "1"]),
            Self.makeNode("text", text: "Preview text for parity check", props: ["style": "subheadline", "tone": "secondary", "lines": "2"]),
            Self.makeNode("swipe", text: "Archive", action: "archive", args: ["id": "m1"], props: ["role": "destructive", "image": "archive"]),
        ])

        let styledRow = Self.makeNode("row", id: "s1", params: ["thread": "s1"], props: ["link": "thread", "with": "padding 10\nbackground surface\ncorner 12\nopacity 0.85"], children: [
            Self.makeNode("stack", props: ["axis": "horizontal"], children: [
                Self.makeNode("image", text: "unread", props: ["with": "color accent"]),
                Self.makeNode("text", text: "Sam Ortiz", props: ["with": "font headline\ncolor ink\nlines 1"]),
                Self.makeNode("spacer"),
                Self.makeNode("text", text: "Support", props: ["with": "font caption2\nbold\ncolor white\npadding-x 6\npadding-y 2\nbackground tint\ncorner 6"]),
                Self.makeNode("date", text: "2026-11-19T06:21:00Z", props: ["with": "font caption\ncolor muted\nmonospaced"]),
            ]),
            Self.makeNode("text", text: "Quarterly update", props: ["with": "font subheadline\nweight semibold\nlines 1"]),
            Self.makeNode("text", text: "Preview text for parity check", props: ["with": "color secondary\nopacity 0.9\nlines 2"]),
            Self.makeNode("swipe", text: "Archive", action: "archive", args: ["id": "s1"], props: ["role": "destructive", "image": "archive"]),
        ])

        let twoTextRow = Self.makeNode("row", id: "r1", params: ["id": "1"], props: ["link": "letter"], children: [
            Self.makeNode("text", text: "Sam Ortiz", props: ["style": "headline", "lines": "1"]),
            Self.makeNode("text", text: "Quarterly update", props: ["tone": "secondary", "lines": "2"]),
        ])

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 390, height: 140), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        let hosting = NSHostingView(rootView: AnyView(EmptyView()))
        hosting.frame = NSRect(x: 0, y: 0, width: 390, height: 140)
        window.contentView = hosting

        func hostedPixels(_ node: Node, theme: Theme) -> Data? {
            hosting.rootView = AnyView(
                NodeView(node: node, route: host.root, host: host, dateEpoch: epoch)
                    .buttonStyle(.plain)
                    .environment(\.colorScheme, .light)
                    .environment(\.theme, theme)
                    .frame(width: 390, height: 140)
                    .background(Color.white)
            )
            return snapshotBitmap(hosting)
        }

        for (label, theme) in themes {
            // Force generic ForEach path via an explicit child id on the first child while keeping identical visual structure.
            var genericPlainChildren = plainRow.children
            genericPlainChildren[0] = Self.makeNode("stack", id: "k0", props: genericPlainChildren[0].props, children: genericPlainChildren[0].children)
            let genericPlainRow = Self.makeNode("row", id: plainRow.id, params: plainRow.params, props: plainRow.props, children: genericPlainChildren)

            var genericStyledChildren = styledRow.children
            genericStyledChildren[0] = Self.makeNode("stack", id: "k0", props: genericStyledChildren[0].props, children: genericStyledChildren[0].children)
            let genericStyledRow = Self.makeNode("row", id: styledRow.id, params: styledRow.params, props: styledRow.props, children: genericStyledChildren)

            var genericTwoTextChildren = twoTextRow.children
            genericTwoTextChildren[0] = Self.makeNode("text", id: "k0", text: genericTwoTextChildren[0].text, props: genericTwoTextChildren[0].props)
            let genericTwoTextRow = Self.makeNode("row", id: twoTextRow.id, params: twoTextRow.params, props: twoTextRow.props, children: genericTwoTextChildren)

            let fastPlainStack = Self.makeNode("stack", children: [plainRow])
            let genericPlainStack = Self.makeNode("stack", children: [genericPlainRow])
            XCTAssertEqual(FastListNode.classifyVertical(fastPlainStack.children, theme: theme), .linkedHeaderTwoBodySwipeRows)
            XCTAssertEqual(FastListNode.classifyVertical(genericPlainStack.children, theme: theme), .general)
            XCTAssertEqual(
                try XCTUnwrap(hostedPixels(fastPlainStack, theme: theme)),
                try XCTUnwrap(hostedPixels(genericPlainStack, theme: theme)),
                "FastInboxRowView must match generic NodeBodyView pixel-for-pixel under \(label) theme"
            )

            let badgedProps = ["link": "thread", "with": "padding 10\nbackground surface\ncorner 12\nbadge 1"]
            let fastBadgedStack = Self.makeNode("stack", children: [Self.makeNode("row", id: "s1", params: styledRow.params, props: badgedProps, children: styledRow.children)])
            let genericBadgedStack = Self.makeNode("stack", children: [Self.makeNode("row", id: "s1", params: styledRow.params, props: badgedProps, children: genericStyledRow.children)])
            XCTAssertEqual(FastListNode.classifyVertical(fastBadgedStack.children, theme: theme), .styledCardHeaderTwoBodySwipeRows)
            XCTAssertEqual(FastListNode.classifyVertical(genericBadgedStack.children, theme: theme), .general)
            let fastBadgedPixels = try XCTUnwrap(hostedPixels(fastBadgedStack, theme: theme))
            let genericBadgedPixels = try XCTUnwrap(hostedPixels(genericBadgedStack, theme: theme))
            XCTAssertEqual(
                fastBadgedPixels,
                genericBadgedPixels,
                "FastStyledInboxRowView (card + badge) must match generic NodeBodyView pixel-for-pixel under \(label) theme"
            )

            let fastStyledStack = Self.makeNode("stack", children: [styledRow])
            let genericStyledStack = Self.makeNode("stack", children: [genericStyledRow])
            XCTAssertEqual(FastListNode.classifyVertical(fastStyledStack.children, theme: theme), .styledCardHeaderTwoBodySwipeRows)
            XCTAssertEqual(FastListNode.classifyVertical(genericStyledStack.children, theme: theme), .general)
            let fastStyledPixels = try XCTUnwrap(hostedPixels(fastStyledStack, theme: theme))
            let genericStyledPixels = try XCTUnwrap(hostedPixels(genericStyledStack, theme: theme))
            XCTAssertNotEqual(fastStyledPixels, fastBadgedPixels, "Row opacity 0.85 must visibly affect rendered pixels under \(label) theme")
            let repFast = try XCTUnwrap(NSBitmapImageRep(data: fastStyledPixels))
            let repGeneric = try XCTUnwrap(NSBitmapImageRep(data: genericStyledPixels))
            XCTAssertEqual(repFast.pixelsWide, repGeneric.pixelsWide)
            XCTAssertEqual(repFast.pixelsHigh, repGeneric.pixelsHigh)
            let ptrFast = try XCTUnwrap(repFast.bitmapData)
            let ptrGeneric = try XCTUnwrap(repGeneric.bitmapData)
            let total = repFast.bytesPerRow * repFast.pixelsHigh
            var maxDelta = 0
            for i in 0..<total {
                let d = abs(Int(ptrFast[i]) - Int(ptrGeneric[i]))
                if d > maxDelta { maxDelta = d }
            }
            XCTAssertLessThanOrEqual(maxDelta, 10, "FastStyledInboxRowView (opacity 0.85) must match generic NodeBodyView within compositing rounding under \(label) theme")

            let fastTwoTextStack = Self.makeNode("stack", children: [twoTextRow])
            let genericTwoTextStack = Self.makeNode("stack", children: [genericTwoTextRow])
            XCTAssertEqual(FastListNode.classifyVertical(fastTwoTextStack.children, theme: theme), .linkedTwoTextRows)
            XCTAssertEqual(FastListNode.classifyVertical(genericTwoTextStack.children, theme: theme), .general)
            XCTAssertEqual(
                try XCTUnwrap(hostedPixels(fastTwoTextStack, theme: theme)),
                try XCTUnwrap(hostedPixels(genericTwoTextStack, theme: theme)),
                "FastTwoTextLinkedRowView must match generic NodeBodyView pixel-for-pixel under \(label) theme"
            )
        }
    }

    @MainActor
    private func snapshotBitmap(_ view: NSView) -> Data? {
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    @MainActor
    func testHostedFastInboxRowsRedrawInPlaceOnContentThemeAndMomentEpochChanges() throws {
        let host = makeHost()
        var utcUS = Calendar(identifier: .gregorian)
        utcUS.timeZone = TimeZone(identifier: "UTC")!
        utcUS.locale = Locale(identifier: "en_US")
        var utcFR = utcUS
        utcFR.locale = Locale(identifier: "fr_FR")

        let sameDayEpoch = Moment.dayEpoch(now: try XCTUnwrap(Moment.date("2026-11-19T12:00:00Z")), calendar: utcUS)
        let nextDayEpoch = Moment.dayEpoch(now: try XCTUnwrap(Moment.date("2026-11-20T12:00:00Z")), calendar: utcUS)
        let frenchNextDayEpoch = Moment.dayEpoch(now: try XCTUnwrap(Moment.date("2026-11-20T12:00:00Z")), calendar: utcFR)

        func makeInboxStack(subject: String, styled: Bool) -> Node {
            if styled {
                return Self.makeNode("stack", children: [
                    Self.makeNode("row", id: "s1", params: ["thread": "s1"], props: ["link": "thread", "with": "padding 10\nbackground surface\ncorner 12\nopacity 0.85"], children: [
                        Self.makeNode("stack", props: ["axis": "horizontal"], children: [
                            Self.makeNode("image", text: "unread", props: ["with": "color accent"]),
                            Self.makeNode("text", text: "Sam Ortiz", props: ["with": "font headline\ncolor ink\nlines 1"]),
                            Self.makeNode("spacer"),
                            Self.makeNode("text", text: "Support", props: ["with": "font caption2\nbold\ncolor white\npadding-x 6\npadding-y 2\nbackground tint\ncorner 6"]),
                            Self.makeNode("date", text: "2026-11-19T06:21:00Z", props: ["with": "font caption\ncolor muted\nmonospaced"]),
                        ]),
                        Self.makeNode("text", text: subject, props: ["with": "font subheadline\nweight semibold\nlines 1"]),
                        Self.makeNode("text", text: "Preview text", props: ["with": "color secondary\nopacity 0.9\nlines 2"]),
                        Self.makeNode("swipe", text: "Archive", action: "archive", props: ["role": "destructive", "image": "archive"]),
                    ]),
                ])
            }
            return Self.makeNode("stack", children: [
                Self.makeNode("row", id: "m1", params: ["thread": "m1"], props: ["link": "thread"], children: [
                    Self.makeNode("stack", props: ["axis": "horizontal"], children: [
                        Self.makeNode("image", text: "unread", props: ["tone": "accent"]),
                        Self.makeNode("text", text: "Sam Ortiz", props: ["style": "headline", "lines": "1"]),
                        Self.makeNode("spacer"),
                        Self.makeNode("date", text: "2026-11-19T06:21:00Z", props: ["style": "caption", "tone": "secondary"]),
                    ]),
                    Self.makeNode("text", text: subject, props: ["lines": "1"]),
                    Self.makeNode("text", text: "Preview text", props: ["style": "subheadline", "tone": "secondary", "lines": "2"]),
                    Self.makeNode("swipe", text: "Archive", action: "archive", props: ["role": "destructive", "image": "archive"]),
                ]),
            ])
        }

        for (label, styled) in [("plain inbox", false), ("styled inbox", true)] {
            let firstTree = makeInboxStack(subject: "Initial subject", styled: styled)
            let updatedTree = makeInboxStack(subject: "Updated subject with new content", styled: styled)

            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 390, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
            defer { window.orderOut(nil) }
            let hosting = NSHostingView(rootView: AnyView(
                NodeView(node: firstTree, route: host.root, host: host, dateEpoch: sameDayEpoch)
                    .buttonStyle(.plain)
                    .environment(\.colorScheme, .light)
                    .environment(\.theme, .system)
                    .frame(width: 390, height: 160)
                    .background(Color.white)
            ))
            hosting.frame = NSRect(x: 0, y: 0, width: 390, height: 160)
            window.contentView = hosting

            let snapInitial = try XCTUnwrap(snapshotBitmap(hosting))

            // 1. In-place content redraw (subject changes while header/date/swipe stay equal).
            hosting.rootView = AnyView(
                NodeView(node: updatedTree, route: host.root, host: host, dateEpoch: sameDayEpoch)
                    .buttonStyle(.plain)
                    .environment(\.colorScheme, .light)
                    .environment(\.theme, .system)
                    .frame(width: 390, height: 160)
                    .background(Color.white)
            )
            let snapUpdated = try XCTUnwrap(snapshotBitmap(hosting))
            XCTAssertNotEqual(snapInitial, snapUpdated, "\(label): in-place content change must redraw")

            // 2. In-place Moment.Epoch redraw across midnight (identical Node, new dateEpoch).
            hosting.rootView = AnyView(
                NodeView(node: updatedTree, route: host.root, host: host, dateEpoch: nextDayEpoch)
                    .buttonStyle(.plain)
                    .environment(\.colorScheme, .light)
                    .environment(\.theme, .system)
                    .frame(width: 390, height: 160)
                    .background(Color.white)
            )
            let snapNextDay = try XCTUnwrap(snapshotBitmap(hosting))
            XCTAssertNotEqual(snapUpdated, snapNextDay, "\(label): Moment.Epoch midnight transition must redraw .equatable() header")

            // 3. In-place Moment.Epoch locale transition.
            hosting.rootView = AnyView(
                NodeView(node: updatedTree, route: host.root, host: host, dateEpoch: frenchNextDayEpoch)
                    .buttonStyle(.plain)
                    .environment(\.colorScheme, .light)
                    .environment(\.theme, .system)
                    .frame(width: 390, height: 160)
                    .background(Color.white)
            )
            let snapFrench = try XCTUnwrap(snapshotBitmap(hosting))
            XCTAssertNotEqual(snapNextDay, snapFrench, "\(label): Moment.Epoch locale transition must redraw .equatable() header")

            // 4. In-place Theme change (.system -> .cora).
            hosting.rootView = AnyView(
                NodeView(node: updatedTree, route: host.root, host: host, dateEpoch: frenchNextDayEpoch)
                    .buttonStyle(.plain)
                    .environment(\.colorScheme, .light)
                    .environment(\.theme, .cora)
                    .frame(width: 390, height: 160)
                    .background(Color.white)
            )
            let snapCora = try XCTUnwrap(snapshotBitmap(hosting))
            XCTAssertNotEqual(snapFrench, snapCora, "\(label): Theme change must redraw .equatable() rows")
        }
    }

    @MainActor
    func testLineLimitPrecedenceAndMotionStyledDateParity() throws {
        let host = makeHost()
        let longText = Array(repeating: "SwiftUI wraps long text across many lines", count: 10).joined(separator: " ")

        func measuredHeight(_ node: Node) -> CGFloat {
            let hosting = NSHostingView(
                rootView: NodeView(node: node, route: host.root, host: host)
                    .frame(width: 140, alignment: .topLeading)
                    .environment(\.theme, .system)
            )
            hosting.frame = NSRect(x: 0, y: 0, width: 140, height: 1000)
            hosting.layoutSubtreeIfNeeded()
            return hosting.fittingSize.height
        }

        // 1. Unconsumed outer `lines 1` must not be clobbered by an inner `.lineLimit(nil)`.
        let oneLine = measuredHeight(Self.makeNode("text", text: longText, props: ["with": "lines 1\npadding 8"]))
        let unlimited = measuredHeight(Self.makeNode("text", text: longText, props: ["with": "padding 8"]))
        XCTAssertLessThan(oneLine * 2, unlimited, "fixture must wrap across multiple lines when unlimited")

        let paddingThenLines = measuredHeight(Self.makeNode("text", text: longText, props: ["with": "padding 8\nlines 1"]))
        let colorPaddingLines = measuredHeight(Self.makeNode("text", text: longText, props: ["with": "color secondary\npadding 8\nlines 1"]))
        let motionLines = measuredHeight(Self.makeNode("text", text: longText, props: ["with": "enter fade\nlines 1"]))
        XCTAssertEqual(paddingThenLines, oneLine, accuracy: 2.0, "padding 8 + lines 1 must stay single-line")
        XCTAssertEqual(colorPaddingLines, oneLine, accuracy: 2.0, "color secondary + padding 8 + lines 1 must stay single-line")
        XCTAssertLessThan(motionLines, unlimited * 0.5, "motion-styled text with lines 1 must stay single-line")

        // 2. Opacity-tail `lines` preserves SwiftUI inner-wins precedence (inner `lines 2` beats outer `lines 1` / `lines none`).
        let plainOneLine = measuredHeight(Self.makeNode("text", text: longText, props: ["with": "color secondary\nlines 1\nopacity 0.9"]))
        let plainTwoLines = measuredHeight(Self.makeNode("text", text: longText, props: ["with": "color secondary\nlines 2\nopacity 0.9"]))
        let innerTwoOuterOne = measuredHeight(Self.makeNode("text", text: longText, props: ["with": "color secondary\nlines 2\nopacity 0.9\nlines 1"]))
        let innerTwoOuterNone = measuredHeight(Self.makeNode("text", text: longText, props: ["with": "color secondary\nlines 2\nopacity 0.9\nlines none"]))
        XCTAssertGreaterThan(plainTwoLines, plainOneLine + 5.0)
        XCTAssertEqual(innerTwoOuterOne, plainTwoLines, accuracy: 2.0, "inner lines 2 must win over outer lines 1 in opacity tail")
        XCTAssertEqual(innerTwoOuterNone, plainTwoLines, accuracy: 2.0, "inner lines 2 must win over outer lines none in opacity tail")

        // Same inner-wins check through FastLeaf.textOrOpacity inside a styled inbox row.
        let context = RenderContext(route: host.root, host: host, first: false, idle: false, styled: "", renderTheme: .system)
        let fastInnerTwoOuterOne = NSHostingView(
            rootView: FastLeaf.textOrOpacity(
                Self.makeNode("text", text: longText, props: ["with": "color secondary\nlines 2\nopacity 0.9\nlines 1"]),
                context: context
            )
            .frame(width: 140, alignment: .topLeading)
            .environment(\.theme, .system)
        )
        fastInnerTwoOuterOne.frame = NSRect(x: 0, y: 0, width: 140, height: 1000)
        fastInnerTwoOuterOne.layoutSubtreeIfNeeded()
        XCTAssertEqual(fastInnerTwoOuterOne.fittingSize.height, plainTwoLines, accuracy: 2.0, "FastLeaf.textOrOpacity must preserve inner-wins lineLimit")

        // 3. inheritedLineLimit uses forward (innermost-wins) order.
        XCTAssertEqual(ModifiedLeafStyle.inheritedLineLimit(from: ParsedStyle.of("lines 1\nlines 3"), current: nil), 1)
        XCTAssertNil(ModifiedLeafStyle.inheritedLineLimit(from: ParsedStyle.of("lines none\nlines 2"), current: 4))
        let stackedOneThenThree = measuredHeight(Self.makeNode("stack", props: ["with": "lines 1\nlines 3"], children: [
            Self.makeNode("text", text: longText),
        ]))
        let stackedOne = measuredHeight(Self.makeNode("stack", props: ["with": "lines 1"], children: [
            Self.makeNode("text", text: longText),
        ]))
        XCTAssertEqual(stackedOneThenThree, stackedOne, accuracy: 2.0, "parent stack lines 1 + lines 3 must propagate inner limit 1")

        // 4. Motion-styled date respects parsedWith font and color overrides.
        let epoch = Moment.dayEpoch(now: Date(timeIntervalSince1970: 1_794_600_000), calendar: Calendar(identifier: .gregorian))
        let plainDate = Self.makeNode("date", text: "2026-11-12T10:15:00Z")
        let styledDate = Self.makeNode("date", text: "2026-11-12T10:15:00Z", props: ["with": "font caption\ncolor accent"])
        let motionDate = Self.makeNode("date", text: "2026-11-12T10:15:00Z", props: ["with": "enter fade\nfont caption\ncolor accent"])
        let renderDate = { (node: Node) -> Data? in
            let hosting = NSHostingView(
                rootView: NodeView(node: node, route: host.root, host: host, dateEpoch: epoch)
                    .environment(\.colorScheme, .light)
                    .environment(\.theme, .system)
                    .frame(width: 160, height: 40)
                    .background(Color.white)
            )
            hosting.frame = NSRect(x: 0, y: 0, width: 160, height: 40)
            hosting.layoutSubtreeIfNeeded()
            return self.snapshotBitmap(hosting)
        }
        let plainSnap = try XCTUnwrap(renderDate(plainDate))
        let styledSnap = try XCTUnwrap(renderDate(styledDate))
        let motionSnap = try XCTUnwrap(renderDate(motionDate))
        XCTAssertNotEqual(plainSnap, styledSnap)
        XCTAssertEqual(motionSnap, styledSnap, "motion-styled date must apply font and color overrides instead of stamping default body/ink")
    }

    @MainActor
    func testFastListPartitionCoversMixedMailboxSectionsWriteStandingAndTrailingStateful() {
        let summary = Self.makeNode("swift", text: "InboxSummary", props: ["unread": "3"])
        let more = Self.makeNode("more", id: "older:support", props: ["query": "before_id=m1"])
        let inboxRow = { (id: String) in
            Self.makeNode("row", id: id, params: ["thread": id], props: ["link": "thread"], children: [
                Self.makeNode("stack", props: ["axis": "horizontal"], children: [
                    Self.makeNode("text", text: "Person", props: ["style": "headline", "lines": "1"]),
                    Self.makeNode("spacer"),
                    Self.makeNode("date", text: "2026-11-19T06:21:00Z", props: ["style": "caption", "tone": "secondary"]),
                ]),
                Self.makeNode("text", text: "Subject", props: ["lines": "1"]),
                Self.makeNode("text", text: "Preview", props: ["style": "subheadline", "tone": "secondary", "lines": "2"]),
                Self.makeNode("swipe", text: "Archive", action: "archive", props: ["role": "destructive", "image": "archive"]),
            ])
        }
        let noteRow = { (id: String) in
            Self.makeNode("row", id: id, children: [
                Self.makeNode("text", text: "Feedback note"),
                Self.makeNode("date", text: "2026-11-19T06:21:00Z", props: ["style": "caption", "tone": "secondary"]),
            ])
        }
        let writeRow = Self.makeNode("row", id: "m0", params: ["thread": "m0"], props: ["link": "thread"], children: [
            Self.makeNode("text", text: "Subject"),
            Self.makeNode("write", args: ["state": "waiting", "label": "Waiting", "id": "m0", "type": "MailEntry", "mutation": "u1"]),
            Self.makeNode("swipe", text: "Archive", action: "archive", props: ["role": "destructive", "image": "archive"]),
        ])

        // 1. MailboxScreen shape: [swift, row, row, more] -> leading=0..<1, run=1..<3, trailing=3..<4.
        let mailbox = [summary, inboxRow("m0"), inboxRow("m1"), more]
        let pMailbox = FastListNode.partition(mailbox, theme: .system)
        XCTAssertFalse(pMailbox.isHomogeneous)
        XCTAssertEqual(pMailbox.runKind, .linkedHeaderTwoBodySwipeRows)
        XCTAssertEqual(pMailbox.runStart, 1)
        XCTAssertEqual(pMailbox.runEnd, 3)

        // 2. Homogeneous section of inbox rows -> isHomogeneous = true.
        let homogeneous = [inboxRow("m0"), inboxRow("m1")]
        let pHomogeneous = FastListNode.partition(homogeneous, theme: .system)
        XCTAssertTrue(pHomogeneous.isHomogeneous)
        XCTAssertEqual(pHomogeneous.runKind, .linkedHeaderTwoBodySwipeRows)
        XCTAssertEqual(pHomogeneous.runStart, 0)
        XCTAssertEqual(pHomogeneous.runEnd, 2)

        // 3. FeedbackScreen note rows (unlinked text + date) -> unrolledTextRows.
        let notes = [noteRow("n0"), noteRow("n1")]
        let pNotes = FastListNode.partition(notes, theme: .system)
        XCTAssertTrue(pNotes.isHomogeneous)
        XCTAssertEqual(pNotes.runKind, .unrolledTextRows)

        // 4. Write-standing row in leading position keeps stateful row in leading, remaining rows in fastRun.
        let withWrite = [summary, writeRow, inboxRow("m1"), inboxRow("m2"), more]
        let pWrite = FastListNode.partition(withWrite, theme: .system)
        XCTAssertFalse(pWrite.isHomogeneous)
        XCTAssertEqual(pWrite.runKind, .linkedHeaderTwoBodySwipeRows)
        XCTAssertEqual(pWrite.runStart, 2)
        XCTAssertEqual(pWrite.runEnd, 4)

        // 5. Trailing stateful swift footer must NOT be placed in trailing slot (stays in leading).
        let footer = Self.makeNode("swift", id: "footer", text: "FooterView")
        let withTrailingSwift = [inboxRow("m0"), inboxRow("m1"), footer]
        let pFooter = FastListNode.partition(withTrailingSwift, theme: .system)
        XCTAssertFalse(pFooter.isHomogeneous)
        XCTAssertEqual(pFooter.runKind, .general)
        XCTAssertEqual(pFooter.runStart, 3)
        XCTAssertEqual(pFooter.runEnd, 3)

        // 6. Sections list stays in leading without splitting.
        let sections = [
            Self.makeNode("section", id: "s0", text: "Unread", children: [inboxRow("m0")]),
            Self.makeNode("section", id: "s1", text: "Earlier", children: [inboxRow("m1")]),
        ]
        let pSections = FastListNode.partition(sections, theme: .system)
        XCTAssertFalse(pSections.isHomogeneous)
        XCTAssertEqual(pSections.runKind, .general)
        XCTAssertEqual(pSections.runStart, 2)
        XCTAssertEqual(pSections.runEnd, 2)
    }

    @MainActor
    func testListAndMixedStackPreserveSwiftAndRowStateAcrossRowTransitions() {
        final class TokenLog { var tokens: [String: [UUID]] = [:] }
        struct StatefulProbe: View {
            let key: String
            let label: String
            let log: TokenLog
            @State private var token = UUID()
            var body: some View {
                let _ = log.tokens[key, default: []].append(token)
                Text("\(key):\(label)")
            }
        }

        let log = TokenLog()
        var views = Screens()
        views.register("StatefulProbe") { props, _ in
            StatefulProbe(key: props["key"], label: props["label"], log: log)
        }
        let host = makeHost(views: views)

        func inboxRow(_ id: String, subject: String) -> Node {
            Self.makeNode("row", id: id, params: ["thread": id], props: ["link": "thread"], children: [
                Self.makeNode("stack", props: ["axis": "horizontal"], children: [
                    Self.makeNode("text", text: "Person", props: ["style": "headline", "lines": "1"]),
                    Self.makeNode("spacer"),
                    Self.makeNode("date", text: "2026-11-19T06:21:00Z", props: ["style": "caption", "tone": "secondary"]),
                ]),
                Self.makeNode("text", text: subject, props: ["lines": "1"]),
                Self.makeNode("text", text: "Preview", props: ["style": "subheadline", "tone": "secondary", "lines": "2"]),
                Self.makeNode("swipe", text: "Archive", action: "archive", props: ["role": "destructive", "image": "archive"]),
            ])
        }

        func swiftProbe(id: String = "", key: String, label: String) -> Node {
            Self.makeNode("swift", id: id, text: "StatefulProbe", children: [
                Self.makeNode("prop", text: key, props: ["name": "key", "type": "string"]),
                Self.makeNode("prop", text: label, props: ["name": "label", "type": "string"]),
            ])
        }

        // Check both `list` and `stack` containers for leading swift + trailing swift transitions.
        for containerKind in ["list", "stack"] {
            log.tokens.removeAll()
            let leading1 = swiftProbe(key: "lead", label: "v1")
            let leading2 = swiftProbe(key: "lead", label: "v2")
            let leading3 = swiftProbe(key: "lead", label: "v3")
            let leading4 = swiftProbe(key: "lead", label: "v4")
            let more = Self.makeNode("more", id: "older:support", props: ["query": "before_id=m1"])

            let tree1 = Self.makeNode(containerKind, children: [leading1, inboxRow("m0", subject: "A"), inboxRow("m1", subject: "B"), more])
            let tree2 = Self.makeNode(containerKind, children: [leading2, inboxRow("m0", subject: "A2"), inboxRow("m1", subject: "B"), more])
            // All rows removed (empty state, fast run shrinks to empty).
            let tree3 = Self.makeNode(containerKind, children: [leading3, Self.makeNode("text", text: "You're all caught up")])
            // Rows return again.
            let tree4 = Self.makeNode(containerKind, children: [leading4, inboxRow("m0", subject: "A3"), more])

            let (window, hosting) = InstantRecordNativeTests.hostInWindow(NodeView(node: tree1, route: host.root, host: host), width: 390, height: 400, fixedHeight: containerKind == "list")
            defer { window.orderOut(nil) }

            func apply(_ node: Node) {
                hosting.rootView = AnyView(
                    containerKind == "list"
                        ? AnyView(NodeView(node: node, route: host.root, host: host).frame(width: 390, height: 400))
                        : AnyView(NodeView(node: node, route: host.root, host: host).frame(width: 390))
                )
                hosting.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
                hosting.layoutSubtreeIfNeeded()
            }

            apply(tree2)
            apply(tree3)
            apply(tree4)

            let leadTokens = log.tokens["lead"] ?? []
            XCTAssertGreaterThanOrEqual(leadTokens.count, 4, "\(containerKind): leading swift view should re-render across all transitions")
            XCTAssertTrue(leadTokens.allSatisfy { $0 == leadTokens[0] }, "\(containerKind): leading swift @State must survive row edits and empty transitions")

            // Trailing keyed swift footer must also keep @State when preceding rows vanish.
            log.tokens.removeAll()
            let footer1 = swiftProbe(id: "foot", key: "foot", label: "f1")
            let footer2 = swiftProbe(id: "foot", key: "foot", label: "f2")
            let footTree1 = Self.makeNode(containerKind, children: [inboxRow("m0", subject: "A"), footer1])
            let footTree2 = Self.makeNode(containerKind, children: [footer2])
            apply(footTree1)
            let beforeEmpty = log.tokens["foot"] ?? []
            XCTAssertFalse(beforeEmpty.isEmpty, "\(containerKind): trailing swift should render")
            apply(footTree2)
            let afterEmpty = log.tokens["foot"] ?? []
            XCTAssertGreaterThan(afterEmpty.count, beforeEmpty.count)
            XCTAssertTrue(afterEmpty.allSatisfy { $0 == beforeEmpty[0] }, "\(containerKind): trailing swift @State must survive all preceding rows disappearing")

            // A row holding a stateful swift child keeps @State when sibling fast rows update.
            log.tokens.removeAll()
            let statefulRow1 = Self.makeNode("row", id: "sr0", children: [
                Self.makeNode("text", text: "Header 1"),
                swiftProbe(id: "inrow", key: "inrow", label: "r1"),
            ])
            let statefulRow2 = Self.makeNode("row", id: "sr0", children: [
                Self.makeNode("text", text: "Header 2"),
                swiftProbe(id: "inrow", key: "inrow", label: "r2"),
            ])
            apply(Self.makeNode(containerKind, children: [statefulRow1, inboxRow("m0", subject: "A"), inboxRow("m1", subject: "B")]))
            let beforeRowEdit = log.tokens["inrow"] ?? []
            XCTAssertFalse(beforeRowEdit.isEmpty, "\(containerKind): stateful child inside row should render")
            apply(Self.makeNode(containerKind, children: [statefulRow2, inboxRow("m0", subject: "A2"), inboxRow("m1", subject: "B")]))
            let afterRowEdit = log.tokens["inrow"] ?? []
            XCTAssertGreaterThan(afterRowEdit.count, beforeRowEdit.count)
            XCTAssertTrue(afterRowEdit.allSatisfy { $0 == beforeRowEdit[0] }, "\(containerKind): stateful child inside row must preserve @State across sibling updates")
        }
    }

    @MainActor
    func testListAndSectionVisualParityAndInPlaceSingleRowRedraw() throws {
        var views = Screens()
        views.register("InboxSummary") { props, _ in
            HStack {
                Text("Unread \(props["unread"])").font(.headline)
                Spacer()
            }
        }
        let host = makeHost(views: views)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        utc.locale = Locale(identifier: "en_US")
        let epoch = Moment.dayEpoch(now: try XCTUnwrap(Moment.date("2026-11-20T12:00:00Z")), calendar: utc)

        func makeRow(_ id: String, subject: String, keyedChild: Bool) -> Node {
            Self.makeNode("row", id: id, params: ["thread": id], props: ["link": "thread"], children: [
                Self.makeNode("stack", id: keyedChild ? "k0" : "", props: ["axis": "horizontal"], children: [
                    Self.makeNode("image", text: "unread", props: ["tone": "accent"]),
                    Self.makeNode("text", text: "Sam Ortiz", props: ["style": "headline", "lines": "1"]),
                    Self.makeNode("spacer"),
                    Self.makeNode("date", text: "2026-11-19T06:21:00Z", props: ["style": "caption", "tone": "secondary"]),
                ]),
                Self.makeNode("text", text: subject, props: ["lines": "1"]),
                Self.makeNode("text", text: "Preview text for parity check", props: ["style": "subheadline", "tone": "secondary", "lines": "2"]),
                Self.makeNode("swipe", text: "Archive", action: "archive", args: ["id": id], props: ["role": "destructive", "image": "archive"]),
            ])
        }

        let summary = Self.makeNode("swift", text: "InboxSummary", children: [
            Self.makeNode("prop", text: "2", props: ["name": "unread", "type": "int"]),
        ])
        let more = Self.makeNode("more", id: "older:support", props: ["query": "before_id=m1"])

        let fastList = Self.makeNode("list", children: [summary, makeRow("m0", subject: "Alpha", keyedChild: false), makeRow("m1", subject: "Beta", keyedChild: false), more])
        let genericList = Self.makeNode("list", children: [summary, makeRow("m0", subject: "Alpha", keyedChild: true), makeRow("m1", subject: "Beta", keyedChild: true), more])
        XCTAssertEqual(FastListNode.partition(fastList.children, theme: .system).runKind, .linkedHeaderTwoBodySwipeRows)
        XCTAssertEqual(FastListNode.partition(genericList.children, theme: .system).runKind, .general)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 390, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        let hosting = NSHostingView(rootView: AnyView(EmptyView()))
        hosting.frame = NSRect(x: 0, y: 0, width: 390, height: 320)
        window.contentView = hosting

        func hostedPixels(_ node: Node, theme: Theme) -> Data? {
            hosting.rootView = AnyView(
                NodeView(node: node, route: host.root, host: host, dateEpoch: epoch)
                    .environment(\.colorScheme, .light)
                    .environment(\.theme, theme)
                    .frame(width: 390, height: 320)
                    .background(Color.white)
            )
            return snapshotBitmap(hosting)
        }

        // Settle the trailing `more` node's paging state before snapshotting so MoreNodeView's
        // .onAppear -> host.loadMore async transition (ProgressView -> retry Button) cannot race
        // between fastList and genericList captures under CPU load.
        host.loadMore("older:support", query: "before_id=m1")
        host.settle()
        let pagingSettled = expectation(description: "more paging settled on main queue")
        DispatchQueue.main.async { pagingSettled.fulfill() }
        wait(for: [pagingSettled], timeout: 5)
        XCTAssertEqual(host.paging["older:support"], .failed)

        for (label, theme) in [("system", Theme.system), ("cora", Theme.cora)] {
            XCTAssertEqual(
                try XCTUnwrap(hostedPixels(fastList, theme: theme)),
                try XCTUnwrap(hostedPixels(genericList, theme: theme)),
                "Mixed List fast run must match generic NodeBodyView pixel-for-pixel under \(label) theme"
            )

            // Sectioned list with FastTextRowView (FeedbackScreen note rows).
            let fastNote = Self.makeNode("row", id: "n0", children: [
                Self.makeNode("text", text: "Note body"),
                Self.makeNode("date", text: "2026-11-19T06:21:00Z", props: ["style": "caption", "tone": "secondary"]),
            ])
            let genericNote = Self.makeNode("row", id: "n0", children: [
                Self.makeNode("text", id: "k0", text: "Note body"),
                Self.makeNode("date", text: "2026-11-19T06:21:00Z", props: ["style": "caption", "tone": "secondary"]),
            ])
            let fastSectionList = Self.makeNode("list", children: [Self.makeNode("section", id: "s0", text: "Notes", children: [fastNote])])
            let genericSectionList = Self.makeNode("list", children: [Self.makeNode("section", id: "s0", text: "Notes", children: [genericNote])])
            XCTAssertEqual(FastListNode.partition(fastSectionList.children[0].children, theme: theme).runKind, .unrolledTextRows)
            XCTAssertEqual(FastListNode.partition(genericSectionList.children[0].children, theme: theme).runKind, .general)
            XCTAssertEqual(
                try XCTUnwrap(hostedPixels(fastSectionList, theme: theme)),
                try XCTUnwrap(hostedPixels(genericSectionList, theme: theme)),
                "Sectioned List FastTextRowView must match generic NodeBodyView pixel-for-pixel under \(label) theme"
            )
        }

        // In-place 1-row redraw inside a hosted List must update rendered pixels.
        let beforeUpdate = try XCTUnwrap(hostedPixels(fastList, theme: .system))
        let updatedList = Self.makeNode("list", children: [summary, makeRow("m0", subject: "Updated Subject Line", keyedChild: false), makeRow("m1", subject: "Beta", keyedChild: false), more])
        let afterUpdate = try XCTUnwrap(hostedPixels(updatedList, theme: .system))
        XCTAssertNotEqual(beforeUpdate, afterUpdate, "In-place single-row edit in List must redraw visibly")
    }

    @MainActor
    func testSectionActionsAndSafeAreaBarRenderWithoutDuplicatingChromeInPageContent() throws {
        var barDraws = 0
        var actionDraws = 0
        var views = Screens()
        views.register("BarProbe") { _, _ -> Text in
            barDraws += 1
            return Text("Bar Probe")
        }
        views.register("ActionProbe") { _, _ -> Text in
            actionDraws += 1
            return Text("Action Probe")
        }
        let host = makeHost(views: views)

        // Section with section-actions renders cleanly and keeps fast-row body rendering intact.
        let sectionedList = Self.makeNode("list", children: [
            Self.makeNode("section", text: "Inbox", children: [
                Self.makeNode("section-actions", children: [
                    Self.makeNode("button", text: "Mark Read", action: "mark_read"),
                    Self.makeNode("swift", text: "ActionProbe"),
                ]),
                Self.makeNode("section-actions"),
                Self.makeNode("row", id: "r1", children: [Self.makeNode("text", text: "First")]),
                Self.makeNode("row", id: "r2", children: [Self.makeNode("text", text: "Second")]),
            ]),
            Self.makeNode("section", children: [
                Self.makeNode("section-actions", props: ["with": "tint red"], children: [
                    Self.makeNode("button", text: "Clear", action: "clear"),
                ]),
                Self.makeNode("row", id: "r3", children: [Self.makeNode("text", text: "Third")]),
            ]),
        ])
        let (listWin, listHost) = hostInWindow(NodeView(node: sectionedList, route: host.root, host: host).frame(height: 320), height: 320)
        defer { listWin.orderOut(nil) }
        XCTAssertNotNil(snapshotBitmap(listHost), "Sectioned list with section-actions must render cleanly")
        XCTAssertLessThanOrEqual(actionDraws, 1, "section-actions must not be rendered as an extra body row")

        // Page with safe-area-bar extracts it out of page content (rendered once via safeAreaBar, never doubled as a regular child).
        let pageWithBars = Self.makeNode("screen", children: [
            Self.makeNode("navigation", props: ["title": "Orders"], children: [
                Self.makeNode("text", text: "Order #42"),
                Self.makeNode("safe-area-bar", props: ["edge": "bottom", "alignment": "center", "spacing": "8"], children: [
                    Self.makeNode("swift", text: "BarProbe"),
                ]),
                Self.makeNode("safe-area-bar", props: ["edge": "top", "alignment": "leading"], children: [
                    Self.makeNode("text", text: "Top Strip"),
                ]),
                Self.makeNode("safe-area-bar", props: ["edge": "trailing", "alignment": "bottom", "spacing": "invalid"], children: [
                    Self.makeNode("text", text: "Side"),
                ]),
                Self.makeNode("safe-area-bar", props: ["edge": "bottom"]),
            ]),
        ])
        let (pageWin, pageHost) = hostInWindow(NodeView(node: pageWithBars, route: host.root, host: host, first: true), height: 400)
        defer { pageWin.orderOut(nil) }
        XCTAssertGreaterThan(pageHost.fittingSize.height, 0)
        XCTAssertEqual(barDraws, 1, "safe-area-bar must render once through the bar modifier and never twice as regular page content")

        // Single safe-area-bar path also renders cleanly.
        let singleBarPage = Self.makeNode("screen", children: [
            Self.makeNode("text", text: "Body"),
            Self.makeNode("safe-area-bar", props: ["edge": "bottom", "alignment": "trailing", "spacing": "4"], children: [
                Self.makeNode("text", text: "Footer Bar"),
            ]),
        ])
        XCTAssertNotNil(render(NodeView(node: singleBarPage, route: host.root, host: host), height: 240))
    }

    private final class StateProbeBox {
        var tokens: [UUID] = []
        var appearCount = 0
    }

    private struct StatefulProbeView: View {
        @State private var token = UUID()
        let box: StateProbeBox

        var body: some View {
            let _ = record()
            Text("Probe \(token.uuidString.prefix(4))")
                .onAppear { box.appearCount += 1 }
        }

        private func record() {
            if box.tokens.last != token {
                box.tokens.append(token)
            }
        }
    }

    private final class DynamicNodeModel: ObservableObject {
        @Published var node: Node
        init(_ node: Node) { self.node = node }
    }

    private struct DynamicNodeHost: View {
        @ObservedObject var model: DynamicNodeModel
        let route: Route
        let host: AppHost
        var first = false

        var body: some View {
            NodeView(node: model.node, route: route, host: host, first: first)
        }
    }

    @MainActor
    private func pumpLayout(_ hosting: NSHostingView<AnyView>, rounds: Int = 3) {
        for _ in 0..<rounds {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            hosting.layoutSubtreeIfNeeded()
        }
    }

    @MainActor
    func testSafeAreaBarsPreservePageStateAcrossBarCountAndEdgeTransitions() throws {
        let box = StateProbeBox()
        var views = Screens()
        views.register("PageStateProbe") { _, _ in StatefulProbeView(box: box) }
        let host = makeHost(views: views)

        func makePage(bars: [Node]) -> Node {
            Self.makeNode("screen", children: [
                Self.makeNode("navigation", props: ["title": "Orders"], children: [
                    Self.makeNode("swift", text: "PageStateProbe"),
                    Self.makeNode("text", text: "Order #42"),
                ] + bars),
            ])
        }

        let model = DynamicNodeModel(makePage(bars: []))
        let (window, hosting) = hostInWindow(
            DynamicNodeHost(model: model, route: host.root, host: host, first: true).frame(height: 400),
            height: 400
        )
        defer { window.orderOut(nil) }
        pumpLayout(hosting)

        let initialToken = try XCTUnwrap(box.tokens.first, "page state probe should mount")
        XCTAssertEqual(box.appearCount, 1)

        // 0 -> 1 bar (bottom).
        model.node = makePage(bars: [
            Self.makeNode("safe-area-bar", id: "bar-1", props: ["edge": "bottom", "alignment": "center", "spacing": "8"], children: [
                Self.makeNode("text", text: "Summary"),
            ]),
        ])
        pumpLayout(hosting)
        XCTAssertEqual(box.tokens, [initialToken], "adding first safe-area-bar must preserve page @State")

        // 1 -> 2 bars on same edge (stacked VStack).
        model.node = makePage(bars: [
            Self.makeNode("safe-area-bar", id: "bar-1", props: ["edge": "bottom", "alignment": "center", "spacing": "8"], children: [
                Self.makeNode("text", text: "Summary"),
            ]),
            Self.makeNode("safe-area-bar", id: "bar-2", props: ["edge": "bottom", "alignment": "leading", "spacing": "4"], children: [
                Self.makeNode("text", text: "Actions"),
            ]),
        ])
        pumpLayout(hosting)
        XCTAssertEqual(box.tokens, [initialToken], "stacking multiple safe-area-bars must preserve page @State")

        // Move bars to different edges (vertical -> horizontal & top).
        model.node = makePage(bars: [
            Self.makeNode("safe-area-bar", id: "bar-top", props: ["edge": "top", "alignment": "leading"], children: [
                Self.makeNode("text", text: "Filter"),
            ]),
            Self.makeNode("safe-area-bar", id: "bar-lead", props: ["edge": "leading", "alignment": "top", "spacing": "6"], children: [
                Self.makeNode("text", text: "Rail"),
            ]),
            Self.makeNode("safe-area-bar", id: "bar-trail-1", props: ["edge": "trailing", "alignment": "bottom"], children: [
                Self.makeNode("text", text: "Side 1"),
            ]),
            Self.makeNode("safe-area-bar", id: "bar-trail-2", props: ["edge": "trailing", "alignment": "center"], children: [
                Self.makeNode("text", text: "Side 2"),
            ]),
        ])
        pumpLayout(hosting)
        XCTAssertEqual(box.tokens, [initialToken], "changing safe-area-bar edges/axes must preserve page @State")

        // -> 0 bars again.
        model.node = makePage(bars: [])
        pumpLayout(hosting)
        XCTAssertEqual(box.tokens, [initialToken], "removing all safe-area-bars must preserve page @State")
        XCTAssertEqual(box.appearCount, 1, "page child should never tear down and reappear during bar transitions")

        // Empty SafeAreaBarsModifier must add zero height or width inset compared to plain content.
        let plainContext = RenderContext(route: host.root, host: host, first: false, idle: false, styled: "", renderTheme: RenderTheme(.system), lineLimit: nil, dateEpoch: Moment.dayEpoch())
        let plainBox = Text("Inset Check").frame(width: 120, height: 40)
        let (baseWin, baseHost) = hostInWindow(plainBox, width: 200, height: 200)
        defer { baseWin.orderOut(nil) }
        let (modWin, modHost) = hostInWindow(plainBox.modifier(SafeAreaBarsModifier(bars: [], context: plainContext)), width: 200, height: 200)
        defer { modWin.orderOut(nil) }
        XCTAssertEqual(baseHost.fittingSize.width, modHost.fittingSize.width, accuracy: 0.5)
        XCTAssertEqual(baseHost.fittingSize.height, modHost.fittingSize.height, accuracy: 0.5)
    }

    @MainActor
    func testSectionActionsPreserveSectionAndRowStateAcrossEmptyAndPopulatedToggles() throws {
        let box = StateProbeBox()
        var views = Screens()
        views.register("SectionRowProbe") { _, _ in StatefulProbeView(box: box) }
        let host = makeHost(views: views)

        func makeList(actions: [Node]) -> Node {
            Self.makeNode("list", children: [
                Self.makeNode("section", id: "inbox-section", text: "Inbox", children: actions + [
                    Self.makeNode("row", id: "probe-row", children: [
                        Self.makeNode("swift", text: "SectionRowProbe"),
                    ]),
                    Self.makeNode("row", id: "second-row", children: [
                        Self.makeNode("text", text: "Second"),
                    ]),
                ]),
            ])
        }

        let model = DynamicNodeModel(makeList(actions: []))
        let (window, hosting) = hostInWindow(
            DynamicNodeHost(model: model, route: host.root, host: host).frame(height: 320),
            height: 320
        )
        defer { window.orderOut(nil) }
        pumpLayout(hosting)

        let initialToken = try XCTUnwrap(box.tokens.first, "section row probe should mount")
        XCTAssertEqual(box.appearCount, 1)

        // Empty -> populated section_actions.
        model.node = makeList(actions: [
            Self.makeNode("section-actions", id: "sa-1", children: [
                Self.makeNode("button", text: "Mark Read", action: "mark_read"),
            ]),
        ])
        pumpLayout(hosting)
        XCTAssertEqual(box.tokens, [initialToken], "adding section-actions must preserve Section and row @State")

        // Populated -> multiple action groups.
        model.node = makeList(actions: [
            Self.makeNode("section-actions", id: "sa-1", children: [
                Self.makeNode("button", text: "Mark Read", action: "mark_read"),
            ]),
            Self.makeNode("section-actions", id: "sa-2", props: ["with": "tint red"], children: [
                Self.makeNode("button", text: "Clear", action: "clear"),
            ]),
        ])
        pumpLayout(hosting)
        XCTAssertEqual(box.tokens, [initialToken], "updating section-actions groups must preserve Section and row @State")

        // Populated -> empty section-actions node -> absent.
        model.node = makeList(actions: [Self.makeNode("section-actions", id: "sa-empty")])
        pumpLayout(hosting)
        XCTAssertEqual(box.tokens, [initialToken], "emptying section-actions must preserve Section and row @State")

        model.node = makeList(actions: [])
        pumpLayout(hosting)
        XCTAssertEqual(box.tokens, [initialToken], "removing section-actions must preserve Section and row @State")
        XCTAssertEqual(box.appearCount, 1, "row inside Section should never tear down and reappear")
    }

    @MainActor
    func testContentToolbarAndOverflowMenuExtractFromPageAndPreservePageState() throws {
        let box = StateProbeBox()
        var toolbarDraws = 0
        var overflowDraws = 0
        var views = Screens()
        views.register("ToolbarPageProbe") { _, _ in StatefulProbeView(box: box) }
        views.register("ContentToolbarProbe") { _, _ -> Text in
            toolbarDraws += 1
            return Text("Content Toolbar Probe")
        }
        views.register("OverflowMenuProbe") { _, _ -> Text in
            overflowDraws += 1
            return Text("Overflow Menu Probe")
        }
        let host = makeHost(views: views)

        func makePage(contentToolbar: [Node], overflowMenu: [Node]) -> Node {
            Self.makeNode("screen", children: [
                Self.makeNode("navigation", props: ["title": "Editor"], children: [
                    Self.makeNode("swift", text: "ToolbarPageProbe"),
                    Self.makeNode("text", text: "Document"),
                ] + contentToolbar + overflowMenu),
            ])
        }

        let model = DynamicNodeModel(makePage(contentToolbar: [], overflowMenu: []))
        let (window, hosting) = hostInWindow(
            DynamicNodeHost(model: model, route: host.root, host: host, first: true).frame(height: 360),
            height: 360
        )
        defer { window.orderOut(nil) }
        pumpLayout(hosting)

        let initialToken = try XCTUnwrap(box.tokens.first, "page state probe should mount")
        XCTAssertEqual(box.appearCount, 1)

        // Toggle content-toolbar and toolbar-overflow-menu from empty -> populated -> multiple -> empty.
        model.node = makePage(
            contentToolbar: [
                Self.makeNode("content-toolbar", children: [
                    Self.makeNode("swift", text: "ContentToolbarProbe"),
                    Self.makeNode("button", text: "Filter", action: "filter"),
                ]),
            ],
            overflowMenu: [
                Self.makeNode("toolbar-overflow-menu", children: [
                    Self.makeNode("swift", text: "OverflowMenuProbe"),
                    Self.makeNode("button", text: "Export", action: "export"),
                ]),
            ]
        )
        pumpLayout(hosting)
        XCTAssertEqual(box.tokens, [initialToken], "adding content-toolbar and toolbar-overflow-menu must preserve page @State")
        XCTAssertEqual(toolbarDraws, 0, "content-toolbar must not render inside regular page body")
        XCTAssertEqual(overflowDraws, 0, "toolbar-overflow-menu must not render inside regular page body")

        model.node = makePage(
            contentToolbar: [Self.makeNode("content-toolbar")],
            overflowMenu: [Self.makeNode("toolbar-overflow-menu")]
        )
        pumpLayout(hosting)
        XCTAssertEqual(box.tokens, [initialToken], "emptying content-toolbar and toolbar-overflow-menu must preserve page @State")

        model.node = makePage(contentToolbar: [], overflowMenu: [])
        pumpLayout(hosting)
        XCTAssertEqual(box.tokens, [initialToken], "removing content-toolbar and toolbar-overflow-menu must preserve page @State")
        XCTAssertEqual(box.appearCount, 1, "page child should never tear down during toolbar slot transitions")
    }
    #endif

    // MARK: - SectionNodeView & SafeAreaBarSpec

    func testSectionNodeViewSplitExtractsActionsAndPreservesFastPath() {
        let row1 = Self.makeNode("row", id: "r1", children: [Self.makeNode("text", text: "One")])
        let row2 = Self.makeNode("row", id: "r2", children: [Self.makeNode("text", text: "Two")])

        let plain = SectionNodeView.split([row1, row2])
        XCTAssertEqual(plain.body, [row1, row2])
        XCTAssertTrue(plain.actionGroups.isEmpty)

        let emptyActions = Self.makeNode("section-actions")
        let populatedActions = Self.makeNode("section-actions", children: [
            Self.makeNode("button", text: "Edit", action: "edit"),
        ])
        let moreActions = Self.makeNode("section-actions", children: [
            Self.makeNode("button", text: "Add", action: "add"),
        ])
        let mixed = SectionNodeView.split([emptyActions, row1, populatedActions, row2, moreActions])
        XCTAssertEqual(mixed.body, [row1, row2])
        XCTAssertEqual(mixed.actionGroups, [populatedActions, moreActions])
    }

    func testSafeAreaBarSpecParsesEdgesAlignmentsSpacingAndInvalidFallbacks() {
        let defaultSpec = SafeAreaBarSpec.parse(edge: "", alignment: "", spacing: "")
        XCTAssertEqual(defaultSpec, SafeAreaBarSpec(placement: .vertical(.bottom, .center), spacing: nil))

        let topLeading = SafeAreaBarSpec.parse(edge: "top", alignment: "leading", spacing: "12.5")
        XCTAssertEqual(topLeading, SafeAreaBarSpec(placement: .vertical(.top, .leading), spacing: 12.5))

        let bottomTrailingZero = SafeAreaBarSpec.parse(edge: "BOTTOM", alignment: "TRAILING", spacing: "0")
        XCTAssertEqual(bottomTrailingZero, SafeAreaBarSpec(placement: .vertical(.bottom, .trailing), spacing: 0))

        let leadingTop = SafeAreaBarSpec.parse(edge: "leading", alignment: "top", spacing: "6")
        XCTAssertEqual(leadingTop, SafeAreaBarSpec(placement: .horizontal(.leading, .top), spacing: 6))

        let trailingBottom = SafeAreaBarSpec.parse(edge: "trailing", alignment: "bottom", spacing: "4")
        XCTAssertEqual(trailingBottom, SafeAreaBarSpec(placement: .horizontal(.trailing, .bottom), spacing: 4))

        let baseline = SafeAreaBarSpec.parse(edge: "leading", alignment: "first-text-baseline", spacing: "")
        XCTAssertEqual(baseline, SafeAreaBarSpec(placement: .horizontal(.leading, .firstTextBaseline), spacing: nil))

        // Invalid edge, alignment, and spacing values fall back cleanly without trapping.
        for badSpacing in ["", " ", "-5", "nan", "inf", "abc"] {
            let spec = SafeAreaBarSpec.parse(edge: "unknown", alignment: "bogus", spacing: badSpacing)
            XCTAssertEqual(spec, SafeAreaBarSpec(placement: .vertical(.bottom, .center), spacing: nil))
        }

        XCTAssertTrue(SafeAreaBarSpec.isHorizontalEdge("leading"))
        XCTAssertTrue(SafeAreaBarSpec.isHorizontalEdge("TRAILING"))
        XCTAssertFalse(SafeAreaBarSpec.isHorizontalEdge("top"))
        XCTAssertFalse(SafeAreaBarSpec.isHorizontalEdge("bottom"))
        XCTAssertFalse(SafeAreaBarSpec.isHorizontalEdge(""))

        // SplitNavigation.isRoot ignores safe-area-bar, content-toolbar, and toolbar-overflow-menu chrome just like bottom/toolbar/search-bar.
        let splitScreen = Self.makeNode("screen", children: [
            Self.makeNode("split-navigation", children: [
                Self.makeNode("split-sidebar"),
                Self.makeNode("split-detail"),
            ]),
            Self.makeNode("safe-area-bar", props: ["edge": "bottom"], children: [Self.makeNode("text", text: "Bar")]),
            Self.makeNode("content-toolbar", children: [Self.makeNode("button", text: "Filter", action: "filter")]),
            Self.makeNode("toolbar-overflow-menu", children: [Self.makeNode("button", text: "Export", action: "export")]),
        ])
        XCTAssertTrue(SplitNavigation.isRoot(splitScreen))

        let navSplitScreen = Self.makeNode("screen", children: [
            Self.makeNode("navigation", props: ["title": "Split"], children: [
                Self.makeNode("split-navigation", children: [
                    Self.makeNode("split-sidebar"),
                    Self.makeNode("split-detail"),
                ]),
                Self.makeNode("content-toolbar", children: [Self.makeNode("button", text: "Filter", action: "filter")]),
                Self.makeNode("toolbar-overflow-menu", children: [Self.makeNode("button", text: "Export", action: "export")]),
            ]),
        ])
        XCTAssertTrue(SplitNavigation.isRoot(navSplitScreen))

        // TabChrome also extracts content-toolbar items attached to tab_view.
        let tabsWithContentToolbar = Self.makeNode("tabs", props: ["name": "tab"], children: [
            Self.makeNode("content-toolbar", children: [Self.makeNode("button", text: "Filter", action: "filter")]),
            Self.makeNode("tab", text: "Inbox", props: ["value": "inbox"]),
        ])
        XCTAssertEqual(TabChrome.extract(from: tabsWithContentToolbar).contentToolbarItems.map(\.text), ["Filter"])
    }

    func testSafeAreaBarBucketsPartitionsAllFourEdgesAndSkipsEmptyBars() {
        let topBar = Self.makeNode("safe-area-bar", id: "top", props: ["edge": "top", "alignment": "leading", "spacing": "6"], children: [Self.makeNode("text", text: "Top")])
        let bottomDefault = Self.makeNode("safe-area-bar", id: "b1", children: [Self.makeNode("text", text: "Bottom 1")])
        let bottomExplicit = Self.makeNode("safe-area-bar", id: "b2", props: ["edge": "bottom", "alignment": "trailing", "spacing": "0"], children: [Self.makeNode("text", text: "Bottom 2")])
        let leadingBar = Self.makeNode("safe-area-bar", id: "lead", props: ["edge": "leading", "alignment": "top"], children: [Self.makeNode("text", text: "Lead")])
        let trailingBar = Self.makeNode("safe-area-bar", id: "trail", props: ["edge": "trailing", "alignment": "bottom", "spacing": "4"], children: [Self.makeNode("text", text: "Trail")])
        let emptyBar = Self.makeNode("safe-area-bar", id: "empty", props: ["edge": "top"])

        let buckets = SafeAreaBarBuckets.partition([topBar, bottomDefault, emptyBar, leadingBar, bottomExplicit, trailingBar])
        XCTAssertEqual(buckets.top.map(\.node), [topBar])
        XCTAssertEqual(buckets.top.map(\.spec), [SafeAreaBarSpec(placement: .vertical(.top, .leading), spacing: 6)])
        XCTAssertEqual(buckets.bottom.map(\.node), [bottomDefault, bottomExplicit])
        XCTAssertEqual(buckets.leading.map(\.node), [leadingBar])
        XCTAssertEqual(buckets.trailing.map(\.node), [trailingBar])
        XCTAssertEqual(buckets.trailing.map(\.spec), [SafeAreaBarSpec(placement: .horizontal(.trailing, .bottom), spacing: 4)])
    }

    func testSafeAreaBarsEdgeSpacingAndInterBarPaddingHonorEveryBarSpec() {
        let b1 = SafeAreaBarBuckets.Entry(
            node: Self.makeNode("safe-area-bar", id: "b1", children: [Self.makeNode("text", text: "One")]),
            spec: SafeAreaBarSpec.parse(edge: "bottom", alignment: "leading", spacing: "12")
        )
        let b2 = SafeAreaBarBuckets.Entry(
            node: Self.makeNode("safe-area-bar", id: "b2", children: [Self.makeNode("text", text: "Two")]),
            spec: SafeAreaBarSpec.parse(edge: "bottom", alignment: "trailing", spacing: "20")
        )
        let b3 = SafeAreaBarBuckets.Entry(
            node: Self.makeNode("safe-area-bar", id: "b3", children: [Self.makeNode("text", text: "Three")]),
            spec: SafeAreaBarSpec.parse(edge: "bottom", alignment: "center", spacing: "")
        )

        XCTAssertEqual(SafeAreaBarsModifier.edgeSpacing(for: [], edge: .bottom), 0)
        XCTAssertEqual(SafeAreaBarsModifier.edgeSpacing(for: [b1, b2, b3], edge: .bottom), 12)
        XCTAssertEqual(SafeAreaBarsModifier.interBarPadding(at: 0, in: [b1, b2, b3], edge: .bottom).amount, 0)
        XCTAssertEqual(SafeAreaBarsModifier.interBarPadding(at: 1, in: [b1, b2, b3], edge: .bottom).edge, .top)
        XCTAssertEqual(SafeAreaBarsModifier.interBarPadding(at: 1, in: [b1, b2, b3], edge: .bottom).amount, 20)
        XCTAssertEqual(SafeAreaBarsModifier.interBarPadding(at: 2, in: [b1, b2, b3], edge: .bottom).edge, .top)
        XCTAssertEqual(SafeAreaBarsModifier.interBarPadding(at: 2, in: [b1, b2, b3], edge: .bottom).amount, SafeAreaBarsModifier.defaultStackedSpacing)

        let t1 = SafeAreaBarBuckets.Entry(
            node: Self.makeNode("safe-area-bar", id: "t1", children: [Self.makeNode("text", text: "Top 1")]),
            spec: SafeAreaBarSpec.parse(edge: "top", alignment: "leading", spacing: "6")
        )
        let t2 = SafeAreaBarBuckets.Entry(
            node: Self.makeNode("safe-area-bar", id: "t2", children: [Self.makeNode("text", text: "Top 2")]),
            spec: SafeAreaBarSpec.parse(edge: "top", alignment: "trailing", spacing: "14")
        )
        XCTAssertEqual(SafeAreaBarsModifier.edgeSpacing(for: [t1, t2], edge: .top), 14)
        XCTAssertEqual(SafeAreaBarsModifier.interBarPadding(at: 0, in: [t1, t2], edge: .top).edge, .bottom)
        XCTAssertEqual(SafeAreaBarsModifier.interBarPadding(at: 0, in: [t1, t2], edge: .top).amount, 6)
        XCTAssertEqual(SafeAreaBarsModifier.interBarPadding(at: 1, in: [t1, t2], edge: .top).amount, 0)

        let l1 = SafeAreaBarBuckets.Entry(
            node: Self.makeNode("safe-area-bar", id: "l1", children: [Self.makeNode("text", text: "L1")]),
            spec: SafeAreaBarSpec.parse(edge: "leading", alignment: "top", spacing: "4")
        )
        let l2 = SafeAreaBarBuckets.Entry(
            node: Self.makeNode("safe-area-bar", id: "l2", children: [Self.makeNode("text", text: "L2")]),
            spec: SafeAreaBarSpec.parse(edge: "leading", alignment: "bottom", spacing: "10")
        )
        XCTAssertEqual(SafeAreaBarsModifier.edgeSpacing(for: [l1, l2], edge: .leading), 10)
        XCTAssertEqual(SafeAreaBarsModifier.interBarPadding(at: 0, in: [l1, l2], edge: .leading).edge, .trailing)
        XCTAssertEqual(SafeAreaBarsModifier.interBarPadding(at: 0, in: [l1, l2], edge: .leading).amount, 4)
        XCTAssertEqual(SafeAreaBarsModifier.interBarPadding(at: 1, in: [l1, l2], edge: .leading).amount, 0)

        let r1 = SafeAreaBarBuckets.Entry(
            node: Self.makeNode("safe-area-bar", id: "r1", children: [Self.makeNode("text", text: "R1")]),
            spec: SafeAreaBarSpec.parse(edge: "trailing", alignment: "top", spacing: "5")
        )
        let r2 = SafeAreaBarBuckets.Entry(
            node: Self.makeNode("safe-area-bar", id: "r2", children: [Self.makeNode("text", text: "R2")]),
            spec: SafeAreaBarSpec.parse(edge: "trailing", alignment: "bottom", spacing: "18")
        )
        XCTAssertEqual(SafeAreaBarsModifier.edgeSpacing(for: [r1, r2], edge: .trailing), 5)
        XCTAssertEqual(SafeAreaBarsModifier.interBarPadding(at: 0, in: [r1, r2], edge: .trailing).amount, 0)
        XCTAssertEqual(SafeAreaBarsModifier.interBarPadding(at: 1, in: [r1, r2], edge: .trailing).edge, .leading)
        XCTAssertEqual(SafeAreaBarsModifier.interBarPadding(at: 1, in: [r1, r2], edge: .trailing).amount, 18)
    }

    #if os(macOS)
    private struct AppViewOpensProbe: View {
        @Environment(\.opens) private var opens
        let capture: (Opens) -> Void

        var body: some View {
            Color.clear
                .frame(width: 10, height: 10)
                .onAppear { capture(opens) }
                .task { capture(opens) }
        }
    }

    @MainActor
    func testAppViewOpensReplaceSwapsHostPathTopInPlaceAndFiresOpenActionOnce() throws {
        final class CustomRootEngine: Engine {
            private let base = FakeEngine()
            private let rootJSON: String
            var calls: [String] {
                get { base.calls }
                set { base.calls = newValue }
            }
            var raises: Set<String> {
                get { base.raises }
                set { base.raises = newValue }
            }
            var noticeAfter: [String: String] {
                get { base.noticeAfter }
                set { base.noticeAfter = newValue }
            }
            init(rootJSON: String) { self.rootJSON = rootJSON }
            func boot(database: String) -> Bool { base.boot(database: database) }
            func open(database: String) -> Bool { base.open(database: database) }
            func notice() -> String { base.notice() }
            func error() -> String { base.error() }
            func onExchange(_ answer: @escaping (String) -> String) { base.onExchange(answer) }
            func call(_ entry: String, _ input: String) -> String? {
                let fallback = base.call(entry, input)
                if entry == "render",
                   let object = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any],
                   (object["screen"] as? String) == "mailbox" {
                    return rootJSON
                }
                return fallback
            }
        }

        let engine = CustomRootEngine(
            rootJSON: #"{"kind":"screen","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":[{"kind":"navigation","id":"","text":"","action":"","params":{},"args":{},"props":{"title":"Mailbox"},"children":[{"kind":"swift","id":"","text":"RootOpensProbe","action":"","params":{},"args":{},"props":{},"children":[]}]}]}"#
        )

        var capturedOpens: Opens?
        var views = Screens()
        views.register("RootOpensProbe") { _, _ in AppViewOpensProbe { capturedOpens = $0 } }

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

        let (window, hosting) = hostInWindow(AppView(host: host), height: 400)
        defer { window.orderOut(nil) }
        pumpLayout(hosting)
        host.settle()

        let opens = try XCTUnwrap(capturedOpens, "AppView must expose Opens environment")
        let canReplace = try XCTUnwrap(opens.canReplace, "AppView must provide Opens.canReplace")
        let replace = try XCTUnwrap(opens.replace, "AppView must provide Opens.replace")

        // When host.path is empty, canReplace() is false and replace is a no-op.
        XCTAssertFalse(canReplace())
        let thread0 = Route("thread", ["id": "0"])
        engine.calls = []
        replace(thread0)
        host.settle()
        XCTAssertEqual(host.path, [])
        XCTAssertNil(host.screens[thread0])
        XCTAssertEqual(engine.calls.filter { $0.contains(" open") }, [])

        // Push two routes onto host.path, then replace the top route in place.
        let thread1 = Route("thread", ["id": "1"])
        let thread2 = Route("thread", ["id": "2"])
        let thread3 = Route("thread", ["id": "3"])
        try XCTUnwrap(opens.push)(thread1)
        host.settle()
        try XCTUnwrap(opens.push)(thread2)
        host.settle()
        XCTAssertTrue(canReplace())
        XCTAssertEqual(host.path, [thread1, thread2])

        engine.calls = []
        replace(thread3)
        host.settle()
        XCTAssertEqual(host.path, [thread1, thread3])
        XCTAssertNotNil(host.screens[thread1])
        XCTAssertNil(host.screens[thread2], "replaced top route must be evicted from host.screens")
        XCTAssertNotNil(host.screens[thread3], "replacement route must be drawn")
        XCTAssertEqual(engine.calls.filter { $0 == "action thread id=3 open" }.count, 1, "\(engine.calls)")

        // Replacing with the same top route is a no-op and does not re-fire open.
        engine.calls = []
        replace(thread3)
        host.settle()
        XCTAssertEqual(engine.calls.filter { $0.contains(" open") }, [], "\(engine.calls)")

        // Popping back does not fire open.
        engine.calls = []
        host.path.removeLast()
        host.settle()
        XCTAssertEqual(host.path, [thread1])
        XCTAssertEqual(engine.calls.filter { $0.contains(" open") }, [], "\(engine.calls)")

        // ItemNodeView.replace respects Opens.canReplace: replaces stack top when pushed,
        // and falls back to host.replace(with:) on the root screen when path is empty.
        let thread4 = Route("thread", ["id": "4"])
        ItemNodeView.replace(thread4, opens: opens, host: host)
        host.settle()
        XCTAssertEqual(host.path, [thread4], "pushed ItemNodeView replace must swap top route in place")
        XCTAssertEqual(host.root, Route("mailbox", ["member": "maya", "inbox": "support"]))

        // The screen on show stays until the next one is drawn, which is told
        // it opened once, however often the button is tapped.
        let thread5 = Route("thread", ["id": "5"])
        var drawnInTime: Bool?
        let watching = host.$path.dropFirst().sink { if $0.last == thread5 { drawnInTime = host.screens[thread5] != nil } }
        engine.calls = []
        ItemNodeView.replace(thread5, opens: opens, host: host)
        ItemNodeView.replace(thread5, opens: opens, host: host)
        XCTAssertEqual(host.path, [thread4], "nothing is put in its place before there is something to see")
        host.settle()
        watching.cancel()
        XCTAssertEqual(host.path, [thread5])
        XCTAssertEqual(drawnInTime, true)
        XCTAssertEqual(engine.calls.filter { $0 == "action thread id=5 open" }.count, 1, "\(engine.calls)")

        // One that cannot be drawn goes there all the same, with what is wrong.
        let thread6 = Route("thread", ["id": "6"])
        engine.raises = ["render"]
        ItemNodeView.replace(thread6, opens: opens, host: host)
        host.settle()
        XCTAssertEqual(host.path, [thread6])
        host.settle()
        XCTAssertNotEqual(host.status.error, "")
        engine.raises = []

        // What opening it changed is told, though it was drawn right after.
        let thread8 = Route("thread", ["id": "8"])
        var changes = 0
        host.changed = { changes += 1 }
        engine.noticeAfter = ["action": "records_changed"]
        ItemNodeView.replace(thread8, opens: opens, host: host)
        host.settle()
        XCTAssertEqual(host.path, [thread8])
        XCTAssertEqual(changes, 1)
        engine.noticeAfter = [:]
        host.changed = nil

        // Who opened a page meanwhile keeps it, and the screen under it.
        let thread9 = Route("thread", ["id": "9"])
        ItemNodeView.replace(thread9, opens: opens, host: host)
        host.path.append(Route("page:/help"))
        host.settle()
        XCTAssertEqual(host.path, [thread8, Route("page:/help")])
        host.path = [thread8]

        // Who went back before it was drawn stays there.
        let thread7 = Route("thread", ["id": "7"])
        ItemNodeView.replace(thread7, opens: opens, host: host)
        host.path = []
        host.settle()
        XCTAssertEqual(host.path, [])
        XCTAssertNil(host.screens[thread7])

        host.settle()
        let billingRoot = Route("mailbox", ["member": "maya", "inbox": "billing"])
        ItemNodeView.replace(billingRoot, opens: opens, host: host)
        host.settle()
        XCTAssertEqual(host.root, billingRoot, "root ItemNodeView replace must switch host.root when stack path is empty")
    }

    @MainActor
    func testSafeAreaBarsEmptyHasZeroVisualAndInsetOverheadAndMultiBarHonorsEachBarsAlignmentAndSpacing() throws {
        let host = makeHost()
        let plainContext = RenderContext(route: host.root, host: host, first: false, idle: false, styled: "", renderTheme: RenderTheme(.system), lineLimit: nil, dateEpoch: Moment.dayEpoch())

        // 1. Empty SafeAreaBarsModifier must produce identical pixels and zero safe-area inset overhead.
        let sample = ZStack {
            Color.white
            Text("Plain Content").foregroundStyle(.black)
        }
        .frame(width: 240, height: 160)
        .environment(\.colorScheme, .light)

        func snapshot<V: View>(_ view: V) -> Data? {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            return renderer.cgImage?.dataProvider?.data as Data?
        }

        let basePixels = try XCTUnwrap(snapshot(sample))
        let emptyModPixels = try XCTUnwrap(snapshot(sample.modifier(SafeAreaBarsModifier(bars: [], context: plainContext))))
        XCTAssertEqual(basePixels, emptyModPixels, "empty SafeAreaBarsModifier must add zero visual or layout overhead")

        var baseInsets: EdgeInsets?
        var modInsets: EdgeInsets?
        let baseInsetProbe = Color.clear
            .frame(width: 200, height: 160)
            .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { baseInsets = $0 }
        let modInsetProbe = Color.clear
            .frame(width: 200, height: 160)
            .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { modInsets = $0 }
            .modifier(SafeAreaBarsModifier(bars: [], context: plainContext))
        let (baseWin, baseHosting) = hostInWindow(baseInsetProbe, height: 160)
        defer { baseWin.orderOut(nil) }
        let (modWin, modHosting) = hostInWindow(modInsetProbe, height: 160)
        defer { modWin.orderOut(nil) }
        pumpLayout(baseHosting)
        pumpLayout(modHosting)
        XCTAssertEqual(baseInsets, modInsets, "empty SafeAreaBarsModifier must add zero safe-area insets on any edge")

        // 2. Multiple bars sharing the bottom edge honor each bar's own alignment and spacing.
        var leadingBarFrame: CGRect?
        var trailingBarFrame: CGRect?
        var views = Screens()
        views.register("BarOneProbe") { _, _ in
            Color.red.frame(width: 50, height: 20)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { leadingBarFrame = $0 }
        }
        views.register("BarTwoProbe") { _, _ in
            Color.blue.frame(width: 50, height: 20)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { trailingBarFrame = $0 }
        }
        let multiHost = makeHost(views: views)
        let multiContext = RenderContext(route: multiHost.root, host: multiHost, first: false, idle: false, styled: "", renderTheme: RenderTheme(.system), lineLimit: nil, dateEpoch: Moment.dayEpoch())

        func measureBottomBars(secondSpacing: String) throws -> (first: CGRect, second: CGRect) {
            leadingBarFrame = nil
            trailingBarFrame = nil
            let bars = [
                Self.makeNode("safe-area-bar", id: "b1", props: ["edge": "bottom", "alignment": "leading", "spacing": "4"], children: [
                    Self.makeNode("swift", text: "BarOneProbe"),
                ]),
                Self.makeNode("safe-area-bar", id: "b2", props: ["edge": "bottom", "alignment": "trailing", "spacing": secondSpacing], children: [
                    Self.makeNode("swift", text: "BarTwoProbe"),
                ]),
            ]
            let view = Color.clear
                .frame(width: 300, height: 200)
                .modifier(SafeAreaBarsModifier(bars: bars, context: multiContext))
            let (win, hosting) = hostInWindow(view, width: 300, height: 200)
            defer { win.orderOut(nil) }
            pumpLayout(hosting, rounds: 4)
            return (try XCTUnwrap(leadingBarFrame), try XCTUnwrap(trailingBarFrame))
        }

        let compact = try measureBottomBars(secondSpacing: "0")
        XCTAssertLessThan(compact.first.minX + 50, compact.second.minX, "second bottom bar with trailing alignment must sit to the right of leading-aligned first bar: first=\(compact.first) second=\(compact.second)")

        let spaced = try measureBottomBars(secondSpacing: "24")
        let compactGap = abs(compact.second.minY - compact.first.maxY)
        let spacedGap = abs(spaced.second.minY - spaced.first.maxY)
        XCTAssertGreaterThan(spacedGap, compactGap + 16, "second bottom bar's own spacing must increase vertical separation: compact=\(compactGap) spaced=\(spacedGap)")
    }
    #endif

    @MainActor
    func testStyledCardSurfaceKindAndUnboundedHeaderTailClassification() {
        let host = makeHost()
        let plainContext = RenderContext(route: host.root, host: host, first: false, idle: false, styled: "", renderTheme: .system, lineLimit: nil)
        let limitedContext = RenderContext(route: host.root, host: host, first: false, idle: false, styled: "", renderTheme: .system, lineLimit: 2)

        func styledRow(cardWith: String, pillWith: String, icon: String = "unread", dateWith: String = "font caption\ncolor muted\nmonospaced") -> Node {
            Self.makeNode("row", id: "s1", params: ["thread": "s1"], props: ["link": "thread", "with": cardWith], children: [
                Self.makeNode("stack", props: ["axis": "horizontal"], children: [
                    Self.makeNode("image", text: icon, props: ["with": "color accent"]),
                    Self.makeNode("text", text: "Sam Ortiz", props: ["with": "font headline\ncolor ink\nlines 1"]),
                    Self.makeNode("spacer"),
                    Self.makeNode("text", text: "Support", props: ["with": pillWith]),
                    Self.makeNode("date", text: "2026-11-19T06:21:00Z", props: ["with": dateWith]),
                ]),
                Self.makeNode("text", text: "Subject", props: ["with": "font subheadline\nweight semibold\nlines 1"]),
                Self.makeNode("text", text: "Preview", props: ["with": "color secondary\nopacity 0.9\nlines 2"]),
                Self.makeNode("swipe", text: "Archive", action: "archive", props: ["role": "destructive", "image": "archive"]),
            ])
        }

        let standardPill = "font caption2\nbold\ncolor white\npadding-x 6\npadding-y 2\nbackground tint\ncorner 6"
        let standardCard = "padding 10\nbackground surface\ncorner 12\nopacity 0.85"
        let standard = styledRow(cardWith: standardCard, pillWith: standardPill)

        XCTAssertEqual(FastListNode.styledCardSurfaceKind([standard], range: 0..<1, theme: .system), .noBackground)
        XCTAssertEqual(FastListNode.styledCardSurfaceKind([standard], range: 0..<1, theme: .cora), .paddedBackground)
        XCTAssertTrue(FastListNode.allSplitHeadersUnboundedTail([standard], range: 0..<1, context: plainContext))
        XCTAssertFalse(FastListNode.allSplitHeadersUnboundedTail([standard], range: 0..<1, context: limitedContext))

        // Zero-padding card or uneven card corners must stay on the clipped path.
        let unpaddedCard = styledRow(cardWith: "background surface\ncorner 12", pillWith: standardPill)
        XCTAssertEqual(FastListNode.styledCardSurfaceKind([unpaddedCard], range: 0..<1, theme: .system), .clipped)
        let unevenCard = styledRow(cardWith: "padding 10\nbackground surface\ncorner 12 4 12 4", pillWith: standardPill)
        XCTAssertEqual(FastListNode.styledCardSurfaceKind([unevenCard], range: 0..<1, theme: .cora), .clipped)

        // Zero-padding pill, zero-vertical-padding pill with horizontal inset < radius,
        // or unspoken raw SF Symbol icon must stay on the clipped path.
        let unpaddedPill = styledRow(cardWith: standardCard, pillWith: "font caption2\ncolor white\nbackground tint\ncorner 6")
        XCTAssertEqual(FastListNode.styledCardSurfaceKind([unpaddedPill], range: 0..<1, theme: .system), .clipped)
        let flatVerticalPill = styledRow(cardWith: standardCard, pillWith: "font caption2\ncolor white\npadding-x 6\nbackground tint\ncorner 16")
        XCTAssertEqual(FastListNode.styledCardSurfaceKind([flatVerticalPill], range: 0..<1, theme: .system), .clipped)
        XCTAssertFalse(ParsedStyle.of("padding-x 6\nbackground tint\ncorner 16").boxSpec?.pillPaddingCoversCorner ?? true)
        XCTAssertFalse(ParsedStyle.of("padding-x 4\nbackground tint\ncorner 10").boxSpec?.pillPaddingCoversCorner ?? true)
        XCTAssertTrue(ParsedStyle.of(standardPill).textTailBoxSpec?.pillPaddingCoversCorner ?? false)
        let unspokenIcon = styledRow(cardWith: standardCard, pillWith: standardPill, icon: "star.fill")
        XCTAssertEqual(FastListNode.styledCardSurfaceKind([unspokenIcon], range: 0..<1, theme: .system), .clipped)
        XCTAssertFalse(FastListNode.allSplitHeadersUnboundedTail([unspokenIcon], range: 0..<1, context: plainContext))

        // Explicit lines on trailing date or pill opts out of bare unbounded header tail.
        let limitedDate = styledRow(cardWith: standardCard, pillWith: standardPill, dateWith: "font caption\nlines 1")
        XCTAssertFalse(FastListNode.allSplitHeadersUnboundedTail([limitedDate], range: 0..<1, context: plainContext))
        let limitedPill = styledRow(cardWith: standardCard, pillWith: standardPill + "\nlines 1")
        XCTAssertFalse(FastListNode.allSplitHeadersUnboundedTail([limitedPill], range: 0..<1, context: plainContext))
    }

    #if os(macOS)
    @MainActor
    func testModifiedLeafStyleApplyNonMotionRetainsCornerClippingOnArbitraryContainers() throws {
        let host = makeHost()
        let overflowChild = Self.makeNode("text", text: "X", props: [
            "with": "padding 14\nbackground red\noffset-x -28\noffset-y -28"
        ])
        let clippedContainer = Self.makeNode("stack", props: ["with": "padding 10\ncorner 12"], children: [overflowChild])
        let unclippedContainer = Self.makeNode("stack", props: ["with": "padding 10"], children: [overflowChild])

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        let hosting = NSHostingView(rootView: AnyView(EmptyView()))
        hosting.frame = NSRect(x: 0, y: 0, width: 160, height: 120)
        window.contentView = hosting

        func render(_ node: Node) throws -> Data {
            hosting.rootView = AnyView(
                NodeView(node: node, route: host.root, host: host)
                    .environment(\.colorScheme, .light)
                    .environment(\.theme, .system)
                    .frame(width: 160, height: 120)
                    .background(Color.white)
            )
            return try XCTUnwrap(snapshotBitmap(hosting))
        }

        let clippedPixels = try render(clippedContainer)
        let unclippedPixels = try render(unclippedContainer)
        XCTAssertNotEqual(
            clippedPixels,
            unclippedPixels,
            "ModifiedLeafStyle.applyNonMotion must keep .clipShape on arbitrary padding+corner containers even without a background"
        )
    }

    @MainActor
    func testMoreNodeViewKeepsSpinnerIdentityAndLoadsConsecutivePagesInPlace() throws {
        final class PagingScreenEngine: Engine, @unchecked Sendable {
            private let lock = NSLock()
            private var query: String? = "type=Message&before_id=m50"
            private var rows = ["m50"]

            var syncs: Bool { true }
            func boot(database: String) -> Bool { true }
            func open(database: String) -> Bool { true }
            func onExchange(_ answer: @escaping (String) -> String) {}
            func notice() -> String { "" }
            func error() -> String { "HistoryError" }

            func setState(query: String?, rows: [String]) {
                lock.withLock {
                    self.query = query
                    self.rows = rows
                }
            }

            func call(_ entry: String, _ input: String) -> String? {
                switch entry {
                case "cursor":
                    return "cursor=1 pending=0 bootstrap=ready identity= notices=0"
                case "sync_plan":
                    return "{\"push\":\"\",\"bootstrap\":false}"
                case "sync":
                    return "unchanged"
                case "history":
                    lock.withLock {
                        if query == "type=Message&before_id=m50" {
                            // Replies-only page: visible rows stay unchanged, query advances to page 2.
                            query = "type=Message&before_id=r1"
                        } else if query == "type=Message&before_id=r1" {
                            // Advance to r2, which then stays unchanged to prove no looping.
                            query = "type=Message&before_id=r2"
                        }
                    }
                    return ""
                case "render":
                    let (currentQuery, currentRows) = lock.withLock { (query, rows) }
                    var parts: [String] = []
                    if let currentQuery {
                        parts.append("{\"kind\":\"more\",\"id\":\"older:history\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{\"query\":\"\(currentQuery)\"},\"children\":[]}")
                    }
                    for row in currentRows {
                        parts.append("{\"kind\":\"row\",\"id\":\"\(row)\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[{\"kind\":\"text\",\"id\":\"\",\"text\":\"\(row)\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[]}]}")
                    }
                    return "{\"kind\":\"screen\",\"id\":\"\",\"text\":\"History\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[{\"kind\":\"stack\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(parts.joined(separator: ","))]}]}"
                default:
                    return ""
                }
            }
        }

        func firstSpinner(in root: NSView) -> NSProgressIndicator? {
            var stack: [NSView] = [root]
            while let view = stack.popLast() {
                if let indicator = view as? NSProgressIndicator { return indicator }
                stack.append(contentsOf: view.subviews)
            }
            return nil
        }

        func pumpUntil(
            _ hosting: NSHostingView<AnyView>,
            timeout: TimeInterval = 3,
            _ condition: () -> Bool
        ) {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition(), Date() < deadline {
                hosting.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            hosting.layoutSubtreeIfNeeded()
        }

        let lock = NSLock()
        var fetched: [String] = []
        let page1Entered = DispatchSemaphore(value: 0)
        let releasePage1 = DispatchSemaphore(value: 0)
        let page2Entered = DispatchSemaphore(value: 0)
        let releasePage2 = DispatchSemaphore(value: 0)
        var failNext = false

        let engine = PagingScreenEngine()
        let route = Route("channel", ["channel": "history"])
        let host = AppHost(
            engine: engine,
            root: route,
            store: { _ in AppHost.Store(database: "/tmp/more-view-stability.sqlite3", endpoint: "http://example.test/chat") },
            exchange: { request in
                let line = String(request.prefix { $0 != "\n" }).replacingOccurrences(of: "http://example.test", with: "")
                let shouldFail = lock.withLock {
                    if line.contains("/records?") { fetched.append(line) }
                    return failNext
                }
                if line.contains("before_id=m50") {
                    page1Entered.signal()
                    releasePage1.wait()
                } else if line.contains("before_id=r1") {
                    page2Entered.signal()
                    releasePage2.wait()
                }
                if shouldFail, line.contains("/records?") { return Transport.offline }
                return "200\n{\"records\":[]}"
            },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        host.start()
        host.settle()

        let (window, hosting) = hostInWindow(
            ScreenView(route: route, host: host, first: true),
            width: 390,
            height: 240
        )
        defer {
            releasePage1.signal()
            releasePage2.signal()
            window.orderOut(nil)
        }

        // 1. Initial appear fetches page 1 with a non-empty spinner.
        XCTAssertEqual(page1Entered.wait(timeout: .now() + 3), .success)
        let spinnerBefore = try XCTUnwrap(firstSpinner(in: hosting), "MoreNodeView should render a ProgressView")
        let spinnerIDBefore = ObjectIdentifier(spinnerBefore)
        XCTAssertGreaterThan(spinnerBefore.frame.width, 0)
        XCTAssertGreaterThan(spinnerBefore.frame.height, 0)

        // 2. Releasing page 1 updates `query` in place and automatically fetches page 2
        //    WITHOUT tearing down or recreating the spinner view.
        releasePage1.signal()
        pumpUntil(hosting) {
            lock.withLock { fetched.contains("GET /chat/records?type=Message&before_id=r1") }
        }
        XCTAssertEqual(page2Entered.wait(timeout: .now() + 3), .success)
        let spinnerDuringPage2 = try XCTUnwrap(firstSpinner(in: hosting), "Spinner must remain mounted across query changes")
        XCTAssertEqual(
            ObjectIdentifier(spinnerDuringPage2),
            spinnerIDBefore,
            "MoreNodeView must keep spinner view identity instead of tearing down via .id(query)"
        )
        XCTAssertGreaterThan(spinnerDuringPage2.frame.width, 0)
        XCTAssertGreaterThan(spinnerDuringPage2.frame.height, 0)

        // 3. Releasing page 2 advances to r2 (which fetches once and keeps query at r2 without looping).
        releasePage2.signal()
        pumpUntil(hosting) {
            lock.withLock { fetched.count >= 3 } && host.paging["older:history"] == nil
        }
        // Pump extra turns to verify unchanged `query` does NOT loop.
        for _ in 0..<5 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.015))
            hosting.layoutSubtreeIfNeeded()
        }
        host.settle()
        XCTAssertEqual(
            [
                "GET /chat/records?type=Message&before_id=m50",
                "GET /chat/records?type=Message&before_id=r1",
                "GET /chat/records?type=Message&before_id=r2",
            ],
            lock.withLock { fetched },
            "MoreNodeView must load each new query once and stop when query stops changing"
        )

        // 4. Failed state must not spuriously auto-load even if query changes.
        lock.withLock { failNext = true }
        host.loadMore("older:history", query: "type=Message&before_id=r2")
        host.settle()
        XCTAssertEqual(host.paging["older:history"], .failed)
        pumpUntil(hosting) { firstSpinner(in: hosting) == nil }
        let countAfterFailure = lock.withLock { fetched.count }
        engine.setState(query: "type=Message&before_id=r3", rows: ["m50"])
        host.screens[route] = Self.makeNode("screen", text: "History", children: [
            Self.makeNode("stack", children: [
                Self.makeNode("more", id: "older:history", props: ["query": "type=Message&before_id=r3"]),
                Self.makeNode("row", id: "m50", children: [Self.makeNode("text", text: "m50")]),
            ]),
        ])
        for _ in 0..<4 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.015))
            hosting.layoutSubtreeIfNeeded()
        }
        host.settle()
        XCTAssertEqual(lock.withLock { fetched.count }, countAfterFailure, "Failed MoreNodeView must not auto-load when query changes")

        // 5. Clearing `.failed` remounts the spinner and fetches the pending query;
        //    once disappeared (off-screen), subsequent query changes must not trigger a load.
        lock.withLock { failNext = false }
        host.paging["older:history"] = nil
        pumpUntil(hosting) {
            lock.withLock { fetched.contains("GET /chat/records?type=Message&before_id=r3") }
                && host.paging["older:history"] == nil
                && firstSpinner(in: hosting) != nil
        }
        XCTAssertTrue(
            lock.withLock { fetched.contains("GET /chat/records?type=Message&before_id=r3") },
            "Clearing .failed must fetch the pending r3 query"
        )
        XCTAssertNil(host.paging["older:history"])
        XCTAssertNotNil(firstSpinner(in: hosting))

        hosting.rootView = AnyView(Text("Scrolled away").frame(width: 390, height: 240))
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        let countAfterDisappear = lock.withLock { fetched.count }
        host.screens[route] = Self.makeNode("screen", text: "History", children: [
            Self.makeNode("stack", children: [
                Self.makeNode("more", id: "older:history", props: ["query": "type=Message&before_id=r4"]),
                Self.makeNode("row", id: "m50", children: [Self.makeNode("text", text: "m50")]),
            ]),
        ])
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        host.settle()
        XCTAssertEqual(lock.withLock { fetched.count }, countAfterDisappear, "Off-screen MoreNodeView must not load on query change")
    }
    #endif

    func testMoreNodeViewTriggerHandlesConsecutivePagesNoLoopOffscreenAndFailed() {
        let q1 = MoreNodeView.PageTarget(key: "older:history", query: "before_id=m50")
        let q2 = MoreNodeView.PageTarget(key: "older:history", query: "before_id=r1")
        let q3 = MoreNodeView.PageTarget(key: "older:history", query: "before_id=r2")
        let q4 = MoreNodeView.PageTarget(key: "older:history", query: "before_id=r3")

        var trigger = MoreNodeView.Trigger()

        // Updating before appearing does nothing.
        XCTAssertFalse(trigger.update(q1, state: nil))

        // First appear loads q1.
        XCTAssertTrue(trigger.appear(q1, state: nil))
        XCTAssertTrue(trigger.visible)
        XCTAssertEqual(trigger.lastRequested, q1)

        // Duplicate appear or update with unchanged q1 does not loop.
        XCTAssertFalse(trigger.appear(q1, state: nil))
        XCTAssertFalse(trigger.update(q1, state: nil))

        // Query changing while still loading is deferred without clobbering lastRequested,
        // then triggers once paging state clears to nil.
        XCTAssertFalse(trigger.update(q2, state: .loading))
        XCTAssertEqual(trigger.lastRequested, q1)
        XCTAssertTrue(trigger.update(q2, state: nil))
        XCTAssertEqual(trigger.lastRequested, q2)

        // Direct query advance while idle loads once.
        XCTAssertTrue(trigger.update(q3, state: nil))
        XCTAssertFalse(trigger.update(q3, state: nil))

        // Disappearing suppresses loads while off-screen; reappearing loads the current query.
        trigger.disappear()
        XCTAssertFalse(trigger.visible)
        XCTAssertNil(trigger.lastRequested)
        XCTAssertFalse(trigger.update(q4, state: nil))
        XCTAssertTrue(trigger.appear(q4, state: nil))

        // Failed state suppresses automatic appear/update loads; retry (state == .loading)
        // records the in-flight target without duplicating and still follows the next query.
        trigger.disappear()
        XCTAssertFalse(trigger.appear(q4, state: .failed))
        XCTAssertFalse(trigger.update(q1, state: .failed))
        trigger.disappear()
        XCTAssertFalse(trigger.appear(q4, state: .loading))
        XCTAssertEqual(trigger.lastRequested, q4)
        XCTAssertFalse(trigger.update(q4, state: nil))
        XCTAssertTrue(trigger.update(q1, state: nil))
    }

    #if os(macOS)
    @MainActor
    func testAppViewOpensDoesNotRetainHostAcrossTeardown() async throws {
        let gate = ReplaceAnnouncementGate()
        defer { gate.reset() }
        gate.install()

        weak var weakHost: AppHost?
        var retainedOpens: Opens?
        let blockEntered = DispatchSemaphore(value: 0)
        let releaseBlock = DispatchSemaphore(value: 0)
        defer { releaseBlock.signal() }

        do {
            let engine = SheetProbeEngine()
            var opensWaiter: CheckedContinuation<Opens, Never>?
            var views = Screens()
            views.register("SheetProbe") { _, _ in
                SheetOpensProbe { opens in
                    retainedOpens = opens
                    if let waiter = opensWaiter {
                        opensWaiter = nil
                        waiter.resume(returning: opens)
                    }
                }
            }

            let host = AppHost(
                engine: engine,
                root: Route("feedback"),
                views: views,
                store: { _ in AppHost.Store(database: "", endpoint: "") },
                exchange: { _ in "200\n" },
                clock: ManualClock(),
                reachability: ManualReachability()
            )
            weakHost = host
            host.start()
            await drainHost(host)

            let (window, hosting) = hostInWindow(AppView(host: host))
            let opens: Opens = if let existing = retainedOpens {
                existing
            } else {
                await withCheckedContinuation { continuation in
                    opensWaiter = continuation
                }
            }
            retainedOpens = opens

            tearDownHostedWindow(window, hosting: hosting)
            flushMainRunLoop()
            await drainHost(host)

            let replace = try XCTUnwrap(opens.replace)
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)
            host.ready(Route("appview_retain_target"), patience: 10) {
                replace(Route("thread", ["id": "99"]))
            }
        }

        flushMainRunLoop()
        await gate.drainMainActor()

        XCTAssertNil(weakHost, "AppView Opens closures must not retain AppHost")

        let opens = try XCTUnwrap(retainedOpens)
        XCTAssertEqual(opens.canReplace?(), false, "AppView canReplace must return false after AppHost deallocation")
        opens.replace?(Route("thread", ["id": "100"]))
        await gate.drainMainActor()
        XCTAssertEqual(gate.waitCalls, 0, "deallocated AppView replace must be a silent no-op")
    }
    #endif
}
