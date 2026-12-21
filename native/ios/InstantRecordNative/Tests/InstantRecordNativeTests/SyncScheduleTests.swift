import XCTest
@testable import InstantRecordNative

final class SyncScheduleTests: XCTestCase {
    private let clock = ManualClock()
    private var passes = 0
    private lazy var schedule = SyncSchedule(pace: .init(delay: 0.3, retry: 2, ceiling: 10, poll: 5), clock: clock) { self.passes += 1 }

    func testRequestsMadeCloseTogetherRunOnePass() {
        schedule.request()
        schedule.request()
        schedule.request()
        clock.fire()

        XCTAssertEqual(1, passes)
        XCTAssertEqual([0.3], clock.planned)
        XCTAssertFalse(clock.waiting)
    }

    func testARequestDuringAPassRunsOneMoreAfterIt() {
        schedule.request()
        clock.fire()
        schedule.request()
        schedule.request()
        XCTAssertEqual(1, passes)

        schedule.finished(ok: true, pending: 0)
        clock.fire()

        XCTAssertEqual(2, passes)
    }

    func testAPassThatCouldNotReachTheServerIsTriedAgainAfterLongerAndLonger() {
        schedule.request()
        for _ in 0..<5 {
            clock.fire()
            schedule.finished(ok: false, pending: 1)
        }

        XCTAssertEqual(5, passes)
        XCTAssertEqual([0.3, 2, 4, 8, 10, 10], clock.planned)
    }

    func testWritesStillWaitingAfterAPassAreTriedAgain() {
        schedule.request()
        clock.fire()
        schedule.finished(ok: true, pending: 2)

        XCTAssertEqual([0.3, 2], clock.planned)
        XCTAssertTrue(clock.waiting)
    }

    func testWritesAServerKeepsRefusingAreTriedLessAndLessOften() {
        schedule.request()
        for _ in 0..<5 {
            clock.fire()
            schedule.finished(ok: true, pending: 2)
        }

        XCTAssertEqual([0.3, 2, 4, 8, 10, 10], clock.planned)

        clock.fire()
        schedule.finished(ok: true, pending: 0)
        schedule.request()
        clock.fire()
        schedule.finished(ok: true, pending: 1)

        XCTAssertEqual(2, clock.planned.last, "the wait did not start over once everything had been sent")
    }

    func testTheNetworkComingBackRunsAPassAtOnceAndStartsTheWaitOver() {
        schedule.request()
        clock.fire()
        schedule.finished(ok: false, pending: 1)
        clock.fire()
        schedule.finished(ok: false, pending: 1)

        schedule.reachable()
        clock.fire()
        schedule.finished(ok: false, pending: 1)

        XCTAssertEqual(3, passes)
        XCTAssertEqual([0.3, 2, 4, 0, 2], clock.planned)
    }

    func testAGoodPassWithNothingWaitingPlansNothingInTheBackground() {
        schedule.request()
        clock.fire()
        schedule.finished(ok: true, pending: 0)

        XCTAssertFalse(clock.waiting)
    }

    func testInFrontAPassRunsAtOnceAndThenOnTheTimer() {
        schedule.front(true)
        clock.fire()
        schedule.finished(ok: true, pending: 0)
        clock.fire()
        schedule.finished(ok: true, pending: 0)

        XCTAssertEqual(2, passes)
        XCTAssertEqual([0, 5, 5], clock.planned)
    }

    func testLeavingTheFrontStopsTheTimer() {
        schedule.front(true)
        clock.fire()
        schedule.finished(ok: true, pending: 0)
        schedule.front(false)

        XCTAssertFalse(clock.waiting)
        XCTAssertEqual(1, passes)
    }

    func testASoonerPassReplacesALaterOne() {
        schedule.front(true)
        clock.fire()
        schedule.finished(ok: true, pending: 0)
        schedule.request()

        XCTAssertEqual([0, 5, 0.3], clock.planned)
    }

