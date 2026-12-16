import Foundation

extension AppHost {
    // MARK: - Navigation & Visible Routes

    var showing: [Route] {
        var seen: Set<Route> = []
        return ([root] + path + (sheet.map { [$0] } ?? []) + guests.values.flatMap { $0 })
            .filter { $0.isScreen && seen.insert($0).inserted }
    }

    /// Show a place over the first screen, with nothing over it.
    func go(to route: Route) {
        sheet = nil
        if route == root { path = []; return }
        guard path.last != route else { return }
        // Emptied first, so that the one pushed is told it opened.
        path = []
        linked = route
        path.append(route)
    }

    func comesByLink(_ route: Route) { linked = route }

    /// What another's stack shows over its own first page, oldest first. A
    /// screen that was just pushed there is told it opened.
    func visited(_ routes: [Route], in stack: ObjectIdentifier, opening: Bool = true) {
        let before = guests[stack] ?? []
        let opened = opening && routes.count == before.count + 1 && Array(routes.dropLast()) == before ? routes.last : nil
        visited(routes, in: stack, openingRoute: opened)
    }

    /// Updates `stack`'s guest routes atomically and tells `openingRoute` it
    /// opened when non-nil (for root presentation or in-place route replacement).
    func visited(_ routes: [Route], in stack: ObjectIdentifier, openingRoute: Route?) {
        let before = guests[stack] ?? []
        guard routes != before || openingRoute != nil else { return }
        let previousShowing = showing
        if routes != before { clearComing() }
        guests[stack] = routes.isEmpty ? nil : routes
        if let openingRoute { tellOpened(openingRoute) }
        if openingRoute != nil || showing != previousShowing { show() }
    }

    struct TimedRoute {
        typealias TimerScheduler = @MainActor @Sendable (TimeInterval, @escaping @MainActor @Sendable () -> Void) -> @Sendable () -> Void

        private(set) var route: Route?
        private(set) var tab: String?
        private(set) var token: UInt64 = 0
        private var generation: UInt64 = 0
        private var cancelTimeout: (@Sendable () -> Void)?

        private final class ActionBox: @unchecked Sendable {
            private let lock = NSLock()
            private var action: (@MainActor @Sendable () -> Void)?

            init(_ action: @escaping @MainActor @Sendable () -> Void) {
                self.action = action
            }

            func take() -> (@MainActor @Sendable () -> Void)? {
                lock.withLock {
                    let current = action
                    action = nil
                    return current
                }
            }
        }

        static let defaultScheduleTimeout: TimerScheduler = { delay, action in
            let box = ActionBox(action)
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now() + delay, leeway: .milliseconds(1))
            timer.setEventHandler {
                timer.setEventHandler(handler: nil)
                timer.cancel()
                guard let run = box.take() else { return }
                MainActor.assumeIsolated { run() }
            }
            timer.resume()
            return {
                _ = box.take()
                timer.setEventHandler(handler: nil)
                timer.cancel()
            }
        }

        @discardableResult
        mutating func begin(_ route: Route, tab: String? = nil) -> UInt64 {
            clear()
            generation &+= 1
            self.route = route
            self.tab = tab
            token = generation
            return generation
        }

        @MainActor
        mutating func scheduleTimeout(
            after delay: TimeInterval,
            for expected: UInt64,
            using scheduler: TimerScheduler,
            action: @escaping @MainActor @Sendable () -> Void
        ) {
            guard matches(expected) else { return }
            cancelTimeout?()
            cancelTimeout = scheduler(delay, action)
        }

        func matches(_ expected: UInt64) -> Bool {
            route != nil && token == expected
        }

        mutating func clear() {
            route = nil
            tab = nil
            token = 0
            let cancel = cancelTimeout
            cancelTimeout = nil
            cancel?()
        }

