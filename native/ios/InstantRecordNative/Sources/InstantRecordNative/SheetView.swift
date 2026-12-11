import SwiftUI

/// A place brought up as a sheet, in a stack of its own, so that what it
/// links to opens over it. A screen that is a single Swift view is shown as
/// it is: such a view brings its own bar, and a stack inside a stack is not
/// allowed.
struct SheetView: View {
    let host: AppHost?
    let site: HybridSite?
    let views: Screens
    let theme: Theme
    private final class Token: ObservableObject {}
    @StateObject private var token = Token()
    @State private var route: Route
    @State private var path: [Route] = []
    @State private var over: Route?

    init(route: Route, host: AppHost?, site: HybridSite?, views: Screens, theme: Theme) {
        _route = State(initialValue: route)
        self.host = host
        self.site = site
        self.views = views
        self.theme = theme
    }

    var body: some View {
        Group {
            if route.isScreen, let host {
                RubySheet(route: route, host: host) { stack }
            } else if route.viewName != nil {
                place(route)
            } else {
                stack
            }
        }
        .tint(theme.tint)
        .environment(\.theme, theme)
        .environment(\.opens, Opens(push: { path.append($0) }, sheet: { over = $0 }, replace: { if path.isEmpty { route = $0 } else { path[path.count - 1] = $0 } }))
        #if DEBUG
        .developmentTrouble(host)
        #endif
        .modifier(SheetDetents(route: route, host: host))
        .presentationBackground(theme.page.map(AnyShapeStyle.init) ?? AnyShapeStyle(.background))
        .sheet(isPresented: Binding(get: { over != nil }, set: { if !$0 { over = nil } })) {
            // Erased, because the view is inside itself.
            if let over { AnyView(SheetView(route: over, host: host, site: site, views: views, theme: theme)) }
        }
        .onAppear { host?.visited(routes, in: ObjectIdentifier(token), opening: false) }
        .onChange(of: routes) { _, now in host?.visited(now, in: ObjectIdentifier(token)) }
        .onDisappear { host?.visited([], in: ObjectIdentifier(token)) }
    }

    nonisolated static func detents(for screen: Node?) -> Set<PresentationDetent> {
        guard let screen else { return [] }
        var queue = [screen]
        var index = 0
        while index < queue.count {
            let current = queue[index]
            index += 1
            if let with = current.props["with"], with.contains("detents") {
                for style in Modified.parse(with).reversed() where style.name == "detents" {
                    let parsed = Modified.detents(style.value)
                    if !parsed.isEmpty { return parsed }
                }
            }
            queue.append(contentsOf: current.children)
        }
        return []
    }

    final class DetentCache: ObservableObject {
        private var cached: (route: Route, screen: Node, detents: Set<PresentationDetent>)?

        func resolve(route: Route, screen: Node?) -> Set<PresentationDetent> {
            if let screen {
                if let cached, cached.route == route, cached.screen == screen {
                    return cached.detents
                }
                let parsed = SheetView.detents(for: screen)
                cached = (route, screen, parsed)
                return parsed
            }
            if cached?.route != route {
                cached = nil
                return []
            }
            return cached?.detents ?? []
        }

        @discardableResult
        func update(route: Route, screen: Node) -> Bool {
            let previous = cached.flatMap { $0.route == route ? $0.detents : nil } ?? []
            let next = resolve(route: route, screen: screen)
            guard previous != next else { return false }
            objectWillChange.send()
            return true
        }
    }

    private var routes: [Route] {
        [route] + path + (over.map { [$0] } ?? [])
    }

    private var stack: some View {
        NavigationStack(path: $path) { place(route).navigationDestination(for: Route.self) { place($0).modifier(ZoomArrival(route: $0)) } }
            .modifier(ZoomStack())
    }

    private func place(_ route: Route) -> some View {
        PlaceView(route: route, host: host, site: site, views: views)
    }
}

#if DEBUG
struct AppliedSheetDetentsKey: PreferenceKey {
    static let defaultValue: Set<PresentationDetent> = []
    static func reduce(value: inout Set<PresentationDetent>, nextValue: () -> Set<PresentationDetent>) {
        let next = nextValue()
        if !next.isEmpty { value = next }
    }
}
#endif

private extension View {
    @ViewBuilder func reportAppliedSheetDetents(_ detents: Set<PresentationDetent>) -> some View {
        #if DEBUG
        preference(key: AppliedSheetDetentsKey.self, value: detents)
        #else
        self
        #endif
    }
}

struct SheetDetents: ViewModifier {
    let route: Route
    let host: AppHost?

    @ViewBuilder func body(content: Content) -> some View {
        if route.isScreen, let host {
            ObservedSheetDetents(route: route, host: host, content: content)
        } else {
            content
        }
    }
}

private struct ObservedSheetDetents<Content: View>: View {
    let route: Route
    let host: AppHost
    let content: Content
    @StateObject private var cache = SheetView.DetentCache()

    var body: some View {
        let current = cache.resolve(route: route, screen: host.screens[route])
        content
            .background {
                if !current.isEmpty {
                    Color.clear
                        .presentationDetents(current)
                        .reportAppliedSheetDetents(current)
                }
            }
            .onReceive(host.$screens) { screens in
                guard let screen = screens[route] else { return }
                cache.update(route: route, screen: screen)
            }
    }
}

/// A Ruby screen's sheet, which waits for Ruby to say which kind it is: that
/// must not change under a view that holds what was typed.
private struct RubySheet<Stack: View>: View {
    let route: Route
    @ObservedObject var host: AppHost
    @ViewBuilder let stack: () -> Stack

    var body: some View {
        if host.screens[route] == nil {
            Color.clear
        } else if bare {
            ScreenView(route: route, host: host, first: false)
        } else {
            stack()
        }
    }

    private var bare: Bool {
        guard let screen = host.screens[route] else { return false }
        let holder = screen.children.first { $0.kind == "navigation" } ?? screen
        return !holder.children.isEmpty && holder.children.allSatisfy { $0.kind == "swift" }
    }
}
