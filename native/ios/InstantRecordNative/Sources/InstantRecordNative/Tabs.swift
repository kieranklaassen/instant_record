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
        let selection = Binding(get: { host.local(name, on: route) }, set: { host.write($0, to: name, on: route, moving: false) })
        let shown = items.first { $0.node.prop("value") == host.local(name, on: route) } ?? items.first
        tabView(items: items, name: name, route: route, selection: selection)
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

    @ViewBuilder
    private func tabView(items: [Node.Keyed], name: String, route: Route, selection: Binding<String>) -> some View {
        if #available(iOS 18, macOS 15, *) {
            TabView(selection: selection) {
                ForEach(items) { keyed in
                    Tab(value: keyed.node.prop("value")) {
                        TabStack(tab: keyed.node, host: host, token: tokens.entry(for: keyed.key), shown: host.local(name, on: route) == keyed.node.prop("value"))
                    } label: {
                        Label(keyed.node.text, systemImage: Icons.symbol(keyed.node.prop("image")))
                    }
                    .customizationID(keyed.key)
                }
            }
        } else {
            TabView(selection: selection) {
                ForEach(items) { keyed in
                    TabStack(tab: keyed.node, host: host, token: tokens.entry(for: keyed.key), shown: host.local(name, on: route) == keyed.node.prop("value"))
                        .tabItem { Label(keyed.node.text, systemImage: Icons.symbol(keyed.node.prop("image"))) }
                        .tag(keyed.node.prop("value"))
                }
            }
        }
    }

    /// Stable identities for each tab: `id` when set, else `value`, falling
    /// back to position only when both are empty, with duplicate keys
    /// disambiguated so `ForEach` and `TabTokens` never collide.
    static func keyed(_ nodes: [Node]) -> [Node.Keyed] {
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
    static func of(_ screen: Node?) -> Node? {
        guard let first = screen?.children.first, first.kind == "tabs" else { return nil }
        return first
    }
}

/// Owned by `RootTabs` because switching tabs fires each tab's `onDisappear`
/// while `TabView` stays mounted; teardown and dropped tabs clear `AppHost`.
@MainActor
private final class TabTokens {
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
private struct TabStack: View {
    let tab: Node
    @ObservedObject var host: AppHost
    @ObservedObject var token: TabTokens.Entry
    /// The tab on show takes what a link opens, which the host pushes.
    let shown: Bool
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
        .environment(\.opens, Opens(
            push: { token.path.append($0) },
            sheet: { host.sheet = $0 },
            replace: { target in
                guard !token.path.isEmpty, token.path[token.path.count - 1] != target else { return }
                token.path[token.path.count - 1] = target
                token.record(token.path, on: host, openingRoute: target.isScreen ? target : nil)
                Opens.tellReplaced()
            },
            canReplace: { !token.path.isEmpty }
        ))
        .onChange(of: token.path) { _, now in token.record(now, on: host) }
        .onChange(of: host.path, initial: true) { _, now in
            guard shown, !now.isEmpty else { return }
            token.path = now
            token.record(now, on: host, opening: false)
            host.path = []
        }
    }
}

/// What a `tab_bar` draws, over the tabs and at their foot. It is there while the tab on show is
/// at its first page: a page that was opened from it has the way back.
private struct OwnTabBar: View {
    let bar: Node
    let route: Route
    let host: AppHost
    @ObservedObject var token: TabTokens.Entry
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack(alignment: .bottom) {
            if token.path.isEmpty {
                ForEach(bar.keyed) { NodeView(node: $0.node, route: route, host: host) }
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea(.keyboard)
        .animation(still ? nil : .easeInOut(duration: 0.22), value: token.path.isEmpty)
    }
}

/// How much of the foot of a tab's first page a `tab_bar` asks to be kept free.
struct TabBarRoom: Equatable, Sendable {
    let height: CGFloat

    init(points: String) {
        let points = Double(points) ?? 0
        height = points.isFinite ? max(points, 0) : 0
    }
}

private struct OwnTabBarKey: EnvironmentKey { static let defaultValue: TabBarRoom? = nil }
private struct ShownTabKey: EnvironmentKey { static let defaultValue = "" }

extension EnvironmentValues {
    /// Set where the app draws its own bar, and the system's is gone.
    var ownTabBar: TabBarRoom? {
        get { self[OwnTabBarKey.self] }
        set { self[OwnTabBarKey.self] = newValue }
    }
}

public extension EnvironmentValues {
    /// In a view that a `tab_bar` holds: the value of the tab on show.
    var shownTab: String {
        get { self[ShownTabKey.self] }
        set { self[ShownTabKey.self] = newValue }
    }
}

private struct RoomForTabBar: ViewModifier {
    let room: TabBarRoom?

