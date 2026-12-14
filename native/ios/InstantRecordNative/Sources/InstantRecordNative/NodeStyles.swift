import SwiftUI

final class RenderTheme: Equatable, Sendable {
    static let system = RenderTheme(Theme.system)
    static let cora = RenderTheme(Theme.cora)

    private final class CustomCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [RenderTheme] = []
        private let limit = 8

        func resolve(_ theme: Theme) -> RenderTheme {
            lock.lock()
            defer { lock.unlock() }
            if let hit = entries.first(where: { $0.theme == theme }) {
                return hit
            }
            let made = RenderTheme(theme)
            if entries.count >= limit {
                entries.removeFirst()
            }
            entries.append(made)
            return made
        }
    }

    private static let customCache = CustomCache()

    let theme: Theme
    let hasCustomFonts: Bool
    let readingBodyFont: Font
    let dateBodyFont: Font
    let uiBodyFont: Font
    let titleFont: Font
    let headlineFont: Font
    let subheadlineFont: Font
    let captionFont: Font
    let ink: Color
    let muted: Color
    let tint: Color
    let ui: Font.Design

    init(_ theme: Theme) {
        self.theme = theme
        let hasCustom = theme.titleFont != nil || theme.uiFont != nil || theme.readingFont != nil
        self.hasCustomFonts = hasCustom
        self.ink = theme.ink
        self.muted = theme.muted
        self.tint = theme.tint
        self.ui = theme.ui
        self.readingBodyFont = (hasCustom ? theme.font(.body, reading: true, face: nil) : nil) ?? .system(.body, design: theme.reading)
        self.dateBodyFont = (hasCustom ? theme.font(.body, reading: true, face: nil) : nil) ?? .system(.body, design: theme.ui)
        self.uiBodyFont = (hasCustom ? theme.font(.body, reading: false, face: nil) : nil) ?? .system(.body, design: theme.ui)
        self.titleFont = (hasCustom ? theme.font(.title, reading: false, face: nil) : nil) ?? .system(.title, design: theme.ui)
        self.headlineFont = (hasCustom ? theme.font(.headline, reading: false, face: nil) : nil) ?? .system(.headline, design: theme.ui)
        self.subheadlineFont = (hasCustom ? theme.font(.subheadline, reading: false, face: nil) : nil) ?? .system(.subheadline, design: theme.ui)
        self.captionFont = (hasCustom ? theme.font(.caption, reading: false, face: nil) : nil) ?? .system(.caption, design: theme.ui)
    }

    static func of(_ theme: Theme) -> RenderTheme {
        if theme == .system { return .system }
        if theme == .cora { return .cora }
        return customCache.resolve(theme)
    }

    static func == (lhs: RenderTheme, rhs: RenderTheme) -> Bool {
        lhs === rhs || lhs.theme == rhs.theme
    }

    @inline(__always)
    func textFont(_ styleName: String) -> Font {
        switch styleName {
        case "": readingBodyFont
        case "headline": headlineFont
        case "subheadline": subheadlineFont
        case "caption": captionFont
        case "title": titleFont
        default: uiBodyFont
        }
    }

    @inline(__always)
    func dateFont(_ styleName: String) -> Font {
        switch styleName {
        case "": dateBodyFont
        case "caption": captionFont
        case "headline": headlineFont
        case "subheadline": subheadlineFont
        case "title": titleFont
        default: uiBodyFont
        }
    }

    @inline(__always)
    func tone(_ name: String) -> Color {
        switch name {
        case "secondary": muted
        case "accent": tint
        default: ink
        }
    }
}

@MainActor
final class RenderContext {
    nonisolated let route: Route
    let host: AppHost
    nonisolated let hostID: ObjectIdentifier
    nonisolated let first: Bool
    nonisolated let idle: Bool
    nonisolated let styled: String
    nonisolated let renderTheme: RenderTheme
    nonisolated let lineLimit: Int?
    nonisolated let dateEpoch: Moment.Epoch
    private var plainContext: RenderContext?

    init(
        route: Route,
        host: AppHost,
        first: Bool,
        idle: Bool,
        styled: String,
        renderTheme: RenderTheme,
        lineLimit: Int? = nil,
        dateEpoch: Moment.Epoch = Moment.dayEpoch()
    ) {
        self.route = route
        self.host = host
        self.hostID = ObjectIdentifier(host)
        self.first = first
        self.idle = idle
        self.styled = styled
        self.renderTheme = renderTheme
        self.lineLimit = lineLimit
        self.dateEpoch = dateEpoch
    }

