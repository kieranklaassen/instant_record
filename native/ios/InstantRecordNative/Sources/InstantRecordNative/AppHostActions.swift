import Foundation

extension AppHost {
    // MARK: - Actions & Native Capabilities

    /// A tap: the screen at `route` performs `action` with the arguments the
    /// element carried and whatever is typed into the screen's fields (plus
    /// any explicit `values` passed by a typed native view). The screens are
    /// drawn again from the local database, and the write goes to the server
    /// soon after.
    public func perform(_ action: String, args: [String: String] = [:], values: [String: String] = [:], on route: Route) {
        guard route.isScreen else { return }
        if action.hasPrefix("native:") { return performNative(action, args: args, on: route) }
        if performLocal(action, on: route) { return }
        let fieldValues = typedValues(on: route)
        let mergedValues = locals.values(route).merging(fieldValues) { _, typed in typed }.merging(values) { _, explicit in explicit }
        thread.run {
            let epoch = self.currentSyncEpoch()
            if case .unavailable(let message) = self.databaseState {
                self.report(message, epoch: epoch)
                return
            }
            let performed = self.act(action, args, mergedValues, on: route, epoch: epoch)
            if performed, !self.engine.syncs { self.widgetsChanged(epoch: epoch) }
            self.draw(epoch: epoch)
            guard performed else { return }
            // What was typed is forgotten once it has been handed over, unless
            // more was typed since.
            let clearTyped = !fieldValues.isEmpty
            DispatchQueue.main.async {
                guard self.isCurrentSyncEpoch(epoch) else { return }
                if clearTyped, self.typed[route] == fieldValues { self.typed[route] = nil }
                self.schedule.request()
            }
        }
    }

    // A tap on something the device does. The screen hears how it went under
    // the same action: what came of it in `values`, or an "error" there.
    private func performNative(_ action: String, args: [String: String], on route: Route) {
        _ = performNativeTask(action, args: args, on: route)
    }

    @discardableResult
    func performNativeTask(_ action: String, args: [String: String] = [:], on route: Route) -> Task<Void, Never> {
        let id = reserveNativeTask()
        let beforeWaiter = OneShotWaiter<(state: DatabaseState, storeEpoch: UInt64, syncEpoch: UInt64)?>()
        let task = Task { @MainActor [weak self] in
            defer { self?.finishNativeTask(id) }
            guard !Task.isCancelled else { return }
            guard let before = await beforeWaiter.wait(cancellingWith: nil), !Task.isCancelled else { return }

            enum BeforeCheck {
                case proceed(Capabilities?)
                case stop
            }
            let check: BeforeCheck = {
                guard let host = self, !Task.isCancelled, host.isCurrentStoreEpoch(before.storeEpoch) else {
                    return .stop
                }
                if case .unavailable(let message) = before.state {
                    if host.isCurrentSyncEpoch(before.syncEpoch) {
                        host.say(message)
                    }
                    return .stop
                }
                return .proceed(host.capabilities)
            }()
            guard case .proceed(let capabilities) = check else { return }

            var values: [String: String]
            do {
                guard let capabilities else { throw Capabilities.Failure("This app was given no capabilities") }
                values = Capabilities.strings(try await capabilities.call(String(action.dropFirst("native:".count)), args))
            } catch {
                if Task.isCancelled { return }
                values = ["error": error.localizedDescription]
            }
            guard !Task.isCancelled else { return }

            let answer = values
            let actWaiter = OneShotWaiter<UInt64?>()
            let actEnqueued: Bool = {
                guard let host = self, !Task.isCancelled, host.isCurrentStoreEpoch(before.storeEpoch) else {
                    return false
                }
                return host.thread.run { [weak host] in
                    guard let host, !actWaiter.isCancelled else {
                        actWaiter.resolve(nil)
                        return
                    }
                    // Another account was opened while the person was asked.
                    guard host.databaseState == before.state, host.isCurrentStoreEpoch(before.storeEpoch) else {
                        actWaiter.resolve(nil)
                        return
                    }
                    let syncEpoch = host.currentSyncEpoch()
                    if case .unavailable(let message) = host.databaseState {
                        host.report(message, epoch: syncEpoch)
                        actWaiter.resolve(nil)
                        return
                    }
                    let performed = host.act(action, args, answer, on: route, epoch: syncEpoch)
                    if performed, !host.engine.syncs { host.widgetsChanged(epoch: syncEpoch) }
                    host.draw(epoch: syncEpoch)
                    actWaiter.resolve(performed && host.isCurrentSyncEpoch(syncEpoch) ? syncEpoch : nil)
                }
            }()
            let actedEpoch = actEnqueued ? await actWaiter.wait(cancellingWith: nil) : nil
            if let actedEpoch, !Task.isCancelled, let host = self,
               host.isCurrentStoreEpoch(before.storeEpoch),
               host.isCurrentSyncEpoch(actedEpoch) {
                host.schedule.request()
            }
        }
        attachNativeTask(task, id: id)
        let enqueued = thread.run { [weak self] in
            guard let self, !beforeWaiter.isCancelled else {
                beforeWaiter.resolve(nil)
                return
            }
            let state = self.databaseState
            let syncEpoch = self.currentSyncEpoch()
            guard let epoch = self.bindNativeTaskStoreEpoch(id) else {
                beforeWaiter.resolve(nil)
                return
            }
            beforeWaiter.resolve((state, epoch, syncEpoch))
        }
        if !enqueued {
            beforeWaiter.resolve(nil)
        }
        return task
    }

