import SwiftUI

/// Renders a list `Section`, separating any `section-actions` children out of
/// the body rows and attaching them through `.sectionActions` on iOS 18+ /
/// macOS 15+.
struct SectionNodeView: View {
    let node: Node
    let context: RenderContext

    nonisolated static func split(_ children: [Node]) -> (body: [Node], actionGroups: [Node]) {
        guard children.contains(where: { $0.kind == "section-actions" }) else {
            return (children, [])
        }
        var body: [Node] = []
        var actionGroups: [Node] = []
        body.reserveCapacity(children.count)
        for child in children {
            if child.kind == "section-actions" {
                if !child.children.isEmpty {
                    actionGroups.append(child)
                }
            } else {
                body.append(child)
            }
        }
        return (body, actionGroups)
    }

    var body: some View {
        let parts = Self.split(node.children)
        sectionBody(parts.body)
            .modifier(SectionActionsModifier(groups: parts.actionGroups, context: context.plain))
    }

    @ViewBuilder private func sectionBody(_ rows: [Node]) -> some View {
        if node.text.isEmpty {
            Section { ListChildrenView(nodes: rows, context: context.plain) }
        } else {
            Section(node.text) { ListChildrenView(nodes: rows, context: context.plain) }
        }
    }
}

private struct SectionActionsModifier: ViewModifier {
    let groups: [Node]
    let context: RenderContext

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.sectionActions {
                ForEach(Node.keyed(groups)) { group in
                    if group.node.props.isEmpty || (group.node.props["with"] ?? "").isEmpty {
                        ForEach(group.node.keyed) { NodeBodyView(node: $0.node, context: context) }
                    } else {
                        NodeBodyView(node: group.node, context: context)
                    }
                }
            }
        } else {
            content
        }
    }
}

/// Parsed edge, alignment, and optional spacing for a `safe-area-bar` node.
struct SafeAreaBarSpec: Equatable, Sendable {
    enum Placement: Equatable, Sendable {
        case vertical(VerticalEdge, HorizontalAlignment)
        case horizontal(HorizontalEdge, VerticalAlignment)
    }

    let placement: Placement
    let spacing: CGFloat?

    nonisolated var horizontalAlignment: HorizontalAlignment {
        guard case let .vertical(_, alignment) = placement else { return .center }
        return alignment
    }

    nonisolated var verticalAlignment: VerticalAlignment {
        guard case let .horizontal(_, alignment) = placement else { return .center }
        return alignment
    }

    nonisolated static func isHorizontalEdge(_ rawEdge: String) -> Bool {
        switch rawEdge.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "leading", "trailing": true
        default: false
        }
    }

    nonisolated static func parse(edge rawEdge: String, alignment rawAlignment: String, spacing rawSpacing: String) -> SafeAreaBarSpec {
        let edgeToken = rawEdge.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let alignToken = rawAlignment.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let placement: Placement = switch edgeToken {
        case "top":
            .vertical(.top, horizontalAlignment(alignToken))
        case "leading":
            .horizontal(.leading, verticalAlignment(alignToken))
        case "trailing":
            .horizontal(.trailing, verticalAlignment(alignToken))
        default:
            .vertical(.bottom, horizontalAlignment(alignToken))
        }
        return SafeAreaBarSpec(placement: placement, spacing: parseSpacing(rawSpacing))
    }

    nonisolated static func horizontalAlignment(_ token: String) -> HorizontalAlignment {
        switch token {
        case "leading": .leading
        case "trailing": .trailing
        default: .center
        }
    }

    nonisolated static func verticalAlignment(_ token: String) -> VerticalAlignment {
        switch token {
        case "top": .top
        case "bottom": .bottom
        case "first-text-baseline", "firsttextbaseline": .firstTextBaseline
        case "last-text-baseline", "lasttextbaseline": .lastTextBaseline
        default: .center
        }
    }

    nonisolated static func parseSpacing(_ raw: String) -> CGFloat? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let value = Double(trimmed), value.isFinite, value >= 0 else {
            return nil
        }
        return CGFloat(value)
    }
}

