import Foundation
import Network

/// Something that can run a block later and take it back.
public protocol Timekeeper {
    /// Monotonic time in seconds, used to compare planned deadlines against elapsed time.
    var now: TimeInterval { get }
    func after(_ seconds: TimeInterval, _ block: @escaping () -> Void) -> () -> Void
}

public extension Timekeeper {
    /// Custom test fakes that do not advance time inherit a constant clock so
    /// scheduling remains deterministic; real clocks override with monotonic time.
    var now: TimeInterval { 0 }
}

/// The main queue's clock.
public struct MainClock: Timekeeper {
    static let maxFiniteDelay: TimeInterval = 365 * 86_400

    public init() {}

    public var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    static func clampedDelay(_ seconds: TimeInterval) -> TimeInterval {
        guard !seconds.isNaN, seconds > 0 else { return 0 }
        return min(seconds, maxFiniteDelay)
    }

    public func after(_ seconds: TimeInterval, _ block: @escaping () -> Void) -> () -> Void {
        let item = DispatchWorkItem(block: block)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.clampedDelay(seconds), execute: item)
        return { item.cancel() }
    }
}

/// Tells when the network comes back.
public protocol Reachability {
    func watch(_ reachable: @escaping () -> Void)
}

/// The system's network path. It calls back on the main queue each time the
/// path becomes usable.
public final class NetworkPath: Reachability, @unchecked Sendable {
    private let lock = NSLock()
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "instant-record-path")
    private var started = false
    private var onReachable: (() -> Void)?

    public init() {}

    deinit {
        let (wasStarted, previous): (Bool, (() -> Void)?) = lock.withLock {
            let old = onReachable
            onReachable = nil
            let current = started
            started = false
            return (current, old)
        }
        withExtendedLifetime(previous) {}
        monitor.pathUpdateHandler = nil
        if wasStarted { monitor.cancel() }
    }

    public func watch(_ reachable: @escaping () -> Void) {
        let previous: (() -> Void)? = lock.withLock {
            let old = onReachable
            onReachable = reachable
            guard !started else { return old }
            started = true
            monitor.pathUpdateHandler = { [weak self] path in
                guard path.status == .satisfied else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let callback = self.lock.withLock { self.onReachable }
                    callback?()
                }
            }
            monitor.start(queue: queue)
            return old
        }
        withExtendedLifetime(previous) {}
    }
}

/// Decides when the app syncs, so that nothing else has to.
///
/// - Requests made close together run as one pass.
/// - A pass that failed, or left writes waiting, is tried again: after
///   `retry` seconds, then twice that, up to `ceiling`.
/// - With `poll` above zero a pass also runs that often while the app is in
///   front. An app that follows the server's events (StreamClient) leaves
///   it at zero.
///
/// It is used from the main thread only. `run` starts a pass, and the pass
/// reports back through `finished`.
public final class SyncSchedule {
    public struct Pace: Equatable, Sendable {
        public var delay: TimeInterval
        public var retry: TimeInterval
        public var ceiling: TimeInterval
        public var poll: TimeInterval

        public init(delay: TimeInterval = 0.3, retry: TimeInterval = 5, ceiling: TimeInterval = 60, poll: TimeInterval = 0) {
            let safeDelay = delay.isFinite ? MainClock.clampedDelay(delay) : 0.3
            let safeRetry = retry.isFinite && retry > 0 ? MainClock.clampedDelay(retry) : 5
            let safeCeiling = max(ceiling.isFinite && ceiling > 0 ? MainClock.clampedDelay(ceiling) : 60, safeRetry)
            let safePoll = poll.isFinite && poll > 0 ? MainClock.clampedDelay(poll) : 0
            self.delay = safeDelay
            self.retry = safeRetry
            self.ceiling = safeCeiling
            self.poll = safePoll
        }

        func sanitized() -> Pace {
            Pace(delay: delay, retry: retry, ceiling: ceiling, poll: poll)
        }
    }

    private let pace: Pace
    private let clock: Timekeeper
    private let run: () -> Void
    private var cancel: (() -> Void)?
    private var due: TimeInterval?
    private var scheduleToken: UInt64 = 0
    private var running = false
    private var wantedDelay: TimeInterval?
    private var inFront = false
    private var wait: TimeInterval

    public init(pace: Pace = Pace(), clock: Timekeeper = MainClock(), run: @escaping () -> Void) {
        let sanitized = pace.sanitized()
        self.pace = sanitized
        self.clock = clock
        self.run = run
        wait = sanitized.retry
    }

    deinit {
        scheduleToken &+= 1
        cancel?()
    }

    /// Something was written, or someone asked: sync soon.
    public func request() {
        plan(pace.delay)
    }

    /// Someone pulled to refresh: sync now.
    public func now() {
        plan(0)
    }

    /// The network is back: sync now, and forget how long we were waiting.
    public func reachable() {
        wait = pace.retry
        plan(0)
    }

    /// Start retry backoff over when switching to another store.
    func resetBackoff() {
        wait = pace.retry
    }

    /// The app came to the front or left it.
    public func front(_ on: Bool) {
        inFront = on
        if on {
            plan(0)
        } else {
            scheduleToken &+= 1
            cancel?()
            cancel = nil
            due = nil
        }
    }

    /// A pass ended. `ok` is false when the server could not be reached.
    /// `nextRelease` is seconds until the earliest held outbox mutation matures, if any.
    public func finished(ok: Bool, pending: Int, nextRelease: TimeInterval? = nil) {
        guard running else { return }
        running = false
        // The wait starts over only when nothing is left to send. A server
        // that answers but keeps refusing the writes is asked less and less often.
        if ok && pending == 0 { wait = pace.retry }
        if let delay = wantedDelay {
            wantedDelay = nil
            plan(delay)
        } else if !ok || pending > 0 {
            plan(wait)
            wait = min(wait * 2, pace.ceiling)
        } else {
            var next = nextRelease.flatMap { $0.isFinite ? MainClock.clampedDelay($0) : nil }
            if inFront, pace.poll > 0 {
                next = next.map { min($0, pace.poll) } ?? pace.poll
            }
            if let next {
                plan(next)
            }
        }
    }

    // One pass is planned at a time, and a sooner one replaces a later one.
    private func plan(_ seconds: TimeInterval) {
        guard seconds.isFinite else { return }
        let clamped = MainClock.clampedDelay(seconds)
        if running {
            wantedDelay = wantedDelay.map { min($0, clamped) } ?? clamped
            return
        }
        let current = clock.now
        let base = current.isFinite ? current : 0
        let target = base + clamped
        guard target.isFinite else { return }
        if let due, due <= target { return }
        cancel?()
        scheduleToken &+= 1
        let token = scheduleToken
        due = target
        cancel = nil
        let scheduledCancel = clock.after(clamped) { [weak self] in self?.start(token: token) }
        if scheduleToken == token {
            cancel = scheduledCancel
        }
    }

    private func start(token: UInt64) {
        guard token == scheduleToken, !running else { return }
        scheduleToken &+= 1
        cancel = nil
        due = nil
        running = true
        run()
    }
}