    var theme: Theme { renderTheme.theme }

    var plain: RenderContext {
        if !idle && styled.isEmpty { return self }
        if let plainContext { return plainContext }
        let made = RenderContext(route: route, host: host, first: first, idle: false, styled: "", renderTheme: renderTheme, lineLimit: lineLimit, dateEpoch: dateEpoch)
        plainContext = made
        return made
    }

    func withIdle(_ idle: Bool) -> RenderContext {
        if self.idle == idle && styled.isEmpty { return self }
        return RenderContext(route: route, host: host, first: first, idle: idle, styled: "", renderTheme: renderTheme, lineLimit: lineLimit, dateEpoch: dateEpoch)
    }

    func withLineLimit(_ limit: Int?) -> RenderContext {
        if self.lineLimit == limit { return self }
        return RenderContext(route: route, host: host, first: first, idle: idle, styled: styled, renderTheme: renderTheme, lineLimit: limit, dateEpoch: dateEpoch)
    }

    func matches(route: Route, host: AppHost, first: Bool, idle: Bool, styled: String, theme: Theme, lineLimit: Int?, dateEpoch: Moment.Epoch) -> Bool {
        self.host === host
            && self.first == first
            && self.idle == idle
            && self.styled == styled
            && self.lineLimit == lineLimit
            && self.dateEpoch == dateEpoch
            && self.route == route
            && self.renderTheme.theme == theme
    }

    nonisolated static func same(_ lhs: RenderContext, _ rhs: RenderContext) -> Bool {
        if lhs === rhs { return true }
        return lhs.hostID == rhs.hostID
            && lhs.renderTheme == rhs.renderTheme
            && lhs.dateEpoch == rhs.dateEpoch
            && lhs.lineLimit == rhs.lineLimit
            && lhs.first == rhs.first
            && lhs.idle == rhs.idle
            && lhs.styled == rhs.styled
            && lhs.route == rhs.route
    }
}

@MainActor
final class ContextCache {
    var current: RenderContext?

    func resolve(
        route: Route,
        host: AppHost,
        first: Bool,
        idle: Bool,
        styled: String,
        theme: Theme,
        lineLimit: Int? = nil,
        dateEpoch: Moment.Epoch = Moment.dayEpoch()
    ) -> RenderContext {
        if let current, current.matches(route: route, host: host, first: first, idle: idle, styled: styled, theme: theme, lineLimit: lineLimit, dateEpoch: dateEpoch) {
            return current
        }
        let next = RenderContext(route: route, host: host, first: first, idle: idle, styled: styled, renderTheme: RenderTheme.of(theme), lineLimit: lineLimit, dateEpoch: dateEpoch)
        current = next
        return next
    }
}

enum TextNodeStyle {
    struct Resolved {
        let words: Text
        let lines: Int?
        let consumedCount: Int
    }

    static func render(_ resolved: Resolved, lineLimit: Int? = nil) -> some View {
        resolved.words.lineLimit(resolved.lines ?? lineLimit)
    }

