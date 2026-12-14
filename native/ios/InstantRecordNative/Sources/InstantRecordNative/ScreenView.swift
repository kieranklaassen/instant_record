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

/// One screen, drawn from the description the app last gave for it.
struct ScreenView: View {
    let route: Route
    let host: AppHost
    let first: Bool
    let waiting: String
    @ObservedObject private var watched: AppHost
    @Environment(\.theme) private var theme
    // The host forgets a screen as it begins to leave, and it is seen until
    // it has left.
    private final class Last { var at: (route: Route, node: Node)? }
    @State private var last = Last()

    init(route: Route, host: AppHost, first: Bool, waiting: String = "Loading") {
        self.route = route
        self.host = host
        self.first = first
        self.waiting = waiting
        watched = host
    }

    var body: some View {
        if host.fetchingFirst, first {
            ProgressView(waiting)
                .fontDesign(theme.ui)
                .foregroundStyle(theme.muted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { theme.page?.ignoresSafeArea() }
        } else if let screen = drawn {
            NodeView(node: screen, route: route, host: host, first: first).modifier(MotionScreen())
        } else {
            Color.clear
        }
    }

    private var drawn: Node? {
        if let now = host.screens[route] { last.at = (route, now) }
        return last.at.flatMap { $0.route == route ? $0.node : nil }
    }
}

/// Draws one node with the stock control its `kind` names. A kind this
/// renderer does not know draws nothing. The host is handed down and not read
/// from the environment, which a swipe action's button does not inherit.
struct NodeView: View {
    let node: Node
    let route: Route
    let host: AppHost
    var first = false
    /// True for what sits beside fields that are all blank: there is
    /// nothing to send yet.
    var idle = false
    /// The styles of an element this one stands for, which draws them.
    var styled = ""
    /// Explicit day/locale/timezone epoch override for deterministic date tests.
    var dateEpoch: Moment.Epoch?
    @Environment(\.theme) private var theme
    @Environment(\.lineLimit) private var lineLimit
    @State private var cache = ContextCache()

    var body: some View {
        NodeBodyView(
            node: node,
            context: cache.resolve(
                route: route,
                host: host,
                first: first,
                idle: idle,
                styled: styled,
                theme: theme,
                lineLimit: lineLimit,
                dateEpoch: dateEpoch ?? Moment.dayEpoch()
            )
        )
    }

    static func unregistered(_ name: String) -> String { "No Swift view is registered as \(name)" }
}

struct NodeBodyView: View {
    let node: Node
    let context: RenderContext

    var body: some View {
        // Most elements carry none, and a list of many rows is spared the wrapping.
        if !node.props.isEmpty, let with = node.props["with"], !with.isEmpty {
            ModifiedNodeView(with: with, node: node, context: context)
        } else {
            drawn(parsedWith: nil)
        }
    }

    @ViewBuilder fileprivate func drawn(parsedWith: ParsedStyle?) -> some View {
        switch node.kind {
        case "text":
            let resolved = TextNodeStyle.resolve(node: node, styled: context.styled, parsedWith: parsedWith, renderTheme: context.renderTheme)
            if parsedWith == nil && context.styled.isEmpty {
                TextNodeStyle.render(resolved, lineLimit: context.lineLimit)
            } else {
                Lines(words: resolved.words, lines: resolved.lines)
            }
        case "row":
            if parsedWith == nil {
                RowNodeView.dispatch(node: node, context: context.plain)
            } else {
                RowNodeView.view(node: node, context: context.plain)
            }
        case "stack":
            StackNodeView.view(node: node, context: context.plain)
        case "date":
            DateNodeStyle.resolve(node: node, parsedWith: parsedWith, consume: false, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch).words
        case "image":
            ImageNodeStyle.view(node: node, parsedWith: parsedWith, renderTheme: context.renderTheme)
        case "spacer":
            Spacer(minLength: 8)
        default:
            OtherNodeView(node: node, context: context)
        }
    }
}

struct KeyedIndex: Identifiable, Equatable, Sendable {
    let id: String
    let index: Int

