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
        .presentationBackground(theme.page.map(AnyShapeStyle.init) ?? AnyShapeStyle(.background))
        .sheet(isPresented: Binding(get: { over != nil }, set: { if !$0 { over = nil } })) {
            // Erased, because the view is inside itself.
            if let over { AnyView(SheetView(route: over, host: host, site: site, views: views, theme: theme)) }
        }
        .onChange(of: [route] + path + (over.map { [$0] } ?? [])) { _, now in host?.visited(now, in: ObjectIdentifier(token)) }
        .onDisappear { host?.visited([], in: ObjectIdentifier(token)) }
    }

    private var stack: some View {
        NavigationStack(path: $path) { place(route).navigationDestination(for: Route.self) { place($0).modifier(ZoomArrival(route: $0)) } }
            .modifier(ZoomStack())
    }

    private func place(_ route: Route) -> some View {
        PlaceView(route: route, host: host, site: site, views: views)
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

    var body: some View {
        // Most elements carry none, and a list of many rows is spared the wrapping.
        if let with = node.props["with"], !with.isEmpty {
            ModifiedNodeView(with: with, node: node, route: route, host: host, first: first, idle: idle, styled: styled)
        } else {
            drawn
        }
    }

    @ViewBuilder fileprivate var drawn: some View {
        switch node.kind {
        case "text":
            TextNodeView(node: node, styled: styled)
        case "row":
            RowNodeView(node: node, route: route, host: host, first: first)
        case "stack":
            StackNodeView(node: node, route: route, host: host, first: first)
        default:
            OtherNodeView(node: node, route: route, host: host, first: first, idle: idle)
        }
    }

    static func unregistered(_ name: String) -> String { "No Swift view is registered as \(name)" }
}

private struct KeyedIndex: Identifiable {
    let id: String
    let index: Int
}

private struct KeyedIndices: RandomAccessCollection {
    let nodes: [Node]
    var startIndex: Int { 0 }
    var endIndex: Int { nodes.count }

    subscript(position: Int) -> KeyedIndex {
        let id = nodes[position].id
        return KeyedIndex(id: id.isEmpty ? "#\(position)" : id, index: position)
    }
}

private struct PlainTextRowView: View {
    let node: Node
    let theme: Theme

    static func matches(_ child: Node) -> Bool {
        guard child.kind == "row", (child.props["with"] ?? "").isEmpty else { return false }
        let count = child.children.count
        guard count >= 1 && count <= 3 else { return false }
        for sub in child.children {
            if sub.kind != "text" || !sub.id.isEmpty || !(sub.props["with"] ?? "").isEmpty {
                return false
            }
        }
        return true
    }

    private static func parseLines(_ value: String?) -> Int? {
        guard let value else { return nil }
        switch value {
        case "1": return 1
        case "2": return 2
        case "3": return 3
        case "4": return 4
        default: return Int(value)
        }
    }

    @ViewBuilder private static func plainText(_ child: Node, theme: Theme) -> some View {
        let styleName = child.props["style"] ?? ""
        let style = TextNodeView.style(styleName)
        let reading = styleName.isEmpty
        let themed = theme.font(style, reading: reading, face: nil)
        let face: Font.Design = reading ? theme.reading : theme.ui
        let tone = TextNodeView.tone(child.props["tone"] ?? "", theme: theme)
        let base = Text(child.text).font(themed ?? .system(style))
        let designed = themed == nil ? base.fontDesign(face) : base
        let words = designed.foregroundStyle(tone)
        if let lines = parseLines(child.props["lines"]) {
            words.lineLimit(lines)
        } else {
            words
        }
    }

    @ViewBuilder var body: some View {
        let children = node.children
        let content = VStack(alignment: .leading, spacing: 3) {
            if children.count == 2 {
                Self.plainText(children[0], theme: theme)
                Self.plainText(children[1], theme: theme)
            } else if children.count == 1 {
                Self.plainText(children[0], theme: theme)
            } else {
                Self.plainText(children[0], theme: theme)
                Self.plainText(children[1], theme: theme)
                Self.plainText(children[2], theme: theme)
            }
        }
        .accessibilityElement(children: .combine)
        let link = node.props["link"] ?? ""
        if link.isEmpty {
            content.accessibilityIdentifier(node.id)
        } else {
            NavigationLink(value: Route(link, node.params)) { content }
                .accessibilityIdentifier(node.id)
        }
    }
}

private struct ModifiedNodeView: View {
    let with: String
    let node: Node
    let route: Route
    let host: AppHost
    let first: Bool
    let idle: Bool
    let styled: String