    // What a style names is left to it: of two, SwiftUI takes the inner.
    @MainActor
    static func resolve(
        node: Node,
        styled: String,
        parsedWith: ParsedStyle? = nil,
        consume: Bool = false,
        renderTheme: RenderTheme
    ) -> Resolved {
        let props = node.props
        if props.isEmpty && styled.isEmpty && parsedWith == nil {
            return Resolved(words: Text(verbatim: node.text).font(renderTheme.readingBodyFont).foregroundStyle(renderTheme.ink), lines: nil, consumedCount: 0)
        }
        let styleName = props["style"] ?? ""
        let tone = renderTheme.tone(props["tone"] ?? "")

        let parsed: ParsedStyle?
        if !styled.isEmpty {
            parsed = ParsedStyle.of(styled)
        } else {
            parsed = parsedWith
        }

        guard let parsed, !parsed.isEmpty else {
            let words = Text(verbatim: node.text).font(renderTheme.textFont(styleName)).foregroundStyle(tone)
            let lines = props["lines"].flatMap(Self.parseLines)
            return Resolved(words: words, lines: lines, consumedCount: 0)
        }

        let theme = renderTheme.theme
        let scanned = parsed.scan
        let baseWords: Text
        if scanned.font && scanned.color {
            baseWords = Text(verbatim: node.text)
        } else {
            let style = Self.style(styleName)
            let reading = styleName.isEmpty
            // A text with no style is running text, set in the theme's reading
            // face. Every other style is a label, in the face of the controls.
            let face: Font.Design = reading ? theme.reading : theme.ui
            let themed = renderTheme.hasCustomFonts ? theme.font(style, reading: reading, face: scanned.face) : nil
            baseWords = Self.styledText(node.text, style: style, themed: themed, face: face, tone: tone, hasFont: scanned.font, hasDesign: scanned.design, hasColor: scanned.color)
        }
        let baseLines = scanned.lines ? nil : props["lines"].flatMap(Self.parseLines)

        if consume && styled.isEmpty {
            let applied = Self.consumeLeading(parsed.entries, words: baseWords, lines: baseLines, face: parsed.resolvedFace, renderTheme: renderTheme)
            return Resolved(words: applied.words, lines: applied.lines, consumedCount: applied.consumed)
        }
        return Resolved(words: baseWords, lines: baseLines, consumedCount: 0)
    }

    private static func parseLines(_ raw: String) -> Int? {
        switch raw {
        case "1": 1
        case "2": 2
        case "3": 3
        default: Int(raw)
        }
    }

    /// Single source of truth for which leading modifiers `consumeLeading`
    /// folds directly onto `Text`. Returns `0` for `face` (consumable without
    /// setting a duplicate bit), a non-zero conflict bit for each modifier
    /// family, or `nil` when the modifier must remain on the outer `View` chain.
    static func consumableBit(for one: (name: String, value: String)) -> UInt16? {
        switch one.name {
        case "font": return 1 << 0
        case "face": return 0
        case "weight", "bold": return 1 << 1
        case "design": return 1 << 2
        case "italic": return 1 << 4
        case "underline": return 1 << 5
        case "strike": return 1 << 6
        case "tracking": return 1 << 7
        case "monospaced": return 1 << 8
        case "monospaced-text": return 1 << 9
        case "font-width": return 1 << 10
        case "color": return 1 << 11
        case "lines": return parseLines(one.value) != nil ? (1 << 12) : nil
        default: return nil
        }
    }

    // Mixing `Text` modifiers with outer `View` `bold`/`fontWeight` modifiers
    // changes SwiftUI precedence when both `weight` and `bold` appear in one
    // list, so skip `Text` folding entirely and let `StyleStep` run them in order.
    private static func hasBothWeightAndBold(_ list: [(name: String, value: String)]) -> Bool {
        var seen: UInt8 = 0
        for one in list {
            if one.name == "weight" { seen |= 1 }
            else if one.name == "bold" { seen |= 2 }
            if seen == 3 { return true }
        }
        return false
    }

    static func countConsumed(_ list: [(name: String, value: String)]) -> Int {
        guard !hasBothWeightAndBold(list) else { return 0 }
        var seen: UInt16 = 0
        var consumed = 0
        for one in list {
            guard let bit = consumableBit(for: one), (seen & bit) == 0 else { return consumed }
            seen |= bit
            consumed += 1
        }
        return consumed
    }

