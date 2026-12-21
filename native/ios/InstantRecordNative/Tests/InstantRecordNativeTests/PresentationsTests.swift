import SwiftUI
import XCTest
@testable import InstantRecordNative

final class PresentationsTests: XCTestCase {
    private final class PresentationsEngine: Engine {
        private let base = FakeEngine()
        var screens: [String: String] = [:]

        var calls: [String] {
            get { base.calls }
            set { base.calls = newValue }
        }

        func serve(_ name: String, json: String) {
            screens[name] = json
        }

        func boot(database: String) -> Bool { base.boot(database: database) }
        func open(database: String) -> Bool { base.open(database: database) }
        func notice() -> String { base.notice() }
        func error() -> String { base.error() }
        func onExchange(_ answer: @escaping (String) -> String) { base.onExchange(answer) }

        func call(_ entry: String, _ input: String) -> String? {
            if entry == "render",
               let data = input.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let name = obj["screen"] as? String,
               let json = screens[name] {
                base.calls.append("render \(name)")
                return json
            }
            return base.call(entry, input)
        }
    }

    private struct OpensCaptureView: View {
        let onCapture: @MainActor (Opens) -> Void
        @Environment(\.opens) private var opens

        var body: some View {
            Color.clear
                .frame(width: 10, height: 10)
                .onAppear { onCapture(opens) }
        }
    }

    private struct ModalParentCaptureView: View {
        let onCapture: @MainActor (ModalRouteState?) -> Void
        @Environment(\.modalParentState) private var modalParentState

        var body: some View {
            Color.clear
                .frame(width: 10, height: 10)
                .onAppear { onCapture(modalParentState) }
        }
    }

    private static func jsonNode(
        _ kind: String,
        text: String = "",
        props: [String: String] = [:],
        _ children: [String] = []
    ) -> String {
        let propsData = (try? JSONSerialization.data(withJSONObject: props)) ?? Data("{}".utf8)
        let propsJSON = String(data: propsData, encoding: .utf8) ?? "{}"
        let textData = (try? JSONSerialization.data(withJSONObject: [text])) ?? Data(#"[""]"#.utf8)
        let textArray = String(data: textData, encoding: .utf8) ?? #"[""]"#
        let escapedText = String(textArray.dropFirst().dropLast())
        return #"{"kind":"\#(kind)","id":"","text":\#(escapedText),"action":"","params":{},"args":{},"props":\#(propsJSON),"children":[\#(children.joined(separator: ","))]}"#
    }

    @MainActor
    private func makeHost(engine: Engine, views: Screens = Screens(), root: Route = Route("home")) -> AppHost {
        let host = AppHost(
            engine: engine,
            root: root,
            views: views,
            store: { _ in AppHost.Store(database: "", endpoint: "") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        host.start()
        host.settle()
        return host
    }

    @MainActor
    private func pump(_ host: AppHost, rounds: Int = 6) {
        for _ in 0..<rounds {
            host.settle()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        host.settle()
    }

    @MainActor
    func testModalRouteStateReplaceOpensOnceEvictsOldRouteAndGuardsDetachedLifecycle() {
        let engine = FakeEngine()
        let host = makeHost(engine: engine)
        let first = Route("compose", ["id": "1"])
        let second = Route("compose", ["id": "2"])
        let child1 = Route("detail", ["id": "10"])
        let child2 = Route("detail", ["id": "11"])
        let nestedRoot = Route("modal", ["id": "20"])
        let nestedChild = Route("detail", ["id": "21"])

        let state = ModalRouteState(root: first, opensRoot: true)
        let opens = state.opens(host: host)

        // Attach opens the initial root once.
        engine.calls = []
        state.attach(to: host, parent: nil)
        host.settle()
        XCTAssertNotNil(host.screens[first])
        XCTAssertEqual(engine.calls.filter { $0 == "action compose id=1 open" }.count, 1)

        // Replacing root with empty path evicts old root immediately and opens the new root once.
        engine.calls = []
        opens.replace?(second)
        host.settle()
        XCTAssertEqual(state.routes, [second])
        XCTAssertNil(host.screens[first], "Replacing modal root must evict the replaced initial route")
        XCTAssertNotNil(host.screens[second])
        XCTAssertEqual(engine.calls.filter { $0 == "action compose id=2 open" }.count, 1)

        // Subsequent SwiftUI update(on:) after replace is a no-op (no double open).
        engine.calls = []
        state.update(on: host)
        host.settle()
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [])

        // Replacing with the same root is a no-op and does not re-fire open.
        engine.calls = []
        opens.replace?(second)
        host.settle()
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [])

        // Push child, then replace top of path: evicts child1 and opens child2 once.
        engine.calls = []
        opens.push?(child1)
        state.update(on: host)
        host.settle()
        XCTAssertNotNil(host.screens[child1])
        XCTAssertEqual(engine.calls.filter { $0 == "action detail id=10 open" }.count, 1)

        engine.calls = []
        opens.replace?(child2)
        host.settle()
        XCTAssertEqual(state.routes, [second, child2])
        XCTAssertNil(host.screens[child1])
        XCTAssertNotNil(host.screens[child2])
        XCTAssertEqual(engine.calls.filter { $0 == "action detail id=11 open" }.count, 1)

        // Nested modal dismissal via dismissOver evicts nested modal and its pushed children immediately.
        engine.calls = []
        opens.sheet?(nestedRoot)
        state.update(on: host)
        host.settle()
        let nestedState = ModalRouteState(root: nestedRoot)
        nestedState.attach(to: host, parent: state)
        nestedState.path = [nestedChild]
        nestedState.update(on: host)
        host.settle()
        XCTAssertNotNil(host.screens[nestedRoot])
        XCTAssertNotNil(host.screens[nestedChild])

        state.dismissOver(on: host)
        host.settle()
        XCTAssertNil(state.over)
        XCTAssertNil(host.screens[nestedRoot], "dismissOver must evict nested modal root")
        XCTAssertNil(host.screens[nestedChild], "dismissOver must evict nested modal pushed routes")
        XCTAssertNotNil(host.screens[second])
        XCTAssertNotNil(host.screens[child2])

        // Leave evicts all routes, and a late update(on:) after leave must not resurrect them.
        state.leave(from: host)
        host.settle()
        XCTAssertNil(host.screens[second])
        XCTAssertNil(host.screens[child2])

        state.update(on: host)
        host.settle()
        XCTAssertNil(host.screens[second], "Late update after leave must not re-register evicted routes")
        XCTAssertNil(host.screens[child2], "Late update after leave must not re-register evicted routes")

        // Inline modal state (root: nil): replace on empty path scopes to state.root instead of mutating host.root.
        let inlineState = ModalRouteState(root: nil)
        let inlineOpens = inlineState.opens(host: host)
        inlineState.attach(to: host, parent: nil)
        host.settle()

        let inlineTarget = Route("alternate", ["id": "30"])
        engine.calls = []
        inlineOpens.replace?(inlineTarget)
        host.settle()
        XCTAssertEqual(host.root, Route("home"), "Inline modal replace on empty path must not mutate host.root")
        XCTAssertEqual(inlineState.root, inlineTarget)
        XCTAssertEqual(inlineState.routes, [inlineTarget])
        XCTAssertNotNil(host.screens[inlineTarget])
        XCTAssertEqual(engine.calls.filter { $0 == "action alternate id=30 open" }.count, 1)

        inlineState.leave(from: host)
        host.settle()
        XCTAssertNil(host.screens[inlineTarget])
    }

    @MainActor
    func testModalRouteStatePreAttachPendingOpenLifecycle() {
        let engine = FakeEngine()
        let host = makeHost(engine: engine)
        let first = Route("compose", ["id": "1"])
        let second = Route("compose", ["id": "2"])
        let third = Route("compose", ["id": "3"])
        let child1 = Route("detail", ["id": "10"])
        let child2 = Route("detail", ["id": "11"])
        let sheet1 = Route("modal", ["id": "20"])

        // 1. Pre-attach replace on inline state (root: nil, opensRoot: false) opens replacement once on attach.
        let inlineState = ModalRouteState(root: nil)
        let inlineOpens = inlineState.opens(host: host)
        engine.calls = []
        inlineOpens.replace?(second)
        host.settle()
        XCTAssertNil(host.screens[second])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [])

        inlineState.attach(to: host, parent: nil)
        host.settle()
        XCTAssertNotNil(host.screens[second])
        XCTAssertEqual(engine.calls.filter { $0 == "action compose id=2 open" }.count, 1)

        engine.calls = []
        inlineState.update(on: host)
        inlineState.leave(from: host)
        inlineState.attach(to: host, parent: nil)
        host.settle()
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [], "Re-attaching inline modal must not double-open")
        inlineState.leave(from: host)
        host.settle()

        // 2. Pre-attach replace on sheet state (root: first, opensRoot: false) opens replacement once on attach.
        let sheetState = ModalRouteState(root: first, opensRoot: false)
        let sheetOpens = sheetState.opens(host: host)
        engine.calls = []
        sheetOpens.replace?(second)
        sheetState.attach(to: host, parent: nil)
        host.settle()
        XCTAssertNil(host.screens[first])
        XCTAssertNotNil(host.screens[second])
        XCTAssertEqual(engine.calls.filter { $0 == "action compose id=2 open" }.count, 1)

        engine.calls = []
        sheetState.update(on: host)
        host.settle()
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [])
        sheetState.leave(from: host)
        host.settle()

