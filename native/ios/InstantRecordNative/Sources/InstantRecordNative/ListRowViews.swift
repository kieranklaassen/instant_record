import SwiftUI

/// Concrete zero-branch leaf builders shared by fast unrolled containers.
/// All style resolution delegates to `TextNodeStyle`, `DateNodeStyle`,
/// `ImageNodeStyle`, and `ModifiedLeafStyle` so there is a single source of truth.
@MainActor
enum FastLeaf {
    static func textOrDate(_ node: Node, context: RenderContext) -> some View {
        let resolved: TextNodeStyle.Resolved
        let rawWith = node.props.isEmpty ? "" : (node.props["with"] ?? "")
        if rawWith.isEmpty {
            if node.kind == "date" {
                resolved = TextNodeStyle.Resolved(
                    words: DateNodeStyle.view(node: node, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch),
                    lines: nil,
                    consumedCount: 0
                )
            } else {
                resolved = TextNodeStyle.resolve(node: node, styled: "", renderTheme: context.renderTheme)
            }
        } else {
            let parsed = ParsedStyle.of(rawWith)
            if node.kind == "date" {
                resolved = DateNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch)
            } else {
                resolved = TextNodeStyle.resolve(node: node, styled: "", parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
            }
        }
        return TextNodeStyle.render(resolved, lineLimit: context.lineLimit)
    }

    static func textOrOpacity(_ node: Node, context: RenderContext) -> some View {
        let rawWith = node.props.isEmpty ? "" : (node.props["with"] ?? "")
        if rawWith.isEmpty {
            let resolved: TextNodeStyle.Resolved = node.kind == "date"
                ? TextNodeStyle.Resolved(
                    words: DateNodeStyle.view(node: node, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch),
                    lines: nil,
                    consumedCount: 0
                )
                : TextNodeStyle.resolve(node: node, styled: "", renderTheme: context.renderTheme)
            return resolved.words.opacity(1).lineLimit(resolved.lines ?? context.lineLimit)
        }
        let parsed = ParsedStyle.of(rawWith)
        let resolved: TextNodeStyle.Resolved = node.kind == "date"
            ? DateNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch)
            : TextNodeStyle.resolve(node: node, styled: "", parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
        if let boxSpec = parsed.textTailBoxSpec, resolved.consumedCount == parsed.textTailStart {
            let effectiveLines: Int? = if let innerLines = resolved.lines { innerLines } else if let boxLines = boxSpec.lines { boxLines } else { context.lineLimit }
            return resolved.words.opacity(boxSpec.opacity).lineLimit(effectiveLines)
        }
        return resolved.words.opacity(1).lineLimit(resolved.lines ?? context.lineLimit)
    }

    static func pillText(_ node: Node, context: RenderContext) -> some View {
        let rawWith = node.props["with"] ?? ""
        let parsed = ParsedStyle.of(rawWith)
        let resolved: TextNodeStyle.Resolved = node.kind == "date"
            ? DateNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch)
            : TextNodeStyle.resolve(node: node, styled: "", parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
        let boxSpec = parsed.textTailBoxSpec!
        return TextNodeStyle.render(resolved, lineLimit: context.lineLimit)
            .modifier(FlatPillBox(
                insets: boxSpec.insets,
                background: boxSpec.backgroundToken.flatMap { Modified.color($0, theme: context.theme) } ?? .clear,
                corner: boxSpec.corner!
            ))
    }

    static func tintedImage(_ node: Node, context: RenderContext) -> some View {
        let rawWith = node.props.isEmpty ? "" : (node.props["with"] ?? "")
        let parsed: ParsedStyle? = rawWith.isEmpty ? nil : ParsedStyle.of(rawWith)
        let resolved = ImageNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
        return ImageNodeStyle.renderTinted(resolved, color: resolved.color ?? context.renderTheme.ink)
    }

    static func cardBox(for node: Node, theme: Theme) -> FlatCardBox {
        let boxSpec = ParsedStyle.of(node.props["with"] ?? "").boxSpec!
        return FlatCardBox(
            insets: boxSpec.insets,
            background: boxSpec.backgroundToken.flatMap { Modified.color($0, theme: theme) } ?? .clear,
            corner: boxSpec.corner!,
            opacity: boxSpec.opacity,
            badge: boxSpec.badge
        )
    }
}

