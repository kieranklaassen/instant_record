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

    static func bareTextOrDate(_ node: Node, context: RenderContext) -> Text {
        let rawWith = node.props.isEmpty ? "" : (node.props["with"] ?? "")
        if rawWith.isEmpty {
            if node.kind == "date" {
                return DateNodeStyle.view(node: node, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch)
            }
            return TextNodeStyle.resolve(node: node, styled: "", renderTheme: context.renderTheme).words
        }
        let parsed = ParsedStyle.of(rawWith)
        if node.kind == "date" {
            return DateNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch).words
        }
        return TextNodeStyle.resolve(node: node, styled: "", parsedWith: parsed, consume: true, renderTheme: context.renderTheme).words
    }

    static func pillText(_ node: Node, context: RenderContext) -> some View {
        let rawWith = node.props["with"] ?? ""
        let parsed = ParsedStyle.of(rawWith)
        let resolved: TextNodeStyle.Resolved = node.kind == "date"
            ? DateNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch)
            : TextNodeStyle.resolve(node: node, styled: "", parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
        let boxSpec = parsed.textTailBoxSpec!
        return TextNodeStyle.render(resolved, lineLimit: context.lineLimit)
            .padding(boxSpec.insets)
            .background(boxSpec.backgroundToken.flatMap { Modified.color($0, theme: context.theme) } ?? .clear)
            .clipShape(UnevenRoundedRectangle(cornerRadii: boxSpec.corner!, style: .continuous))
    }

    static func barePillText(_ node: Node, context: RenderContext) -> some View {
        let rawWith = node.props["with"] ?? ""
        let parsed = ParsedStyle.of(rawWith)
        let resolved: TextNodeStyle.Resolved = node.kind == "date"
            ? DateNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch)
            : TextNodeStyle.resolve(node: node, styled: "", parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
        let boxSpec = parsed.textTailBoxSpec!
        return resolved.words
            .padding(boxSpec.insets)
            .background(
                boxSpec.backgroundToken.flatMap { Modified.color($0, theme: context.theme) } ?? .clear,
                in: RoundedRectangle(cornerRadius: boxSpec.corner!.topLeading, style: .continuous)
            )
    }

    static func spokenTintedImage(_ node: Node, context: RenderContext) -> some View {
        let rawWith = node.props.isEmpty ? "" : (node.props["with"] ?? "")
        let parsed: ParsedStyle? = rawWith.isEmpty ? nil : ParsedStyle.of(rawWith)
        let resolved = ImageNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
        return ImageNodeStyle.renderSpokenTinted(resolved, color: resolved.color ?? context.renderTheme.ink)
    }

    static func tintedImage(_ node: Node, context: RenderContext) -> some View {
        let rawWith = node.props.isEmpty ? "" : (node.props["with"] ?? "")
        let parsed: ParsedStyle? = rawWith.isEmpty ? nil : ParsedStyle.of(rawWith)
        let resolved = ImageNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
        return ImageNodeStyle.renderTinted(resolved, color: resolved.color ?? context.renderTheme.ink)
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
        let allSplitHeadersUnbounded: Bool
        let styledSurface: StyledCardSurfaceKind

        init(
            runKind: VerticalListKind,
            runStart: Int,
            runEnd: Int,
            isHomogeneous: Bool,
            allSplitHeadersUnbounded: Bool = false,
            styledSurface: StyledCardSurfaceKind = .clipped
        ) {
            self.runKind = runKind
            self.runStart = runStart
            self.runEnd = runEnd
            self.isHomogeneous = isHomogeneous
            self.allSplitHeadersUnbounded = allSplitHeadersUnbounded
            self.styledSurface = styledSurface
        }
    }

    @inline(__always)
    static func propValue(_ props: [String: String], _ key: String) -> String? {
        let count = props.count
        if count == 0 { return nil }
        if count == 1 {
            let e = props[props.startIndex]
            return e.key == key ? e.value : nil
        }
        if count == 2 {
            let i0 = props.startIndex
            let e0 = props[i0]
            if e0.key == key { return e0.value }
            let e1 = props[props.index(after: i0)]
            return e1.key == key ? e1.value : nil
        }
        return props[key]
    }

    @inline(__always)
    static func isUnmodified(_ node: Node) -> Bool {
        (propValue(node.props, "with") ?? "").isEmpty
    }

    @inline(__always)
    static func isTextOrDate(_ node: Node) -> Bool {
        guard node.id.isEmpty, node.kind == "text" || node.kind == "date" else { return false }
        guard let rawWith = propValue(node.props, "with"), !rawWith.isEmpty else { return true }
        let parsed = ParsedStyle.of(rawWith)
        return !parsed.hasMotion && parsed.textTailStart == parsed.entries.count
    }

    @inline(__always)
    static func isTextOrOpacityText(_ node: Node) -> Bool {
        guard node.id.isEmpty, node.kind == "text" || node.kind == "date" else { return false }
        guard let rawWith = propValue(node.props, "with"), !rawWith.isEmpty else { return true }
        let parsed = ParsedStyle.of(rawWith)
        guard !parsed.hasMotion else { return false }
        if parsed.textTailStart == parsed.entries.count { return true }
        return parsed.textTailBoxSpec?.isOpacityLinesOnly == true
    }

    @inline(__always)
    static func isPillText(_ node: Node) -> Bool {
        guard node.id.isEmpty, node.kind == "text" || node.kind == "date" else { return false }
        guard let rawWith = propValue(node.props, "with"), !rawWith.isEmpty else { return false }
        let parsed = ParsedStyle.of(rawWith)
        return !parsed.hasMotion && parsed.textTailStart > 0 && parsed.textTailBoxSpec?.isPillBox == true
    }

    @inline(__always)
    static func isTintedImage(_ node: Node, theme: Theme) -> Bool {
        guard node.id.isEmpty, node.kind == "image" else { return false }
        guard let rawWith = propValue(node.props, "with"), !rawWith.isEmpty else { return true }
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
        let props = node.props
        if props.count == 1 {
            let e = props[props.startIndex]
            return e.key == "image" && !e.value.isEmpty
        }
        if props.count == 2 {
            let i0 = props.startIndex
            let e0 = props[i0]
            let e1 = props[props.index(after: i0)]
            if (e0.key == "edge" && e0.value == "leading") || (e1.key == "edge" && e1.value == "leading") {
                return false
            }
            if e0.key == "image" { return !e0.value.isEmpty }
            if e1.key == "image" { return !e1.value.isEmpty }
            return false
        }
        return props["edge"] != "leading" && !(props["image"] ?? "").isEmpty
    }

    @inline(__always)
    static func isCardBoxWith(_ rawWith: String) -> Bool {
        guard !rawWith.isEmpty else { return false }
        let parsed = ParsedStyle.of(rawWith)
        return !parsed.hasMotion && parsed.boxSpec?.isCardBox == true
    }

    @inline(__always)
    static func isCardBoxRow(_ node: Node) -> Bool {
        isCardBoxWith(propValue(node.props, "with") ?? "")
    }

    static func splitHeaderKind(_ node: Node, theme: Theme) -> SplitHeaderKind? {
        guard node.kind == "stack", node.id.isEmpty else { return nil }
        let props = node.props
        if props.count == 1 {
            let e = props[props.startIndex]
            guard e.key == "axis" && e.value == "horizontal" else { return nil }
        } else {
            guard isUnmodified(node), propValue(props, "axis") == "horizontal" else { return nil }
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

    @inline(__always)
    private static func rowLinkAndWith(_ props: [String: String]) -> (hasLink: Bool, rawWith: String) {
        let count = props.count
        if count == 0 { return (false, "") }
        if count == 1 {
            let e = props[props.startIndex]
            if e.key == "link" { return (!e.value.isEmpty, "") }
            if e.key == "with" { return (false, e.value) }
            return (false, "")
        }
        if count == 2 {
            let i0 = props.startIndex
            let e0 = props[i0]
            let e1 = props[props.index(after: i0)]
            let hasLink = (e0.key == "link" && !e0.value.isEmpty) || (e1.key == "link" && !e1.value.isEmpty)
            let rawWith = e0.key == "with" ? e0.value : (e1.key == "with" ? e1.value : "")
            return (hasLink, rawWith)
        }
        return (!(props["link"] ?? "").isEmpty, props["with"] ?? "")
    }

    static func isLinkedTwoTextRow(_ row: Node) -> Bool {
        guard row.kind == "row" else { return false }
        let (hasLink, rawWith) = rowLinkAndWith(row.props)
        guard hasLink, rawWith.isEmpty else { return false }
        let c = row.children
        return c.count == 2 && isTextOrDate(c[0]) && isTextOrDate(c[1])
    }

    static func isLinkedHeaderTwoBodySwipeRow(_ row: Node, theme: Theme) -> Bool {
        guard row.kind == "row" else { return false }
        let (hasLink, rawWith) = rowLinkAndWith(row.props)
        guard hasLink, rawWith.isEmpty else { return false }
        let c = row.children
        guard c.count == 4 else { return false }
        return splitHeaderKind(c[0], theme: theme) == .plain
            && isTextOrDate(c[1])
            && isTextOrDate(c[2])
            && isTrailingIconSwipe(c[3])
    }

    static func isStyledCardHeaderTwoBodySwipeRow(_ row: Node, theme: Theme) -> Bool {
        guard row.kind == "row" else { return false }
        let (hasLink, rawWith) = rowLinkAndWith(row.props)
        guard hasLink, isCardBoxWith(rawWith) else { return false }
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
        let (hasLink, rawWith) = rowLinkAndWith(row.props)
        let c = row.children
        if rawWith.isEmpty {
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
                  hasLink,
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

    /// True only when a node carries zero user-facing `@State` (directly or in
    /// descendants), so placing it in the trailing `ForEach` after a fast row run
    /// cannot lose user state if the fast row run later shrinks to empty.
    /// (`more` carries ephemeral visibility/query trigger state whose reset across
    /// a 0<->N fast-run transition is safe and preserves the MailboxScreen fast path.)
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

    @inline(__always)
    private static func isSplitHeaderUnbounded(_ h: [Node]) -> Bool {
        guard let last = h.last, !hasExplicitLines(last) else { return false }
        let count = h.count
        if count >= 4, h[0].kind == "image", Icons.spoken(h[0].text).isEmpty {
            return false
        }
        if count >= 4 {
            let beforeLast = h[count - 2]
            if beforeLast.kind != "spacer", hasExplicitLines(beforeLast) { return false }
        }
        return true
    }

    @inline(__always)
    private static func styledRowSurface(_ row: Node, theme: Theme) -> StyledCardSurfaceKind {
        let rawWith = propValue(row.props, "with") ?? ""
        guard let boxSpec = ParsedStyle.of(rawWith).boxSpec,
              boxSpec.insetsCoverCorner,
              boxSpec.hasUniformCorner else {
            return .clipped
        }
        let h = row.children[0].children
        let pillNode = h[h.count - 2]
        guard let pillBox = ParsedStyle.of(propValue(pillNode.props, "with") ?? "").textTailBoxSpec,
              pillBox.pillPaddingCoversCorner else {
            return .clipped
        }
        if h.count == 5, Icons.spoken(h[0].text).isEmpty {
            return .clipped
        }
        if let token = boxSpec.backgroundToken, Modified.color(token, theme: theme) != nil {
            return .paddedBackground
        }
        return .noBackground
    }

    @inline(__always)
    private static func combineSurface(_ a: StyledCardSurfaceKind, _ b: StyledCardSurfaceKind) -> StyledCardSurfaceKind {
        if a == .clipped || b == .clipped { return .clipped }
        if a == .paddedBackground || b == .paddedBackground { return .paddedBackground }
        return .noBackground
    }

    @inline(__always)
    private static func initialRunTraits(
        for row: Node,
        kind: VerticalListKind,
        theme: Theme
    ) -> (unbounded: Bool, surface: StyledCardSurfaceKind) {
        switch kind {
        case .linkedHeaderTwoBodySwipeRows:
            return (isSplitHeaderUnbounded(row.children[0].children), .clipped)
        case .styledCardHeaderTwoBodySwipeRows:
            let unbounded = isSplitHeaderUnbounded(row.children[0].children)
            return (unbounded, unbounded ? styledRowSurface(row, theme: theme) : .clipped)
        default:
            return (false, .clipped)
        }
    }

    @inline(__always)
    private static func updateRunTraits(
        for row: Node,
        kind: VerticalListKind,
        theme: Theme,
        unbounded: inout Bool,
        surface: inout StyledCardSurfaceKind
    ) {
        guard unbounded else { return }
        if !isSplitHeaderUnbounded(row.children[0].children) {
            unbounded = false
            surface = .clipped
        } else if kind == .styledCardHeaderTwoBodySwipeRows, surface != .clipped {
            surface = combineSurface(surface, styledRowSurface(row, theme: theme))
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
            var (allUnbounded, surface) = initialRunTraits(for: children[0], kind: firstKind, theme: theme)
            switch firstKind {
            case .linkedTwoTextRows:
                for i in 1..<count where !isLinkedTwoTextRow(children[i]) { allMatch = false; break }
            case .linkedHeaderTwoBodySwipeRows:
                for i in 1..<count {
                    let row = children[i]
                    if !isLinkedHeaderTwoBodySwipeRow(row, theme: theme) { allMatch = false; break }
                    updateRunTraits(for: row, kind: firstKind, theme: theme, unbounded: &allUnbounded, surface: &surface)
                }
            case .styledCardHeaderTwoBodySwipeRows:
                for i in 1..<count {
                    let row = children[i]
                    if !isStyledCardHeaderTwoBodySwipeRow(row, theme: theme) { allMatch = false; break }
                    updateRunTraits(for: row, kind: firstKind, theme: theme, unbounded: &allUnbounded, surface: &surface)
                }
            case .unrolledTextRows:
                for i in 1..<count where classifyRow(children[i], theme: theme) != .unrolledTextRows { allMatch = false; break }
            case .general:
                allMatch = false
            }
            if allMatch {
                return VerticalPartition(
                    runKind: firstKind,
                    runStart: 0,
                    runEnd: count,
                    isHomogeneous: true,
                    allSplitHeadersUnbounded: allUnbounded,
                    styledSurface: surface
                )
            }
        }

        // Scan backwards from the end, stopping at the last potentially stateful node.
        // Pick the longest contiguous run of a single fast row kind strictly after it.
        var bestKind: VerticalListKind = .general
        var bestStart = count
        var bestEnd = count
        var bestUnbounded = false
        var bestSurface: StyledCardSurfaceKind = .clipped
        var curKind: VerticalListKind = .general
        var curEnd = count
        var curUnbounded = false
        var curSurface: StyledCardSurfaceKind = .clipped

        var i = count - 1
        while i >= 0 {
            let child = children[i]
            let kind = classifyRow(child, theme: theme)
            if !isSafeTrailing(child, rowKind: kind, theme: theme) {
                break
            }
            if kind != .general {
                if kind == curKind {
                    updateRunTraits(for: child, kind: kind, theme: theme, unbounded: &curUnbounded, surface: &curSurface)
                } else {
                    curKind = kind
                    curEnd = i + 1
                    (curUnbounded, curSurface) = initialRunTraits(for: child, kind: kind, theme: theme)
                }
                let runLen = curEnd - i
                if runLen > bestEnd - bestStart {
                    bestKind = curKind
                    bestStart = i
                    bestEnd = curEnd
                    bestUnbounded = curUnbounded
                    bestSurface = curSurface
                }
            } else {
                curKind = .general
                curEnd = i
            }
            i -= 1
        }

        if bestKind != .general {
            return VerticalPartition(
                runKind: bestKind,
                runStart: bestStart,
                runEnd: bestEnd,
                isHomogeneous: false,
                allSplitHeadersUnbounded: bestUnbounded,
                styledSurface: bestSurface
            )
        }
        return VerticalPartition(runKind: .general, runStart: count, runEnd: count, isHomogeneous: false)
    }

    enum StyledCardSurfaceKind: Equatable, Sendable {
        case noBackground
        case paddedBackground
        case clipped
    }

    static func hasExplicitLines(_ node: Node) -> Bool {
        let props = node.props
        if props.isEmpty { return false }
        if props.count == 1 {
            let e = props[props.startIndex]
            if e.key == "lines" { return true }
            if e.key == "with", !e.value.isEmpty { return ParsedStyle.of(e.value).scan.lines }
            return false
        }
        if props.count == 2 {
            let i0 = props.startIndex
            let e0 = props[i0]
            let e1 = props[props.index(after: i0)]
            if e0.key == "lines" || e1.key == "lines" { return true }
            if e0.key == "with", !e0.value.isEmpty { return ParsedStyle.of(e0.value).scan.lines }
            if e1.key == "with", !e1.value.isEmpty { return ParsedStyle.of(e1.value).scan.lines }
            return false
        }
        if props["lines"] != nil { return true }
        if let rawWith = props["with"], !rawWith.isEmpty, ParsedStyle.of(rawWith).scan.lines {
            return true
        }
        return false
    }

    static func styledCardSurfaceKind(_ nodes: [Node], range: Range<Int>, theme: Theme) -> StyledCardSurfaceKind {
        var surface: StyledCardSurfaceKind = .noBackground
        for index in range {
            surface = combineSurface(surface, styledRowSurface(nodes[index], theme: theme))
            if surface == .clipped { return .clipped }
        }
        return surface
    }

    static func allSplitHeadersUnboundedTail(_ nodes: [Node], range: Range<Int>, context: RenderContext) -> Bool {
        guard context.lineLimit == nil else { return false }
        for index in range where !isSplitHeaderUnbounded(nodes[index].children[0].children) {
            return false
        }
        return true
    }

    static func classifyVertical(_ children: [Node], theme: Theme) -> VerticalListKind {
        let p = partition(children, theme: theme)
        return p.isHomogeneous ? p.runKind : .general
    }
}
