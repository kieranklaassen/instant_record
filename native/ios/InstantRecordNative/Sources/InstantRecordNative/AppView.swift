import SwiftUI

/// The whole app: the first screen in a navigation stack, with every screen a
/// row links to pushed over it. Over it, one line says what went wrong, or
/// that the app is offline, or how many changes are waiting to be sent.
public struct AppView: View {
    @ObservedObject private var host: AppHost
    @Environment(\.scenePhase) private var phase
    private let waiting: String
    private let theme: Theme
    private let links: Bool

    /// `waiting` is what the first screen says while a database that has
    /// never synced is being filled, such as "Getting your mail". `theme`
    /// is how the app looks: the system's own look unless it is given one.
    public init(host: AppHost, waiting: String = "Loading", theme: Theme = .system) {
        self.host = host
        self.waiting = waiting
        self.theme = theme
        links = true
        theme.styleBars()
    }

    /// `links` is false where a HybridView opens them.
    init(host: AppHost, theme: Theme, links: Bool) {
        self.host = host
        waiting = "Loading"
        self.theme = theme
        self.links = links
        theme.styleBars()
    }

    public var body: some View {
        // The status line sits over the navigation bar, not on it: as an
        // inset of the stack it was drawn across the bar's buttons.
        VStack(spacing: 0) {
            AppBanners(host: host, theme: theme)
            if let tabs = RootTabs.of(host.screens[host.root]) {
                RootTabs(host: host, tabs: tabs).id(host.root)
            } else if SplitNavigation.isRoot(host.screens[host.root]) {
                ScreenView(route: host.root, host: host, first: true, waiting: waiting)
                    .id(host.root)
                    .environment(\.splitNavigationConsumesHostPath, true)
            } else {
                NavigationStack(path: $host.path) {
                    // A first screen put in another's place starts afresh.
                    ScreenView(route: host.root, host: host, first: true, waiting: waiting)
                        .id(host.root)
                        .navigationDestination(for: Route.self) { PlaceView(route: $0, host: host, site: host.site, views: host.views).modifier(ZoomArrival(route: $0)) }
                }
                .modifier(ZoomStack())
            }
        }
        .background { theme.page?.ignoresSafeArea() }
        #if DEBUG
        .developmentTrouble(links ? host : nil)
        #endif
        .sheet(isPresented: Binding(get: { host.sheet != nil }, set: { if !$0 { host.sheet = nil } })) {
            if let route = host.sheet { SheetView(route: route, host: host, site: host.site, views: host.views, theme: theme) }
        }
        .tint(theme.tint)
        .modifier(BodyFace(theme: theme))
        .environment(\.theme, theme)
        .environment(\.opens, Opens(
            push: { host.path.append($0) },
            sheet: { host.sheet = $0 },
            replace: { target in
                if !host.path.isEmpty, host.path[host.path.count - 1] != target {
                    host.path[host.path.count - 1] = target
                }
            },
            canReplace: { !host.path.isEmpty }
        ))
        .onChange(of: phase, initial: true) { _, now in host.front(now == .active) }
        .onOpenURL { if links { host.open($0) } }
        .onChange(of: host.status.message) { _, now in
            if let now { AccessibilityNotification.Announcement(now).post() }
        }
    }
}

/// The theme's interface face, for what sets no style of its own: a button's
/// label, a row, a menu. The system's when the theme names none.
struct BodyFace: ViewModifier {
    let theme: Theme

    func body(content: Content) -> some View {
        if let font = theme.font(.body) { content.font(font) } else { content }
    }
}

/// What the app has to say over whatever is on show: what went wrong, that
/// it is offline, what waits, and the writes that need a look.
struct AppBanners: View {
    @ObservedObject var host: AppHost
    let theme: Theme
    @State private var showingNotices = false

    var body: some View {
        VStack(spacing: 0) {
            banner
            noticesBanner
        }
        .sheet(isPresented: $showingNotices) { SyncNoticesSheet(host: host, theme: theme) }
    }

    @ViewBuilder private var banner: some View {
        if let message = host.status.message {
            let failed = !host.status.error.isEmpty || !host.status.syncError.isEmpty
            HStack(alignment: .firstTextBaseline) {
                Label(message, systemImage: failed ? "exclamationmark.triangle" : host.status.offline ? "wifi.slash" : "arrow.triangle.2.circlepath")
                    .font(.footnote)
                    .fontDesign(theme.ui)
                    .foregroundStyle(theme.ink)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("sync-status")
                Spacer()
                if failed { Button("Dismiss") { host.dismissError() }.font(.footnote).fontDesign(theme.ui) }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background((failed ? AnyShapeStyle(.yellow.opacity(0.25)) : theme.fill.map(AnyShapeStyle.init) ?? AnyShapeStyle(.bar)), ignoresSafeAreaEdges: .top)
            .background { theme.page?.ignoresSafeArea(edges: .top) }
        }
    }

    @ViewBuilder private var noticesBanner: some View {
        if !host.notices.isEmpty {
            let count = host.notices.count
            let summary = count == 1
                ? (host.notices[0].isConflict ? "1 sync conflict needs review" : "1 rejected change needs review")
                : "\(count) sync notices need review"
            HStack(alignment: .firstTextBaseline) {
                Label(summary, systemImage: "exclamationmark.bubble")
                    .font(.footnote)
                    .fontDesign(theme.ui)
                    .foregroundStyle(theme.ink)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("sync-notices-banner")
                Spacer()
                Button("Review") { showingNotices = true }
                    .font(.footnote.weight(.medium))
                    .fontDesign(theme.ui)
                    .accessibilityIdentifier("sync-notices-review")
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.18), ignoresSafeAreaEdges: host.status.message == nil ? .top : [])
        }
    }
}
