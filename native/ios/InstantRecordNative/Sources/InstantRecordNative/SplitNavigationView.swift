import SwiftUI

private struct SplitNavigationConsumesHostPathKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var splitNavigationConsumesHostPath: Bool {
        get { self[SplitNavigationConsumesHostPathKey.self] }
        set { self[SplitNavigationConsumesHostPathKey.self] = newValue }
    }
}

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

struct SplitColumnDestination: View {
    let route: Route
    let host: AppHost
    let tracker: SplitTokens.DestinationTracker
    @State private var token = UUID()
    @State private var openedRoute: Route?
    @State private var appeared = false

    var body: some View {
        PlaceView(route: route, host: host, site: host.site, views: host.views)
            .modifier(ZoomArrival(route: route))
            .onAppear {
                appeared = true
                tracker.enter(token, route: route, on: host, opening: openedRoute != route)
                openedRoute = route
            }
            .onChange(of: route) { _, next in
                guard appeared else { return }
                openedRoute = next
                tracker.replace(token, with: next, on: host)
            }
            .onChange(of: ObjectIdentifier(host)) { _, _ in
                guard appeared else { return }
                tracker.enter(token, route: route, on: host, opening: false)
            }
            .onDisappear {
                appeared = false
                tracker.leave(token, on: host)
            }
    }
}