/// Conservative statelessness and structural classifiers for fast unrolled
/// stacks and lists. Any child with an explicit `id`, a stateful/interactive
/// kind (`field`, `swift`, `web`, `more`, `search-bar`, etc.), or a motion /
/// lifecycle / non-consumed `with` modifier stays on `ForEach`.
@MainActor
enum FastListNode {
    static let maxUnrolledChildren = 5

    enum SplitHeaderKind: Equatable, Sendable {
        case plain
        case withPill
    }

    enum VerticalListKind: Equatable, Sendable {
        case linkedTwoTextRows
        case linkedHeaderTwoBodySwipeRows
        case styledCardHeaderTwoBodySwipeRows
        case general
    }

    @inline(__always)
    static func isUnmodified(_ node: Node) -> Bool {
        node.props.isEmpty || (node.props["with"] ?? "").isEmpty
    }

    @inline(__always)
    static func isTextOrDate(_ node: Node) -> Bool {
        guard node.id.isEmpty, node.kind == "text" || node.kind == "date" else { return false }
        let rawWith = node.props.isEmpty ? "" : (node.props["with"] ?? "")
        if rawWith.isEmpty { return true }
        let parsed = ParsedStyle.of(rawWith)
        return !parsed.hasMotion && parsed.textTailStart == parsed.entries.count
    }

    @inline(__always)
    static func isTextOrOpacityText(_ node: Node) -> Bool {
        guard node.id.isEmpty, node.kind == "text" || node.kind == "date" else { return false }
        let rawWith = node.props.isEmpty ? "" : (node.props["with"] ?? "")
        if rawWith.isEmpty { return true }
        let parsed = ParsedStyle.of(rawWith)
        guard !parsed.hasMotion else { return false }
        if parsed.textTailStart == parsed.entries.count { return true }
        return parsed.textTailBoxSpec?.isOpacityLinesOnly == true
    }

    @inline(__always)
    static func isPillText(_ node: Node) -> Bool {
        guard node.id.isEmpty, node.kind == "text" || node.kind == "date" else { return false }
        let rawWith = node.props.isEmpty ? "" : (node.props["with"] ?? "")
        guard !rawWith.isEmpty else { return false }
        let parsed = ParsedStyle.of(rawWith)
        return !parsed.hasMotion && parsed.textTailStart > 0 && parsed.textTailBoxSpec?.isPillBox == true
    }

    @inline(__always)
    static func isTintedImage(_ node: Node, theme: Theme) -> Bool {
        guard node.id.isEmpty, node.kind == "image" else { return false }
        let rawWith = node.props.isEmpty ? "" : (node.props["with"] ?? "")
        if rawWith.isEmpty { return true }
        let parsed = ParsedStyle.of(rawWith)
        guard !parsed.hasMotion, parsed.entries.count == 1, parsed.entries[0].name == "color" else { return false }
        return Modified.color(parsed.entries[0].value, theme: theme) != nil
    }

    @inline(__always)
    static func isPlainSpacer(_ node: Node) -> Bool {
        node.id.isEmpty && node.kind == "spacer" && isUnmodified(node)
    }

    @inline(__always)
    static func isTrailingIconSwipe(_ node: Node) -> Bool {
        guard node.kind == "swipe", !node.props.isEmpty else { return false }
        return node.props["edge"] != "leading" && !(node.props["image"] ?? "").isEmpty
    }

    @inline(__always)
    static func isCardBoxRow(_ node: Node) -> Bool {
        let rawWith = node.props.isEmpty ? "" : (node.props["with"] ?? "")
        guard !rawWith.isEmpty else { return false }
        let parsed = ParsedStyle.of(rawWith)
        return !parsed.hasMotion && parsed.boxSpec?.isCardBox == true
    }

    static func splitHeaderKind(_ node: Node, theme: Theme) -> SplitHeaderKind? {
        guard node.kind == "stack", node.id.isEmpty, isUnmodified(node), node.props["axis"] == "horizontal" else {
            return nil
        }
        let c = node.children
        switch c.count {
        case 3:
            return isTextOrDate(c[0]) && isPlainSpacer(c[1]) && isTextOrDate(c[2]) ? .plain : nil
        case 4:
            if isTintedImage(c[0], theme: theme) && isTextOrDate(c[1]) && isPlainSpacer(c[2]) && isTextOrDate(c[3]) {
                return .plain
            }
            if isTextOrDate(c[0]) && isPlainSpacer(c[1]) && isPillText(c[2]) && isTextOrDate(c[3]) {
                return .withPill
            }
            return nil
        case 5:
            return isTintedImage(c[0], theme: theme) && isTextOrDate(c[1]) && isPlainSpacer(c[2]) && isPillText(c[3]) && isTextOrDate(c[4]) ? .withPill : nil
        default:
            return nil
        }
    }

