import SwiftUI

/// A hybrid app's whole interface: pages Rails serves, with the tabs, bars,
/// buttons and menus they ask for drawn natively.
///
///     HybridView(host: HybridHost(server: server) { UIApplication.shared.open($0) })
public struct HybridView: View {
    @ObservedObject private var host: HybridHost
    @Environment(\.scenePhase) private var phase
    private let theme: Theme
    /// What the page last on show asked for. It stands for a tab whose page
    /// is still loading, so that the tab bar stays through the wait.
    @State private var latest: PageSignals?

    public init(host: HybridHost, theme: Theme = .system) {
        self.host = host
        self.theme = theme
    }

    public var body: some View {
        TabView(selection: $host.selected) {
            ForEach(host.shown) { shown in
                content(shown)
                    .tabItem { Label(shown.tab.title, systemImage: shown.tab.icon) }
                    .badge(latest?.badge(for: shown.tab).map { Text(verbatim: $0) })
                    .tag(shown.id)
            }
        }
        .modifier(Roomy())
        #if DEBUG
        .developmentTrouble(host.app)
        #endif
        .tint(tint)
        .environment(\.theme, theme)
        #if DEBUG
        .preference(key: HybridLatestSignalsKey.self, value: latest)
        #endif
        .onOpenURL { host.open($0) }
        .onChange(of: host.selected, initial: true) { _, now in
            if let signals = host.shown.first(where: { $0.id == now })?.page?.signals {
                latest = signals
            }
        }
        .onChange(of: host.accountGeneration) { _, _ in
            latest = host.shown.first(where: { $0.id == host.selected })?.page?.signals
        }
        .onChange(of: phase, initial: true) { _, now in
            if now == .active { host.front() }
            // Also where no Ruby tab has been on show: a page may open a screen.
            host.app?.front(now == .active)
        }
    }

    @ViewBuilder private func content(_ shown: HybridHost.Shown) -> some View {
        switch shown.kind {
        case .screen(let app): AppView(host: app, theme: theme, links: false)
        case .view(let tab):
            ViewStack(tab: tab, host: host.app, site: host.site, views: host.views, theme: theme)
        case .page(let page):
            PageStack(page: page, host: host.app, site: host.site, views: host.views, theme: theme,
                      tabs: host.shown.count, latest: latest) { signals in
                if let signals, shown.id == host.selected { latest = signals }
            }
        }
    }

    private var tint: Color {
        guard let tint = host.config.tint else { return theme.tint }
        return Color(Theme.Shade(light: tint.light, dark: tint.dark))
    }
}

/// Translates `PageStack` and `ViewStack` path/sheet transitions into atomic
/// `AppHost.visited` updates so in-place top or sheet replacement fires `open`
/// while normal push avoids double-opening and pop/dismiss stays silent.
private enum HybridStackVisited {
    @MainActor
    static func pathChanged(
        from oldPath: [Route],
        to newPath: [Route],
        sheet: Route?,
        in stack: ObjectIdentifier,
        on host: AppHost?
    ) {
        let routes = newPath + (sheet.map { [$0] } ?? [])
        if newPath.count == oldPath.count + 1, Array(newPath.dropLast()) == oldPath {
            if sheet == nil {
                host?.visited(routes, in: stack)
            } else {
                let opened = newPath.last.flatMap { $0.isScreen ? $0 : nil }
                host?.visited(routes, in: stack, openingRoute: opened)
            }
        } else if !newPath.isEmpty,
                  newPath.count == oldPath.count,
                  Array(newPath.dropLast()) == Array(oldPath.dropLast()),
                  let replacement = newPath.last,
                  replacement != oldPath.last {
            host?.visited(routes, in: stack, openingRoute: replacement.isScreen ? replacement : nil)
        } else {
            host?.visited(routes, in: stack, opening: false)
        }
    }

    @MainActor
    static func sheetChanged(
        from oldSheet: Route?,
        to newSheet: Route?,
        path: [Route],
        in stack: ObjectIdentifier,
        on host: AppHost?
    ) {
        let routes = path + (newSheet.map { [$0] } ?? [])
        let opened = newSheet != oldSheet ? newSheet.flatMap { $0.isScreen ? $0 : nil } : nil
        host?.visited(routes, in: stack, openingRoute: opened)
    }
}

/// A SwiftUI view tab, with the native places it opens pushed or presented over it.
private struct ViewStack: View {
    @ObservedObject var tab: ViewTab
    let host: AppHost?
    let site: HybridSite
    let views: Screens
    let theme: Theme
    @StateObject private var sheetHolder = ModalRouteState()

