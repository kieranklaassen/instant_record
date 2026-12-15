import SwiftUI
import XCTest
@testable import InstantRecordNative

final class NodeTests: XCTestCase {
    private static func node(_ kind: String, id: String = "", text: String = "", action: String = "", params: [String: String] = [:], args: [String: String] = [:], props: [String: String] = [:], _ children: [String] = []) -> String {
        func strings(_ value: [String: String]) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
        }
        let quoted = [kind, id, text, action].map { String(decoding: (try? JSONSerialization.data(withJSONObject: [$0])) ?? Data(), as: UTF8.self).dropFirst().dropLast() }
        return "{\"kind\":\(quoted[0]),\"id\":\(quoted[1]),\"text\":\(quoted[2]),\"action\":\(quoted[3]),\"params\":\(strings(params)),\"args\":\(strings(args)),\"props\":\(strings(props)),\"children\":[\(children.joined(separator: ","))]}"
    }

    /// Every kind the Ruby view layer writes, with an unknown one among them.
    static let screen = node("screen", [
        node("navigation", props: ["title": "Support"], [
            node("list", props: ["refresh": "true"], [
                node("swift", text: "Summary", [
                    node("prop", text: "2", props: ["name": "unread", "type": "int"]),
                    node("prop", text: "true", props: ["name": "filtered", "type": "bool"]),
                    node("prop", text: "false", props: ["name": "more", "type": "bool"]),
                    node("prop", text: "2026-11-19T06:21:00.000000Z", props: ["name": "since", "type": "date"]),
                    node("prop", text: "Support", props: ["name": "inbox", "type": "string"]),
                    node("props", props: ["name": "people"], [
                        node("record", [node("prop", text: "Rae", props: ["name": "name", "type": "string"]),
                                        node("props", props: ["name": "tags"], [node("record", [node("prop", text: "night", props: ["name": "name", "type": "string"])])])]),
                        node("record", [node("prop", text: "Sam", props: ["name": "name", "type": "string"])]),
                    ]),
                ]),
                node("swift", text: "Nobody"),
                node("section", text: "Today", [
                    node("row", id: "m2", params: ["member": "maya", "inbox": "support", "thread": "m2"], props: ["link": "thread"], [
                        node("stack", props: ["axis": "horizontal"], [
                            node("image", text: "unread", props: ["tone": "accent"]),
                            node("text", text: "Sam \"S\" Ortiz", props: ["style": "headline", "lines": "1"]),
                            node("spacer"),
                            node("date", text: "2026-11-19T06:21:00.000000Z", props: ["style": "caption", "tone": "secondary"]),
                        ]),
                        node("text", text: "Hello\ncafé", props: ["lines": "2"]),
                        node("hologram"),
                        node("swipe", text: "Archive", action: "archive", args: ["id": "m2"], props: ["role": "destructive", "image": "archive"]),
                    ]),
                    node("row", id: "m1"),
                ]),
                node("more", id: "older:support", props: ["query": "type=MailEntry&before_id=m1"]),
            ]),
            node("toolbar", [
                node("button", text: "Archive", action: "archive", args: ["id": "m2"], props: ["image": "archive", "position": "trailing"]),
                node("button", text: "Inboxes", props: ["image": "person", "position": "leading"], [
                    node("item", text: "Support", params: ["member": "maya", "inbox": "support"], props: ["replace": "mailbox", "selected": "true"]),
                    node("item", text: "Settings", props: ["link": "settings"]),
                    node("item", text: "Empty", action: "empty", props: ["role": "destructive", "image": "trash"]),
                ]),
            ]),
            node("bottom", [
                node("field", text: "Draft", props: ["name": "body", "label": "Reply", "multiline": "true"]),
                node("button", text: "Send", action: "reply", props: ["image": "send"]),
            ]),
        ]),
    ])

    private func host(_ views: Screens = Screens(), engine: FakeEngine = FakeEngine()) -> AppHost {
        AppHost(engine: engine, root: Route("mailbox", ["member": "maya"]), views: views, store: { _ in AppHost.Store(database: "", endpoint: "") },
                exchange: { _ in "200\n" }, clock: ManualClock(), reachability: ManualReachability())
    }

    private func list() throws -> Node { try Node(json: NodeTests.screen).children[0].children[0] }

    func testATreeWithEveryKindDecodes() throws {
        let navigation = try Node(json: NodeTests.screen).children[0]
        let row = try list().children(of: "section")[0].children[0]
        let menu = navigation.children[1].children[1]

        XCTAssertEqual("Support", navigation.prop("title"))
        XCTAssertEqual(["list", "toolbar", "bottom"], navigation.children.map(\.kind))
        XCTAssertEqual("thread", row.prop("link"))
        XCTAssertEqual(["member": "maya", "inbox": "support", "thread": "m2"], row.params)
        XCTAssertEqual("Sam \"S\" Ortiz", row.children[0].children[1].text)
        XCTAssertEqual("Hello\ncafé", row.children[1].text)
        XCTAssertEqual(["archive", "m2"], [row.children(of: "swipe")[0].action, row.children(of: "swipe")[0].args["id"]])
        XCTAssertEqual([:], row.children(of: "swipe")[0].params)
        XCTAssertEqual("", row.prop("nothing"))
        XCTAssertEqual("true", try list().prop("refresh"))
        XCTAssertEqual(["leading", "item", "true", "mailbox"], [menu.prop("position"), menu.children[0].kind, menu.children[0].prop("selected"), menu.children[0].prop("replace")])
        XCTAssertEqual(["more", "older:support", "type=MailEntry&before_id=m1"], [try list().children.last?.kind, try list().children.last?.id, try list().children.last?.prop("query")])
    }

    func testARowIsKeptByItsRecordAndAnythingElseByItsPlace() throws {
        let section = try list().children(of: "section")[0]

        XCTAssertEqual(["m2", "m1"], section.keyed.map(\.key))
        XCTAssertEqual(["#0", "#1", "#2", "#3"], section.children[0].keyed.map(\.key))
    }

    func testAnswerThatIsNotAScreenDoesNotDecode() {
        XCTAssertThrowsError(try Node(json: "{\"kind\":\"row\"}"))
    }

    @MainActor
    func testEveryKindDrawsAndAnUnknownOneDrawsNothing() throws {
        let host = host()
        let screen = try Node(json: NodeTests.screen)
        let unknownNode = try list().children(of: "section")[0].children[0].children[2]
        let drawn = ImageRenderer(content: NodeView(node: screen, route: host.root, host: host, first: true).frame(width: 390, height: 700))
        let unknown = ImageRenderer(content: NodeView(node: unknownNode, route: host.root, host: host))

        XCTAssertNotNil(drawn.cgImage)
        XCTAssertNil(unknown.cgImage, "an unknown kind has no size to draw")
    }

    func testASwiftViewReadsItsPropsByNameAsTheKindTheScreenSaid() throws {
        let props = Props(try list().children[0])

        XCTAssertEqual(2, props.int("unread"))
        XCTAssertEqual([true, false], [props.bool("filtered"), props.bool("more")])
        XCTAssertEqual("Support", props["inbox"])
        XCTAssertEqual(ISO8601DateFormatter().date(from: "2026-11-19T06:21:00Z"), props.date("since"))
        XCTAssertEqual(["Rae", "Sam"], props.list("people").map { $0["name"] })
        XCTAssertEqual(["night"], props.list("people")[0].list("tags").map { $0["name"] })
    }

    func testAPropThatWasNotSentOrIsAnotherKindReadsAsNothing() throws {
        let props = Props(try list().children[0])

        XCTAssertEqual("", props["missing"])
        XCTAssertFalse(props.bool("missing"))
        XCTAssertEqual(0, props.int("missing"))
        XCTAssertNil(props.date("missing"))
        XCTAssertEqual([], props.list("missing"))
        XCTAssertEqual([], props.list("people")[1].list("tags"))
        XCTAssertEqual("2", props["unread"], "any prop reads as its text")
        XCTAssertEqual(0, props.int("inbox"))
        XCTAssertFalse(props.bool("unread"))
        XCTAssertNil(props.date("unread"))
    }

    @MainActor
    func testARegisteredSwiftViewIsDrawnWithItsPropsAndSendsItsTapsToTheScreen() throws {
        let engine = FakeEngine()
        var seen: Props?
        var actions: Actions?
        var views = Screens()
        views.register("Summary") { props, taps -> Text in
            seen = props
            actions = taps
            return Text(props["unread"])
        }
        let host = host(views, engine: engine)

        XCTAssertNotNil(ImageRenderer(content: NodeView(node: try list().children[0], route: host.root, host: host)).cgImage)
        actions?.perform("archive", ["id": "m2"])
        actions?.perform("refresh")
        host.settle()

        XCTAssertEqual(2, seen?.int("unread"))
        XCTAssertEqual(["action mailbox member=maya archive id=m2", "action mailbox member=maya refresh"], engine.calls.filter { $0.hasPrefix("action") })
    }

    @MainActor
    func testEachHostDrawsItsOwnViewForAName() throws {
        var one = Screens(), two = Screens()
        var drew: [String] = []
        one.register("Summary") { _, _ -> Text in drew.append("one"); return Text("1") }
        two.register("Summary") { _, _ -> Text in drew.append("two"); return Text("2") }
        let node = try list().children[0]

        for host in [host(one), host(two), host()] {
            XCTAssertNotNil(ImageRenderer(content: NodeView(node: node, route: host.root, host: host)).cgImage)
        }

        XCTAssertEqual(["one", "two"], drew, "the third host has no view by that name and draws the warning")
        XCTAssertEqual("No Swift view is registered as Summary", NodeView.unregistered("Summary"))
    }

    func testAnIconIsNamedByMeaningAndSpokenAndAnUnknownNameIsUsedAsGiven() {
        XCTAssertEqual(["person.crop.circle", "slider.horizontal.3", "archivebox", "tray", "circle.fill", "envelope.open", "arrow.up.circle.fill", "square.and.pencil"],
                       ["person", "filter", "archive", "inbox", "unread", "read", "send", "compose"].map(Icons.symbol))
        XCTAssertEqual(["Unread", "Archive"], ["unread", "archive"].map(Icons.spoken))
        XCTAssertEqual(["trash", ""], [Icons.symbol("trash"), Icons.spoken("trash")])
    }

    func testAMomentIsWrittenAsTheTimeTodayAndTheDayOtherwise() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = ISO8601DateFormatter().date(from: "2026-11-19T12:00:00Z")!

        XCTAssertFalse(Moment.written("2026-11-19T06:21:00.123456Z", now: now, calendar: calendar).contains("Nov"))
        XCTAssertTrue(Moment.written("2026-01-07T12:00:00.123456Z", now: now, calendar: calendar).contains("7"))
        XCTAssertEqual("soon", Moment.written("soon", now: now, calendar: calendar))
    }

    func testFastNodeParserMatchesJSONDecoderAndHandlesEscapesAndEdgeCases() throws {
        // Exact parity with JSONDecoder on the full screen fixture.
        let fast = try Node(json: NodeTests.screen)
        let standard = try JSONDecoder().decode(Node.self, from: Data(NodeTests.screen.utf8))
        XCTAssertEqual(fast, standard)

        // Escapes, surrogate pairs, escaped keys, arbitrary key order, whitespace, extra unknown keys, duplicate keys.
        let exotic = """
        {
          "extra_array": [1, -2.5e+1, true, false, null, {"nested": "ignored"}],
          "children": [],
          "props": {"escaped": "a\\nb\\tc\\r\\f\\b\\/\\\\\\"\\u00e9\\u2615\\uD83D\\uDE00"},
          "args": {"k": "first", "k": "last"},
          "params": {},
          "action": "",
          "text": "hello \\uD83D\\uDE00",
          "id": "x1",
          "\\u006b\\u0069\\u006e\\u0064": "text"
        }
        """
        let decoded = try Node(json: exotic)
        let expected = try JSONDecoder().decode(Node.self, from: Data(exotic.utf8))
        XCTAssertEqual(decoded, expected)
        XCTAssertEqual(decoded.kind, "text")
        XCTAssertEqual(decoded.text, "hello 😀")
        XCTAssertEqual(decoded.props["escaped"], "a\nb\tc\r\u{0C}\u{08}/\\\"é☕😀")
        XCTAssertEqual(decoded.args["k"], "first")
    }

    func testFastNodeParserRejectsMalformedOrIncompletePayloads() {
        let invalidPayloads = [
            "",
            "null",
            "[]",
            "{}",
            #"{"kind":"row"}"#,
            #"{"kind":123,"id":"","text":"","action":"","params":{},"args":{},"props":{},"children":[]}"#,
            #"{"kind":"row","id":"","text":"","action":"","params":[],"args":{},"props":{},"children":[]}"#,
            #"{"kind":"row","id":"","text":"","action":"","params":{"a":1},"args":{},"props":{},"children":[]}"#,
            #"{"kind":"row","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":{}}"#,
            #"{"kind":"row","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":["x"]}"#,
            #"{"kind":"row","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":[]} extra"#,
            #"{"kind":"row","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":[],}"#,
            #"{"kind":"row","id":"","text":"bad\xescape","action":"","params":{},"args":{},"props":{},"children":[]}"#,
            #"{"kind":"row","id":"","text":"\uD800","action":"","params":{},"args":{},"props":{},"children":[]}"#,
            #"{"kind":"row","id":"","text":"\uDC00","action":"","params":{},"args":{},"props":{},"children":[]}"#,
            "{\"kind\":\"row\",\"id\":\"\",\"text\":\"raw\nnewline\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[]}",
        ]
        for bad in invalidPayloads {
            XCTAssertThrowsError(try Node(json: bad), "should reject: \(bad)")
        }
    }

    func testInitJsonDataMatchesInitJsonAndJSONDecoderIncludingSlices() throws {
        let data = Data(NodeTests.screen.utf8)
        let fromData = try Node(jsonData: data)
        let fromString = try Node(json: NodeTests.screen)
        let fromStandard = try JSONDecoder().decode(Node.self, from: data)
        XCTAssertEqual(fromData, fromString)
        XCTAssertEqual(fromData, fromStandard)

        // Subrange Data slice (non-zero startIndex) must parse directly without copying.
        let padded = Data("xx".utf8) + data + Data("yy".utf8)
        let slice = padded[2..<(padded.count - 2)]
        XCTAssertEqual(try Node(jsonData: slice), fromStandard)

        // Valid 2-, 3-, and 4-byte UTF-8 sequences in both unescaped and escaped strings.
        let utf8JSON = #"{"kind":"text","id":"u1","text":"café ☕ 😀","action":"go\ncafé ☕ 😀","params":{"k":"é"},"args":{},"props":{"p":"😀\\n☕"},"children":[]}"#
        let utf8Data = Data(utf8JSON.utf8)
        XCTAssertEqual(try Node(jsonData: utf8Data), try JSONDecoder().decode(Node.self, from: utf8Data))
    }

    func testInitJsonDataRejectsInvalidUTF8MatchingJSONDecoder() {
        let prefix = Data(#"{"kind":"text","id":"","text":""#.utf8)
        let suffix = Data(#"","action":"","params":{},"args":{},"props":{},"children":[]}"#.utf8)

        let badSequences: [(String, [UInt8])] = [
            ("0xFF byte", [0xFF]),
            ("lone continuation", [0x80]),
            ("overlong 2-byte", [0xC0, 0xAF]),
            ("overlong 3-byte", [0xE0, 0x80, 0xAF]),
            ("UTF-8 surrogate", [0xED, 0xA0, 0x80]),
            ("overlong 4-byte", [0xF0, 0x80, 0x80, 0xAF]),
            ("above U+10FFFF", [0xF4, 0x90, 0x80, 0x80]),
            ("short 2-byte before quote", [0xC3]),
            ("short 3-byte before quote", [0xE2, 0x82]),
            ("short 4-byte before quote", [0xF0, 0x9F, 0x98]),
            ("invalid UTF-8 after escape", [0x5C, 0x6E, 0xFF]),
        ]

        for (label, bytes) in badSequences {
            let payload = prefix + Data(bytes) + suffix
            XCTAssertThrowsError(try Node(jsonData: payload), "Node(jsonData:) should reject \(label)")
            XCTAssertThrowsError(try JSONDecoder().decode(Node.self, from: payload), "JSONDecoder should reject \(label)")
        }

        // Invalid UTF-8 in an unknown field key must also be rejected.
        let badKey = Data(#"{"#.utf8) + Data([0x22, 0xFF, 0x22]) + Data(#":1,"kind":"text","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":[]}"#.utf8)
        XCTAssertThrowsError(try Node(jsonData: badKey))
        XCTAssertThrowsError(try JSONDecoder().decode(Node.self, from: badKey))

        // Empty Data must fail.
        XCTAssertThrowsError(try Node(jsonData: Data()))
    }

    func testCanonicalFastPathFallbackAndPositionalIDCache() throws {
        // Canonical compact payload with empty fields, single-key dict, multi-key dict, and interned DSL tokens.
        let compact = #"{"kind":"row","id":"r1","text":"","action":"","params":{"id":"1"},"args":{},"props":{"style":"headline","tone":"secondary","lines":"2","link":"thread"},"children":[{"kind":"text","id":"","text":"Hello world","action":"","params":{},"args":{},"props":{"style":"subheadline","lines":"1"},"children":[]},{"kind":"swipe","id":"","text":"Archive","action":"archive","params":{},"args":{"id":"r1"},"props":{"role":"destructive","edge":"trailing"},"children":[]}]}"#
        XCTAssertEqual(try Node(json: compact), try JSONDecoder().decode(Node.self, from: Data(compact.utf8)))

        // Mid-node fallback: starts canonically with {"kind": then has whitespace or an extra trailing key.
        let withExtraKey = #"{"kind":"text","id":"","text":"Hi","action":"","params":{},"args":{},"props":{"style":"caption"},"children":[],"extra":1}"#
        XCTAssertEqual(try Node(json: withExtraKey), try JSONDecoder().decode(Node.self, from: Data(withExtraKey.utf8)))

        let withSpaceAfterComma = #"{"kind":"text", "id":"","text":"Hi","action":"","params":{},"args":{},"props":{},"children":[]}"#
        XCTAssertEqual(try Node(json: withSpaceAfterComma), try JSONDecoder().decode(Node.self, from: Data(withSpaceAfterComma.utf8)))

        // Deeply nested canonical nodes with trailing whitespace and extra/duplicate keys after `children`
        // must parse in linear O(n) time without rewinding across recursive parseNodeArray() calls.
        var nested = #"{"kind":"text","id":"leaf","text":"end","action":"","params":{},"args":{},"props":{},"children":[],"extra":1 }"#
        for level in 0..<60 {
            nested = "{\"kind\":\"stack\",\"id\":\"s\(level)\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(nested)],\"extra\":\(level) }"
        }
        let parsedNested = try Node(json: nested)
        XCTAssertEqual(parsedNested, try JSONDecoder().decode(Node.self, from: Data(nested.utf8)))
        XCTAssertEqual(parsedNested.id, "s59")

        // Trailing duplicate key after `children` overrides the earlier value just like JSONDecoder.
        let duplicateAfterChildren = #"{"kind":"text","id":"a","text":"first","action":"","params":{},"args":{},"props":{},"children":[],"text":"override"}"#
        XCTAssertEqual(try Node(json: duplicateAfterChildren).text, "override")

        // Trailing garbage or comma after `children` still fails cleanly.
        XCTAssertThrowsError(try Node(json: #"{"kind":"text","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":[],}"#))
        XCTAssertThrowsError(try Node(json: #"{"kind":"text","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":[]"#))

        // Positional ID cache covers 0..<64 and formats higher indices identically.
        XCTAssertEqual(Node.positionalID(0), "#0")
        XCTAssertEqual(Node.positionalID(63), "#63")
        XCTAssertEqual(Node.positionalID(64), "#64")
    }

    func testEscapedWithPropsCacheMatchesJSONDecoderAndRejectsMalformedVariants() throws {
        // Large payload (>= 256 bytes) exercising both single-key `{"with":"..."}` props caching
        // and multi-key escaped `"with"` string caching across repeated rows.
        let withA = "font headline\\ncolor ink\\nlines 1"
        let withB = "font caption2\\nbold\\ncolor white\\npadding-x 6\\npadding-y 2\\nbackground tint\\ncorner 6"
        let withMultiKey = "padding 10\\nbackground surface\\ncorner 12\\nbadge 1"
        let withUnicode = "font body\\nlabel caf\\u00e9 \\uD83D\\uDE00 \\\"quoted\\\" \\\\slash"
        let rows = (0..<12).map { n -> String in
            let style = n.isMultiple(of: 2) ? withA : withB
            let multiProps = n.isMultiple(of: 3)
                ? "{\"with\":\"\(style)\",\"tone\":\"secondary\"}"
                : "{\"link\":\"thread\",\"with\":\"\(withMultiKey)\"}"
            return """
            {"kind":"row","id":"r\(n)","text":"","action":"","params":{"id":"\(n)"},"args":{},"props":\(multiProps),"children":[\
            {"kind":"text","id":"","text":"Title \(n)","action":"","params":{},"args":{},"props":{"with":"\(style)"},"children":[]},\
            {"kind":"text","id":"","text":"Note \(n)","action":"","params":{},"args":{},"props":{"with":"\(withUnicode)"},"children":[]}]}
            """
        }
        let payload = "{\"kind\":\"stack\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(rows.joined(separator: ","))]}"
        XCTAssertGreaterThan(payload.utf8.count, 512)

        let fast = try Node(json: payload)
        let standard = try JSONDecoder().decode(Node.self, from: Data(payload.utf8))
        XCTAssertEqual(fast, standard)
        XCTAssertEqual(fast.children[0].children[0].prop("with"), "font headline\ncolor ink\nlines 1")
        XCTAssertEqual(fast.children[1].children[0].prop("with"), "font caption2\nbold\ncolor white\npadding-x 6\npadding-y 2\nbackground tint\ncorner 6")
        XCTAssertEqual(fast.children[0].children[1].prop("with"), "font body\nlabel café 😀 \"quoted\" \\slash")
        XCTAssertEqual(fast.children[0].prop("tone"), "secondary")
        XCTAssertEqual(fast.children[1].prop("link"), "thread")

        // Repeated valid cached `with` props followed by invalid escapes, control bytes, or invalid UTF-8
        // must still be strictly rejected even when prefix, suffix, and length match a cached entry.
        let validPrefixNode = #"{"kind":"text","id":"ok","text":"Padding text to ensure payload exceeds 256 bytes easily for cache activation","action":"","params":{},"args":{},"props":{"with":"font headline\ncolor ink\nlines 1"},"children":[]}"#
        let invalidWithValues: [(String, [UInt8])] = [
            ("bad escape \\x", Array(#"font headline\xcolor ink\nlines 1"#.utf8)),
            ("lone high surrogate", Array(#"font headline\uD800color\nlines 1"#.utf8)),
            ("lone low surrogate", Array(#"font headline\uDC00color\nlines 1"#.utf8)),
            ("raw newline control char", Array("font headline\ncolor ink\\nlines 1".utf8)),
            ("invalid UTF-8 0xFF", Array("font headline\\n".utf8) + [0xFF] + Array("color ink\\nlines 1".utf8)),
            ("overlong UTF-8", Array("font headline\\n".utf8) + [0xC0, 0xAF] + Array("color ink".utf8)),
            ("trailing lone backslash", Array(#"font headline\ncolor ink\"#.utf8)),
        ]
        for (label, rawBytes) in invalidWithValues {
            let badSingleKey = Data("{\"kind\":\"stack\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(validPrefixNode),{\"kind\":\"text\",\"id\":\"bad\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{\"with\":\"".utf8)
                + Data(rawBytes)
                + Data("\"},\"children\":[]}]}".utf8)
            XCTAssertThrowsError(try Node(jsonData: badSingleKey), "Single-key withPropsCache must reject \(label)")
            XCTAssertThrowsError(try JSONDecoder().decode(Node.self, from: badSingleKey), "JSONDecoder must reject \(label)")

            let badMultiKey = Data("{\"kind\":\"stack\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(validPrefixNode),{\"kind\":\"text\",\"id\":\"bad\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{\"link\":\"thread\",\"with\":\"".utf8)
                + Data(rawBytes)
                + Data("\"},\"children\":[]}]}".utf8)
            XCTAssertThrowsError(try Node(jsonData: badMultiKey), "Escaped stringCache must reject \(label)")
            XCTAssertThrowsError(try JSONDecoder().decode(Node.self, from: badMultiKey), "JSONDecoder must reject \(label)")
        }
    }

    func testGeneralizedPropsCacheDuplicateKeysAndParamsArgsInterningEdgeCases() throws {
        // Long (>512 byte) props value exercises the uncached overflow fallback cleanly.
        let longPropValue = String(repeating: "abcdef0123456789", count: 35)
        let rows = (0..<16).map { n -> String in
            let dupProps = n.isMultiple(of: 2)
                ? #"{"style":"headline","style":"caption","lines":"1"}"#
                : #"{"style":"caption","style":"headline","lines":"1"}"#
            let braceAndEscapeProps = #"{"label":"brace } inside \"quoted\" \\","tone":"accent","utf8":"café ☕ 😀"}"#
            return """
            {"kind":"row","id":"r\(n)","text":"","action":"archive","params":{"member":"maya","inbox":"support","thread":"r\(n)","member":"ignored"},"args":{"id":"r\(n)","id":"ignored","\\u0069\\u0064":"escaped-dup","caf\\u00e9":"☕"},"props":{"link":"thread","role":"destructive","image":"archive"},"children":[\
            {"kind":"text","id":"","text":"Person \(n)","action":"","params":{},"args":{},"props":\(dupProps),"children":[]},\
            {"kind":"text","id":"","text":"Preview \(n) with 0123456789abcdef boundary","action":"","params":{},"args":{},"props":\(braceAndEscapeProps),"children":[]},\
            {"kind":"text","id":"","text":"Spaces","action":"","params":{},"args":{},"props":{ },"children":[]},\
            {"kind":"text","id":"","text":"Overflow","action":"","params":{},"args":{},"props":{"long":"\(longPropValue)"},"children":[]},\
            {"kind":"swipe","id":"","text":"Archive","action":"archive","params":{},"args":{"id":"r\(n)"},"props":{"style":"subheadline","tone":"secondary","lines":"2"},"children":[]}]}
            """
        }
        // Also test non-canonical key order (exercising parseRemainingNodeFields + parseCachedPropsDict with whitespace).
        let nonCanonical = """
        {"children":[],"props": { "style": "headline", "lines": "1" },"args":{"id":"nc1","id":"nc2"},"params":{"member":"maya","member":"other"},"action":"archive","text":"NonCanonical","id":"nc","kind":"swift"}
        """
        let payload = "{\"kind\":\"stack\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(rows.joined(separator: ",")),\(nonCanonical)]}"
        XCTAssertGreaterThan(payload.utf8.count, 4096)

        let fast = try Node(json: payload)
        let standard = try JSONDecoder().decode(Node.self, from: Data(payload.utf8))
        XCTAssertEqual(fast, standard)
        XCTAssertEqual(fast.children[0].params["member"], "maya")
        XCTAssertEqual(fast.children[0].args["id"], "r0")
        XCTAssertEqual(fast.children[0].args["café"], "☕")
        XCTAssertEqual(fast.children[0].children[0].prop("style"), "headline")
        XCTAssertEqual(fast.children[1].children[0].prop("style"), "caption")
        XCTAssertEqual(fast.children[0].children[1].prop("label"), #"brace } inside "quoted" \"#)
        XCTAssertEqual(fast.children[0].children[1].prop("utf8"), "café ☕ 😀")
        XCTAssertEqual(fast.children[0].children[2].props, [:])
        XCTAssertEqual(fast.children[0].children[3].prop("long"), longPropValue)
        XCTAssertEqual(fast.children.last?.kind, "swift")
        XCTAssertEqual(fast.children.last?.props, ["style": "headline", "lines": "1"])
        XCTAssertEqual(fast.children.last?.params, ["member": "maya"])
        XCTAssertEqual(fast.children.last?.args, ["id": "nc1"])

        // SWAR 8-byte boundary coverage for ASCII strings, raw DEL (0x7F), escapes, and UTF-8 at every alignment 0..<18.
        for length in 0..<18 {
            let body = String(repeating: "a", count: length)
            let sample = #"{"kind":"text","id":"b\#(length)","text":"\#(body)"# + "\u{7F}" + #"\#(body)é","action":"act\#(length)","params":{"k\#(length)":"v\#(length)"},"args":{},"props":{"p":"\#(body)"},"children":[]}"#
            XCTAssertEqual(try Node(json: sample), try JSONDecoder().decode(Node.self, from: Data(sample.utf8)))
        }

        // Warm generalized propsCache with valid multi-key dicts, then ensure malformed props never hit or poison it.
        let warmNode = #"{"kind":"text","id":"warm","text":"Padding text so payload length exceeds 256 bytes and activates generalized propsCache","action":"archive","params":{"member":"maya"},"args":{"id":"warm"},"props":{"style":"headline","lines":"1"},"children":[]}"#
        // Strict RFC 8259 trailing comma in props must be rejected by NodeParser even when propsCache is warm.
        let trailingCommaProps = Data("{\"kind\":\"stack\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(warmNode),{\"kind\":\"text\",\"id\":\"bad\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{\"style\":\"headline\",\"lines\":\"1\",},\"children\":[]}]}".utf8)
        XCTAssertThrowsError(try Node(jsonData: trailingCommaProps), "Generalized propsCache must reject trailing comma")

        let malformedPropsPayloads: [(String, [UInt8])] = [
            ("non-string value", Array(#"{"style":"headline","lines":1}"#.utf8)),
            ("nested object", Array(#"{"style":{"nested":"1"}}"#.utf8)),
            ("unclosed escaped quote", Array(#"{"style":"headline\"}"#.utf8)),
            ("bad escape in multi-key props", Array(#"{"style":"head\xline","lines":"1"}"#.utf8)),
            ("lone surrogate in multi-key props", Array(#"{"style":"headline","lines":"\uD800"}"#.utf8)),
            ("raw NUL control byte at offset 0", Array(#"{"style":""#.utf8) + [0x00] + Array(#"headline","lines":"1"}"#.utf8)),
            ("raw 0x1F control byte at SWAR boundary", Array(#"{"style":"0123456"#.utf8) + [0x1F] + Array(#"","lines":"1"}"#.utf8)),
            ("invalid UTF-8 0xFF in props", Array(#"{"style":"head"#.utf8) + [0xFF] + Array(#"line","lines":"1"}"#.utf8)),
            ("overlong UTF-8 in props key", Array(#"{"#.utf8) + [0x22, 0xC0, 0xAF, 0x22] + Array(#":"1"}"#.utf8)),
        ]
        for (label, rawProps) in malformedPropsPayloads {
            let payloadData = Data("{\"kind\":\"stack\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(warmNode),{\"kind\":\"text\",\"id\":\"bad\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":".utf8)
                + Data(rawProps)
                + Data(",\"children\":[]}]}".utf8)
            XCTAssertThrowsError(try Node(jsonData: payloadData), "Generalized propsCache must reject \(label)")
            XCTAssertThrowsError(try JSONDecoder().decode(Node.self, from: payloadData), "JSONDecoder must reject \(label)")
        }

        // Control bytes at every byte offset 0..<16 inside a long ASCII text string must be rejected by SWAR scan.
        for pos in 0..<16 {
            var bytes = Array("0123456789abcdef0123456789".utf8)
            bytes[pos] = 0x1F
            let data = Data(#"{"kind":"text","id":"","text":""#.utf8) + Data(bytes) + Data(#"","action":"","params":{},"args":{},"props":{},"children":[]}"#.utf8)
            XCTAssertThrowsError(try Node(jsonData: data), "SWAR scan must reject control byte at offset \(pos)")
            XCTAssertThrowsError(try JSONDecoder().decode(Node.self, from: data))
        }
    }

    #if os(macOS)
    @MainActor
    private func allSubviews(of view: NSView) -> [NSView] {
        var result: [NSView] = []
        var stack: [NSView] = [view]
        while let current = stack.popLast() {
            result.append(current)
            stack.append(contentsOf: current.subviews)
        }
        return result
    }

    @MainActor
    private func pump(_ hosting: NSHostingView<AnyView>) {
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        hosting.layoutSubtreeIfNeeded()
    }

    @MainActor
    func testFieldMoreAndBottomBarReactToAppHostChangesWithoutNodeViewObservation() throws {
        let failHistory = Flag()
        var bottomDraws = 0
        var views = Screens()
        views.register("BottomProbe") { _, _ -> Text in
            bottomDraws += 1
            return Text("probe")
        }
        let host = AppHost(engine: FakeEngine(), root: Route("mailbox", ["member": "maya"]), views: views,
                           store: { _ in AppHost.Store(database: "test-reactive.sqlite3", endpoint: "http://example.test") },
                           exchange: { request in request.contains("/records?") && failHistory.on ? Transport.offline : "200\n{}" },
                           clock: ManualClock(), reachability: ManualReachability())
        host.start()
        host.settle()

        // 1. Plain rows (1, 2, 3 texts, linked and unlinked) render cleanly.
        let rowsNode = try Node(json: Self.node("stack", [
            Self.node("row", id: "r1", props: ["link": "thread"], [
                Self.node("text", text: "Single", props: ["style": "headline", "lines": "1"]),
            ]),
            Self.node("row", id: "r2", props: ["link": "thread"], [
                Self.node("text", text: "Title", props: ["style": "headline", "lines": "1"]),
                Self.node("text", text: "Subtitle", props: ["tone": "secondary", "lines": "2"]),
            ]),
            Self.node("row", id: "r3", [
                Self.node("text", text: "One"),
                Self.node("text", text: "Two"),
                Self.node("text", text: "Three"),
            ]),
        ]))
        XCTAssertNotNil(ImageRenderer(content: NodeView(node: rowsNode, route: host.root, host: host).frame(width: 390, height: 200)).cgImage)

        // 2. MoreNodeView reactively switches from ProgressView to the retry button when host.paging fails.
        let moreNode = try Node(json: Self.node("more", id: "older:inbox", props: ["query": "before_id=r3"]))
        let moreWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        let moreHosting = NSHostingView(rootView: AnyView(NodeView(node: moreNode, route: host.root, host: host)))
        moreHosting.frame = NSRect(x: 0, y: 0, width: 320, height: 60)
        moreWindow.contentView = moreHosting
        pump(moreHosting)
        host.settle()
        XCTAssertNil(host.paging["older:inbox"])
        let loadingSize = moreHosting.fittingSize

        failHistory.on = true
        host.loadMore("older:inbox", query: "before_id=r3")
        host.settle()
        XCTAssertEqual(host.paging["older:inbox"], .failed)
        pump(moreHosting)
        let failedSize = moreHosting.fittingSize
        XCTAssertNotEqual(failedSize, loadingSize, "MoreNodeView should reactively switch from ProgressView to retry button when host.paging becomes .failed")

        // 3. FieldNodeView reactively updates its displayed value when host.typed changes.
        let fieldNode = try Node(json: Self.node("field", text: "", props: ["name": "body", "label": "Reply"]))
        let fieldWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        let fieldHosting = NSHostingView(rootView: AnyView(NodeView(node: fieldNode, route: host.root, host: host).frame(width: 320, height: 60)))
        fieldHosting.frame = NSRect(x: 0, y: 0, width: 320, height: 60)
        fieldWindow.contentView = fieldHosting
        pump(fieldHosting)

        // 4. BottomBarView reactively re-evaluates its children (flipping `idle` from true to false) when host.typed changes.
        let bottomScreen = try Node(json: Self.node("screen", [
            Self.node("text", text: "Message"),
            Self.node("bottom", [
                Self.node("field", text: "", props: ["name": "body", "label": "Reply"]),
                Self.node("button", text: "Send", action: "reply"),
                Self.node("swift", text: "BottomProbe"),
            ]),
        ]))
        let bottomWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
        let bottomHosting = NSHostingView(rootView: AnyView(NodeView(node: bottomScreen, route: host.root, host: host).frame(width: 320, height: 160)))
        bottomHosting.frame = NSRect(x: 0, y: 0, width: 320, height: 160)
        bottomWindow.contentView = bottomHosting
        pump(bottomHosting)
        let drawsBefore = bottomDraws
        XCTAssertGreaterThan(drawsBefore, 0)

        host.typed[host.root] = ["body": "Hello there"]
        pump(fieldHosting)
        pump(bottomHosting)

        let updatedFields = allSubviews(of: fieldHosting).compactMap { $0 as? NSTextField }
        XCTAssertTrue(updatedFields.contains { $0.stringValue == "Hello there" }, "FieldNodeView should reactively reflect host.typed changes")
        XCTAssertGreaterThan(bottomDraws, drawsBefore, "BottomBarView should reactively re-render when host.typed changes from blank to non-blank")
    }

    func testNodeEqualityShortCircuitsAndMatchesEveryField() {
        let base = Node(
            kind: "row",
            id: "r1",
            text: "Hello",
            action: "open",
            params: ["id": "1"],
            args: ["a": "b"],
            props: ["link": "thread"],
            children: [Node(kind: "text", id: "", text: "Child", action: "", params: [:], args: [:], props: [:], children: [])]
        )
        XCTAssertEqual(base, base)
        XCTAssertNotEqual(base, Node(kind: "stack", id: base.id, text: base.text, action: base.action, params: base.params, args: base.args, props: base.props, children: base.children))
        XCTAssertNotEqual(base, Node(kind: base.kind, id: "r2", text: base.text, action: base.action, params: base.params, args: base.args, props: base.props, children: base.children))
        XCTAssertNotEqual(base, Node(kind: base.kind, id: base.id, text: "Other", action: base.action, params: base.params, args: base.args, props: base.props, children: base.children))
        XCTAssertNotEqual(base, Node(kind: base.kind, id: base.id, text: base.text, action: "close", params: base.params, args: base.args, props: base.props, children: base.children))
        XCTAssertNotEqual(base, Node(kind: base.kind, id: base.id, text: base.text, action: base.action, params: ["id": "2"], args: base.args, props: base.props, children: base.children))
        XCTAssertNotEqual(base, Node(kind: base.kind, id: base.id, text: base.text, action: base.action, params: base.params, args: ["a": "c"], props: base.props, children: base.children))
        XCTAssertNotEqual(base, Node(kind: base.kind, id: base.id, text: base.text, action: base.action, params: base.params, args: base.args, props: ["link": "other"], children: base.children))
        XCTAssertNotEqual(base, Node(kind: base.kind, id: base.id, text: base.text, action: base.action, params: base.params, args: base.args, props: base.props, children: []))
    }

    private struct StateProbeView: View {
        final class Recorder {
            var tokens: [UUID] = []
        }

        let recorder: Recorder
        @State private var token = UUID()

        var body: some View {
            let _ = recorder.tokens.append(token)
            Text("probe")
        }
    }

    @MainActor
    func testUnkeyedContainersPreserveChildStateAcrossSiblingCountChanges() throws {
        let recorder = StateProbeView.Recorder()
        var views = Screens()
        views.register("StateProbe") { _, _ in StateProbeView(recorder: recorder) }
        let host = host(views)

        func makeContainer(kind: String, props: [String: String], siblingCount: Int) -> Node {
            var children = [
                Node(kind: "swift", id: "", text: "StateProbe", action: "", params: [:], args: [:], props: [:], children: []),
            ]
            for i in 0..<siblingCount {
                children.append(Node(kind: "text", id: "", text: "Sibling \(i)", action: "", params: [:], args: [:], props: [:], children: []))
            }
            return Node(kind: kind, id: "", text: "", action: "", params: [:], args: [:], props: props, children: children)
        }

        for (label, kind, props) in [
            ("horizontal stack", "stack", ["axis": "horizontal"]),
            ("vertical stack", "stack", [:]),
            ("row", "row", [:]),
        ] {
            recorder.tokens.removeAll()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 390, height: 140), styleMask: [.titled], backing: .buffered, defer: false)
            defer { window.orderOut(nil) }

            let hosting = NSHostingView(
                rootView: AnyView(
                    NodeView(node: makeContainer(kind: kind, props: props, siblingCount: 0), route: host.root, host: host)
                        .frame(width: 390, height: 140)
                )
            )
            hosting.frame = NSRect(x: 0, y: 0, width: 390, height: 140)
            window.contentView = hosting
            pump(hosting)

            let initialToken = try XCTUnwrap(recorder.tokens.last, "Expected initial render for \(label)")

            for siblingCount in [1, 2, 4, 5, 1, 0] {
                hosting.rootView = AnyView(
                    NodeView(node: makeContainer(kind: kind, props: props, siblingCount: siblingCount), route: host.root, host: host)
                        .frame(width: 390, height: 140)
                )
                pump(hosting)
                XCTAssertEqual(
                    recorder.tokens.last,
                    initialToken,
                    "@State token must survive sibling count change to \(siblingCount + 1) children inside unkeyed \(label)"
                )
            }
            XCTAssertTrue(recorder.tokens.allSatisfy { $0 == initialToken }, "Every render of \(label) must keep the same @State identity")
        }
    }

    @MainActor
    func testVerticalStackOfRowsPreservesChildStateWhenSiblingChanges() throws {
        let recorder = StateProbeView.Recorder()
        var views = Screens()
        views.register("StateProbe") { _, _ in StateProbeView(recorder: recorder) }
        let host = host(views)

        let probeRow = Node(
            kind: "row",
            id: "probe-row",
            text: "",
            action: "",
            params: [:],
            args: [:],
            props: [:],
            children: [
                Node(kind: "swift", id: "", text: "StateProbe", action: "", params: [:], args: [:], props: [:], children: []),
            ]
        )
        let plainRow = Node(
            kind: "row",
            id: "other-row",
            text: "",
            action: "",
            params: [:],
            args: [:],
            props: ["link": "letter"],
            children: [
                Node(kind: "text", id: "", text: "Other", action: "", params: [:], args: [:], props: [:], children: []),
                Node(kind: "text", id: "", text: "Sub", action: "", params: [:], args: [:], props: [:], children: []),
            ]
        )
        let modifiedRow = Node(
            kind: "row",
            id: "other-row",
            text: "",
            action: "",
            params: [:],
            args: [:],
            props: ["with": "padding 4"],
            children: [
                Node(kind: "text", id: "", text: "Other", action: "", params: [:], args: [:], props: [:], children: []),
            ]
        )
        let footerText = Node(kind: "text", id: "footer", text: "More", action: "", params: [:], args: [:], props: [:], children: [])

        func makeStack(_ children: [Node]) -> Node {
            Node(kind: "stack", id: "", text: "", action: "", params: [:], args: [:], props: [:], children: children)
        }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 390, height: 180), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }

        let hosting = NSHostingView(
            rootView: AnyView(
                NodeView(node: makeStack([probeRow, plainRow]), route: host.root, host: host)
                    .frame(width: 390, height: 180)
            )
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 390, height: 180)
        window.contentView = hosting
        pump(hosting)

        let initialToken = try XCTUnwrap(recorder.tokens.last)

        for (label, children) in [
            ("non-row sibling added", [probeRow, plainRow, footerText]),
            ("non-row sibling removed", [probeRow, plainRow]),
            ("sibling row gains modifier", [probeRow, modifiedRow]),
            ("sibling row loses modifier", [probeRow, plainRow]),
        ] {
            hosting.rootView = AnyView(
                NodeView(node: makeStack(children), route: host.root, host: host)
                    .frame(width: 390, height: 180)
            )
            pump(hosting)
            XCTAssertEqual(recorder.tokens.last, initialToken, "@State token must survive when \(label)")
        }
        XCTAssertTrue(recorder.tokens.allSatisfy { $0 == initialToken }, "Every render must keep the same @State identity across sibling changes")
    }
    #endif

    func testMomentFormattedCacheMatchesAcrossDSTLocaleAndCalendarSwitches() throws {
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        ny.locale = Locale(identifier: "en_US")

        let now = try XCTUnwrap(Moment.date("2026-11-20T18:00:00Z"))
        let nyEpoch = Moment.dayEpoch(now: now, calendar: ny)

        // Two timestamps on the same prior day (across DST fallback day 2026-11-01) must format identically
        // and match Date.FormatStyle directly on repeated lookups.
        let dstBefore = "2026-11-01T05:30:00Z" // 01:30 EDT (Nov 1)
        let dstAfter = "2026-11-01T06:30:00Z"  // 01:30 EST (Nov 1)
        let expectedOther = Date.FormatStyle(locale: nyEpoch.locale, calendar: ny, timeZone: nyEpoch.timeZone)
            .month(.abbreviated).day()
            .format(try XCTUnwrap(Moment.date(dstBefore)))
        XCTAssertEqual(Moment.written(dstBefore, in: nyEpoch), expectedOther)
        XCTAssertEqual(Moment.written(dstAfter, in: nyEpoch), expectedOther)
        XCTAssertEqual(Moment.written(dstBefore, in: nyEpoch), expectedOther)

        // Same-day timestamps within the same minute share cached shortened time; different minutes differ.
        let sameMinA = "2026-11-20T15:05:01Z"
        let sameMinB = "2026-11-20T15:05:59Z"
        let nextMin = "2026-11-20T15:06:00Z"
        let expectedSame = Date.FormatStyle(date: .omitted, time: .shortened, locale: nyEpoch.locale, calendar: ny, timeZone: nyEpoch.timeZone)
            .format(try XCTUnwrap(Moment.date(sameMinA)))
        XCTAssertEqual(Moment.written(sameMinA, in: nyEpoch), expectedSame)
        XCTAssertEqual(Moment.written(sameMinB, in: nyEpoch), expectedSame)
        XCTAssertNotEqual(Moment.written(sameMinA, in: nyEpoch), Moment.written(nextMin, in: nyEpoch))

        // Switching locale invalidates cached formatted strings cleanly.
        var fr = ny
        fr.locale = Locale(identifier: "fr_FR")
        let frEpoch = Moment.dayEpoch(now: now, calendar: fr)
        let expectedFR = Date.FormatStyle(locale: frEpoch.locale, calendar: fr, timeZone: frEpoch.timeZone)
            .month(.abbreviated).day()
            .format(try XCTUnwrap(Moment.date(dstBefore)))
        XCTAssertEqual(Moment.written(dstBefore, in: frEpoch), expectedFR)
        XCTAssertNotEqual(expectedOther, expectedFR)
    }

    /// Builds two equal 2-entry dictionaries whose internal iteration order is guaranteed to be reversed,
    /// using pigeonhole hash-bucket collisions at initial capacity so the order-swapped fast-path branch
    /// is exercised deterministically regardless of process hash seed.
    private func makeReversedTwoEntryDicts() -> ([String: String], [String: String]) {
        let candidates = (0..<32).map { "k\($0)" }
        for i in 0..<candidates.count {
            for j in (i + 1)..<candidates.count {
                let a = candidates[i], b = candidates[j]
                var lhs: [String: String] = [:]
                lhs[a] = "v1"
                lhs[b] = "v2"
                var rhs: [String: String] = [:]
                rhs[b] = "v2"
                rhs[a] = "v1"
                if lhs[lhs.startIndex].key != rhs[rhs.startIndex].key {
                    return (lhs, rhs)
                }
            }
        }
        for cap in [4, 8, 16, 32, 64] {
            var lhs = Dictionary<String, String>(minimumCapacity: 2)
            lhs["a"] = "v1"
            lhs["b"] = "v2"
            var rhs = Dictionary<String, String>(minimumCapacity: cap)
            rhs["b"] = "v2"
            rhs["a"] = "v1"
            if lhs[lhs.startIndex].key != rhs[rhs.startIndex].key {
                return (lhs, rhs)
            }
        }
        return (["a": "v1", "b": "v2"], ["b": "v2", "a": "v1"])
    }

    func testSameDictCoversZeroOneTwoAndThreePlusEntriesAndReversedOrder() {
        XCTAssertTrue(Node.sameDict([:], [:]))
        XCTAssertFalse(Node.sameDict([:], ["a": "1"]))
        XCTAssertFalse(Node.sameDict(["a": "1"], [:]))

        XCTAssertTrue(Node.sameDict(["a": "1"], ["a": "1"]))
        XCTAssertFalse(Node.sameDict(["a": "1"], ["b": "1"]))
        XCTAssertFalse(Node.sameDict(["a": "1"], ["a": "2"]))
        XCTAssertFalse(Node.sameDict(["a": "1"], ["a": "1", "b": "2"]))

        XCTAssertTrue(Node.sameDict(["a": "1", "b": "2"], ["a": "1", "b": "2"]))
        XCTAssertFalse(Node.sameDict(["a": "1", "b": "2"], ["a": "1", "c": "2"]))
        XCTAssertFalse(Node.sameDict(["a": "1", "b": "2"], ["c": "1", "b": "2"]))
        XCTAssertFalse(Node.sameDict(["a": "1", "b": "2"], ["a": "1", "b": "9"]))
        XCTAssertFalse(Node.sameDict(["a": "1", "b": "2"], ["a": "9", "b": "2"]))
        XCTAssertFalse(Node.sameDict(["a": "1", "b": "2"], ["a": "2", "b": "1"]))
        XCTAssertFalse(Node.sameDict(["a": "1", "b": "2"], ["a": "1", "b": "2", "c": "3"]))

        let (revL, revR) = makeReversedTwoEntryDicts()
        let revL0 = revL[revL.startIndex]
        let revR1 = revR[revR.index(after: revR.startIndex)]
        XCTAssertEqual(revL0.key, revR1.key, "expected reversed iteration order between 2-entry dictionaries")
        XCTAssertTrue(Node.sameDict(revL, revR))
        XCTAssertTrue(Node.sameDict(revR, revL))

        var revRMutatedVal = revR
        revRMutatedVal[revL0.key] = "different"
        XCTAssertFalse(Node.sameDict(revL, revRMutatedVal))

        var revRMutatedKey = revR
        revRMutatedKey.removeValue(forKey: revL0.key)
        revRMutatedKey["other"] = revL0.value
        XCTAssertFalse(Node.sameDict(revL, revRMutatedKey))

        let threeA = ["a": "1", "b": "2", "c": "3"]
        let threeB = ["c": "3", "a": "1", "b": "2"]
        XCTAssertTrue(Node.sameDict(threeA, threeB))
        XCTAssertFalse(Node.sameDict(threeA, ["a": "1", "b": "2", "c": "4"]))
        XCTAssertFalse(Node.sameDict(threeA, ["a": "1", "b": "2", "d": "3"]))
        XCTAssertFalse(Node.sameDict(threeA, ["a": "1", "b": "2", "c": "3", "d": "4"]))
    }

    @MainActor
    func testFastRowEqualityMatchesNodeEqualityAcrossDictSizesAndChildEdits() {
        let host = host()
        let context = RenderContext(route: host.root, host: host, first: false, idle: false, styled: "", renderTheme: .system)
        let altContext = RenderContext(route: Route("other"), host: host, first: false, idle: false, styled: "", renderTheme: .system)
        let (revL, revR) = makeReversedTwoEntryDicts()

        func makeText(_ text: String, props: [String: String] = [:]) -> Node {
            Node(kind: "text", id: "", text: text, action: "", params: [:], args: [:], props: props, children: [])
        }

        let twoChildA = Node(
            kind: "row", id: "r1", text: "", action: "",
            params: revL, args: ["x": "1"], props: ["link": "letter", "tone": "accent"],
            children: [makeText("Title"), makeText("Body")]
        )
        let twoChildB = Node(
            kind: "row", id: "r1", text: "", action: "",
            params: revR, args: ["x": "1"], props: ["tone": "accent", "link": "letter"],
            children: [makeText("Title"), makeText("Body")]
        )
        XCTAssertEqual(twoChildA, twoChildB)
        XCTAssertEqual(FastTwoTextLinkedRowView(node: twoChildA, context: context), FastTwoTextLinkedRowView(node: twoChildB, context: context))
        XCTAssertNotEqual(FastTwoTextLinkedRowView(node: twoChildA, context: context), FastTwoTextLinkedRowView(node: twoChildA, context: altContext))

        let twoChildVariants: [Node] = [
            Node(kind: "row", id: "r2", text: "", action: "", params: revL, args: ["x": "1"], props: twoChildA.props, children: twoChildA.children),
            Node(kind: "stack", id: "r1", text: "", action: "", params: revL, args: ["x": "1"], props: twoChildA.props, children: twoChildA.children),
            Node(kind: "row", id: "r1", text: "t", action: "", params: revL, args: ["x": "1"], props: twoChildA.props, children: twoChildA.children),
            Node(kind: "row", id: "r1", text: "", action: "go", params: revL, args: ["x": "1"], props: twoChildA.props, children: twoChildA.children),
            Node(kind: "row", id: "r1", text: "", action: "", params: ["k": "diff"], args: ["x": "1"], props: twoChildA.props, children: twoChildA.children),
            Node(kind: "row", id: "r1", text: "", action: "", params: revL, args: ["x": "2"], props: twoChildA.props, children: twoChildA.children),
            Node(kind: "row", id: "r1", text: "", action: "", params: revL, args: ["x": "1"], props: ["link": "other", "tone": "accent"], children: twoChildA.children),
            Node(kind: "row", id: "r1", text: "", action: "", params: revL, args: ["x": "1"], props: twoChildA.props, children: [makeText("Changed"), makeText("Body")]),
            Node(kind: "row", id: "r1", text: "", action: "", params: revL, args: ["x": "1"], props: twoChildA.props, children: [makeText("Title"), makeText("Changed")]),
            Node(kind: "row", id: "r1", text: "", action: "", params: revL, args: ["x": "1"], props: twoChildA.props, children: [makeText("Title")]),
        ]
        for variant in twoChildVariants {
            XCTAssertNotEqual(twoChildA, variant)
            XCTAssertNotEqual(
                FastTwoTextLinkedRowView(node: twoChildA, context: context),
                FastTwoTextLinkedRowView(node: variant, context: context)
            )
        }
        let oneChildA = Node(kind: "row", id: "r1", text: "", action: "", params: revL, args: [:], props: [:], children: [makeText("Only")])
        let oneChildB = Node(kind: "row", id: "r1", text: "", action: "", params: revR, args: [:], props: [:], children: [makeText("Only")])
        XCTAssertEqual(FastTwoTextLinkedRowView(node: oneChildA, context: context), FastTwoTextLinkedRowView(node: oneChildB, context: context))

        let header = Node(kind: "stack", id: "", text: "", action: "", params: [:], args: [:], props: ["axis": "horizontal"], children: [
            makeText("Sam"),
            Node(kind: "spacer", id: "", text: "", action: "", params: [:], args: [:], props: [:], children: []),
            Node(kind: "date", id: "", text: "2026-11-19T06:21:00Z", action: "", params: [:], args: [:], props: [:], children: []),
        ])
        let swipe = Node(kind: "swipe", id: "", text: "Archive", action: "archive", params: [:], args: ["id": "m1"], props: ["image": "archive"], children: [])
        let fourChildA = Node(
            kind: "row", id: "m1", text: "", action: "",
            params: revL, args: ["a": "1", "b": "2", "c": "3"], props: ["link": "thread", "with": "padding 10\ncorner 12"],
            children: [header, makeText("Subject"), makeText("Preview"), swipe]
        )
        let fourChildB = Node(
            kind: "row", id: "m1", text: "", action: "",
            params: revR, args: ["c": "3", "a": "1", "b": "2"], props: ["with": "padding 10\ncorner 12", "link": "thread"],
            children: [header, makeText("Subject"), makeText("Preview"), swipe]
        )
        XCTAssertEqual(fourChildA, fourChildB)
        XCTAssertEqual(FastInboxRowView(node: fourChildA, context: context), FastInboxRowView(node: fourChildB, context: context))
        XCTAssertEqual(FastBareDateInboxRowView(node: fourChildA, context: context), FastBareDateInboxRowView(node: fourChildB, context: context))
        XCTAssertEqual(FastStyledInboxRowView(node: fourChildA, context: context), FastStyledInboxRowView(node: fourChildB, context: context))
        XCTAssertEqual(FastStyledPaddedInboxRowView(node: fourChildA, context: context), FastStyledPaddedInboxRowView(node: fourChildB, context: context))
        XCTAssertEqual(FastStyledNoBgInboxRowView(node: fourChildA, context: context), FastStyledNoBgInboxRowView(node: fourChildB, context: context))
        XCTAssertNotEqual(FastInboxRowView(node: fourChildA, context: context), FastInboxRowView(node: fourChildA, context: altContext))

        let altHeader = Node(kind: "stack", id: "", text: "", action: "", params: [:], args: [:], props: ["axis": "horizontal"], children: [
            makeText("Rae"),
            header.children[1],
            header.children[2],
        ])
        let altSwipe = Node(kind: "swipe", id: "", text: "Delete", action: "delete", params: [:], args: ["id": "m1"], props: ["image": "trash"], children: [])
        let fourChildVariants: [Node] = [
            Node(kind: "row", id: "m2", text: "", action: "", params: revL, args: fourChildA.args, props: fourChildA.props, children: fourChildA.children),
            Node(kind: "stack", id: "m1", text: "", action: "", params: revL, args: fourChildA.args, props: fourChildA.props, children: fourChildA.children),
            Node(kind: "row", id: "m1", text: "x", action: "", params: revL, args: fourChildA.args, props: fourChildA.props, children: fourChildA.children),
            Node(kind: "row", id: "m1", text: "", action: "act", params: revL, args: fourChildA.args, props: fourChildA.props, children: fourChildA.children),
            Node(kind: "row", id: "m1", text: "", action: "", params: ["other": "1"], args: fourChildA.args, props: fourChildA.props, children: fourChildA.children),
            Node(kind: "row", id: "m1", text: "", action: "", params: revL, args: ["a": "1", "b": "2", "c": "9"], props: fourChildA.props, children: fourChildA.children),
            Node(kind: "row", id: "m1", text: "", action: "", params: revL, args: fourChildA.args, props: ["link": "other", "with": "padding 10\ncorner 12"], children: fourChildA.children),
            Node(kind: "row", id: "m1", text: "", action: "", params: revL, args: fourChildA.args, props: fourChildA.props, children: [altHeader, makeText("Subject"), makeText("Preview"), swipe]),
            Node(kind: "row", id: "m1", text: "", action: "", params: revL, args: fourChildA.args, props: fourChildA.props, children: [header, makeText("Changed"), makeText("Preview"), swipe]),
            Node(kind: "row", id: "m1", text: "", action: "", params: revL, args: fourChildA.args, props: fourChildA.props, children: [header, makeText("Subject"), makeText("Changed"), swipe]),
            Node(kind: "row", id: "m1", text: "", action: "", params: revL, args: fourChildA.args, props: fourChildA.props, children: [header, makeText("Subject"), makeText("Preview"), altSwipe]),
            Node(kind: "row", id: "m1", text: "", action: "", params: revL, args: fourChildA.args, props: fourChildA.props, children: [header, makeText("Subject")]),
        ]
        for variant in fourChildVariants {
            XCTAssertNotEqual(fourChildA, variant)
            XCTAssertNotEqual(FastInboxRowView(node: fourChildA, context: context), FastInboxRowView(node: variant, context: context))
            XCTAssertNotEqual(FastStyledInboxRowView(node: fourChildA, context: context), FastStyledInboxRowView(node: variant, context: context))
        }
        XCTAssertEqual(FastInboxRowView(node: oneChildA, context: context), FastInboxRowView(node: oneChildB, context: context))
    }

    /// Collects six equal 3-entry dictionaries covering all six distinct `Array(dict.keys)`
    /// iteration orders. Swift seeds each Dictionary storage buffer with its heap address, so
    /// retaining newly allocated buffers until all 6 orders appear deterministically exercises
    /// every permutation branch of `Node.sameDict` regardless of process hash seed.
    private func makeAllSixThreeEntryDictPermutations() -> ([String: String], [[String: String]]) {
        let entries: [(String, String)] = [("member", "maya"), ("inbox", "support"), ("thread", "m42")]
        var byOrder: [[String]: [String: String]] = [:]
        var keepAlive: [[String: String]] = []
        keepAlive.reserveCapacity(64)
        for attempt in 0..<512 where byOrder.count < 6 {
            var dict = Dictionary<String, String>(minimumCapacity: 3 + (attempt & 3))
            let start = attempt % 3
            for offset in 0..<3 {
                let (k, v) = entries[(start + offset) % 3]
                dict[k] = v
            }
            let order = Array(dict.keys)
            if byOrder[order] == nil {
                byOrder[order] = dict
            } else {
                keepAlive.append(dict)
            }
        }
        let dicts = Array(byOrder.values)
        return (dicts[0], dicts)
    }

    func testNodeSameDictThreeEntryFastPathCoversPermutationsAndMismatches() {
        let (base, permutations) = makeAllSixThreeEntryDictPermutations()
        XCTAssertEqual(Set(permutations.map { Array($0.keys) }).count, 6, "expected all 6 distinct 3-entry Dictionary iteration orders")
        let baseKeys = Array(base.keys)

        for candidate in permutations {
            XCTAssertTrue(Node.sameDict(base, candidate))
            XCTAssertTrue(Node.sameDict(candidate, base))

            // Value mismatch on each of the 3 keys across every permutation branch.
            for key in baseKeys {
                var mutatedVal = candidate
                mutatedVal[key] = "mutated"
                XCTAssertFalse(Node.sameDict(base, mutatedVal))
                XCTAssertFalse(Node.sameDict(mutatedVal, base))
            }

            // Key mismatch on each of the 3 keys across every permutation branch.
            for key in baseKeys {
                var mutatedKey = candidate
                let val = mutatedKey.removeValue(forKey: key)!
                mutatedKey["other_key"] = val
                XCTAssertFalse(Node.sameDict(base, mutatedKey))
                XCTAssertFalse(Node.sameDict(mutatedKey, base))
            }
        }

        // Count mismatch.
        var twoEntry = base
        twoEntry.removeValue(forKey: baseKeys[2])
        var fourEntry = base
        fourEntry["extra"] = "1"
        XCTAssertFalse(Node.sameDict(base, twoEntry))
        XCTAssertFalse(Node.sameDict(base, fourEntry))

        // Empty-key and unicode 3-entry parity.
        let unicodeA = ["": "v0", "café": "1", "🔑": "2"]
        let unicodeB = ["🔑": "2", "": "v0", "café": "1"]
        let unicodeC = ["🔑": "2", "": "v0", "café": "9"]
        XCTAssertTrue(Node.sameDict(unicodeA, unicodeB))
        XCTAssertFalse(Node.sameDict(unicodeA, unicodeC))
    }

    func testNodeParserUnrolledDictsCanonicalActionParamsAndLargeRootArrayParity() throws {
        // 1-, 2-, 3-, and 4-entry dicts plus first-wins duplicate keys at every position.
        let duplicatePayloads: [(String, [String: String])] = [
            (#"{"a":"1","a":"2"}"#, ["a": "1"]),
            (#"{"a":"1","a":"2","b":"3"}"#, ["a": "1", "b": "3"]),
            (#"{"a":"1","b":"2","a":"3"}"#, ["a": "1", "b": "2"]),
            (#"{"a":"1","b":"2","b":"3"}"#, ["a": "1", "b": "2"]),
            (#"{"a":"1","a":"2","a":"3"}"#, ["a": "1"]),
            (#"{"a":"1","b":"2","c":"3","b":"4"}"#, ["a": "1", "b": "2", "c": "3"]),
            (#"{"a":"1","a":"2","c":"3","d":"4"}"#, ["a": "1", "c": "3", "d": "4"]),
            (#"{"member":"maya","inbox":"support","thread":"m9"}"#, ["member": "maya", "inbox": "support", "thread": "m9"]),
            (#"{"member":"maya","inbox":"support","thread":"m9","letter":"archive"}"#, ["member": "maya", "inbox": "support", "thread": "m9", "letter": "archive"]),
        ]
        for (dictJSON, expected) in duplicatePayloads {
            // Exercise canonical ,"action":"","params":...,"args":{} fast path.
            let paramsJSON = "{\"kind\":\"row\",\"id\":\"r1\",\"text\":\"\",\"action\":\"\",\"params\":\(dictJSON),\"args\":{},\"props\":{\"link\":\"letter\"},\"children\":[]}"
            let decodedParams = try Node(json: paramsJSON)
            XCTAssertEqual(decodedParams.params, expected, "Failed params parity for \(dictJSON)")
            XCTAssertEqual(decodedParams.args, [:])
            XCTAssertEqual(decodedParams.props, ["link": "letter"])

            // Exercise canonical ,"action":"","params":{},"args":... path.
            let argsJSON = "{\"kind\":\"row\",\"id\":\"r2\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":\(dictJSON),\"props\":{},\"children\":[]}"
            let decodedArgs = try Node(json: argsJSON)
            XCTAssertEqual(decodedArgs.params, [:])
            XCTAssertEqual(decodedArgs.args, expected, "Failed args parity for \(dictJSON)")

            // Exercise non-empty action (interned "archive") + non-empty params + args.
            let actionJSON = "{\"kind\":\"swipe\",\"id\":\"s1\",\"text\":\"Archive\",\"action\":\"archive\",\"params\":\(dictJSON),\"args\":{\"id\":\"m9\"},\"props\":\(dictJSON),\"children\":[]}"
            let decodedAction = try Node(json: actionJSON)
            XCTAssertEqual(decodedAction.action, "archive")
            XCTAssertEqual(decodedAction.params, expected)
            XCTAssertEqual(decodedAction.props, expected)
            XCTAssertEqual(decodedAction.args, ["id": "m9"])

            // Whitespace around ,"args": must cleanly rewind to the general parser without failing.
            let spacedJSON = "{\"kind\":\"row\",\"id\":\"r3\",\"text\":\"\",\"action\":\"\",\"params\":\(dictJSON), \"args\": {},\"props\":{},\"children\":[]}"
            let decodedSpaced = try Node(json: spacedJSON)
            XCTAssertEqual(decodedSpaced.params, expected)
            XCTAssertEqual(decodedSpaced.args, [:])
        }

        // Malformed 2nd, 3rd, and 4th dict entries must throw.
        let malformedDicts = [
            #"{"a":"1",}"#,
            #"{"a":"1","b":2}"#,
            #"{"a":"1","b":"2",}"#,
            #"{"a":"1","b":"2","c":3}"#,
            #"{"a":"1","b":"2","c":"3",}"#,
            #"{"a":"1","b":"2","c":"3","d":4}"#,
            #"{"a":"1","b""2"}"#,
            #"{"a":"1","b":"2","c""3"}"#,
            #"{"a":"1","b":"2","c":"3""#,
        ]
        for bad in malformedDicts {
            let json = "{\"kind\":\"row\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":\(bad),\"args\":{},\"props\":{},\"children\":[]}"
            XCTAssertThrowsError(try Node(json: json), "Expected parse error for malformed dict \(bad)")
        }

        // Depth-1 large stack and nested screen->navigation->list->section preallocation parity against JSONDecoder.
        let childrenJSON = (0..<150).map { i in
            "{\"kind\":\"row\",\"id\":\"m\(i)\",\"text\":\"\",\"action\":\"\",\"params\":{\"member\":\"maya\",\"inbox\":\"support\",\"thread\":\"m\(i)\"},\"args\":{},\"props\":{\"link\":\"letter\"},\"children\":[]}"
        }.joined(separator: ",")
        let largeJSON = "{\"kind\":\"stack\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(childrenJSON)]}"
        let parsedLarge = try Node(json: largeJSON)
        let decoderLarge = try JSONDecoder().decode(Node.self, from: Data(largeJSON.utf8))
        XCTAssertEqual(parsedLarge, decoderLarge)
        XCTAssertEqual(parsedLarge.children.count, 150)

        let nestedScreenJSON = "{\"kind\":\"screen\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[{\"kind\":\"navigation\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[{\"kind\":\"list\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[{\"kind\":\"section\",\"id\":\"s0\",\"text\":\"Inbox\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(childrenJSON)]}]}]}]}"
        let parsedScreen = try Node(json: nestedScreenJSON)
        let decoderScreen = try JSONDecoder().decode(Node.self, from: Data(nestedScreenJSON.utf8))
        XCTAssertEqual(parsedScreen, decoderScreen)
        XCTAssertLessThanOrEqual(parsedScreen.children.capacity, 8, "screen root with 1 child must not over-allocate array capacity")
        XCTAssertLessThanOrEqual(parsedScreen.children[0].children.capacity, 8, "navigation wrapper with 1 child must not over-allocate array capacity")

        // NodeParser.bytesEqual direct edge cases (empty, equal, prefix match, tail diff).
        let a = Array("{\"link\":\"thread\"}".utf8)
        let b = Array("{\"link\":\"thread\"}".utf8)
        let c = Array("{\"link\":\"threaX\"}".utf8)
        a.withUnsafeBufferPointer { ab in
            b.withUnsafeBufferPointer { bb in
                c.withUnsafeBufferPointer { cb in
                    XCTAssertTrue(NodeParser.bytesEqual(ab.baseAddress!, cb.baseAddress!, count: 0))
                    XCTAssertTrue(NodeParser.bytesEqual(ab.baseAddress!, bb.baseAddress!, count: a.count))
                    XCTAssertTrue(NodeParser.bytesEqual(ab.baseAddress!, cb.baseAddress!, count: a.count - 3))
                    XCTAssertFalse(NodeParser.bytesEqual(ab.baseAddress!, cb.baseAddress!, count: a.count))
                }
            }
        }
    }

    func testParseNodeArrayCapacityAndEdgeCases() throws {
        func makeRow(_ i: Int) -> String {
            "{\"kind\":\"row\",\"id\":\"m\(i)\",\"text\":\"\",\"action\":\"\",\"params\":{\"member\":\"maya\",\"inbox\":\"support\",\"thread\":\"m\(i)\"},\"args\":{},\"props\":{\"link\":\"thread\"},\"children\":[{\"kind\":\"text\",\"id\":\"\",\"text\":\"Message \(i)\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{\"style\":\"headline\",\"lines\":\"1\"},\"children\":[]}]}"
        }

        // 1. Sectioned list (2 sections with 250 rows each) must keep a small wrapper capacity.
        let firstHalf = (0..<250).map(makeRow).joined(separator: ",")
        let secondHalf = (250..<500).map(makeRow).joined(separator: ",")
        let sectionedListJSON = "{\"kind\":\"screen\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[{\"kind\":\"navigation\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[{\"kind\":\"list\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{\"refresh\":\"true\"},\"children\":[{\"kind\":\"section\",\"id\":\"s0\",\"text\":\"Unread\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(firstHalf)]},{\"kind\":\"section\",\"id\":\"s1\",\"text\":\"Earlier\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(secondHalf)]}]}]}]}"
        let sectionedScreen = try Node(json: sectionedListJSON)
        XCTAssertEqual(sectionedScreen, try JSONDecoder().decode(Node.self, from: Data(sectionedListJSON.utf8)))
        let sectionedNav = sectionedScreen.children[0]
        let sectionedList = sectionedNav.children[0]
        XCTAssertLessThanOrEqual(sectionedScreen.children.capacity, 4, "single-child screen must not over-allocate")
        XCTAssertLessThanOrEqual(sectionedNav.children.capacity, 4, "single-child navigation must not over-allocate")
        XCTAssertEqual(sectionedList.children.count, 2)
        XCTAssertLessThanOrEqual(sectionedList.children.capacity, 16, "sectioned list wrapper must not reserve large capacity")
        XCTAssertEqual(sectionedList.children[0].children.count, 250)
        XCTAssertEqual(sectionedList.children[1].children.count, 250)
        XCTAssertLessThanOrEqual(sectionedList.children[0].children.capacity, 512)
        XCTAssertLessThanOrEqual(sectionedList.children[1].children.capacity, 512)

        // 2. Multi-section list with tiny leading sections (1 and 3 rows) before a large 250-row section,
        // plus a leading swift summary child, must not over-allocate the list or the tiny sections.
        let oneRow = makeRow(0)
        let threeRows = (1...3).map(makeRow).joined(separator: ",")
        let manyRows = (4..<254).map(makeRow).joined(separator: ",")
        let multiSectionJSON = "{\"kind\":\"list\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[{\"kind\":\"swift\",\"id\":\"\",\"text\":\"Summary\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[]},{\"kind\":\"section\",\"id\":\"s0\",\"text\":\"Pinned\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(oneRow)]},{\"kind\":\"section\",\"id\":\"s1\",\"text\":\"Recent\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(threeRows)]},{\"kind\":\"section\",\"id\":\"s2\",\"text\":\"Archive\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(manyRows)]}]}"
        let multiSectionList = try Node(json: multiSectionJSON)
        XCTAssertEqual(multiSectionList, try JSONDecoder().decode(Node.self, from: Data(multiSectionJSON.utf8)))
        XCTAssertEqual(multiSectionList.children.count, 4)
        XCTAssertLessThanOrEqual(multiSectionList.children.capacity, 16, "list wrapping summary and sections must not over-allocate")
        XCTAssertEqual(multiSectionList.children[1].children.count, 1)
        XCTAssertLessThanOrEqual(multiSectionList.children[1].children.capacity, 4, "1-row section before large section must not over-allocate")
        XCTAssertEqual(multiSectionList.children[2].children.count, 3)
        XCTAssertLessThanOrEqual(multiSectionList.children[2].children.capacity, 8, "3-row section before large section must not over-allocate")
        XCTAssertEqual(multiSectionList.children[3].children.count, 250)
        XCTAssertLessThanOrEqual(multiSectionList.children[3].children.capacity, 512)

        // 3. Flat multi-row list, section, and root stack parse accurately with JSONDecoder parity.
        for containerKind in ["list", "section", "stack"] {
            let flatJSON = "{\"kind\":\"\(containerKind)\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(firstHalf)]}"
            let parsed = try Node(json: flatJSON)
            XCTAssertEqual(parsed, try JSONDecoder().decode(Node.self, from: Data(flatJSON.utf8)))
            XCTAssertEqual(parsed.children.count, 250)
            XCTAssertLessThanOrEqual(parsed.children.capacity, 512)
        }

        // 4. Nested lists/sections, empty array, whitespace empty array, and 1-child array edge cases.
        let emptyWhitespaceJSON = #"{"kind":"list","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":[   ]}"#
        let emptyList = try Node(json: emptyWhitespaceJSON)
        XCTAssertEqual(emptyList, try JSONDecoder().decode(Node.self, from: Data(emptyWhitespaceJSON.utf8)))
        XCTAssertEqual(emptyList.children.count, 0)
        XCTAssertEqual(emptyList.children.capacity, 0)

        let singleChildSpacedJSON = "{\"kind\":\"section\",\"id\":\"only\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[ \(oneRow) ]}"
        let singleSection = try Node(json: singleChildSpacedJSON)
        XCTAssertEqual(singleSection, try JSONDecoder().decode(Node.self, from: Data(singleChildSpacedJSON.utf8)))
        XCTAssertEqual(singleSection.children.count, 1)
        XCTAssertLessThanOrEqual(singleSection.children.capacity, 2)

        let nestedListSectionJSON = "{\"kind\":\"list\",\"id\":\"outer\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[{\"kind\":\"section\",\"id\":\"outer-s\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[{\"kind\":\"list\",\"id\":\"inner\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[{\"kind\":\"section\",\"id\":\"inner-s\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":[\(threeRows)]}]}]}]}"
        let nestedList = try Node(json: nestedListSectionJSON)
        XCTAssertEqual(nestedList, try JSONDecoder().decode(Node.self, from: Data(nestedListSectionJSON.utf8)))
        XCTAssertLessThanOrEqual(nestedList.children.capacity, 2)
        XCTAssertLessThanOrEqual(nestedList.children[0].children.capacity, 2)
        XCTAssertLessThanOrEqual(nestedList.children[0].children[0].children.capacity, 2)
        XCTAssertEqual(nestedList.children[0].children[0].children[0].children.count, 3)
        XCTAssertLessThanOrEqual(nestedList.children[0].children[0].children[0].children.capacity, 8)

        // 5. Malformed children arrays (empty, 1-child, and 2-child separator/termination errors).
        let leaf = #"{"kind":"text","id":"","text":"a","action":"","params":{},"args":{},"props":{},"children":[]}"#
        let malformedArrays = [
            "[",
            "[,]",
            "[\(leaf)",
            "[\(leaf),]",
            "[\(leaf) \(leaf)]",
            "[\(leaf),\(leaf)",
            "[\(leaf),\(leaf),]",
            "[\(leaf),\(leaf) \(leaf)]",
        ]
        for badArray in malformedArrays {
            let payload = "{\"kind\":\"list\",\"id\":\"\",\"text\":\"\",\"action\":\"\",\"params\":{},\"args\":{},\"props\":{},\"children\":\(badArray)}"
            XCTAssertThrowsError(try Node(json: payload), "Expected parse error for malformed children array: \(badArray)")
        }
    }
}
