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
}
