import Foundation

extension AppHost {
    func typedValues(on route: Route) -> [String: String] {
        if Thread.isMainThread { return typed[route] ?? [:] }
        return lock.withLock { typedState.snapshot[route] ?? [:] }
    }

    func typedValue(_ name: String, on route: Route) -> String? {
        lock.withLock { typedState.snapshot[route]?[name] }
    }

    func holdTypedOffMain(_ value: String, for name: String, on route: Route) {
        let token = lock.withLock {
            typedState.record(value, for: name, on: route)
        }
        DispatchQueue.main.async {
            self.flushTypedToMain(value, for: name, on: route, epoch: token.epoch, sequence: token.seq)
            if route == self.root { self.clearComingIfRootTabChanged(forLocal: name) }
        }
    }

    func shouldWriteLocalOnMain(_ value: String, to name: String, on route: Route, localState: LocalState) -> Bool {
        let mainTyped = typed[route]?[name]
        return lock.withLock {
            let snapshotTyped = typedState.snapshot[route]?[name]
            let current = snapshotTyped ?? localState.currentValue(name)
            return current != value || !localState.hasValue(name) || (snapshotTyped != nil && mainTyped != value)
        }
    }

    func storeLocalAndTyped(_ value: String, to name: String, on route: Route, localState: LocalState) -> (epoch: UInt64, seq: UInt64)? {
        lock.withLock {
            _ = localState.store(value, to: name)
            guard typedState.snapshot[route]?[name] != nil else { return nil }
            return typedState.record(value, for: name, on: route)
        }
    }

    func writeLocalOffMain(_ value: String, to name: String, on route: Route) {
        let localState = locals.of(route)
        let pending: (box: LocalState.Box, shouldNotify: Bool, typedToken: (epoch: UInt64, seq: UInt64)?)? = lock.withLock {
            let wasPresent = localState.hasValue(name)
            let current = typedState.snapshot[route]?[name] ?? localState.currentValue(name)
            guard current != value || !wasPresent else { return nil }
            let (box, boxChanged) = localState.store(value, to: name)
            let typedToken: (epoch: UInt64, seq: UInt64)? = typedState.snapshot[route]?[name] != nil
                ? typedState.record(value, for: name, on: route)
                : nil
            return (box, boxChanged || !wasPresent, typedToken)
        }
        guard let pending else { return }
        if pending.shouldNotify || pending.typedToken != nil {
            DispatchQueue.main.async {
                if pending.shouldNotify {
                    pending.box.notifyMutationOnMain()
                }
                if let token = pending.typedToken {
                    self.flushTypedToMain(value, for: name, on: route, epoch: token.epoch, sequence: token.seq)
                }
                if route == self.root { self.clearComingIfRootTabChanged(forLocal: name) }
            }
        }
    }

    func flushTypedToMain(_ value: String, for name: String, on route: Route, epoch: UInt64, sequence: UInt64) {
        let shouldApply = lock.withLock {
            typedState.epoch == epoch && typedState.versions[route]?[name] == sequence
        }
        guard shouldApply else { return }
        flushingTypedToMain = true
        defer { flushingTypedToMain = false }
        typed[route, default: [:]][name] = value
    }

    func syncTypedDidSet(oldValue: [Route: [String: String]]) {
        guard !flushingTypedToMain else { return }
        let current = typed
        lock.withLock {
            if current.isEmpty {
                typedState.epoch &+= 1
                typedState.snapshot = current
                typedState.versions = [:]
                return
            }

            if current == oldValue {
                return
            }

            for (route, oldFields) in oldValue {
                guard let newFields = current[route] else {
                    typedState.snapshot[route] = nil
                    typedState.versions[route] = nil
                    continue
                }
                for name in oldFields.keys where newFields[name] == nil {
                    typedState.snapshot[route]?[name] = nil
                    typedState.versions[route]?[name] = nil
                }
            }

            for (route, newFields) in current {
                let oldFields = oldValue[route] ?? [:]
                if oldValue[route] == nil && newFields.isEmpty {
                    typedState.snapshot[route] = typedState.snapshot[route] ?? [:]
                    continue
                }
                guard newFields != oldFields else { continue }
                for (name, value) in newFields where oldFields[name] != value {
                    typedState.record(value, for: name, on: route)
                }
            }
        }
        if current[root] != oldValue[root] {
            clearComingIfRootTabChanged()
        }
    }
}
