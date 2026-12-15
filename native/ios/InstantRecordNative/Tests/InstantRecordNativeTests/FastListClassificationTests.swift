import XCTest
@testable import InstantRecordNative

@MainActor
final class FastListClassificationTests: XCTestCase {
    private func makeHost() -> AppHost {
        AppHost(
            engine: FakeEngine(),
            root: Route("mailbox", ["member": "maya"]),
            store: { _ in AppHost.Store(database: "", endpoint: "") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
    }

    private func makeNode(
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

    /// Returns two 2-entry dictionaries containing `targetKey: targetValue` paired with an inert key:
    /// `first` places `targetKey` at `startIndex` (`e0`), and `second` places `targetKey` at `index(after: startIndex)` (`e1`).
    /// Trying both insertion orders handles linear-probe wrap-around when `targetKey` hashes to bucket 0 or the last bucket.
    private func makeTwoEntryDictsAtBothSlots(
        targetKey: String,
        targetValue: String,
        excluding forbidden: Set<String> = []
    ) -> (first: [String: String], second: [String: String]) {
        var atFirst: [String: String]?
        var atSecond: [String: String]?
        for n in 0..<128 {
            let otherKey = "filler_\(n)"
            if otherKey == targetKey || forbidden.contains(otherKey) { continue }
            var targetFirst: [String: String] = [:]
            targetFirst[targetKey] = targetValue
            targetFirst[otherKey] = "inert"

            var otherFirst: [String: String] = [:]
            otherFirst[otherKey] = "inert"
            otherFirst[targetKey] = targetValue

            for d in [targetFirst, otherFirst] {
                if d[d.startIndex].key == targetKey {
                    if atFirst == nil { atFirst = d }
                } else {
                    if atSecond == nil { atSecond = d }
                }
            }
            if let first = atFirst, let second = atSecond {
                return (first, second)
            }
        }
        return (
            atFirst ?? [targetKey: targetValue, "filler_a": "inert"],
            atSecond ?? [targetKey: targetValue, "filler_b": "inert"]
        )
    }

    private func makeTwoTextRow(id: String = "r1", props: [String: String] = ["link": "letter"]) -> Node {
        makeNode("row", id: id, props: props, children: [
            makeNode("text", text: "Person", props: ["style": "headline", "lines": "1"]),
            makeNode("text", text: "Subject", props: ["tone": "secondary", "lines": "2"]),
        ])
    }

    private func makeUnrolledTextRow(id: String = "u1", count: Int = 2) -> Node {
        let children = (0..<count).map { makeNode("text", text: "Line \($0)") }
        return makeNode("row", id: id, children: children)
    }

    private func makePlainInboxRow(
        id: String = "m1",
        icon: String? = "unread",
        dateProps: [String: String] = ["style": "caption", "tone": "secondary"]
    ) -> Node {
        var headerChildren: [Node] = []
        if let icon {
            headerChildren.append(makeNode("image", text: icon, props: ["tone": "accent"]))
        }
        headerChildren.append(makeNode("text", text: "Sam Ortiz", props: ["style": "headline", "lines": "1"]))
        headerChildren.append(makeNode("spacer"))
        headerChildren.append(makeNode("date", text: "2026-11-19T06:21:00Z", props: dateProps))
        return makeNode("row", id: id, params: ["thread": id], props: ["link": "thread"], children: [
            makeNode("stack", props: ["axis": "horizontal"], children: headerChildren),
            makeNode("text", text: "Subject", props: ["lines": "1"]),
            makeNode("text", text: "Preview", props: ["style": "subheadline", "tone": "secondary", "lines": "2"]),
            makeNode("swipe", text: "Archive", action: "archive", args: ["id": id], props: ["role": "destructive", "image": "archive"]),
        ])
    }

    private func makeStyledInboxRow(
        id: String = "s1",
        rowWith: String = "padding 10\nbackground surface\ncorner 12\nopacity 0.85",
        icon: String? = "unread",
        pillWith: String = "font caption2\nbold\ncolor white\npadding-x 6\npadding-y 2\nbackground tint\ncorner 6",
        dateProps: [String: String] = ["with": "font caption\ncolor muted\nmonospaced"]
    ) -> Node {
        var headerChildren: [Node] = []
        if let icon {
            headerChildren.append(makeNode("image", text: icon, props: ["with": "color accent"]))
        }
        headerChildren.append(makeNode("text", text: "Sam Ortiz", props: ["with": "font headline\ncolor ink\nlines 1"]))
        headerChildren.append(makeNode("spacer"))
        headerChildren.append(makeNode("text", text: "Support", props: ["with": pillWith]))
        headerChildren.append(makeNode("date", text: "2026-11-19T06:21:00Z", props: dateProps))
        return makeNode("row", id: id, params: ["thread": id], props: ["link": "thread", "with": rowWith], children: [
            makeNode("stack", props: ["axis": "horizontal"], children: headerChildren),
            makeNode("text", text: "Subject", props: ["with": "font subheadline\nweight semibold\nlines 1"]),
            makeNode("text", text: "Preview", props: ["with": "color secondary\nopacity 0.9\nlines 2"]),
            makeNode("swipe", text: "Archive", action: "archive", args: ["id": id], props: ["role": "destructive", "image": "archive"]),
        ])
    }

    // MARK: - Small-dictionary fast paths

    func testPropValueCoversZeroOneTwoAndThreePlusEntries() {
        XCTAssertNil(FastListNode.propValue([:], "with"))

        XCTAssertEqual(FastListNode.propValue(["with": "font body"], "with"), "font body")
        XCTAssertEqual(FastListNode.propValue(["with": ""], "with"), "")
        XCTAssertNil(FastListNode.propValue(["tone": "accent"], "with"))

        let (atFirst, atSecond) = makeTwoEntryDictsAtBothSlots(targetKey: "with", targetValue: "padding 8")
        XCTAssertEqual(atFirst[atFirst.startIndex].key, "with")
        XCTAssertNotEqual(atSecond[atSecond.startIndex].key, "with")
        XCTAssertEqual(FastListNode.propValue(atFirst, "with"), "padding 8")
        XCTAssertEqual(FastListNode.propValue(atSecond, "with"), "padding 8")
        XCTAssertNil(FastListNode.propValue(atFirst, "missing"))

        let (emptyFirst, emptySecond) = makeTwoEntryDictsAtBothSlots(targetKey: "with", targetValue: "")
        XCTAssertEqual(FastListNode.propValue(emptyFirst, "with"), "")
        XCTAssertEqual(FastListNode.propValue(emptySecond, "with"), "")

        let three = ["a": "1", "with": "corner 12", "c": "3"]
        XCTAssertEqual(FastListNode.propValue(three, "with"), "corner 12")
        XCTAssertEqual(FastListNode.propValue(["a": "1", "with": "", "c": "3"], "with"), "")
        XCTAssertNil(FastListNode.propValue(three, "missing"))
    }

    func testRowLinkAndWithCoversZeroOneTwoAndThreePlusEntries() {
        func assertResult(_ props: [String: String], hasLink: Bool, rawWith: String, file: StaticString = #filePath, line: UInt = #line) {
            let result = FastListNode.rowLinkAndWith(props)
            XCTAssertEqual(result.hasLink, hasLink, "hasLink mismatch for \(props)", file: file, line: line)
            XCTAssertEqual(result.rawWith, rawWith, "rawWith mismatch for \(props)", file: file, line: line)
        }

        assertResult([:], hasLink: false, rawWith: "")

        assertResult(["link": "thread"], hasLink: true, rawWith: "")
        assertResult(["link": ""], hasLink: false, rawWith: "")
        assertResult(["with": "padding 10"], hasLink: false, rawWith: "padding 10")
        assertResult(["with": ""], hasLink: false, rawWith: "")
        assertResult(["tone": "accent"], hasLink: false, rawWith: "")

        assertResult(["link": "thread", "with": "padding 10"], hasLink: true, rawWith: "padding 10")
        assertResult(["link": "", "with": "padding 10"], hasLink: false, rawWith: "padding 10")
        assertResult(["link": "thread", "with": ""], hasLink: true, rawWith: "")
        assertResult(["link": "", "with": ""], hasLink: false, rawWith: "")

        let (linkFirst, linkSecond) = makeTwoEntryDictsAtBothSlots(targetKey: "link", targetValue: "thread", excluding: ["with"])
        assertResult(linkFirst, hasLink: true, rawWith: "")
        assertResult(linkSecond, hasLink: true, rawWith: "")

        let (emptyLinkFirst, emptyLinkSecond) = makeTwoEntryDictsAtBothSlots(targetKey: "link", targetValue: "", excluding: ["with"])
        assertResult(emptyLinkFirst, hasLink: false, rawWith: "")
        assertResult(emptyLinkSecond, hasLink: false, rawWith: "")

        let (withFirst, withSecond) = makeTwoEntryDictsAtBothSlots(targetKey: "with", targetValue: "corner 8", excluding: ["link"])
        assertResult(withFirst, hasLink: false, rawWith: "corner 8")
        assertResult(withSecond, hasLink: false, rawWith: "corner 8")

        assertResult(["tone": "accent", "style": "headline"], hasLink: false, rawWith: "")

        assertResult(["link": "thread", "with": "corner 12", "extra": "1"], hasLink: true, rawWith: "corner 12")
        assertResult(["link": "", "with": "corner 12", "extra": "1"], hasLink: false, rawWith: "corner 12")
        assertResult(["link": "thread", "with": "", "extra": "1"], hasLink: true, rawWith: "")
        assertResult(["a": "1", "b": "2", "c": "3"], hasLink: false, rawWith: "")
    }

    func testIsTrailingIconSwipeCoversZeroOneTwoAndThreePlusEntries() {
        XCTAssertFalse(FastListNode.isTrailingIconSwipe(makeNode("button", props: ["image": "archive"])))
        XCTAssertFalse(FastListNode.isTrailingIconSwipe(makeNode("swipe")))

        XCTAssertTrue(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: ["image": "archive"])))
        XCTAssertFalse(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: ["image": ""])))
        XCTAssertFalse(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: ["edge": "trailing"])))
        XCTAssertFalse(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: ["edge": "leading"])))

        XCTAssertFalse(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: ["edge": "leading", "image": "archive"])))
        XCTAssertTrue(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: ["edge": "trailing", "image": "archive"])))
        XCTAssertFalse(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: ["edge": "trailing", "image": ""])))
        XCTAssertFalse(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: ["edge": "trailing", "role": "destructive"])))

        let (imgFirst, imgSecond) = makeTwoEntryDictsAtBothSlots(targetKey: "image", targetValue: "archive", excluding: ["edge"])
        XCTAssertTrue(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: imgFirst)))
        XCTAssertTrue(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: imgSecond)))

        let (emptyImgFirst, emptyImgSecond) = makeTwoEntryDictsAtBothSlots(targetKey: "image", targetValue: "", excluding: ["edge"])
        XCTAssertFalse(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: emptyImgFirst)))
        XCTAssertFalse(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: emptyImgSecond)))

        let (leadingFirst, leadingSecond) = makeTwoEntryDictsAtBothSlots(targetKey: "edge", targetValue: "leading", excluding: ["image"])
        XCTAssertFalse(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: leadingFirst)))
        XCTAssertFalse(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: leadingSecond)))

        XCTAssertTrue(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: ["edge": "trailing", "role": "destructive", "image": "archive"])))
        XCTAssertTrue(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: ["role": "destructive", "tone": "accent", "image": "archive"])))
        XCTAssertFalse(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: ["edge": "leading", "role": "destructive", "image": "archive"])))
        XCTAssertFalse(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: ["edge": "trailing", "role": "destructive", "image": ""])))
        XCTAssertFalse(FastListNode.isTrailingIconSwipe(makeNode("swipe", props: ["edge": "trailing", "role": "destructive", "tone": "accent"])))
    }

    func testHasExplicitLinesCoversZeroOneTwoAndThreePlusEntries() {
        XCTAssertFalse(FastListNode.hasExplicitLines(makeNode("text", text: "Hi")))

        XCTAssertTrue(FastListNode.hasExplicitLines(makeNode("text", props: ["lines": "1"])))
        XCTAssertTrue(FastListNode.hasExplicitLines(makeNode("text", props: ["lines": ""])))
        XCTAssertTrue(FastListNode.hasExplicitLines(makeNode("text", props: ["with": "lines 2"])))
        XCTAssertTrue(FastListNode.hasExplicitLines(makeNode("text", props: ["with": "font caption\nlines 1"])))
        XCTAssertFalse(FastListNode.hasExplicitLines(makeNode("text", props: ["with": "font caption\ncolor muted"])))
        XCTAssertFalse(FastListNode.hasExplicitLines(makeNode("text", props: ["with": ""])))
        XCTAssertFalse(FastListNode.hasExplicitLines(makeNode("text", props: ["style": "caption"])))

        let (linesFirst, linesSecond) = makeTwoEntryDictsAtBothSlots(targetKey: "lines", targetValue: "1", excluding: ["with"])
        XCTAssertTrue(FastListNode.hasExplicitLines(makeNode("text", props: linesFirst)))
        XCTAssertTrue(FastListNode.hasExplicitLines(makeNode("text", props: linesSecond)))

        let (withLinesFirst, withLinesSecond) = makeTwoEntryDictsAtBothSlots(targetKey: "with", targetValue: "font caption\nlines 2", excluding: ["lines"])
        XCTAssertTrue(FastListNode.hasExplicitLines(makeNode("text", props: withLinesFirst)))
        XCTAssertTrue(FastListNode.hasExplicitLines(makeNode("text", props: withLinesSecond)))

        let (withNoLinesFirst, withNoLinesSecond) = makeTwoEntryDictsAtBothSlots(targetKey: "with", targetValue: "font caption", excluding: ["lines"])
        XCTAssertFalse(FastListNode.hasExplicitLines(makeNode("text", props: withNoLinesFirst)))
        XCTAssertFalse(FastListNode.hasExplicitLines(makeNode("text", props: withNoLinesSecond)))

        let (withEmptyFirst, withEmptySecond) = makeTwoEntryDictsAtBothSlots(targetKey: "with", targetValue: "", excluding: ["lines"])
        XCTAssertFalse(FastListNode.hasExplicitLines(makeNode("text", props: withEmptyFirst)))
        XCTAssertFalse(FastListNode.hasExplicitLines(makeNode("text", props: withEmptySecond)))

        XCTAssertTrue(FastListNode.hasExplicitLines(makeNode("text", props: ["lines": "1", "with": "font caption"])))
        XCTAssertFalse(FastListNode.hasExplicitLines(makeNode("text", props: ["style": "caption", "tone": "secondary"])))

        XCTAssertTrue(FastListNode.hasExplicitLines(makeNode("text", props: ["style": "caption", "tone": "secondary", "lines": "1"])))
        XCTAssertTrue(FastListNode.hasExplicitLines(makeNode("text", props: ["style": "caption", "tone": "secondary", "with": "lines 3"])))
        XCTAssertFalse(FastListNode.hasExplicitLines(makeNode("text", props: ["style": "caption", "tone": "secondary", "with": "font caption"])))
        XCTAssertFalse(FastListNode.hasExplicitLines(makeNode("text", props: ["style": "caption", "tone": "secondary", "with": ""])))
    }

    func testIsCardBoxWithAndIsCardBoxRowCoverEdgeCasesAndAllDictSizes() {
        let validCard = "padding 10\nbackground surface\ncorner 12\nopacity 0.85"
        let validBadgedCard = "padding 10\nbackground surface\ncorner 12\nbadge 3"

        XCTAssertFalse(FastListNode.isCardBoxWith(""))
        XCTAssertTrue(FastListNode.isCardBoxWith(validCard))
        XCTAssertTrue(FastListNode.isCardBoxWith(validBadgedCard))
        XCTAssertTrue(FastListNode.isCardBoxWith("corner 8"))
        XCTAssertFalse(FastListNode.isCardBoxWith("padding 10\nbackground surface"))
        XCTAssertFalse(FastListNode.isCardBoxWith("padding 10\ncorner 12\nlines 2"))
        XCTAssertFalse(FastListNode.isCardBoxWith("padding 10\ncorner 12\nenter fade"))
        XCTAssertFalse(FastListNode.isCardBoxWith("font headline"))

        XCTAssertFalse(FastListNode.isCardBoxRow(makeNode("row")))
        XCTAssertTrue(FastListNode.isCardBoxRow(makeNode("row", props: ["with": validCard])))
        XCTAssertFalse(FastListNode.isCardBoxRow(makeNode("row", props: ["with": ""])))
        XCTAssertFalse(FastListNode.isCardBoxRow(makeNode("row", props: ["link": "thread"])))

        let (cardFirst, cardSecond) = makeTwoEntryDictsAtBothSlots(targetKey: "with", targetValue: validCard)
        XCTAssertTrue(FastListNode.isCardBoxRow(makeNode("row", props: cardFirst)))
        XCTAssertTrue(FastListNode.isCardBoxRow(makeNode("row", props: cardSecond)))

        let (nonCardFirst, nonCardSecond) = makeTwoEntryDictsAtBothSlots(targetKey: "with", targetValue: "padding 10")
        XCTAssertFalse(FastListNode.isCardBoxRow(makeNode("row", props: nonCardFirst)))
        XCTAssertFalse(FastListNode.isCardBoxRow(makeNode("row", props: nonCardSecond)))

        XCTAssertTrue(FastListNode.isCardBoxRow(makeNode("row", props: ["link": "thread", "with": validCard, "extra": "1"])))
        XCTAssertFalse(FastListNode.isCardBoxRow(makeNode("row", props: ["link": "thread", "with": "padding 10", "extra": "1"])))
    }

    func testSplitHeaderKindFastAndMultiPropPaths() {
        let plainChildren = [
            makeNode("text", text: "Sam"),
            makeNode("spacer"),
            makeNode("date", text: "2026-11-19T06:21:00Z"),
        ]
        XCTAssertEqual(FastListNode.splitHeaderKind(makeNode("stack", props: ["axis": "horizontal"], children: plainChildren), theme: .system), .plain)
        XCTAssertNil(FastListNode.splitHeaderKind(makeNode("stack", props: ["axis": "vertical"], children: plainChildren), theme: .system))
        XCTAssertNil(FastListNode.splitHeaderKind(makeNode("stack", children: plainChildren), theme: .system))
        XCTAssertEqual(FastListNode.splitHeaderKind(makeNode("stack", props: ["axis": "horizontal", "with": ""], children: plainChildren), theme: .system), .plain)
        XCTAssertNil(FastListNode.splitHeaderKind(makeNode("stack", props: ["axis": "horizontal", "with": "padding 4"], children: plainChildren), theme: .system))
        XCTAssertEqual(FastListNode.splitHeaderKind(makeNode("stack", props: ["axis": "horizontal", "extra": "1"], children: plainChildren), theme: .system), .plain)
        XCTAssertNil(FastListNode.splitHeaderKind(makeNode("stack", id: "h1", props: ["axis": "horizontal"], children: plainChildren), theme: .system))
    }

    // MARK: - Fused FastListNode.partition(_:theme:) and parity checks

    func testPartitionEmptyAndHomogeneousLists() {
        let empty = FastListNode.partition([], theme: .system)
        XCTAssertEqual(empty, FastListNode.VerticalPartition(runKind: .general, runStart: 0, runEnd: 0, isHomogeneous: false))
        XCTAssertEqual(FastListNode.classifyVertical([], theme: .system), .general)

        let twoRows = [makeTwoTextRow(id: "r1"), makeTwoTextRow(id: "r2")]
        let twoPart = FastListNode.partition(twoRows, theme: .system)
        XCTAssertEqual(twoPart, FastListNode.VerticalPartition(
            runKind: .linkedTwoTextRows, runStart: 0, runEnd: 2,
            isHomogeneous: true, allSplitHeadersUnbounded: false, styledSurface: .clipped
        ))
        XCTAssertEqual(FastListNode.classifyVertical(twoRows, theme: .system), .linkedTwoTextRows)

        let unrolledRows = [makeUnrolledTextRow(id: "u1", count: 1), makeUnrolledTextRow(id: "u2", count: 3)]
        let unrolledPart = FastListNode.partition(unrolledRows, theme: .system)
        XCTAssertEqual(unrolledPart, FastListNode.VerticalPartition(
            runKind: .unrolledTextRows, runStart: 0, runEnd: 2,
            isHomogeneous: true, allSplitHeadersUnbounded: false, styledSurface: .clipped
        ))
        XCTAssertEqual(FastListNode.classifyVertical(unrolledRows, theme: .system), .unrolledTextRows)

        let unboundedPlain = [
            makePlainInboxRow(id: "m1", icon: "unread"),
            makePlainInboxRow(id: "m2", icon: nil),
        ]
        let unboundedPlainPart = FastListNode.partition(unboundedPlain, theme: .system)
        XCTAssertEqual(unboundedPlainPart, FastListNode.VerticalPartition(
            runKind: .linkedHeaderTwoBodySwipeRows, runStart: 0, runEnd: 2,
            isHomogeneous: true, allSplitHeadersUnbounded: true, styledSurface: .clipped
        ))

        let boundedTailPlain = [
            makePlainInboxRow(id: "m1", icon: "unread"),
            makePlainInboxRow(id: "m2", icon: "unread", dateProps: ["style": "caption", "lines": "1"]),
        ]
        let boundedTailPlainPart = FastListNode.partition(boundedTailPlain, theme: .system)
        XCTAssertEqual(boundedTailPlainPart, FastListNode.VerticalPartition(
            runKind: .linkedHeaderTwoBodySwipeRows, runStart: 0, runEnd: 2,
            isHomogeneous: true, allSplitHeadersUnbounded: false, styledSurface: .clipped
        ))

        let unspokenIconPlain = [
            makePlainInboxRow(id: "m1", icon: "trash"),
            makePlainInboxRow(id: "m2", icon: "unread"),
        ]
        let unspokenPlainPart = FastListNode.partition(unspokenIconPlain, theme: .system)
        XCTAssertFalse(unspokenPlainPart.allSplitHeadersUnbounded)
    }

    func testPartitionStyledCardSurfaceDetectionAndCombinations() {
        let standardRow = makeStyledInboxRow(id: "s1")
        let noBgRow = makeStyledInboxRow(id: "s2", rowWith: "padding 10\ncorner 12\nopacity 0.9")
        let unpaddedCardRow = makeStyledInboxRow(id: "s3", rowWith: "padding 2\nbackground surface\ncorner 12")
        let unevenCornerRow = makeStyledInboxRow(id: "s4", rowWith: "padding 10\nbackground surface\ncorner 12 0 12 0")
        let unpaddedPillRow = makeStyledInboxRow(
            id: "s5",
            pillWith: "font caption2\nbold\ncolor white\nbackground tint\ncorner 6"
        )
        let unspokenIconRow = makeStyledInboxRow(id: "s6", icon: "trash")
        let boundedDateRow = makeStyledInboxRow(
            id: "s7",
            dateProps: ["with": "font caption\ncolor muted\nlines 1"]
        )
        let boundedPillRow = makeStyledInboxRow(
            id: "s8",
            pillWith: "font caption2\nbold\ncolor white\nlines 1\npadding-x 6\npadding-y 2\nbackground tint\ncorner 6"
        )

        // System theme has nil surface color -> .noBackground; Cora theme resolves surface -> .paddedBackground
        let sysPart = FastListNode.partition([standardRow], theme: .system)
        XCTAssertTrue(sysPart.isHomogeneous)
        XCTAssertTrue(sysPart.allSplitHeadersUnbounded)
        XCTAssertEqual(sysPart.styledSurface, .noBackground)

        let coraPart = FastListNode.partition([standardRow], theme: .cora)
        XCTAssertTrue(coraPart.isHomogeneous)
        XCTAssertTrue(coraPart.allSplitHeadersUnbounded)
        XCTAssertEqual(coraPart.styledSurface, .paddedBackground)

        // Combining .noBackground + .paddedBackground yields .paddedBackground in either order
        XCTAssertEqual(FastListNode.partition([noBgRow, standardRow], theme: .cora).styledSurface, .paddedBackground)
        XCTAssertEqual(FastListNode.partition([standardRow, noBgRow], theme: .cora).styledSurface, .paddedBackground)

        // Any clipped row forces .clipped in either order
        for clippedRow in [unpaddedCardRow, unevenCornerRow, unpaddedPillRow] {
            XCTAssertEqual(FastListNode.partition([standardRow, clippedRow], theme: .cora).styledSurface, .clipped)
            XCTAssertEqual(FastListNode.partition([clippedRow, standardRow], theme: .cora).styledSurface, .clipped)
            XCTAssertTrue(FastListNode.partition([standardRow, clippedRow], theme: .cora).allSplitHeadersUnbounded)
        }

        // Unspoken icon, bounded date, or bounded pill forces allSplitHeadersUnbounded == false and styledSurface == .clipped
        for boundedRow in [unspokenIconRow, boundedDateRow, boundedPillRow] {
            let forward = FastListNode.partition([standardRow, boundedRow], theme: .cora)
            XCTAssertFalse(forward.allSplitHeadersUnbounded)
            XCTAssertEqual(forward.styledSurface, .clipped)

            let reverse = FastListNode.partition([boundedRow, standardRow], theme: .cora)
            XCTAssertFalse(reverse.allSplitHeadersUnbounded)
            XCTAssertEqual(reverse.styledSurface, .clipped)
        }
    }

    func testPartitionMixedListsStatefulBarriersAndRunSelection() {
        let summary = makeNode("swift", text: "InboxSummary")
        let field = makeNode("field", props: ["name": "q"])
        let more = makeNode("more", id: "older", props: ["query": "before_id=m2"])
        let modifiedMore = makeNode("more", id: "older", props: ["query": "before_id=m2", "with": "padding 4"])
        let spacer = makeNode("spacer")
        let plainText = makeNode("text", text: "Footer")
        let keyedText = makeNode("text", id: "explicit-footer", text: "Keyed")
        let tintedImage = makeNode("image", text: "unread", props: ["with": "color accent"])

        let inbox1 = makePlainInboxRow(id: "m1")
        let inbox2 = makePlainInboxRow(id: "m2")
        let inbox3 = makePlainInboxRow(id: "m3")
        let boundedInbox = makePlainInboxRow(id: "m4", dateProps: ["lines": "1"])
        let two1 = makeTwoTextRow(id: "r1")
        let two2 = makeTwoTextRow(id: "r2")
        let styled1 = makeStyledInboxRow(id: "s1")
        let styled2 = makeStyledInboxRow(id: "s2", rowWith: "padding 10\ncorner 12")

        // Classic mailbox shape: [swift, fast rows..., more]
        let mailbox = FastListNode.partition([summary, inbox1, inbox2, more], theme: .system)
        XCTAssertEqual(mailbox, FastListNode.VerticalPartition(
            runKind: .linkedHeaderTwoBodySwipeRows, runStart: 1, runEnd: 3,
            isHomogeneous: false, allSplitHeadersUnbounded: true, styledSurface: .clipped
        ))
        XCTAssertEqual(FastListNode.classifyVertical([summary, inbox1, inbox2, more], theme: .system), .general)

        // Mixed mailbox where one row in the fast run is bounded
        let mixedBounded = FastListNode.partition([summary, inbox1, boundedInbox, more], theme: .system)
        XCTAssertEqual(mixedBounded, FastListNode.VerticalPartition(
            runKind: .linkedHeaderTwoBodySwipeRows, runStart: 1, runEnd: 3,
            isHomogeneous: false, allSplitHeadersUnbounded: false, styledSurface: .clipped
        ))

        // Mixed styled card run with safe trailing nodes (text, spacer, tinted image, unmodified more)
        let mixedStyled = FastListNode.partition([summary, styled1, styled2, plainText, spacer, tintedImage, more], theme: .cora)
        XCTAssertEqual(mixedStyled, FastListNode.VerticalPartition(
            runKind: .styledCardHeaderTwoBodySwipeRows, runStart: 1, runEnd: 3,
            isHomogeneous: false, allSplitHeadersUnbounded: true, styledSurface: .paddedBackground
        ))

        // Stateful barrier in the middle stops backwards scan so nothing stateful can move into trailing
        let midBarrier = FastListNode.partition([inbox1, inbox2, field, two1], theme: .system)
        XCTAssertEqual(midBarrier, FastListNode.VerticalPartition(
            runKind: .linkedTwoTextRows, runStart: 3, runEnd: 4,
            isHomogeneous: false, allSplitHeadersUnbounded: false, styledSurface: .clipped
        ))

        // Stateful barrier (or modified more / keyed text) at the end keeps all children in leading
        for barrier in [summary, field, modifiedMore, keyedText] {
            let blocked = FastListNode.partition([inbox1, inbox2, barrier], theme: .system)
            XCTAssertEqual(blocked, FastListNode.VerticalPartition(
                runKind: .general, runStart: 3, runEnd: 3,
                isHomogeneous: false, allSplitHeadersUnbounded: false, styledSurface: .clipped
            ))
        }

        // Longest contiguous run wins when multiple runs appear after the last stateful node
        let earlierLonger = FastListNode.partition([summary, inbox1, inbox2, inbox3, spacer, two1, two2], theme: .system)
        XCTAssertEqual(earlierLonger, FastListNode.VerticalPartition(
            runKind: .linkedHeaderTwoBodySwipeRows, runStart: 1, runEnd: 4,
            isHomogeneous: false, allSplitHeadersUnbounded: true, styledSurface: .clipped
        ))

        // Equal-length runs keep the later run (strict `>` comparison in backwards scan)
        let equalRuns = FastListNode.partition([summary, inbox1, inbox2, spacer, styled1, styled2], theme: .cora)
        XCTAssertEqual(equalRuns, FastListNode.VerticalPartition(
            runKind: .styledCardHeaderTwoBodySwipeRows, runStart: 4, runEnd: 6,
            isHomogeneous: false, allSplitHeadersUnbounded: true, styledSurface: .paddedBackground
        ))

        // Mixed fast kinds without any stateful node
        let mixedKindsNoBarrier = FastListNode.partition([two1, inbox1, inbox2], theme: .system)
        XCTAssertEqual(mixedKindsNoBarrier, FastListNode.VerticalPartition(
            runKind: .linkedHeaderTwoBodySwipeRows, runStart: 1, runEnd: 3,
            isHomogeneous: false, allSplitHeadersUnbounded: true, styledSurface: .clipped
        ))
    }

    func testFusedPartitionMatchesStandaloneTailAndSurfaceHelpersAcrossMatrix() {
        let host = makeHost()
        let summary = makeNode("swift", text: "InboxSummary")
        let more = makeNode("more", id: "older", props: ["query": "before_id=m1"])

        let plainUnbounded = makePlainInboxRow(id: "p1", icon: "unread")
        let plainNoIcon = makePlainInboxRow(id: "p2", icon: nil)
        let plainBounded = makePlainInboxRow(id: "p3", icon: "unread", dateProps: ["lines": "1"])
        let plainUnspoken = makePlainInboxRow(id: "p4", icon: "trash")

        let styledStandard = makeStyledInboxRow(id: "s1")
        let styledNoBg = makeStyledInboxRow(id: "s2", rowWith: "padding 10\ncorner 12")
        let styledClippedCard = makeStyledInboxRow(id: "s3", rowWith: "padding 2\nbackground surface\ncorner 12")
        let styledClippedPill = makeStyledInboxRow(id: "s4", pillWith: "font caption2\nbold\ncolor white\nbackground tint\ncorner 6")
        let styledBoundedDate = makeStyledInboxRow(id: "s5", dateProps: ["with": "font caption\nlines 1"])
        let styledBoundedPill = makeStyledInboxRow(id: "s6", pillWith: "font caption2\nbold\ncolor white\nlines 1\npadding-x 6\npadding-y 2\nbackground tint\ncorner 6")
        let styledUnspoken = makeStyledInboxRow(id: "s7", icon: "trash")

        let cases: [(String, [Node])] = [
            ("homogeneous plain unbounded", [plainUnbounded, plainNoIcon]),
            ("homogeneous plain bounded end", [plainUnbounded, plainBounded]),
            ("homogeneous plain unspoken start", [plainUnspoken, plainUnbounded]),
            ("mixed plain unbounded", [summary, plainUnbounded, plainNoIcon, more]),
            ("mixed plain bounded", [summary, plainBounded, plainUnbounded, more]),
            ("homogeneous styled standard", [styledStandard]),
            ("homogeneous styled noBg + standard", [styledNoBg, styledStandard]),
            ("homogeneous styled standard + noBg", [styledStandard, styledNoBg]),
            ("homogeneous styled clipped card", [styledStandard, styledClippedCard]),
            ("homogeneous styled clipped pill", [styledClippedPill, styledStandard]),
            ("homogeneous styled bounded date", [styledStandard, styledBoundedDate]),
            ("homogeneous styled bounded pill", [styledBoundedPill, styledStandard]),
            ("homogeneous styled unspoken icon", [styledStandard, styledUnspoken]),
            ("mixed styled standard + noBg", [summary, styledStandard, styledNoBg, more]),
            ("mixed styled noBg only", [summary, styledNoBg, more]),
            ("mixed styled clipped", [summary, styledStandard, styledClippedCard, more]),
            ("mixed styled bounded", [summary, styledStandard, styledBoundedDate, more]),
        ]

        for (theme, renderTheme) in [(Theme.system, RenderTheme.system), (Theme.cora, RenderTheme.cora)] {
            let unboundedContext = RenderContext(route: host.root, host: host, first: false, idle: false, styled: "", renderTheme: renderTheme, lineLimit: nil)
            let limitedContext = RenderContext(route: host.root, host: host, first: false, idle: false, styled: "", renderTheme: renderTheme, lineLimit: 2)

            for (label, nodes) in cases {
                let partition = FastListNode.partition(nodes, theme: theme)
                let range = partition.runStart..<partition.runEnd
                XCTAssertFalse(range.isEmpty, "expected non-empty fast run for \(label)")

                let expectedUnbounded = FastListNode.allSplitHeadersUnboundedTail(nodes, range: range, context: unboundedContext)
                XCTAssertEqual(
                    partition.allSplitHeadersUnbounded,
                    expectedUnbounded,
                    "allSplitHeadersUnbounded parity failed for \(label)"
                )
                XCTAssertFalse(
                    FastListNode.allSplitHeadersUnboundedTail(nodes, range: range, context: limitedContext),
                    "context.lineLimit must disable unbounded split headers for \(label)"
                )

                if partition.runKind == .styledCardHeaderTwoBodySwipeRows {
                    let expectedSurface = FastListNode.styledCardSurfaceKind(nodes, range: range, theme: theme)
                    if partition.allSplitHeadersUnbounded {
                        XCTAssertEqual(
                            partition.styledSurface,
                            expectedSurface,
                            "styledSurface parity failed for \(label)"
                        )
                    } else {
                        XCTAssertEqual(
                            partition.styledSurface,
                            .clipped,
                            "bounded styled run should short-circuit styledSurface to .clipped for \(label)"
                        )
                    }
                }
            }
        }
    }

    func testKeyedSlicePreservesBoundsAndNodeIdentities() {
        let nodes = [
            makeNode("text", id: "a", text: "A"),
            makeNode("text", text: "B"),
            makeNode("text", id: "c", text: "C"),
            makeNode("text", text: "D"),
        ]
        let slice = KeyedSlice(nodes: nodes, lowerBound: 1, upperBound: 3)
        XCTAssertEqual(slice.startIndex, 1)
        XCTAssertEqual(slice.endIndex, 3)
        XCTAssertEqual(slice.count, 2)
        XCTAssertEqual(slice.map(\.id), ["#1", "c"])
        XCTAssertEqual(slice.map(\.index), [1, 2])
    }
}
