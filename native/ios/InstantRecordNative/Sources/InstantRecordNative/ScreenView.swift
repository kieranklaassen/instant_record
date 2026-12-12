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
        .environment(\.opens, Opens(push: { host.path.append($0) }, sheet: { host.sheet = $0 }))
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
    @Environment(\.theme) private var theme
    @State private var cache = ContextCache()

    var body: some View {
        NodeBodyView(
            node: node,
            context: cache.resolve(route: route, host: host, first: first, idle: idle, styled: styled, theme: theme)
        )
    }

    static func unregistered(_ name: String) -> String { "No Swift view is registered as \(name)" }
}

private struct NodeBodyView: View {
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
            if let lines = resolved.lines {
                resolved.words.lineLimit(lines)
            } else {
                resolved.words
            }
        case "row":
            RowNodeView.view(node: node, context: context.plain)
        case "stack":
            let children = node.children
            let indices = KeyedIndices(nodes: children)
            let childContext = context.plain
            if !node.props.isEmpty && node.props["axis"] == "horizontal" {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    ForEach(indices) { NodeBodyView(node: children[$0.index], context: childContext) }
                }
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(indices) { NodeBodyView(node: children[$0.index], context: childContext) }
                }
            }
        case "date":
            DateNodeStyle.view(node: node, renderTheme: context.renderTheme)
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

private struct KeyedIndices: RandomAccessCollection {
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
            NodeBodyView(node: node, context: context).drawn(parsedWith: parsed)
                .modifier(Moving(list: parsed.entries, node: node, route: context.route, host: context.host))
        } else if node.kind == "text" {
            let resolved = TextNodeStyle.resolve(node: node, styled: context.styled, parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
            let remaining = parsed.entries[resolved.consumedCount...]
            if remaining.isEmpty {
                if let lines = resolved.lines {
                    resolved.words.lineLimit(lines)
                } else {
                    resolved.words
                }
            } else if context.styled.isEmpty, resolved.consumedCount == parsed.textTailStart, let boxSpec = parsed.textTailBoxSpec {
                if let lines = resolved.lines {
                    resolved.words.lineLimit(lines).modifier(boxSpec.resolve(theme: context.theme))
                } else {
                    resolved.words.modifier(boxSpec.resolve(theme: context.theme))
                }
            } else if let lines = resolved.lines {
                styled(resolved.words.lineLimit(lines), remaining: remaining, parsed: parsed)
            } else {
                styled(resolved.words, remaining: remaining, parsed: parsed)
            }
        } else if node.kind == "image" {
            let resolved = ImageNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
            let remaining = parsed.entries[resolved.consumedCount...]
            if remaining.isEmpty {
                ImageNodeStyle.render(resolved)
            } else {
                styled(ImageNodeStyle.render(resolved), remaining: remaining, parsed: parsed)
            }
        } else if let boxSpec = parsed.boxSpec {
            NodeBodyView(node: node, context: context).drawn(parsedWith: parsed)
                .modifier(boxSpec.resolve(theme: context.theme))
        } else if let typographySpec = parsed.typographySpec {
            NodeBodyView(node: node, context: context).drawn(parsedWith: parsed)
                .modifier(typographySpec.resolve(face: parsed.resolvedFace, theme: context.theme))
        } else {
            styled(NodeBodyView(node: node, context: context).drawn(parsedWith: parsed), remaining: parsed.entries[...], parsed: parsed, skipFastPaths: true)
        }
    }

    private func styled<V: View>(_ base: V, remaining: ArraySlice<(name: String, value: String)>, parsed: ParsedStyle, skipFastPaths: Bool = false) -> some View {
        let route = context.route
        let host = context.host
        return base.modifier(StyleListModifier(
            list: remaining,
            fullList: parsed.entries,
            act: { host.perform($0, args: node.args, on: route) },
            node: node,
            theme: context.theme,
            resolvedFace: parsed.resolvedFace,
            skipFastPaths: skipFastPaths
        ))
    }
}

// A row's children one under another, read aloud as one thing. With a
// `link` the row is a navigation link to that screen, opened with the
// params the row carries.
enum RowNodeView {
    struct ContentIndices: RandomAccessCollection {
        let nodes: [Node]
        let prefixCount: Int
        let filtered: [KeyedIndex]?
        var startIndex: Int { 0 }
        var endIndex: Int { filtered?.count ?? prefixCount }
        subscript(position: Int) -> KeyedIndex {
            filtered?[position] ?? KeyedIndex.make(nodes[position], at: position)
        }
    }