        // 3. Pre-attach replace on opensRoot: true keeps openedRoot consistent across leave + re-attach.
        let coverState = ModalRouteState(root: first, opensRoot: true)
        let coverOpens = coverState.opens(host: host)
        engine.calls = []
        coverOpens.replace?(second)
        coverState.attach(to: host, parent: nil)
        host.settle()
        XCTAssertEqual(engine.calls.filter { $0 == "action compose id=2 open" }.count, 1)

        engine.calls = []
        coverState.leave(from: host)
        coverState.attach(to: host, parent: nil)
        host.settle()
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [], "openedRoot must prevent double-open on re-attach")
        coverState.leave(from: host)
        host.settle()

        // 4. Pre-attach push + replace on non-empty path opens the replaced top route once.
        let replacedPathState = ModalRouteState(root: first, opensRoot: false)
        let replacedPathOpens = replacedPathState.opens(host: host)
        engine.calls = []
        replacedPathOpens.push?(child1)
        replacedPathOpens.replace?(child2)
        replacedPathState.attach(to: host, parent: nil)
        host.settle()
        XCTAssertNil(host.screens[child1])
        XCTAssertNotNil(host.screens[first])
        XCTAssertNotNil(host.screens[child2])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, ["action detail id=11 open"])
        replacedPathState.leave(from: host)
        host.settle()

        // 5. Pre-attach push opens the pushed route once on attach.
        let pushState = ModalRouteState(root: first, opensRoot: false)
        let pushOpens = pushState.opens(host: host)
        engine.calls = []
        pushOpens.push?(child1)
        pushState.attach(to: host, parent: nil)
        host.settle()
        XCTAssertNotNil(host.screens[first])
        XCTAssertNotNil(host.screens[child1])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, ["action detail id=10 open"])

        engine.calls = []
        pushState.update(on: host)
        host.settle()
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [])
        pushState.leave(from: host)
        host.settle()

        // 6. Pre-attach sheet opens the nested sheet route once on attach.
        let nestedSheetState = ModalRouteState(root: first, opensRoot: false)
        let nestedSheetOpens = nestedSheetState.opens(host: host)
        engine.calls = []
        nestedSheetOpens.sheet?(sheet1)
        nestedSheetState.attach(to: host, parent: nil)
        host.settle()
        XCTAssertNotNil(host.screens[first])
        XCTAssertNotNil(host.screens[sheet1])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, ["action modal id=20 open"])

        engine.calls = []
        nestedSheetState.update(on: host)
        host.settle()
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [])
        nestedSheetState.leave(from: host)
        host.settle()

        // 7. Pre-attach reset clears stale pendingOpen (for both opensRoot false and true).
        let resetSheetState = ModalRouteState(root: first, opensRoot: false)
        resetSheetState.opens(host: host).replace?(second)
        resetSheetState.reset(root: third, on: host)
        engine.calls = []
        resetSheetState.attach(to: host, parent: nil)
        host.settle()
        XCTAssertNotNil(host.screens[third])
        XCTAssertNil(host.screens[second])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [])
        resetSheetState.leave(from: host)
        host.settle()

        let resetCoverState = ModalRouteState(root: first, opensRoot: true)
        resetCoverState.opens(host: host).push?(child1)
        resetCoverState.reset(root: third, on: host)
        engine.calls = []
        resetCoverState.attach(to: host, parent: nil)
        host.settle()
        XCTAssertNotNil(host.screens[third])
        XCTAssertNil(host.screens[child1])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, ["action compose id=3 open"])
        resetCoverState.leave(from: host)
        host.settle()

        // 8. Pre-attach dismissOver clears pendingOpen when it was the dismissed over route,
        //    and preserves pendingOpen when no over route was dismissed.
        let dismissedOverState = ModalRouteState(root: first, opensRoot: false)
        dismissedOverState.opens(host: host).sheet?(sheet1)
        dismissedOverState.dismissOver(on: host)
        engine.calls = []
        dismissedOverState.attach(to: host, parent: nil)
        host.settle()
        XCTAssertNotNil(host.screens[first])
        XCTAssertNil(host.screens[sheet1])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [])
        dismissedOverState.leave(from: host)
        host.settle()

        let unrelatedDismissState = ModalRouteState(root: first, opensRoot: false)
        unrelatedDismissState.opens(host: host).replace?(second)
        unrelatedDismissState.dismissOver(on: host)
        engine.calls = []
        unrelatedDismissState.attach(to: host, parent: nil)
        host.settle()
        XCTAssertNotNil(host.screens[second])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, ["action compose id=2 open"])
        unrelatedDismissState.leave(from: host)
        host.settle()

        // 9. Pre-attach leave clears stale pendingOpen.
        let leftBeforeAttachState = ModalRouteState(root: first, opensRoot: false)
        leftBeforeAttachState.opens(host: host).replace?(second)
        leftBeforeAttachState.leave(from: host)
        engine.calls = []
        leftBeforeAttachState.attach(to: host, parent: nil)
        host.settle()
        XCTAssertNotNil(host.screens[second])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [])
        leftBeforeAttachState.leave(from: host)
        host.settle()
    }

    #if os(macOS)
    @MainActor
    func testInlineCoverHostAndSheetViewApplyThemePresentationBackground() throws {
        let engine = PresentationsEngine()
        engine.serve("compose", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Compose"], [
                Self.jsonNode("text", text: "Body"),
            ]),
        ]))
        let host = makeHost(engine: engine)
        let coraPage = try XCTUnwrap(Theme.cora.page)

        let wrappedNode = makeNode("full-screen", text: "Preview", props: ["close": "Done"], children: [
            makeNode("text", text: "Inline body"),
        ])
        let unwrappedSplitNode = makeNode("full-screen", text: "Workspace", props: ["close": "Leave"], children: [
            makeNode("split-navigation", props: ["visibility": "all"], children: [
                makeNode("split-sidebar", children: [makeNode("text", text: "Sidebar")]),
                makeNode("split-detail", children: [makeNode("text", text: "Detail")]),
            ]),
        ])

        var wrappedSystem = AppliedPresentationBackground.none
        let (w1, _) = hostInWindow(
            InlineCoverHost(node: wrappedNode, route: host.root, host: host, theme: .system, close: "Done", onClose: {})
                .onPreferenceChange(AppliedPresentationBackgroundKey.self) { wrappedSystem = $0 },
            width: 400,
            height: 260,
            fixedHeight: true
        )
        defer { w1.orderOut(nil) }
        pump(host)
        XCTAssertEqual(wrappedSystem, .system)

        var wrappedCora = AppliedPresentationBackground.none
        let (w2, _) = hostInWindow(
            InlineCoverHost(node: wrappedNode, route: host.root, host: host, theme: .cora, close: "Done", onClose: {})
                .onPreferenceChange(AppliedPresentationBackgroundKey.self) { wrappedCora = $0 },
            width: 400,
            height: 260,
            fixedHeight: true
        )
        defer { w2.orderOut(nil) }
        pump(host)
        XCTAssertEqual(wrappedCora, .page(coraPage), "Wrapped InlineCoverHost must apply theme.page as presentationBackground")

        var splitCora = AppliedPresentationBackground.none
        let (w3, _) = hostInWindow(
            InlineCoverHost(node: unwrappedSplitNode, route: host.root, host: host, theme: .cora, close: "Leave", onClose: {})
                .onPreferenceChange(AppliedPresentationBackgroundKey.self) { splitCora = $0 },
            width: 520,
            height: 300,
            fixedHeight: true
        )
        defer { w3.orderOut(nil) }
        pump(host)
        XCTAssertEqual(splitCora, .page(coraPage), "Unwrapped InlineCoverHost must apply theme.page as presentationBackground")

        var coverCora = AppliedPresentationBackground.none
        let (w4, _) = hostInWindow(
            CoverRouteHost(route: Route("compose"), host: host, theme: .cora, close: "Close", onClose: {})
                .onPreferenceChange(AppliedPresentationBackgroundKey.self) { coverCora = $0 },
            width: 400,
            height: 260,
            fixedHeight: true
        )
        defer { w4.orderOut(nil) }
        pump(host)
        XCTAssertEqual(coverCora, .page(coraPage), "CoverRouteHost/SheetView must consistently apply theme.page as presentationBackground")
    }

    @MainActor
    func testCoverRouteHostRootReplacementEvictsInitialRouteAndOpensReplacementOnce() throws {
        let engine = PresentationsEngine()
        engine.serve("compose", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Compose"], [
                Self.jsonNode("swift", text: "CoverProbe"),
            ]),
        ]))
        engine.serve("review", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Review"], [
                Self.jsonNode("swift", text: "ReviewProbe"),
            ]),
        ]))

        var coverOpens: Opens?
        var reviewOpens: Opens?
        var views = Screens()
        views.register("CoverProbe") { _, _ in OpensCaptureView { coverOpens = $0 } }
        views.register("ReviewProbe") { _, _ in OpensCaptureView { reviewOpens = $0 } }

        let host = makeHost(engine: engine, views: views)
        let first = Route("compose", ["draft": "1"])
        let second = Route("review", ["draft": "2"])

        engine.calls = []
        let (window, hosting) = hostInWindow(
            CoverRouteHost(route: first, host: host, theme: .cora, close: "Close", onClose: {}),
            width: 460,
            height: 300,
            fixedHeight: true
        )
        defer { window.orderOut(nil) }
        pump(host, rounds: 8)

        XCTAssertNotNil(host.screens[first])
        XCTAssertEqual(engine.calls.filter { $0 == "action compose draft=1 open" }.count, 1, "\(engine.calls)")

        let opens = try XCTUnwrap(coverOpens)
        engine.calls = []
        try XCTUnwrap(opens.replace)(second)
        pump(host, rounds: 8)

        XCTAssertNil(host.screens[first], "Replacing CoverRouteHost root must evict initialRoute immediately without leaving a stale guest entry")
        XCTAssertNotNil(host.screens[second], "Replacing CoverRouteHost root must register and draw the replacement route")
        XCTAssertEqual(engine.calls.filter { $0 == "action review draft=2 open" }.count, 1, "\(engine.calls)")
        XCTAssertNotNil(reviewOpens, "Replacement screen inside CoverRouteHost must mount and receive Opens")

        // Subsequent draws must only render the replacement route, never the evicted initial route.
        engine.calls = []
        host.perform("refresh", on: host.root)
        pump(host, rounds: 4)
        XCTAssertEqual(engine.calls.filter { $0 == "render compose" }.count, 0, "Evicted initial route must not keep rendering: \(engine.calls)")
        XCTAssertGreaterThanOrEqual(engine.calls.filter { $0 == "render review" }.count, 1)

        // Dismissal evicts the replacement route cleanly.
        hosting.rootView = AnyView(EmptyView())
        hosting.layoutSubtreeIfNeeded()
        pump(host, rounds: 8)
        XCTAssertNil(host.screens[second])
    }

    @MainActor
    func testInlineCoverReplaceOnEmptyPathStaysScopedForWrappedAndUnwrappedCovers() throws {
        let engine = PresentationsEngine()
        engine.serve("step_two", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Step Two"], [
                Self.jsonNode("text", text: "Step two body"),
                Self.jsonNode("swift", text: "StepTwoProbe"),
            ]),
        ]))
        engine.serve("step_three", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Step Three"], [
                Self.jsonNode("text", text: "Final step"),
            ]),
        ]))
        engine.serve("detail", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Detail"], [
                Self.jsonNode("text", text: "Pushed detail"),
            ]),
        ]))

        var wrappedOpens: Opens?
        var stepTwoOpens: Opens?
        var splitOpens: Opens?
        var bareSwiftOpens: Opens?
        var views = Screens()
        views.register("WrappedProbe") { _, _ in OpensCaptureView { wrappedOpens = $0 } }
        views.register("StepTwoProbe") { _, _ in OpensCaptureView { stepTwoOpens = $0 } }
        views.register("SplitProbe") { _, _ in OpensCaptureView { splitOpens = $0 } }
        views.register("BareSwiftProbe") { _, _ in OpensCaptureView { bareSwiftOpens = $0 } }

        let host = makeHost(engine: engine, views: views)
        let originalRoot = host.root

        // 1. Wrapped inline cover: replace on empty path swaps cover root, keeps host.root intact,
        // fires open once, preserves close control, supports subsequent push/replace, and evicts on dismiss.
        let wrappedNode = makeNode("full-screen", text: "Flow", props: ["close": "Done"], children: [
            makeNode("text", text: "Step One"),
            makeNode("swift", text: "WrappedProbe"),
        ])
        var dismissedWrapped = false
        var wrappedClose = AppliedCoverClose(placement: .none, hook: nil)
        let (wrappedWindow, wrappedHosting) = hostInWindow(
            InlineCoverHost(
                node: wrappedNode,
                route: host.root,
                host: host,
                theme: .cora,
                close: "Done",
                onClose: { dismissedWrapped = true }
            )
            .onPreferenceChange(AppliedCoverCloseKey.self) { wrappedClose = $0 },
            width: 460,
            height: 300,
            fixedHeight: true
        )
        defer { wrappedWindow.orderOut(nil) }
        pump(host, rounds: 8)

        let firstOpens = try XCTUnwrap(wrappedOpens)
        let stepTwo = Route("step_two", ["n": "2"])
        let stepThree = Route("step_three", ["n": "3"])
        let detail = Route("detail", ["n": "4"])

        engine.calls = []
        try XCTUnwrap(firstOpens.replace)(stepTwo)
        pump(host, rounds: 8)
        XCTAssertEqual(host.root, originalRoot, "Wrapped inline cover replace must not mutate host.root behind the cover")
        XCTAssertNotNil(host.screens[stepTwo])
        XCTAssertEqual(engine.calls.filter { $0 == "action step_two n=2 open" }.count, 1, "\(engine.calls)")
        XCTAssertEqual(wrappedClose.placement, .toolbar("Done"), "Replaced screen inside inline cover must preserve cover close control")

        let replacedOpens = try XCTUnwrap(stepTwoOpens, "Replaced route inside inline cover must render and receive Opens")
        engine.calls = []
        try XCTUnwrap(replacedOpens.push)(detail)
        pump(host, rounds: 8)
        XCTAssertNotNil(host.screens[detail])
        XCTAssertEqual(engine.calls.filter { $0 == "action detail n=4 open" }.count, 1, "\(engine.calls)")

        engine.calls = []
        try XCTUnwrap(replacedOpens.replace)(stepThree)
        pump(host, rounds: 8)
        XCTAssertNil(host.screens[detail], "Replacing pushed route over replaced inline cover root must evict previous top")
        XCTAssertNotNil(host.screens[stepThree])
        XCTAssertEqual(engine.calls.filter { $0 == "action step_three n=3 open" }.count, 1, "\(engine.calls)")

        try XCTUnwrap(wrappedClose.hook).perform()
        XCTAssertTrue(dismissedWrapped)

        wrappedHosting.rootView = AnyView(EmptyView())
        wrappedHosting.layoutSubtreeIfNeeded()
        pump(host, rounds: 8)
        XCTAssertNil(host.screens[stepTwo])
        XCTAssertNil(host.screens[stepThree])
        XCTAssertEqual(host.root, originalRoot)

        // 2. Unwrapped inline split-navigation cover: replace on empty path stays scoped inside cover.
        let splitNode = makeNode("full-screen", text: "Workspace", props: ["close": "Leave"], children: [
            makeNode("split-navigation", props: ["visibility": "all"], children: [
                makeNode("split-sidebar", children: [makeNode("swift", text: "SplitProbe")]),
                makeNode("split-detail", children: [makeNode("text", text: "Detail")]),
            ]),
        ])
        var dismissedSplit = false
        var splitClose = AppliedCoverClose(placement: .none, hook: nil)
        let (splitWindow, splitHosting) = hostInWindow(
            InlineCoverHost(
                node: splitNode,
                route: host.root,
                host: host,
                theme: .system,
                close: "Leave",
                onClose: { dismissedSplit = true }
            )
            .onPreferenceChange(AppliedCoverCloseKey.self) { splitClose = $0 },
            width: 560,
            height: 320,
            fixedHeight: true
        )
        defer { splitWindow.orderOut(nil) }
        pump(host, rounds: 8)

        let splitTarget = Route("step_three", ["from": "split"])
        engine.calls = []
        try XCTUnwrap(try XCTUnwrap(splitOpens).replace)(splitTarget)
        pump(host, rounds: 8)
        XCTAssertEqual(host.root, originalRoot, "Unwrapped split-navigation inline cover replace must not mutate host.root")
        XCTAssertNotNil(host.screens[splitTarget])
        XCTAssertEqual(engine.calls.filter { $0 == "action step_three from=split open" }.count, 1, "\(engine.calls)")
        XCTAssertEqual(splitClose.placement, .toolbar("Leave"))
        try XCTUnwrap(splitClose.hook).perform()
        XCTAssertTrue(dismissedSplit)

        splitHosting.rootView = AnyView(EmptyView())
        splitHosting.layoutSubtreeIfNeeded()
        pump(host, rounds: 8)
        XCTAssertNil(host.screens[splitTarget])

        // 3. Unwrapped inline bare swift cover: replace on empty path stays scoped inside cover.
        let bareSwiftNode = makeNode("full-screen", text: "Custom", props: ["close": "Exit"], children: [
            makeNode("swift", text: "BareSwiftProbe"),
        ])
        var dismissedBare = false
        var bareClose = AppliedCoverClose(placement: .none, hook: nil)
        let (bareWindow, bareHosting) = hostInWindow(
            InlineCoverHost(
                node: bareSwiftNode,
                route: host.root,
                host: host,
                theme: .system,
                close: "Exit",
                onClose: { dismissedBare = true }
            )
            .onPreferenceChange(AppliedCoverCloseKey.self) { bareClose = $0 },
            width: 420,
            height: 260,
            fixedHeight: true
        )
        defer { bareWindow.orderOut(nil) }
        pump(host, rounds: 8)

        let bareTarget = Route("step_three", ["from": "swift"])
        engine.calls = []
        try XCTUnwrap(try XCTUnwrap(bareSwiftOpens).replace)(bareTarget)
        pump(host, rounds: 8)
        XCTAssertEqual(host.root, originalRoot, "Unwrapped bare swift inline cover replace must not mutate host.root")
        XCTAssertNotNil(host.screens[bareTarget])
        XCTAssertEqual(engine.calls.filter { $0 == "action step_three from=swift open" }.count, 1, "\(engine.calls)")
        XCTAssertEqual(bareClose.placement, .toolbar("Exit"))
        try XCTUnwrap(bareClose.hook).perform()
        XCTAssertTrue(dismissedBare)

        bareHosting.rootView = AnyView(EmptyView())
        bareHosting.layoutSubtreeIfNeeded()
        pump(host, rounds: 8)
        XCTAssertNil(host.screens[bareTarget])
    }

    @MainActor
    func testSheetViewInitialRouteChangeResetsStateEvictsPreviousRoutesWithoutDoubleOpening() throws {
        final class SheetDriver: ObservableObject {
            @Published var route: Route
            init(route: Route) { self.route = route }
        }
        struct DrivenSheet: View {
            @ObservedObject var driver: SheetDriver
            let host: AppHost
            let views: Screens
            var body: some View {
                SheetView(route: driver.route, host: host, site: nil, views: views, theme: .system)
            }
        }

        let engine = PresentationsEngine()
        engine.serve("first", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "First"], [
                Self.jsonNode("swift", text: "FirstProbe"),
            ]),
        ]))
        engine.serve("pushed", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Pushed"], [
                Self.jsonNode("text", text: "Pushed body"),
            ]),
        ]))
        engine.serve("second", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Second"], [
                Self.jsonNode("text", text: "Second body"),
            ]),
        ]))

        var firstOpens: Opens?
        var views = Screens()
        views.register("FirstProbe") { _, _ in OpensCaptureView { firstOpens = $0 } }

        let host = makeHost(engine: engine, views: views)
        let first = Route("first")
        let pushed = Route("pushed")
        let second = Route("second")

        host.sheet = first
        host.settle()

        let driver = SheetDriver(route: first)
        let (window, _) = hostInWindow(
            DrivenSheet(driver: driver, host: host, views: views),
            width: 420,
            height: 280,
            fixedHeight: true
        )
        defer { window.orderOut(nil) }
        pump(host, rounds: 6)

        try XCTUnwrap(try XCTUnwrap(firstOpens).push)(pushed)
        pump(host, rounds: 6)
        XCTAssertNotNil(host.screens[first])
        XCTAssertNotNil(host.screens[pushed])

        // Changing host.sheet and SheetView's initialRoute without tearing down the sheet
        // evicts both `first` and `pushed`, shows `second`, and opens `second` exactly once.
        engine.calls = []
        host.sheet = second
        driver.route = second
        pump(host, rounds: 8)
        XCTAssertNil(host.screens[first], "Previous sheet root must be evicted when initialRoute changes")
        XCTAssertNil(host.screens[pushed], "Previous pushed route must be evicted when initialRoute changes")
        XCTAssertNotNil(host.screens[second])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action second") && $0.hasSuffix("open") }.count, 1, "\(engine.calls)")
    }

    @MainActor
    func testModalPresentationDoesNotLeakParentStateToChildCoverWhileCleaningUpOwnSheet() throws {
        let engine = PresentationsEngine()
        engine.serve("outer", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Outer"], [
                Self.jsonNode("text", text: "Outer"),
            ]),
        ]))
        engine.serve("cover", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Cover"], [
                Self.jsonNode("swift", text: "CoverProbe"),
            ]),
        ]))
        engine.serve("cover_next", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Cover Next"], [
                Self.jsonNode("text", text: "Cover Next"),
            ]),
        ]))
        engine.serve("nested_sheet", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Nested Sheet"], [
                Self.jsonNode("swift", text: "NestedSheetProbe"),
            ]),
        ]))
        engine.serve("nested_pushed", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Nested Pushed"], [
                Self.jsonNode("text", text: "Nested Pushed"),
            ]),
        ]))

        var coverOpens: Opens?
        var nestedSheetOpens: Opens?
        var views = Screens()
        views.register("CoverProbe") { _, _ in OpensCaptureView { coverOpens = $0 } }
        views.register("NestedSheetProbe") { _, _ in OpensCaptureView { nestedSheetOpens = $0 } }

        let host = makeHost(engine: engine, views: views)
        let grandparentRoute = Route("outer", ["level": "grandparent"])
        let outerRoute = Route("outer", ["level": "outer"])
        let coverRoute = Route("cover")
        let coverNextRoute = Route("cover_next")

        let grandparentState = ModalRouteState(root: grandparentRoute, opensRoot: true)
        grandparentState.attach(to: host, parent: nil)
        host.settle()

        var capturedOuterState: ModalRouteState?
        var capturedContentParent: ModalRouteState? = grandparentState
        var didCaptureContentParent = false

        let (coverWindow, _) = hostInWindow(
            ModalPresentation(root: outerRoute, opensRoot: true, host: host, site: host.site, views: host.views, theme: .system) { state, _ in
                VStack {
                    ModalParentCaptureView { parent in
                        capturedOuterState = state
                        capturedContentParent = parent
                        didCaptureContentParent = true
                    }
                    CoverRouteHost(route: coverRoute, host: host, theme: .system)
                }
            }
            .environment(\.modalParentState, grandparentState),
            width: 460,
            height: 300,
            fixedHeight: true
        )
        defer { coverWindow.orderOut(nil) }
        pump(host, rounds: 8)

        XCTAssertTrue(didCaptureContentParent)
        XCTAssertNil(capturedContentParent, "ModalPresentation content must receive nil modalParentState so independent covers do not attach to outer or ancestor modal state")
        let outerState = try XCTUnwrap(capturedOuterState)
        let activeCoverOpens = try XCTUnwrap(coverOpens)
        XCTAssertNotNil(host.screens[outerRoute])
        XCTAssertNotNil(host.screens[coverRoute])

        // Simulate iOS firing onDisappear on the presenting modal when a fullScreenCover takes over.
        outerState.leave(from: host)
        pump(host, rounds: 6)
        XCTAssertNil(host.screens[outerRoute])
        XCTAssertNotNil(host.screens[coverRoute], "Child cover presented from inside a modal must not be evicted when the outer modal leaves")

        // Verify the cover's ModalRouteState remained attached and can still replace its route.
        engine.calls = []
        try XCTUnwrap(activeCoverOpens.replace)(coverNextRoute)
        pump(host, rounds: 8)
        XCTAssertNil(host.screens[coverRoute])
        XCTAssertNotNil(host.screens[coverNextRoute], "Child cover must remain attached after outer modal leaves")
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action cover_next") && $0.hasSuffix("open") }.count, 1, "\(engine.calls)")

        // Leaving the grandparent modal must also not evict the independent child cover.
        grandparentState.leave(from: host)
        pump(host, rounds: 6)
        XCTAssertNil(host.screens[grandparentRoute])
        XCTAssertNotNil(host.screens[coverNextRoute])

        // Conversely, an own `.sheet` child that explicitly receives `.environment(\.modalParentState, parentState)`
        // IS still cleaned up (including its pushed routes) when its parent modal leaves.
        let parentRoute = Route("outer", ["level": "parent"])
        let nestedSheetRoute = Route("nested_sheet")
        let nestedPushedRoute = Route("nested_pushed")
        var capturedParentState: ModalRouteState?

        let (parentWindow, _) = hostInWindow(
            ModalPresentation(root: parentRoute, opensRoot: true, host: host, site: host.site, views: host.views, theme: .system) { state, _ in
                Color.clear
                    .frame(width: 10, height: 10)
                    .onAppear { capturedParentState = state }
            },
            width: 300,
            height: 200,
            fixedHeight: true
        )
        defer { parentWindow.orderOut(nil) }
        pump(host, rounds: 6)

        let parentState = try XCTUnwrap(capturedParentState)
        let (nestedWindow, _) = hostInWindow(
            SheetView(route: nestedSheetRoute, host: host, site: host.site, views: host.views, theme: .system)
                .environment(\.modalParentState, parentState),
            width: 400,
            height: 260,
            fixedHeight: true
        )
        defer { nestedWindow.orderOut(nil) }
        pump(host, rounds: 8)

        try XCTUnwrap(try XCTUnwrap(nestedSheetOpens).push)(nestedPushedRoute)
        pump(host, rounds: 6)
        XCTAssertNotNil(host.screens[parentRoute])
        XCTAssertNotNil(host.screens[nestedSheetRoute])
        XCTAssertNotNil(host.screens[nestedPushedRoute])

        parentState.leave(from: host)
        pump(host, rounds: 6)
        XCTAssertNil(host.screens[parentRoute])
        XCTAssertNil(host.screens[nestedSheetRoute], "Own .sheet child must be evicted when its parent modal leaves")
        XCTAssertNil(host.screens[nestedPushedRoute], "Pushed routes inside own .sheet child must be evicted when its parent modal leaves")
    }

    @MainActor
    func testSplitNavigationDetailReplaceCallsCoalescedTellReplaced() async throws {
        let gate = ReplaceAnnouncementGate()
        defer { gate.reset() }
        gate.install()

        let engine = PresentationsEngine()
        let sidebar = Self.jsonNode("split-sidebar", [Self.jsonNode("text", text: "Sidebar")])
        let detail = Self.jsonNode("split-detail", [Self.jsonNode("swift", text: "DetailOpensProbe")])
        let split = Self.jsonNode("split-navigation", props: ["visibility": "all"], [sidebar, detail])
        engine.serve("home", json: Self.jsonNode("screen", [split]))

        var capturedOpens: Opens?
        var opensWaiter: CheckedContinuation<Opens, Never>?
        var views = Screens()
        views.register("DetailOpensProbe") { _, _ in
            OpensCaptureView { opens in
                capturedOpens = opens
                if let waiter = opensWaiter {
                    opensWaiter = nil
                    waiter.resume(returning: opens)
                }
            }
        }

        let host = makeHost(engine: engine, views: views, root: Route("home"))
        await drainHost(host)
        XCTAssertNotNil(host.screens[host.root])
        let (window, hosting) = hostInWindow(AppView(host: host), width: 640, height: 420, fixedHeight: true)
        defer { tearDownHostedWindow(window, hosting: hosting) }
        let opens: Opens = if let existing = capturedOpens {
            existing
        } else {
            await withCheckedContinuation { continuation in
                opensWaiter = continuation
            }
        }

        try XCTUnwrap(opens.push)(Route("thread", ["id": "1"]))
        await drainHost(host)
        XCTAssertNotNil(host.screens[Route("thread", ["id": "1"])])

        // Back-to-back detail replacements coalesce into one announcement.
        let replace = try XCTUnwrap(opens.replace)
        replace(Route("thread", ["id": "2"]))
        await gate.waitUntilParked(count: 1)
        replace(Route("thread", ["id": "3"]))
        await gate.waitUntilParked(count: 2)
        XCTAssertEqual(gate.cancelledCount, 1)
        XCTAssertEqual(gate.announcedCount, 0)
        await gate.releaseAndAwaitAnnouncement(target: 1)
        await gate.drainMainActor()
        XCTAssertEqual(gate.announcedCount, 1, "SplitNavigation columnOpens.replace must announce and coalesce rapid replacements")

        // Replacing with the same route is a no-op and does not announce.
        let waitsBeforeSameRoute = gate.waitCalls
        replace(Route("thread", ["id": "3"]))
        await gate.drainMainActor()
        XCTAssertEqual(gate.waitCalls, waitsBeforeSameRoute, "SplitNavigation same-route replace must not schedule tellReplaced")
        XCTAssertEqual(gate.announcedCount, 1, "SplitNavigation same-route replace must not announce")
    }

    @MainActor
    func testSplitNavigationOpensDoesNotRetainHostAcrossTeardown() async throws {
        let gate = ReplaceAnnouncementGate()
        defer { gate.reset() }
        gate.install()

        weak var weakHost: AppHost?
        var retainedOpens: Opens?
        let blockEntered = DispatchSemaphore(value: 0)
        let releaseBlock = DispatchSemaphore(value: 0)
        defer { releaseBlock.signal() }

        do {
            let engine = PresentationsEngine()
            let sidebar = Self.jsonNode("split-sidebar", [Self.jsonNode("text", text: "Sidebar")])
            let detail = Self.jsonNode("split-detail", [Self.jsonNode("swift", text: "SplitRetainProbe")])
            let split = Self.jsonNode("split-navigation", props: ["visibility": "all"], [sidebar, detail])
            engine.serve("home", json: Self.jsonNode("screen", [split]))

            var opensWaiter: CheckedContinuation<Opens, Never>?
            var views = Screens()
            views.register("SplitRetainProbe") { _, _ in
                OpensCaptureView { opens in
                    retainedOpens = opens
                    if let waiter = opensWaiter {
                        opensWaiter = nil
                        waiter.resume(returning: opens)
                    }
                }
            }

            let host = makeHost(engine: engine, views: views, root: Route("home"))
            await drainHost(host)
            weakHost = host
            let (window, hosting) = hostInWindow(AppView(host: host), width: 640, height: 420, fixedHeight: true)
            let opens: Opens = if let existing = retainedOpens {
                existing
            } else {
                await withCheckedContinuation { continuation in
                    opensWaiter = continuation
                }
            }
            retainedOpens = opens

            // Push a detail route before teardown so detailPath is non-empty when detached.
            opens.push?(Route("thread", ["id": "1"]))
            flushMainRunLoop()
            await drainHost(host)
            XCTAssertEqual(opens.canReplace?(), true, "live SplitNavigation with pushed detail route must allow replace")

            // Tear down the hosted view and drain SplitTokens.clear(from: host) engine work
            // before blocking EngineThread for the pending ready() cycle check.
            tearDownHostedWindow(window, hosting: hosting)
            flushMainRunLoop()
            await drainHost(host)

            let replace = try XCTUnwrap(opens.replace)
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)
            host.ready(Route("split_retain_target"), patience: 10) {
                replace(Route("thread", ["id": "99"]))
            }
        }

        flushMainRunLoop()
        await gate.drainMainActor()

        XCTAssertNil(weakHost, "SplitNavigation columnOpens closures must not retain AppHost")

        let opens = try XCTUnwrap(retainedOpens)
        XCTAssertEqual(opens.canReplace?(), false, "deallocated SplitNavigation must report canReplace == false even with detached detailPath")
        opens.push?(Route("thread", ["id": "2"]))
        opens.replace?(Route("thread", ["id": "100"]))
        await gate.drainMainActor()
        XCTAssertEqual(gate.waitCalls, 0, "deallocated SplitNavigation replace with detached detailPath must be a silent no-op")
    }

    @MainActor
    func testAppViewSheetHolderEvictsPushedAndNestedGuestsOnProgrammaticDismissal() throws {
        let engine = PresentationsEngine()
        engine.serve("home", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Home"], [
                Self.jsonNode("text", text: "Home body"),
            ]),
        ]))
        engine.serve("sheet_one", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Sheet One"], [
                Self.jsonNode("swift", text: "SheetOneProbe"),
            ]),
        ]))
        engine.serve("sheet_pushed", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Sheet Pushed"], [
                Self.jsonNode("text", text: "Pushed body"),
            ]),
        ]))
        engine.serve("nested_sheet", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Nested Sheet"], [
                Self.jsonNode("swift", text: "NestedSheetProbe"),
            ]),
        ]))
        engine.serve("nested_pushed", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Nested Pushed"], [
                Self.jsonNode("text", text: "Nested pushed body"),
            ]),
        ]))
        engine.serve("sheet_two", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Sheet Two"], [
                Self.jsonNode("swift", text: "SheetTwoProbe"),
            ]),
        ]))
        engine.serve("sheet_two_pushed", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Sheet Two Pushed"], [
                Self.jsonNode("text", text: "Sheet two pushed body"),
            ]),
        ]))
        engine.serve("sheet_three", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Sheet Three"], [
                Self.jsonNode("swift", text: "SheetThreeProbe"),
            ]),
        ]))
        engine.serve("sheet_three_pushed", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Sheet Three Pushed"], [
                Self.jsonNode("text", text: "Sheet three pushed body"),
            ]),
        ]))
        engine.serve("dest", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Dest"], [
                Self.jsonNode("text", text: "Dest body"),
            ]),
        ]))

        var sheetOneOpens: Opens?
        var nestedSheetOpens: Opens?
        var sheetTwoOpens: Opens?
        var sheetThreeOpens: Opens?
        var views = Screens()
        views.register("SheetOneProbe") { _, _ in OpensCaptureView { sheetOneOpens = $0 } }
        views.register("NestedSheetProbe") { _, _ in OpensCaptureView { nestedSheetOpens = $0 } }
        views.register("SheetTwoProbe") { _, _ in OpensCaptureView { sheetTwoOpens = $0 } }
        views.register("SheetThreeProbe") { _, _ in OpensCaptureView { sheetThreeOpens = $0 } }

        let host = makeHost(engine: engine, views: views)
        let (window, hosting) = hostInWindow(AppView(host: host), width: 520, height: 360, fixedHeight: true)
        defer { tearDownHostedWindow(window, hosting: hosting) }
        pump(host, rounds: 6)

        let sheetOne = Route("sheet_one")
        let sheetPushed = Route("sheet_pushed")
        let nestedSheet = Route("nested_sheet")
        let nestedPushed = Route("nested_pushed")
        let sheetTwo = Route("sheet_two")
        let sheetTwoPushed = Route("sheet_two_pushed")
        let sheetThree = Route("sheet_three")
        let sheetThreePushed = Route("sheet_three_pushed")
        let dest = Route("dest")

        host.sheet = sheetOne
        pump(host, rounds: 8)
        XCTAssertNotNil(host.screens[sheetOne])
        let firstOpens = try XCTUnwrap(sheetOneOpens, "AppView sheet must mount SheetView and expose Opens")

        try XCTUnwrap(firstOpens.push)(sheetPushed)
        try XCTUnwrap(firstOpens.sheet)(nestedSheet)
        pump(host, rounds: 8)
        XCTAssertNotNil(host.screens[sheetPushed])
        XCTAssertNotNil(host.screens[nestedSheet])

        if let nestedOpens = nestedSheetOpens {
            try XCTUnwrap(nestedOpens.push)(nestedPushed)
            pump(host, rounds: 6)
            XCTAssertNotNil(host.screens[nestedPushed])
        }

        // Programmatic dismissal (host.sheet = nil) must synchronously evict sheet root,
        // pushed routes, and nested sheets via sheetHolder without waiting for onDisappear.
        host.sheet = nil
        pump(host, rounds: 6)
        XCTAssertTrue(host.guests.isEmpty, "AppView programmatic sheet dismissal must clear all modal guests: \(host.guests)")
        XCTAssertNil(host.screens[sheetOne], "Dismissed AppView sheet root must be evicted")
        XCTAssertNil(host.screens[sheetPushed], "Dismissed AppView sheet pushed route must be evicted")
        XCTAssertNil(host.screens[nestedSheet], "Dismissed AppView nested sheet must be evicted")
        XCTAssertNil(host.screens[nestedPushed], "Dismissed AppView nested sheet pushed route must be evicted")

        // Re-presenting a sheet after programmatic dismissal mounts a fresh attached ModalRouteState
        // (via sheetHolder.overSession), swapping A -> B evicts A's pushed routes and opens B once,
        // and host.go(to:) evicts B and B's pushed routes.
        host.sheet = sheetTwo
        pump(host, rounds: 8)
        try XCTUnwrap(try XCTUnwrap(sheetTwoOpens).push)(sheetTwoPushed)
        pump(host, rounds: 6)
        XCTAssertNotNil(host.screens[sheetTwoPushed])

        engine.calls = []
        host.sheet = sheetThree
        pump(host, rounds: 8)
        XCTAssertNil(host.screens[sheetTwo], "Swapping AppView sheet A -> B must evict A")
        XCTAssertNil(host.screens[sheetTwoPushed], "Swapping AppView sheet A -> B must evict A's pushed route")
        XCTAssertNotNil(host.screens[sheetThree])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action sheet_three") && $0.hasSuffix("open") }.count, 1, "\(engine.calls)")

        try XCTUnwrap(try XCTUnwrap(sheetThreeOpens).push)(sheetThreePushed)
        pump(host, rounds: 6)
        XCTAssertNotNil(host.screens[sheetThreePushed])

        host.go(to: dest)
        pump(host, rounds: 6)
        XCTAssertNil(host.sheet)
        XCTAssertTrue(host.guests.isEmpty, "host.go(to:) must clear AppView sheet modal guests: \(host.guests)")
        XCTAssertNil(host.screens[sheetThree])
        XCTAssertNil(host.screens[sheetThreePushed])
        XCTAssertNotNil(host.screens[dest])
    }

    @MainActor
    func testFullScreenCoverViewHolderEvictsGuestsOnDismissalWhileStayingIsolatedFromOuterModal() throws {
        let engine = PresentationsEngine()
        engine.serve("outer", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Outer"], [
                Self.jsonNode("text", text: "Outer body"),
            ]),
        ]))
        engine.serve("cover_one", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Cover One"], [
                Self.jsonNode("swift", text: "CoverOneProbe"),
            ]),
        ]))
        engine.serve("cover_pushed", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Cover Pushed"], [
                Self.jsonNode("text", text: "Cover pushed body"),
            ]),
        ]))
        engine.serve("cover_nested", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Cover Nested"], [
                Self.jsonNode("swift", text: "CoverNestedProbe"),
            ]),
        ]))
        engine.serve("cover_nested_pushed", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Cover Nested Pushed"], [
                Self.jsonNode("text", text: "Cover nested pushed body"),
            ]),
        ]))
        engine.serve("inline_replaced", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Inline Replaced"], [
                Self.jsonNode("swift", text: "InlineReplacedProbe"),
            ]),
        ]))
        engine.serve("inline_pushed", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Inline Pushed"], [
                Self.jsonNode("text", text: "Inline pushed body"),
            ]),
        ]))

        var coverOneOpens: Opens?
        var coverNestedOpens: Opens?
        var inlineInitialOpens: Opens?
        var inlineReplacedOpens: Opens?
        var views = Screens()
        views.register("CoverOneProbe") { _, _ in OpensCaptureView { coverOneOpens = $0 } }
        views.register("CoverNestedProbe") { _, _ in OpensCaptureView { coverNestedOpens = $0 } }
        views.register("InlineInitialProbe") { _, _ in OpensCaptureView { inlineInitialOpens = $0 } }
        views.register("InlineReplacedProbe") { _, _ in OpensCaptureView { inlineReplacedOpens = $0 } }

        let host = makeHost(engine: engine, views: views)
        host.locals.of(host.root).declare("show_linked false")
        host.locals.of(host.root).declare("show_inline false")

        let grandparentRoute = Route("outer", ["level": "grandparent"])
        let outerRoute = Route("outer", ["level": "outer"])
        let coverOne = Route("cover_one")
        let coverPushed = Route("cover_pushed")
        let coverNested = Route("cover_nested")
        let coverNestedPushed = Route("cover_nested_pushed")

        let grandparentState = ModalRouteState(root: grandparentRoute, opensRoot: true)
        grandparentState.attach(to: host, parent: nil)
        host.settle()

        let linkedCoverNode = makeNode("full-screen", text: "Open Cover", props: ["link": "cover_one", "presented": "show_linked", "close": "Done"])
        var capturedOuterState: ModalRouteState?
        let (linkedWindow, linkedHosting) = hostInWindow(
            ModalPresentation(root: outerRoute, opensRoot: true, host: host, site: host.site, views: host.views, theme: .system) { state, _ in
                VStack {
                    Color.clear
                        .frame(width: 10, height: 10)
                        .onAppear { capturedOuterState = state }
                    FullScreenCoverView(node: linkedCoverNode, route: host.root, host: host)
                }
            }
            .environment(\.modalParentState, grandparentState),
            width: 500,
            height: 320,
            fixedHeight: true
        )
        defer { tearDownHostedWindow(linkedWindow, hosting: linkedHosting) }
        pump(host, rounds: 8)

        let outerState = try XCTUnwrap(capturedOuterState)
        XCTAssertNotNil(host.screens[grandparentRoute])
        XCTAssertNotNil(host.screens[outerRoute])

        // Present linked cover via local state, push a route, and open a nested sheet inside it.
        host.write("true", to: "show_linked", on: host.root, moving: false)
        pump(host, rounds: 8)
        XCTAssertNotNil(host.screens[coverOne])
        let activeCoverOpens = try XCTUnwrap(coverOneOpens)

        try XCTUnwrap(activeCoverOpens.push)(coverPushed)
        try XCTUnwrap(activeCoverOpens.sheet)(coverNested)
        pump(host, rounds: 8)
        XCTAssertNotNil(host.screens[coverPushed])
        XCTAssertNotNil(host.screens[coverNested])
        if let nestedOpens = coverNestedOpens {
            try XCTUnwrap(nestedOpens.push)(coverNestedPushed)
            pump(host, rounds: 6)
            XCTAssertNotNil(host.screens[coverNestedPushed])
        }

        // CRITICAL INVARIANT: outer and grandparent modal leave() must NOT evict the independent FullScreenCoverView.
        outerState.leave(from: host)
        grandparentState.leave(from: host)
        pump(host, rounds: 6)
        XCTAssertNil(host.screens[outerRoute])
        XCTAssertNil(host.screens[grandparentRoute])
        XCTAssertNotNil(host.screens[coverOne], "Outer modal leave must not evict independent FullScreenCoverView root")
        XCTAssertNotNil(host.screens[coverPushed], "Outer modal leave must not evict independent FullScreenCoverView pushed route")
        XCTAssertNotNil(host.screens[coverNested], "Outer modal leave must not evict independent FullScreenCoverView nested sheet")

        // Dismissing FullScreenCoverView via local state must evict all cover guests synchronously.
        host.write("false", to: "show_linked", on: host.root, moving: false)
        pump(host, rounds: 6)
        XCTAssertEqual(host.local("show_linked", on: host.root), "false")
        XCTAssertTrue(host.guests.isEmpty, "Dismissing linked FullScreenCoverView must clear all cover guests: \(host.guests)")
        XCTAssertNil(host.screens[coverOne])
        XCTAssertNil(host.screens[coverPushed])
        XCTAssertNil(host.screens[coverNested])
        XCTAssertNil(host.screens[coverNestedPushed])

        // Inline FullScreenCoverView: replace root, push route, open nested sheet, then dismiss.
        let inlineReplaced = Route("inline_replaced")
        let inlinePushed = Route("inline_pushed")
        let inlineCoverNode = makeNode("full-screen", text: "Open Inline", props: ["presented": "show_inline", "close": "Close"], children: [
            makeNode("swift", text: "InlineInitialProbe"),
        ])
        let (inlineWindow, inlineHosting) = hostInWindow(
            FullScreenCoverView(node: inlineCoverNode, route: host.root, host: host),
            width: 500,
            height: 320,
            fixedHeight: true
        )
        defer { tearDownHostedWindow(inlineWindow, hosting: inlineHosting) }
        pump(host, rounds: 6)

        host.write("true", to: "show_inline", on: host.root, moving: false)
        pump(host, rounds: 8)
        let firstInlineOpens = try XCTUnwrap(inlineInitialOpens)
        try XCTUnwrap(firstInlineOpens.replace)(inlineReplaced)
        pump(host, rounds: 8)
        XCTAssertNotNil(host.screens[inlineReplaced])
        let replacedInlineOpens = try XCTUnwrap(inlineReplacedOpens)
        try XCTUnwrap(replacedInlineOpens.push)(inlinePushed)
        try XCTUnwrap(replacedInlineOpens.sheet)(coverNested)
        pump(host, rounds: 8)
        XCTAssertNotNil(host.screens[inlinePushed])
        XCTAssertNotNil(host.screens[coverNested])

        host.write("false", to: "show_inline", on: host.root, moving: false)
        pump(host, rounds: 6)
        XCTAssertEqual(host.local("show_inline", on: host.root), "false")
        XCTAssertTrue(host.guests.isEmpty, "Dismissing inline FullScreenCoverView must clear all inline cover guests: \(host.guests)")
        XCTAssertNil(host.screens[inlineReplaced])
        XCTAssertNil(host.screens[inlinePushed])
        XCTAssertNil(host.screens[coverNested])
    }
    #endif

    @MainActor
    func testModalRouteStateDismissOverIdempotenceDeepChainAndParentReattach() {
        let engine = FakeEngine()
        let host = makeHost(engine: engine)
        let holder = ModalRouteState()

        let root1 = Route("compose", ["level": "1"])
        let pushed1 = Route("detail", ["level": "1"])
        let root2 = Route("compose", ["level": "2"])
        let pushed2 = Route("detail", ["level": "2"])
        let root3 = Route("compose", ["level": "3"])
        let pushed3 = Route("detail", ["level": "3"])

        let level1 = ModalRouteState(root: root1)
        level1.attach(to: host, parent: holder)
        level1.push(pushed1)
        level1.presentSheet(root2, on: host)
        level1.update(on: host)

        let level2 = ModalRouteState(root: root2)
        level2.attach(to: host, parent: level1)
        level2.push(pushed2)
        level2.presentSheet(root3, on: host)
        level2.update(on: host)

        let level3 = ModalRouteState(root: root3)
        level3.attach(to: host, parent: level2)
        level3.push(pushed3)
        level3.update(on: host)
        host.settle()

        for route in [root1, pushed1, root2, pushed2, root3, pushed3] {
            XCTAssertNotNil(host.screens[route], "Expected \(route) to be active before dismissOver")
        }

        // Single dismissOver on an unattached holder recursively clears the whole 3-level chain.
        engine.calls = []
        holder.dismissOver(on: host)
        host.settle()
        XCTAssertTrue(host.guests.isEmpty, "dismissOver must clear all nested guest entries: \(host.guests)")
        for route in [root1, pushed1, root2, pushed2, root3, pushed3] {
            XCTAssertNil(host.screens[route], "dismissOver must evict \(route)")
        }
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [])

        // Repeated dismissOver calls are idempotent no-ops.
        engine.calls = []
        holder.dismissOver(on: host)
        holder.dismissOver(on: host)
        host.settle()
        XCTAssertTrue(host.guests.isEmpty)
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [])

        // Multiple child modals attached to the same holder (e.g. overlapping sheet transitions
        // before onDisappear fires) are all tracked and evicted together by dismissOver without
        // prematurely evicting an active sibling or clobbering the replacement on late leave().
        let firstModal = ModalRouteState(root: root1)
        firstModal.attach(to: host, parent: holder)
        firstModal.push(pushed1)
        firstModal.update(on: host)
        host.settle()
        XCTAssertNotNil(host.screens[root1])
        XCTAssertNotNil(host.screens[pushed1])

        let secondModal = ModalRouteState(root: root2)
        secondModal.attach(to: host, parent: holder)
        host.settle()
        XCTAssertNotNil(host.screens[root1])
        XCTAssertNotNil(host.screens[pushed1])
        XCTAssertNotNil(host.screens[root2])

        // Late onDisappear from firstModal evicts only firstModal and does not disturb secondModal.
        firstModal.leave(from: host)
        host.settle()
        XCTAssertNil(host.screens[root1])
        XCTAssertNil(host.screens[pushed1])
        XCTAssertNotNil(host.screens[root2], "Late leave() from earlier modal must not evict sibling modal")

        // When both remain attached when dismissOver runs, both are evicted cleanly.
        let thirdModal = ModalRouteState(root: root3)
        thirdModal.attach(to: host, parent: holder)
        thirdModal.push(pushed3)
        thirdModal.update(on: host)
        host.settle()
        XCTAssertNotNil(host.screens[root2])
        XCTAssertNotNil(host.screens[root3])
        XCTAssertNotNil(host.screens[pushed3])

        holder.dismissOver(on: host)
        host.settle()
        XCTAssertNil(host.screens[root2])
        XCTAssertNil(host.screens[root3])
        XCTAssertNil(host.screens[pushed3])
        XCTAssertTrue(host.guests.isEmpty)

        // When a child modal already detached via leave(from:) before the unattached
        // sheet holder's dismissOver(on:) runs (e.g. onDisappear racing ahead of
        // binding dismissal), overSession still advances so rapid re-presentation
        // gets a fresh ModalPresentation identity instead of reusing stale path/root.
        let earlyLeavingChild = ModalRouteState(root: root1)
        earlyLeavingChild.attach(to: host, parent: holder)
        earlyLeavingChild.push(pushed1)
        earlyLeavingChild.update(on: host)
        host.settle()
        earlyLeavingChild.leave(from: host)
        host.settle()
        let sessionBeforeDismiss = holder.overSession
        holder.dismissOver(on: host)
        XCTAssertNotEqual(
            holder.overSession,
            sessionBeforeDismiss,
            "Unattached holder.dismissOver must advance overSession even after child.leave(from:)"
        )
    }

    @MainActor
    func testModalRouteStateReplaceAnnouncesOnlyWhenAttachedAndCoalescesRapidReplacements() async {
        let gate = ReplaceAnnouncementGate()
        defer { gate.reset() }
        gate.install()

        let engine = FakeEngine()
        let host = makeHost(engine: engine)
        let first = Route("compose", ["id": "1"])
        let second = Route("compose", ["id": "2"])
        let third = Route("compose", ["id": "3"])

        // Detached modal replace must not post VoiceOver announcements.
        let state = ModalRouteState(root: first, opensRoot: true)
        state.replace(with: second, on: host)
        await gate.drainMainActor()
        XCTAssertEqual(gate.waitCalls, 0, "detached ModalRouteState.replace must not schedule tellReplaced")
        XCTAssertEqual(gate.announcedCount, 0, "detached ModalRouteState.replace must not announce")

        // Attached modal back-to-back replacements coalesce to one announcement.
        state.attach(to: host, parent: nil)
        host.settle()
        state.replace(with: first, on: host)
        await gate.waitUntilParked(count: 1)
        state.replace(with: third, on: host)
        await gate.waitUntilParked(count: 2)
        XCTAssertEqual(gate.cancelledCount, 1)
        XCTAssertEqual(gate.announcedCount, 0)
        await gate.releaseAndAwaitAnnouncement(target: 1)
        await gate.drainMainActor()
        XCTAssertEqual(gate.announcedCount, 1, "rapid attached ModalRouteState replacements must coalesce into one announcement")

        // Same-route replace is a no-op and does not announce.
        let waitsBeforeSameRoute = gate.waitCalls
        state.replace(with: third, on: host)
        await gate.drainMainActor()
        XCTAssertEqual(gate.waitCalls, waitsBeforeSameRoute, "ModalRouteState same-route replace must not schedule tellReplaced")
        XCTAssertEqual(gate.announcedCount, 1, "ModalRouteState same-route replace must not announce")
    }
}
