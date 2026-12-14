import SwiftUI

struct EquatableSwipeIconButtonView: View, Equatable {
    let node: Node
    let context: RenderContext

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        RenderContext.same(lhs.context, rhs.context) && lhs.node == rhs.node
    }

    var body: some View {
        SwipeButtonStyle.iconView(node: node, context: context)
    }
}

struct EquatableSplitHeaderView: View, Equatable {
    let header: Node
    let context: RenderContext

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        RenderContext.same(lhs.context, rhs.context) && lhs.header == rhs.header
    }

    @ViewBuilder var body: some View {
        let h = header.children
        if h.count == 4 {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                FastLeaf.tintedImage(h[0], context: context)
                FastLeaf.textOrDate(h[1], context: context)
                Spacer(minLength: 8)
                FastLeaf.textOrDate(h[3], context: context)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                FastLeaf.textOrDate(h[0], context: context)
                Spacer(minLength: 8)
                FastLeaf.textOrDate(h[2], context: context)
            }
        }
    }
}

private struct EquatableBareTailSplitHeaderView: View, Equatable {
    let header: Node
    let context: RenderContext

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        RenderContext.same(lhs.context, rhs.context) && lhs.header == rhs.header
    }

    @ViewBuilder var body: some View {
        let h = header.children
        if h.count == 4 {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                FastLeaf.spokenTintedImage(h[0], context: context)
                FastLeaf.textOrDate(h[1], context: context)
                Spacer(minLength: 8)
                FastLeaf.bareTextOrDate(h[3], context: context)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                FastLeaf.textOrDate(h[0], context: context)
                Spacer(minLength: 8)
                FastLeaf.bareTextOrDate(h[2], context: context)
            }
        }
    }
}

struct EquatablePillSplitHeaderView: View, Equatable {
    let header: Node
    let context: RenderContext

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        RenderContext.same(lhs.context, rhs.context) && lhs.header == rhs.header
    }

    @ViewBuilder var body: some View {
        let h = header.children
        if h.count == 5 {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                FastLeaf.tintedImage(h[0], context: context)
                FastLeaf.textOrDate(h[1], context: context)
                Spacer(minLength: 8)
                FastLeaf.pillText(h[3], context: context)
                FastLeaf.textOrDate(h[4], context: context)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                FastLeaf.textOrDate(h[0], context: context)
                Spacer(minLength: 8)
                FastLeaf.pillText(h[2], context: context)
                FastLeaf.textOrDate(h[3], context: context)
            }
        }
    }
}

private nonisolated func sameTwoChildRow(_ lhsNode: Node, _ rhsNode: Node) -> Bool {
    let lc = lhsNode.children
    let rc = rhsNode.children
    guard lc.count == rc.count else { return false }
    if lc.count == 2 {
        // Check secondary line first so subject/body edits short-circuit early.
        guard lc[1] == rc[1], lc[0] == rc[0] else { return false }
        return lhsNode.id == rhsNode.id
            && lhsNode.kind == rhsNode.kind
            && lhsNode.text == rhsNode.text
            && lhsNode.action == rhsNode.action
            && lhsNode.props == rhsNode.props
            && lhsNode.params == rhsNode.params
            && lhsNode.args == rhsNode.args
    }
    return lhsNode == rhsNode
}

struct FastTwoTextLinkedRowView: View, Equatable {
    let node: Node
    let context: RenderContext

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        RenderContext.same(lhs.context, rhs.context) && sameTwoChildRow(lhs.node, rhs.node)
    }

    var body: some View {
        let c = node.children
        NavigationLink(value: Route(node.props["link"] ?? "", node.params)) {
            VStack(alignment: .leading, spacing: 3) {
                FastLeaf.textOrDate(c[0], context: context)
                FastLeaf.textOrDate(c[1], context: context)
            }
            .accessibilityElement(children: .combine)
        }
        .accessibilityIdentifier(node.id)
    }
}

