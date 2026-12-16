import SwiftUI

/// A first screen whose body is a `tab_view`: the system's tab bar, with each
/// tab a navigation stack of its own over the part of the screen it holds.
/// Which tab is on show is the screen's local value of the tab view's name.
struct RootTabs: View {
    @ObservedObject var host: AppHost
    let tabs: Node
    @State private var tokens = TabTokens()

    var body: some View {
        let name = tabs.prop("name")
        let route = host.root
        let items = Self.keyed(tabs.children(of: "tab"))
        let keys = items.map(\.key)
        let chrome = TabChrome.extract(from: tabs)
        let current = host.local(name, on: route)
        let shown = Self.shown(in: items, selecting: current)
        let slots = Self.slots(in: items, selecting: current)
        let selection = Self.selection(for: items, name: name, on: route, host: host)
        tabView(slots: slots, selection: selection)
        .environment(\.ownTabBar, chrome.bar.map { TabBarRoom(points: $0.prop("room")) })
        .modifier(SidebarAdaptableTabs(chrome: chrome, route: route, host: host))
        .modifier(TabBottomAccessoryModifier(node: chrome.bottomAccessory, route: route, host: host))
        .modifier(MinimizedBar())
        .overlay {
            if let bar = chrome.bar, let shown {
                OwnTabBar(bar: bar, route: route, host: host, token: tokens.entry(for: shown.key))
                    .environment(\.shownTab, shown.node.prop("value"))
            }
        }
        .onAppear { tokens.restore(to: host) }
        .onChange(of: keys) { _, now in tokens.prune(keeping: Set(now), from: host) }
        .onDisappear { tokens.clear(from: host) }
    }

    struct TabSlot: Identifiable {
        let keyed: Node.Keyed
        let shown: Bool
        var id: String { keyed.key }
    }

    @ViewBuilder
    private func tabView(slots: [TabSlot], selection: Binding<String>) -> some View {
        if #available(iOS 18, macOS 15, *) {
            TabView(selection: selection) {
                ForEach(slots) { slot in
                    Tab(value: slot.keyed.key) {
                        TabStack(tab: slot.keyed.node, host: host, token: tokens.entry(for: slot.keyed.key), shown: slot.shown, key: slot.keyed.key)
                    } label: {
                        Label(slot.keyed.node.text, systemImage: Icons.symbol(slot.keyed.node.prop("image")))
                    }
                    .customizationID(slot.keyed.key)
                }
            }
        } else {
            TabView(selection: selection) {
                ForEach(slots) { slot in
                    TabStack(tab: slot.keyed.node, host: host, token: tokens.entry(for: slot.keyed.key), shown: slot.shown, key: slot.keyed.key)
                        .tabItem { Label(slot.keyed.node.text, systemImage: Icons.symbol(slot.keyed.node.prop("image"))) }
                        .tag(slot.keyed.key)
                }
            }
        }
    }

    /// The tab on show: the first matching `value`, falling back to the first
    /// tab when the stored selection is empty or no longer present.
    nonisolated static func shown(in items: [Node.Keyed], selecting value: String) -> Node.Keyed? {
        guard !value.isEmpty else { return items.first }
        return items.first { $0.node.prop("value") == value } ?? items.first
    }

    /// Resolves each tab's `shown` flag against the unique resolved shown tab key
    /// so duplicate `value` props never mark more than the first matching tab shown.
    nonisolated static func slots(in items: [Node.Keyed], selecting value: String) -> [TabSlot] {
        let shownKey = Self.shown(in: items, selecting: value)?.key
        return items.map { TabSlot(keyed: $0, shown: $0.key == shownKey) }
    }

    /// Binding between `TabView`'s unique tab keys and `host`'s local tab value,
    /// translating chosen keys back to `prop("value")` and ignoring unknown keys.
    @MainActor
    static func selection(for items: [Node.Keyed], name: String, on route: Route, host: AppHost) -> Binding<String> {
        Binding<String>(
            get: { Self.shown(in: items, selecting: host.local(name, on: route))?.key ?? "" },
            set: { key in
                guard let chosen = items.first(where: { $0.key == key }) else { return }
                let previous = host.coming.route != nil
                    ? Self.shown(in: items, selecting: host.local(name, on: route))?.key
                    : nil
                host.write(chosen.node.prop("value"), to: name, on: route, moving: false)
                if host.coming.route != nil,
                   Self.shown(in: items, selecting: host.local(name, on: route))?.key != previous {
                    host.clearComing()
                }
            }
        )
    }

    /// Stable identities for each tab: `id` when set, else `value`, falling
    /// back to position only when both are empty, with duplicate keys
    /// disambiguated so `ForEach` and `TabTokens` never collide.
    nonisolated static func keyed(_ nodes: [Node]) -> [Node.Keyed] {
        var counts: [String: Int] = [:]
        var used: Set<String> = []
        return nodes.enumerated().map { offset, node in
            let base: String
            if !node.id.isEmpty {
                base = node.id
            } else if !node.prop("value").isEmpty {
                base = node.prop("value")
            } else {
                base = "#\(offset)"
            }
            var count = counts[base, default: 0] + 1
            var key = count == 1 ? base : "\(base)#\(count)"
            while used.contains(key) {
                count += 1
                key = "\(base)#\(count)"
            }
            counts[base] = count
            used.insert(key)
            return Node.Keyed(key: key, node: node)
        }
    }

    /// The tab view a screen's body is, if it is one.
    nonisolated static func of(_ screen: Node?) -> Node? {
        guard let first = screen?.children.first, first.kind == "tabs" else { return nil }
        return first
    }
}

