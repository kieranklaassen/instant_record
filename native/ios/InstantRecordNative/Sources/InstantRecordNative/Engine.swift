import Foundation

/// The app behind the screens. The app target supplies the one that calls
/// the compiled C library (instant_record_native.h), and `HTTPEngine` asks a
/// Rails server instead, so this package builds and tests without either.
public protocol Engine: AnyObject {
    /// Start the app on a SQLite file. False when it did not come up.
    func boot(database: String) -> Bool
    /// Close the open database and open another. False when it could not.
    func open(database: String) -> Bool
    /// Run one entry point. Nil when Ruby raised, and `error` says what.
    func call(_ entry: String, _ input: String) -> String?
    /// What changed during the last call.
    func notice() -> String
    func error() -> String
    /// Who answers when the app asks for the network during a call.
    func onExchange(_ answer: @escaping (String) -> String)
    /// False for an engine that keeps nothing on the phone: there is then
    /// nothing to sync and no stream to follow.
    var syncs: Bool { get }
    /// The pages of the database at a path, which it has open, for a release
    /// to read and write (DatabaseLender). Nil when it cannot.
    func pages(of database: String) -> EnginePages?
}

public extension Engine {
    var syncs: Bool { true }
    func pages(of database: String) -> EnginePages? { nil }
}

/// One thread that runs every call into the engine, in order. A thread and
/// not a dispatch queue: the compiled Ruby keeps to the thread it booted on,
/// and it gets a deeper stack than a queue's worker has.
///
/// The underlying OS thread starts lazily on the first `run(_:)` call so an
/// unstarted `AppHost` never allocates a 16 MB thread stack, and `stop()`
/// drains already-enqueued blocks in FIFO order before letting `main()` exit.
///
/// Thread-safe: `pending` serializes all access to state and `work`, so
/// `run`, `wait`, and `stop` may be called from any thread.
final class EngineThread: Thread, @unchecked Sendable {
    private let pending = NSCondition()
    private var work: [@Sendable () -> Void] = []
    private var started = false
    private var stopped = false
    private var ended = false
    private var enqueued: UInt64 = 0
    private var completed: UInt64 = 0
    private var waiters = 0

    override init() {
        super.init()
        name = "instant-record"
        stackSize = 16 << 20
    }

    /// True once the underlying OS thread has been started by a `run(_:)` call.
    var hasStarted: Bool {
        pending.lock()
        defer { pending.unlock() }
        return started
    }

    /// True once `stop()` has drained all queued work and `main()` is exiting,
    /// or immediately after `stop()` if the thread was never started.
    var hasFinished: Bool {
        pending.lock()
        defer { pending.unlock() }
        return ended
    }

    /// Enqueues `block` for FIFO execution on this thread.
    /// Returns `true` when enqueued, or `false` if `stop()` was already called
    /// (releasing the rejected closure outside the lock).
    @discardableResult
    func run(_ block: @escaping @Sendable () -> Void) -> Bool {
        var shouldStart = false
        pending.lock()
        if stopped {
            pending.unlock()
            return false
        }
        work.append(block)
        enqueued += 1
        if !started {
            started = true
            shouldStart = true
        }
        if waiters > 0 {
            pending.broadcast()
        } else {
            pending.signal()
        }
        pending.unlock()
        if shouldStart {
            start()
        }
        return true
    }

    /// Stops accepting new work. Already-enqueued blocks drain in FIFO order
    /// before `main()` exits. Idempotent.
    ///
    /// If the thread has already started and `final` is supplied on the first
    /// `stop` call, `final` is appended as the last block to run before exit;
    /// otherwise `final` is released outside the lock without spawning a thread.
    func stop(finishing final: (@Sendable () -> Void)? = nil) {
        pending.lock()
        if !stopped {
            stopped = true
            if started {
                if let final {
                    work.append(final)
                    enqueued += 1
                }
            } else {
                ended = true
            }
            pending.broadcast()
        }
        pending.unlock()
    }

    /// Returns when everything asked for so far has run, or when the thread has
    /// finished stopping. Returns immediately if called re-entrantly from this
    /// thread or if the thread has never started.
    func wait() {
        guard Thread.current !== self else { return }
        pending.lock()
        if !started || ended {
            pending.unlock()
            return
        }
        let target = enqueued
        if !stopped && completed >= target {
            pending.unlock()
            return
        }
        waiters += 1
        while !ended && (stopped || completed < target) {
            pending.wait()
        }
        waiters -= 1
        pending.unlock()
    }

    override func main() {
        var completedPrevious = false
        while true {
            guard let block = nextBlock(completedPrevious: completedPrevious) else { return }
            autoreleasepool { block() }
            completedPrevious = true
        }
    }

    private func nextBlock(completedPrevious: Bool) -> (@Sendable () -> Void)? {
        pending.lock()
        if completedPrevious {
            completed += 1
            if waiters > 0 && !(work.isEmpty && stopped) {
                pending.broadcast()
            }
        }
        while work.isEmpty && !stopped {
            pending.wait()
        }
        if work.isEmpty {
            ended = true
            pending.broadcast()
            pending.unlock()
            return nil
        }
        let block = work.removeFirst()
        pending.unlock()
        return block
    }
}