    @MainActor
    static func consumeLeading(
        _ list: [(name: String, value: String)],
        words initialWords: Text,
        lines initialLines: Int?,
        face effectiveFace: String?,
        renderTheme: RenderTheme
    ) -> (words: Text, lines: Int?, consumed: Int) {
        guard !hasBothWeightAndBold(list) else { return (initialWords, initialLines, 0) }
        let theme = renderTheme.theme
        let hasCustomFonts = renderTheme.hasCustomFonts
        var words = initialWords
        var lines = initialLines
        var seen: UInt16 = 0
        var consumed = 0

        for one in list {
            guard let bit = consumableBit(for: one), (seen & bit) == 0 else {
                return (words, lines, consumed)
            }
            seen |= bit
            switch one.name {
            case "font":
                let font = hasCustomFonts
                    ? (Modified.style(one.value).flatMap { theme.font($0, face: effectiveFace) } ?? Modified.font(one.value))
                    : Modified.font(one.value)
                if let font {
                    words = words.font(font)
                }
            case "face":
                break
            case "weight":
                words = words.fontWeight(Modified.weight(one.value))
            case "design":
                words = words.fontDesign(Modified.fontDesign(one.value))
            case "bold":
                words = words.bold(one.value != "false")
            case "italic":
                words = words.italic(one.value != "false")
            case "underline":
                words = words.underline(one.value != "false")
            case "strike":
                words = words.strikethrough(one.value != "false")
            case "tracking":
                words = words.tracking(Modified.number(one.value) ?? 0)
            case "monospaced":
                words = words.monospacedDigit()
            case "monospaced-text":
                words = words.monospaced(one.value != "false")
            case "font-width":
                words = words.fontWidth(Modified.fontWidth(one.value))
            case "color":
                if let color = Modified.color(one.value, theme: theme) {
                    words = words.foregroundStyle(color)
                }
            case "lines":
                lines = Self.parseLines(one.value)
            default:
                return (words, lines, consumed)
            }
            consumed += 1
        }
        return (words, lines, consumed)
    }

    static func styledText(_ text: String, style: Font.TextStyle, themed: Font?, face: Font.Design, tone: Color, hasFont: Bool, hasDesign: Bool, hasColor: Bool) -> Text {
        var words = Text(verbatim: text)
        if !hasFont {
            // A design on a Text sets the system's face again over a named one.
            let font = themed ?? (hasDesign ? .system(style) : .system(style, design: face))
            words = words.font(font)
        }
        if !hasColor { words = words.foregroundStyle(tone) }
        return words
    }

    static func style(_ name: String) -> Font.TextStyle {
        switch name {
        case "title": .title
        case "headline": .headline
        case "subheadline": .subheadline
        case "caption": .caption
        default: .body
        }
    }

    static func tone(_ name: String, theme: Theme) -> Color {
        switch name {
        case "secondary": theme.muted
        case "accent": theme.tint
        default: theme.ink
        }
    }
}

enum DateNodeStyle {
    static func view(node: Node, renderTheme: RenderTheme, dateEpoch: Moment.Epoch? = nil) -> Text {
        let written = if let dateEpoch {
            Moment.written(node.text, in: dateEpoch)
        } else {
            Moment.written(node.text)
        }
        let props = node.props
        if props.isEmpty {
            return Text(verbatim: written).font(renderTheme.dateBodyFont).foregroundStyle(renderTheme.ink)
        }
        let styleName = props["style"] ?? ""
        let toneName = props["tone"] ?? ""
        return Text(verbatim: written).font(renderTheme.dateFont(styleName)).foregroundStyle(renderTheme.tone(toneName))
    }

    @MainActor
    static func resolve(
        node: Node,
        parsedWith: ParsedStyle?,
        consume: Bool = false,
        renderTheme: RenderTheme,
        dateEpoch: Moment.Epoch? = nil
    ) -> TextNodeStyle.Resolved {
        guard let parsedWith, !parsedWith.isEmpty else {
            return TextNodeStyle.Resolved(words: view(node: node, renderTheme: renderTheme, dateEpoch: dateEpoch), lines: nil, consumedCount: 0)
        }
        let written = if let dateEpoch {
            Moment.written(node.text, in: dateEpoch)
        } else {
            Moment.written(node.text)
        }
        let scanned = parsedWith.scan
        let baseWords: Text
        if scanned.font && scanned.color {
            baseWords = Text(verbatim: written)
        } else {
            let props = node.props
            let styleName = props.isEmpty ? "" : (props["style"] ?? "")
            let style = TextNodeStyle.style(styleName)
            let reading = styleName.isEmpty
            let theme = renderTheme.theme
            let tone = props.isEmpty ? renderTheme.ink : renderTheme.tone(props["tone"] ?? "")
            let themed = renderTheme.hasCustomFonts ? theme.font(style, reading: reading, face: scanned.face) : nil
            baseWords = TextNodeStyle.styledText(
                written,
                style: style,
                themed: themed,
                face: theme.ui,
                tone: tone,
                hasFont: scanned.font,
                hasDesign: scanned.design,
                hasColor: scanned.color
            )
        }
        if consume {
            let applied = TextNodeStyle.consumeLeading(parsedWith.entries, words: baseWords, lines: nil, face: parsedWith.resolvedFace, renderTheme: renderTheme)
            return TextNodeStyle.Resolved(words: applied.words, lines: applied.lines, consumedCount: applied.consumed)
        }
        return TextNodeStyle.Resolved(words: baseWords, lines: nil, consumedCount: 0)
    }
}

