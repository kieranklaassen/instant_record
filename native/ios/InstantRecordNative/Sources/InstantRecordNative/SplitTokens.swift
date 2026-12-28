import Combine
import Foundation

/// Tracks routes pushed inside a `SplitNavigation`'s detail stack and any
/// navigable sidebar/content destinations so `AppHost` opens, draws, and
/// cleans them up.
@MainActor
final class SplitTokens: ObservableObject {
    /// Lightweight identity token kept alive across async off-main `deinit`
    /// cleanup hops so its `ObjectIdentifier` cannot be reused before
    /// `AppHost.visited([], in:)` completes.
    fileprivate final class CleanupToken: @unchecked Sendable {}

    /// Lock-backed registry of active `(CleanupToken, weak AppHost)` pairs so
    /// `deinit` clears visited routes without accessing `@MainActor` storage.
    fileprivate final class CleanupRegistry: @unchecked Sendable {
        private struct Entry {
            let token: CleanupToken
            weak var host: AppHost?
        }

        private let lock = NSLock()
        private var entries: [ObjectIdentifier: Entry] = [:]

        func register(_ token: CleanupToken, on host: AppHost) {
            let id = ObjectIdentifier(token)
            lock.withLock {
                entries[id] = Entry(token: token, host: host)
            }
        }

        func unregister(_ token: CleanupToken) {
            let id = ObjectIdentifier(token)
            lock.withLock {
                _ = entries.removeValue(forKey: id)
            }
        }

        func takeAll() -> [(CleanupToken, AppHost)] {
            lock.withLock {
                let live = entries.values.compactMap { entry -> (CleanupToken, AppHost)? in
                    guard let host = entry.host else { return nil }
                    return (entry.token, host)
                }
                entries.removeAll()
                return live
            }
        }
    }

    @MainActor
    fileprivate struct HostRegistration {
        private(set) weak var host: AppHost?
        private let cleanup: CleanupRegistry

        init(cleanup: CleanupRegistry) {
            self.cleanup = cleanup
        }

        @discardableResult
        mutating func clearIfDifferentHost(_ host: AppHost, token: CleanupToken) -> Bool {
            guard let previous = self.host, previous !== host else { return false }
            self.host = nil
            cleanup.unregister(token)
            previous.visited([], in: ObjectIdentifier(token), opening: false)
            return true
        }

        mutating func sync(on host: AppHost, token: CleanupToken, isEmpty: Bool) {
            if isEmpty {
                self.host = nil
                cleanup.unregister(token)
            } else {
                self.host = host
                cleanup.register(token, on: host)
            }
        }

        mutating func clear(from host: AppHost, token: CleanupToken) {
            clearIfDifferentHost(host, token: token)
            self.host = nil
            cleanup.unregister(token)
            host.visited([], in: ObjectIdentifier(token), opening: false)
        }

        mutating func clearRegistered(token: CleanupToken) {
            guard let host else { return }
            self.host = nil
            cleanup.unregister(token)
            host.visited([], in: ObjectIdentifier(token), opening: false)
        }
    }

    @MainActor
    final class StackEntry {
        private(set) var routes: [Route] = []
        private var registration: HostRegistration
        private let token = CleanupToken()
        var id: ObjectIdentifier { ObjectIdentifier(token) }

        fileprivate init(cleanup: CleanupRegistry) {
            self.registration = HostRegistration(cleanup: cleanup)
        }

        private func isRecorded(_ routes: [Route], on host: AppHost) -> Bool {
            if routes.isEmpty {
                return registration.host == nil && self.routes.isEmpty
            }
            return registration.host === host && self.routes == routes
        }

        func record(_ routes: [Route], on host: AppHost, opening: Bool = true) {
            guard !isRecorded(routes, on: host) else { return }
            registration.clearIfDifferentHost(host, token: token)
            let previous = self.routes
            self.routes = routes
            registration.sync(on: host, token: token, isEmpty: routes.isEmpty)
            guard opening else {
                host.visited(routes, in: id, opening: false)
                return
            }
            if routes.count == previous.count + 1, Array(routes.dropLast()) == previous, let pushed = routes.last {
                host.visited(routes, in: id, openingRoute: pushed.isScreen ? pushed : nil)
            } else if !routes.isEmpty,
                      routes.count == previous.count,
                      Array(routes.dropLast()) == Array(previous.dropLast()),
                      let replaced = routes.last,
                      replaced != previous.last {
                host.visited(routes, in: id, openingRoute: replaced.isScreen ? replaced : nil)
            } else {
                host.visited(routes, in: id, opening: false)
            }
        }

