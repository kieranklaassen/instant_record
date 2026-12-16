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
    final class StackEntry {
        private(set) var routes: [Route] = []
        var id: ObjectIdentifier { ObjectIdentifier(self) }

        func record(_ routes: [Route], on host: AppHost, opening: Bool = true) {
            let previous = self.routes
            self.routes = routes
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
            self.routes = routes
            host.visited(routes, in: id, openingRoute: openingRoute)
        }

        func clear(from host: AppHost) {
            host.visited([], in: id)
        }

        func restore(to host: AppHost) {
            if !routes.isEmpty {
                host.visited(routes, in: id, opening: false)
            }
        }
    }

    final class DestinationTracker {
        private var active: [(id: UUID, route: Route)] = []
        var id: ObjectIdentifier { ObjectIdentifier(self) }
        var routes: [Route] { active.map(\.route) }

        func enter(_ token: UUID, route: Route, on host: AppHost, opening: Bool = true) {
            if let existing = active.first(where: { $0.id == token }) {
                if existing.route != route { replace(token, with: route, on: host) }
                return
            }
            active.append((token, route))
            host.visited(routes, in: id, opening: opening)
        }

        func replace(_ token: UUID, with route: Route, on host: AppHost) {
            guard let index = active.firstIndex(where: { $0.id == token }) else {
                enter(token, route: route, on: host)
                return
            }
            guard active[index].route != route else { return }
            active.remove(at: index)
            host.visited(routes, in: id, opening: false)
            active.append((token, route))
            host.visited(routes, in: id)
        }

        func leave(_ token: UUID, on host: AppHost) {
            let before = active.count
            active.removeAll { $0.id == token }
            guard active.count != before else { return }
            host.visited(routes, in: id)
        }

        func clear(from host: AppHost) {
            host.visited([], in: id)
        }

        func reset(from host: AppHost) {
            active.removeAll()
            host.visited([], in: id)
        }

        func restore(to host: AppHost) {
            if !active.isEmpty {
                host.visited(routes, in: id, opening: false)
            }
        }
    }

    let detail = StackEntry()
    private var columns: [String: DestinationTracker] = [:]

    func tracker(for column: String) -> DestinationTracker {
        if let existing = columns[column] { return existing }
        let created = DestinationTracker()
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

    var body: some View {
        PlaceView(route: route, host: host, site: host.site, views: host.views)
            .modifier(ZoomArrival(route: route))
            .onAppear {
                tracker.enter(token, route: route, on: host, opening: openedRoute != route)
                openedRoute = route
            }
            .onChange(of: route) { _, next in
                openedRoute = next
                tracker.replace(token, with: next, on: host)
            }
            .onDisappear { tracker.leave(token, on: host) }
    }
}

struct SplitNavigation: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @State private var visibility: NavigationSplitViewVisibility
    @State private var compactColumn: NavigationSplitViewColumn
    @State private var detailPath: [Route] = []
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
        .onAppear { tokens.restore(to: host) }
        .onDisappear { tokens.clear(from: host) }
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