    var body: some View {
        let base = NodeView(node: node, route: route, host: host, first: first, idle: idle, styled: styled).drawn
        let list = Modified.parse(with)
        if list.contains(where: { Motion.names.contains($0.name) }) {
            base.modifier(Moving(list: list, node: node, route: route, host: host))
        } else {
            base.modifier(Modified(list: list, act: { host.perform($0, args: node.args, on: route) }, node: node))
        }
    }
}

private struct TextNodeView: View {
    let node: Node
    let styled: String
    @Environment(\.theme) private var theme

    // What a style names is left to it: of two, SwiftUI takes the inner.
    @ViewBuilder var body: some View {
        let styleName = node.props["style"] ?? ""
        let style = Self.style(styleName)
        let reading = styleName.isEmpty
        // A text with no style is running text, set in the theme's reading
        // face. Every other style is a label, in the face of the controls.
        let face: Font.Design = reading ? theme.reading : theme.ui
        let tone = Self.tone(node.props["tone"] ?? "", theme: theme)
        let rawWith = styled.isEmpty ? (node.props["with"] ?? "") : styled

        if rawWith.isEmpty {
            let themed = theme.font(style, reading: reading, face: nil)
            let base = Text(node.text).font(themed ?? .system(style))
            let designed = themed == nil ? base.fontDesign(face) : base
            let words = designed.foregroundStyle(tone)
            if let lines = node.props["lines"].flatMap(Int.init) {
                words.lineLimit(lines)
            } else {
                words
            }
        } else {
            let scanned = Self.scan(rawWith)
            let themed = theme.font(style, reading: reading, face: scanned.face)
            let words = Self.styledText(node.text, style: style, themed: themed, face: face, tone: tone, hasFont: scanned.font, hasDesign: scanned.design, hasColor: scanned.color)
            if !scanned.lines, let lines = node.props["lines"].flatMap(Int.init) {
                words.lineLimit(lines)
            } else {
                words
            }
        }
    }

    private struct Scanned {
        var font = false
        var design = false
        var color = false
        var lines = false
        var face: String?
    }

    private static func scan(_ rawWith: String) -> Scanned {
        var out = Scanned()
        for one in Modified.parse(rawWith) {
            switch one.name {
            case "font": out.font = true
            case "design": out.design = true
            case "color": out.color = true
            case "lines": out.lines = true
            case "face": out.face = one.value
            case "when":
                let parts = one.value.split(separator: " ", maxSplits: 3)
                if parts.count > 2 {
                    switch parts[2] {
                    case "font": out.font = true
                    case "design": out.design = true
                    case "color": out.color = true
                    case "lines": out.lines = true
                    default: break
                    }
                }
            default: break
            }
        }
        return out
    }

    private static func styledText(_ text: String, style: Font.TextStyle, themed: Font?, face: Font.Design, tone: Color, hasFont: Bool, hasDesign: Bool, hasColor: Bool) -> Text {
        var words = Text(text)
        if !hasFont { words = words.font(themed ?? .system(style)) }
        // A design on a Text sets the system's face again over a named one.
        if !hasDesign, !hasFont, themed == nil { words = words.fontDesign(face) }
        if !hasColor { words = words.foregroundStyle(tone) }
        return words
    }

    static func style(_ name: String) -> Font.TextStyle {
        switch name {
        case "title": .title
        case "headline": .headline
        case "subheadline": .subheadline
        case "caption": .caption
        default: .body
        }
    }

    static func tone(_ name: String, theme: Theme) -> Color {
        switch name {
        case "secondary": theme.muted
        case "accent": theme.tint
        default: theme.ink
        }
    }
}

// A row's children one under another, read aloud as one thing. With a
// `link` the row is a navigation link to that screen, opened with the
// params the row carries.
private struct RowNodeView: View {
    let node: Node
    let route: Route
    let host: AppHost
    let first: Bool

    @ViewBuilder var body: some View {
        if node.children.contains(where: { $0.kind == "swipe" }) {
            let keyed = node.keyed
            let content = keyed.filter { $0.node.kind != "swipe" }
            let trailing = keyed.filter { $0.node.kind == "swipe" && $0.node.props["edge"] != "leading" }
            let leading = keyed.filter { $0.node.kind == "swipe" && $0.node.props["edge"] == "leading" }
            rowBody(children: content)
                .swipeActions(edge: .trailing) {
                    ForEach(trailing) { ButtonNodeView(node: $0.node, route: route, host: host, first: first, idle: false) }
                }
                .swipeActions(edge: .leading) {
                    ForEach(leading) { ButtonNodeView(node: $0.node, route: route, host: host, first: first, idle: false) }
                }
        } else {
            let children = node.children
            rowBody(indices: KeyedIndices(nodes: children), nodes: children)
        }
    }

