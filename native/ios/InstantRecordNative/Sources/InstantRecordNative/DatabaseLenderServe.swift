import Foundation

extension DatabaseLender {
    /// `wanted` says whether whoever asked is still there when its turn comes.
    func lease(_ database: String, for client: ClientHandle? = nil, wanted: @escaping @Sendable () -> Bool = { true }, _ reply: @escaping Reply) {
        let enqueued = run {
            guard wanted() else { return }
            guard !self.isClosed else { return reply(.gone) }
            guard self.ensure(), self.database == database else { return reply(.gone) }
            guard let pages = self.pages, let state = pages.begin() else { return reply(.busy) }
            let token = UUID().uuidString
            let installed: Bool = self.lock.withLock {
                guard !self.closed else { return false }
                (self.token, self.holder) = (token, client?.id)
                return true
            }
            guard installed else {
                pages.rollback()
                return reply(.gone)
            }
            var lent = Answer.json(["token": token, "size": state.size, "count": state.count, "version": "\(state.version).\(self.generation)"])
            lent.token = token
            reply(lent)
            if self.serve(pages, state) { self.wrote?(client) }
        }
        if !enqueued, wanted() { reply(.gone) }
    }

    // True when something was written. The lease is over when this returns.
    private func serve(_ pages: EnginePages, _ state: (size: Int, count: Int, version: Int)) -> Bool {
        enum Next {
            case work(Ask, Reply)
            case expired([(ask: Ask, reply: Reply)])
        }
        let last = ProcessInfo.processInfo.systemUptime + most
        while true {
            let next: Next = lock.withLock {
                let until = min(last, ProcessInfo.processInfo.systemUptime + idle)
                while asked.isEmpty, token != nil {
                    let remaining = until - ProcessInfo.processInfo.systemUptime
                    guard remaining > 0 else { break }
                    if !lock.wait(until: Date(timeIntervalSinceNow: remaining)),
                       ProcessInfo.processInfo.systemUptime >= until {
                        break
                    }
                }
                guard token != nil, !asked.isEmpty, ProcessInfo.processInfo.systemUptime < last else {
                    return .expired(clearLeaseLocked())
                }
                let item = asked.removeFirst()
                return .work(item.ask, item.reply)
            }
            switch next {
            case let .expired(left):
                pages.rollback()
                left.forEach { $0.reply(.refused) }
                return false
            case let .work(ask, reply):
                switch ask {
                case let .read(first, count):
                    reply(Self.validRead(first: first, count: count) ? pages.read(first: first, count: count).map { Answer(status: 200, body: $0) } ?? .refused : .wrong)
                case let .commit(numbers, data, count):
                    let whole = Self.validCommit(numbers: numbers, data: data, count: count, pageSize: state.size)
                    let done = whole && pages.commit(numbers, data, count: count)
                    if !done { pages.rollback() } else { generation += 1 }
                    let version = "\(state.version).\(generation)"
                    let left = lock.withLock { clearLeaseLocked() }
                    reply(done ? .json(["version": version]) : .refused)
                    left.forEach { $0.reply(.refused) }
                    return done
                case .end:
                    pages.rollback()
                    let left = lock.withLock { clearLeaseLocked() }
                    reply(Answer(status: 200))
                    left.forEach { $0.reply(.refused) }
                    return false
                }
            }
        }
    }

    private static func validCommit(numbers: [UInt32], data: Data, count: Int, pageSize: Int) -> Bool {
        guard pageSize > 0,
              (1...Int(UInt32.max)).contains(count),
              !numbers.isEmpty,
              numbers.count <= count else { return false }
        let expected = numbers.count.multipliedReportingOverflow(by: pageSize)
        guard !expected.overflow, data.count == expected.partialValue else { return false }
        var seen = Set<UInt32>(minimumCapacity: numbers.count)
        for number in numbers {
            guard number >= 1, Int(number) <= count, seen.insert(number).inserted else { return false }
        }
        return true
    }
}
