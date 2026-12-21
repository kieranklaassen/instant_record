import Observation
import SwiftUI
import XCTest
@testable import InstantRecordNative

final class TypedContractsTests: XCTestCase {
    struct SampleProps: NativeProps, Codable, Equatable, Sendable {
        typealias Action = SampleAction
        static let componentName = "SampleView"

        struct Sender: Codable, Equatable, Sendable {
            let displayName: String
            let verified: Bool

            private enum CodingKeys: String, CodingKey {
                case displayName = "display_name"
                case verified
            }
        }

        struct Item: Codable, Equatable, Sendable {
            let title: String
            let score: Double
            let sentAt: Date

            private enum CodingKeys: String, CodingKey {
                case title
                case score
                case sentAt = "sent_at"
            }
        }

        let title: String
        let unreadCount: Int
        let ratio: Double
        let archived: Bool
        let subtitle: String?
        let sender: Sender
        let items: [Item]
        let tags: [String]

        private enum CodingKeys: String, CodingKey {
            case title
            case unreadCount = "unread_count"
            case ratio
            case archived
            case subtitle
            case sender
            case items
            case tags
        }
    }

    enum SampleAction: NativeAction, Equatable, Sendable {
        case archive(id: String)
        case reply(body: String, urgent: Bool)

        var actionName: String {
            switch self {
            case .archive: "archive"
            case .reply: "reply"
            }
        }

        var actionArgs: [String: String] {
            switch self {
            case let .archive(id): ["id": id]
            case .reply: [:]
            }
        }

        var actionValues: [String: String] {
            switch self {
            case .archive: [:]
            case let .reply(body, urgent): ["body": body, "urgent": NativeWire.encode(urgent)]
            }
        }
    }

    @Observable
    final class SampleState: NativePropsState {
        typealias Props = SampleProps

        private(set) var title: String
        private(set) var unreadCount: Int
        private(set) var snapshot: SampleProps
        @ObservationIgnored private let actions: TypedActions<SampleAction>

        init(props: SampleProps, actions: TypedActions<SampleAction>) {
            self.title = props.title
            self.unreadCount = props.unreadCount
            self.snapshot = props
            self.actions = actions
        }

        func apply(_ props: SampleProps) {
            guard snapshot != props else { return }
            if title != props.title { title = props.title }
            if unreadCount != props.unreadCount { unreadCount = props.unreadCount }
            snapshot = props
        }

        func send(_ action: SampleAction) {
            actions.send(action)
        }
    }