    func testHeldMutationsScheduleAPassAtNextReleaseWithoutBackoff() {
        schedule.request()
        clock.fire()
        schedule.finished(ok: true, pending: 0, nextRelease: 4.5)

        XCTAssertEqual([0.3, 4.5], clock.planned)
        XCTAssertTrue(clock.waiting)

        // Backoff was reset because ok && pending == 0: a subsequent failure retries at base pace.
        clock.fire()
        schedule.finished(ok: false, pending: 1)
        XCTAssertEqual(2, clock.planned.last)
    }

    func testSoonerPollStillWinsOverALaterNextReleaseWhileInFront() {
        schedule.front(true)
        clock.fire()
        schedule.finished(ok: true, pending: 0, nextRelease: 12)

        XCTAssertEqual([0, 5], clock.planned)
    }

    func testDeinitCancelsPendingScheduledWork() {
        let localClock = ManualClock()
        var runs = 0
        var localSchedule: SyncSchedule? = SyncSchedule(clock: localClock) { runs += 1 }

        localSchedule?.request()
        XCTAssertTrue(localClock.waiting)

        localSchedule = nil
        XCTAssertFalse(localClock.waiting)
        localClock.fire()
        XCTAssertEqual(0, runs)
    }

    func testPaceSanitizesNegativeZeroAndNonFiniteValues() {
        let valid = SyncSchedule.Pace(delay: 0, retry: 0.25, ceiling: 4, poll: 15)
        XCTAssertEqual(SyncSchedule.Pace(delay: 0, retry: 0.25, ceiling: 4, poll: 15), valid)

        let negative = SyncSchedule.Pace(delay: -2, retry: 0, ceiling: -10, poll: -3)
        XCTAssertEqual(0, negative.delay)
        XCTAssertEqual(5, negative.retry)
        XCTAssertEqual(60, negative.ceiling)
        XCTAssertEqual(0, negative.poll)

        let nonFinite = SyncSchedule.Pace(delay: .nan, retry: .infinity, ceiling: -.infinity, poll: .infinity)
        XCTAssertEqual(0.3, nonFinite.delay)
        XCTAssertEqual(5, nonFinite.retry)
        XCTAssertEqual(60, nonFinite.ceiling)
        XCTAssertEqual(0, nonFinite.poll)

        let inverted = SyncSchedule.Pace(delay: 1, retry: 20, ceiling: 5, poll: .nan)
        XCTAssertEqual(1, inverted.delay)
        XCTAssertEqual(20, inverted.retry)
        XCTAssertEqual(20, inverted.ceiling)
        XCTAssertEqual(0, inverted.poll)
    }

    func testPostInitMutatedPaceIsSanitizedWhenScheduleRuns() {
        var pace = SyncSchedule.Pace()
        pace.delay = -1
        pace.retry = 0
        pace.ceiling = -5
        pace.poll = .infinity

        let localClock = ManualClock()
        var runs = 0
        let localSchedule = SyncSchedule(pace: pace, clock: localClock) { runs += 1 }

        localSchedule.front(true)
        localClock.fire()
        localSchedule.finished(ok: true, pending: 0)
        XCTAssertFalse(localClock.waiting, "non-finite poll must be disabled")

        localSchedule.request()
        for _ in 0..<5 {
            localClock.fire()
            localSchedule.finished(ok: false, pending: 1)
        }

        XCTAssertEqual(6, runs)
        XCTAssertEqual([0, 0, 5, 10, 20, 40, 60], localClock.planned)
    }

    func testNonFiniteNextReleaseIsIgnoredAndNegativeClampsToZero() {
        for bad in [TimeInterval.nan, .infinity, -.infinity] {
            let localClock = ManualClock()
            let localSchedule = SyncSchedule(pace: .init(delay: 0.3, retry: 2, ceiling: 10, poll: 0), clock: localClock) {}
            localSchedule.request()
            localClock.fire()
            localSchedule.finished(ok: true, pending: 0, nextRelease: bad)
            XCTAssertFalse(localClock.waiting, "non-finite nextRelease should not schedule a pass")
        }

        let localClock = ManualClock()
        let localSchedule = SyncSchedule(pace: .init(delay: 0.3, retry: 2, ceiling: 10, poll: 0), clock: localClock) {}
        localSchedule.request()
        localClock.fire()
        localSchedule.finished(ok: true, pending: 0, nextRelease: -2)
        XCTAssertEqual([0.3, 0], localClock.planned)
    }