/// Stateless unmodified row of 1..5 `text`/`date` children (linked or unlinked, no swipes).
/// Has compile-time single-row `_viewListCount == 1` so SwiftUI `List` stays lazy.
struct FastTextRowView: View, Equatable {
    let node: Node
    let context: RenderContext

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        RenderContext.same(lhs.context, rhs.context) && lhs.node == rhs.node
    }

    @ViewBuilder var body: some View {
        let c = node.children
        let content = RowNodeView.unrolledTextVStack(nodes: c, count: c.count, context: context)
            .accessibilityElement(children: .combine)
        let link = node.props.isEmpty ? "" : (node.props["link"] ?? "")
        if link.isEmpty {
            content.accessibilityIdentifier(node.id)
        } else {
            NavigationLink(value: Route(link, node.params)) { content }
                .accessibilityIdentifier(node.id)
        }
    }
}

/// Equatable wrapper for any other purely stateless unmodified `row` rendered
/// through `NodeBodyView` (e.g., split-header rows without swipes or with multiple swipes).
struct EquatableStatelessRowView: View, Equatable {
    let node: Node
    let context: RenderContext

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        RenderContext.same(lhs.context, rhs.context) && lhs.node == rhs.node
    }

    var body: some View {
        RowNodeView.view(node: node, context: context)
    }
}

private nonisolated func sameFourChildRow(_ lhsNode: Node, _ rhsNode: Node) -> Bool {
    let lc = lhsNode.children
    let rc = rhsNode.children
    guard lc.count == rc.count else { return false }
    if lc.count == 4 {
        // Check body lines first so subject/preview edits short-circuit without walking the header subtree.
        guard lc[1] == rc[1], lc[2] == rc[2], lc[0] == rc[0], lc[3] == rc[3] else { return false }
        return lhsNode.id == rhsNode.id
            && lhsNode.kind == rhsNode.kind
            && lhsNode.text == rhsNode.text
            && lhsNode.action == rhsNode.action
            && lhsNode.props == rhsNode.props
            && lhsNode.params == rhsNode.params
            && lhsNode.args == rhsNode.args
    }
    return lhsNode == rhsNode
}

struct FastInboxRowView: View, Equatable {
    let node: Node
    let context: RenderContext

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        RenderContext.same(lhs.context, rhs.context) && sameFourChildRow(lhs.node, rhs.node)
    }

    var body: some View {
        let c = node.children
        NavigationLink(value: Route(node.props["link"] ?? "", node.params)) {
            VStack(alignment: .leading, spacing: 3) {
                EquatableSplitHeaderView(header: c[0], context: context).equatable()
                FastLeaf.textOrDate(c[1], context: context)
                FastLeaf.textOrDate(c[2], context: context)
            }
            .accessibilityElement(children: .combine)
        }
        .accessibilityIdentifier(node.id)
        .swipeActions(edge: .trailing) {
            SwipeButtonStyle.iconView(node: c[3], context: context)
        }
    }
}

struct FastBareDateInboxRowView: View, Equatable {
    let node: Node
    let context: RenderContext

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        RenderContext.same(lhs.context, rhs.context) && sameFourChildRow(lhs.node, rhs.node)
    }

    var body: some View {
        let c = node.children
        NavigationLink(value: Route(node.props["link"] ?? "", node.params)) {
            VStack(alignment: .leading, spacing: 3) {
                EquatableBareTailSplitHeaderView(header: c[0], context: context).equatable()
                FastLeaf.textOrDate(c[1], context: context)
                FastLeaf.textOrDate(c[2], context: context)
            }
            .accessibilityElement(children: .combine)
        }
        .accessibilityIdentifier(node.id)
        .swipeActions(edge: .trailing) {
            SwipeButtonStyle.iconView(node: c[3], context: context)
        }
    }
}

