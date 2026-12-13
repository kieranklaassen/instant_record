import SwiftUI

/// Pre-parsed and pre-scanned representation of a `with` modifier string,
/// cached by raw string on the main actor so repeated rows in a list pay
/// parse, scan, and fast-path matching cost once instead of per node per pass.
struct ParsedStyle {
    struct Scan {
        var font = false
        var design = false
        var color = false
        var lines = false
        var face: String?
        var hasMotion = false
    }

    struct BoxSpec {
        let insets: EdgeInsets
        let backgroundToken: String?
        let corner: RectangleCornerRadii?
        let opacity: Double
        let lines: Int??
        let badge: String?

        static func match(_ list: ArraySlice<(name: String, value: String)>) -> BoxSpec? {
            guard !list.isEmpty else { return nil }
            var stage = 0
            var top: CGFloat = 0
            var leading: CGFloat = 0
            var bottom: CGFloat = 0
            var trailing: CGFloat = 0
            var backgroundToken: String?
            var corner: RectangleCornerRadii?
            var opacity: Double = 1
            var lines: Int??
            var badge: String?

            for one in list {
                switch one.name {
                case "padding":
                    guard stage <= 1, let n = Modified.number(one.value) else { return nil }
                    stage = 1
                    top += n; leading += n; bottom += n; trailing += n
                case "padding-x":
                    guard stage <= 1, let n = Modified.number(one.value) else { return nil }
                    stage = 1
                    leading += n; trailing += n
                case "padding-y":
                    guard stage <= 1, let n = Modified.number(one.value) else { return nil }
                    stage = 1
                    top += n; bottom += n
                case "padding-top":
                    guard stage <= 1, let n = Modified.number(one.value) else { return nil }
                    stage = 1
                    top += n
                case "padding-bottom":
                    guard stage <= 1, let n = Modified.number(one.value) else { return nil }
                    stage = 1
                    bottom += n
                case "background":
                    guard stage < 2 else { return nil }
                    stage = 2
                    backgroundToken = one.value
                case "corner":
                    guard stage < 3 else { return nil }
                    stage = 3
                    corner = Modified.cornerRadii(one.value)
                case "opacity":
                    guard stage < 4 else { return nil }
                    stage = 4
                    opacity = Modified.opacity(one.value)
                case "lines":
                    guard stage < 5 else { return nil }
                    stage = 5
                    lines = .some(Int(one.value))
                case "badge":
                    guard stage < 6 else { return nil }
                    stage = 6
                    badge = one.value
                default:
                    return nil
                }
            }

            return BoxSpec(
                insets: EdgeInsets(top: top, leading: leading, bottom: bottom, trailing: trailing),
                backgroundToken: backgroundToken,
                corner: corner,
                opacity: opacity,
                lines: lines,
                badge: badge
            )
        }

        @MainActor
        func resolve(theme: Theme) -> StyledBox {
            StyledBox(
                insets: insets,
                background: backgroundToken.flatMap { Modified.color($0, theme: theme) },
                corner: corner,
                opacity: opacity,
                lines: lines,
                badge: badge
            )
        }
    }

    struct TypographySpec {
        let fontToken: String?
        let weight: Font.Weight??
        let bold: Bool?
        let colorToken: String?
        let monospaced: Bool
        let lines: Int??

        @MainActor
        static func match(_ list: ArraySlice<(name: String, value: String)>) -> TypographySpec? {
            guard list.count >= 2 else { return nil }
            var seen: UInt8 = 0
            var fontToken: String?
            var weight: Font.Weight??
            var bold: Bool?
            var colorToken: String?
            var monospaced = false
            var lines: Int??

            for one in list {
                switch one.name {
                case "font":
                    guard (seen & (1 << 0)) == 0 else { return nil }
                    seen |= 1 << 0
                    fontToken = one.value
                case "weight":
                    guard (seen & (1 << 1)) == 0 else { return nil }
                    seen |= 1 << 1
                    weight = .some(Modified.weight(one.value))
                case "bold":
                    // `weight` and `bold` are order-sensitive in SwiftUI, so sharing bit 1
                    // sends combinations to the exact-order StyleStep chain.
                    guard (seen & (1 << 1)) == 0 else { return nil }
                    seen |= 1 << 1
                    bold = one.value != "false"
                case "color":
                    guard (seen & (1 << 3)) == 0 else { return nil }
                    seen |= 1 << 3
                    colorToken = one.value
                case "monospaced":
                    guard (seen & (1 << 4)) == 0 else { return nil }
                    seen |= 1 << 4
                    monospaced = true
                case "lines":
                    guard (seen & (1 << 5)) == 0 else { return nil }
                    seen |= 1 << 5
                    lines = .some(Int(one.value))
                default:
                    return nil
                }
            }
            return TypographySpec(fontToken: fontToken, weight: weight, bold: bold, colorToken: colorToken, monospaced: monospaced, lines: lines)
        }