// An icon by what it means, called that aloud. One the table does not
// know is decoration.
@MainActor
enum ImageNodeStyle {
    struct Resolved {
        let symbol: String
        let spoken: String
        let color: Color?
        let consumedCount: Int
    }

    static func resolve(
        node: Node,
        parsedWith: ParsedStyle? = nil,
        consume: Bool = false,
        renderTheme: RenderTheme
    ) -> Resolved {
        let icon = Icons.resolve(node.text)
        guard let parsedWith, !parsedWith.isEmpty else {
            let tone = node.props.isEmpty ? renderTheme.ink : renderTheme.tone(node.props["tone"] ?? "")
            return Resolved(symbol: icon.symbol, spoken: icon.spoken, color: tone, consumedCount: 0)
        }
        if consume, let first = parsedWith.entries.first, first.name == "color" {
            let resolvedColor = Modified.color(first.value, theme: renderTheme.theme)
            return Resolved(symbol: icon.symbol, spoken: icon.spoken, color: resolvedColor, consumedCount: 1)
        }
        if parsedWith.scan.color {
            return Resolved(symbol: icon.symbol, spoken: icon.spoken, color: nil, consumedCount: 0)
        }
        let tone = node.props.isEmpty ? renderTheme.ink : renderTheme.tone(node.props["tone"] ?? "")
        return Resolved(symbol: icon.symbol, spoken: icon.spoken, color: tone, consumedCount: 0)
    }

    @ViewBuilder static func render(_ resolved: Resolved) -> some View {
        let base = Image(systemName: resolved.symbol)
            .imageScale(.small)
            .accessibilityLabel(resolved.spoken)
            .accessibilityHidden(resolved.spoken.isEmpty)
        if let color = resolved.color {
            base.foregroundStyle(color)
        } else {
            base
        }
    }

    static func renderTinted(_ resolved: Resolved, color: Color) -> some View {
        Image(systemName: resolved.symbol)
            .imageScale(.small)
            .accessibilityLabel(resolved.spoken)
            .accessibilityHidden(resolved.spoken.isEmpty)
            .foregroundStyle(color)
    }

    static func renderSpokenTinted(_ resolved: Resolved, color: Color) -> some View {
        Image(systemName: resolved.symbol)
            .imageScale(.small)
            .accessibilityLabel(resolved.spoken)
            .foregroundStyle(color)
    }

    @ViewBuilder static func view(node: Node, parsedWith: ParsedStyle? = nil, renderTheme: RenderTheme) -> some View {
        render(resolve(node: node, parsedWith: parsedWith, consume: false, renderTheme: renderTheme))
    }
}

extension ParsedStyle.BoxSpec {
    var isOpacityLinesOnly: Bool {
        insets == EdgeInsets() && backgroundToken == nil && corner == nil && badge == nil
    }

    var isPillBox: Bool {
        corner != nil && lines == nil && badge == nil && opacity == 1
    }

    var isCardBox: Bool {
        corner != nil && lines == nil
    }

    /// True when all four padding insets strictly exceed the maximum corner cut
    /// (`R * (1 - 1/sqrt(2)) ≈ 0.2929 * R`), so inner content cannot intersect
    /// the rounded clip arc and `.background(..., in: shape)` matches `.background + .clipShape`.
    var insetsCoverCorner: Bool {
        guard let corner else { return true }
        let maxRadius = max(
            max(corner.topLeading, corner.topTrailing),
            max(corner.bottomLeading, corner.bottomTrailing)
        )
        let minInset = min(min(insets.top, insets.bottom), min(insets.leading, insets.trailing))
        return minInset >= maxRadius * 0.35
    }

    var hasUniformCorner: Bool {
        guard let corner else { return false }
        return corner.topLeading == corner.topTrailing
            && corner.topLeading == corner.bottomLeading
            && corner.topLeading == corner.bottomTrailing
    }