    @ViewBuilder func body(content: Content) -> some View {
        if let room { content.safeAreaPadding(.bottom, room.height) } else { content }
    }
}

private struct SystemTabBar: ViewModifier {
    let hidden: Bool

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        if hidden { content.toolbar(.hidden, for: .tabBar) } else { content }
        #else
        content
        #endif
    }
}

/// On iOS 26 the bar folds into its selected tab while the page scrolls down.
private struct MinimizedBar: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Tabs that adapt into a sidebar where the platform has room for one, applied
/// only when the `tab_view` declares sidebar chrome so ordinary `tab_view`
/// screens keep the system's default tab bar layout.
private struct SidebarAdaptableTabs: ViewModifier {
    let chrome: TabChrome
    let route: Route
    let host: AppHost

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *), chrome.hasSidebarChrome {
            content
                .tabViewStyle(.sidebarAdaptable)
                .modifier(TabViewCustomizationModifier(storageKey: chrome.customizationStorageKey))
                .modifier(TabSidebarHeaderModifier(node: chrome.sidebarHeader, route: route, host: host))
                .modifier(TabSidebarFooterModifier(node: chrome.sidebarFooter, route: route, host: host))
                .modifier(TabSidebarBottomBarModifier(node: chrome.sidebarBottomBar, route: route, host: host))
                .modifier(TabContentToolbarModifier(items: chrome.contentToolbarItems, route: route, host: host))
        } else {
            content
        }
    }
}

/// Optional sidebar chrome, bottom accessory and bar slots attached to a `tab_view`.
struct TabChrome: Equatable, Sendable {
    let sidebarHeader: Node?
    let sidebarFooter: Node?
    let sidebarBottomBar: Node?
    let bottomAccessory: Node?
    let bar: Node?
    let contentToolbarItems: [Node]
    let customizationStorageKey: String?

    nonisolated var hasSidebarChrome: Bool {
        sidebarHeader != nil || sidebarFooter != nil || sidebarBottomBar != nil || !contentToolbarItems.isEmpty || customizationStorageKey != nil
    }

    nonisolated static func extract(from tabs: Node) -> TabChrome {
        func slot(_ kind: String) -> Node? {
            tabs.children(of: kind).last(where: { !$0.children.isEmpty })
        }
        return TabChrome(
            sidebarHeader: slot("tab-sidebar-header"),
            sidebarFooter: slot("tab-sidebar-footer"),
            sidebarBottomBar: slot("tab-sidebar-bottom-bar"),
            bottomAccessory: slot("tab-bottom-accessory"),
            bar: slot("tab-bar"),
            contentToolbarItems: tabs.children(of: "content-toolbar").flatMap(\.children),
            customizationStorageKey: TabCustomizationSpec.storageKey(tabs.prop("customization"))
        )
    }
}

private struct TabSidebarHeaderModifier: ViewModifier {
    let node: Node?
    let route: Route
    let host: AppHost

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.tabViewSidebarHeader {
                if let node {
                    NodeView(node: node, route: route, host: host)
                }
            }
        } else {
            content
        }
    }
}

private struct TabSidebarFooterModifier: ViewModifier {
    let node: Node?
    let route: Route
    let host: AppHost

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.tabViewSidebarFooter {
                if let node {
                    NodeView(node: node, route: route, host: host)
                }
            }
        } else {
            content
        }
    }
}

private struct TabSidebarBottomBarModifier: ViewModifier {
    let node: Node?
    let route: Route
    let host: AppHost

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.tabViewSidebarBottomBar {
                if let node {
                    NodeView(node: node, route: route, host: host)
                }
            }
        } else {
            content
        }
    }
}

private struct TabBottomAccessoryModifier: ViewModifier {
    let node: Node?
    let route: Route
    let host: AppHost

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: node != nil) {
                if let node {
                    NodeView(node: node, route: route, host: host)
                }
            }
        } else if #available(iOS 26, *), let node {
            content.tabViewBottomAccessory {
                NodeView(node: node, route: route, host: host)
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private struct TabContentToolbarModifier: ViewModifier {
    let items: [Node]
    let route: Route
    let host: AppHost

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18.4, *) {
            let keyed = Node.keyed(items)
            content.contentToolbar(for: .tabViewSidebar) {
                if !keyed.isEmpty {
                    ForEach(keyed) { NodeView(node: $0.node, route: route, host: host) }
                }
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}
