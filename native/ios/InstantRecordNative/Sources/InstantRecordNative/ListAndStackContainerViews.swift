import SwiftUI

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
            if context.lineLimit == nil && partition.allSplitHeadersUnbounded {
                ForEach(slice) { FastBareDateInboxRowView(node: nodes[$0.index], context: context).equatable() }
            } else {
                ForEach(slice) { FastInboxRowView(node: nodes[$0.index], context: context).equatable() }
            }
        case .styledCardHeaderTwoBodySwipeRows:
            let slice = KeyedSlice(nodes: nodes, lowerBound: partition.runStart, upperBound: partition.runEnd)
            if context.lineLimit == nil && partition.allSplitHeadersUnbounded {
                switch partition.styledSurface {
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
                if context.lineLimit == nil && partition.allSplitHeadersUnbounded {
                    ForEach(indices) { FastBareDateInboxRowView(node: nodes[$0.index], context: context).equatable() }
                } else {
                    ForEach(indices) { FastInboxRowView(node: nodes[$0.index], context: context).equatable() }
                }
            case .styledCardHeaderTwoBodySwipeRows:
                if context.lineLimit == nil && partition.allSplitHeadersUnbounded {
                    switch partition.styledSurface {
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
                    if context.lineLimit == nil && partition.allSplitHeadersUnbounded {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(indices) { FastBareDateInboxRowView(node: children[$0.index], context: context).equatable() }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(indices) { FastInboxRowView(node: children[$0.index], context: context).equatable() }
                        }
                    }
                case .styledCardHeaderTwoBodySwipeRows:
                    if context.lineLimit == nil && partition.allSplitHeadersUnbounded {
                        switch partition.styledSurface {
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
