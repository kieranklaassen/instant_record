import SwiftUI

/// The whole app: the first screen in a navigation stack, with every screen a
/// row links to pushed over it. Over it, one line says what went wrong, or
/// that the app is offline, or how many changes are waiting to be sent.
public struct AppView: View {
    @ObservedObject private var host: AppHost
    @Environment(\.scenePhase) private var phase
    @StateObject private var sheetHolder = ModalRouteState()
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
        // What the app has to say stands in each page, under its bar
        // (StatusLines). Columns are beside each other, and have it over them.
        ZStack {
            if let tabs = RootTabs.of(host.screens[host.root]) {
                RootTabs(host: host, tabs: tabs).id(host.root)
            } else if SplitNavigation.isRoot(host.screens[host.root]) {
                VStack(spacing: 0) {
                    AppBanners(host: host, theme: theme)
                    ScreenView(route: host.root, host: host, first: true, waiting: waiting)
                        .id(host.root)
                        .environment(\.splitNavigationConsumesHostPath, true)
                }
            } else {
                NavigationStack(path: $host.path) {
                    // A first screen put in another's place starts afresh.
                    ScreenView(route: host.root, host: host, first: true, waiting: waiting)
                        .id(host.root)
                        .modifier(StatusLines(host: host))
                        .navigationDestination(for: Route.self) { PlaceView(route: $0, host: host, site: host.site, views: host.views).modifier(StatusLines(host: host, route: $0)).modifier(ZoomArrival(route: $0)) }
                }
                .modifier(ZoomStack())
            }
        }
        .background { theme.page?.ignoresSafeArea() }
        #if DEBUG
        .developmentTrouble(links ? host : nil)
        #endif
        .sheet(isPresented: Binding(get: { host.sheet != nil }, set: {
            if !$0 {
                sheetHolder.dismissOver(on: host)
                host.sheet = nil
            }
        })) {
            if let route = host.sheet {
                SheetView(route: route, host: host, site: host.site, views: host.views, theme: theme)
                    .id(sheetHolder.overSession)
                    .environment(\.modalParentState, sheetHolder)
            }
        }
        .onChange(of: host.sheet) { _, now in
            if now == nil { sheetHolder.dismissOver(on: host) }
        }
        .tint(theme.tint)
        .modifier(BodyFace(theme: theme))
        .environment(\.theme, theme)
        .environment(\.opens, {
            let host = self.host
            return Opens(
                push: { [weak host] in host?.path.append($0) },
                sheet: { [weak host] in host?.sheet = $0 },
                replace: { [weak host] target in
                    guard let host, !host.path.isEmpty, host.path[host.path.count - 1] != target else { return }
                    host.path[host.path.count - 1] = target
                    Opens.tellReplaced()
                },
                canReplace: { [weak host] in !(host?.path.isEmpty ?? true) }
            )
        }())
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
    /// In a page, which scrolls behind it, and not over the whole app.
    var inPage = false
    @State private var showingNotices = false

    private var edges: Edge.Set { inPage ? [] : .top }
    private var ground: AnyShapeStyle? { theme.page.map(AnyShapeStyle.init) ?? (inPage ? AnyShapeStyle(.background) : nil) }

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
            .background((failed ? AnyShapeStyle(.yellow.opacity(0.25)) : theme.fill.map(AnyShapeStyle.init) ?? AnyShapeStyle(.bar)), ignoresSafeAreaEdges: edges)
            .background { if let ground { Rectangle().fill(ground).ignoresSafeArea(edges: edges) } }
            .transition(.move(edge: .top))
        }
    }

    @ViewBuilder private var noticesBanner: some View {
        if !host.notices.isEmpty {
            let count = host.notices.count
            let summary = count == 1
                ? (host.notices[0].isConflict ? String(localized: "1 sync conflict needs review") : String(localized: "1 rejected change needs review"))
                : String(localized: "\(count) sync notices need review")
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
            .background(Color.orange.opacity(0.18), ignoresSafeAreaEdges: host.status.message == nil ? edges : [])
            .background { if inPage, let ground { Rectangle().fill(ground) } }
            .transition(.move(edge: .top))
        }
    }
}

/// The banners at the top of a page in a navigation stack, under its bar.
///
/// Not over the stack: a stack that does not reach the top of its window lays
/// itself out for ever on the way back from a page with large text, between the
/// scroll view's insets and the bar's (iOS 27.2). And not as an inset of the
/// stack, which draws them across the bar's buttons.
struct StatusLines: ViewModifier {
    @ObservedObject var host: AppHost
    var route: Route?
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        // The page makes room and takes it back, it does not jump. Only as a
        // line comes or goes: other words in the same line move nothing.
        page(content).animation(reduced ? nil : .smooth(duration: 0.35), value: [host.status.message == nil, host.notices.isEmpty])
    }

    @ViewBuilder private func page(_ content: Content) -> some View {
        // A line slides out from under the bar, with the page at its lower edge.
        // With no line the room is as wide as the page already, so that it only
        // grows downward.
        let lines = AppBanners(host: host, theme: theme, inPage: true).frame(maxWidth: .infinity, alignment: .topLeading).clipped()
        // A web page knows nothing of the inset.
        if route?.pagePath != nil {
            VStack(spacing: 0) { lines; content }
        } else {
            content.safeAreaInset(edge: .top, spacing: 0) { lines }
        }
    }
}