    static func make(_ node: Node, at index: Int) -> KeyedIndex {
        KeyedIndex(id: node.id.isEmpty ? Node.positionalID(index) : node.id, index: index)
    }
}

struct KeyedIndices: RandomAccessCollection {
    let nodes: [Node]
    var startIndex: Int { 0 }
    var endIndex: Int { nodes.count }

    subscript(position: Int) -> KeyedIndex {
        KeyedIndex.make(nodes[position], at: position)
    }
}

private struct ModifiedNodeView: View {
    let with: String
    let node: Node
    let context: RenderContext

    @ViewBuilder var body: some View {
        let parsed = ParsedStyle.of(with)
        if parsed.isEmpty {
            NodeBodyView(node: node, context: context).drawn(parsedWith: nil)
        } else if parsed.hasMotion {
            let childContext = context.withLineLimit(ModifiedLeafStyle.inheritedLineLimit(from: parsed, current: context.lineLimit))
            NodeBodyView(node: node, context: childContext).drawn(parsedWith: parsed)
                .modifier(Moving(list: parsed.entries, node: node, route: context.route, host: context.host))
        } else if node.kind == "text" {
            ModifiedLeafStyle.text(node: node, parsed: parsed, context: context)
        } else if node.kind == "date" {
            ModifiedLeafStyle.date(node: node, parsed: parsed, context: context)
        } else if node.kind == "image" {
            ModifiedLeafStyle.image(node: node, parsed: parsed, context: context)
        } else if node.kind == "row", FastListNode.isStyledCardHeaderTwoBodySwipeRow(node, theme: context.theme) {
            FastStyledInboxRowView(node: node, context: context.plain).equatable()
        } else {
            let childContext = context.withLineLimit(ModifiedLeafStyle.inheritedLineLimit(from: parsed, current: context.lineLimit))
            ModifiedLeafStyle.applyNonMotion(
                NodeBodyView(node: node, context: childContext).drawn(parsedWith: parsed),
                node: node,
                parsed: parsed,
                context: context
            )
        }
    }
}

private struct OtherNodeView: View {
    let node: Node
    let context: RenderContext
    private var route: Route { context.route }
    private var host: AppHost { context.host }
    private var first: Bool { context.first }
    private var theme: Theme { context.theme }

    @ViewBuilder var body: some View {
        switch node.kind {
        case "screen", "navigation": PageNodeView(node: node, context: context.plain)
        case "list": list
        case "section": SectionNodeView(node: node, context: context)
        case "button": ButtonNodeView(node: node, context: context)
        case "item": ItemNodeView(node: node, context: context.plain)
        case "field": FieldNodeView(node: node, route: route, host: host, renderTheme: context.renderTheme)
        case "more": MoreNodeView(node: node, route: route, host: host, renderTheme: context.renderTheme)
        case "swift": swift
        case "web": web
        case "write": WriteStanding(node: node, host: host)
        case let kind where MoreElementView.kinds.contains(kind): MoreElementView(node: node, route: route, host: host)
        case let kind where ElementView.kinds.contains(kind): ElementView(node: node, route: route, host: host)
        case let kind where LocalElementView.kinds.contains(kind): LocalElementView(node: node, route: route, host: host)
        default: EmptyView()
        }
    }

    // Pulling a list that asks for it syncs and draws the screens again.
    @ViewBuilder private var list: some View {
        let rows = List {
            ListChildrenView(nodes: node.children, context: context.plain)
                .listRowBackground(theme.surface)
                .listRowSeparatorTint(theme.hairline)
        }
            .scrollContentBackground(theme.page == nil ? .automatic : .hidden)
            .background { theme.page?.ignoresSafeArea() }
        if node.prop("refresh") == "true" {
            rows.refreshable { await host.refresh() }
        } else {
            rows
        }
    }