    @discardableResult
    func performClipboardWrite(_ text: String) -> Task<Void, Never> {
        let id = reserveNativeTask()
        let task = Task { @MainActor [weak self] in
            defer { self?.finishNativeTask(id) }
            guard !Task.isCancelled, let capabilities = self?.capabilities else { return }
            _ = try? await capabilities.call("clipboard.write", ["text": text])
        }
        attachNativeTask(task, id: id)
        return task
    }

    @discardableResult
    func act(_ action: String, _ args: [String: String], _ values: [String: String], on route: Route, epoch: UInt64? = nil) -> Bool {
        if case .unavailable(let message) = databaseState {
            report(message, epoch: epoch)
            return false
        }
        if engine.call("action", route.input(action: action, args: args, values: values)) != nil { return true }
        report(epoch: epoch)
        return false
    }

    // MARK: - Sync Notices & Write Status

    /// Re-apply a quarantined local write so it queues a fresh outbox mutation.
    public func retryNotice(_ id: String, overrides: [String: String] = [:]) {
        resolveNotice("retry", id: id, overrides: overrides)
    }

    /// Fork a quarantined local write into a new record with a fresh UUID.
    public func forkNotice(_ id: String, overrides: [String: String] = [:]) {
        resolveNotice("fork", id: id, overrides: overrides)
    }

    /// Dismiss a quarantined sync notice without deleting its audit row.
    public func dismissNotice(_ id: String) {
        resolveNotice("dismiss", id: id, overrides: [:])
    }

    /// Amend a record's own last write, send it again or let it go
    /// (InstantRecord::WriteStatus).
    /// `done` is told on the main thread what was wrong, or nil.
    public func changeWrite(_ action: WriteAction, type: String, id: String, mutation: String = "", overrides: [String: String] = [:], done: ((String?) -> Void)? = nil) {
        let onDone = done.map(MainThreadBox.init)
        let enqueued = thread.run {
            let epoch = self.currentSyncEpoch()
            let problem = self.change(action, type: type, id: id, mutation: mutation, overrides: overrides, epoch: epoch)
            let shouldSync = problem == nil && action.sends
            DispatchQueue.main.async {
                if shouldSync && self.isCurrentSyncEpoch(epoch) { self.schedule.request() }
                onDone?.takeOnMain()?(problem)
            }
        }
        if !enqueued, let onDone {
            DispatchQueue.main.async {
                onDone.takeOnMain()?("The app is no longer running.")
            }
        }
    }

    /// The same from a page's form. Answers what was wrong, or nil.
    func take(_ form: WriteForm, of database: String? = nil) async -> String? {
        let outcome: (problem: String?, shouldSync: Bool, epoch: UInt64) = await onThread {
            let epoch = self.currentSyncEpoch()
            if case .unavailable(let message) = self.databaseState {
                self.report(message, epoch: epoch)
                return (message, false, epoch)
            }
            if self.left(database) { return ("Another account was opened.", false, epoch) }
            let problem = self.change(form.action, type: form.type, id: form.id, mutation: form.mutation, overrides: form.overrides, epoch: epoch)
            return (problem, problem == nil && form.action.sends, epoch)
        }
        if outcome.shouldSync {
            await MainActor.run {
                guard self.isCurrentSyncEpoch(outcome.epoch) else { return }
                schedule.request()
            }
        }
        return outcome.problem
    }

    // On the engine's thread.
    @discardableResult
    private func change(_ action: WriteAction, type: String, id: String, mutation: String, overrides: [String: String], epoch: UInt64) -> String? {
        if case .unavailable(let message) = databaseState {
            report(message, epoch: epoch)
            return message
        }
        let payload: [String: Any] = ["action": "write_" + action.rawValue, "type": type, "id": id, "mutation_id": mutation, "overrides": overrides]
        let input = Self.json(payload)
        guard let raw = engine.call("notices", input) else {
            report(epoch: epoch)
            return engine.error()
        }
        let response = Self.notices(raw)
        let problem = response?.ok == false ? response?.error ?? "The write could not be changed." : nil
        DispatchQueue.main.async {
            guard self.isCurrentSyncEpoch(epoch) else { return }
            if let list = response?.notices { self.notices = list }
            if let problem { self.say(problem) }
        }
        draw(epoch: epoch)
        return problem
    }

