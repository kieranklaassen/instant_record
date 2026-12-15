import SwiftUI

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

    enum StyledCardSurfaceKind: Equatable, Sendable {
        case noBackground
        case paddedBackground
        case clipped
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
    static func rowLinkAndWith(_ props: [String: String]) -> (hasLink: Bool, rawWith: String) {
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
}