    // A view the app wrote in SwiftUI, by the name it registered. A name
    // nobody registered says so on screen.
    @ViewBuilder private var swift: some View {
        if let view = host.views.view(node.text, Props(node), Actions(host: host, route: route)) {
            view
        } else {
            Label(NodeView.unregistered(node.text), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }
    }

    // A Rails page among native elements, with no bar of its own.
    @ViewBuilder private var web: some View {
        PlaceView(route: .page(node.text), host: host, site: host.site, views: host.views, pushed: false)
            .environment(\.embedded, true)
    }
}

// The screen itself, or its navigation: content, with a title and bar
// buttons when it names them, and a bar pinned under it when it has one.
struct PageNodeView: View {
    let node: Node
    let context: RenderContext
    private var theme: Theme { context.theme }

    #if os(iOS)
    private static let leadingEdge = ToolbarItemPlacement.topBarLeading
    #else
    private static let leadingEdge = ToolbarItemPlacement.navigation
    #endif

    nonisolated static let chromeKinds: Set<String> = [
        "toolbar", "bottom", "search-bar", "safe-area-bar", "content-toolbar", "toolbar-overflow-menu",
    ]

    @ViewBuilder var body: some View {
        let content = node.keyed.filter { !Self.chromeKinds.contains($0.node.kind) }
        let controls = node.children(of: "toolbar").flatMap(\.children)
        let leading = Node.keyed(controls.filter { $0.prop("position") == "leading" })
        let trailing = Node.keyed(controls.filter { $0.prop("position") != "leading" })
        let contentToolbarItems = Node.keyed(node.children(of: "content-toolbar").flatMap(\.children))
        let overflowMenuItems = Node.keyed(node.children(of: "toolbar-overflow-menu").flatMap(\.children))
        let under = node.children(of: "bottom").flatMap(\.children)
        let safeAreaBars = node.children(of: "safe-area-bar").filter { !$0.children.isEmpty }
        let searchBar = node.children(of: "search-bar").last
        let page = Group {
            if content.allSatisfy({ Self.isFullBleed($0.node) }) {
                // A pushed screen is drawn on the system's background, black in
                // the dark. A list paints the page itself; a scroll does not.
                each(content).background { theme.page?.ignoresSafeArea() }
            } else {
                VStack(alignment: .leading, spacing: 8) { each(content) }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background { theme.page?.ignoresSafeArea() }
            }
        }
        .modifier(Titled(title: node.kind == "navigation" ? node.prop("title") : nil, large: context.first))
        .toolbar {
            ToolbarItemGroup(placement: Self.leadingEdge) { each(leading) }
            ToolbarItemGroup(placement: .primaryAction) { each(trailing) }
        }
        .modifier(ContentToolbarModifier(items: contentToolbarItems, context: context))
        .modifier(ToolbarOverflowMenuModifier(items: overflowMenuItems, context: context))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !under.isEmpty {
                BottomBarView(under: under, host: context.host, context: context)
            }
        }
        .modifier(SafeAreaBarsModifier(bars: safeAreaBars, context: context))
        // `.searchable` has no off switch in SwiftUI, so attach it only when the
        // page carries a `search-bar` node (page-level `with` modifiers belong on
        // the surrounding `navigation` node, not on `search-bar`).
        if let searchBar {
            page.modifier(SearchableBar(node: searchBar, route: context.route, host: context.host))
        } else {
            page
        }
    }

    private func each(_ items: [Node.Keyed]) -> some View {
        ForEach(items) { NodeBodyView(node: $0.node, context: context) }
    }

    nonisolated static func fullBleed(_ kind: String) -> Bool {
        switch kind {
        case "list", "navigation", "swift", "web", "scroll", "split", "split-navigation", "form", "empty": true
        default: false
        }
    }

    nonisolated static func isFullBleed(_ node: Node) -> Bool {
        if node.kind == "inspector" {
            return InspectorView.shouldUnwrapChildren(InspectorView.mainChildren(of: node))
        }
        return fullBleed(node.kind)
    }
}

private struct BottomBarView: View {
    let under: [Node]
    @ObservedObject var host: AppHost
    let context: RenderContext
    private var theme: Theme { context.theme }

