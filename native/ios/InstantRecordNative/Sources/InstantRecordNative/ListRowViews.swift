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

    @MainActor @ViewBuilder fileprivate static func unrolledTextHStack(nodes: [Node], count: Int, context: RenderContext) -> some View {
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

/// Renders mixed-child sequences as `[leading, fastRun, trailing]` where
/// `leading` holds all potentially stateful nodes in a single stable `ForEach`,
/// `fastRun` renders a contiguous run of compile-time single-row (`_viewListCount == 1`)
/// `.equatable()` stateless rows, and `trailing` holds only `@State`-free tail nodes.
struct MixedListChildrenView: View {
    let nodes: [Node]
    let context: RenderContext
    let partition: FastListNode.VerticalPartition
    /// True where a list draws them as its rows, not a stack.
    var rows = false

    @ViewBuilder var body: some View {
        ForEach(KeyedSlice(nodes: nodes, lowerBound: 0, upperBound: partition.runStart)) {
            ListRowNodeView(node: nodes[$0.index], context: context, row: rows)
        }
        switch partition.runKind {
        case .general:
            EmptyView()
        case .linkedTwoTextRows:
            ForEach(KeyedSlice(nodes: nodes, lowerBound: partition.runStart, upperBound: partition.runEnd)) {
                FastTwoTextLinkedRowView(node: nodes[$0.index], context: context).equatable()
            }
        case .linkedHeaderTwoBodySwipeRows:
            let slice = KeyedSlice(nodes: nodes, lowerBound: partition.runStart, upperBound: partition.runEnd)
            if FastListNode.allSplitHeadersUnboundedTail(nodes, range: partition.runStart..<partition.runEnd, context: context) {
                ForEach(slice) { FastBareDateInboxRowView(node: nodes[$0.index], context: context).equatable() }
            } else {
                ForEach(slice) { FastInboxRowView(node: nodes[$0.index], context: context).equatable() }
            }
        case .styledCardHeaderTwoBodySwipeRows:
            let slice = KeyedSlice(nodes: nodes, lowerBound: partition.runStart, upperBound: partition.runEnd)
            if FastListNode.allSplitHeadersUnboundedTail(nodes, range: partition.runStart..<partition.runEnd, context: context) {
                switch FastListNode.styledCardSurfaceKind(nodes, range: partition.runStart..<partition.runEnd, theme: context.theme) {
                case .noBackground:
                    ForEach(slice) { FastStyledNoBgInboxRowView(node: nodes[$0.index], context: context).equatable() }
                case .paddedBackground:
                    ForEach(slice) { FastStyledPaddedInboxRowView(node: nodes[$0.index], context: context).equatable() }
                case .clipped:
                    ForEach(slice) { FastStyledInboxRowView(node: nodes[$0.index], context: context).equatable() }
                }
            } else {
                ForEach(slice) { FastStyledInboxRowView(node: nodes[$0.index], context: context).equatable() }
            }
        case .unrolledTextRows:
            ForEach(KeyedSlice(nodes: nodes, lowerBound: partition.runStart, upperBound: partition.runEnd)) {
                FastTextRowView(node: nodes[$0.index], context: context).equatable()
            }
        }
        ForEach(KeyedSlice(nodes: nodes, lowerBound: partition.runEnd, upperBound: nodes.count)) {
            NodeBodyView(node: nodes[$0.index], context: context)
        }
    }
}

/// Renders the children of a `List` or `Section`, using a single homogeneous
/// compile-time single-row `ForEach` when all children share a stateless row
/// shape, and `MixedListChildrenView` otherwise.
struct ListChildrenView: View {
    let nodes: [Node]
    let context: RenderContext

    @ViewBuilder var body: some View {
        let partition = FastListNode.partition(nodes, theme: context.theme)
        if partition.isHomogeneous {
            let indices = KeyedIndices(nodes: nodes)
            switch partition.runKind {
            case .linkedTwoTextRows:
                ForEach(indices) { FastTwoTextLinkedRowView(node: nodes[$0.index], context: context).equatable() }
            case .linkedHeaderTwoBodySwipeRows:
                if FastListNode.allSplitHeadersUnboundedTail(nodes, range: 0..<nodes.count, context: context) {
                    ForEach(indices) { FastBareDateInboxRowView(node: nodes[$0.index], context: context).equatable() }
                } else {
                    ForEach(indices) { FastInboxRowView(node: nodes[$0.index], context: context).equatable() }
                }
            case .styledCardHeaderTwoBodySwipeRows:
                if FastListNode.allSplitHeadersUnboundedTail(nodes, range: 0..<nodes.count, context: context) {
                    switch FastListNode.styledCardSurfaceKind(nodes, range: 0..<nodes.count, theme: context.theme) {
                    case .noBackground:
                        ForEach(indices) { FastStyledNoBgInboxRowView(node: nodes[$0.index], context: context).equatable() }
                    case .paddedBackground:
                        ForEach(indices) { FastStyledPaddedInboxRowView(node: nodes[$0.index], context: context).equatable() }
                    case .clipped:
                        ForEach(indices) { FastStyledInboxRowView(node: nodes[$0.index], context: context).equatable() }
                    }
                } else {
                    ForEach(indices) { FastStyledInboxRowView(node: nodes[$0.index], context: context).equatable() }
                }
            case .unrolledTextRows:
                ForEach(indices) { FastTextRowView(node: nodes[$0.index], context: context).equatable() }
            case .general:
                ForEach(indices) { ListRowNodeView(node: nodes[$0.index], context: context) }
            }
        } else {
            MixedListChildrenView(nodes: nodes, context: context, partition: partition, rows: true)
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

enum StackNodeView {
    @MainActor @ViewBuilder static func view(node: Node, context: RenderContext) -> some View {
        let children = node.children
        if !node.props.isEmpty && node.props["axis"] == "horizontal" {
            horizontalStack(node: node, children: children, context: context)
        } else {
            verticalStack(children: children, context: context)
        }
    }

    @MainActor @ViewBuilder private static func horizontalStack(node: Node, children: [Node], context: RenderContext) -> some View {
        if let headerKind = FastListNode.splitHeaderKind(node, theme: context.theme) {
            switch headerKind {
            case .plain:
                EquatableSplitHeaderView(header: node, context: context).equatable()
            case .withPill:
                EquatablePillSplitHeaderView(header: node, context: context).equatable()
            }
        } else if FastListNode.allTextOrDate(children, count: children.count) {
            RowNodeView.unrolledTextHStack(nodes: children, count: children.count, context: context)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                ForEach(KeyedIndices(nodes: children)) { NodeBodyView(node: children[$0.index], context: context) }
            }
        }
    }

    @MainActor @ViewBuilder private static func verticalStack(children: [Node], context: RenderContext) -> some View {
        if FastListNode.allTextOrDate(children, count: children.count) {
            RowNodeView.unrolledTextVStack(nodes: children, count: children.count, context: context)
        } else {
            let partition = FastListNode.partition(children, theme: context.theme)
            if partition.isHomogeneous {
                let indices = KeyedIndices(nodes: children)
                switch partition.runKind {
                case .linkedTwoTextRows:
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(indices) { FastTwoTextLinkedRowView(node: children[$0.index], context: context).equatable() }
                    }
                case .linkedHeaderTwoBodySwipeRows:
                    if FastListNode.allSplitHeadersUnboundedTail(children, range: 0..<children.count, context: context) {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(indices) { FastBareDateInboxRowView(node: children[$0.index], context: context).equatable() }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(indices) { FastInboxRowView(node: children[$0.index], context: context).equatable() }
                        }
                    }
                case .styledCardHeaderTwoBodySwipeRows:
                    if FastListNode.allSplitHeadersUnboundedTail(children, range: 0..<children.count, context: context) {
                        switch FastListNode.styledCardSurfaceKind(children, range: 0..<children.count, theme: context.theme) {
                        case .noBackground:
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(indices) { FastStyledNoBgInboxRowView(node: children[$0.index], context: context).equatable() }
                            }
                        case .paddedBackground:
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(indices) { FastStyledPaddedInboxRowView(node: children[$0.index], context: context).equatable() }
                            }
                        case .clipped:
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(indices) { FastStyledInboxRowView(node: children[$0.index], context: context).equatable() }
                            }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(indices) { FastStyledInboxRowView(node: children[$0.index], context: context).equatable() }
                        }
                    }
                case .unrolledTextRows:
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(indices) { FastTextRowView(node: children[$0.index], context: context).equatable() }
                    }
                case .general:
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(indices) { NodeBodyView(node: children[$0.index], context: context) }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    MixedListChildrenView(nodes: children, context: context, partition: partition)
                }
            }
        }
    }
}