        mutating func clear(matching expected: UInt64) {
            guard matches(expected) else { return }
            clear()
        }
    }

    static let defaultReadyPatience: TimeInterval = 0.4
    static let maxReadyPatience: TimeInterval = 86_400

    private var readyTimeoutScheduler: TimedRoute.TimerScheduler {
        #if DEBUG
        scheduleReadyTimeout
        #else
        TimedRoute.defaultScheduleTimeout
        #endif
    }

    static func sanitizedReadyPatience(_ patience: TimeInterval) -> TimeInterval {
        guard patience.isFinite else { return defaultReadyPatience }
        if patience <= 0 { return 0 }
        return min(patience, maxReadyPatience)
    }

    var shownRootTab: String? {
        guard let tabs = RootTabs.of(screens[root]) else { return nil }
        return shownRootTab(in: tabs)
    }

    private func shownRootTab(in tabs: Node) -> String? {
        let items = RootTabs.keyed(tabs.children(of: "tab"))
        let name = tabs.prop("name")
        let value = typedValue(name, on: root) ?? locals.currentValue(name, on: root)
        return RootTabs.shown(in: items, selecting: value)?.key
    }

    private func beginComing(_ route: Route) -> UInt64 {
        let token = coming.begin(route, tab: shownRootTab)
        lock.withLock {
            if let previous = activeComingToken {
                readyTokens.remove(previous)
            }
            activeComingToken = token
            readyTokens.insert(token)
        }
        return token
    }

    func clearComing() {
        coming.clear()
        lock.withLock {
            if let previous = activeComingToken {
                readyTokens.remove(previous)
                activeComingToken = nil
            }
        }
    }

    func clearComing(ifTab tab: String?) {
        guard coming.route != nil else { return }
        if let tab, let comingTab = coming.tab, comingTab != tab { return }
        clearComing()
    }

    func clearComingIfRootTabChanged(forLocal name: String? = nil) {
        guard coming.route != nil else { return }
        guard let tabs = RootTabs.of(screens[root]) else {
            if coming.tab != nil { clearComing() }
            return
        }
        if let name, tabs.prop("name") != name { return }
        if shownRootTab(in: tabs) != coming.tab {
            clearComing()
        }
    }

    private func clearComing(matching token: UInt64) {
        guard coming.matches(token) else { return }
        clearComing()
    }

    private func markComingPlaced(_ token: UInt64) {
        coming.clear()
        lock.withLock {
            if activeComingToken == token {
                activeComingToken = nil
            }
        }
    }

    private func isCurrentComingToken(_ token: UInt64) -> Bool {
        lock.withLock { activeComingToken == token }
    }

    private func isReadyTokenLive(_ token: UInt64) -> Bool {
        lock.withLock { readyTokens.contains(token) }
    }

    private func finishReadyToken(_ token: UInt64) {
        lock.withLock {
            _ = readyTokens.remove(token)
        }
    }

    func clearReadyState() {
        coming.clear()
        told.clear()
        lock.withLock {
            activeComingToken = nil
            readyTokens.removeAll()
        }
    }

    private func isReadyFenceCurrent(epoch: UInt64, fence: PagingToken, token: UInt64) -> Bool {
        guard isCurrentSyncEpoch(epoch), isCurrentPagingToken(fence) else {
            DispatchQueue.main.async { [weak self] in
                self?.clearComing(matching: token)
            }
            return false
        }
        return true
    }

    private func prepareOpen(_ route: Route) -> [String: String]? {
        guard route.isScreen else { return nil }
        if told.route == route {
            told.clear()
            return nil
        }
        if screens[route] == nil { locals.forget(route) }
        let args = linked == route ? ["from": "link"] : [:]
        linked = nil
        return args
    }

    private func performOpen(_ route: Route, args: [String: String], epoch: UInt64, fence: PagingToken) -> Bool {
        if case .unavailable(let message) = databaseState {
            report(message, epoch: epoch)
            return false
        }
        guard act("open", args, [:], on: route, epoch: epoch) else { return false }
        // Opening may write, as marking a message read does.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isCurrentSyncEpoch(epoch), self.isCurrentPagingToken(fence) else { return }
            self.schedule.request()
        }
        return true
    }

    private func notifyOpenChangesIfOpen(epoch: UInt64, fence: PagingToken) -> Bool {
        let open = databaseState.unavailableMessage == nil
        // What opening it changed is asked before the next call to the
        // engine, which forgets it.
        if open, recordsChanged(epoch: epoch) {
            widgetsChanged(epoch: epoch)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isCurrentSyncEpoch(epoch), self.isCurrentPagingToken(fence) else { return }
                self.changed?()
            }
        }
        return open
    }

    /// Draws a screen before `place` puts it in another's place, so that the
    /// one on show stays until there is something to see. What takes longer
    /// than `patience` goes there undrawn, for a tap that does nothing reads
    /// as a tap that was missed.
    @MainActor
    func ready(_ route: Route, patience: TimeInterval = defaultReadyPatience, place: @escaping @MainActor @Sendable () -> Void) {
        guard route.isScreen, screens[route] == nil else {
            clearComing()
            return place()
        }
        // A second tap on the same button.
        guard coming.route != route else { return }
        let startEpoch = currentSyncEpoch()
        let startFence = currentPagingToken()
        let effectivePatience = Self.sanitizedReadyPatience(patience)
        let shouldRender = effectivePatience > 0
        let from = (root: root, path: path, sheet: sheet, guests: guests)
        let token = beginComing(route)
        let openArgs = prepareOpen(route)
        let put: @MainActor @Sendable (Node?) -> Void = { [weak self] node in
            guard let self, self.coming.matches(token) else { return }
            guard self.isCurrentSyncEpoch(startEpoch), self.isCurrentPagingToken(startFence),
                  // Who went elsewhere meanwhile is left there. A page or a view of
                  // Swift is elsewhere too, so the whole stacks are compared.
                  self.root == from.root, self.path == from.path, self.sheet == from.sheet, self.guests == from.guests,
                  self.shownRootTab == self.coming.tab else {
                self.clearComing()
                return
            }
            self.markComingPlaced(token)
            if let node {
                self.locals.declare(node, on: route)
                self.screens[route] = node
            }
            // Some stacks tell of a new screen only once SwiftUI has seen it.
            let toldToken = self.told.begin(route)
            place()
            if self.told.matches(toldToken) {
                self.told.scheduleTimeout(after: 1, for: toldToken, using: self.readyTimeoutScheduler) { [weak self] in
                    self?.told.clear(matching: toldToken)
                }
            }
        }
        let enqueued = thread.run { [weak self] in
            guard let self else { return }
            defer { self.finishReadyToken(token) }
            guard self.isReadyFenceCurrent(epoch: startEpoch, fence: startFence, token: token),
                  self.isReadyTokenLive(token) else { return }
            let open: Bool
            if let openArgs {
                _ = self.performOpen(route, args: openArgs, epoch: startEpoch, fence: startFence)
                guard self.isReadyFenceCurrent(epoch: startEpoch, fence: startFence, token: token) else { return }
                open = self.notifyOpenChangesIfOpen(epoch: startEpoch, fence: startFence)
            } else {
                open = self.databaseState.unavailableMessage == nil
            }
            guard shouldRender,
                  self.isReadyFenceCurrent(epoch: startEpoch, fence: startFence, token: token),
                  self.isCurrentComingToken(token) else { return }
            let node = open ? self.described(route) : nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated { put(node) }
            }
        }
        guard enqueued else {
            clearComing()
            return
        }
        if shouldRender {
            coming.scheduleTimeout(after: effectivePatience, for: token, using: readyTimeoutScheduler) {
                put(nil)
            }
        } else {
            put(nil)
        }
    }

    func tellOpened(_ route: Route) {
        guard let args = prepareOpen(route) else { return }
        let fence = currentPagingToken()
        thread.run { [weak self] in
            guard let self, let epoch = self.currentSyncEpochIfPagingCurrent(fence) else { return }
            guard self.performOpen(route, args: args, epoch: epoch, fence: fence) else { return }
            guard self.isCurrentSyncEpoch(epoch), self.isCurrentPagingToken(fence) else { return }
            _ = self.notifyOpenChangesIfOpen(epoch: epoch, fence: fence)
        }
    }

    func show() {
        let showing = showing
        let showingSet = Set(showing)
        lock.withLock {
            visible = showing
            let pruned = typedState.snapshot.keys.filter { !showingSet.contains($0) }
            for route in pruned {
                typedState.snapshot[route] = nil
                typedState.versions[route] = nil
            }
        }
        screens = screens.filter { showingSet.contains($0.key) }
        let filteredTyped = typed.filter { showingSet.contains($0.key) }
        if filteredTyped != typed {
            flushingTypedToMain = true
            defer { flushingTypedToMain = false }
            typed = filteredTyped
        }
        // A screen on its way out is still seen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self.map { $0.locals.forget(except: $0.showing) } }
        thread.run { self.draw(recordsChanged: false) }
    }
}