    var body: some View {
        let fields = under.filter { $0.kind == "field" }
        let blank = !fields.isEmpty && fields.allSatisfy {
            (host.typed[context.route]?[$0.prop("name")] ?? $0.text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let childContext = context.withIdle(blank)
        // A field that grows tells no baseline, so the bar lines up bottoms. A
        // button as far in from the bottom as the field's words sits on their
        // last line, and not under them.
        HStack(alignment: .bottom, spacing: 10) {
            ForEach(KeyedIndices(nodes: under)) {
                let one = under[$0.index]
                NodeBodyView(node: one, context: childContext).padding(.vertical, fields.isEmpty || one.kind == "field" ? 0 : 8)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(theme.page.map(AnyShapeStyle.init) ?? AnyShapeStyle(.bar))
        .overlay(alignment: .top) { theme.hairline.frame(height: 1) }
    }
}

// A button: a label and an action for this screen, or the screen it opens. One
// that holds items opens them as a menu.
private struct ButtonNodeView: View {
    let node: Node
    let context: RenderContext
    private var theme: Theme { context.theme }
    @Environment(\.opens) private var opens

    @Environment(\.listRow) private var listRow
    private var role: ButtonRole? { node.prop("role") == "destructive" ? .destructive : nil }

    @ViewBuilder var body: some View {
        let items = node.children.isEmpty ? [] : node.keyed.filter { $0.node.kind == "item" }
        if items.isEmpty {
            Button(role: role) {
                if !ItemNodeView.open(node, opens: opens, host: context.host) {
                    context.host.perform(node.action, args: node.args, on: context.route)
                }
            } label: { label(image: node.prop("image")) }
                .disabled(context.idle && !ItemNodeView.opensScreen(node))
        } else {
            let menuContext = context.plain
            Menu {
                ForEach(items) { NodeBodyView(node: $0.node, context: menuContext) }
            } label: { menuLabel }
        }
    }

    // A menu is as wide as its label. One that is a list's row opens from
    // anywhere on the row, as a button that is one does, where a tap and
    // VoiceOver land; in a bar or a stack it keeps its own size.
    @ViewBuilder private var menuLabel: some View {
        #if os(iOS)
        if listRow {
            label(image: node.prop("image")).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        } else {
            label(image: node.prop("image"))
        }
        #else
        label(image: node.prop("image"))
        #endif
    }

    private func label(image: String) -> some View {
        Group {
            if image.isEmpty {
                Text(verbatim: node.text)
            } else {
                Label(node.text, systemImage: Icons.symbol(image))
            }
        }
        .fontDesign(theme.ui)
    }
}

private struct ListRowKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// True for a button a list draws as a row of its own.
    var listRow: Bool {
        get { self[ListRowKey.self] }
        set { self[ListRowKey.self] = newValue }
    }
}

// One line of a menu, ticked when it is the selected one. With `replace`
// it puts that screen in the first one's place, with `sheet` it brings
// it up as a sheet, with `link` it opens it over this one, and
// otherwise it is an action.
struct ItemNodeView: View {
    let node: Node
    let context: RenderContext
    private var route: Route { context.route }
    private var host: AppHost { context.host }
    private var theme: Theme { context.theme }
    @Environment(\.opens) private var opens

    private var role: ButtonRole? { node.prop("role") == "destructive" ? .destructive : nil }

    @MainActor
    static func replace(_ target: Route, opens: Opens, host: AppHost) {
        if let replace = opens.replace, opens.canReplace?() ?? true {
            replace(target)
        } else {
            host.replace(with: target)
        }
    }

    static func opensScreen(_ node: Node) -> Bool {
        ["replace", "sheet", "link"].contains { !node.prop($0).isEmpty }
    }

    /// Opens the screen a button or an item names, the way it names it.
    /// False when it names none, and is an action.
    @MainActor
    static func open(_ node: Node, opens: Opens, host: AppHost) -> Bool {
        if !node.prop("replace").isEmpty {
            replace(Route(node.prop("replace"), node.params), opens: opens, host: host)
        } else if !node.prop("sheet").isEmpty {
            let target = Route(node.prop("sheet"), node.params)
            if let sheet = opens.sheet { sheet(target) } else { host.sheet = target }
        } else if !node.prop("link").isEmpty {
            let target = Route(node.prop("link"), node.params)
            if let push = opens.push { push(target) } else { host.path.append(target) }
        } else {
            return false
        }
        return true
    }

    var body: some View {
        Button(role: role) {
            if !Self.open(node, opens: opens, host: host) {
                host.perform(node.action, args: node.args, on: route)
            }
        } label: {
            let image = node.prop("selected") == "true" ? "checkmark" : node.prop("image")
            Group {
                if image.isEmpty {
                    Text(verbatim: node.text)
                } else {
                    Label(node.text, systemImage: Icons.symbol(image))
                }
            }
            .fontDesign(theme.ui)
        }
    }
}

// A box to type in. What is typed is the host's to keep, by screen, so
// it is still there after a redraw or a trip back and forth.
private struct FieldNodeView: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    let renderTheme: RenderTheme
    private var theme: Theme { renderTheme.theme }

    var body: some View {
        let name = node.prop("name")
        let text = Binding(get: { host.typed[route]?[name] ?? node.text }, set: { host.typed[route, default: [:]][name] = $0 })
        let box = Group {
            if node.prop("multiline") == "true" {
                TextField(node.prop("label"), text: text, axis: .vertical).lineLimit(1...5)
            } else {
                TextField(node.prop("label"), text: text)
            }
        }
        .accessibilityIdentifier(name)
        Group {
            if let fill = theme.fill {
                // Flat, with a hairline: the theme's own box.
                box.textFieldStyle(.plain)
                    .fontDesign(theme.reading)
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(fill, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.hairline ?? .clear))
            } else {
                box.textFieldStyle(.roundedBorder)
            }
        }
    }
}

// The list goes on at the server. Coming into view fetches the next page.
struct MoreNodeView: View {
    struct PageTarget: Equatable, Sendable {
        let key: String
        let query: String

