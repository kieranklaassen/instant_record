import SwiftUI

/// A first screen whose body is a `tab_view`: the system's tab bar, with each
/// tab a navigation stack of its own over the part of the screen it holds.
/// Which tab is on show is the screen's local value of the tab view's name.
struct RootTabs: View {
    @ObservedObject var host: AppHost
    let tabs: Node

    var body: some View {
        let name = tabs.prop("name")
        let route = host.root
        TabView(selection: Binding(get: { host.local(name, on: route) }, set: { host.write($0, to: name, on: route, moving: false) })) {
            ForEach(Node.keyed(tabs.children(of: "tab"))) { keyed in
                TabStack(tab: keyed.node, host: host, shown: host.local(name, on: route) == keyed.node.prop("value"))
                    .tabItem { Label(keyed.node.text, systemImage: Icons.symbol(keyed.node.prop("image"))) }
                    .tag(keyed.node.prop("value"))
            }
        }
        .modifier(MinimizedBar())
    }

    /// The tab view a screen's body is, if it is one.
    static func of(_ screen: Node?) -> Node? {
        guard let first = screen?.children.first, first.kind == "tabs" else { return nil }
        return first
    }
}

/// One tab: what it holds, with the screens its rows open pushed over it.
/// They are on show, and kept up to date, while the tab is not.
private struct TabStack: View {
    let tab: Node
    @ObservedObject var host: AppHost
    /// The tab on show takes what a link opens, which the host pushes.
    let shown: Bool
    private final class Token {}
    @State private var token = Token()
    @State private var path: [Route] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let content = tab.keyed.first {
                    NodeView(node: content.node, route: host.root, host: host, first: true)
                }
            }
            .navigationDestination(for: Route.self) { PlaceView(route: $0, host: host, site: host.site, views: host.views).modifier(ZoomArrival(route: $0)) }
        }
        .modifier(ZoomStack())
        .environment(\.opens, Opens(push: { path.append($0) }, sheet: { host.sheet = $0 }))
        .onChange(of: path) { _, now in host.visited(now, in: ObjectIdentifier(token)) }
        .onChange(of: host.path, initial: true) { _, now in
            guard shown, !now.isEmpty else { return }
            path = now
            host.path = []
        }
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