    @ViewBuilder private func rowBody(indices: KeyedIndices, nodes: [Node]) -> some View {
        let content = VStack(alignment: .leading, spacing: 3) {
            ForEach(indices) { NodeView(node: nodes[$0.index], route: route, host: host, first: first) }
        }
        .accessibilityElement(children: .combine)
        let link = node.props["link"] ?? ""
        if link.isEmpty {
            content.accessibilityIdentifier(node.id)
        } else {
            NavigationLink(value: Route(link, node.params)) { content }
                .accessibilityIdentifier(node.id)
        }
    }

    @ViewBuilder private func rowBody(children: [Node.Keyed]) -> some View {
        let content = VStack(alignment: .leading, spacing: 3) {
            ForEach(children) { NodeView(node: $0.node, route: route, host: host, first: first) }
        }
        .accessibilityElement(children: .combine)
        let link = node.props["link"] ?? ""
        if link.isEmpty {
            content.accessibilityIdentifier(node.id)
        } else {
            NavigationLink(value: Route(link, node.params)) { content }
                .accessibilityIdentifier(node.id)
        }
    }
}

private struct StackNodeView: View {
    let node: Node
    let route: Route
    let host: AppHost
    let first: Bool
    @Environment(\.theme) private var theme

    @ViewBuilder var body: some View {
        let children = node.children
        let indices = KeyedIndices(nodes: children)
        if node.props["axis"] == "horizontal" {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                ForEach(indices) { item(children[$0.index]) }
            }
        } else {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(indices) { item(children[$0.index]) }
            }
        }
    }

    @ViewBuilder private func item(_ child: Node) -> some View {
        if PlainTextRowView.matches(child) {
            PlainTextRowView(node: child, theme: theme)
        } else {
            NodeView(node: child, route: route, host: host, first: first)
        }
    }
}

private struct OtherNodeView: View {
    let node: Node
    let route: Route
    let host: AppHost
    let first: Bool
    let idle: Bool
    @Environment(\.theme) private var theme