struct SplitNavigation: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @State private var visibility: NavigationSplitViewVisibility
    @State private var compactColumn: NavigationSplitViewColumn
    @State private var detailPath: [Route] = []
    @State private var appeared = false
    @StateObject private var tokens = SplitTokens()
    @Environment(\.opens) private var outerOpens
    @Environment(\.splitNavigationConsumesHostPath) private var consumesHostPath

    init(node: Node, route: Route, host: AppHost) {
        self.node = node
        self.route = route
        self.host = host
        let initial = Self.visibility(node.prop("visibility"))
        _visibility = State(initialValue: initial)
        _compactColumn = State(initialValue: initial == .detailOnly ? .detail : .sidebar)
    }

    nonisolated static func visibility(_ raw: String) -> NavigationSplitViewVisibility {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "all": .all
        case "double", "doubleColumn": .doubleColumn
        case "detail", "detailOnly": .detailOnly
        default: .automatic
        }
    }

    nonisolated static func hasContentColumn(_ node: Node) -> Bool {
        !node.children(of: "split-content").isEmpty
    }

    nonisolated static func isRoot(_ screen: Node?) -> Bool {
        guard let screen else { return false }
        let content = screen.children.filter { !PageNodeView.chromeKinds.contains($0.kind) }
        guard content.count == 1 else { return false }
        let first = content[0]
        if first.kind == "split-navigation" { return true }
        if first.kind == "navigation" {
            let inner = first.children.filter { !PageNodeView.chromeKinds.contains($0.kind) }
            return inner.count == 1 && inner[0].kind == "split-navigation"
        }
        return false
    }

    nonisolated static func shouldUnwrapColumnChildren(_ children: [Node]) -> Bool {
        children.count == 1 && PageNodeView.isFullBleed(children[0])
    }

    private var columnOpens: Opens {
        let host = self.host
        let tokens = self.tokens
        let detailPath = $detailPath
        let compactColumn = $compactColumn
        let outerOpens = self.outerOpens
        return Opens(
            push: { [weak tokens] target in
                guard tokens != nil else { return }
                compactColumn.wrappedValue = .detail
                detailPath.wrappedValue.append(target)
            },
            sheet: outerOpens.sheet ?? { [weak host] in host?.sheet = $0 },
            replace: { [weak host, weak tokens] target in
                guard let host, let tokens else { return }
                if !detailPath.wrappedValue.isEmpty {
                    guard detailPath.wrappedValue[detailPath.wrappedValue.count - 1] != target else { return }
                    compactColumn.wrappedValue = .detail
                    detailPath.wrappedValue[detailPath.wrappedValue.count - 1] = target
                    tokens.detail.record(detailPath.wrappedValue, on: host, openingRoute: target.isScreen ? target : nil)
                    Opens.tellReplaced()
                } else if let replace = outerOpens.replace, outerOpens.canReplace?() ?? true {
                    replace(target)
                }
            },
            canReplace: { [weak host, weak tokens] in
                guard host != nil, tokens != nil else { return false }
                return !detailPath.wrappedValue.isEmpty || (outerOpens.replace != nil && (outerOpens.canReplace?() ?? true))
            }
        )
    }

    var body: some View {
        let hasContent = Self.hasContentColumn(node)
        Group {
            if hasContent {
                NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $compactColumn) {
                    column("split-sidebar")
                } content: {
                    column("split-content")
                } detail: {
                    detailColumn
                }
            } else {
                NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $compactColumn) {
                    column("split-sidebar")
                } detail: {
                    detailColumn
                }
            }
        }
        .environment(\.opens, columnOpens)
        .onAppear {
            appeared = true
            tokens.restore(to: host)
        }
        .onDisappear {
            appeared = false
            tokens.clear(from: host)
        }
        .onChange(of: ObjectIdentifier(host)) { _, _ in
            if appeared {
                tokens.restore(to: host)
            } else {
                tokens.clearRegistered()
            }
        }
        .onChange(of: hasContent) { _, present in
            if !present { tokens.clearColumn("split-content", from: host) }
        }
        .onChange(of: detailPath) { _, now in
            tokens.detail.record(now, on: host)
        }
        .onChange(of: host.path, initial: true) { _, now in
            guard consumesHostPath, !now.isEmpty else { return }
            compactColumn = .detail
            detailPath = now
            tokens.detail.record(now, on: host, opening: false)
            host.path = []
        }
        .onChange(of: node.prop("visibility")) { _, next in
            let resolved = Self.visibility(next)
            visibility = resolved
            if resolved == .detailOnly { compactColumn = .detail }
        }
    }

    @ViewBuilder private func columnContent(_ kind: String) -> some View {
        let parts = node.children(of: kind)
        if parts.isEmpty {
            EmptyView()
        } else if parts.count == 1 {
            NodeView(node: parts[0], route: route, host: host)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Node.keyed(parts)) { NodeView(node: $0.node, route: route, host: host) }
            }
        }
    }

    private func column(_ kind: String) -> some View {
        columnContent(kind)
            .environment(\.splitNavigationConsumesHostPath, false)
            .navigationDestination(for: Route.self) {
                SplitColumnDestination(route: $0, host: host, tracker: tokens.tracker(for: kind))
            }
    }

    private var detailColumn: some View {
        NavigationStack(path: $detailPath) {
            columnContent("split-detail")
                .environment(\.splitNavigationConsumesHostPath, false)
                .navigationDestination(for: Route.self) {
                    PlaceView(route: $0, host: host, site: host.site, views: host.views)
                        .modifier(ZoomArrival(route: $0))
                }
        }
        .modifier(ZoomStack())
    }
}

/// Two panes where there is room for two: an iPad, a Mac, an open iPhone
/// Duo, whose fold they keep clear of. One over the other on a phone.
struct Split<Primary: View, Secondary: View>: View {
    @ViewBuilder let primary: () -> Primary
    @ViewBuilder let secondary: () -> Secondary
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        if #available(iOS 27.1, macOS 27.1, *) {
            ArrangementView { pane(primary) } secondary: { pane(secondary) }
        } else if width == .regular {
            HStack(spacing: 0) {
                pane(primary)
                Divider()
                pane(secondary)
            }
        } else {
            VStack(spacing: 0) {
                pane(primary)
                pane(secondary)
            }
        }
    }

    private func pane<Inside: View>(_ inside: () -> Inside) -> some View {
        VStack(alignment: .leading, spacing: 8) { inside() }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