    var pillPaddingCoversCorner: Bool {
        guard let corner, hasUniformCorner else { return false }
        let radius = corner.topLeading
        guard radius >= 0,
              insets.top >= 0, insets.bottom >= 0,
              insets.leading >= 0, insets.trailing >= 0 else { return false }
        if radius == 0 { return true }
        let effectiveRadius = radius * 1.15
        let continuousStart = radius * 1.53
        let corners = [
            (insets.leading, insets.top),
            (insets.trailing, insets.top),
            (insets.leading, insets.bottom),
            (insets.trailing, insets.bottom),
        ]
        for (dx, dy) in corners {
            if dy == 0 && dx < continuousStart { return false }
            if dx == 0 && dy < continuousStart { return false }
            let ox = max(0, effectiveRadius - dx)
            let oy = max(0, effectiveRadius - dy)
            if ox * ox + oy * oy > effectiveRadius * effectiveRadius { return false }
        }
        return true
    }
}

/// Zero-branch concrete box modifier for rounded pills (`padding`, optional
/// `background`, `corner`), omitting unused `.opacity` and `.badge` layers.
struct FlatPillBox: ViewModifier {
    let insets: EdgeInsets
    let background: Color
    let corner: RectangleCornerRadii

    func body(content: Content) -> some View {
        content
            .padding(insets)
            .background(background)
            .clipShape(UnevenRoundedRectangle(cornerRadii: corner, style: .continuous))
    }
}

/// Zero-branch concrete box modifier for rounded card boxes (`padding`,
/// optional `background`, `corner`, `opacity`, optional `badge`), avoiding
/// `StyledBox`'s four nested `_ConditionalContent` subgraphs.
struct FlatCardBox: ViewModifier {
    let insets: EdgeInsets
    let background: Color
    let corner: RectangleCornerRadii
    let opacity: Double
    let badge: String?

    func body(content: Content) -> some View {
        content
            .padding(insets)
            .background(background)
            .clipShape(UnevenRoundedRectangle(cornerRadii: corner, style: .continuous))
            .opacity(opacity)
            .badge(badge)
    }
}

// Single source of truth for non-motion `with` style application across both
// `ModifiedNodeView` and unrolled stateless leaf/container views.
@MainActor
enum ModifiedLeafStyle {
    @ViewBuilder static func text(node: Node, parsed: ParsedStyle, context: RenderContext) -> some View {
        let resolved = TextNodeStyle.resolve(node: node, styled: context.styled, parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
        renderConsumedText(resolved, node: node, parsed: parsed, context: context)
    }

    @ViewBuilder static func date(node: Node, parsed: ParsedStyle, context: RenderContext) -> some View {
        let resolved = DateNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch)
        renderConsumedText(resolved, node: node, parsed: parsed, context: context)
    }

    @ViewBuilder private static func renderConsumedText(
        _ resolved: TextNodeStyle.Resolved,
        node: Node,
        parsed: ParsedStyle,
        context: RenderContext
    ) -> some View {
        let remaining = parsed.entries[resolved.consumedCount...]
        if remaining.isEmpty {
            TextNodeStyle.render(resolved, lineLimit: context.lineLimit)
        } else if context.styled.isEmpty, resolved.consumedCount == parsed.textTailStart, let boxSpec = parsed.textTailBoxSpec {
            if boxSpec.isOpacityLinesOnly {
                let effectiveLines: Int? = if let innerLines = resolved.lines { innerLines } else if let boxLines = boxSpec.lines { boxLines } else { context.lineLimit }
                resolved.words.opacity(boxSpec.opacity).lineLimit(effectiveLines)
            } else if boxSpec.isPillBox, let corner = boxSpec.corner {
                if boxSpec.pillPaddingCoversCorner {
                    TextNodeStyle.render(resolved, lineLimit: context.lineLimit)
                        .padding(boxSpec.insets)
                        .background(
                            boxSpec.backgroundToken.flatMap { Modified.color($0, theme: context.theme) } ?? .clear,
                            in: RoundedRectangle(cornerRadius: corner.topLeading, style: .continuous)
                        )
                } else {
                    TextNodeStyle.render(resolved, lineLimit: context.lineLimit)
                        .modifier(FlatPillBox(
                            insets: boxSpec.insets,
                            background: boxSpec.backgroundToken.flatMap { Modified.color($0, theme: context.theme) } ?? .clear,
                            corner: corner
                        ))
                }
            } else if boxSpec.isCardBox, let corner = boxSpec.corner {
                TextNodeStyle.render(resolved, lineLimit: context.lineLimit)
                    .modifier(FlatCardBox(
                        insets: boxSpec.insets,
                        background: boxSpec.backgroundToken.flatMap { Modified.color($0, theme: context.theme) } ?? .clear,
                        corner: corner,
                        opacity: boxSpec.opacity,
                        badge: boxSpec.badge
                    ))
            } else {
                Lines(words: resolved.words, lines: resolved.lines).modifier(boxSpec.resolve(theme: context.theme))
            }
        } else {
            applyRemaining(Lines(words: resolved.words, lines: resolved.lines), remaining: remaining, node: node, parsed: parsed, context: context)
        }
    }

