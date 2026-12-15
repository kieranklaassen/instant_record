import SwiftUI

struct Days: View {
    let name: String
    let value: String
    let put: (String) -> Void
    var body: some View {
        #if os(iOS)
        MultiDatePicker(name, selection: Binding(
            get: { Set(value.split(separator: ",").compactMap { Day.date(String($0)) }.map { Calendar.current.dateComponents([.calendar, .era, .year, .month, .day], from: $0) }) },
            set: { put($0.compactMap { Calendar.current.date(from: $0) }.sorted().map { Day.written($0) }.joined(separator: ",")) }))
        #else
        Text(value)
        #endif
    }
}

/// Rows that a finger puts in another order. Ruby hears the ids as they are.
struct Reorder: View {
    struct Pending: Equatable {
        var order: [String] = []
        var generation = 0

        func displayed(given: [String]) -> [String] {
            guard !order.isEmpty, order.count == given.count, order.sorted() == given.sorted() else { return given }
            return order
        }

        mutating func move(given: [String], from: IndexSet, to: Int) -> (order: [String], generation: Int) {
            var now = displayed(given: given)
            now.move(fromOffsets: from, toOffset: to)
            order = now
            generation += 1
            return (now, generation)
        }

        mutating func expire(_ mine: Int) {
            if mine == generation { order = [] }
        }

        mutating func sync() {
            generation += 1
            order = []
        }
    }

    @MainActor
    final class Controller: ObservableObject {
        typealias Schedule = (_ delay: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> @Sendable () -> Void

        @Published private(set) var pending = Pending()
        private let schedule: Schedule
        private let active = CancellationSlot()
        private var visibleRows: Set<String> = []

        init(schedule: @escaping Schedule = Controller.mainQueueSchedule) {
            self.schedule = schedule
        }

        func displayed(given: [String]) -> [String] {
            pending.displayed(given: given)
        }

        @discardableResult
        func move(given: [String], from: IndexSet, to: Int) -> [String] {
            let slot = active.begin()
            let moved = pending.move(given: given, from: from, to: to)
            // Ruby's order is the one that counts, also when it said no.
            let stop = schedule(1) { [weak self] in
                guard let self, self.active.finish(ifGeneration: slot) else { return }
                self.pending.expire(moved.generation)
            }
            active.store(stop, for: slot)
            return moved.order
        }

        func rowAppeared(_ id: String) {
            visibleRows.insert(id)
        }

        func rowDisappeared(_ id: String) {
            guard visibleRows.remove(id) != nil else { return }
            if visibleRows.isEmpty {
                cancel()
            }
        }

        func sync(given: [String]? = nil) {
            if let given {
                visibleRows.formIntersection(given)
            }
            active.cancel()
            if !pending.order.isEmpty {
                pending.sync()
            }
        }

        func cancel() {
            sync()
        }

        nonisolated static func mainQueueSchedule(
            _ delay: TimeInterval,
            _ action: @escaping @MainActor @Sendable () -> Void
        ) -> @Sendable () -> Void {
            let task = Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                action()
            }
            return { task.cancel() }
        }
    }

    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @StateObject private var controller = Controller()

    var body: some View {
        let rows = Dictionary(node.children.map { ($0.id, $0) }) { first, _ in first }
        let given = node.children.map(\.id)
        ForEach(controller.displayed(given: given), id: \.self) { id in
            if let row = rows[id] {
                NodeView(node: row, route: route, host: host)
                    .onAppear { controller.rowAppeared(id) }
                    .onDisappear { controller.rowDisappeared(id) }
            }
        }
        .onMove { from, to in
            let order = controller.move(given: given, from: from, to: to)
            host.perform(node.action, args: node.args.merging(["order": order.joined(separator: ",")]) { _, new in new }, on: route)
        }
        .onChange(of: given) { _, next in controller.sync(given: next) }
    }
}
