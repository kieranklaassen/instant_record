import SwiftUI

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

extension FastListNode {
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