    private static func node(_ kind: String, id: String = "", text: String = "", props: [String: String] = [:], _ children: [String] = []) -> String {
        func strings(_ value: [String: String]) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
        }
        let quoted = [kind, id, text].map { String(decoding: (try? JSONSerialization.data(withJSONObject: [$0])) ?? Data(), as: UTF8.self).dropFirst().dropLast() }
        return "{\"kind\":\(quoted[0]),\"id\":\(quoted[1]),\"text\":\(quoted[2]),\"action\":\"\",\"params\":{},\"args\":{},\"props\":\(strings(props)),\"children\":[\(children.joined(separator: ","))]}"
    }

    private func sampleNode(unread: String = "4", subtitle: String? = nil) throws -> Node {
        var children = [
            Self.node("prop", text: "Support", props: ["name": "title", "type": "string"]),
            Self.node("prop", text: unread, props: ["name": "unread_count", "type": "int"]),
            Self.node("prop", text: "0.75", props: ["name": "ratio", "type": "float"]),
            Self.node("prop", text: "false", props: ["name": "archived", "type": "bool"]),
            Self.node("record", props: ["name": "sender"], [
                Self.node("prop", text: "Rae", props: ["name": "display_name", "type": "string"]),
                Self.node("prop", text: "true", props: ["name": "verified", "type": "bool"]),
            ]),
            Self.node("props", props: ["name": "items"], [
                Self.node("record", [
                    Self.node("prop", text: "Night shift", props: ["name": "title", "type": "string"]),
                    Self.node("prop", text: "9.5", props: ["name": "score", "type": "float"]),
                    Self.node("prop", text: "2026-11-19T06:21:00.123456Z", props: ["name": "sent_at", "type": "date"]),
                ]),
            ]),
            Self.node("props", props: ["name": "tags"], [
                Self.node("prop", text: "urgent", props: ["type": "string"]),
                Self.node("prop", text: "billing", props: ["type": "string"]),
            ]),
        ]
        if let subtitle {
            children.append(Self.node("prop", text: subtitle, props: ["name": "subtitle", "type": "string"]))
        }
        return try Node(json: Self.node("swift", text: "SampleView", children))
    }

    private func host(_ views: Screens = Screens(), engine: FakeEngine = FakeEngine()) -> AppHost {
        AppHost(engine: engine, root: Route("mailbox", ["member": "maya"]), views: views, store: { _ in AppHost.Store(database: "", endpoint: "") },
                exchange: { _ in "200\n" }, clock: ManualClock(), reachability: ManualReachability())
    }

    func testPropsDecodesTypedCodableStructWithNestedObjectsListsDatesAndOptionals() throws {
        let props = Props(try sampleNode())
        let decoded = try props.decode(SampleProps.self)

        XCTAssertEqual("Support", decoded.title)
        XCTAssertEqual(4, decoded.unreadCount)
        XCTAssertEqual(0.75, decoded.ratio)
        XCTAssertFalse(decoded.archived)
        XCTAssertNil(decoded.subtitle)
        XCTAssertEqual(SampleProps.Sender(displayName: "Rae", verified: true), decoded.sender)
        XCTAssertEqual(1, decoded.items.count)
        XCTAssertEqual("Night shift", decoded.items[0].title)
        XCTAssertEqual(9.5, decoded.items[0].score)
        XCTAssertEqual(Moment.date("2026-11-19T06:21:00.123456Z"), decoded.items[0].sentAt)
        XCTAssertEqual(["urgent", "billing"], decoded.tags)
        XCTAssertEqual(0.75, props.double("ratio"))
        XCTAssertEqual("Rae", props.nested("sender")?["display_name"])

        let withSubtitle = try Props(try sampleNode(subtitle: "Team inbox")).decode(SampleProps.self)
        XCTAssertEqual("Team inbox", withSubtitle.subtitle)
    }

    func testPropsDecodeFailsClearlyOnMalformedTypedValues() throws {
        let broken = Props(try sampleNode(unread: "not-a-number"))
        XCTAssertThrowsError(try broken.decode(SampleProps.self)) { error in
            XCTAssertEqual(PropsDecodingError.invalidValue(name: "unread_count", expected: "int", actual: "not-a-number"), error as? PropsDecodingError)
        }
    }

    @MainActor
    func testTypedRegistrationDecodesPropsAndDispatchesArgsAndValues() throws {
        let engine = FakeEngine()
        var capturedProps: SampleProps?
        var capturedActions: TypedActions<SampleAction>?
        var views = Screens()
        views.register(SampleProps.self) { props, actions in
            capturedProps = props
            capturedActions = actions
            return Text(props.title)
        }

        let host = host(views, engine: engine)
        let rendered = ImageRenderer(content: NodeView(node: try sampleNode(), route: host.root, host: host))
        XCTAssertNotNil(rendered.cgImage)
        XCTAssertEqual(4, capturedProps?.unreadCount)

        capturedActions?.send(.archive(id: "m2"))
        capturedActions?(.reply(body: "On it", urgent: true))
        host.settle()

        let actions = engine.calls.filter { $0.hasPrefix("action") }
        XCTAssertEqual([
            "action mailbox member=maya archive id=m2",
            "action mailbox member=maya reply  values body=On it,urgent=true",
        ], actions)
    }

    @MainActor
    func testTypedRegistrationRendersDiagnosticFallbackOnDecodeFailure() throws {
        var views = Screens()
        views.register(SampleProps.self) { props, _ in Text(props.title) }
        let host = host(views)

        let rendered = ImageRenderer(content: NodeView(node: try sampleNode(unread: "oops"), route: host.root, host: host))
        XCTAssertNotNil(rendered.cgImage)
    }

    @MainActor
    func testObservableStateRegistrationAppliesNewSnapshotsInPlace() throws {
        let engine = FakeEngine()
        var observedState: SampleState?
        var views = Screens()
        views.register(state: SampleState.self) { state in
            observedState = state
            return Text("\(state.title): \(state.unreadCount)")
        }

        let host = host(views, engine: engine)
        XCTAssertNotNil(ImageRenderer(content: NodeView(node: try sampleNode(unread: "4"), route: host.root, host: host)).cgImage)

        let state = try XCTUnwrap(observedState)
        XCTAssertEqual(4, state.unreadCount)

        let next = try Props(try sampleNode(unread: "9")).decode(SampleProps.self)
        state.apply(next)
        XCTAssertEqual(9, state.unreadCount)
        XCTAssertEqual(next, state.snapshot)

        state.send(.archive(id: "m9"))
        host.settle()
        XCTAssertEqual(["action mailbox member=maya archive id=m9"], engine.calls.filter { $0.hasPrefix("action") })
    }

    func testNativeWireEncodesPrimitiveAndDateActionParameters() {
        XCTAssertEqual("hello", NativeWire.encode("hello"))
        XCTAssertEqual("42", NativeWire.encode(42))
        XCTAssertEqual("3.5", NativeWire.encode(3.5))
        XCTAssertEqual("true", NativeWire.encode(true))
        XCTAssertEqual("false", NativeWire.encode(false))
        let moment = Moment.date("2026-11-19T06:21:00.000Z")!
        XCTAssertEqual("2026-11-19T06:21:00.000Z", NativeWire.encode(moment))
        XCTAssertEqual(moment, Moment.date(NativeWire.encode(moment)))
        let fractional = Moment.date("2026-11-19T06:21:00.456Z")!
        XCTAssertEqual("2026-11-19T06:21:00.456Z", NativeWire.encode(fractional))
        XCTAssertEqual("1970-01-01T00:00:00.000Z", NativeWire.encode(Date(timeIntervalSince1970: 0)))
    }

    private final class StringCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func append(_ item: String) { lock.withLock { items.append(item) } }
        var all: [String] { lock.withLock { items } }
    }

    func testNativeWireDateEncodingIsThreadSafeAcrossConcurrentCalls() {
        let base = Date(timeIntervalSince1970: 1_795_069_260) // 2026-11-19T06:21:00.000Z
        let mismatches = StringCollector()

        DispatchQueue.concurrentPerform(iterations: 64) { index in
            let offsetSeconds = Double(index)
            let millis = Double(index % 1000) / 1000.0
            let date = base.addingTimeInterval(offsetSeconds + millis)
            let encoded = NativeWire.encode(date)
            guard let roundTripped = Moment.date(encoded),
                  abs(roundTripped.timeIntervalSince(date)) < 0.001,
                  encoded.hasSuffix("Z") else {
                mismatches.append("\(index): \(encoded)")
                return
            }
        }

        XCTAssertEqual([], mismatches.all)
    }

    func testPropsDecodePreservesDateErrorsAndSupportsRepeatedConcurrentDecoding() throws {
        // Verify malformed date surfaces a clear DecodingError.dataCorrupted message.
        let badDateNode = try Node(json: Self.node("swift", text: "SampleView", [
            Self.node("prop", text: "Support", props: ["name": "title", "type": "string"]),
            Self.node("prop", text: "1", props: ["name": "unread_count", "type": "int"]),
            Self.node("prop", text: "0.5", props: ["name": "ratio", "type": "float"]),
            Self.node("prop", text: "false", props: ["name": "archived", "type": "bool"]),
            Self.node("record", props: ["name": "sender"], [
                Self.node("prop", text: "Rae", props: ["name": "display_name", "type": "string"]),
                Self.node("prop", text: "true", props: ["name": "verified", "type": "bool"]),
            ]),
            Self.node("props", props: ["name": "items"], [
                Self.node("record", [
                    Self.node("prop", text: "Night shift", props: ["name": "title", "type": "string"]),
                    Self.node("prop", text: "9.5", props: ["name": "score", "type": "float"]),
                    Self.node("prop", text: "not-a-date", props: ["name": "sent_at", "type": "date"]),
                ]),
            ]),
            Self.node("props", props: ["name": "tags"], []),
        ]))
        XCTAssertThrowsError(try Props(badDateNode).decode(SampleProps.self)) { error in
            guard case let DecodingError.dataCorrupted(context) = error else {
                return XCTFail("Expected DecodingError.dataCorrupted, got \(error)")
            }
            XCTAssertTrue(context.debugDescription.contains("Invalid ISO 8601 date: not-a-date"), context.debugDescription)
        }

        // Verify repeated and concurrent decoding via the shared decoder produces exact results.
        let fixtures: [(Int, Node)] = try (0..<32).map { index in
            (index, try sampleNode(unread: "\(index)", subtitle: "Inbox \(index)"))
        }
        let failures = StringCollector()

        DispatchQueue.concurrentPerform(iterations: fixtures.count) { index in
            let (expectedUnread, node) = fixtures[index]
            do {
                let decoded = try Props(node).decode(SampleProps.self)
                if decoded.unreadCount != expectedUnread || decoded.subtitle != "Inbox \(expectedUnread)" {
                    failures.append("mismatch at \(expectedUnread): \(decoded.unreadCount)")
                }
            } catch {
                failures.append("error at \(expectedUnread): \(error)")
            }
        }

        XCTAssertEqual([], failures.all)
    }

    func testNativeWireDoubleNormalizesNegativeZeroAndPreservesNonFiniteForDownstreamValidation() throws {
        XCTAssertEqual("3.5", NativeWire.encode(3.5))
        XCTAssertEqual("-2.25", NativeWire.encode(-2.25))
        XCTAssertEqual("0.0", NativeWire.encode(0.0))
        XCTAssertEqual("0.0", NativeWire.encode(-0.0))
        XCTAssertEqual("nan", NativeWire.encode(Double.nan))
        XCTAssertEqual("inf", NativeWire.encode(Double.infinity))
        XCTAssertEqual("-inf", NativeWire.encode(-Double.infinity))

        struct MetricProps: Decodable, Equatable {
            let value: Double
        }
        for sample in [0.0, -0.0, 3.5, -2.25] {
            let wire = NativeWire.encode(sample)
            let node = try Node(json: Self.node("swift", text: "Metric", [
                Self.node("prop", text: wire, props: ["name": "value", "type": "float"]),
            ]))
            let decoded = try Props(node).decode(MetricProps.self)
            XCTAssertTrue(decoded.value.isFinite)
            XCTAssertEqual(decoded.value, sample == 0 ? 0 : sample)
            if sample == 0 {
                XCTAssertFalse(decoded.value.sign == .minus)
            }
        }
        for (sample, expectedWire) in [(Double.nan, "nan"), (Double.infinity, "inf"), (-Double.infinity, "-inf")] {
            let wire = NativeWire.encode(sample)
            XCTAssertEqual(wire, expectedWire)
            let node = try Node(json: Self.node("swift", text: "Metric", [
                Self.node("prop", text: wire, props: ["name": "value", "type": "float"]),
            ]))
            XCTAssertThrowsError(try Props(node).decode(MetricProps.self)) { error in
                XCTAssertEqual(
                    PropsDecodingError.invalidValue(name: "value", expected: "float", actual: expectedWire),
                    error as? PropsDecodingError
                )
            }
        }
    }

    func testPropsDecodeReportsQualifiedErrorPathsAndConformsToSendable() async throws {
        for badFloat in ["nan", "inf", "-inf", "1e999", "not-a-float"] {
            let node = try Node(json: Self.node("swift", text: "Metric", [
                Self.node("prop", text: badFloat, props: ["name": "ratio", "type": "float"]),
            ]))
            XCTAssertThrowsError(try Props(node).jsonObject()) { error in
                XCTAssertEqual(
                    PropsDecodingError.invalidValue(name: "ratio", expected: "float", actual: badFloat),
                    error as? PropsDecodingError
                )
            }
        }

        let badNested = try Node(json: Self.node("swift", text: "SampleView", [
            Self.node("record", props: ["name": "sender"], [
                Self.node("prop", text: "maybe", props: ["name": "verified", "type": "bool"]),
            ]),
        ]))
        XCTAssertThrowsError(try Props(badNested).jsonObject()) { error in
            XCTAssertEqual(
                PropsDecodingError.invalidValue(name: "sender.verified", expected: "bool", actual: "maybe"),
                error as? PropsDecodingError
            )
        }

        let badRecordList = try Node(json: Self.node("swift", text: "SampleView", [
            Self.node("props", props: ["name": "items"], [
                Self.node("record", [
                    Self.node("prop", text: "inf", props: ["name": "score", "type": "float"]),
                ]),
            ]),
        ]))
        XCTAssertThrowsError(try Props(badRecordList).jsonObject()) { error in
            XCTAssertEqual(
                PropsDecodingError.invalidValue(name: "items[0].score", expected: "float", actual: "inf"),
                error as? PropsDecodingError
            )
        }

        let badScalarList = try Node(json: Self.node("swift", text: "SampleView", [
            Self.node("props", props: ["name": "scores"], [
                Self.node("prop", text: "1", props: ["type": "int"]),
                Self.node("prop", text: "two", props: ["type": "int"]),
            ]),
        ]))
        XCTAssertThrowsError(try Props(badScalarList).jsonObject()) { error in
            XCTAssertEqual(
                PropsDecodingError.invalidValue(name: "scores[1]", expected: "int", actual: "two"),
                error as? PropsDecodingError
            )
        }

        let detachedError = await Task.detached {
            PropsDecodingError.invalidValue(name: "ratio", expected: "float", actual: "nan")
        }.value
        XCTAssertEqual(detachedError.errorDescription, "Prop ratio expected float, got nan")
    }

    func testPropsJsonObjectAndDecodePreserveLastWinsAcrossMixedDuplicateLists() throws {
        struct Entry: Decodable, Equatable {
            let id: String
        }
        struct MixedListsProps: Decodable, Equatable {
            let cleared: [String]
            let entries: [Entry]
            let tags: [String]
        }

        let mixedNode = try Node(json: Self.node("swift", text: "MixedLists", [
            Self.node("props", props: ["name": "cleared"], [
                Self.node("prop", text: "stale", props: ["type": "string"]),
            ]),
            Self.node("props", props: ["name": "cleared"], []),
            Self.node("props", props: ["name": "entries"], [
                Self.node("prop", text: "stale", props: ["type": "string"]),
            ]),
            Self.node("props", props: ["name": "entries"], [
                Self.node("record", [
                    Self.node("prop", text: "e1", props: ["name": "id", "type": "string"]),
                ]),
            ]),
            Self.node("props", props: ["name": "tags"], [
                Self.node("record", [
                    Self.node("prop", text: "bad", props: ["name": "count", "type": "int"]),
                ]),
            ]),
            Self.node("props", props: ["name": "tags"], [
                Self.node("prop", text: "alpha", props: ["type": "string"]),
                Self.node("prop", text: "beta", props: ["type": "string"]),
            ]),
        ]))

        let props = Props(mixedNode)
        let json = try props.jsonObject()
        XCTAssertEqual((json["cleared"] as? [Any])?.count, 0)
        XCTAssertEqual(json["tags"] as? [String], ["alpha", "beta"])

        let decoded = try props.decode(MixedListsProps.self)
        XCTAssertEqual(
            decoded,
            MixedListsProps(cleared: [], entries: [Entry(id: "e1")], tags: ["alpha", "beta"])
        )
    }

    #if os(macOS)
    private final class InitCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func reset() { lock.withLock { count = 0 } }
        func increment() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }

    @Observable
    final class CountingState: NativePropsState {
        typealias Props = SampleProps

        private(set) var unreadCount: Int
        private(set) var applyCount = 0
        @ObservationIgnored private let actions: TypedActions<SampleAction>
        @ObservationIgnored private static let counter = InitCounter()

        static func resetInitCount() { counter.reset() }
        static var initCount: Int { counter.value }

        init(props: SampleProps, actions: TypedActions<SampleAction>) {
            Self.counter.increment()
            self.unreadCount = props.unreadCount
            self.actions = actions
        }

        func apply(_ props: SampleProps) {
            applyCount += 1
            unreadCount = props.unreadCount
        }

        func send(_ action: SampleAction) {
            actions.send(action)
        }
    }

    @MainActor
    func testNativeStateHostInitializesOnceAcrossRedrawsAppliesInPlaceAndResetsOnRouteChange() throws {
        CountingState.resetInitCount()
        let engine = FakeEngine()
        var observed: [CountingState] = []
        var views = Screens()
        views.register(state: CountingState.self) { state in
            observed.append(state)
            return Text("\(state.unreadCount)")
        }

        let appHost = host(views, engine: engine)
        let routeA = Route("mailbox", ["member": "maya"])
        let routeB = Route("mailbox", ["member": "alex"])

        let (window, hosting) = hostInWindow(
            NodeView(node: try sampleNode(unread: "4"), route: routeA, host: appHost),
            width: 300,
            height: 200,
            fixedHeight: true
        )
        defer { window.orderOut(nil) }

        let initial = try XCTUnwrap(observed.last)
        XCTAssertEqual(CountingState.initCount, 1)
        XCTAssertEqual(initial.unreadCount, 4)

        hosting.rootView = AnyView(NodeView(node: try sampleNode(unread: "11"), route: routeA, host: appHost).frame(width: 300, height: 200))
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        hosting.layoutSubtreeIfNeeded()

        XCTAssertEqual(CountingState.initCount, 1, "NativeStateHost must not re-instantiate state on same-route redraws")
        XCTAssertTrue(observed.last === initial, "Same state instance must be preserved across redraws")
        XCTAssertEqual(initial.unreadCount, 11)
        XCTAssertEqual(initial.applyCount, 1)

        hosting.rootView = AnyView(NodeView(node: try sampleNode(unread: "2"), route: routeB, host: appHost).frame(width: 300, height: 200))
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        hosting.layoutSubtreeIfNeeded()

        let replaced = try XCTUnwrap(observed.last)
        XCTAssertEqual(CountingState.initCount, 2)
        XCTAssertFalse(replaced === initial)
        XCTAssertEqual(replaced.unreadCount, 2)

        replaced.send(.archive(id: "m5"))
        appHost.settle()
        XCTAssertEqual(["action mailbox member=alex archive id=m5"], engine.calls.filter { $0.hasPrefix("action") })

        let secondEngine = FakeEngine()
        let secondHost = host(views, engine: secondEngine)
        hosting.rootView = AnyView(NodeView(node: try sampleNode(unread: "7"), route: routeB, host: secondHost).frame(width: 300, height: 200))
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        hosting.layoutSubtreeIfNeeded()

        let rebound = try XCTUnwrap(observed.last)
        XCTAssertEqual(CountingState.initCount, 3)
        XCTAssertFalse(rebound === replaced)
        XCTAssertEqual(rebound.unreadCount, 7)

        rebound.send(.archive(id: "m8"))
        secondHost.settle()
        XCTAssertEqual(["action mailbox member=alex archive id=m8"], secondEngine.calls.filter { $0.hasPrefix("action") })
        XCTAssertEqual(1, engine.calls.filter { $0.hasPrefix("action") }.count)
    }
    #endif
}