    struct EdgeSwipes: Equatable, Sendable {
        var first = -1
        var count = 0
        var multiple: [KeyedIndex]?

        mutating func add(_ child: Node, at index: Int, in children: [Node]) {
            if count == 0 {
                first = index
            } else if count == 1 {
                multiple = [KeyedIndex.make(children[first], at: first), KeyedIndex.make(child, at: index)]
            } else {
                multiple?.append(KeyedIndex.make(child, at: index))
            }
            count += 1
        }
    }

    struct SwipeScan: Equatable, Sendable {
        var hasSwipes = false
        var contentPrefixCount = 0
        var interleaved: [KeyedIndex]?
        var trailing = EdgeSwipes()
        var leading = EdgeSwipes()

        nonisolated func contentIndices(in children: [Node]) -> ContentIndices {
            ContentIndices(nodes: children, prefixCount: contentPrefixCount, filtered: interleaved)
        }
    }

    nonisolated static func scanSwipes(_ children: [Node]) -> SwipeScan {
        var scan = SwipeScan()
        for index in children.indices {
            let child = children[index]
            if child.kind == "swipe" {
                if !scan.hasSwipes {
                    scan.hasSwipes = true
                    scan.contentPrefixCount = index
                }
                if !child.props.isEmpty && child.props["edge"] == "leading" {
                    scan.leading.add(child, at: index, in: children)
                } else {
                    scan.trailing.add(child, at: index, in: children)
                }
            } else if scan.hasSwipes {
                if scan.interleaved == nil {
                    var prefix: [KeyedIndex] = []
                    prefix.reserveCapacity(children.count - 1)
                    for prior in 0..<scan.contentPrefixCount { prefix.append(KeyedIndex.make(children[prior], at: prior)) }
                    scan.interleaved = prefix
                }
                scan.interleaved?.append(KeyedIndex.make(child, at: index))
            }
        }
        if !scan.hasSwipes { scan.contentPrefixCount = children.count }
        return scan
    }

    @MainActor @ViewBuilder fileprivate static func view(node: Node, context: RenderContext) -> some View {
        let children = node.children
        let scan = scanSwipes(children)
        let entries = scan.contentIndices(in: children)
        let base = rowBody(node: node, entries: entries, nodes: children, context: context)
        if !scan.hasSwipes {
            base
        } else if scan.trailing.count > 0 && scan.leading.count > 0 {
            base
                .swipeActions(edge: .trailing) { swipeButtons(scan.trailing, nodes: children, context: context) }
                .swipeActions(edge: .leading) { swipeButtons(scan.leading, nodes: children, context: context) }
        } else if scan.trailing.count > 0 {
            base.swipeActions(edge: .trailing) { swipeButtons(scan.trailing, nodes: children, context: context) }
        } else {
            base.swipeActions(edge: .leading) { swipeButtons(scan.leading, nodes: children, context: context) }
        }
    }

    @MainActor @ViewBuilder private static func rowBody(node: Node, entries: ContentIndices, nodes: [Node], context: RenderContext) -> some View {
        let content = VStack(alignment: .leading, spacing: 3) {
            ForEach(entries) { NodeBodyView(node: nodes[$0.index], context: context) }
        }
        .accessibilityElement(children: .combine)
        let link = node.props.isEmpty ? "" : (node.props["link"] ?? "")
        if link.isEmpty {
            content.accessibilityIdentifier(node.id)
        } else {
            NavigationLink(value: Route(link, node.params)) { content }
                .accessibilityIdentifier(node.id)
        }
    }

