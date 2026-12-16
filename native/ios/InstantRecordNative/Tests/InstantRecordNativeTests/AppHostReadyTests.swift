import Foundation
import XCTest
@testable import InstantRecordNative

final class AppHostReadyTests: XCTestCase {
    private let mailbox = Route("mailbox", ["member": "maya", "inbox": "support"])
    private let billing = Route("mailbox", ["member": "maya", "inbox": "billing"])

    private final class ReadyGateEngine: Engine, @unchecked Sendable {
        let base = FakeEngine()
        private let lock = NSLock()
        private var gatedScreens: [String: (entered: DispatchSemaphore, release: DispatchSemaphore)] = [:]
        private var gatedActionsAfter: [String: (entered: DispatchSemaphore, release: DispatchSemaphore)] = [:]
        private var gatedNotice: (entered: DispatchSemaphore, release: DispatchSemaphore)?
        private var noticeCallCount = 0

        var noticeCalls: Int { lock.withLock { noticeCallCount } }
        func resetNoticeCalls() { lock.withLock { noticeCallCount = 0 } }

        func gateRender(screen: String) -> (entered: DispatchSemaphore, release: DispatchSemaphore) {
            let pair = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
            lock.withLock { gatedScreens[screen] = pair }
            return pair
        }

        func gateActionAfter(screen: String) -> (entered: DispatchSemaphore, release: DispatchSemaphore) {
            let pair = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
            lock.withLock { gatedActionsAfter[screen] = pair }
            return pair
        }

        func gateNextNotice() -> (entered: DispatchSemaphore, release: DispatchSemaphore) {
            let pair = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
            lock.withLock { gatedNotice = pair }
            return pair
        }

        func boot(database: String) -> Bool { base.boot(database: database) }
        func open(database: String) -> Bool { base.open(database: database) }
        func notice() -> String {
            let gate = lock.withLock {
                noticeCallCount += 1
                let current = gatedNotice
                gatedNotice = nil
                return current
            }
            if let gate {
                gate.entered.signal()
                _ = gate.release.wait(timeout: .now() + 5)
            }
            return base.notice()
        }
        func error() -> String { base.error() }
        func onExchange(_ answer: @escaping (String) -> String) { base.onExchange(answer) }

        func call(_ entry: String, _ input: String) -> String? {
            if entry == "render",
               let data = input.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let screen = obj["screen"] as? String {
                let gate = lock.withLock { gatedScreens.removeValue(forKey: screen) }
                if let gate {
                    gate.entered.signal()
                    _ = gate.release.wait(timeout: .now() + 5)
                }
            }
            let result = base.call(entry, input)
            if entry == "action",
               let data = input.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let screen = obj["screen"] as? String {
                let gate = lock.withLock { gatedActionsAfter.removeValue(forKey: screen) }
                if let gate {
                    gate.entered.signal()
                    _ = gate.release.wait(timeout: .now() + 5)
                }
            }
            return result
        }
    }

    @MainActor
    private func makeReadyHost(engine: Engine, clock: ManualClock = ManualClock()) async -> AppHost {
        let host = AppHost(
            engine: engine,
            root: mailbox,
            store: { route in
                let place = (route.params["member"] ?? "") + "-" + (route.params["inbox"] ?? "")
                return AppHost.Store(database: "/tmp/ready-\(place).sqlite3", endpoint: "http://example.test/" + place)
            },
            follows: false,
            exchange: { _ in "200\n" },
            clock: clock,
            reachability: ManualReachability()
        )
        host.start()
        await drainHost(host)
        return host
    }

    @MainActor
    func testReadyPreDrawsCachesScreenPlacesAndDeduplicatesFollowUpOpen() async {
        let localEngine = FakeEngine()
        let host = await makeReadyHost(engine: localEngine)
        let target = Route("thread", ["id": "ready-1"])
        host.path = [Route("thread", ["id": "ready-0"])]
        await drainHost(host)
        localEngine.calls = []

        var placed = 0
        var cachedBeforePlace = false
        host.ready(target, patience: 10) {
            placed += 1
            cachedBeforePlace = host.screens[target] != nil
            host.path[host.path.count - 1] = target
        }
        XCTAssertEqual(placed, 0, "ready must wait for render before placing")
        await drainHost(host)

        XCTAssertEqual(placed, 1)
        XCTAssertTrue(cachedBeforePlace, "ready must cache screens[route] before invoking place()")
        XCTAssertEqual(host.path, [target])
        XCTAssertNotNil(host.screens[target])
        XCTAssertEqual(
            localEngine.calls.filter { $0 == "action thread id=ready-1 open" }.count,
            1,
            "told must deduplicate the follow-up tellOpened(route) triggered by place(): \(localEngine.calls)"
        )
    }

    @MainActor
    func testReadyPatienceTimeoutFallbackPlacesUndrawnAndLateRenderDoesNotDoublePlace() async {
        let gatedEngine = ReadyGateEngine()
        let host = await makeReadyHost(engine: gatedEngine)
        let readyClock = ManualReadyClock()
        readyClock.install(on: host)
        let target = Route("slow_screen", ["id": "1"])
        let gate = gatedEngine.gateRender(screen: "slow_screen")

        var placed = 0
        var drawnAtPlace: Bool?
        host.ready(target, patience: 0.4) {
            placed += 1
            drawnAtPlace = host.screens[target] != nil
        }
        XCTAssertEqual(gate.entered.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(readyClock.entries.count, 1)
        XCTAssertEqual(readyClock.entries[0].delay, 0.4)

        // Fire the patience timeout deterministically while render is still blocked.
        readyClock.entries[0].fireIfActive()
        XCTAssertEqual(placed, 1, "patience timeout must fall back and invoke place()")
        XCTAssertEqual(drawnAtPlace, false, "patience timeout must place undrawn")
        XCTAssertNil(host.screens[target])

        // Release the slow render and ensure late completion does not double-call place().
        gate.release.signal()
        await drainHost(host)
        XCTAssertEqual(placed, 1, "late render after patience timeout must not double-call place()")
        XCTAssertNil(host.screens[target], "late render after timeout must not cache a superseded node")
    }

    @MainActor
    func testReadyFencedByAskerChangedStartAndReplaceNeverCallsPlaceOrStaleOpen() async {
        let gatedEngine = ReadyGateEngine()
        let syncClock = ManualClock()
        let host = await makeReadyHost(engine: gatedEngine, clock: syncClock)
        let readyClock = ManualReadyClock()
        readyClock.install(on: host)
        syncClock.fire()
        await drainHost(host)

        // 1. askerChanged() fences render completion.
        do {
            let target = Route("fence_render", ["id": "1"])
            let gate = gatedEngine.gateRender(screen: "fence_render")
            var placed = 0
            host.ready(target, patience: 10) { placed += 1 }
            XCTAssertEqual(gate.entered.wait(timeout: .now() + 2), .success)
            host.askerChanged()
            gate.release.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 0, "askerChanged() must prevent render completion from firing place()")
            XCTAssertNil(host.screens[target])
        }

        // 2. askerChanged() cancels and fences patience timeout even when (root, path, sheet, guests) are unchanged.
        do {
            let target = Route("fence_timeout", ["id": "1"])
            let gate = gatedEngine.gateRender(screen: "fence_timeout")
            var placed = 0
            let beforeTimers = readyClock.entries.count
            host.ready(target, patience: 0.4) { placed += 1 }
            XCTAssertEqual(gate.entered.wait(timeout: .now() + 2), .success)
            let timer = readyClock.entries[beforeTimers]
            host.askerChanged()
            XCTAssertTrue(timer.cancelled, "askerChanged() must cancel coming timeout")
            timer.fireUnconditionally()
            XCTAssertEqual(placed, 0, "askerChanged() must fence patience timeout even if callback already queued")
            gate.release.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 0)
            XCTAssertNil(host.screens[target])
        }

