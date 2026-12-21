import Combine
import SwiftUI
#if os(iOS)
import UIKit
#endif
import XCTest
@testable import InstantRecordNative

final class SheetViewTests: XCTestCase {
    private final class DetentsSheetEngine: Engine {
        private let base = FakeEngine()
        var screensJSON: [String: String?] = [
            "options": #"{"kind":"screen","id":"","text":"options","action":"","params":{},"args":{},"props":{},"children":[{"kind":"navigation","id":"","text":"","action":"","params":{},"args":{},"props":{"title":"Options","with":"detents medium large"},"children":[{"kind":"text","id":"","text":"Pick one","action":"","params":{},"args":{},"props":{},"children":[]}]}]}"#,
        ]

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
            if entry == "render" {
                for (name, json) in screensJSON where input.contains("\"screen\":\"\(name)\"") {
                    return json
                }
            }
            return base.call(entry, input)
        }
    }

    private static func sheetScreenJSON(detents: String?, withProbe: Bool = true) -> String {
        let textProps = detents.map { #"{"with":"\#($0)"}"# } ?? "{}"
        let probeChild = withProbe
            ? #",{"kind":"swift","id":"","text":"ProbeView","action":"","params":{},"args":{},"props":{},"children":[]}"#
            : ""
        return #"{"kind":"screen","id":"","text":"options","action":"","params":{},"args":{},"props":{},"children":[{"kind":"navigation","id":"","text":"","action":"","params":{},"args":{},"props":{"title":"Options"},"children":[{"kind":"text","id":"","text":"Pick one","action":"","params":{},"args":{},"props":\#(textProps),"children":[]}\#(probeChild)]}]}"#
    }

    @MainActor
    private final class SheetChildProbeToken: ObservableObject {
        static var initCount = 0
        init() { Self.initCount += 1 }
    }

    @MainActor
    private final class SheetChildProbeRecorder {
        var lastToken: SheetChildProbeToken?
        var lastCounter: Int?
        var increment: (() -> Void)?
    }

    private struct SheetChildProbeView: View {
        let recorder: SheetChildProbeRecorder
        @StateObject private var token = SheetChildProbeToken()
        @State private var counter = 0

        var body: some View {
            recorder.lastToken = token
            recorder.lastCounter = counter
            recorder.increment = { counter += 1 }
            return Text("Probe \(counter)")
        }
    }

    @MainActor
    func testSheetViewDetentsExtractionHandlesScreenNavigationNestedEmptyInvalidAndFallbackCases() async {
        XCTAssertEqual(SheetView.detents(for: nil), [])
        XCTAssertEqual(SheetView.detents(for: makeNode("screen")), [])
        XCTAssertEqual(
            SheetView.detents(for: makeNode("screen", props: ["with": "padding 12\ncolor tint"])),
            []
        )
        for bad in ["", "   ", "detents", "detents   ", "detents 0 -0.5 nan inf -inf small unknown"] {
            XCTAssertEqual(
                SheetView.detents(for: makeNode("screen", props: ["with": bad])),
                [],
                "Expected empty detents for '\(bad)'"
            )
        }

        let screenLevel = makeNode(
            "screen",
            props: ["with": "padding 8\ndetents medium 0.4 300 bad 0\nbackground surface"],
            children: [
                makeNode("navigation", props: ["with": "detents large"]),
            ]
        )
        XCTAssertEqual(
            SheetView.detents(for: screenLevel),
            [.medium, .fraction(0.4), .height(300)],
            "Screen-level detents should take precedence over navigation-level detents"
        )

        let lastValidWins = makeNode(
            "screen",
            props: ["with": "detents medium\ndetents 0.5 large\ndetents invalid 0 -1"]
        )
        XCTAssertEqual(SheetView.detents(for: lastValidWins), [.fraction(0.5), .large])

        let navWrapped = makeNode("screen", children: [
            makeNode("navigation", props: ["title": "Options", "with": "detents medium large"], children: [
                makeNode("stack", props: ["with": "detents 240"], children: [
                    makeNode("text", text: "Pick one"),
                ]),
            ]),
        ])
        XCTAssertEqual(SheetView.detents(for: navWrapped), [.medium, .large])

        let nestedChild = makeNode("screen", children: [
            makeNode("navigation", props: ["title": "Details"], children: [
                makeNode("stack", children: [
                    makeNode("list", props: ["with": "detents 0.35 1"], children: [
                        makeNode("text", text: "Item"),
                    ]),
                ]),
            ]),
        ])
        XCTAssertEqual(SheetView.detents(for: nestedChild), [.fraction(0.35), .fraction(1)])

        let invalidOuterFallback = makeNode(
            "screen",
            props: ["with": "detents invalid 0 -2"],
            children: [
                makeNode("navigation", props: ["with": "detents nan"], children: [
                    makeNode("stack", props: ["with": "detents 280 large"]),
                ]),
            ]
        )
        XCTAssertEqual(SheetView.detents(for: invalidOuterFallback), [.height(280), .large])

        let branchingBFS = makeNode("screen", children: [
            makeNode("stack", children: [
                makeNode("text", text: "Deep", props: ["with": "detents 200"]),
            ]),
            makeNode("stack", props: ["with": "detents medium"], children: [
                makeNode("text", text: "Shallow"),
            ]),
        ])
        XCTAssertEqual(SheetView.detents(for: branchingBFS), [.medium])

        let detached = await Task.detached {
            SheetView.detents(for: navWrapped)
        }.value
        XCTAssertEqual(detached, [.medium, .large])

        let cache = SheetView.DetentCache()
        var changeCount = 0
        let cancellable = cache.objectWillChange.sink { changeCount += 1 }
        defer { cancellable.cancel() }

        let routeA = Route("options")
        let routeB = Route("other")
        let largeScreen = makeNode("screen", props: ["with": "detents large"])
        let sameDetentsScreen = makeNode("screen", text: "updated", children: [
            makeNode("navigation", props: ["title": "Options v2", "with": "detents medium large"]),
        ])
        XCTAssertEqual(cache.resolve(route: routeA, screen: nil), [])
        XCTAssertEqual(changeCount, 0)
        // resolve() is read-only and must not populate cache state or fire objectWillChange.
        XCTAssertEqual(cache.resolve(route: routeA, screen: navWrapped), [.medium, .large])
        XCTAssertEqual(changeCount, 0)
        XCTAssertTrue(cache.update(route: routeA, screen: navWrapped))
        XCTAssertEqual(changeCount, 1)
        XCTAssertFalse(cache.update(route: routeA, screen: navWrapped))
        XCTAssertEqual(changeCount, 1)
        XCTAssertFalse(cache.update(route: routeA, screen: sameDetentsScreen))
        XCTAssertEqual(changeCount, 1)
        // A nil screen always resolves to empty detents without mutating cache.
        XCTAssertEqual(cache.resolve(route: routeA, screen: nil), [])
        XCTAssertEqual(cache.resolve(route: routeB, screen: nil), [])
        XCTAssertEqual(changeCount, 1)
        XCTAssertTrue(cache.update(route: routeA, screen: largeScreen))
        XCTAssertEqual(changeCount, 2)
        XCTAssertEqual(cache.resolve(route: routeA, screen: largeScreen), [.large])
        XCTAssertEqual(cache.resolve(route: routeB, screen: navWrapped), [.medium, .large])
        XCTAssertTrue(cache.update(route: routeB, screen: makeNode("screen")))
        XCTAssertEqual(changeCount, 3)
        XCTAssertEqual(cache.resolve(route: routeB, screen: nil), [])
        // Updating with nil when already empty is a no-op; updating with nil when non-empty clears and notifies.
        XCTAssertFalse(cache.update(route: routeB, screen: nil))
        XCTAssertEqual(changeCount, 3)
        XCTAssertTrue(cache.update(route: routeA, screen: navWrapped))
        XCTAssertEqual(changeCount, 4)
        XCTAssertTrue(cache.update(route: routeA, screen: nil))
        XCTAssertEqual(changeCount, 5)
        XCTAssertFalse(cache.update(route: routeA, screen: nil))
        XCTAssertEqual(changeCount, 5)
        // Switching route with nil screen clears previously cached route's detents and notifies.
        XCTAssertTrue(cache.update(route: routeA, screen: largeScreen))
        XCTAssertEqual(changeCount, 6)
        XCTAssertTrue(cache.update(route: routeB, screen: nil))
        XCTAssertEqual(changeCount, 7)
        // Switching route to a screen with identical detents updates cached route without spurious objectWillChange.
        XCTAssertTrue(cache.update(route: routeA, screen: navWrapped))
        XCTAssertEqual(changeCount, 8)
        XCTAssertFalse(cache.update(route: routeB, screen: sameDetentsScreen))
        XCTAssertEqual(changeCount, 8)
        XCTAssertTrue(cache.update(route: routeB, screen: nil))
        XCTAssertEqual(changeCount, 9)
    }

    #if os(macOS)
    @MainActor
    func testSheetViewRendersRubyScreenWithDetentsAndReportsAppliedDetents() {
        let engine = DetentsSheetEngine()
        let host = makeHost(engine: engine)
        host.start()
        host.settle()

        let sheetRoute = Route("options")
        host.sheet = sheetRoute
        host.settle()
        XCTAssertNotNil(host.screens[sheetRoute])
        XCTAssertEqual(SheetView.detents(for: host.screens[sheetRoute]), [.medium, .large])
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action options") && $0.contains("open") }.count, 1)

        engine.calls = []
        var appliedDetents: Set<PresentationDetent> = []
        let (window, hosting) = hostInWindow(
            SheetView(route: sheetRoute, host: host, site: nil, views: Screens(), theme: .system)
                .onPreferenceChange(AppliedSheetDetentsKey.self) { appliedDetents = $0 },
            height: 400
        )
        defer { window.orderOut(nil) }
        host.settle()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action ") }, [])
        XCTAssertEqual(appliedDetents, [.medium, .large], "SheetView must apply SheetDetents so resolved detents propagate out of the sheet root")
        XCTAssertGreaterThan(hosting.fittingSize.height, 0)
    }

    @MainActor
    func testSheetViewObservesAsyncDetentUpdatesAndPreservesChildStateAcrossTransitions() throws {
        SheetChildProbeToken.initCount = 0
        let recorder = SheetChildProbeRecorder()
        var views = Screens()
        views.register("ProbeView") { _, _ in SheetChildProbeView(recorder: recorder) }

        let engine = DetentsSheetEngine()
        engine.screensJSON["options"] = .some(nil)
        let host = makeHost(views: views, engine: engine)
        host.start()
        host.settle()

        let sheetRoute = Route("options")
        XCTAssertNil(host.screens[sheetRoute])

        var appliedHistory: [Set<PresentationDetent>] = []
        var currentApplied: Set<PresentationDetent> = []
        let (window, hosting) = hostInWindow(
            SheetView(route: sheetRoute, host: host, site: nil, views: views, theme: .system)
                .onPreferenceChange(AppliedSheetDetentsKey.self) {
                    currentApplied = $0
                    appliedHistory.append($0)
                },
            height: 400
        )
        defer { window.orderOut(nil) }

        func pump() {
            host.settle()
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            hosting.layoutSubtreeIfNeeded()
        }

        pump()
        XCTAssertNil(host.screens[sheetRoute])
        XCTAssertEqual(currentApplied, [])

        // 1. Async screen arrival with detents.
        engine.screensJSON["options"] = Self.sheetScreenJSON(detents: "detents medium large")
        host.sheet = sheetRoute
        pump()
        XCTAssertEqual(currentApplied, [.medium, .large], "ObservedSheetDetents must react to host.$screens updates")
        let initialToken = try XCTUnwrap(recorder.lastToken)
        XCTAssertEqual(SheetChildProbeToken.initCount, 1)
        XCTAssertEqual(recorder.lastCounter, 0)

        // Mutate child @State before detent transitions.
        recorder.increment?()
        recorder.increment?()
        pump()
        XCTAssertEqual(recorder.lastCounter, 2)

        // 2. Non-empty -> different non-empty detents: child state must survive.
        engine.screensJSON["options"] = Self.sheetScreenJSON(detents: "detents 0.4")
        host.perform("refresh", on: sheetRoute)
        pump()
        XCTAssertEqual(currentApplied, [.fraction(0.4)])
        XCTAssertTrue(recorder.lastToken === initialToken, "Child @StateObject must survive detent changes")
        XCTAssertEqual(SheetChildProbeToken.initCount, 1)
        XCTAssertEqual(recorder.lastCounter, 2, "Child @State must survive detent changes")

        // 3. Non-empty -> empty detents: child state must survive without structural identity teardown.
        engine.screensJSON["options"] = Self.sheetScreenJSON(detents: nil)
        host.perform("refresh", on: sheetRoute)
        pump()
        XCTAssertEqual(currentApplied, [])
        XCTAssertTrue(recorder.lastToken === initialToken, "Child @StateObject must survive non-empty -> empty detent transition")
        XCTAssertEqual(SheetChildProbeToken.initCount, 1)
        XCTAssertEqual(recorder.lastCounter, 2, "Child @State must survive non-empty -> empty detent transition")

        // 4. Empty -> non-empty detents: child state must survive.
        engine.screensJSON["options"] = Self.sheetScreenJSON(detents: "detents medium")
        host.perform("refresh", on: sheetRoute)
        pump()
        XCTAssertEqual(currentApplied, [.medium])
        XCTAssertTrue(recorder.lastToken === initialToken, "Child @StateObject must survive empty -> non-empty detent transition")
        XCTAssertEqual(SheetChildProbeToken.initCount, 1)
        XCTAssertEqual(recorder.lastCounter, 2, "Child @State must survive empty -> non-empty detent transition")
        XCTAssertTrue(appliedHistory.contains([.medium, .large]))

        // Plain Ruby screen without detents and direct Swift view render cleanly with empty applied detents.
        let plainRoute = Route("feedback")
        host.sheet = plainRoute
        host.settle()
        var plainApplied: Set<PresentationDetent> = [.large]
        let (plainWindow, plainHosting) = hostInWindow(
            SheetView(route: plainRoute, host: host, site: nil, views: views, theme: .system)
                .onPreferenceChange(AppliedSheetDetentsKey.self) { plainApplied = $0 },
            height: 400
        )
        defer { plainWindow.orderOut(nil) }
        XCTAssertEqual(plainApplied, [])
        XCTAssertGreaterThan(plainHosting.fittingSize.height, 0)

        views.register("PlainView") { _, _ in Text("Direct Swift View") }
        let (swiftWindow, swiftHosting) = hostInWindow(
            SheetView(route: .view("PlainView"), host: nil, site: nil, views: views, theme: .system),
            height: 200
        )
        defer { swiftWindow.orderOut(nil) }
        XCTAssertGreaterThan(swiftHosting.fittingSize.height, 0)
    }

    @MainActor
    func testObservedSheetDetentsClearsWhenScreenEvictedAndResetsWhenRouteSwitches() {
        final class RouteDriver: ObservableObject {
            @Published var route: Route
            init(route: Route) { self.route = route }
        }
        struct DetentDriverView: View {
            @ObservedObject var driver: RouteDriver
            let host: AppHost
            let onDetents: (Set<PresentationDetent>) -> Void

            var body: some View {
                Text("Sheet \(driver.route.screen)")
                    .modifier(SheetDetents(route: driver.route, host: host))
                    .onPreferenceChange(AppliedSheetDetentsKey.self, perform: onDetents)
            }
        }

        let engine = DetentsSheetEngine()
        engine.screensJSON["options"] = Self.sheetScreenJSON(detents: "detents medium large", withProbe: false)
        engine.screensJSON["other"] = Self.sheetScreenJSON(detents: "detents 0.4", withProbe: false)
        let host = makeHost(engine: engine)
        host.start()
        host.settle()

        let routeA = Route("options")
        let routeB = Route("other")
        host.sheet = routeA
        host.settle()
        XCTAssertNotNil(host.screens[routeA])

        let driver = RouteDriver(route: routeA)
        var currentApplied: Set<PresentationDetent> = []
        let (window, hosting) = hostInWindow(
            DetentDriverView(driver: driver, host: host) { currentApplied = $0 },
            height: 300
        )
        defer { window.orderOut(nil) }

        func pump() {
            host.settle()
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            hosting.layoutSubtreeIfNeeded()
        }

        pump()
        XCTAssertEqual(currentApplied, [.medium, .large])

        // Evicting routeA from host.screens must clear applied detents instead of retaining stale ones.
        host.sheet = nil
        pump()
        XCTAssertNil(host.screens[routeA])
        XCTAssertEqual(currentApplied, [], "ObservedSheetDetents must clear cached detents when host.screens[route] becomes nil")

        // Re-populate routeA, then switch route to routeB (unloaded first -> loaded -> evicted).
        host.sheet = routeA
        pump()
        XCTAssertEqual(currentApplied, [.medium, .large])

        driver.route = routeB
        pump()
        XCTAssertNil(host.screens[routeB])
        XCTAssertEqual(currentApplied, [], "Switching to an unloaded route must clear previous route's detents")

        host.sheet = routeB
        pump()
        XCTAssertEqual(currentApplied, [.fraction(0.4)], "Loading the switched route must apply its detents")

        host.sheet = nil
        pump()
        XCTAssertNil(host.screens[routeB])
        XCTAssertEqual(currentApplied, [], "Evicting the switched route must clear its detents")
    }
    #endif

    #if os(iOS)
    @MainActor
    func testSheetViewAppliesPresentationDetentsToUISheetPresentationController() throws {
        SheetChildProbeToken.initCount = 0
        let recorder = SheetChildProbeRecorder()
        var views = Screens()
        views.register("ProbeView") { _, _ in SheetChildProbeView(recorder: recorder) }
        views.register("CustomDetentView") { _, _ in
            Text("Custom detent")
                .presentationDetents([.medium])
        }

        final class PresentationBox: ObservableObject {
            @Published var route: Route?
            var appliedDetents: Set<PresentationDetent> = []
        }

        struct SheetHostView: View {
            @ObservedObject var box: PresentationBox
            let host: AppHost
            let views: Screens

            var body: some View {
                Color.clear
                    .sheet(isPresented: Binding(get: { box.route != nil }, set: { if !$0 { box.route = nil } })) {
                        if let route = box.route {
                            SheetView(route: route, host: host, site: nil, views: views, theme: .system)
                                .onPreferenceChange(AppliedSheetDetentsKey.self) { box.appliedDetents = $0 }
                        }
                    }
            }
        }

        let engine = DetentsSheetEngine()
        engine.screensJSON["options"] = .some(nil)
        engine.screensJSON["custom"] = #"{"kind":"screen","id":"","text":"custom","action":"","params":{},"args":{},"props":{},"children":[{"kind":"swift","id":"","text":"CustomDetentView","action":"","params":{},"args":{},"props":{},"children":[]}]}"#
        let host = makeHost(views: views, engine: engine)
        host.start()
        host.settle()

        let box = PresentationBox()
        let controller = UIHostingController(rootView: SheetHostView(box: box, host: host, views: views))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            box.route = nil
            window.isHidden = true
        }

        func pump(until condition: () -> Bool, timeout: TimeInterval = 2.0) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            return condition()
        }

        let sheetRoute = Route("options")
        box.route = sheetRoute
        XCTAssertTrue(pump { controller.presentedViewController?.sheetPresentationController != nil })
        XCTAssertEqual(box.appliedDetents, [])

        // Async screen arrival with medium + large detents.
        engine.screensJSON["options"] = Self.sheetScreenJSON(detents: "detents medium large")
        host.sheet = sheetRoute
        host.settle()
        XCTAssertTrue(pump {
            let ids = controller.presentedViewController?.sheetPresentationController?.detents.map(\.identifier) ?? []
            return ids.contains(.medium) && ids.contains(.large)
                && box.appliedDetents == [.medium, .large]
                && recorder.lastToken != nil
        }, "SheetPresentationController detents and AppliedSheetDetentsKey should include .medium and .large")

        let initialToken = try XCTUnwrap(recorder.lastToken)
        recorder.increment?()
        XCTAssertTrue(pump { recorder.lastCounter == 1 })

        // Transition to single custom detent and verify child state survives.
        engine.screensJSON["options"] = Self.sheetScreenJSON(detents: "detents 0.4")
        host.perform("refresh", on: sheetRoute)
        host.settle()
        XCTAssertTrue(pump {
            let ids = controller.presentedViewController?.sheetPresentationController?.detents.map(\.identifier) ?? []
            return ids.count == 1 && ids != [.large] && ids != [.medium]
                && box.appliedDetents == [.fraction(0.4)]
        }, "SheetPresentationController detents and AppliedSheetDetentsKey should update to the single fraction detent")
        XCTAssertTrue(recorder.lastToken === initialToken)
        XCTAssertEqual(recorder.lastCounter, 1)

        // Transition to empty detents (default .large) and verify child state survives.
        engine.screensJSON["options"] = Self.sheetScreenJSON(detents: nil)
        host.perform("refresh", on: sheetRoute)
        host.settle()
        XCTAssertTrue(pump {
            controller.presentedViewController?.sheetPresentationController?.detents.map(\.identifier) == [.large]
                && box.appliedDetents == []
        }, "Clearing detents should return to default .large without resetting child state")
        XCTAssertTrue(recorder.lastToken === initialToken)
        XCTAssertEqual(recorder.lastCounter, 1)

        // Present a bare Ruby screen whose custom Swift view sets its own .medium detent.
        let bareRoute = Route("custom")
        host.sheet = bareRoute
        host.settle()
        let bareBox = PresentationBox()
        let bareController = UIHostingController(rootView: SheetHostView(box: bareBox, host: host, views: views))
        let bareWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        bareWindow.rootViewController = bareController
        bareWindow.makeKeyAndVisible()
        defer {
            bareBox.route = nil
            bareWindow.isHidden = true
        }
        bareBox.route = bareRoute
        XCTAssertTrue(pump {
            bareController.presentedViewController?.sheetPresentationController?.detents.map(\.identifier) == [.medium]
        }, "Bare Ruby screen must not override a custom Swift view's own presentationDetents")
        XCTAssertEqual(bareBox.appliedDetents, [])
    }

    @MainActor
    func testSheetDetentsModifierDirectlyUpdatesPresentedSheetDetentsAndPreservesProbeState() throws {
        SheetChildProbeToken.initCount = 0
        let recorder = SheetChildProbeRecorder()

        final class PresentationBox: ObservableObject {
            @Published var route: Route?
            var appliedDetents: Set<PresentationDetent> = []
        }

        struct DirectSheetHostView: View {
            @ObservedObject var box: PresentationBox
            let host: AppHost
            let recorder: SheetChildProbeRecorder

            var body: some View {
                Color.clear
                    .sheet(isPresented: Binding(get: { box.route != nil }, set: { if !$0 { box.route = nil } })) {
                        if let route = box.route {
                            SheetChildProbeView(recorder: recorder)
                                .modifier(SheetDetents(route: route, host: host))
                                .onPreferenceChange(AppliedSheetDetentsKey.self) { box.appliedDetents = $0 }
                        }
                    }
            }
        }

        let engine = DetentsSheetEngine()
        engine.screensJSON["options"] = .some(nil)
        let host = makeHost(engine: engine)
        host.start()
        host.settle()

        let box = PresentationBox()
        let controller = UIHostingController(rootView: DirectSheetHostView(box: box, host: host, recorder: recorder))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            box.route = nil
            window.isHidden = true
        }

        func pump(until condition: () -> Bool, timeout: TimeInterval = 2.0) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            return condition()
        }

        let sheetRoute = Route("options")
        box.route = sheetRoute
        XCTAssertTrue(pump {
            controller.presentedViewController?.sheetPresentationController != nil && recorder.lastToken != nil
        })
        let initialToken = try XCTUnwrap(recorder.lastToken)
        XCTAssertEqual(SheetChildProbeToken.initCount, 1)
        XCTAssertEqual(box.appliedDetents, [])

        recorder.increment?()
        XCTAssertTrue(pump { recorder.lastCounter == 1 })

        // Transition to [.medium, .large] via SheetDetents alone (no NodeView/Modifiers in tree).
        engine.screensJSON["options"] = Self.sheetScreenJSON(detents: "detents medium large", withProbe: false)
        host.sheet = sheetRoute
        host.settle()
        XCTAssertTrue(pump {
            let ids = controller.presentedViewController?.sheetPresentationController?.detents.map(\.identifier) ?? []
            return ids.contains(.medium) && ids.contains(.large) && box.appliedDetents == [.medium, .large]
        }, "SheetDetents must directly apply .medium and .large detents to UISheetPresentationController")
        XCTAssertTrue(recorder.lastToken === initialToken)
        XCTAssertEqual(SheetChildProbeToken.initCount, 1)
        XCTAssertEqual(recorder.lastCounter, 1)

        // Transition to single fraction detent while preserving probe state.
        engine.screensJSON["options"] = Self.sheetScreenJSON(detents: "detents 0.4", withProbe: false)
        host.perform("refresh", on: sheetRoute)
        host.settle()
        XCTAssertTrue(pump {
            let ids = controller.presentedViewController?.sheetPresentationController?.detents.map(\.identifier) ?? []
            return ids.count == 1 && ids != [.large] && ids != [.medium]
                && box.appliedDetents == [.fraction(0.4)]
        }, "SheetDetents must update UISheetPresentationController to the single fraction detent")
        XCTAssertTrue(recorder.lastToken === initialToken)
        XCTAssertEqual(SheetChildProbeToken.initCount, 1)
        XCTAssertEqual(recorder.lastCounter, 1)

        // Transition back to empty detents (default [.large]) while preserving probe state.
        engine.screensJSON["options"] = Self.sheetScreenJSON(detents: nil, withProbe: false)
        host.perform("refresh", on: sheetRoute)
        host.settle()
        XCTAssertTrue(pump {
            controller.presentedViewController?.sheetPresentationController?.detents.map(\.identifier) == [.large]
                && box.appliedDetents == []
        }, "SheetDetents must clear back to default .large without resetting probe state")
        XCTAssertTrue(recorder.lastToken === initialToken)
        XCTAssertEqual(SheetChildProbeToken.initCount, 1)
        XCTAssertEqual(recorder.lastCounter, 1)
    }
    #endif
}