    @MainActor @ViewBuilder private static func swipeButtons(_ edge: EdgeSwipes, nodes: [Node], context: RenderContext) -> some View {
        if let multiple = edge.multiple {
            ForEach(multiple) { SwipeButtonStyle.view(node: nodes[$0.index], context: context) }
        } else {
            SwipeButtonStyle.view(node: nodes[edge.first], context: context)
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
        case "section": section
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

    private func each(_ nodes: [Node]) -> some View {
        let childContext = context.plain
        return ForEach(KeyedIndices(nodes: nodes)) {
            NodeBodyView(node: nodes[$0.index], context: childContext)
        }
    }

    // Pulling a list that asks for it syncs and draws the screens again.
    @ViewBuilder private var list: some View {
        let rows = List { each(node.children).listRowBackground(theme.surface).listRowSeparatorTint(theme.hairline) }
            .scrollContentBackground(theme.page == nil ? .automatic : .hidden)
            .background { theme.page?.ignoresSafeArea() }
        if node.prop("refresh") == "true" {
            rows.refreshable { await host.refresh() }
        } else {
            rows
        }
    }

    @ViewBuilder private var section: some View {
        if node.text.isEmpty {
            Section { each(node.children) }
        } else {
            Section(node.text) { each(node.children) }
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

    @ViewBuilder var body: some View {
        let content = node.keyed.filter { $0.node.kind != "toolbar" && $0.node.kind != "bottom" && $0.node.kind != "search-bar" }
        let controls = node.children(of: "toolbar").flatMap(\.children)
        let leading = Node.keyed(controls.filter { $0.prop("position") == "leading" })
        let trailing = Node.keyed(controls.filter { $0.prop("position") != "leading" })
        let under = node.children(of: "bottom").flatMap(\.children)
        let searchBar = node.children(of: "search-bar").last
        let page = Group {
            if content.allSatisfy({ Self.fullBleed($0.node.kind) }) {
                each(content)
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
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !under.isEmpty {
                BottomBarView(under: under, host: context.host, context: context)
            }
        }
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
        HStack(alignment: .bottom, spacing: 10) {
            ForEach(KeyedIndices(nodes: under)) { NodeBodyView(node: under[$0.index], context: childContext) }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(theme.page.map(AnyShapeStyle.init) ?? AnyShapeStyle(.bar))
        .overlay(alignment: .top) { theme.hairline.frame(height: 1) }
    }
}

// A button: a label and an action for this screen. One that holds items opens
// them as a menu.
private struct ButtonNodeView: View {
    let node: Node
    let context: RenderContext
    private var theme: Theme { context.theme }

    private var role: ButtonRole? { node.prop("role") == "destructive" ? .destructive : nil }

    @ViewBuilder var body: some View {
        let items = node.children.isEmpty ? [] : node.keyed.filter { $0.node.kind == "item" }
        if items.isEmpty {
            Button(role: role) { context.host.perform(node.action, args: node.args, on: context.route) } label: { label(image: node.prop("image")) }
                .disabled(context.idle)
        } else {
            let menuContext = context.plain
            Menu {
                ForEach(items) { NodeBodyView(node: $0.node, context: menuContext) }
            } label: { label(image: node.prop("image")) }
        }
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

// One line of a menu, ticked when it is the selected one. With `replace`
// it puts that screen in the first one's place, with `sheet` it brings
// it up as a sheet, with `link` it opens it over this one, and
// otherwise it is an action.
private struct ItemNodeView: View {
    let node: Node
    let context: RenderContext
    private var route: Route { context.route }
    private var host: AppHost { context.host }
    private var theme: Theme { context.theme }
    @Environment(\.opens) private var opens

    private var role: ButtonRole? { node.prop("role") == "destructive" ? .destructive : nil }

    var body: some View {
        Button(role: role) {
            if !node.prop("replace").isEmpty {
                let target = Route(node.prop("replace"), node.params)
                if let replace = opens.replace { replace(target) } else { host.replace(with: target) }
            } else if !node.prop("sheet").isEmpty {
                let target = Route(node.prop("sheet"), node.params)
                if let sheet = opens.sheet { sheet(target) } else { host.sheet = target }
            } else if !node.prop("link").isEmpty {
                let target = Route(node.prop("link"), node.params)
                if let push = opens.push { push(target) } else { host.path.append(target) }
            } else {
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
private struct MoreNodeView: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    let renderTheme: RenderTheme
    private var theme: Theme { renderTheme.theme }

    @ViewBuilder var body: some View {
        if host.paging[node.id] == .failed {
            Button("Could not load more. Tap to retry") { host.loadMore(node.id, query: node.prop("query")) }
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
            .onAppear { host.loadMore(node.id, query: node.prop("query")) }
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
