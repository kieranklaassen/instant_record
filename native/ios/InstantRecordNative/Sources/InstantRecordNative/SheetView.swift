import SwiftUI

/// A place brought up as a sheet, in a stack of its own, so that what it
/// links to opens over it. A screen that is a single Swift view is shown as
/// it is: such a view brings its own bar, and a stack inside a stack is not
/// allowed.
struct SheetView: View {
    let initialRoute: Route
    let host: AppHost?
    let site: HybridSite?
    let views: Screens
    let theme: Theme
    let close: String?
    let onClose: (@MainActor () -> Void)?
    let opensRoot: Bool

    init(
        route: Route,
        host: AppHost?,
        site: HybridSite?,
        views: Screens,
        theme: Theme,
        close: String? = nil,
        onClose: (@MainActor () -> Void)? = nil,
        opensRoot: Bool = false
    ) {
        self.initialRoute = route
        self.host = host
        self.site = site
        self.views = views
        self.theme = theme
        self.close = FullScreenCoverView.closeLabel(close)
        self.onClose = onClose
        self.opensRoot = opensRoot
    }

    private var resolvedClose: String? {
        onClose == nil ? nil : close
    }

    nonisolated static func isBareScreen(_ screen: Node?) -> Bool {
        guard let screen else { return false }
        if SplitNavigation.isRoot(screen) { return true }
        let holder = screen.children.first { $0.kind == "navigation" } ?? screen
        return !holder.children.isEmpty && holder.children.allSatisfy { $0.kind == "swift" }
    }

    nonisolated static func closePlacement(for route: Route, screen: Node?, close: String?) -> CoverClosePlacement {
        guard let label = FullScreenCoverView.closeLabel(close) else { return .none }
        if route.viewName != nil { return .overlay(label) }
        if route.isScreen {
            guard let screen else { return .overlay(label) }
            return isBareScreen(screen) ? .overlay(label) : .toolbar(label)
        }
        return .toolbar(label)
    }

    var body: some View {
        ModalPresentation(root: initialRoute, opensRoot: opensRoot, host: host, site: site, views: views, theme: theme) { state, path in
            let current = state.root ?? initialRoute
            ModalRootContent(
                route: current,
                path: path,
                host: host,
                site: site,
                views: views,
                close: resolvedClose,
                onClose: onClose
            )
            .modifier(SheetDetents(route: current, host: host))
        }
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

    @MainActor
    final class DetentCache: ObservableObject {
        private var cached: (route: Route, screen: Node, detents: Set<PresentationDetent>)?

        func resolve(route: Route, screen: Node?) -> Set<PresentationDetent> {
            guard let screen else { return [] }
            if let cached, cached.route == route, cached.screen == screen {
                return cached.detents
            }
            return SheetView.detents(for: screen)
        }

        @discardableResult
        func update(route: Route, screen: Node?) -> Bool {
            let previous = cached?.detents ?? []
            guard let screen else {
                cached = nil
                guard !previous.isEmpty else { return false }
                objectWillChange.send()
                return true
            }
            if let cached, cached.route == route, cached.screen == screen {
                return false
            }
            let next = SheetView.detents(for: screen)
            cached = (route, screen, next)
            guard previous != next else { return false }
            objectWillChange.send()
            return true
        }
    }
}

/// Shared modal root renderer for `SheetView`, `CoverRouteHost`, and replaced
/// `InlineCoverHost` roots.
struct ModalRootContent: View {
    let route: Route
    @Binding var path: [Route]
    let host: AppHost?
    let site: HybridSite?
    let views: Screens
    let close: String?
    let onClose: (@MainActor () -> Void)?

    var body: some View {
        if route.isScreen, let host {
            RubySheet(route: route, host: host, close: close, onClose: onClose) {
                stack
            }
        } else if route.viewName != nil {
            place
                .modifier(CoverCloseOverlay(label: close, action: onClose))
        } else {
            stack
        }
    }

    private var stack: some View {
        ModalNavigationStack(
            path: $path,
            host: host,
            site: site,
            views: views,
            close: close,
            onClose: onClose
        ) {
            place
        }
    }

    private var place: some View {
        PlaceView(route: route, host: host, site: site, views: views)
            .id(route)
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
            .onAppear {
                cache.update(route: route, screen: host.screens[route])
            }
            .onChange(of: route) { _, next in
                cache.update(route: next, screen: host.screens[next])
            }
            .onChange(of: ObjectIdentifier(host)) { _, _ in
                cache.update(route: route, screen: host.screens[route])
            }
            .onReceive(host.$screens) { screens in
                cache.update(route: route, screen: screens[route])
            }
    }
}

/// A Ruby screen's sheet, which waits for Ruby to say which kind it is: that
/// must not change under a view that holds what was typed.
private struct RubySheet<Stack: View>: View {
    let route: Route
    @ObservedObject var host: AppHost
    let close: String?
    let onClose: (@MainActor () -> Void)?
    @ViewBuilder let stack: () -> Stack

    var body: some View {
        if host.screens[route] == nil {
            Color.clear
                .modifier(CoverCloseOverlay(label: close, action: onClose))
        } else if SheetView.isBareScreen(host.screens[route]) {
            ScreenView(route: route, host: host, first: false)
                .id(route)
                .modifier(CoverCloseOverlay(label: close, action: onClose))
        } else {
            stack()
        }
    }
}
