import Foundation

extension AppHost {
    /// Carries a main-thread-only value across `EngineThread` back to the main
    /// queue, ensuring it is consumed and released only on the main thread.
    final class MainThreadBox<Value>: @unchecked Sendable {
        private final class Holder: @unchecked Sendable {
            var value: Value?
            init(_ value: Value) { self.value = value }
        }

        private let lock = NSLock()
        private var holder: Holder?

        init(_ value: Value) {
            self.holder = Holder(value)
        }

        func takeOnMain() -> Value? {
            precondition(Thread.isMainThread, "MainThreadBox must only be consumed on the main thread")
            let taken = lock.withLock { () -> Holder? in
                let current = holder
                holder = nil
                return current
            }
            let value = taken?.value
            taken?.value = nil
            return value
        }

        deinit {
            let remaining = lock.withLock { () -> Holder? in
                let current = holder
                holder = nil
                return current
            }
            if let remaining, !Thread.isMainThread {
                DispatchQueue.main.async {
                    remaining.value = nil
                }
            }
        }
    }

    /// One-shot continuation box for `AppHost.refresh()` so task cancellation,
    /// backgrounding, pass completion, and host teardown can each resume a
    /// waiter from any thread at most once without leaking or double-resuming.
    final class RefreshWaiter: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        private var resolved = false

        func attach(_ continuation: CheckedContinuation<Void, Never>) {
            let immediate: CheckedContinuation<Void, Never>? = lock.withLock {
                if resolved {
                    return continuation
                }
                self.continuation = continuation
                return nil
            }
            immediate?.resume()
        }

        func resume() {
            let pending: CheckedContinuation<Void, Never>? = lock.withLock {
                resolved = true
                let current = continuation
                continuation = nil
                return current
            }
            pending?.resume()
        }
    }

    /// One-shot continuation box carrying a `Sendable` value so task
    /// cancellation, engine-thread completion, and host teardown can each
    /// resolve a waiter from any thread at most once without leaking or
    /// double-resuming.
    final class OneShotWaiter<Value: Sendable>: @unchecked Sendable {
        private enum State {
            case pending(CheckedContinuation<Value, Never>?)
            case resolved(Value)
        }

        private let lock = NSLock()
        private var state: State = .pending(nil)
        private var cancelled = false

        var isCancelled: Bool {
            lock.withLock { cancelled }
        }

        func attach(_ continuation: CheckedContinuation<Value, Never>) {
            let resume: (() -> Void)? = lock.withLock {
                switch state {
                case .pending:
                    state = .pending(continuation)
                    return nil
                case .resolved(let value):
                    return { continuation.resume(returning: value) }
                }
            }
            resume?()
        }

        func resolve(_ value: Value, cancelling: Bool = false) {
            let pending: CheckedContinuation<Value, Never>? = lock.withLock {
                if cancelling {
                    cancelled = true
                }
                switch state {
                case .pending(let continuation):
                    state = .resolved(value)
                    return continuation
                case .resolved:
                    return nil
                }
            }
            pending?.resume(returning: value)
        }
        func wait(cancellingWith fallback: Value) async -> Value {
            await withTaskCancellationHandler {
                await withCheckedContinuation { done in
                    attach(done)
                }
            } onCancel: {
                resolve(fallback, cancelling: true)
            }
        }
    }

    struct NativeTaskEntry {
        var task: Task<Void, Never>?
        var storeEpoch: UInt64?
    }

    /// Where a first screen keeps its data: the SQLite file, the sync endpoint,
    /// and any per-store headers (e.g. X-Instant-Record-Partition).
    public struct Store: Equatable, Sendable {
        public let database: String
        public let endpoint: String
        public let headers: [String: String]

        public init(database: String, endpoint: String, headers: [String: String] = [:]) {
            self.database = database
            self.endpoint = endpoint
            self.headers = headers
        }
    }

    /// What the app's one line says: what went wrong with a tap or a screen,
    /// then what went wrong with sync, then whether it is offline, then how
    /// many changes wait. Its sentences are looked up in the app's own strings,
    /// so an app in another language says them in that language.
    public struct Status: Equatable, Sendable {
        public var pending = 0
        public var offline = false
        /// What a tap, an opened screen or a draw reported. It stays until it
        /// is dismissed, or, for a screen that could not be drawn, until it can.
        public var error = ""
        /// What the last sync pass reported. The next pass that succeeds clears it.
        public var syncError = ""

        public var message: String? {
            if !error.isEmpty { return error }
            if !syncError.isEmpty { return syncError }
            if offline { return String(localized: "Offline. Changes will send when you are back.") }
            if pending > 0 { return pending == 1 ? String(localized: "1 change waiting to send") : String(localized: "\(pending) changes waiting to send") }
            return nil
        }
    }

    /// How a list's next page stands, by the key its `more` element gave.
    public enum Paging: Equatable, Sendable {
        case loading, failed
    }

    struct PagingFence {
        var generation: UInt64 = 0
        var storeEpoch: UInt64 = 0
        var shownStoreEpoch: UInt64 = 0
    }

    struct PagingToken: Equatable, Sendable {
        let generation: UInt64
        let storeEpoch: UInt64
    }

    struct PagingCompletion: Sendable {
        let key: String
        let failed: Bool
        let token: PagingToken
    }

    struct StorePublicationFence {
        var generation: UInt64 = 0
        var unappliedAnother = false
        var unappliedRecovered = false
        var unappliedStoreReset = false
        var unappliedPagingStoreEpoch: UInt64?
    }

    struct StorePublication: Sendable {
        let another: Bool
        let recovered: Bool
        let storeReset: Bool
        let pagingStoreEpoch: UInt64?
    }

    struct TypedState {
        var snapshot: [Route: [String: String]] = [:]
        var epoch: UInt64 = 0
        var sequence: UInt64 = 0
        var versions: [Route: [String: UInt64]] = [:]

        @discardableResult
        mutating func record(_ value: String, for name: String, on route: Route) -> (epoch: UInt64, seq: UInt64) {
            sequence &+= 1
            let seq = sequence
            snapshot[route, default: [:]][name] = value
            versions[route, default: [:]][name] = seq
            return (epoch, seq)
        }
    }

    enum DatabaseState: Equatable, Sendable {
        case closed
        case open(Store)
        case unavailable(String)

        var store: Store? {
            if case .open(let store) = self { return store }
            return nil
        }

        var unavailableMessage: String? {
            if case .unavailable(let message) = self { return message }
            return nil
        }
    }

    struct Outcome: Sendable {
        var ok = false
        var stale = false
        var pending = 0
        var offline = false
        var outdated = false
        var error: String?
        var nextRelease: TimeInterval?
        var syncEpoch: UInt64?
    }

    static func json(_ object: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    static func object(_ json: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }

    static func withHeaders(_ request: String, _ headers: [String: String]) -> String? {
        guard !headers.isEmpty else { return request }
        guard let block = HTTPHeader.formattedBlock(headers),
              let newline = request.firstIndex(of: "\n") else { return nil }
        let line = request[..<newline]
        let body = request[request.index(after: newline)...]
        return "\(line)\n\(block)\n\n\(body)"
    }
}