        @MainActor
        func resolve(face: String?, theme: Theme) -> StyledTypography {
            let font = fontToken.flatMap { Modified.font($0, theme: theme, face: face) }
            let color = colorToken.flatMap { Modified.color($0, theme: theme) }
            return StyledTypography(font: font, weight: weight, bold: bold, color: color, monospaced: monospaced, lines: lines)
        }
    }

    let entries: [(name: String, value: String)]
    let scan: Scan
    let resolvedFace: String?
    let boxSpec: BoxSpec?
    let typographySpec: TypographySpec?
    let textTailStart: Int
    let textTailBoxSpec: BoxSpec?

    var isEmpty: Bool { entries.isEmpty }
    var hasMotion: Bool { scan.hasMotion }

    @MainActor
    static func of(_ raw: String) -> ParsedStyle {
        StyleCache.resolve(raw)
    }

    @MainActor
    static func build(from entries: [(name: String, value: String)]) -> ParsedStyle {
        var scan = Scan()
        for one in entries {
            switch one.name {
            case "font": scan.font = true
            case "design": scan.design = true
            case "color": scan.color = true
            case "lines": scan.lines = true
            case "face": scan.face = one.value
            case "when":
                scan.hasMotion = true
                let parts = one.value.split(separator: " ", maxSplits: 3)
                if parts.count > 2 {
                    switch parts[2] {
                    case "font": scan.font = true
                    case "design": scan.design = true
                    case "color": scan.color = true
                    case "lines": scan.lines = true
                    default: break
                    }
                }
            default:
                if Motion.names.contains(one.name) { scan.hasMotion = true }
            }
        }
        let face = Modified.validFace(scan.face)
        let boxSpec = scan.hasMotion ? nil : BoxSpec.match(entries[...])
        let typographySpec = (scan.hasMotion || boxSpec != nil) ? nil : TypographySpec.match(entries[...])
        let consumed = scan.hasMotion ? 0 : TextNodeStyle.countConsumed(entries)
        let tailBox = (!scan.hasMotion && consumed > 0 && consumed < entries.count) ? BoxSpec.match(entries[consumed...]) : nil
        return ParsedStyle(
            entries: entries,
            scan: scan,
            resolvedFace: face,
            boxSpec: boxSpec,
            typographySpec: typographySpec,
            textTailStart: consumed,
            textTailBoxSpec: tailBox
        )
    }
}

@MainActor
private enum StyleCache {
    private static let limit = 256
    private static var entries: [String: ParsedStyle] = [:]

    static func resolve(_ raw: String) -> ParsedStyle {
        if let hit = entries[raw] { return hit }
        let parsed = ParsedStyle.build(from: Modified.parse(raw))
        if entries.count >= limit { entries.removeAll(keepingCapacity: true) }
        entries[raw] = parsed
        return parsed
    }
}

/// Applies a parsed modifier slice in exact order without per-modifier `AnyView` boxing.
struct StyleListModifier: ViewModifier {
    let list: ArraySlice<(name: String, value: String)>
    let fullList: [(name: String, value: String)]
    let act: (String) -> Void
    let node: Node?
    let theme: Theme
    var resolvedFace: String? = nil
    var skipFastPaths: Bool = false
    var route: Route? = nil
    var host: AppHost? = nil

    @ViewBuilder func body(content: Content) -> some View {
        if list.isEmpty {
            content
        } else if !skipFastPaths, let box = ParsedStyle.BoxSpec.match(list) {
            content.modifier(box.resolve(theme: theme))
        } else if !skipFastPaths, let typography = ParsedStyle.TypographySpec.match(list) {
            content.modifier(typography.resolve(face: resolvedFace ?? Modified.resolvedFace(in: fullList), theme: theme))
        } else {
            let face = resolvedFace ?? Modified.resolvedFace(in: fullList)
            let i0 = list.startIndex
            switch list.count {
            case 1:
                content.modifier(step(list[i0], at: i0, face: face))
            case 2:
                let i1 = list.index(after: i0)
                content
                    .modifier(step(list[i0], at: i0, face: face))
                    .modifier(step(list[i1], at: i1, face: face))
            case 3:
                let i1 = list.index(after: i0)
                let i2 = list.index(after: i1)
                content
                    .modifier(step(list[i0], at: i0, face: face))
                    .modifier(step(list[i1], at: i1, face: face))
                    .modifier(step(list[i2], at: i2, face: face))
            case 4:
                let i1 = list.index(after: i0)
                let i2 = list.index(after: i1)
                let i3 = list.index(after: i2)
                content
                    .modifier(step(list[i0], at: i0, face: face))
                    .modifier(step(list[i1], at: i1, face: face))
                    .modifier(step(list[i2], at: i2, face: face))
                    .modifier(step(list[i3], at: i3, face: face))
            default:
                StyleChain(
                    content: content,
                    list: list,
                    endIndex: list.endIndex,
                    fullList: fullList,
                    act: act,
                    node: node,
                    theme: theme,
                    face: face,
                    route: route,
                    host: host
                )
            }
        }
    }