/// `safe-area-bar` nodes partitioned into the four fixed safe-area edges so
/// `SafeAreaBarsModifier` can attach four unconditional edge modifiers without
/// changing page view identity when bars are added, removed, or moved.
struct SafeAreaBarBuckets: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let node: Node
        let spec: SafeAreaBarSpec
    }

    var top: [Entry] = []
    var bottom: [Entry] = []
    var leading: [Entry] = []
    var trailing: [Entry] = []

    nonisolated static func partition(_ bars: [Node]) -> SafeAreaBarBuckets {
        guard !bars.isEmpty else { return SafeAreaBarBuckets() }
        var buckets = SafeAreaBarBuckets()
        for bar in bars where !bar.children.isEmpty {
            let spec = SafeAreaBarSpec.parse(
                edge: bar.prop("edge"),
                alignment: bar.prop("alignment"),
                spacing: bar.prop("spacing")
            )
            let entry = Entry(node: bar, spec: spec)
            switch spec.placement {
            case .vertical(.top, _):
                buckets.top.append(entry)
            case .vertical(.bottom, _):
                buckets.bottom.append(entry)
            case .horizontal(.leading, _):
                buckets.leading.append(entry)
            case .horizontal(.trailing, _):
                buckets.trailing.append(entry)
            }
        }
        return buckets
    }
}

/// Attaches `safe-area-bar` children across four fixed edge buckets using
/// `.safeAreaBar` on iOS 26+ / macOS 26+ and `.safeAreaInset` on earlier
/// releases, preserving page structural identity across bar changes while
/// honoring each bar's own alignment and spacing when multiple bars share an edge.
struct SafeAreaBarsModifier: ViewModifier {
    nonisolated static let defaultStackedSpacing: CGFloat = 8

    let bars: [Node]
    let context: RenderContext

    nonisolated static func edgeSpacing(for entries: [SafeAreaBarBuckets.Entry], edge: VerticalEdge) -> CGFloat? {
        guard !entries.isEmpty else { return 0 }
        return edge == .top ? entries.last?.spec.spacing : entries.first?.spec.spacing
    }

    nonisolated static func edgeSpacing(for entries: [SafeAreaBarBuckets.Entry], edge: HorizontalEdge) -> CGFloat? {
        guard !entries.isEmpty else { return 0 }
        return edge == .leading ? entries.last?.spec.spacing : entries.first?.spec.spacing
    }

    nonisolated static func interBarPadding(at index: Int, in entries: [SafeAreaBarBuckets.Entry], edge: VerticalEdge) -> (edge: Edge.Set, amount: CGFloat) {
        guard entries.count > 1, entries.indices.contains(index) else { return ([], 0) }
        switch edge {
        case .bottom:
            guard index > 0 else { return ([], 0) }
            return (.top, entries[index].spec.spacing ?? defaultStackedSpacing)
        case .top:
            guard index < entries.count - 1 else { return ([], 0) }
            return (.bottom, entries[index].spec.spacing ?? defaultStackedSpacing)
        }
    }

    nonisolated static func interBarPadding(at index: Int, in entries: [SafeAreaBarBuckets.Entry], edge: HorizontalEdge) -> (edge: Edge.Set, amount: CGFloat) {
        guard entries.count > 1, entries.indices.contains(index) else { return ([], 0) }
        switch edge {
        case .trailing:
            guard index > 0 else { return ([], 0) }
            return (.leading, entries[index].spec.spacing ?? defaultStackedSpacing)
        case .leading:
            guard index < entries.count - 1 else { return ([], 0) }
            return (.trailing, entries[index].spec.spacing ?? defaultStackedSpacing)
        }
    }

    func body(content: Content) -> some View {
        let buckets = SafeAreaBarBuckets.partition(bars)
        content
            .modifier(VerticalSafeAreaBarEdgeModifier(edge: .top, entries: buckets.top, context: context))
            .modifier(VerticalSafeAreaBarEdgeModifier(edge: .bottom, entries: buckets.bottom, context: context))
            .modifier(HorizontalSafeAreaBarEdgeModifier(edge: .leading, entries: buckets.leading, context: context))
            .modifier(HorizontalSafeAreaBarEdgeModifier(edge: .trailing, entries: buckets.trailing, context: context))
    }
}

private struct IndexedSafeAreaBar: Identifiable {
    let id: String
    let index: Int
    let entry: SafeAreaBarBuckets.Entry