        nonisolated init(key: String, query: String) {
            self.key = key
            self.query = query
        }
    }

    struct Trigger: Equatable, Sendable {
        var visible = false
        var lastRequested: PageTarget?

        nonisolated init(visible: Bool = false, lastRequested: PageTarget? = nil) {
            self.visible = visible
            self.lastRequested = lastRequested
        }

        nonisolated mutating func appear(_ target: PageTarget, state: AppHost.Paging?) -> Bool {
            let wasVisible = visible
            visible = true
            switch state {
            case nil:
                guard !wasVisible || target != lastRequested else { return false }
                lastRequested = target
                return true
            case .loading:
                lastRequested = target
                return false
            case .failed:
                return false
            }
        }

        nonisolated mutating func disappear() {
            visible = false
            lastRequested = nil
        }

        nonisolated mutating func update(_ target: PageTarget, state: AppHost.Paging?) -> Bool {
            guard visible, state == nil, target != lastRequested else { return false }
            lastRequested = target
            return true
        }
    }

    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    let renderTheme: RenderTheme
    @State private var trigger = Trigger()
    private var theme: Theme { renderTheme.theme }

    private var target: PageTarget { PageTarget(key: node.id, query: node.prop("query")) }

    @ViewBuilder var body: some View {
        let currentTarget = target
        let currentState = host.paging[currentTarget.key]
        if currentState == .failed {
            Button("Could not load more. Tap to retry") { host.loadMore(currentTarget.key, query: currentTarget.query) }
                .font(.footnote)
                .fontDesign(theme.ui)
                .accessibilityIdentifier("more-failed")
        } else {
            HStack {
                Spacer()
                ProgressView().tint(theme.muted)
                Spacer()
            }
            .accessibilityIdentifier("more")
            .onAppear {
                if trigger.appear(currentTarget, state: host.paging[currentTarget.key]) {
                    host.loadMore(currentTarget.key, query: currentTarget.query)
                }
            }
            .onDisappear {
                trigger.disappear()
            }
            // A page that added nothing visible leaves the spinner in view with a
            // new query; ask for the next page in place instead of recreating the view.
            .onChange(of: currentTarget) { _, nextTarget in
                if trigger.update(nextTarget, state: host.paging[nextTarget.key]) {
                    host.loadMore(nextTarget.key, query: nextTarget.query)
                }
            }
            .onChange(of: currentState) { _, _ in
                if trigger.update(currentTarget, state: host.paging[currentTarget.key]) {
                    host.loadMore(currentTarget.key, query: currentTarget.query)
                }
            }
        }
    }
}

/// A navigation title: large on the first screen, inline on pushed ones. A
/// screen with no navigation of its own keeps whatever its Swift view sets.
private struct Titled: ViewModifier {
    let title: String?
    let large: Bool