    private func step(_ one: (name: String, value: String), at index: Int, face: String?) -> StyleStep {
        StyleStep(name: one.name, value: one.value, index: index, fullList: fullList, act: act, node: node, theme: theme, face: face, route: route, host: host)
    }
}

/// Fast path for strictly canonical container modifiers (`padding*` -> `background` -> `corner` -> `opacity` -> `lines` -> `badge`).
/// Only matches when modifiers appear in exact non-decreasing stage order so order-sensitive combinations
/// (such as `background` before `padding`) always take the general per-step chain.
struct StyledBox: ViewModifier {
    let insets: EdgeInsets
    let background: Color?
    let corner: RectangleCornerRadii?
    let opacity: Double
    let lines: Int??
    let badge: String?

    @ViewBuilder func body(content: Content) -> some View {
        let padded = content.padding(insets)
        let backed = applyBackground(padded)
        let clipped = applyCorner(backed)
        let faded = clipped.opacity(opacity)
        let limited = applyLines(faded)
        if let badge {
            limited.badge(badge)
        } else {
            limited
        }
    }

    @ViewBuilder private func applyBackground<V: View>(_ view: V) -> some View {
        if let background {
            view.background(background)
        } else {
            view
        }
    }

    @ViewBuilder private func applyCorner<V: View>(_ view: V) -> some View {
        if let corner {
            view.clipShape(UnevenRoundedRectangle(cornerRadii: corner, style: .continuous))
        } else {
            view
        }
    }

    @ViewBuilder private func applyLines<V: View>(_ view: V) -> some View {
        if let lines {
            view.lineLimit(lines)
        } else {
            view
        }
    }
}

/// Fast path for non-text elements carrying only orthogonal typography modifiers
/// (`font`, `weight`, `bold`, `color`, `monospaced`, `lines`), each at most once.
struct StyledTypography: ViewModifier {
    let font: Font?
    let weight: Font.Weight??
    let bold: Bool?
    let color: Color?
    let monospaced: Bool
    let lines: Int??

    @ViewBuilder func body(content: Content) -> some View {
        let weighted = applyWeight(content)
        let fonted = applyFont(weighted)
        let bolded = applyBold(fonted)
        let colored = applyColor(bolded)
        let mono = applyMonospaced(colored)
        if let lines {
            mono.lineLimit(lines)
        } else {
            mono
        }
    }

    @ViewBuilder private func applyWeight(_ view: Content) -> some View {
        if let weight { view.fontWeight(weight) } else { view }
    }

    @ViewBuilder private func applyFont<V: View>(_ view: V) -> some View {
        if let font { view.font(font) } else { view }
    }

    @ViewBuilder private func applyBold<V: View>(_ view: V) -> some View {
        if let bold { view.bold(bold) } else { view }
    }

    @ViewBuilder private func applyColor<V: View>(_ view: V) -> some View {
        if let color { view.foregroundStyle(color) } else { view }
    }

    @ViewBuilder private func applyMonospaced<V: View>(_ view: V) -> some View {
        if monospaced { view.monospacedDigit() } else { view }
    }
}

/// Arbitrary-length recursive modifier chain without `AnyView` boxing.
private struct StyleChain<Content: View>: View {
    let content: Content
    let list: ArraySlice<(name: String, value: String)>
    let endIndex: Int
    let fullList: [(name: String, value: String)]
    let act: (String) -> Void
    let node: Node?
    let theme: Theme
    let face: String?
    let route: Route?
    let host: AppHost?

    @ViewBuilder var body: some View {
        if endIndex <= list.startIndex {
            content
        } else {
            let prev = list.index(before: endIndex)
            let one = list[prev]
            StyleChain(
                content: content,
                list: list,
                endIndex: prev,
                fullList: fullList,
                act: act,
                node: node,
                theme: theme,
                face: face,
                route: route,
                host: host
            )
            .modifier(StyleStep(name: one.name, value: one.value, index: prev, fullList: fullList, act: act, node: node, theme: theme, face: face, route: route, host: host))
        }
    }
}