struct FastStyledInboxRowView: View, Equatable {
    let node: Node
    let context: RenderContext

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        RenderContext.same(lhs.context, rhs.context) && sameFourChildRow(lhs.node, rhs.node)
    }

    var body: some View {
        let c = node.children
        let h = c[0].children
        let boxSpec = ParsedStyle.of(node.props["with"] ?? "").boxSpec!
        let bg = boxSpec.backgroundToken.flatMap { Modified.color($0, theme: context.theme) } ?? .clear
        NavigationLink(value: Route(node.props["link"] ?? "", node.params)) {
            VStack(alignment: .leading, spacing: 3) {
                if h.count == 5 {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        FastLeaf.tintedImage(h[0], context: context)
                        FastLeaf.textOrDate(h[1], context: context)
                        Spacer(minLength: 8)
                        FastLeaf.pillText(h[3], context: context)
                        FastLeaf.textOrDate(h[4], context: context)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        FastLeaf.textOrDate(h[0], context: context)
                        Spacer(minLength: 8)
                        FastLeaf.pillText(h[2], context: context)
                        FastLeaf.textOrDate(h[3], context: context)
                    }
                }
                FastLeaf.textOrDate(c[1], context: context)
                FastLeaf.textOrOpacity(c[2], context: context)
            }
            .accessibilityElement(children: .combine)
        }
        .accessibilityIdentifier(node.id)
        .swipeActions(edge: .trailing) {
            SwipeButtonStyle.iconView(node: c[3], context: context)
        }
        .padding(boxSpec.insets)
        .background(bg)
        .clipShape(UnevenRoundedRectangle(cornerRadii: boxSpec.corner!, style: .continuous))
        .opacity(boxSpec.opacity)
        .badge(boxSpec.badge)
    }
}

struct FastStyledPaddedInboxRowView: View, Equatable {
    let node: Node
    let context: RenderContext

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        RenderContext.same(lhs.context, rhs.context) && sameFourChildRow(lhs.node, rhs.node)
    }

    var body: some View {
        let c = node.children
        let h = c[0].children
        let boxSpec = ParsedStyle.of(node.props["with"] ?? "").boxSpec!
        let bg = boxSpec.backgroundToken.flatMap { Modified.color($0, theme: context.theme) } ?? .clear
        NavigationLink(value: Route(node.props["link"] ?? "", node.params)) {
            VStack(alignment: .leading, spacing: 3) {
                if h.count == 5 {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        FastLeaf.spokenTintedImage(h[0], context: context)
                        FastLeaf.textOrDate(h[1], context: context)
                        Spacer(minLength: 8)
                        FastLeaf.barePillText(h[3], context: context)
                        FastLeaf.bareTextOrDate(h[4], context: context)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        FastLeaf.textOrDate(h[0], context: context)
                        Spacer(minLength: 8)
                        FastLeaf.barePillText(h[2], context: context)
                        FastLeaf.bareTextOrDate(h[3], context: context)
                    }
                }
                FastLeaf.textOrDate(c[1], context: context)
                FastLeaf.textOrOpacity(c[2], context: context)
            }
            .accessibilityElement(children: .combine)
        }
        .accessibilityIdentifier(node.id)
        .swipeActions(edge: .trailing) {
            SwipeButtonStyle.iconView(node: c[3], context: context)
        }
        .padding(boxSpec.insets)
        .background(bg, in: RoundedRectangle(cornerRadius: boxSpec.corner!.topLeading, style: .continuous))
        .opacity(boxSpec.opacity)
        .badge(boxSpec.badge)
    }
}

struct FastStyledNoBgInboxRowView: View, Equatable {
    let node: Node
    let context: RenderContext

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        RenderContext.same(lhs.context, rhs.context) && sameFourChildRow(lhs.node, rhs.node)
    }

    var body: some View {
        let c = node.children
        let h = c[0].children
        let boxSpec = ParsedStyle.of(node.props["with"] ?? "").boxSpec!
        NavigationLink(value: Route(node.props["link"] ?? "", node.params)) {
            VStack(alignment: .leading, spacing: 3) {
                if h.count == 5 {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        FastLeaf.spokenTintedImage(h[0], context: context)
                        FastLeaf.textOrDate(h[1], context: context)
                        Spacer(minLength: 8)
                        FastLeaf.barePillText(h[3], context: context)
                        FastLeaf.bareTextOrDate(h[4], context: context)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        FastLeaf.textOrDate(h[0], context: context)
                        Spacer(minLength: 8)
                        FastLeaf.barePillText(h[2], context: context)
                        FastLeaf.bareTextOrDate(h[3], context: context)
                    }
                }
                FastLeaf.textOrDate(c[1], context: context)
                FastLeaf.textOrOpacity(c[2], context: context)
            }
            .accessibilityElement(children: .combine)
        }
        .accessibilityIdentifier(node.id)
        .swipeActions(edge: .trailing) {
            SwipeButtonStyle.iconView(node: c[3], context: context)
        }
        .padding(boxSpec.insets)
        .opacity(boxSpec.opacity)
        .badge(boxSpec.badge)
    }
}
