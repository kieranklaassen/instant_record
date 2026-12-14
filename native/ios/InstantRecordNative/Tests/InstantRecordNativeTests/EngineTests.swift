@testable import InstantRecordNative
import Foundation
import os
import XCTest

final class EngineTests: XCTestCase {
    /// Waits for `thread.isFinished` to become `true` without sleeping.
    private func waitForOSThreadExit(_ thread: EngineThread, timeout: TimeInterval = 2, file: StaticString = #filePath, line: UInt = #line) {
        thread.wait()
        XCTAssertTrue(thread.hasFinished, "EngineThread.main() must mark finished before wait() returns", file: file, line: line)
        guard !thread.isFinished else { return }
        let predicate = NSPredicate { _, _ in thread.isFinished }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        wait(for: [expectation], timeout: timeout)
        XCTAssertTrue(thread.isFinished, "OS thread must finish after EngineThread.stop()", file: file, line: line)
    }

    func testUnstartedThreadNeverSpawnsOnWaitOrStop() {
        let thread = EngineThread()
        XCTAssertFalse(thread.hasStarted)
        XCTAssertFalse(thread.isExecuting)
        XCTAssertFalse(thread.hasFinished)

        thread.wait()
        XCTAssertFalse(thread.hasStarted, "wait() on an unstarted thread must not spawn an OS thread")

        let finalRan = Flag()
        thread.stop(finishing: { finalRan.on = true })
        XCTAssertFalse(thread.hasStarted, "stop() on an unstarted thread must not spawn an OS thread")
        XCTAssertFalse(thread.isExecuting)
        XCTAssertTrue(thread.hasFinished)
        XCTAssertFalse(finalRan.on, "finishing block must not run when thread never started")

        // Post-stop run returns false without starting a thread, and wait returns immediately.
        let ran = Flag()
        XCTAssertFalse(thread.run { ran.on = true })
        XCTAssertFalse(thread.hasStarted)
        XCTAssertFalse(ran.on)
        thread.wait()
    }

    func testStopDrainsQueuedBlocksInFIFOOrderAndTerminatesOSThread() {
        let thread = EngineThread()
        let enteredFirst = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)
        let order = OSAllocatedUnfairLock<[Int]>(initialState: [])

        XCTAssertTrue(thread.run {
            order.withLock { $0.append(1) }
            enteredFirst.signal()
            _ = releaseFirst.wait(timeout: .now() + 2)
        })
        XCTAssertEqual(enteredFirst.wait(timeout: .now() + 2), .success)
        XCTAssertTrue(thread.hasStarted)

        for value in 2...5 {
            XCTAssertTrue(thread.run {
                order.withLock { $0.append(value) }
            })
        }

        thread.stop(finishing: {
            order.withLock { $0.append(6) }
        })
        // Repeated stop calls are idempotent and ignore additional finishing blocks.
        thread.stop(finishing: {
            order.withLock { $0.append(99) }
        })

        // Post-stop run returns false without executing.
        let rejectedRan = Flag()
        XCTAssertFalse(thread.run { rejectedRan.on = true })

        releaseFirst.signal()
        waitForOSThreadExit(thread)

        XCTAssertEqual(order.withLock { $0 }, [1, 2, 3, 4, 5, 6])
        XCTAssertFalse(rejectedRan.on)
    }

    func testRejectedClosureIsReleasedOutsideLock() {
        final class ReentrantDeinit: @unchecked Sendable {
            let thread: EngineThread
            let onDeinit: @Sendable () -> Void
            init(_ thread: EngineThread, _ onDeinit: @escaping @Sendable () -> Void) {
                self.thread = thread
                self.onDeinit = onDeinit
            }
            deinit {
                // Re-entering EngineThread methods during closure release would deadlock
                // if the rejected closure were destroyed while holding `pending`.
                thread.stop()
                thread.wait()
                onDeinit()
            }
        }

        let thread = EngineThread()
        thread.stop()

        let deallocated = Flag()
        let enqueued = thread.run { [probe = ReentrantDeinit(thread) { deallocated.on = true }] in
            _ = probe
        }
        XCTAssertFalse(enqueued)
        XCTAssertTrue(deallocated.on)
    }

    func testConcurrentWaitRacingStopDoesNotDeadlock() {
        let thread = EngineThread()
        let blockEntered = DispatchSemaphore(value: 0)
        let releaseBlock = DispatchSemaphore(value: 0)
        let ran = OSAllocatedUnfairLock(initialState: 0)

        XCTAssertTrue(thread.run {
            ran.withLock { $0 += 1 }
            blockEntered.signal()
            _ = releaseBlock.wait(timeout: .now() + 2)
        })
        XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)
        XCTAssertTrue(thread.run {
            ran.withLock { $0 += 1 }
        })

        let waiterCount = 4
        let waitersStarted = DispatchSemaphore(value: 0)
        let waitersFinished = expectation(description: "all concurrent waits return")
        waitersFinished.expectedFulfillmentCount = waiterCount

        for _ in 0..<waiterCount {
            DispatchQueue.global().async {
                waitersStarted.signal()
                thread.wait()
                waitersFinished.fulfill()
            }
        }
        for _ in 0..<waiterCount {
            XCTAssertEqual(waitersStarted.wait(timeout: .now() + 2), .success)
        }

        thread.stop()
        releaseBlock.signal()

        wait(for: [waitersFinished], timeout: 3)
        waitForOSThreadExit(thread)
        XCTAssertEqual(ran.withLock { $0 }, 2)

        // Post-stop wait returns immediately without deadlocking.
        thread.wait()
    }

    func testReentrantWaitFromEngineThreadDoesNotDeadlock() {
        let thread = EngineThread()
        defer {
            thread.stop()
            waitForOSThreadExit(thread)
        }

        let completed = expectation(description: "re-entrant wait returned")
        XCTAssertTrue(thread.run {
            thread.wait()
            completed.fulfill()
        })
        wait(for: [completed], timeout: 2)
    }

    func testBlockDeinitStoppingThreadFromEngineThreadDoesNotDeadlock() {
        final class StopOnDeinit: @unchecked Sendable {
            let thread: EngineThread
            let finishingRan: Flag
            let deinitOnEngineThread: Flag
            init(thread: EngineThread, finishingRan: Flag, deinitOnEngineThread: Flag) {
                self.thread = thread
                self.finishingRan = finishingRan
                self.deinitOnEngineThread = deinitOnEngineThread
            }
            deinit {
                deinitOnEngineThread.on = (Thread.current === thread)
                let flag = finishingRan
                thread.stop(finishing: { flag.on = true })
            }
        }

        let thread = EngineThread()
        let finishingRan = Flag()
        let deinitOnEngineThread = Flag()
        let blockEntered = DispatchSemaphore(value: 0)
        let releaseBlock = DispatchSemaphore(value: 0)

        do {
            let trigger = StopOnDeinit(thread: thread, finishingRan: finishingRan, deinitOnEngineThread: deinitOnEngineThread)
            XCTAssertTrue(thread.run {
                _ = trigger
                blockEntered.signal()
                _ = releaseBlock.wait(timeout: .now() + 2)
            })
            XCTAssertEqual(blockEntered.wait(timeout: .now() + 2), .success)
        }
        // `trigger` has been dropped by the test thread; only the running EngineThread block holds it.
        releaseBlock.signal()

        waitForOSThreadExit(thread)
        XCTAssertTrue(deinitOnEngineThread.on, "StopOnDeinit.deinit must run on EngineThread")
        XCTAssertTrue(finishingRan.on)
    }
}