    func testNetworkPathGuardsDoubleStartAndReleasesCleanly() {
        final class WeakRef {
            weak var object: AnyObject?
            init(_ object: AnyObject) { self.object = object }
        }

        var path: NetworkPath? = NetworkPath()
        let ref = WeakRef(path!)
        path?.watch {}
        path?.watch {}
        path = nil
        XCTAssertNil(ref.object, "pathUpdateHandler must not retain NetworkPath")

        var unwatched: NetworkPath? = NetworkPath()
        let unwatchedRef = WeakRef(unwatched!)
        unwatched = nil
        XCTAssertNil(unwatchedRef.object)
    }

    func testPlanComparesDeadlinesAgainstElapsedTime() {
        final class AdvancingClock: Timekeeper {
            var now: TimeInterval = 0
            private(set) var planned: [TimeInterval] = []
            private var block: (() -> Void)?

            func after(_ seconds: TimeInterval, _ block: @escaping () -> Void) -> () -> Void {
                planned.append(seconds)
                self.block = block
                return { self.block = nil }
            }

            func fire() {
                let due = block
                block = nil
                due?()
            }
        }

        let advancing = AdvancingClock()
        var runs = 0
        let localSchedule = SyncSchedule(pace: .init(delay: 0.3, retry: 2, ceiling: 10, poll: 5), clock: advancing) { runs += 1 }

        localSchedule.front(true)
        advancing.fire()
        localSchedule.finished(ok: true, pending: 0)
        XCTAssertEqual([0, 5], advancing.planned)

        advancing.now = 4.8
        localSchedule.request()
        XCTAssertEqual([0, 5], advancing.planned, "sooner remaining timer must not be pushed back by a later request")

        localSchedule.now()
        XCTAssertEqual([0, 5, 0], advancing.planned)
        advancing.fire()
        XCTAssertEqual(2, runs)

        advancing.now = .nan
        localSchedule.finished(ok: true, pending: 0)
        XCTAssertEqual([0, 5, 0, 5], advancing.planned)
    }

    func testStaleOrSynchronousTimekeeperCallbacksAreGuarded() {
        final class StaleClock: Timekeeper {
            var blocks: [() -> Void] = []
            var cancelledCount = 0
            func after(_ seconds: TimeInterval, _ block: @escaping () -> Void) -> () -> Void {
                blocks.append(block)
                return { self.cancelledCount += 1 }
            }
        }

        let staleClock = StaleClock()
        var runs = 0
        let local = SyncSchedule(pace: .init(delay: 0.3, retry: 2, ceiling: 10, poll: 0), clock: staleClock) { runs += 1 }
        local.request()
        local.front(false)
        staleClock.blocks[0]()
        XCTAssertEqual(0, runs, "stale timer callback firing after front(false) must be ignored")

        local.request()
        staleClock.blocks[1]()
        local.finished(ok: true, pending: 0)
        staleClock.blocks[1]()
        XCTAssertEqual(1, runs, "duplicate firing of the same timer callback must be ignored even after pass finishes")

        local.request()
        let supersededIndex = staleClock.blocks.count - 1
        local.now()
        let replacementIndex = staleClock.blocks.count - 1
        staleClock.blocks[supersededIndex]()
        XCTAssertEqual(1, runs, "timer callback superseded by a sooner plan() must be ignored")
        staleClock.blocks[replacementIndex]()
        XCTAssertEqual(2, runs, "replacement timer callback must run")
        local.finished(ok: true, pending: 0)

        final class SyncClock: Timekeeper {
            var cancelled: [Int] = []
            private var nextId = 0
            func after(_ seconds: TimeInterval, _ block: @escaping () -> Void) -> () -> Void {
                nextId += 1
                let id = nextId
                if id == 1 {
                    block()
                }
                return { self.cancelled.append(id) }
            }
        }

        let syncClock = SyncClock()
        var syncRuns = 0
        var syncSchedule: SyncSchedule?
        syncSchedule = SyncSchedule(pace: .init(delay: 0.3, retry: 2, ceiling: 10, poll: 0), clock: syncClock) {
            syncRuns += 1
            syncSchedule?.finished(ok: false, pending: 1)
        }
        syncSchedule?.request()
        XCTAssertEqual(1, syncRuns)
        XCTAssertEqual([], syncClock.cancelled)

        syncSchedule?.front(false)
        XCTAssertEqual([2], syncClock.cancelled, "front(false) must cancel the retry handle, not the already-fired handle")
        syncSchedule = nil
    }