    private var opens: Opens {
        let tab = self.tab
        return Opens(
            push: { [weak tab] in tab?.path.append($0) },
            sheet: { [weak tab] in
                guard let tab, tab.sheet != $0 else { return }
                tab.sheet = $0
            },
            replace: { [weak tab] target in
                guard let tab, !tab.path.isEmpty, tab.path[tab.path.count - 1] != target else { return }
                tab.path[tab.path.count - 1] = target
                Opens.tellReplaced()
            },
            canReplace: { [weak tab] in !(tab?.path.isEmpty ?? true) }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if let host, tab.path.contains(where: \.isScreen) { AppBanners(host: host, theme: theme) }
            NavigationStack(path: $tab.path) {
                PlaceView(route: .view(tab.name), host: host, site: site, views: views, pushed: false)
                    .navigationDestination(for: Route.self) {
                        PlaceView(route: $0, host: host, site: site, views: views)
                            .modifier(ZoomArrival(route: $0))
                            .environment(\.opens, opens)
                    }
            }
            .modifier(ZoomStack())
        }
        .sheet(isPresented: Binding(get: { tab.sheet != nil }, set: {
            if !$0 {
                sheetHolder.dismissOver(on: host)
                tab.sheet = nil
            }
        })) {
            if let route = tab.sheet {
                SheetView(route: route, host: host, site: site, views: views, theme: theme)
                    .id(sheetHolder.overSession)
                    .environment(\.modalParentState, sheetHolder)
            }
        }
        .environment(\.opens, opens)
        .onChange(of: tab.path) { old, now in
            HybridStackVisited.pathChanged(from: old, to: now, sheet: tab.sheet, in: ObjectIdentifier(tab), on: host)
        }
        .onChange(of: tab.sheet) { old, now in
            if now == nil { sheetHolder.dismissOver(on: host) }
            HybridStackVisited.sheetChanged(from: old, to: now, path: tab.path, in: ObjectIdentifier(tab), on: host)
        }
    }
}

#if DEBUG
struct HybridLatestSignalsKey: PreferenceKey {
    static let defaultValue: PageSignals? = nil
    static func reduce(value: inout PageSignals?, nextValue: () -> PageSignals?) {
        if let next = nextValue() { value = next }
    }
}
#endif

/// A tab's page, with the native places it opens pushed over it.
private struct PageStack: View {
    @ObservedObject var page: HybridTab
    let host: AppHost?
    let site: HybridSite
    let views: Screens
    let theme: Theme
    let tabs: Int
    let latest: PageSignals?
    let changed: (PageSignals?) -> Void
    @StateObject private var sheetHolder = ModalRouteState()

    private var bar: Bool { tabBarShows(tabs: tabs, screen: !page.path.isEmpty, signals: page.signals ?? latest) }

    private var opens: Opens {
        let page = self.page
        return Opens(
            push: { [weak page] in page?.path.append($0) },
            sheet: { [weak page] in
                guard let page, page.sheet != $0 else { return }
                page.sheet = $0
            },
            replace: { [weak page] target in
                guard let page, !page.path.isEmpty, page.path[page.path.count - 1] != target else { return }
                page.path[page.path.count - 1] = target
                Opens.tellReplaced()
            },
            canReplace: { [weak page] in !(page?.path.isEmpty ?? true) }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if let host, page.path.contains(where: \.isScreen) { AppBanners(host: host, theme: theme) }
            NavigationStack(path: $page.path) {
                HybridPage(page: page)
                    .navigationDestination(for: Route.self) {
                        PlaceView(route: $0, host: host, site: site, views: views)
                            .modifier(ZoomArrival(route: $0))
                            .environment(\.opens, opens)
                    }
            }
            .modifier(ZoomStack())
        }
        .modifier(Bars(tabs: bar))
        .modifier(PageSheet(page: page, host: host, site: site, views: views, theme: theme, sheetHolder: sheetHolder))
        .environment(\.opens, opens)
        .onAppear { changed(page.signals) }
        .onChange(of: page.signals) { _, now in changed(now) }
        .onChange(of: page.path) { old, now in
            HybridStackVisited.pathChanged(from: old, to: now, sheet: page.sheet, in: ObjectIdentifier(page), on: host)
        }
        .onChange(of: page.sheet) { old, now in
            if now == nil { sheetHolder.dismissOver(on: host) }
            HybridStackVisited.sheetChanged(from: old, to: now, path: page.path, in: ObjectIdentifier(page), on: host)
        }
    }
}

private struct PageSheet: ViewModifier {
    @ObservedObject var page: HybridTab
    let host: AppHost?
    let site: HybridSite
    let views: Screens
    let theme: Theme
    let sheetHolder: ModalRouteState

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { page.sheet != nil }, set: {
            if !$0 {
                sheetHolder.dismissOver(on: host)
                page.sheet = nil
            }
        })) {
            if let route = page.sheet {
                SheetView(route: route, host: host, site: site, views: views, theme: theme)
                    .id(sheetHolder.overSession)
                    .environment(\.modalParentState, sheetHolder)
            }
        }
    }
}