/// Owned by `RootTabs` because switching tabs fires each tab's `onDisappear`
/// while `TabView` stays mounted; teardown and dropped tabs clear `AppHost`.
@MainActor
final class TabTokens {
    @MainActor
    final class Entry: ObservableObject {
        @Published var path: [Route] = []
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
    }

    private var byKey: [String: Entry] = [:]

    func entry(for key: String) -> Entry {
        if let existing = byKey[key] { return existing }
        let entry = Entry()
        byKey[key] = entry
        return entry
    }

    func prune(keeping keys: Set<String>, from host: AppHost) {
        for key in Array(byKey.keys) where !keys.contains(key) {
            if let removed = byKey.removeValue(forKey: key) {
                host.visited([], in: removed.id)
            }
        }
    }

    func clear(from host: AppHost) {
        for entry in byKey.values {
            host.visited([], in: entry.id)
        }
    }

    func restore(to host: AppHost) {
        for entry in byKey.values where !entry.routes.isEmpty {
            host.visited(entry.routes, in: entry.id, opening: false)
        }
    }
}

/// One tab: what it holds, with the screens its rows open pushed over it.
/// They are on show, and kept up to date, while the tab is not.
struct TabStack: View {
    let tab: Node
    @ObservedObject var host: AppHost
    @ObservedObject var token: TabTokens.Entry
    /// The tab on show takes what a link opens, which the host pushes.
    let shown: Bool
    var key: String? = nil
    @Environment(\.ownTabBar) private var ownTabBar

    var body: some View {
        NavigationStack(path: $token.path) {
            Group {
                if let content = tab.keyed.first {
                    NodeView(node: content.node, route: host.root, host: host, first: true)
                        .modifier(MotionScreen())
                }
            }
            .modifier(RoomForTabBar(room: ownTabBar))
            .modifier(StatusLines(host: host))
            .navigationDestination(for: Route.self) { PlaceView(route: $0, host: host, site: host.site, views: host.views).modifier(StatusLines(host: host, route: $0)).modifier(ZoomArrival(route: $0)) }
        }
        .modifier(ZoomStack())
        .modifier(SystemTabBar(hidden: ownTabBar != nil))
        .environment(\.opens, {
            let host = self.host
            let token = self.token
            return Opens(
                push: { [weak token] in token?.path.append($0) },
                sheet: { [weak host] in host?.sheet = $0 },
                replace: { [weak token, weak host] target in
                    guard let token, let host, !token.path.isEmpty, token.path[token.path.count - 1] != target else { return }
                    token.path[token.path.count - 1] = target
                    token.record(token.path, on: host, openingRoute: target.isScreen ? target : nil)
                    Opens.tellReplaced()
                },
                canReplace: { [weak token] in !(token?.path.isEmpty ?? true) }
            )
        }())
        .onChange(of: token.path) { _, now in token.record(now, on: host) }
        .onChange(of: host.path, initial: true) { _, _ in absorbHostPath() }
        .onChange(of: shown) { wasShown, isShown in
            if wasShown && !isShown {
                host.clearComing(ifTab: key)
            } else if isShown {
                absorbHostPath()
            }
        }
    }

    private func absorbHostPath() {
        guard shown, !host.path.isEmpty else { return }
        let routes = host.path
        token.path = routes
        token.record(routes, on: host, opening: false)
        host.path = []
    }
}