    func testSpuriousFinishedWhenNotRunningIsIgnored() {
        schedule.finished(ok: false, pending: 1)
        XCTAssertFalse(clock.waiting)
        XCTAssertEqual([], clock.planned)

        schedule.request()
        clock.fire()
        schedule.finished(ok: false, pending: 1)
        XCTAssertEqual([0.3, 2], clock.planned)
    }

    func testNetworkPathConcurrentWatchCallsCompleteRaceFreeAndRelease() {
        weak var weakPath: NetworkPath?
        do {
            let path = NetworkPath()
            weakPath = path
            DispatchQueue.concurrentPerform(iterations: 8) { _ in
                path.watch {}
            }
        }
        XCTAssertNil(weakPath, "NetworkPath must release cleanly after concurrent watch calls")
    }

    func testResetBackoffRestoresBaseRetryWaitWithoutSchedulingOnItsOwn() {
        schedule.request()
        clock.fire()
        schedule.finished(ok: false, pending: 1)
        clock.fire()
        schedule.finished(ok: false, pending: 1)
        XCTAssertEqual([0.3, 2, 4], clock.planned)

        schedule.resetBackoff()
        XCTAssertEqual([0.3, 2, 4], clock.planned, "resetBackoff must not plan a pass by itself")

        schedule.now()
        clock.fire()
        schedule.finished(ok: false, pending: 1)
        XCTAssertEqual([0.3, 2, 4, 0, 2], clock.planned)
    }

    func testImmediateFollowUpsDuringARunningPassScheduleAtZeroDelay() {
        // now() during a running pass schedules follow-up at 0s, not pace.delay.
        do {
            let localClock = ManualClock()
            var runs = 0
            let local = SyncSchedule(pace: .init(delay: 0.3, retry: 2, ceiling: 10, poll: 5), clock: localClock) { runs += 1 }

            local.request()
            localClock.fire()
            XCTAssertEqual(1, runs)

            local.now()
            local.finished(ok: true, pending: 0)
            XCTAssertEqual([0.3, 0], localClock.planned)
            XCTAssertTrue(localClock.waiting)
            localClock.fire()
            XCTAssertEqual(2, runs)
        }

        // reachable() during a running pass schedules follow-up at 0s and resets backoff.
        do {
            let localClock = ManualClock()
            var runs = 0
            let local = SyncSchedule(pace: .init(delay: 0.3, retry: 2, ceiling: 10, poll: 0), clock: localClock) { runs += 1 }

            local.request()
            localClock.fire()
            local.finished(ok: false, pending: 1)
            localClock.fire()
            local.reachable()
            local.finished(ok: false, pending: 1)

            XCTAssertEqual([0.3, 2, 0], localClock.planned)
            localClock.fire()
            local.finished(ok: false, pending: 1)
            XCTAssertEqual([0.3, 2, 0, 2], localClock.planned, "reachable() during a pass must reset backoff")
            XCTAssertEqual(3, runs)
        }

        // front(true) during a running pass schedules follow-up at 0s.
        do {
            let localClock = ManualClock()
            var runs = 0
            let local = SyncSchedule(pace: .init(delay: 0.3, retry: 2, ceiling: 10, poll: 5), clock: localClock) { runs += 1 }

            local.request()
            localClock.fire()
            local.front(true)
            local.finished(ok: true, pending: 0)

            XCTAssertEqual([0.3, 0], localClock.planned)
            localClock.fire()
            XCTAssertEqual(2, runs)
        }

        // request() alone during a running pass still uses pace.delay.
        do {
            let localClock = ManualClock()
            let local = SyncSchedule(pace: .init(delay: 0.3, retry: 2, ceiling: 10, poll: 0), clock: localClock) {}

            local.request()
            localClock.fire()
            local.request()
            local.finished(ok: true, pending: 0)

            XCTAssertEqual([0.3, 0.3], localClock.planned)
        }

        // request() followed by now(), and now() followed by request(), both keep 0s.
        do {
            let localClock = ManualClock()
            let local = SyncSchedule(pace: .init(delay: 0.3, retry: 2, ceiling: 10, poll: 0), clock: localClock) {}

            local.request()
            localClock.fire()
            local.request()
            local.now()
            local.finished(ok: true, pending: 0)
            XCTAssertEqual([0.3, 0], localClock.planned)

            localClock.fire()
            local.now()
            local.request()
            local.finished(ok: true, pending: 0)
            XCTAssertEqual([0.3, 0, 0], localClock.planned)
        }

        // request() during a running pass followed by front(false) preserves the follow-up to flush writes.
        do {
            let localClock = ManualClock()
            let local = SyncSchedule(pace: .init(delay: 0.3, retry: 2, ceiling: 10, poll: 5), clock: localClock) {}

            local.front(true)
            localClock.fire()
            local.request()
            local.front(false)
            local.finished(ok: true, pending: 0)
            XCTAssertEqual([0, 0.3], localClock.planned)
            XCTAssertTrue(localClock.waiting)
        }
    }