    static func list(_ entries: [SafeAreaBarBuckets.Entry]) -> [IndexedSafeAreaBar] {
        let keyed = Node.keyed(entries.map(\.node))
        return entries.indices.map { index in
            IndexedSafeAreaBar(id: keyed[index].id, index: index, entry: entries[index])
        }
    }
}

private struct VerticalSafeAreaBarEdgeModifier: ViewModifier {
    let edge: VerticalEdge
    let entries: [SafeAreaBarBuckets.Entry]
    let context: RenderContext

    private var alignment: HorizontalAlignment {
        entries.count == 1 ? (entries.first?.spec.horizontalAlignment ?? .center) : .center
    }

    private var spacing: CGFloat? {
        SafeAreaBarsModifier.edgeSpacing(for: entries, edge: edge)
    }

    @ViewBuilder private var barContent: some View {
        if entries.count == 1, let only = entries.first {
            NodeBodyView(node: only.node, context: context)
        } else if !entries.isEmpty {
            VStack(alignment: .center, spacing: 0) {
                ForEach(IndexedSafeAreaBar.list(entries)) { item in
                    let padding = SafeAreaBarsModifier.interBarPadding(at: item.index, in: entries, edge: edge)
                    NodeBodyView(node: item.entry.node, context: context)
                        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: item.entry.spec.horizontalAlignment, vertical: .center))
                        .padding(padding.edge, padding.amount)
                }
            }
        }
    }

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26, macOS 26, *) {
            content.safeAreaBar(edge: edge, alignment: alignment, spacing: spacing) {
                barContent
            }
        } else {
            content.safeAreaInset(edge: edge, alignment: alignment, spacing: spacing) {
                barContent
            }
        }
    }
}

private struct HorizontalSafeAreaBarEdgeModifier: ViewModifier {
    let edge: HorizontalEdge
    let entries: [SafeAreaBarBuckets.Entry]
    let context: RenderContext

    private var alignment: VerticalAlignment {
        entries.count == 1 ? (entries.first?.spec.verticalAlignment ?? .center) : .center
    }

    private var spacing: CGFloat? {
        SafeAreaBarsModifier.edgeSpacing(for: entries, edge: edge)
    }

    @ViewBuilder private var barContent: some View {
        if entries.count == 1, let only = entries.first {
            NodeBodyView(node: only.node, context: context)
        } else if !entries.isEmpty {
            HStack(alignment: .center, spacing: 0) {
                ForEach(IndexedSafeAreaBar.list(entries)) { item in
                    let padding = SafeAreaBarsModifier.interBarPadding(at: item.index, in: entries, edge: edge)
                    NodeBodyView(node: item.entry.node, context: context)
                        .frame(maxHeight: .infinity, alignment: Alignment(horizontal: .center, vertical: item.entry.spec.verticalAlignment))
                        .padding(padding.edge, padding.amount)
                }
            }
        }
    }

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26, macOS 26, *) {
            content.safeAreaBar(edge: edge, alignment: alignment, spacing: spacing) {
                barContent
            }
        } else {
            content.safeAreaInset(edge: edge, alignment: alignment, spacing: spacing) {
                barContent
            }
        }
    }
}

/// Attaches `content-toolbar` children unconditionally on iOS 18.4+ using
/// `.contentToolbar(for: .tabViewSidebar)` so toggling between empty and
/// populated never changes structural view identity.
struct ContentToolbarModifier: ViewModifier {
    let items: [Node.Keyed]
    let context: RenderContext

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18.4, *) {
            content.contentToolbar(for: .tabViewSidebar) {
                if !items.isEmpty {
                    ForEach(items) { NodeBodyView(node: $0.node, context: context) }
                }
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Attaches `toolbar-overflow-menu` children on iOS 27+ as a toolbar's
/// `ToolbarOverflowMenu`. The toolbar is always there, so toggling between empty
/// and populated never changes structural view identity, and the menu only when
/// it has items: an empty one still puts a More button in the bar, which opens
/// nothing.
struct ToolbarOverflowMenuModifier: ViewModifier {
    let items: [Node.Keyed]
    let context: RenderContext

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 27, *) {
            content.toolbar {
                if !items.isEmpty {
                    ToolbarOverflowMenu {
                        ForEach(items) { NodeBodyView(node: $0.node, context: context) }
                    }
                }
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}
