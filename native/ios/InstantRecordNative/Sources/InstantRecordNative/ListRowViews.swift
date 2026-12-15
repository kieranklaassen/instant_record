import SwiftUI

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

    /// Dispatches an unmodified `row` rendered via `NodeBodyView` to its fastest
    /// concrete `.equatable()` stateless view when safe, keeping any row with
    /// stateful children or explicit child IDs on the general non-equatable path.
    @MainActor @ViewBuilder static func dispatch(node: Node, context: RenderContext) -> some View {
        switch FastListNode.classifyRow(node, theme: context.theme) {
        case .linkedHeaderTwoBodySwipeRows:
            FastInboxRowView(node: node, context: context).equatable()
        case .linkedTwoTextRows:
            FastTwoTextLinkedRowView(node: node, context: context).equatable()
        case .unrolledTextRows:
            FastTextRowView(node: node, context: context).equatable()
        case .styledCardHeaderTwoBodySwipeRows, .general:
            if FastListNode.isStatelessUnmodifiedRow(node, theme: context.theme) {
                EquatableStatelessRowView(node: node, context: context).equatable()
            } else {
                view(node: node, context: context)
            }
        }
    }

    @MainActor @ViewBuilder static func view(node: Node, context: RenderContext) -> some View {
        let children = node.children
        let scan = scanSwipes(children)
        let base = rowBody(node: node, scan: scan, nodes: children, context: context)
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

    @MainActor @ViewBuilder private static func rowBody(node: Node, scan: SwipeScan, nodes: [Node], context: RenderContext) -> some View {
        let content = rowVStack(scan: scan, nodes: nodes, context: context)
            .accessibilityElement(children: .combine)
        let link = node.props.isEmpty ? "" : (node.props["link"] ?? "")
        if link.isEmpty {
            content.accessibilityIdentifier(node.id)
        } else {
            NavigationLink(value: Route(link, node.params)) { content }
                .accessibilityIdentifier(node.id)
        }
    }

    @MainActor @ViewBuilder private static func rowVStack(scan: SwipeScan, nodes: [Node], context: RenderContext) -> some View {
        if scan.interleaved == nil, FastListNode.allTextOrDate(nodes, count: scan.contentPrefixCount) {
            unrolledTextVStack(nodes: nodes, count: scan.contentPrefixCount, context: context)
        } else if scan.interleaved == nil,
                  scan.contentPrefixCount == 3,
                  let headerKind = FastListNode.splitHeaderKind(nodes[0], theme: context.theme),
                  FastListNode.isTextOrDate(nodes[1]),
                  FastListNode.isTextOrOpacityText(nodes[2]) {
            VStack(alignment: .leading, spacing: 3) {
                switch headerKind {
                case .plain:
                    EquatableSplitHeaderView(header: nodes[0], context: context).equatable()
                case .withPill:
                    EquatablePillSplitHeaderView(header: nodes[0], context: context).equatable()
                }
                FastLeaf.textOrDate(nodes[1], context: context)
                if FastListNode.isTextOrDate(nodes[2]) {
                    FastLeaf.textOrDate(nodes[2], context: context)
                } else {
                    FastLeaf.textOrOpacity(nodes[2], context: context)
                }
            }
        } else {
            let entries = scan.contentIndices(in: nodes)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(entries) { NodeBodyView(node: nodes[$0.index], context: context) }
            }
        }
    }

    @MainActor @ViewBuilder static func unrolledTextVStack(nodes: [Node], count: Int, context: RenderContext) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            switch count {
            case 0:
                EmptyView()
            case 1:
                FastLeaf.textOrDate(nodes[0], context: context)
            case 2:
                FastLeaf.textOrDate(nodes[0], context: context)
                FastLeaf.textOrDate(nodes[1], context: context)
            case 3:
                FastLeaf.textOrDate(nodes[0], context: context)
                FastLeaf.textOrDate(nodes[1], context: context)
                FastLeaf.textOrDate(nodes[2], context: context)
            case 4:
                FastLeaf.textOrDate(nodes[0], context: context)
                FastLeaf.textOrDate(nodes[1], context: context)
                FastLeaf.textOrDate(nodes[2], context: context)
                FastLeaf.textOrDate(nodes[3], context: context)
            default:
                FastLeaf.textOrDate(nodes[0], context: context)
                FastLeaf.textOrDate(nodes[1], context: context)
                FastLeaf.textOrDate(nodes[2], context: context)
                FastLeaf.textOrDate(nodes[3], context: context)
                FastLeaf.textOrDate(nodes[4], context: context)
            }
        }
    }

    @MainActor @ViewBuilder static func unrolledTextHStack(nodes: [Node], count: Int, context: RenderContext) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            switch count {
            case 0:
                EmptyView()
            case 1:
                FastLeaf.textOrDate(nodes[0], context: context)
            case 2:
                FastLeaf.textOrDate(nodes[0], context: context)
                FastLeaf.textOrDate(nodes[1], context: context)
            case 3:
                FastLeaf.textOrDate(nodes[0], context: context)
                FastLeaf.textOrDate(nodes[1], context: context)
                FastLeaf.textOrDate(nodes[2], context: context)
            case 4:
                FastLeaf.textOrDate(nodes[0], context: context)
                FastLeaf.textOrDate(nodes[1], context: context)
                FastLeaf.textOrDate(nodes[2], context: context)
                FastLeaf.textOrDate(nodes[3], context: context)
            default:
                FastLeaf.textOrDate(nodes[0], context: context)
                FastLeaf.textOrDate(nodes[1], context: context)
                FastLeaf.textOrDate(nodes[2], context: context)
                FastLeaf.textOrDate(nodes[3], context: context)
                FastLeaf.textOrDate(nodes[4], context: context)
            }
        }
    }

    @MainActor @ViewBuilder private static func swipeButtons(_ edge: EdgeSwipes, nodes: [Node], context: RenderContext) -> some View {
        if let multiple = edge.multiple {
            ForEach(multiple) { SwipeButtonStyle.view(node: nodes[$0.index], context: context) }
        } else {
            let swipe = nodes[edge.first]
            if !swipe.props.isEmpty && !(swipe.props["image"] ?? "").isEmpty {
                EquatableSwipeIconButtonView(node: swipe, context: context).equatable()
            } else {
                SwipeButtonStyle.view(node: swipe, context: context)
            }
        }
    }
}

/// A row a list draws as NodeBodyView does. A button is told it is one, so a
/// menu opens from anywhere on the row.
struct ListRowNodeView: View {
    let node: Node
    let context: RenderContext
    var row = true

    @ViewBuilder var body: some View {
        if row && node.kind == "button" {
            NodeBodyView(node: node, context: context).environment(\.listRow, true)
        } else {
            NodeBodyView(node: node, context: context)
        }
    }
}
