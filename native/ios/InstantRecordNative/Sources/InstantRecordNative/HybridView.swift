import SwiftUI
import WebKit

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
        Opens(
            push: { tab.path.append($0) },
            sheet: { if tab.sheet != $0 { tab.sheet = $0 } },
            replace: { if !tab.path.isEmpty, tab.path[tab.path.count - 1] != $0 { tab.path[tab.path.count - 1] = $0 } },
            canReplace: { !tab.path.isEmpty }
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
        .sheet(isPresented: Binding(get: { tab.sheet != nil }, set: { if !$0 { tab.sheet = nil } })) {
            if let route = tab.sheet {
                SheetView(route: route, host: host, site: site, views: views, theme: theme)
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
        Opens(
            push: { page.path.append($0) },
            sheet: { if page.sheet != $0 { page.sheet = $0 } },
            replace: { if !page.path.isEmpty, page.path[page.path.count - 1] != $0 { page.path[page.path.count - 1] = $0 } },
            canReplace: { !page.path.isEmpty }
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
        content.sheet(isPresented: Binding(get: { page.sheet != nil }, set: { if !$0 { page.sheet = nil } })) {
            if let route = page.sheet {
                SheetView(route: route, host: host, site: site, views: views, theme: theme)
                    .environment(\.modalParentState, sheetHolder)
            }
        }
    }
}

/// A page that a native stack, a sheet or a Ruby screen holds. What it opens
/// goes where its holder's links go.
struct PagePlace: View {
    @StateObject private var page: HybridTab
    private let pushed: Bool
    @Environment(\.opens) private var opens
    @Environment(\.embedded) private var embedded

    init(site: HybridSite, path: String, pushed: Bool = true) {
        _page = StateObject(wrappedValue: {
            let tab = HybridTab(site: site, path: path)
            tab.forwardsReplace = true
            return tab
        }())
        self.pushed = pushed
    }

    init(page: @autoclosure @escaping () -> HybridTab, pushed: Bool = true) {
        _page = StateObject(wrappedValue: {
            let tab = page()
            tab.forwardsReplace = true
            return tab
        }())
        self.pushed = pushed
    }

    var body: some View {
        content
            .onAppear {
                consumePendingReplace()
            }
            .onChange(of: page.pendingReplace) { _, _ in
                consumePendingReplace()
            }
            .onChange(of: page.path) { _, now in
                guard !now.isEmpty else { return }
                page.path = []
                for route in now { opens.push?(route) }
            }
            .onChange(of: page.sheet) { _, now in
                if let route = now { page.sheet = nil; opens.sheet?(route) }
            }
    }

    private func consumePendingReplace() {
        guard let next = page.pendingReplace else { return }
        page.pendingReplace = nil
        if let replace = opens.replace, opens.canReplace?() ?? true {
            replace(next.route)
        } else {
            opens.push?(next.route)
        }
    }

    @ViewBuilder private var content: some View {
        if embedded {
            HybridPage(page: page, bar: .none)
        } else if pushed {
            HybridPage(page: page, bar: .always)
        } else {
            NavigationStack { HybridPage(page: page, bar: .always) }
        }
    }
}

/// One page under its native bar.
private struct HybridPage: View {
    enum Bar { case asked, always, none }
    @ObservedObject var page: HybridTab
    /// `asked`: a bar when the page asks for one. `always`: also without,
    /// for the way back. `none`: the holder's.
    var bar = Bar.asked
    @Environment(\.theme) private var theme

    private var navbar: PageSignals.Navbar? { page.failure == nil ? page.signals?.navbar : nil }

    var body: some View {
        Group {
            if bar == .none {
                content
            } else {
                content
                    .navigationTitle(navbar?.title ?? page.web.title ?? "")
                    .navigationBarBackButtonHidden(page.canGoBack)
                    .toolbar { if let navbar { items(navbar) } else if bar == .always { back } }
                    .modifier(Bars(navigation: navbar != nil || bar == .always))
                    .modifier(TitleMenu(items: navbar?.buttons.first(where: \.inTitle)?.items ?? [], page: page))
            }
        }
        .overlay(alignment: .bottomTrailing) { fab }
        .overlay(alignment: .top) { toast }
        .sheet(isPresented: Binding(get: { page.sharing != nil }, set: { if !$0 { page.sharing = nil } })) {
            if let url = page.sharing { ShareSheet(url: url).presentationDetents([.medium, .large]) }
        }
        .onAppear { page.load() }
    }

    private var content: some View {
        ZStack {
            WebPage(page: page, pulls: bar != .none && page.signals?.navbar?.pullToRefresh ?? true)
                .ignoresSafeArea(edges: bar == .none ? [] : .all)
            if let failure = page.failure { failed(failure) }
        }
    }

    @ViewBuilder private var fab: some View {
        if page.failure == nil, let fab = page.signals?.fab {
            Button { page.tap(fab) } label: {
                Group {
                    if fab.title.isEmpty { Image(systemName: fab.icon) } else { Label(fab.title, systemImage: fab.icon) }
                }
                .font(.title3.weight(.semibold))
                .padding(16)
            }
            .foregroundStyle(.white)
            .background(fab.color.flatMap(HybridConfig.hex).map { Color(Theme.Shade(light: $0, dark: $0)) } ?? theme.tint, in: Capsule())
            .shadow(radius: 6, y: 2)
            .padding(16)
            .accessibilityIdentifier("hybrid-fab")
        }
    }

    @ToolbarContentBuilder private var back: some ToolbarContent {
        ToolbarItem(placement: .start) {
            if page.canGoBack { Button { page.back() } label: { Label("Back", systemImage: "chevron.backward") } }
        }
    }

    private func failed(_ why: String) -> some View {
        ContentUnavailableView {
            Label("This page could not be loaded", systemImage: "wifi.slash")
        } description: {
            Text(why)
        } actions: {
            Button("Retry") { page.retry() }.accessibilityIdentifier("hybrid-retry")
        }
        .background(.background)
    }

    @ViewBuilder private var toast: some View {
        if let toast = page.toast {
            Label(toast.message, systemImage: toast.icon ?? "checkmark.circle.fill")
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityIdentifier("hybrid-toast")
                .task(id: toast) {
                    AccessibilityNotification.Announcement(toast.message).post()
                    try? await Task.sleep(for: .seconds(3))
                    if !Task.isCancelled { withAnimation { page.dismissToast() } }
                }
        }
    }

    @ToolbarContentBuilder private func items(_ navbar: PageSignals.Navbar) -> some ToolbarContent {
        back
        ToolbarItemGroup(placement: .start) { buttons(navbar.buttons.filter(\.leading)) }
        if !navbar.segments.isEmpty {
            ToolbarItem(placement: .principal) {
                Picker(navbar.title, selection: segment(navbar.segments)) {
                    ForEach(Array(navbar.segments.enumerated()), id: \.offset) { Text($1.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            buttons(navbar.buttons.filter { !$0.leading && !$0.inTitle })
            if let submit = navbar.submit {
                Button(submit.title.isEmpty ? "Save" : submit.title) { page.tap(submit) }.fontWeight(.semibold)
            }
        }
    }

    private func segment(_ segments: [PageSignals.Item]) -> Binding<Int> {
        Binding(get: { segments.firstIndex(where: \.selected) ?? 0 }, set: {
            guard segments.indices.contains($0) else { return }
            page.tap(segments[$0], replace: true)
        })
    }

    private func buttons(_ items: [PageSignals.Item]) -> some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            if item.share {
                ShareLink(item: page.shared(item)) { ItemLabel(item: item) }
            } else if item.items.isEmpty {
                Button { page.tap(item) } label: { ItemLabel(item: item) }
                    .fontWeight(item.selected ? .bold : nil)
            } else {
                Menu { Choices(items: item.items, page: page) } label: { ItemLabel(item: item) }
            }
        }
    }

}

/// A menu's lines.
private struct Choices: View {
    let items: [PageSignals.Item]
    let page: HybridTab

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            if item.share {
                ShareLink(item: page.shared(item)) { ItemLabel(item: item) }
            } else if item.selected {
                Toggle(isOn: Binding(get: { true }, set: { _ in page.tap(item) })) { ItemLabel(item: item) }
            } else {
                Button(role: item.destructive ? .destructive : nil) { page.tap(item) } label: { ItemLabel(item: item) }
            }
        }
    }
}

private struct ItemLabel: View {
    let item: PageSignals.Item
    var body: some View {
        if item.icon.isEmpty { Text(item.title) } else { Label(item.title, systemImage: item.icon) }
    }
}

/// A menu on the bar's title, when the page puts one there.
private struct TitleMenu: ViewModifier {
    let items: [PageSignals.Item]
    let page: HybridTab

    func body(content: Content) -> some View {
        if items.isEmpty { content } else { content.toolbarTitleMenu { Choices(items: items, page: page) } }
    }
}

/// Which of iOS's bars show. The Mac has a toolbar and its own tabs.
private struct Bars: ViewModifier {
    var tabs: Bool?
    var navigation: Bool?

    func body(content: Content) -> some View {
        #if os(iOS)
        if let tabs {
            content.toolbar(tabs ? .visible : .hidden, for: .tabBar)
        } else {
            content.navigationBarTitleDisplayMode(.inline).toolbar(navigation == false ? .hidden : .visible, for: .navigationBar)
        }
        #else
        content
        #endif
    }
}

/// Tabs that become a sidebar where there is room for one, on iPad.
private struct Roomy: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) { content.tabViewStyle(.sidebarAdaptable) } else { content }
    }
}

private extension ToolbarItemPlacement {
    #if os(iOS)
    static var start: ToolbarItemPlacement { .topBarLeading }
    #else
    static var start: ToolbarItemPlacement { .navigation }
    #endif
}

#if os(macOS)
private struct WebPage: NSViewRepresentable {
    let page: HybridTab
    let pulls: Bool
    func makeNSView(context: Context) -> WKWebView { page.web }
    func updateNSView(_ web: WKWebView, context: Context) {}
}

private struct ShareSheet: View {
    let url: URL
    var body: some View { ShareLink(item: url).padding(40) }
}
#else
/// The web view itself, with a pull that reloads it.
private struct WebPage: UIViewRepresentable {
    let page: HybridTab
    let pulls: Bool

    func makeUIView(context: Context) -> WKWebView { page.web }

    func updateUIView(_ web: WKWebView, context: Context) {
        if !pulls {
            web.scrollView.refreshControl = nil
        } else if web.scrollView.refreshControl == nil {
            let control = UIRefreshControl()
            control.addAction(UIAction { [weak page] _ in page?.reload() }, for: .valueChanged)
            web.scrollView.refreshControl = control
        }
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