    @ViewBuilder var body: some View {
        switch node.kind {
        case "screen", "navigation": PageNodeView(node: node, route: route, host: host, first: first)
        case "list": list
        case "section": section
        case "spacer": Spacer(minLength: 8)
        case "date": date
        case "image": image
        case "button": ButtonNodeView(node: node, route: route, host: host, first: first, idle: idle)
        case "item": ItemNodeView(node: node, route: route, host: host)
        case "field": FieldNodeView(node: node, route: route, host: host)
        case "more": MoreNodeView(node: node, route: route, host: host)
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
        ForEach(KeyedIndices(nodes: nodes)) { entry in
            let child = nodes[entry.index]
            if PlainTextRowView.matches(child) {
                PlainTextRowView(node: child, theme: theme)
            } else {
                NodeView(node: child, route: route, host: host, first: first)
            }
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

    private var date: some View {
        let styleName = node.props["style"] ?? ""
        let style = TextNodeView.style(styleName)
        let font = theme.font(style, reading: styleName.isEmpty) ?? .system(style)
        let tone = TextNodeView.tone(node.props["tone"] ?? "", theme: theme)
        return Text(Moment.written(node.text)).font(font).fontDesign(theme.ui).foregroundStyle(tone)
    }

    // An icon by what it means, called that aloud. One the table does not
    // know is decoration.
    @ViewBuilder private var image: some View {
        let picture = toned(Image(systemName: Icons.symbol(node.text)).imageScale(.small))
        let spoken = Icons.spoken(node.text)
        if spoken.isEmpty {
            picture.accessibilityHidden(true)
        } else {
            picture.accessibilityLabel(spoken)
        }
    }

    @ViewBuilder private func toned(_ picture: some View) -> some View {
        let with = node.props["with"] ?? ""
        if !with.isEmpty, Modified.named(with).contains("color") {
            picture
        } else {
            picture.foregroundStyle(TextNodeView.tone(node.props["tone"] ?? "", theme: theme))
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
private struct PageNodeView: View {
    let node: Node
    let route: Route
    let host: AppHost
    let first: Bool
    @Environment(\.theme) private var theme

    #if os(iOS)
    private static let leadingEdge = ToolbarItemPlacement.topBarLeading
    #else
    private static let leadingEdge = ToolbarItemPlacement.navigation
    #endif

    var body: some View {
        let content = node.keyed.filter { $0.node.kind != "toolbar" && $0.node.kind != "bottom" }
        let controls = node.children(of: "toolbar").flatMap(\.children)
        let leading = Node.keyed(controls.filter { $0.prop("position") == "leading" })
        let trailing = Node.keyed(controls.filter { $0.prop("position") != "leading" })
        let under = node.children(of: "bottom").flatMap(\.children)
        Group {
            if content.allSatisfy({ Self.fullBleed($0.node.kind) }) {
                each(content)
            } else {
                VStack(alignment: .leading, spacing: 8) { each(content) }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background { theme.page?.ignoresSafeArea() }
            }
        }
        .modifier(Titled(title: node.kind == "navigation" ? node.prop("title") : nil, large: first))
        .toolbar {
            ToolbarItemGroup(placement: Self.leadingEdge) { each(leading) }
            ToolbarItemGroup(placement: .primaryAction) { each(trailing) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !under.isEmpty {
                BottomBarView(under: under, route: route, host: host, first: first)
            }
        }
    }

    private func each(_ items: [Node.Keyed]) -> some View {
        ForEach(items) { NodeView(node: $0.node, route: route, host: host, first: first) }
    }

    private static func fullBleed(_ kind: String) -> Bool {
        switch kind {
        case "list", "navigation", "swift", "web", "scroll", "split", "form", "empty": true
        default: false
        }
    }
}

private struct BottomBarView: View {
    let under: [Node]
    let route: Route
    @ObservedObject var host: AppHost
    let first: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        let fields = under.filter { $0.kind == "field" }
        let blank = !fields.isEmpty && fields.allSatisfy {
            (host.typed[route]?[$0.prop("name")] ?? $0.text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        HStack(alignment: .bottom, spacing: 10) {
            ForEach(KeyedIndices(nodes: under)) { NodeView(node: under[$0.index], route: route, host: host, first: first, idle: blank) }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(theme.page.map(AnyShapeStyle.init) ?? AnyShapeStyle(.bar))
        .overlay(alignment: .top) { theme.hairline.frame(height: 1) }
    }
}

// A button or a swipe: both are a label and an action for this screen.
// A button that holds items opens them as a menu.
private struct ButtonNodeView: View {
    let node: Node
    let route: Route
    let host: AppHost
    let first: Bool
    let idle: Bool
    @Environment(\.theme) private var theme

    private var role: ButtonRole? { node.prop("role") == "destructive" ? .destructive : nil }

    @ViewBuilder var body: some View {
        let items = node.keyed.filter { $0.node.kind == "item" }
        if node.kind == "swipe" {
            // Not the destructive role: with it the list takes the row out
            // itself, at once, and the app's own answer arrives a moment
            // later from another thread. The two updates can collide. A red
            // tint says the same, and the row leaves when Ruby says it has.
            Button { host.perform(node.action, args: node.args, on: route) } label: { label(image: node.prop("image")) }
                .tint(role == .destructive ? .red : nil)
        } else if items.isEmpty {
            Button(role: role) { host.perform(node.action, args: node.args, on: route) } label: { label(image: node.prop("image")) }
                .disabled(idle)
        } else {
            Menu {
                ForEach(items) { NodeView(node: $0.node, route: route, host: host, first: first) }
            } label: { label(image: node.prop("image")) }
        }
    }

    private func label(image: String) -> some View {
        Group {
            if image.isEmpty {
                Text(node.text)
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
    let route: Route
    let host: AppHost
    @Environment(\.theme) private var theme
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
                    Text(node.text)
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
    @Environment(\.theme) private var theme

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
    @Environment(\.theme) private var theme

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

/// A moment the app wrote as ISO 8601, in the phone's language and time zone:
/// the time when it is today, or else the day.
enum Moment {
    private static let lock = NSLock()
    private static let fractional: ISO8601DateFormatter = {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return parser
    }()
    private static let whole = ISO8601DateFormatter()

    static func date(_ iso8601: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return fractional.date(from: iso8601) ?? whole.date(from: iso8601)
    }

    static func written(_ iso8601: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date = date(iso8601) else { return iso8601 }
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// A text of at most so many lines, and of any other as what is around it says.
struct Lines<Words: View>: View {
    let words: Words
    let lines: Int?
    var body: some View { if let lines { words.lineLimit(lines) } else { words } }
}
