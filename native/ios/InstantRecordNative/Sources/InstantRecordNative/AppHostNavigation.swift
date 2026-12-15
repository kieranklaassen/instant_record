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
        guests[stack] = routes.isEmpty ? nil : routes
        if let openingRoute { tellOpened(openingRoute) }
        if openingRoute != nil || showing != previousShowing { show() }
    }

    func tellOpened(_ route: Route) {
        guard route.isScreen else { return }
        if screens[route] == nil { locals.forget(route) }
        let args = linked == route ? ["from": "link"] : [:]
        linked = nil
        thread.run {
            let epoch = self.currentSyncEpoch()
            if case .unavailable(let message) = self.databaseState {
                self.report(message)
                return
            }
            guard self.act("open", args, [:], on: route) else { return }
            // Opening may write, as marking a message read does.
            DispatchQueue.main.async {
                guard self.isCurrentSyncEpoch(epoch) else { return }
                self.schedule.request()
            }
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
        thread.run { self.draw() }
    }
}