        // 3. start() cancels pending ready and fences patience timeout.
        do {
            let target = Route("fence_start", ["id": "1"])
            let gate = gatedEngine.gateRender(screen: "fence_start")
            var placed = 0
            let beforeTimers = readyClock.entries.count
            host.ready(target, patience: 0.4) { placed += 1 }
            XCTAssertEqual(gate.entered.wait(timeout: .now() + 2), .success)
            let timer = readyClock.entries[beforeTimers]
            host.start()
            XCTAssertTrue(timer.cancelled, "start() must cancel coming timeout")
            timer.fireUnconditionally()
            XCTAssertEqual(placed, 0, "start() must cancel pending ready and never fire place()")
            gate.release.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 0)
        }

        // 4. replace(with:) cancels pending ready and patience timeout before arrive(at:) runs.
        do {
            let target = Route("fence_replace_timeout", ["id": "1"])
            let gate = gatedEngine.gateRender(screen: "fence_replace_timeout")
            var placed = 0
            let beforeTimers = readyClock.entries.count
            host.ready(target, patience: 0.4) { placed += 1 }
            XCTAssertEqual(gate.entered.wait(timeout: .now() + 2), .success)
            let timer = readyClock.entries[beforeTimers]
            host.replace(with: mailbox)
            XCTAssertTrue(timer.cancelled, "replace(with:) must cancel coming timeout immediately")
            timer.fireUnconditionally()
            XCTAssertEqual(placed, 0, "replace(with:) must fence patience timeout")
            gate.release.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 0)
            XCTAssertNil(host.screens[target])
        }

        // 5. Queued ready() (positive patience and patience == 0 in separate gate blocks) and tellOpened()
        //    fenced by askerChanged() before EngineThread starts must skip act("open"), render, host.changed,
        //    and schedule.request().
        do {
            var changedCount = 0
            host.changed = { changedCount += 1 }
            gatedEngine.base.noticeAfter = ["action": "records_changed"]
            defer {
                gatedEngine.base.noticeAfter = [:]
                host.changed = nil
            }
            syncClock.fire()
            await drainHost(host)

            // 5a. Positive patience remains active in coming/readyTokens until askerChanged() fences it.
            do {
                let blockEntered = DispatchSemaphore(value: 0)
                let releaseBlock = DispatchSemaphore(value: 0)
                gatedEngine.base.calls = []
                host.thread.run {
                    blockEntered.signal()
                    _ = releaseBlock.wait(timeout: .now() + 5)
                }
                XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

                var placed = 0
                host.ready(Route("queued_positive"), patience: 10) { placed += 1 }
                host.tellOpened(Route("queued_direct_open"))
                host.askerChanged()
                // Consume askerChanged()'s own sync request so we only observe whether stale opens schedule another.
                syncClock.fire()

                releaseBlock.signal()
                await drainHost(host)
                XCTAssertEqual(placed, 0, "askerChanged() must prevent positive-patience ready() from placing")
                XCTAssertFalse(gatedEngine.base.calls.contains { $0.contains("queued_positive") }, "\(gatedEngine.base.calls)")
                XCTAssertFalse(gatedEngine.base.calls.contains { $0.contains("queued_direct_open") }, "\(gatedEngine.base.calls)")
                XCTAssertEqual(changedCount, 0, "fenced open must not fire host.changed")
                XCTAssertFalse(syncClock.waiting, "fenced open must not schedule a follow-up sync")
            }

            // 5b. Zero patience places synchronously, then askerChanged() fences its queued open on EngineThread.
            do {
                let blockEntered = DispatchSemaphore(value: 0)
                let releaseBlock = DispatchSemaphore(value: 0)
                gatedEngine.base.calls = []
                host.thread.run {
                    blockEntered.signal()
                    _ = releaseBlock.wait(timeout: .now() + 5)
                }
                XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

                var placed = 0
                host.ready(Route("queued_zero"), patience: 0) { placed += 1 }
                host.askerChanged()
                syncClock.fire()

                releaseBlock.signal()
                await drainHost(host)
                XCTAssertEqual(placed, 1, "patience 0 placed synchronously before askerChanged")
                XCTAssertFalse(gatedEngine.base.calls.contains { $0.contains("queued_zero") }, "\(gatedEngine.base.calls)")
                XCTAssertEqual(changedCount, 0, "fenced open must not fire host.changed")
                XCTAssertFalse(syncClock.waiting, "fenced open must not schedule a follow-up sync")
            }
        }

        // 6. Mid-flight open fences: after act("open") and notifyOpenChangesIfOpen have queued
        //    their main-queue callbacks (gated on render), askerChanged() must drop both
        //    schedule.request() and host.changed?() on main; and when fenced during act("open"),
        //    the post-open engine-thread fence must skip notifyOpenChangesIfOpen and render.
        do {
            var changedCount = 0
            host.changed = { changedCount += 1 }
            gatedEngine.base.noticeAfter = ["action": "records_changed"]
            defer {
                gatedEngine.base.noticeAfter = [:]
                host.changed = nil
            }
            syncClock.fire()
            await drainHost(host)
            XCTAssertFalse(syncClock.waiting)

            // 6a. Gate render after performOpen + notifyOpenChangesIfOpen already queued main callbacks.
            let renderTarget = Route("midflight_render_fence", ["id": "1"])
            let renderGate = gatedEngine.gateRender(screen: "midflight_render_fence")
            var renderPlaced = 0
            host.ready(renderTarget, patience: 10) { renderPlaced += 1 }
            XCTAssertEqual(renderGate.entered.wait(timeout: .now() + 2), .success)
            host.askerChanged()
            syncClock.fire()
            renderGate.release.signal()
            await drainHost(host)
            XCTAssertEqual(renderPlaced, 0, "mid-flight askerChanged() must prevent place()")
            XCTAssertEqual(changedCount, 0, "post-open main-queue fence must drop stale host.changed")
            XCTAssertFalse(syncClock.waiting, "post-open main-queue fence must drop stale schedule.request()")
            XCTAssertNil(host.screens[renderTarget])

            // 6b. Gate right after act("open") executes to hit the engine-thread post-open fence.
            gatedEngine.base.calls = []
            let actionTarget = Route("midflight_action_fence", ["id": "1"])
            let actionGate = gatedEngine.gateActionAfter(screen: "midflight_action_fence")
            var actionPlaced = 0
            host.ready(actionTarget, patience: 10) { actionPlaced += 1 }
            XCTAssertEqual(actionGate.entered.wait(timeout: .now() + 2), .success)
            host.askerChanged()
            let plannedAfterAskerChanged = syncClock.planned.count
            gatedEngine.resetNoticeCalls()
            actionGate.release.signal()
            await drainHost(host)
            XCTAssertEqual(actionPlaced, 0)
            XCTAssertEqual(gatedEngine.noticeCalls, 0, "engine-thread post-open fence must skip notifyOpenChangesIfOpen / engine.notice()")
            XCTAssertEqual(changedCount, 0, "engine-thread post-open fence must skip notifyOpenChangesIfOpen")
            XCTAssertEqual(syncClock.planned.count, plannedAfterAskerChanged, "post-open main-queue fence must drop stale schedule.request()")
            XCTAssertFalse(
                gatedEngine.base.calls.contains { $0.hasPrefix("render midflight_action_fence") },
                "engine-thread post-open fence must skip described(route): \(gatedEngine.base.calls)"
            )
            XCTAssertTrue(host.lock.withLock { host.readyTokens.isEmpty })
            syncClock.fire()
            await drainHost(host)
        }

        // 7. Engine-ahead-of-main store switch window: after replace(with: billing) opens billing's DB
        //    on EngineThread (advancing pagingFence.storeEpoch) and before arrive(at:) runs on main,
        //    both a patience timeout and patience == 0 ready() must be blocked by put's epoch/paging fence,
        //    and tellOpened() on the still-displayed mailbox must never open or render on billing.
        do {
            let arriveGate = gatedEngine.gateRender(screen: "mailbox")
            gatedEngine.base.calls = []
            host.replace(with: billing)
            XCTAssertEqual(arriveGate.entered.wait(timeout: .now() + 2), .success)
            XCTAssertEqual(host.root, mailbox, "arrive(at:) has not yet published billing on main")

            var placed = 0
            let beforeTimers = readyClock.entries.count
            host.ready(Route("stale_account_a"), patience: 10) { placed += 1 }
            readyClock.entries[beforeTimers].fireIfActive()
            XCTAssertEqual(placed, 0, "put(nil) epoch/paging fence must reject patience timeout during engine-ahead-of-main store switch")

            host.ready(Route("stale_zero_a"), patience: 0) { placed += 1 }
            XCTAssertEqual(placed, 0, "put(nil) epoch/paging fence must reject patience == 0 during engine-ahead-of-main store switch")

            host.tellOpened(Route("stale_direct_a"))

            arriveGate.release.signal()
            await drainHost(host)
            XCTAssertEqual(host.root, billing)
            XCTAssertEqual(placed, 0)
            XCTAssertFalse(gatedEngine.base.calls.contains { $0.contains("stale_account_a") }, "\(gatedEngine.base.calls)")
            XCTAssertFalse(gatedEngine.base.calls.contains { $0.contains("stale_zero_a") }, "\(gatedEngine.base.calls)")
            XCTAssertFalse(gatedEngine.base.calls.contains { $0.contains("stale_direct_a") }, "\(gatedEngine.base.calls)")
        }
    }

    @MainActor
    func testReadyABARacePreventsStaleFirstATimerOrRenderFromPlacingSecondA() async {
        let gatedEngine = ReadyGateEngine()
        let host = await makeReadyHost(engine: gatedEngine)
        let readyClock = ManualReadyClock()
        readyClock.install(on: host)
        let routeA = Route("aba_a", ["id": "1"])
        let routeB = Route("aba_b", ["id": "2"])

        let firstAGate = gatedEngine.gateRender(screen: "aba_a")
        var placedFirstA = 0
        var placedB = 0
        var placedSecondA = 0

        host.ready(routeA, patience: 0.4) { placedFirstA += 1 }
        XCTAssertEqual(firstAGate.entered.wait(timeout: .now() + 2), .success)
        let firstATimer = readyClock.entries[0]

        // Rapid A -> B -> A while first A is still blocked on the engine thread.
        host.ready(routeB, patience: 10) { placedB += 1 }
        let bTimer = readyClock.entries[1]
        host.ready(routeA, patience: 10) { placedSecondA += 1 }

        XCTAssertTrue(firstATimer.cancelled, "tapping B must cancel first A's patience timer")
        XCTAssertTrue(bTimer.cancelled, "tapping second A must cancel B's patience timer")

        // Even if first A's timer callback were already queued on main, token fencing must reject it.
        firstATimer.fireUnconditionally()
        bTimer.fireUnconditionally()
        XCTAssertEqual(placedFirstA, 0, "stale first A patience timer must not invoke place()")
        XCTAssertEqual(placedB, 0)
        XCTAssertEqual(placedSecondA, 0)

        // Gate the second A render before releasing the first A render so we can observe
        // first A's completion landing while second A is still in flight.
        let secondAGate = gatedEngine.gateRender(screen: "aba_a")
        firstAGate.release.signal()
        XCTAssertEqual(secondAGate.entered.wait(timeout: .now() + 2), .success)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }

        XCTAssertEqual(placedFirstA, 0, "stale first A render completion must not match second A")
        XCTAssertEqual(placedB, 0, "superseded B render completion must not invoke place()")
        XCTAssertEqual(placedSecondA, 0, "second A must not be placed before its own render finishes")
        XCTAssertNil(host.screens[routeA], "stale first A render must not cache screens[A] while second A is pending")
        XCTAssertFalse(
            gatedEngine.base.calls.contains { $0.contains("aba_b") },
            "superseded B must skip both act(\"open\") and render once superseded by second A: \(gatedEngine.base.calls)"
        )

        // Releasing second A's render places second A once with its drawn node.
        secondAGate.release.signal()
        await drainHost(host)
        XCTAssertEqual(placedFirstA, 0)
        XCTAssertEqual(placedB, 0)
        XCTAssertEqual(placedSecondA, 1, "second A must place once its own render finishes")
        XCTAssertNotNil(host.screens[routeA])
        XCTAssertTrue(host.lock.withLock { host.readyTokens.isEmpty })
    }

    @MainActor
    func testReadyCancelledRoutesSkipOpenSideEffectsWhileTimedOutPlacedRunsOpenOnce() async {
        let gatedEngine = ReadyGateEngine()
        let syncClock = ManualClock()
        let host = await makeReadyHost(engine: gatedEngine, clock: syncClock)
        let readyClock = ManualReadyClock()
        readyClock.install(on: host)
        syncClock.fire()
        await drainHost(host)

        var changedCount = 0
        host.changed = { changedCount += 1 }
        gatedEngine.base.noticeAfter = ["action": "records_changed"]
        defer {
            gatedEngine.base.noticeAfter = [:]
            host.changed = nil
        }

        // 1. Fast-path supersession (.view) cancels queued ready() before act("open") runs.
        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            gatedEngine.base.calls = []
            changedCount = 0
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            var placed = 0
            host.ready(Route("cancel_fast_path"), patience: 10) { placed += 1 }
            var placedView = 0
            host.ready(.view("Inspector"), patience: 10) { placedView += 1 }
            XCTAssertEqual(placedView, 1)

            releaseBlock.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 0)
            XCTAssertFalse(gatedEngine.base.calls.contains { $0.contains("cancel_fast_path") }, "\(gatedEngine.base.calls)")
            XCTAssertEqual(changedCount, 0)
            XCTAssertFalse(syncClock.waiting)
        }

        // 2. replace(with:) cancels queued ready() (positive patience and patience == 0 in separate gate blocks)
        //    before EngineThread starts.
        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            gatedEngine.base.calls = []
            changedCount = 0
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            var placedPositive = 0
            host.ready(Route("cancel_replace_pos"), patience: 10) { placedPositive += 1 }
            host.replace(with: mailbox)

            releaseBlock.signal()
            await drainHost(host)
            syncClock.fire()
            await drainHost(host)
            XCTAssertEqual(placedPositive, 0)
            XCTAssertFalse(gatedEngine.base.calls.contains { $0.contains("cancel_replace_pos") }, "\(gatedEngine.base.calls)")
            XCTAssertEqual(changedCount, 0)
        }
        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            gatedEngine.base.calls = []
            changedCount = 0
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            var placedZero = 0
            host.ready(Route("cancel_replace_zero"), patience: 0) { placedZero += 1 }
            host.replace(with: mailbox)

            releaseBlock.signal()
            await drainHost(host)
            syncClock.fire()
            await drainHost(host)
            XCTAssertEqual(placedZero, 1)
            XCTAssertFalse(gatedEngine.base.calls.contains { $0.contains("cancel_replace_zero") }, "\(gatedEngine.base.calls)")
            XCTAssertEqual(changedCount, 0)
        }

        // 3. start() cancels queued ready() before EngineThread starts.
        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            gatedEngine.base.calls = []
            changedCount = 0
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            var placed = 0
            host.ready(Route("cancel_start"), patience: 10) { placed += 1 }
            host.start()
            syncClock.fire()

            releaseBlock.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 0)
            XCTAssertFalse(gatedEngine.base.calls.contains { $0.contains("cancel_start") }, "\(gatedEngine.base.calls)")
            XCTAssertEqual(changedCount, 0)
            XCTAssertFalse(syncClock.waiting)
        }

        // 4. Aborted put(nil) (navigation away before timeout fires while EngineThread is blocked) skips act("open").
        do {
            let originalRoot = host.root
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            gatedEngine.base.calls = []
            changedCount = 0
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let beforeTimers = readyClock.entries.count
            var placed = 0
            host.ready(Route("cancel_aborted_put"), patience: 0.4) { placed += 1 }
            // Mutate `root` directly (no `didSet` calling `clearComing()`) so the timer remains armed
            // and firing it exercises `put(nil)`'s abort branch (`self.root != from.root` -> `clearComing()`).
            host.root = Route("other_root")
            let timeoutEntry = readyClock.entries[beforeTimers]
            XCTAssertFalse(timeoutEntry.cancelled, "timer must remain active before firing so put(nil) executes")
            XCTAssertNotNil(host.coming.route, "coming must still be pending before put(nil) aborts it")
            timeoutEntry.fireIfActive()
            XCTAssertEqual(placed, 0)
            XCTAssertNil(host.coming.route, "aborted put(nil) must call clearComing()")
            XCTAssertTrue(timeoutEntry.cancelled, "aborted put(nil) must cancel the coming timer via clearComing()")
            XCTAssertTrue(
                host.lock.withLock { host.readyTokens.isEmpty },
                "aborted put(nil) must remove the token from readyTokens before EngineThread unblocks"
            )

            releaseBlock.signal()
            await drainHost(host)
            XCTAssertFalse(gatedEngine.base.calls.contains { $0.contains("cancel_aborted_put") }, "\(gatedEngine.base.calls)")
            XCTAssertEqual(changedCount, 0)
            XCTAssertFalse(syncClock.waiting)
            host.root = originalRoot
            await drainHost(host)
        }

        // 5. Timed-out placed route still executes act("open") once (even if a follow-up ready() starts
        //    before EngineThread unblocks) while skipping render and deduplicating tellOpened.
        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            gatedEngine.base.calls = []
            changedCount = 0
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let timedOutTarget = Route("timed_out_placed", ["id": "1"])
            let nextTarget = Route("after_timed_out", ["id": "2"])
            let beforeTimers = readyClock.entries.count
            var timedOutPlaced = 0
            var nextPlaced = 0
            host.ready(timedOutTarget, patience: 0.4) {
                timedOutPlaced += 1
                host.tellOpened(timedOutTarget)
            }
            // Timeout fires before EngineThread runs open -> clears activeComingToken while keeping token in readyTokens.
            readyClock.entries[beforeTimers].fireIfActive()
            XCTAssertEqual(timedOutPlaced, 1)

            // Starting another ready() must not cancel the already-placed route's pending open.
            host.ready(nextTarget, patience: 10) { nextPlaced += 1 }

            releaseBlock.signal()
            await drainHost(host)
            XCTAssertEqual(timedOutPlaced, 1)
            XCTAssertEqual(nextPlaced, 1)
            XCTAssertEqual(
                gatedEngine.base.calls.filter { $0 == "action timed_out_placed id=1 open" }.count,
                1,
                "timed-out placed route must still execute open once: \(gatedEngine.base.calls)"
            )
            XCTAssertFalse(
                gatedEngine.base.calls.contains { $0.hasPrefix("render timed_out_placed") },
                "timed-out placed route must skip render: \(gatedEngine.base.calls)"
            )
            XCTAssertEqual(
                gatedEngine.base.calls.filter { $0 == "action after_timed_out id=2 open" }.count,
                1,
                "follow-up ready route must also execute open once: \(gatedEngine.base.calls)"
            )
            XCTAssertEqual(changedCount, 2)
            XCTAssertTrue(syncClock.waiting)
            syncClock.fire()
            await drainHost(host)
            XCTAssertTrue(host.lock.withLock { host.readyTokens.isEmpty }, "readyTokens must not retain completed or cancelled entries")
        }
    }

    @MainActor
    func testReadyToldABATimerDoesNotClearNewerToldForSameRoute() async {
        let localEngine = FakeEngine()
        let host = await makeReadyHost(engine: localEngine)
        let readyClock = ManualReadyClock()
        readyClock.install(on: host)
        let routeA = Route("told_aba", ["id": "1"])

        // First ready sets `told` and schedules 1s timer #1 (custom place does not synchronously call tellOpened).
        host.ready(routeA, patience: 10) {}
        await drainHost(host)
        XCTAssertNotNil(host.screens[routeA])
        XCTAssertEqual(readyClock.entries.count, 2, "expected coming timer + told timer #1")
        let toldTimer1 = readyClock.entries[1]
        XCTAssertEqual(toldTimer1.delay, 1)

        // Consume `told`, clear cached screen, and run ready(routeA) again to arm `told` timer #2.
        host.tellOpened(routeA)
        XCTAssertTrue(toldTimer1.cancelled, "consuming told must cancel told timer #1")
        host.screens[routeA] = nil
        localEngine.calls = []
        host.ready(routeA, patience: 10) {}
        await drainHost(host)
        XCTAssertEqual(localEngine.calls.filter { $0 == "action told_aba id=1 open" }.count, 1)
        XCTAssertEqual(readyClock.entries.count, 4, "expected coming timer #2 + told timer #2")
        let toldTimer2 = readyClock.entries[3]
        XCTAssertFalse(toldTimer2.cancelled)

        // Even if told timer #1 fired after cancellation, its stale token must not clear newer `told`.
        toldTimer1.fireUnconditionally()
        host.tellOpened(routeA)
        await drainHost(host)
        XCTAssertEqual(
            localEngine.calls.filter { $0 == "action told_aba id=1 open" }.count,
            1,
            "earlier 1s told timer must not clear a newer told token for the same route"
        )
        XCTAssertTrue(toldTimer2.cancelled, "consuming newer told must cancel told timer #2")

        // When told timer DOES fire while active, a later tellOpened is no longer deduplicated.
        host.screens[routeA] = nil
        localEngine.calls = []
        host.ready(routeA, patience: 10) {}
        await drainHost(host)
        let toldTimer3 = readyClock.entries.last!
        toldTimer3.fireIfActive()
        host.tellOpened(routeA)
        await drainHost(host)
        XCTAssertEqual(
            localEngine.calls.filter { $0 == "action told_aba id=1 open" }.count,
            2,
            "expired told timer must allow subsequent tellOpened to open again"
        )
    }

    @MainActor
    func testReadyFastPathClearsInFlightComingAndDuplicateTapIsSuppressed() async {
        let gatedEngine = ReadyGateEngine()
        let host = await makeReadyHost(engine: gatedEngine)
        let readyClock = ManualReadyClock()
        readyClock.install(on: host)

        // 1. Duplicate tap on the same in-flight route neither restarts open/render nor resets the timer.
        let routeA = Route("dup_a", ["id": "1"])
        let gateA = gatedEngine.gateRender(screen: "dup_a")
        var placedA = 0
        host.ready(routeA, patience: 0.4) { placedA += 1 }
        XCTAssertEqual(gateA.entered.wait(timeout: .now() + 2), .success)
        let timersAfterFirstTap = readyClock.entries.count
        host.ready(routeA, patience: 0.4) { placedA += 10 }
        XCTAssertEqual(readyClock.entries.count, timersAfterFirstTap, "duplicate tap must not schedule a second patience timer")

        // 2. Fast-path ready (non-screen route or cached screen) clears in-flight coming and cancels its timer.
        var placedView = 0
        host.ready(.view("Inspector"), patience: 0.4) { placedView += 1 }
        XCTAssertEqual(placedView, 1, "fast-path ready must place immediately")
        XCTAssertTrue(readyClock.entries[0].cancelled, "fast-path ready must cancel in-flight coming timer")
        readyClock.entries[0].fireUnconditionally()
        gateA.release.signal()
        await drainHost(host)
        XCTAssertEqual(placedA, 0, "cleared in-flight ready must never invoke its place() after fast-path supersession")
        XCTAssertNil(host.screens[routeA])

        // 3. Subsequent ready(routeA) is not dropped as a duplicate tap once cleared.
        host.ready(routeA, patience: 10) { placedA += 1 }
        await drainHost(host)
        XCTAssertEqual(placedA, 1)
        XCTAssertNotNil(host.screens[routeA])
    }

    @MainActor
    func testReadyNavigationAwayAbortsPlaceAcrossRootPathSheetAndGuests() async {
        let gatedEngine = ReadyGateEngine()
        let host = await makeReadyHost(engine: gatedEngine)

        // 1. path change aborts place.
        do {
            let target = Route("nav_path", ["id": "1"])
            let gate = gatedEngine.gateRender(screen: "nav_path")
            var placed = 0
            host.ready(target, patience: 10) { placed += 1 }
            XCTAssertEqual(gate.entered.wait(timeout: .now() + 2), .success)
            host.path = [Route("other_path")]
            gate.release.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 0)
            XCTAssertNil(host.screens[target])
            host.path = []
            await drainHost(host)
        }

        // 2. sheet change aborts place.
        do {
            let target = Route("nav_sheet", ["id": "1"])
            let gate = gatedEngine.gateRender(screen: "nav_sheet")
            var placed = 0
            host.ready(target, patience: 10) { placed += 1 }
            XCTAssertEqual(gate.entered.wait(timeout: .now() + 2), .success)
            host.sheet = Route("compose")
            gate.release.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 0)
            XCTAssertNil(host.screens[target])
            host.sheet = nil
            await drainHost(host)
        }

        // 3. guests change aborts place.
        do {
            let target = Route("nav_guests", ["id": "1"])
            let gate = gatedEngine.gateRender(screen: "nav_guests")
            let guestStack = NSObject()
            var placed = 0
            host.ready(target, patience: 10) { placed += 1 }
            XCTAssertEqual(gate.entered.wait(timeout: .now() + 2), .success)
            host.visited([Route("guest_screen")], in: ObjectIdentifier(guestStack))
            gate.release.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 0)
            XCTAssertNil(host.screens[target])
            host.visited([], in: ObjectIdentifier(guestStack))
            await drainHost(host)
        }

        // 4. Direct root change aborts place via the self.root == from.root guard in put().
        do {
            let target = Route("nav_root", ["id": "1"])
            let gate = gatedEngine.gateRender(screen: "nav_root")
            var placed = 0
            host.ready(target, patience: 10) { placed += 1 }
            XCTAssertEqual(gate.entered.wait(timeout: .now() + 2), .success)
            host.root = billing
            gate.release.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 0)
            XCTAssertNil(host.screens[target])
            XCTAssertEqual(host.root, billing)
            host.root = mailbox
        }

        // 5. Navigating away via path, sheet, or guests while EngineThread is blocked (before patience
        //    expires) cancels the abandoned ready() immediately: skips act("open") and allows retap
        //    for the same route from the new location.
        do {
            let readyClock = ManualReadyClock()
            readyClock.install(on: host)
            final class GuestStackToken {}
            let guestStack = GuestStackToken()
            let navAwayMutations: [(String, () -> Void, () -> Void)] = [
                ("path", { host.path = [Route("away_path")] }, { host.path = [] }),
                ("sheet", { host.sheet = Route("away_sheet") }, { host.sheet = nil }),
                ("guests", { host.visited([Route("away_guest")], in: ObjectIdentifier(guestStack)) }, { host.visited([], in: ObjectIdentifier(guestStack)) }),
            ]
            for (label, mutate, cleanup) in navAwayMutations {
                let blockEntered = DispatchSemaphore(value: 0)
                let releaseBlock = DispatchSemaphore(value: 0)
                defer { releaseBlock.signal() }
                gatedEngine.base.calls = []
                host.thread.run {
                    blockEntered.signal()
                    _ = releaseBlock.wait(timeout: .now() + 5)
                }
                XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

                let target = Route("nav_cancel_\(label)", ["id": "1"])
                let beforeTimers = readyClock.entries.count
                var firstPlaced = 0
                host.ready(target, patience: 10) { firstPlaced += 1 }
                XCTAssertEqual(readyClock.entries.count, beforeTimers + 1)

                mutate()
                XCTAssertTrue(readyClock.entries[beforeTimers].cancelled, "\(label) navigation away must cancel pending ready timer immediately")

                // Tapping replace for the same route from the new location must not be swallowed as a duplicate tap.
                var retapPlaced = 0
                host.ready(target, patience: 10) { retapPlaced += 1 }
                XCTAssertEqual(readyClock.entries.count, beforeTimers + 2, "retap after \(label) navigation away must schedule a fresh ready()")

                releaseBlock.signal()
                await drainHost(host)
                XCTAssertEqual(firstPlaced, 0, "abandoned ready() after \(label) navigation away must never place")
                XCTAssertEqual(retapPlaced, 1, "retap after \(label) navigation away must complete and place")
                XCTAssertEqual(
                    gatedEngine.base.calls.filter { $0 == "action nav_cancel_\(label) id=1 open" }.count,
                    1,
                    "abandoned ready() before \(label) navigation away must skip act(\"open\"), leaving only the retap open: \(gatedEngine.base.calls)"
                )

                cleanup()
                await drainHost(host)
            }
        }
    }

    @MainActor
    func testReadyOnStoppedAndDeallocatedHostDoesNotPlaceOrRetainHost() async throws {
        // 1. Stopped host does not schedule patience fallback or invoke place().
        do {
            let localEngine = FakeEngine()
            let host = await makeReadyHost(engine: localEngine)
            let readyClock = ManualReadyClock()
            readyClock.install(on: host)
            host.thread.stop()
            host.thread.wait()

            var placed = 0
            host.ready(Route("stopped_1"), patience: 0.4) { placed += 1 }
            host.ready(Route("stopped_2"), patience: 0) { placed += 1 }
            XCTAssertEqual(readyClock.entries.count, 0, "stopped host must not schedule any patience timer")
            XCTAssertEqual(placed, 0, "ready() on a stopped host must never invoke place()")
        }

        // 2. Pending ready() (coming + told) cancels timers deterministically on deinit and releases captured
        //    objects immediately even with the real DispatchSourceTimer scheduler (no wall-clock sleep).
        do {
            final class Sentinel {}

            // 2a. ManualReadyClock proves both coming and told timers are cancelled in deinit.
            do {
                let localEngine = FakeEngine()
                let localClock = ManualReadyClock()
                let gateEntered = DispatchSemaphore(value: 0)
                let releaseGate = DispatchSemaphore(value: 0)
                defer { releaseGate.signal() }
                weak var weakHost: AppHost?

                do {
                    let ephemeral = await makeReadyHost(engine: localEngine)
                    weakHost = ephemeral
                    localClock.install(on: ephemeral)

                    // Arm a told timer via a completed ready() whose place() does not call tellOpened().
                    ephemeral.ready(Route("dealloc_told"), patience: 10) {}
                    await drainHost(ephemeral)
                    XCTAssertEqual(localClock.entries.count, 2, "expected coming timer and 1s told timer")
                    XCTAssertTrue(localClock.entries[0].cancelled, "completed coming timer should be cancelled")
                    XCTAssertFalse(localClock.entries[1].cancelled, "armed told timer should be active before deinit")

                    // Arm a pending coming timer while EngineThread is blocked.
                    ephemeral.thread.run {
                        gateEntered.signal()
                        _ = releaseGate.wait(timeout: .now() + 5)
                    }
                    XCTAssertEqual(gateEntered.wait(timeout: .now() + 2), .success)
                    ephemeral.ready(Route("dealloc_coming"), patience: 10) {}
                    XCTAssertEqual(localClock.entries.count, 3)
                    XCTAssertFalse(localClock.entries[2].cancelled, "pending coming timer should be active before deinit")
                }

                XCTAssertNil(weakHost, "pending coming and told timers must not retain AppHost")
                XCTAssertTrue(localClock.entries[1].cancelled, "deinit must cancel active told timer")
                XCTAssertTrue(localClock.entries[2].cancelled, "deinit must cancel active coming timer")
                releaseGate.signal()
            }

            // 2b. Real DispatchSourceTimer with a realistic Opens.replace closure releases both AppHost
            //     and a sentinel captured by place() immediately on deallocation.
            do {
                let localEngine = FakeEngine()
                let gateEntered = DispatchSemaphore(value: 0)
                let releaseGate = DispatchSemaphore(value: 0)
                let postReadyDrained = DispatchSemaphore(value: 0)
                defer { releaseGate.signal() }
                var placed = 0
                weak var weakHost: AppHost?
                weak var weakSentinel: Sentinel?
                var retainedOpens: Opens?
                let modal = ModalRouteState(root: Route("modal_root"))

                do {
                    let ephemeral = await makeReadyHost(engine: localEngine)
                    weakHost = ephemeral
                    modal.attach(to: ephemeral, parent: nil)
                    await drainHost(ephemeral)
                    let opens = modal.opens(host: ephemeral)
                    retainedOpens = opens
                    let replace = try XCTUnwrap(opens.replace)
                    ephemeral.thread.run {
                        gateEntered.signal()
                        _ = releaseGate.wait(timeout: .now() + 5)
                    }
                    XCTAssertEqual(gateEntered.wait(timeout: .now() + 2), .success)

                    let sentinel = Sentinel()
                    weakSentinel = sentinel
                    let target = Route("dealloc_ready")
                    ephemeral.ready(target, patience: 10) {
                        _ = sentinel
                        placed += 1
                        replace(target)
                    }
                    ephemeral.tellOpened(Route("dealloc_open"))
                    // Marker queued behind ready()'s engine-thread block so we can deterministically
                    // wait for the thread queue to drain after releasing the gate (without sleeping).
                    ephemeral.thread.run { postReadyDrained.signal() }
                }

                XCTAssertNil(weakHost, "queued ready() with ModalRouteState Opens closures, tellOpened(), and patience timer must not retain AppHost")
                releaseGate.signal()
                XCTAssertEqual(postReadyDrained.wait(timeout: .now() + 2), .success)
                XCTAssertNil(weakSentinel, "deinit must cancel DispatchSourceTimer and release place() captures immediately instead of waiting for patience")
                XCTAssertEqual(placed, 0, "deallocated host must never invoke place()")
                retainedOpens?.sheet?(Route("after_dealloc"))
                retainedOpens?.replace?(Route("after_dealloc"))
            }
        }
    }

    @MainActor
    func testTimedRouteDefaultScheduleTimeoutFiresOnMainActorAndSupportsCancellation() async {
        var firedCount = 0
        var ranOnMainThread = false
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            _ = AppHost.TimedRoute.defaultScheduleTimeout(0.01) {
                firedCount += 1
                ranOnMainThread = Thread.isMainThread
                continuation.resume()
            }
        }
        XCTAssertEqual(firedCount, 1)
        XCTAssertTrue(ranOnMainThread)

        final class CapturedSentinel {}
        weak var weakSentinel: CapturedSentinel?
        var cancelledFired = false
        do {
            let sentinel = CapturedSentinel()
            weakSentinel = sentinel
            let cancel = AppHost.TimedRoute.defaultScheduleTimeout(0.01) {
                _ = sentinel
                cancelledFired = true
            }
            cancel()
        }
        XCTAssertNil(weakSentinel, "cancelling defaultScheduleTimeout must clear the timer handler immediately")

        // Let a second 0.02s real timer fire so the cancelled 0.01s timer's deadline has passed without sleeping directly.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            _ = AppHost.TimedRoute.defaultScheduleTimeout(0.02) {
                continuation.resume()
            }
        }
        XCTAssertFalse(cancelledFired, "cancelled defaultScheduleTimeout must never fire")
    }

    @MainActor
    func testMidFlightAskerChangedDropsOpenErrorsAndSyncNotices() async {
        let gatedEngine = ReadyGateEngine()
        let syncClock = ManualClock()
        let host = await makeReadyHost(engine: gatedEngine, clock: syncClock)
        let readyClock = ManualReadyClock()
        readyClock.install(on: host)

        // 1. Failing act("open") followed by mid-flight askerChanged() must not leak an error banner.
        do {
            gatedEngine.base.raises = ["action"]
            defer { gatedEngine.base.raises = [] }
            let target = Route("failing_open_midflight", ["id": "1"])
            let actionGate = gatedEngine.gateActionAfter(screen: "failing_open_midflight")
            host.ready(target, patience: 10) {}
            XCTAssertEqual(actionGate.entered.wait(timeout: .now() + 2), .success)
            host.askerChanged()
            syncClock.fire()
            actionGate.release.signal()
            await drainHost(host)
            XCTAssertEqual(host.status.error, "", "mid-flight askerChanged() must drop stale open failure banner")
        }

        // 2. recordsChanged() emitting sync_notice: during mid-flight askerChanged() must not leak stale notices.
        do {
            let staleNotice = """
            {"id":"stale-open-notice","mutation_id":"m-stale","kind":"rejected","record_type":"MailEntry","record_id":"r-stale","operation":"update","reason":"Old account rejected","attempted_changes":{},"server_attributes":{},"server_version":1}
            """
            gatedEngine.base.noticeAfter = ["action": "records_changed\nsync_notice:" + staleNotice]
            defer { gatedEngine.base.noticeAfter = [:] }
            let target = Route("notice_open_midflight", ["id": "2"])
            let noticeGate = gatedEngine.gateNextNotice()
            host.ready(target, patience: 10) {}
            XCTAssertEqual(noticeGate.entered.wait(timeout: .now() + 2), .success)
            host.askerChanged()
            syncClock.fire()
            noticeGate.release.signal()
            await drainHost(host)
            XCTAssertTrue(host.notices.isEmpty, "mid-flight askerChanged() must drop stale sync notices from open: \(host.notices.map(\.id))")
        }
    }

    @MainActor
    func testStartUnavailableRecoveryAndBootFailureFenceStaleTellOpened() async {
        let gatedEngine = ReadyGateEngine()
        let host = await makeReadyHost(engine: gatedEngine)
        let readyClock = ManualReadyClock()
        readyClock.install(on: host)

        // 1. Transition databaseState -> .unavailable, then recover via start().
        host.thread.run { host.databaseState = .unavailable("store unavailable") }
        await drainHost(host)

        // Capture a tellOpened() queued while the host is recovering from .unavailable -> .open(store).
        let staleRecoveryTarget = Route("stale_after_unavailable_recovery", ["id": "1"])
        let gateEntered = DispatchSemaphore(value: 0)
        let releaseGate = DispatchSemaphore(value: 0)
        defer { releaseGate.signal() }
        host.thread.run {
            gateEntered.signal()
            _ = releaseGate.wait(timeout: .now() + 5)
        }
        XCTAssertEqual(gateEntered.wait(timeout: .now() + 2), .success)

        gatedEngine.base.calls = []
        host.start()
        host.tellOpened(staleRecoveryTarget)
        releaseGate.signal()
        await drainHost(host)
        XCTAssertFalse(
            gatedEngine.base.calls.contains { $0.contains("stale_after_unavailable_recovery") },
            "start() recovering from .unavailable must advance pagingStoreEpoch and reject stale tellOpened: \(gatedEngine.base.calls)"
        )

        // 2. Transition .open(store) -> .closed on a failing start() must also advance pagingStoreEpoch and fence stale tellOpened().
        let staleBootFailTarget = Route("stale_after_boot_failure", ["id": "2"])
        let failGateEntered = DispatchSemaphore(value: 0)
        let failReleaseGate = DispatchSemaphore(value: 0)
        defer { failReleaseGate.signal() }
        host.thread.run {
            failGateEntered.signal()
            _ = failReleaseGate.wait(timeout: .now() + 5)
        }
        XCTAssertEqual(failGateEntered.wait(timeout: .now() + 2), .success)

        gatedEngine.base.boots = false
        defer { gatedEngine.base.boots = true }
        gatedEngine.base.calls = []
        host.start()
        host.tellOpened(staleBootFailTarget)
        failReleaseGate.signal()
        await drainHost(host)
        XCTAssertFalse(
            gatedEngine.base.calls.contains { $0.contains("stale_after_boot_failure") },
            "start() failing boot from .open must advance pagingStoreEpoch and reject stale tellOpened: \(gatedEngine.base.calls)"
        )
    }

    @MainActor
    func testNonMutatingDrawAfterFencedOrPlacedOpenDoesNotLeakOrDoubleNotify() async {
        func syncNoticeJSON(id: String) -> String {
            """
            {"id":"\(id)","mutation_id":"m-\(id)","kind":"rejected","record_type":"MailEntry","record_id":"r-\(id)","operation":"update","reason":"Rejected","attempted_changes":{},"server_attributes":{},"server_version":1}
            """
        }

        // 1a. Mid-flight askerChanged() after ready()'s act("open") leaves non-destructive engine.notice()
        //     populated; a subsequent show() -> draw(recordsChanged: false) must not leak notices or changed?().
        do {
            let gatedEngine = ReadyGateEngine()
            let syncClock = ManualClock()
            let host = await makeReadyHost(engine: gatedEngine, clock: syncClock)
            let readyClock = ManualReadyClock()
            readyClock.install(on: host)
            var changedCount = 0
            host.changed = { changedCount += 1 }

            gatedEngine.base.noticeAfter = ["action": "records_changed\nsync_notice:" + syncNoticeJSON(id: "leaked-ready")]
            let target = Route("dirty_notice_ready", ["id": "1"])
            let actionGate = gatedEngine.gateActionAfter(screen: "dirty_notice_ready")
            host.ready(target, patience: 10) {}
            XCTAssertEqual(actionGate.entered.wait(timeout: .now() + 2), .success)
            host.askerChanged()
            actionGate.release.signal()
            await drainHost(host)

            // Trigger a non-mutating show() -> draw(recordsChanged: false) without running sync_plan first.
            host.show()
            await drainHost(host)

            XCTAssertEqual(changedCount, 0, "show() after fenced ready() must not fire host.changed from dirty ir_notice")
            XCTAssertTrue(host.notices.isEmpty, "show() after fenced ready() must not leak previous account sync notices: \(host.notices.map(\.id))")
        }

        // 1b. Mid-flight askerChanged() after tellOpened()'s act("open") followed by show() must not leak notices or changed?().
        do {
            let gatedEngine = ReadyGateEngine()
            let syncClock = ManualClock()
            let host = await makeReadyHost(engine: gatedEngine, clock: syncClock)
            var changedCount = 0
            host.changed = { changedCount += 1 }

            gatedEngine.base.noticeAfter = ["action": "records_changed\nsync_notice:" + syncNoticeJSON(id: "leaked-tell")]
            let target = Route("dirty_notice_tell", ["id": "2"])
            let actionGate = gatedEngine.gateActionAfter(screen: "dirty_notice_tell")
            host.tellOpened(target)
            XCTAssertEqual(actionGate.entered.wait(timeout: .now() + 2), .success)
            host.askerChanged()
            actionGate.release.signal()
            await drainHost(host)

            host.show()
            await drainHost(host)

            XCTAssertEqual(changedCount, 0, "show() after fenced tellOpened() must not fire host.changed from dirty ir_notice")
            XCTAssertTrue(host.notices.isEmpty, "show() after fenced tellOpened() must not leak previous account sync notices: \(host.notices.map(\.id))")
        }

        // 2a. patience <= 0 ready() whose place() mutates host.path (triggering show() -> draw(recordsChanged: false))
        //     must notify host.changed exactly once, not twice.
        do {
            let gatedEngine = ReadyGateEngine()
            let host = await makeReadyHost(engine: gatedEngine)
            let readyClock = ManualReadyClock()
            readyClock.install(on: host)
            var changedCount = 0
            host.changed = { changedCount += 1 }
            gatedEngine.base.noticeAfter = ["action": "records_changed\nsync_notice:" + syncNoticeJSON(id: "open-zero")]

            let target = Route("zero_patience_path", ["id": "3"])
            host.ready(target, patience: 0) {
                host.path.append(target)
            }
            await drainHost(host)

            XCTAssertEqual(changedCount, 1, "patience <= 0 ready() placed into host.path must fire host.changed exactly once")
            XCTAssertEqual(host.notices.map(\.id), ["open-zero"])
        }

        // 2b. Timed-out ready() whose place() mutates host.path (triggering show() -> draw(recordsChanged: false))
        //     must notify host.changed exactly once, not twice.
        do {
            let gatedEngine = ReadyGateEngine()
            let host = await makeReadyHost(engine: gatedEngine)
            let readyClock = ManualReadyClock()
            readyClock.install(on: host)
            var changedCount = 0
            host.changed = { changedCount += 1 }
            gatedEngine.base.noticeAfter = ["action": "records_changed\nsync_notice:" + syncNoticeJSON(id: "open-timeout")]

            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let target = Route("timed_out_path", ["id": "4"])
            let beforeTimers = readyClock.entries.count
            host.ready(target, patience: 0.4) {
                host.path.append(target)
            }
            readyClock.entries[beforeTimers].fireIfActive()
            releaseBlock.signal()
            await drainHost(host)

            XCTAssertEqual(changedCount, 1, "timed-out ready() placed into host.path must fire host.changed exactly once")
            XCTAssertEqual(host.notices.map(\.id), ["open-timeout"])
        }

        // 2c. Direct path push (triggering path.didSet -> tellOpened() + show()) notifies host.changed
        //     and merges sync notices exactly once.
        do {
            let gatedEngine = ReadyGateEngine()
            let host = await makeReadyHost(engine: gatedEngine)
            var changedCount = 0
            host.changed = { changedCount += 1 }
            gatedEngine.base.noticeAfter = ["action": "records_changed\nsync_notice:" + syncNoticeJSON(id: "open-direct")]

            let target = Route("direct_tell_opened", ["id": "5"])
            host.path.append(target)
            await drainHost(host)

            XCTAssertEqual(changedCount, 1, "direct tellOpened() followed by show() must fire host.changed exactly once")
            XCTAssertEqual(host.notices.map(\.id), ["open-direct"])
        }
    }

    @MainActor
    func testReadyAndTellOpenedHandleUnavailableStoreAndPreToldOpenArgsNilBranch() async {
        // 1. ready() and tellOpened() while databaseState == .unavailable(message):
        //    zero engine action/render calls, no schedule.request(), epoch-fenced status.error, undrawn placement for ready().
        do {
            let gatedEngine = ReadyGateEngine()
            let syncClock = ManualClock()
            let host = await makeReadyHost(engine: gatedEngine, clock: syncClock)
            let readyClock = ManualReadyClock()
            readyClock.install(on: host)
            syncClock.fire()
            await drainHost(host)

            host.thread.run { host.databaseState = .unavailable("local database unavailable") }
            await drainHost(host)

            // 1a. ready() on unavailable store reports error, skips engine action/render and sync, places undrawn.
            gatedEngine.base.calls = []
            let plannedBeforeReady = syncClock.planned.count
            var placed = 0
            let targetA = Route("unavailable_ready", ["id": "1"])
            host.ready(targetA, patience: 10) { placed += 1 }
            await drainHost(host)
            XCTAssertEqual(placed, 1, "ready() on unavailable store must still place undrawn")
            XCTAssertNil(host.screens[targetA], "ready() on unavailable store must not cache a rendered screen")
            XCTAssertEqual(host.status.error, "local database unavailable")
            XCTAssertEqual(syncClock.planned.count, plannedBeforeReady, "ready() on unavailable store must not request sync")
            XCTAssertTrue(gatedEngine.base.calls.isEmpty, "ready() on unavailable store must make zero engine calls: \(gatedEngine.base.calls)")

            // 1b. tellOpened() on unavailable store reports error without engine calls or sync.
            host.dismissError()
            gatedEngine.base.calls = []
            let plannedBeforeTell = syncClock.planned.count
            host.tellOpened(Route("unavailable_tell", ["id": "2"]))
            await drainHost(host)
            XCTAssertEqual(host.status.error, "local database unavailable")
            XCTAssertEqual(syncClock.planned.count, plannedBeforeTell, "tellOpened() on unavailable store must not request sync")
            XCTAssertTrue(gatedEngine.base.calls.isEmpty, "tellOpened() on unavailable store must make zero engine calls: \(gatedEngine.base.calls)")

            // 1c. askerChanged() after performOpen queues report(message, epoch: epoch) drops the unavailable banner.
            host.dismissError()
            host.tellOpened(Route("unavailable_fenced", ["id": "3"]))
            host.thread.wait()
            host.askerChanged()
            await drainHost(host)
            XCTAssertEqual(host.status.error, "", "askerChanged() must drop queued unavailable store error banner")
        }

        // 2. ready(route) while told.route == route and screens[route] == nil (openArgs == nil branch):
        //    skips a second act("open"), renders when open, and skips described(route) when unavailable.
        do {
            let gatedEngine = ReadyGateEngine()
            let host = await makeReadyHost(engine: gatedEngine)
            let readyClock = ManualReadyClock()
            readyClock.install(on: host)

            // 2a. Open store: patience == 0 places undrawn and arms told(route); retrying ready(route) hits
            //     openArgs == nil -> skips second act("open") and renders/caches screen.
            let targetOpen = Route("pretold_open", ["id": "1"])
            host.ready(targetOpen, patience: 0) {}
            await drainHost(host)
            XCTAssertNil(host.screens[targetOpen], "patience == 0 must leave screen undrawn")
            XCTAssertEqual(gatedEngine.base.calls.filter { $0 == "action pretold_open id=1 open" }.count, 1)

            gatedEngine.base.calls = []
            var placedSecond = 0
            host.ready(targetOpen, patience: 10) { placedSecond += 1 }
            await drainHost(host)
            XCTAssertEqual(placedSecond, 1)
            XCTAssertNotNil(host.screens[targetOpen], "pre-told ready() on open store must still render and cache the screen")
            XCTAssertFalse(
                gatedEngine.base.calls.contains { $0.hasPrefix("action pretold_open") },
                "pre-told ready() must skip second act(\"open\"): \(gatedEngine.base.calls)"
            )
            XCTAssertTrue(
                gatedEngine.base.calls.contains { $0.hasPrefix("render pretold_open") },
                "pre-told ready() on open store must call render: \(gatedEngine.base.calls)"
            )

            // 2b. Unavailable store: patience == 0 arms told(route); database then becomes unavailable ->
            //     retrying ready(route) hits openArgs == nil with unavailable store -> skips both open and render.
            let targetUnavailable = Route("pretold_unavailable", ["id": "2"])
            host.ready(targetUnavailable, patience: 0) {}
            await drainHost(host)
            host.thread.run { host.databaseState = .unavailable("unavailable after open") }
            await drainHost(host)

            gatedEngine.base.calls = []
            var placedUnavailable = 0
            host.ready(targetUnavailable, patience: 10) { placedUnavailable += 1 }
            await drainHost(host)
            XCTAssertEqual(placedUnavailable, 1)
            XCTAssertNil(host.screens[targetUnavailable], "pre-told ready() on unavailable store must skip described(route)")
            XCTAssertTrue(
                gatedEngine.base.calls.isEmpty,
                "pre-told ready() on unavailable store must make zero engine calls: \(gatedEngine.base.calls)"
            )
        }
    }

    @MainActor
    func testReadySanitizesNonPositiveAndNonFinitePatience() async {
        XCTAssertEqual(AppHost.sanitizedReadyPatience(0.25), 0.25)
        XCTAssertEqual(AppHost.sanitizedReadyPatience(0), 0)
        XCTAssertEqual(AppHost.sanitizedReadyPatience(-5), 0)
        XCTAssertEqual(AppHost.sanitizedReadyPatience(.nan), AppHost.defaultReadyPatience)
        XCTAssertEqual(AppHost.sanitizedReadyPatience(.infinity), AppHost.defaultReadyPatience)
        XCTAssertEqual(AppHost.sanitizedReadyPatience(-.infinity), AppHost.defaultReadyPatience)
        XCTAssertEqual(AppHost.sanitizedReadyPatience(.greatestFiniteMagnitude), AppHost.maxReadyPatience)

        let gatedEngine = ReadyGateEngine()
        let host = await makeReadyHost(engine: gatedEngine)
        let readyClock = ManualReadyClock()
        readyClock.install(on: host)

        // 1. patience <= 0 falls back immediately without scheduling a timer, notifies changed?(), and deduplicates open.
        for (index, patience) in [0.0, -1.0].enumerated() {
            let target = Route("zero_patience_\(index)", ["id": "\(index)"])
            gatedEngine.base.calls = []
            gatedEngine.base.noticeAfter = ["action": "records_changed"]
            var changedCount = 0
            host.changed = { changedCount += 1 }
            var placed = 0
            var drawnAtPlace: Bool?
            let beforeTimers = readyClock.entries.count
            host.ready(target, patience: patience) {
                placed += 1
                drawnAtPlace = host.screens[target] != nil
                host.tellOpened(target)
            }
            XCTAssertEqual(readyClock.entries.count, beforeTimers, "patience \(patience) must not schedule a timer")
            XCTAssertEqual(placed, 1, "patience \(patience) must fall back immediately")
            XCTAssertEqual(drawnAtPlace, false)
            await drainHost(host)
            XCTAssertEqual(placed, 1, "late engine callback must not double-call place()")
            XCTAssertEqual(changedCount, 1, "patience \(patience) must still notify host.changed when open changes records")
            XCTAssertEqual(
                gatedEngine.base.calls.filter { $0 == "action zero_patience_\(index) id=\(index) open" }.count,
                1,
                "follow-up tellOpened must still deduplicate for patience \(patience)"
            )
            gatedEngine.base.noticeAfter = [:]
            host.changed = nil
        }

        // 2. Non-finite patience (NaN, +infinity, -infinity) falls back to default patience cleanly.
        for (index, patience) in [Double.nan, Double.infinity, -Double.infinity].enumerated() {
            let screenName = "nonfinite_\(index)"
            let target = Route(screenName, ["id": "\(index)"])
            let gate = gatedEngine.gateRender(screen: screenName)
            let beforeTimers = readyClock.entries.count
            var placed = 0
            host.ready(target, patience: patience) { placed += 1 }
            XCTAssertEqual(gate.entered.wait(timeout: .now() + 2), .success)
            XCTAssertEqual(readyClock.entries[beforeTimers].delay, AppHost.defaultReadyPatience)
            XCTAssertEqual(placed, 0, "non-finite patience \(patience) must wait instead of firing immediately")
            gate.release.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 1, "non-finite patience \(patience) must still complete cleanly on render")
            XCTAssertNotNil(host.screens[target])
        }
    }

    @MainActor
    func testReadyCancelledByRootTabLocalWriteTypedOverrideAndOffMainWriteWhilePreservingUnrelatedWrites() async throws {
        final class RootTabsReadyEngine: Engine, @unchecked Sendable {
            let base = FakeEngine()
            private let lock = NSLock()
            private var rootJSON: String

            init(rootJSON: String) {
                self.rootJSON = rootJSON
            }

            func setRootJSON(_ json: String) {
                lock.withLock { rootJSON = json }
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
                   obj["screen"] as? String == "mailbox" {
                    return lock.withLock { rootJSON }
                }
                return base.call(entry, input)
            }
        }

        let tabsJSON = """
        {"kind":"screen","id":"","text":"","action":"","params":{},"args":{},"props":{"local":"tab inbox"},"children":[{"kind":"tabs","id":"","text":"","action":"","params":{},"args":{},"props":{"name":"tab"},"children":[{"kind":"tab","id":"tab-inbox","text":"Inbox","action":"","params":{},"args":{},"props":{"value":"inbox"},"children":[]},{"kind":"tab","id":"tab-sent","text":"Sent","action":"","params":{},"args":{},"props":{"value":"sent"},"children":[]}]}]}
        """
        let tabsEngine = RootTabsReadyEngine(rootJSON: tabsJSON)
        let host = await makeReadyHost(engine: tabsEngine)
        let readyClock = ManualReadyClock()
        readyClock.install(on: host)
        let gate = ReplaceAnnouncementGate()
        defer { gate.reset() }
        gate.install()

        // 1. Writing an unrelated local key or re-writing the already shown tab must NOT cancel in-flight ready().
        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let target = Route("keep_same_tab", ["id": "1"])
            let beforeTimers = readyClock.entries.count
            var placed = 0
            host.ready(target, patience: 0.4) {
                placed += 1
                Opens.tellReplaced()
            }
            XCTAssertEqual(readyClock.entries.count, beforeTimers + 1)

            host.write("unread", to: "filter", on: host.root, moving: false)
            host.write("inbox", to: "tab", on: host.root, moving: false)
            host.typed[host.root] = ["draft": "hello"]
            XCTAssertFalse(readyClock.entries[beforeTimers].cancelled, "unrelated writes and same-tab reselect must not cancel ready()")
            XCTAssertEqual(host.coming.route, target)

            releaseBlock.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 1)
            XCTAssertNotNil(host.screens[target])
            await gate.waitUntilParked(count: 1)
            await gate.releaseAndAwaitAnnouncement(target: 1)
            XCTAssertEqual(gate.announcedCount, 1)
        }

        // 2. Writing a different root tab local cancels in-flight ready() immediately: neither timeout nor completion places or announces.
        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            tabsEngine.base.calls = []
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let target = Route("cancel_local_tab_switch", ["id": "2"])
            let beforeTimers = readyClock.entries.count
            let announcesBefore = gate.waitCalls
            var placed = 0
            host.ready(target, patience: 0.4) {
                placed += 1
                Opens.tellReplaced()
            }
            let timer = readyClock.entries[beforeTimers]
            host.write("sent", to: "tab", on: host.root, moving: false)
            XCTAssertTrue(timer.cancelled, "switching root tab via local write must cancel coming timer immediately")
            XCTAssertNil(host.coming.route)

            timer.fireUnconditionally()
            releaseBlock.signal()
            await drainHost(host)
            await gate.drainMainActor()

            XCTAssertEqual(placed, 0)
            XCTAssertNil(host.screens[target])
            XCTAssertEqual(gate.waitCalls, announcesBefore)
            XCTAssertFalse(tabsEngine.base.calls.contains { $0.contains("cancel_local_tab_switch") }, "\(tabsEngine.base.calls)")
        }

        // 3. Switching root tab via typed override cancels in-flight ready().
        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let target = Route("cancel_typed_tab_switch", ["id": "3"])
            let beforeTimers = readyClock.entries.count
            var placed = 0
            host.ready(target, patience: 0.4) { placed += 1 }
            let timer = readyClock.entries[beforeTimers]

            host.typed[host.root] = ["tab": "inbox"]
            XCTAssertTrue(timer.cancelled, "typed override changing the shown root tab must cancel coming timer")
            XCTAssertNil(host.coming.route)

            timer.fireUnconditionally()
            releaseBlock.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 0)
            XCTAssertNil(host.screens[target])
            host.typed = [:]
            host.write("inbox", to: "tab", on: host.root, moving: false)
        }

        // 4. Off-main local write switching the root tab aborts put() even if timeout fires before the main-queue notification runs.
        do {
            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let target = Route("cancel_offmain_tab_switch", ["id": "4"])
            let beforeTimers = readyClock.entries.count
            var placed = 0
            host.ready(target, patience: 0.4) { placed += 1 }
            let timer = readyClock.entries[beforeTimers]

            DispatchQueue.global().sync {
                host.write("sent", to: "tab", on: host.root, moving: false)
            }
            // Fire timeout synchronously before writeLocalOffMain's async main callback drains.
            timer.fireIfActive()
            XCTAssertEqual(placed, 0, "put(nil) must abort when shownRootTab changed off-main")
            XCTAssertTrue(timer.cancelled)
            XCTAssertNil(host.coming.route)

            releaseBlock.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 0)
            XCTAssertNil(host.screens[target])
        }

        // 5. Redraw landing on main that drops the active root tab cancels in-flight ready() immediately.
        do {
            let oneTabJSON = """
            {"kind":"screen","id":"","text":"","action":"","params":{},"args":{},"props":{"local":"tab inbox"},"children":[{"kind":"tabs","id":"","text":"","action":"","params":{},"args":{},"props":{"name":"tab"},"children":[{"kind":"tab","id":"tab-inbox","text":"Inbox","action":"","params":{},"args":{},"props":{"value":"inbox"},"children":[]}]}]}
            """
            tabsEngine.setRootJSON(oneTabJSON)
            tabsEngine.base.calls = []

            // Run draw() on EngineThread so its main-queue screen update is queued, while root still shows "tab-sent" on main.
            host.show()
            host.thread.wait()

            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let target = Route("cancel_redraw_tab_switch", ["id": "5"])
            let beforeTimers = readyClock.entries.count
            var placed = 0
            host.ready(target, patience: 0.4) { placed += 1 }
            let timer = readyClock.entries[beforeTimers]
            XCTAssertFalse(timer.cancelled)

            // Let draw()'s queued main-queue update apply the 1-tab root screen (switching shownRootTab to "tab-inbox").
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            XCTAssertTrue(timer.cancelled, "root redraw dropping the active tab must cancel coming timer")
            XCTAssertNil(host.coming.route)

            timer.fireUnconditionally()
            releaseBlock.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 0)
            XCTAssertNil(host.screens[target])
            XCTAssertFalse(tabsEngine.base.calls.contains { $0.contains("cancel_redraw_tab_switch") }, "\(tabsEngine.base.calls)")
        }

        // 6. Off-main write with an existing typed override updates synchronized typed snapshot before main flush,
        //    so shownRootTab reflects the switch immediately and put(nil) aborts.
        do {
            tabsEngine.setRootJSON(tabsJSON)
            host.show()
            await drainHost(host)
            host.typed[host.root] = ["tab": "inbox"]
            XCTAssertEqual(host.shownRootTab, "tab-inbox")

            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let target = Route("cancel_offmain_existing_typed_override", ["id": "6"])
            let beforeTimers = readyClock.entries.count
            var placed = 0
            host.ready(target, patience: 0.4) { placed += 1 }
            let timer = readyClock.entries[beforeTimers]

            DispatchQueue.global().sync {
                host.write("sent", to: "tab", on: host.root, moving: false)
            }
            // Before writeLocalOffMain's async main flush drains, typed[root]["tab"] is still "inbox",
            // but shownRootTab must read the synchronized typedState.snapshot ("sent").
            XCTAssertEqual(host.shownRootTab, "tab-sent")
            timer.fireIfActive()
            XCTAssertEqual(placed, 0, "put(nil) must abort using synchronized typed snapshot before main flush")
            XCTAssertTrue(timer.cancelled)
            XCTAssertNil(host.coming.route)

            releaseBlock.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 0)
            XCTAssertNil(host.screens[target])
        }

        // 7. Off-main holdTypedOffMain changing the root tab cancels coming eagerly on main flush (and aborts put() beforehand).
        do {
            host.typed[host.root] = ["tab": "inbox"]
            XCTAssertEqual(host.shownRootTab, "tab-inbox")
            tabsEngine.base.calls = []

            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let target = Route("cancel_offmain_hold_tab_switch", ["id": "7"])
            let beforeTimers = readyClock.entries.count
            var placed = 0
            host.ready(target, patience: 0.4) { placed += 1 }
            let timer = readyClock.entries[beforeTimers]

            DispatchQueue.global().sync {
                host.holdTypedOffMain("sent", for: "tab", on: host.root)
            }
            XCTAssertEqual(host.shownRootTab, "tab-sent")

            // Drain holdTypedOffMain's main-queue flush: it must eagerly cancel coming and its timer.
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            XCTAssertTrue(timer.cancelled, "holdTypedOffMain changing root tab must eagerly cancel coming timer")
            XCTAssertNil(host.coming.route)

            timer.fireUnconditionally()
            releaseBlock.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 0)
            XCTAssertNil(host.screens[target])
            XCTAssertFalse(tabsEngine.base.calls.contains { $0.contains("cancel_offmain_hold_tab_switch") }, "\(tabsEngine.base.calls)")
        }

        // 8. Root redraw transitioning from a non-tabs screen (coming.tab == nil) into a tabs screen cancels coming eagerly.
        do {
            let nonTabsJSON = """
            {"kind":"screen","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":[{"kind":"text","id":"hello","text":"Plain","action":"","params":{},"args":{},"props":{},"children":[]}]}
            """
            tabsEngine.setRootJSON(nonTabsJSON)
            host.show()
            await drainHost(host)
            XCTAssertNil(host.shownRootTab)

            tabsEngine.setRootJSON(tabsJSON)
            tabsEngine.base.calls = []
            host.show()
            host.thread.wait()

            let blockEntered = DispatchSemaphore(value: 0)
            let releaseBlock = DispatchSemaphore(value: 0)
            defer { releaseBlock.signal() }
            host.thread.run {
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 5)
            }
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)

            let target = Route("cancel_non_tabs_to_tabs_redraw", ["id": "8"])
            let beforeTimers = readyClock.entries.count
            var placed = 0
            host.ready(target, patience: 0.4) { placed += 1 }
            let timer = readyClock.entries[beforeTimers]
            XCTAssertNil(host.coming.tab)
            XCTAssertFalse(timer.cancelled)

            // Let draw()'s main-queue update apply the tabs root screen: coming must cancel eagerly.
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            XCTAssertEqual(host.shownRootTab, "tab-sent")
            XCTAssertTrue(timer.cancelled, "root redraw from non-tabs to tabs must eagerly cancel coming timer")
            XCTAssertNil(host.coming.route)

            timer.fireUnconditionally()
            releaseBlock.signal()
            await drainHost(host)
            XCTAssertEqual(placed, 0)
            XCTAssertNil(host.screens[target])
            XCTAssertFalse(tabsEngine.base.calls.contains { $0.contains("cancel_non_tabs_to_tabs_redraw") }, "\(tabsEngine.base.calls)")
        }
    }
}