    @ViewBuilder static func image(node: Node, parsed: ParsedStyle, context: RenderContext) -> some View {
        let resolved = ImageNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
        let remaining = parsed.entries[resolved.consumedCount...]
        if remaining.isEmpty {
            ImageNodeStyle.render(resolved)
        } else {
            applyRemaining(ImageNodeStyle.render(resolved), remaining: remaining, node: node, parsed: parsed, context: context)
        }
    }

    @ViewBuilder static func applyNonMotion<V: View>(_ base: V, node: Node, parsed: ParsedStyle, context: RenderContext) -> some View {
        if let boxSpec = parsed.boxSpec {
            if boxSpec.isCardBox, let corner = boxSpec.corner {
                base.modifier(FlatCardBox(
                    insets: boxSpec.insets,
                    background: boxSpec.backgroundToken.flatMap { Modified.color($0, theme: context.theme) } ?? .clear,
                    corner: corner,
                    opacity: boxSpec.opacity,
                    badge: boxSpec.badge
                ))
            } else {
                base.modifier(boxSpec.resolve(theme: context.theme))
            }
        } else if let typographySpec = parsed.typographySpec {
            base.modifier(typographySpec.resolve(face: parsed.resolvedFace, theme: context.theme))
        } else {
            applyRemaining(base, remaining: parsed.entries[...], node: node, parsed: parsed, context: context, skipFastPaths: true)
        }
    }

    static func applyRemaining<V: View>(
        _ base: V,
        remaining: ArraySlice<(name: String, value: String)>,
        node: Node,
        parsed: ParsedStyle,
        context: RenderContext,
        skipFastPaths: Bool = false
    ) -> some View {
        let route = context.route
        let host = context.host
        return base.modifier(StyleListModifier(
            list: remaining,
            fullList: parsed.entries,
            act: { host.perform($0, args: node.args, on: route) },
            node: node,
            theme: context.theme,
            resolvedFace: parsed.resolvedFace,
            skipFastPaths: skipFastPaths,
            route: route,
            host: host
        ))
    }

    static func inheritedLineLimit(from parsed: ParsedStyle, current: Int?) -> Int? {
        guard parsed.scan.lines else { return current }
        for one in parsed.entries where one.name == "lines" {
            return Int(one.value)
        }
        return current
    }
}

// Not the destructive role: with it the list takes the row out itself, at once,
// and the app's own answer arrives a moment later from another thread. The two
// updates can collide. A red tint says the same, and the row leaves when Ruby
// says it has.
@MainActor
enum SwipeButtonStyle {
    static func view(node: Node, context: RenderContext) -> some View {
        let image = node.props.isEmpty ? "" : (node.props["image"] ?? "")
        let destructive = !node.props.isEmpty && node.props["role"] == "destructive"
        return Button { context.host.perform(node.action, args: node.args, on: context.route) } label: {
            if image.isEmpty {
                Text(verbatim: node.text)
            } else {
                Label(node.text, systemImage: Icons.symbol(image))
            }
        }
        .fontDesign(context.renderTheme.ui)
        .tint(destructive ? .red : nil)
    }

    static func iconView(node: Node, context: RenderContext) -> some View {
        let image = node.props.isEmpty ? "" : (node.props["image"] ?? "")
        let destructive = !node.props.isEmpty && node.props["role"] == "destructive"
        return Button { context.host.perform(node.action, args: node.args, on: context.route) } label: {
            Label(node.text, systemImage: Icons.symbol(image))
        }
        .fontDesign(context.renderTheme.ui)
        .tint(destructive ? .red : nil)
    }
}