    private func resolveNotice(_ action: String, id: String, overrides: [String: String]) {
        let payload: [String: Any] = ["action": action, "id": id, "overrides": overrides]
        let input = Self.json(payload)
        thread.run {
            let epoch = self.currentSyncEpoch()
            if case .unavailable(let message) = self.databaseState {
                self.report(message, epoch: epoch)
                return
            }
            guard let raw = self.engine.call("notices", input) else {
                self.report(epoch: epoch)
                return
            }
            let response = Self.notices(raw)
            if let response {
                DispatchQueue.main.async {
                    guard self.isCurrentSyncEpoch(epoch) else { return }
                    if let list = response.notices { self.notices = list }
                    if !response.ok, let message = response.error { self.say(message) }
                }
            }
            self.draw(epoch: epoch)
            if (action == "retry" || action == "fork"), response?.ok == true {
                DispatchQueue.main.async {
                    guard self.isCurrentSyncEpoch(epoch) else { return }
                    self.schedule.request()
                }
            }
        }
    }

    func readNotices(from position: [String: String]) -> [SyncNotice]? {
        let count = Int(position["notices"] ?? "") ?? 0
        guard count > 0 else { return [] }
        guard let raw = engine.call("notices", "{\"action\":\"list\"}"),
              let response = Self.notices(raw) else { return nil }
        return response.notices
    }

    func loadNoticesIfNeeded(from position: [String: String], epoch: UInt64? = nil) {
        if let epoch, !isCurrentSyncEpoch(epoch) { return }
        let targetEpoch = epoch ?? currentSyncEpoch()
        guard let list = readNotices(from: position) else { return }
        DispatchQueue.main.async {
            guard self.isCurrentSyncEpoch(targetEpoch) else { return }
            self.notices = list
        }
    }

    // Whether the last call says records changed. The notices that came
    // with it are taken in.
    func recordsChanged(epoch: UInt64? = nil) -> Bool {
        let signal = NoticeSignal.parse(engine.notice())
        if !signal.syncNotices.isEmpty { mergeNotices(signal.syncNotices, epoch: epoch) }
        return signal.recordsChanged
    }

    private func mergeNotices(_ incoming: [SyncNotice], epoch: UInt64? = nil) {
        let targetEpoch = epoch ?? currentSyncEpoch()
        DispatchQueue.main.async {
            guard self.isCurrentSyncEpoch(targetEpoch) else { return }
            var merged = incoming
            let incomingIds = Set(incoming.map(\.id))
            for existing in self.notices where !incomingIds.contains(existing.id) {
                merged.append(existing)
            }
            self.notices = merged
        }
    }

    private static func notices(_ raw: String) -> SyncNoticesResponse? {
        try? JSONDecoder().decode(SyncNoticesResponse.self, from: Data(raw.utf8))
    }

    // MARK: - Widgets & Deep Links

    /// The app's widgets, if it has any. Given before `start`, they are drawn
    /// from the database as it opens, and after each change to its data.
    public var widgets: Widgets? {
        get { lock.withLock { keptWidgets } }
        set { lock.withLock { keptWidgets = newValue } }
    }

    /// Open the place a widget's tap names (DeepLink). False, and nothing
    /// happens, for a URL that names none this app lets links open.
    @MainActor @discardableResult
    public func open(_ url: URL) -> Bool {
        guard let widgets, let route = DeepLink.route(url, scheme: widgets.scheme, opens: widgets.opens.union([home]), views: views, server: site?.server) else { return false }
        go(to: route)
        return true
    }

    /// The person signed out: nothing of theirs is left on the widgets, and
    /// nothing that was about to be drawn is.
    public func clearWidgets() {
        thread.run {
            self.widgetsDue = false
            self.widgetsRetryNeeded = false
            if self.widgets?.forget() == false {
                Widgets.log.error("Could not clear widget snapshots on sign-out")
            }
        }
    }

    /// Draw the widgets that wait to be drawn, and do not wait longer.
    func drawWidgets() {
        thread.run { self.drawDueWidgets() }
    }

    // On the engine's thread, as the next two are. Many changes are one drawing.
    func widgetsChanged(epoch: UInt64? = nil) {
        if let epoch, !isCurrentSyncEpoch(epoch) { return }
        guard let widgets else { return }
        guard !widgetsDue else { return }
        widgetsDue = true
        DispatchQueue.main.asyncAfter(deadline: .now() + widgets.wait) { [weak self] in self?.drawWidgets() }
    }

    func drawDueWidgets() {
        guard widgetsDue || widgetsRetryNeeded, let widgets else { return }
        widgetsDue = false
        guard databaseState.unavailableMessage == nil else {
            widgetsRetryNeeded = true
            return
        }
        widgetsRetryNeeded = false
        // A server that does not answer is not asked for each.
        if !widgets.draw(owner: databaseState.store?.database ?? "", steadfast: engine.syncs, render: { engine.call("render", $0.input()) }) {
            widgetsRetryNeeded = true
        }
    }
}