    static func allTextOrDate(_ nodes: [Node], count: Int) -> Bool {
        guard count >= 0, count <= maxUnrolledChildren else { return false }
        for i in 0..<count where !isTextOrDate(nodes[i]) { return false }
        return true
    }

    static func isLinkedTwoTextRow(_ row: Node) -> Bool {
        guard row.kind == "row", isUnmodified(row), !(row.props["link"] ?? "").isEmpty else { return false }
        let c = row.children
        return c.count == 2 && isTextOrDate(c[0]) && isTextOrDate(c[1])
    }

    static func isLinkedHeaderTwoBodySwipeRow(_ row: Node, theme: Theme) -> Bool {
        guard row.kind == "row", isUnmodified(row), !(row.props["link"] ?? "").isEmpty else { return false }
        let c = row.children
        guard c.count == 4 else { return false }
        return splitHeaderKind(c[0], theme: theme) == .plain
            && isTextOrDate(c[1])
            && isTextOrDate(c[2])
            && isTrailingIconSwipe(c[3])
    }

    static func isStyledCardHeaderTwoBodySwipeRow(_ row: Node, theme: Theme) -> Bool {
        guard row.kind == "row", !(row.props["link"] ?? "").isEmpty, isCardBoxRow(row) else { return false }
        let c = row.children
        guard c.count == 4 else { return false }
        return splitHeaderKind(c[0], theme: theme) == .withPill
            && isTextOrDate(c[1])
            && isTextOrOpacityText(c[2])
            && isTrailingIconSwipe(c[3])
    }

    static func classifyVertical(_ children: [Node], theme: Theme) -> VerticalListKind {
        guard let first = children.first, first.kind == "row" else { return .general }
        if isLinkedTwoTextRow(first) {
            for i in 1..<children.count where !isLinkedTwoTextRow(children[i]) { return .general }
            return .linkedTwoTextRows
        }
        if isLinkedHeaderTwoBodySwipeRow(first, theme: theme) {
            for i in 1..<children.count where !isLinkedHeaderTwoBodySwipeRow(children[i], theme: theme) { return .general }
            return .linkedHeaderTwoBodySwipeRows
        }
        if isStyledCardHeaderTwoBodySwipeRow(first, theme: theme) {
            for i in 1..<children.count where !isStyledCardHeaderTwoBodySwipeRow(children[i], theme: theme) { return .general }
            return .styledCardHeaderTwoBodySwipeRows
        }
        return .general
    }
}

// MARK: - Homogeneous fast row views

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

struct FastTwoTextLinkedRowView: View {
    let node: Node
    let context: RenderContext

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
            EquatableSwipeIconButtonView(node: c[3], context: context).equatable()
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
        NavigationLink(value: Route(node.props["link"] ?? "", node.params)) {
            VStack(alignment: .leading, spacing: 3) {
                EquatablePillSplitHeaderView(header: c[0], context: context).equatable()
                FastLeaf.textOrDate(c[1], context: context)
                FastLeaf.textOrOpacity(c[2], context: context)
            }
            .accessibilityElement(children: .combine)
        }
        .accessibilityIdentifier(node.id)
        .swipeActions(edge: .trailing) {
            EquatableSwipeIconButtonView(node: c[3], context: context).equatable()
        }
        .modifier(FastLeaf.cardBox(for: node, theme: context.theme))
    }
}

// MARK: - General RowNodeView and StackNodeView with unrolled stateless containers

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

    @MainActor @ViewBuilder fileprivate static func unrolledTextVStack(nodes: [Node], count: Int, context: RenderContext) -> some View {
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
            SwipeButtonStyle.view(node: nodes[edge.first], context: context)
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
            let indices = KeyedIndices(nodes: children)
            switch FastListNode.classifyVertical(children, theme: context.theme) {
            case .linkedTwoTextRows:
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(indices) { FastTwoTextLinkedRowView(node: children[$0.index], context: context) }
                }
            case .linkedHeaderTwoBodySwipeRows:
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(indices) { FastInboxRowView(node: children[$0.index], context: context).equatable() }
                }
            case .styledCardHeaderTwoBodySwipeRows:
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(indices) { FastStyledInboxRowView(node: children[$0.index], context: context).equatable() }
                }
            case .general:
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(indices) { NodeBodyView(node: children[$0.index], context: context) }
                }
            }
        }
    }
}
