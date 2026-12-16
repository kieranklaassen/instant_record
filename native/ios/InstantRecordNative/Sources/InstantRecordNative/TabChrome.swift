import SwiftUI

/// What a `tab_bar` draws, over the tabs and at their foot. It is there while the tab on show is
/// at its first page: a page that was opened from it has the way back.
struct OwnTabBar: View {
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

struct RoomForTabBar: ViewModifier {
    let room: TabBarRoom?

    @ViewBuilder func body(content: Content) -> some View {
        if let room { content.safeAreaPadding(.bottom, room.height) } else { content }
    }
}

struct SystemTabBar: ViewModifier {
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
struct MinimizedBar: ViewModifier {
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
struct SidebarAdaptableTabs: ViewModifier {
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

struct TabBottomAccessoryModifier: ViewModifier {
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
