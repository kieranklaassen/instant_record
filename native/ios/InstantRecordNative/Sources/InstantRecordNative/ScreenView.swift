import SwiftUI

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
            // Until it is drawn, the page it will stand on, and not the
            // system's white.
            (theme.page ?? .clear).ignoresSafeArea()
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

/// A text of at most so many lines, and of any other as what is around it says.
struct Lines<Words: View>: View {
    let words: Words
    let lines: Int?
    var body: some View { if let lines { words.lineLimit(lines) } else { words } }
}