    func body(content: Content) -> some View {
        if let title {
            content
                .navigationTitle(title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(large ? .large : .inline)
                #endif
        } else {
            content
        }
    }
}

/// A search field in the navigation bar. Typing updates `host.typed` live,
/// submitting performs `node.action`, and clearing an active query performs
/// `node.action` with an empty value.
struct SearchableBar: ViewModifier {
    struct Submission: Equatable, Sendable {
        var submitted = false
        var route: Route?

        nonisolated init(submitted: Bool = false, route: Route? = nil) {
            self.submitted = submitted
            self.route = route
        }

        nonisolated mutating func sync(route current: Route) {
            if route != current {
                route = current
                submitted = false
            }
        }

        nonisolated mutating func sync(text currentText: String, on current: Route) {
            sync(route: current)
            if currentText.isEmpty { submitted = false }
        }

        nonisolated mutating func submit(text: String, action: String, on current: Route) -> Bool {
            sync(route: current)
            guard !action.isEmpty else { return false }
            submitted = !text.isEmpty
            return true
        }

        nonisolated mutating func change(
            from previous: String,
            to next: String,
            committed: String,
            action: String,
            on current: Route
        ) -> Bool {
            sync(route: current)
            let perform = SearchableBar.shouldPerformOnClear(
                from: previous,
                to: next,
                committed: committed,
                submitted: submitted,
                action: action
            )
            if next.isEmpty { submitted = false }
            return perform
        }
    }

    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @State private var submission = Submission()

    nonisolated static func prompt(_ raw: String) -> String {
        raw.isEmpty ? "Search" : raw
    }

    nonisolated static func shouldPerformOnClear(
        from previous: String,
        to next: String,
        committed: String,
        submitted: Bool = false,
        action: String
    ) -> Bool {
        next.isEmpty && !previous.isEmpty && !action.isEmpty && (submitted || !committed.isEmpty)
    }

    private var name: String { node.prop("name") }
    private var currentText: String { host.typed[route]?[name] ?? node.prop("value") }

    private var text: Binding<String> {
        Binding(
            get: { currentText },
            set: { next in
                let previous = currentText
                host.typed[route, default: [:]][name] = next
                if submission.change(from: previous, to: next, committed: node.prop("value"), action: node.action, on: route) {
                    host.perform(node.action, args: node.args, values: name.isEmpty ? [:] : [name: ""], on: route)
                }
            }
        )
    }

    func body(content: Content) -> some View {
        content
            .searchable(text: text, prompt: Text(Self.prompt(node.text)))
            .onSubmit(of: .search) {
                if submission.submit(text: currentText, action: node.action, on: route) {
                    host.perform(node.action, args: node.args, values: name.isEmpty ? [:] : [name: currentText], on: route)
                }
            }
            .onChange(of: route) { _, nextRoute in
                submission.sync(route: nextRoute)
            }
            .onChange(of: currentText) { _, nextText in
                submission.sync(text: nextText, on: route)
            }
    }
}

/// A text of at most so many lines, and of any other as what is around it says.
struct Lines<Words: View>: View {
    let words: Words
    let lines: Int?
    var body: some View { if let lines { words.lineLimit(lines) } else { words } }
}