        func record(_ routes: [Route], on host: AppHost, openingRoute: Route?) {
            if openingRoute == nil, isRecorded(routes, on: host) { return }
            registration.clearIfDifferentHost(host, token: token)
            self.routes = routes
            registration.sync(on: host, token: token, isEmpty: routes.isEmpty)
            host.visited(routes, in: id, openingRoute: openingRoute)
        }

        func clear(from host: AppHost) {
            registration.clear(from: host, token: token)
        }

        func clearRegistered() {
            registration.clearRegistered(token: token)
        }

        func restore(to host: AppHost) {
            registration.clearIfDifferentHost(host, token: token)
            guard !routes.isEmpty, registration.host !== host else { return }
            registration.sync(on: host, token: token, isEmpty: false)
            host.visited(routes, in: id, opening: false)
        }
    }

    @MainActor
    final class DestinationTracker {
        private var active: [(id: UUID, route: Route)] = []
        private var registration: HostRegistration
        private let token = CleanupToken()
        var id: ObjectIdentifier { ObjectIdentifier(token) }
        var routes: [Route] { active.map(\.route) }

        fileprivate init(cleanup: CleanupRegistry) {
            self.registration = HostRegistration(cleanup: cleanup)
        }

        func enter(_ token: UUID, route: Route, on host: AppHost, opening: Bool = true) {
            registration.clearIfDifferentHost(host, token: self.token)
            if let existing = active.first(where: { $0.id == token }) {
                if existing.route != route {
                    replace(token, with: route, on: host)
                } else if registration.host !== host {
                    registration.sync(on: host, token: self.token, isEmpty: false)
                    host.visited(routes, in: id, opening: false)
                }
                return
            }
            active.append((token, route))
            registration.sync(on: host, token: self.token, isEmpty: false)
            host.visited(routes, in: id, opening: opening)
        }

        func replace(_ token: UUID, with route: Route, on host: AppHost) {
            registration.clearIfDifferentHost(host, token: self.token)
            guard let index = active.firstIndex(where: { $0.id == token }) else {
                enter(token, route: route, on: host)
                return
            }
            guard active[index].route != route else {
                if registration.host !== host {
                    registration.sync(on: host, token: self.token, isEmpty: false)
                    host.visited(routes, in: id, opening: false)
                }
                return
            }
            active.remove(at: index)
            active.append((token, route))
            registration.sync(on: host, token: self.token, isEmpty: false)
            host.visited(routes, in: id, openingRoute: route.isScreen ? route : nil)
        }

        func leave(_ token: UUID, on host: AppHost) {
            let before = active.count
            active.removeAll { $0.id == token }
            let switchedHost = registration.clearIfDifferentHost(host, token: self.token)
            guard active.count != before || switchedHost else { return }
            registration.sync(on: host, token: self.token, isEmpty: active.isEmpty)
            host.visited(routes, in: id, opening: false)
        }

        func clear(from host: AppHost) {
            registration.clear(from: host, token: token)
        }

        func clearRegistered() {
            registration.clearRegistered(token: token)
        }

        func reset(from host: AppHost) {
            active.removeAll()
            clear(from: host)
        }

        func restore(to host: AppHost) {
            registration.clearIfDifferentHost(host, token: token)
            guard !active.isEmpty, registration.host !== host else { return }
            registration.sync(on: host, token: token, isEmpty: false)
            host.visited(routes, in: id, opening: false)
        }
    }

    private let cleanup = CleanupRegistry()
    let detail: StackEntry
    private var columns: [String: DestinationTracker] = [:]

    init() {
        detail = StackEntry(cleanup: cleanup)
    }

    deinit {
        let pending = cleanup.takeAll()
        guard !pending.isEmpty else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                for (token, host) in pending {
                    host.visited([], in: ObjectIdentifier(token), opening: false)
                }
            }
        } else {
            Task { @MainActor in
                for (token, host) in pending {
                    host.visited([], in: ObjectIdentifier(token), opening: false)
                }
            }
        }
    }

    func tracker(for column: String) -> DestinationTracker {
        if let existing = columns[column] { return existing }
        let created = DestinationTracker(cleanup: cleanup)
        columns[column] = created
        return created
    }

    func clearColumn(_ column: String, from host: AppHost) {
        if let removed = columns.removeValue(forKey: column) {
            removed.reset(from: host)
        }
    }

    func clear(from host: AppHost) {
        detail.clear(from: host)
        for tracker in columns.values {
            tracker.clear(from: host)
        }
    }

    func clearRegistered() {
        detail.clearRegistered()
        for tracker in columns.values {
            tracker.clearRegistered()
        }
    }

    func restore(to host: AppHost) {
        detail.restore(to: host)
        for tracker in columns.values {
            tracker.restore(to: host)
        }
    }
}
