import Foundation
import os

extension AppHost {
    // MARK: - Error Reporting

    /// The error on show has been read.
    public func dismissError() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.dismissError() }
            return
        }
        status.error = ""
        status.syncError = ""
        undrawn = false
    }

    func report(epoch: UInt64? = nil) {
        report(engine.error(), epoch: epoch)
    }

    func report(_ message: String, epoch: UInt64? = nil) {
        let targetEpoch = epoch ?? currentSyncEpoch()
        DispatchQueue.main.async {
            guard self.isCurrentSyncEpoch(targetEpoch) else { return }
            self.say(message)
        }
    }

    // On the main thread. It stays until it is dismissed.
    func say(_ error: String) {
        status.error = error
        undrawn = false
    }

    // MARK: - Threading & Test Settlement

    // What `work` answers, run on the engine's thread. Not for a caller on the
    // main actor: it would leave the main thread before it joins the line.
    func onThread<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in
            let enqueued = thread.run { done.resume(returning: work()) }
            precondition(enqueued, "EngineThread stopped while AppHost is still alive")
        }
    }

    /// On the main thread, once Ruby has done and drawn what was asked so far.
    func afterwards(_ then: @escaping () -> Void) {
        let callback = MainThreadBox(then)
        thread.run { DispatchQueue.main.async { callback.takeOnMain()?() } }
    }

    /// Returns when everything asked of the app so far has run and its
    /// results have been published. For tests.
    func settle() {
        var canDrainMain = true
        for _ in 0..<3 {
            if canDrainMain { canDrainMain = Self.drainMainQueue() }
            thread.wait()
            network.sync(flags: .barrier) {}
        }
        thread.wait()
        if canDrainMain { _ = Self.drainMainQueue() }
    }

    /// Drains blocks already queued on `DispatchQueue.main` up to a sentinel.
    /// Returns `false` when called re-entrantly from inside an active main-queue
    /// turn (such as a `@MainActor` async continuation) where the main dispatch
    /// port cannot re-enter until the caller yields, or when `timeout` expires.
    private static func drainMainQueue(timeout: TimeInterval = 5) -> Bool {
        if !Thread.isMainThread {
            DispatchQueue.main.sync {}
            return true
        }
        let drained = OSAllocatedUnfairLock(initialState: false)
        DispatchQueue.main.async {
            drained.withLock { $0 = true }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var consecutiveTimeouts = 0
        while !drained.withLock({ $0 }) {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return false }
            let slice = consecutiveTimeouts < 2 ? 0 : min(0.002, remaining)
            let result = CFRunLoopRunInMode(.defaultMode, slice, true)
            if drained.withLock({ $0 }) { return true }
            switch result {
            case .handledSource:
                consecutiveTimeouts = 0
            case .timedOut:
                consecutiveTimeouts += 1
                if consecutiveTimeouts >= 4 { return false }
            case .stopped, .finished:
                return false
            @unknown default:
                return false
            }
        }
        return true
    }

    #if DEBUG
    // MARK: - Development

    /// Once the engine has booted: whether that is the Mac's.
    func develops() async -> Bool {
        await onThread { self.developing }
    }

    // Files were saved, or the developer turned the network off or on.
    func heard(_ news: DevelopmentEngine.News) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch news {
            case .offline(let on):
                // The engine's answer to a boot may have said so already.
                guard self.heardOffline != on || Development.offline != on else { return }
                self.heardOffline = on
                Development.offline = on
                self.follow()
                self.schedule.reachable()
            case .lost:
                self.screenTrouble = DevelopmentEngine.gone
            case .redraw(let number):
                // What a tap or a pass met with may be what was just put right.
                self.dismissError()
                self.pageTrouble = nil
                self.thread.run { [weak self] in
                    guard let self else { return }
                    self.draw(recordsChanged: false)
                    self.widgetsChanged()
                    // What was drawn is published on the main queue by now,
                    // and is on the screen a frame or two later.
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        if self.screenTrouble == nil { self.redrawn?() }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 30) { [weak self] in
                            (self?.engine as? DevelopmentEngine)?.drew(number)
                        }
                    }
                }
                // Other models may sync now.
                self.schedule.request()
            }
        }
    }
    #endif
}