    func testPaceAndPlanClampExtremeFiniteDelaysSafely() {
        let maxDelay: TimeInterval = 365 * 86_400

        for extreme in [1e20, TimeInterval.greatestFiniteMagnitude] {
            let pace = SyncSchedule.Pace(delay: extreme, retry: extreme, ceiling: extreme, poll: extreme)
            XCTAssertEqual(pace.delay, maxDelay)
            XCTAssertEqual(pace.retry, maxDelay)
            XCTAssertEqual(pace.ceiling, maxDelay)
            XCTAssertEqual(pace.poll, maxDelay)

            let localClock = ManualClock()
            let local = SyncSchedule(pace: pace, clock: localClock) {}
            local.request()
            localClock.fire()
            local.finished(ok: false, pending: 1)
            localClock.fire()
            local.finished(ok: false, pending: 1)
            XCTAssertEqual(localClock.planned, [maxDelay, maxDelay, maxDelay])
        }

        for extreme in [1e20, TimeInterval.greatestFiniteMagnitude] {
            let localClock = ManualClock()
            let local = SyncSchedule(pace: .init(delay: 0.3, retry: 2, ceiling: 10, poll: 0), clock: localClock) {}
            local.request()
            localClock.fire()
            local.finished(ok: true, pending: 0, nextRelease: extreme)
            XCTAssertEqual(localClock.planned, [0.3, maxDelay])
            XCTAssertTrue(localClock.waiting)
        }
    }

    func testMainClockAfterGuardsNegativeNonFiniteAndOverflowingDelays() {
        let mainClock = MainClock()
        for bad in [-100.0, -1.0, -1e20, -TimeInterval.infinity, .nan, .infinity, 1e20, .greatestFiniteMagnitude] {
            let cancel = mainClock.after(bad) {}
            cancel()
        }

        let negativeFired = expectation(description: "negative delay fires promptly on main")
        let cancelNeg = mainClock.after(-5) {
            XCTAssertTrue(Thread.isMainThread)
            negativeFired.fulfill()
        }
        let nanFired = expectation(description: "NaN delay fires promptly on main")
        let cancelNaN = mainClock.after(.nan) {
            XCTAssertTrue(Thread.isMainThread)
            nanFired.fulfill()
        }
        wait(for: [negativeFired, nanFired], timeout: 2)
        cancelNeg()
        cancelNaN()
    }
}
