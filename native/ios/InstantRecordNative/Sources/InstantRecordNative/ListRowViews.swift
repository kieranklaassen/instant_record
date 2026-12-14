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

struct KeyedSlice: RandomAccessCollection {
    let nodes: [Node]
    let lowerBound: Int
    let upperBound: Int

    var startIndex: Int { lowerBound }
    var endIndex: Int { upperBound }

    subscript(position: Int) -> KeyedIndex {
        KeyedIndex.make(nodes[position], at: position)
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
        case unrolledTextRows
        case general
    }

    struct VerticalPartition: Equatable, Sendable {
        let runKind: VerticalListKind
        let runStart: Int
        let runEnd: Int
        let isHomogeneous: Bool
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
    static func isCardBoxWith(_ rawWith: String) -> Bool {
        guard !rawWith.isEmpty else { return false }
        let parsed = ParsedStyle.of(rawWith)
        return !parsed.hasMotion && parsed.boxSpec?.isCardBox == true
    }

    @inline(__always)
    static func isCardBoxRow(_ node: Node) -> Bool {
        let rawWith = node.props.isEmpty ? "" : (node.props["with"] ?? "")
        return isCardBoxWith(rawWith)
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

    /// Classifies a single `row` node into its fastest concrete stateless view kind.
    static func classifyRow(_ row: Node, theme: Theme) -> VerticalListKind {
        guard row.kind == "row" else { return .general }
        let rawWith = row.props.isEmpty ? "" : (row.props["with"] ?? "")
        let c = row.children
        if rawWith.isEmpty {
            let hasLink = !row.props.isEmpty && !(row.props["link"] ?? "").isEmpty
            if hasLink {
                if c.count == 2 && isTextOrDate(c[0]) && isTextOrDate(c[1]) {
                    return .linkedTwoTextRows
                }
                if c.count == 4
                    && splitHeaderKind(c[0], theme: theme) == .plain
                    && isTextOrDate(c[1])
                    && isTextOrDate(c[2])
                    && isTrailingIconSwipe(c[3]) {
                    return .linkedHeaderTwoBodySwipeRows
                }
            }
            if c.count >= 1 && allTextOrDate(c, count: c.count) {
                return .unrolledTextRows
            }
            return .general
        } else {
            guard c.count == 4,
                  !(row.props["link"] ?? "").isEmpty,
                  isCardBoxWith(rawWith),
                  splitHeaderKind(c[0], theme: theme) == .withPill,
                  isTextOrDate(c[1]),
                  isTextOrOpacityText(c[2]),
                  isTrailingIconSwipe(c[3]) else {
                return .general
            }
            return .styledCardHeaderTwoBodySwipeRows
        }
    }

    /// True when an unmodified `row` is purely stateless (safe to wrap in `.equatable()`
    /// inside `NodeBodyView` even if its swipe/header layout doesn't match a specialized row).
    static func isStatelessUnmodifiedRow(_ row: Node, theme: Theme) -> Bool {
        guard row.kind == "row", isUnmodified(row) else { return false }
        let c = row.children
        let scan = RowNodeView.scanSwipes(c)
        guard scan.interleaved == nil else { return false }
        if allTextOrDate(c, count: scan.contentPrefixCount) { return true }
        if scan.contentPrefixCount == 3,
           splitHeaderKind(c[0], theme: theme) != nil,
           isTextOrDate(c[1]),
           isTextOrOpacityText(c[2]) {
            return true
        }
        return false
    }

    /// True only when a node carries zero `@State` (directly or in descendants),
    /// so placing it in the trailing `ForEach` after a fast row run can never reset
    /// `@State` if the fast row run later shrinks to empty.
    private static func isSafeTrailing(_ node: Node, rowKind: VerticalListKind, theme: Theme) -> Bool {
        if rowKind != .general { return true }
        switch node.kind {
        case "text", "date":
            return isTextOrDate(node)
        case "spacer":
            return isPlainSpacer(node)
        case "image":
            return isTintedImage(node, theme: theme)
        case "more":
            return isUnmodified(node)
        default:
            return false
        }
    }

    /// Partitions a vertical child array into `[leading, fastRun, trailing]`.
    /// Any potentially stateful node (`swift`, `field`, `web`, `write`, `section`,
    /// motion-styled, etc.) is guaranteed to stay in `leading` so its SwiftUI
    /// structural identity and `@State` never move between `ForEach` slots.
    static func partition(_ children: [Node], theme: Theme) -> VerticalPartition {
        let count = children.count
        guard count > 0 else {
            return VerticalPartition(runKind: .general, runStart: 0, runEnd: 0, isHomogeneous: false)
        }

        // Fast homogeneous check when the first child is a fast row.
        let firstKind = classifyRow(children[0], theme: theme)
        if firstKind != .general {
            var allMatch = true
            switch firstKind {
            case .linkedTwoTextRows:
                for i in 1..<count where !isLinkedTwoTextRow(children[i]) { allMatch = false; break }
            case .linkedHeaderTwoBodySwipeRows:
                for i in 1..<count where !isLinkedHeaderTwoBodySwipeRow(children[i], theme: theme) { allMatch = false; break }
            case .styledCardHeaderTwoBodySwipeRows:
                for i in 1..<count where !isStyledCardHeaderTwoBodySwipeRow(children[i], theme: theme) { allMatch = false; break }
            case .unrolledTextRows:
                for i in 1..<count where classifyRow(children[i], theme: theme) != .unrolledTextRows { allMatch = false; break }
            case .general:
                allMatch = false
            }
            if allMatch {
                return VerticalPartition(runKind: firstKind, runStart: 0, runEnd: count, isHomogeneous: true)
            }
        }

        // Scan backwards from the end, stopping at the last potentially stateful node.
        // Pick the longest contiguous run of a single fast row kind strictly after it.
        var bestKind: VerticalListKind = .general
        var bestStart = count
        var bestEnd = count
        var curKind: VerticalListKind = .general
        var curEnd = count

        var i = count - 1
        while i >= 0 {
            let child = children[i]
            let kind = classifyRow(child, theme: theme)
            if !isSafeTrailing(child, rowKind: kind, theme: theme) {
                break
            }
            if kind != .general {
                if kind == curKind {
                    // Extend current run backwards.
                } else {
                    curKind = kind
                    curEnd = i + 1
                }
                let runLen = curEnd - i
                if runLen > bestEnd - bestStart {
                    bestKind = curKind
                    bestStart = i
                    bestEnd = curEnd
                }
            } else {
                curKind = .general
                curEnd = i
            }
            i -= 1
        }

        if bestKind != .general {
            return VerticalPartition(runKind: bestKind, runStart: bestStart, runEnd: bestEnd, isHomogeneous: false)
        }
        return VerticalPartition(runKind: .general, runStart: count, runEnd: count, isHomogeneous: false)
    }

    static func classifyVertical(_ children: [Node], theme: Theme) -> VerticalListKind {
        let p = partition(children, theme: theme)
        return p.isHomogeneous ? p.runKind : .general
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
            ForEach(KeyedSlice(nodes: nodes, lowerBound: partition.runStart, upperBound: partition.runEnd)) {
                FastInboxRowView(node: nodes[$0.index], context: context).equatable()
            }
        case .styledCardHeaderTwoBodySwipeRows:
            ForEach(KeyedSlice(nodes: nodes, lowerBound: partition.runStart, upperBound: partition.runEnd)) {
                FastStyledInboxRowView(node: nodes[$0.index], context: context).equatable()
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
                ForEach(indices) { FastInboxRowView(node: nodes[$0.index], context: context).equatable() }
            case .styledCardHeaderTwoBodySwipeRows:
                ForEach(indices) { FastStyledInboxRowView(node: nodes[$0.index], context: context).equatable() }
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
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(indices) { FastInboxRowView(node: children[$0.index], context: context).equatable() }
                    }
                case .styledCardHeaderTwoBodySwipeRows:
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(indices) { FastStyledInboxRowView(node: children[$0.index], context: context).equatable() }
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
