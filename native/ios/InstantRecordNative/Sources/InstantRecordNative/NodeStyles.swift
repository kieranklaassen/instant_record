import SwiftUI

final class RenderTheme: Equatable, Sendable {
    static let system = RenderTheme(Theme.system)
    static let cora = RenderTheme(Theme.cora)

    let theme: Theme
    let hasCustomFonts: Bool

    init(_ theme: Theme) {
        self.theme = theme
        self.hasCustomFonts = theme.titleFont != nil || theme.uiFont != nil || theme.readingFont != nil
    }

    static func of(_ theme: Theme) -> RenderTheme {
        if theme == .system { return .system }
        if theme == .cora { return .cora }
        return RenderTheme(theme)
    }

    static func == (lhs: RenderTheme, rhs: RenderTheme) -> Bool {
        lhs === rhs || lhs.theme == rhs.theme
    }
}

@MainActor
final class RenderContext {
    let route: Route
    let host: AppHost
    let first: Bool
    let idle: Bool
    let styled: String
    let renderTheme: RenderTheme
    private var plainContext: RenderContext?

    init(route: Route, host: AppHost, first: Bool, idle: Bool, styled: String, renderTheme: RenderTheme) {
        self.route = route
        self.host = host
        self.first = first
        self.idle = idle
        self.styled = styled
        self.renderTheme = renderTheme
    }

    var theme: Theme { renderTheme.theme }

    var plain: RenderContext {
        if !idle && styled.isEmpty { return self }
        if let plainContext { return plainContext }
        let made = RenderContext(route: route, host: host, first: first, idle: false, styled: "", renderTheme: renderTheme)
        plainContext = made
        return made
    }

    func withIdle(_ idle: Bool) -> RenderContext {
        if self.idle == idle && styled.isEmpty { return self }
        return RenderContext(route: route, host: host, first: first, idle: idle, styled: "", renderTheme: renderTheme)
    }

    func matches(route: Route, host: AppHost, first: Bool, idle: Bool, styled: String, theme: Theme) -> Bool {
        self.host === host && self.first == first && self.idle == idle && self.styled == styled && self.route == route && self.renderTheme.theme == theme
    }
}

@MainActor
final class ContextCache {
    var current: RenderContext?

    func resolve(route: Route, host: AppHost, first: Bool, idle: Bool, styled: String, theme: Theme) -> RenderContext {
        if let current, current.matches(route: route, host: host, first: first, idle: idle, styled: styled, theme: theme) {
            return current
        }
        let next = RenderContext(route: route, host: host, first: first, idle: idle, styled: styled, renderTheme: RenderTheme.of(theme))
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
        let theme = renderTheme.theme
        if props.isEmpty && styled.isEmpty && parsedWith == nil {
            let font = (renderTheme.hasCustomFonts ? theme.font(.body, reading: true, face: nil) : nil) ?? .system(.body, design: theme.reading)
            return Resolved(words: Text(verbatim: node.text).font(font).foregroundStyle(theme.ink), lines: nil, consumedCount: 0)
        }
        let styleName = props["style"] ?? ""
        let style = Self.style(styleName)
        let reading = styleName.isEmpty
        // A text with no style is running text, set in the theme's reading
        // face. Every other style is a label, in the face of the controls.
        let face: Font.Design = reading ? theme.reading : theme.ui
        let tone = Self.tone(props["tone"] ?? "", theme: theme)

        let parsed: ParsedStyle?
        if !styled.isEmpty {
            parsed = ParsedStyle.of(styled)
        } else {
            parsed = parsedWith
        }

        guard let parsed, !parsed.isEmpty else {
            let font = (renderTheme.hasCustomFonts ? theme.font(style, reading: reading, face: nil) : nil) ?? .system(style, design: face)
            let words = Text(verbatim: node.text).font(font).foregroundStyle(tone)
            let lines = props["lines"].flatMap(Self.parseLines)
            return Resolved(words: words, lines: lines, consumedCount: 0)
        }

        let scanned = parsed.scan
        let themed = renderTheme.hasCustomFonts ? theme.font(style, reading: reading, face: scanned.face) : nil
        let baseWords = Self.styledText(node.text, style: style, themed: themed, face: face, tone: tone, hasFont: scanned.font, hasDesign: scanned.design, hasColor: scanned.color)
        let baseLines = scanned.lines ? nil : props["lines"].flatMap(Self.parseLines)

        if consume && styled.isEmpty {
            let applied = Self.consumeLeading(parsed.entries, words: baseWords, lines: baseLines, face: parsed.resolvedFace, theme: theme)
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
    private static func consumeLeading(
        _ list: [(name: String, value: String)],
        words initialWords: Text,
        lines initialLines: Int?,
        face effectiveFace: String?,
        theme: Theme
    ) -> (words: Text, lines: Int?, consumed: Int) {
        guard !hasBothWeightAndBold(list) else { return (initialWords, initialLines, 0) }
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
                if let font = Modified.style(one.value).flatMap({ theme.font($0, face: effectiveFace) }) ?? Modified.font(one.value) {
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

    private static func styledText(_ text: String, style: Font.TextStyle, themed: Font?, face: Font.Design, tone: Color, hasFont: Bool, hasDesign: Bool, hasColor: Bool) -> Text {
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
    static func view(node: Node, renderTheme: RenderTheme) -> Text {
        let theme = renderTheme.theme
        let props = node.props
        let styleName = props.isEmpty ? "" : (props["style"] ?? "")
        let style = TextNodeStyle.style(styleName)
        let themed = renderTheme.hasCustomFonts ? theme.font(style, reading: styleName.isEmpty) : nil
        let tone = props.isEmpty ? theme.ink : TextNodeStyle.tone(props["tone"] ?? "", theme: theme)
        let base = Text(verbatim: Moment.written(node.text))
        if let themed {
            return base.font(themed).fontDesign(theme.ui).foregroundStyle(tone)
        }
        return base.font(.system(style, design: theme.ui)).foregroundStyle(tone)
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
        let theme = renderTheme.theme
        guard let parsedWith, !parsedWith.isEmpty else {
            let tone = node.props.isEmpty ? theme.ink : TextNodeStyle.tone(node.props["tone"] ?? "", theme: theme)
            return Resolved(symbol: icon.symbol, spoken: icon.spoken, color: tone, consumedCount: 0)
        }
        if consume, let first = parsedWith.entries.first, first.name == "color" {
            let resolvedColor = Modified.color(first.value, theme: theme)
            return Resolved(symbol: icon.symbol, spoken: icon.spoken, color: resolvedColor, consumedCount: 1)
        }
        if parsedWith.scan.color {
            return Resolved(symbol: icon.symbol, spoken: icon.spoken, color: nil, consumedCount: 0)
        }
        let tone = node.props.isEmpty ? theme.ink : TextNodeStyle.tone(node.props["tone"] ?? "", theme: theme)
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

    @ViewBuilder static func view(node: Node, parsedWith: ParsedStyle? = nil, renderTheme: RenderTheme) -> some View {
        render(resolve(node: node, parsedWith: parsedWith, consume: false, renderTheme: renderTheme))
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
        .fontDesign(context.theme.ui)
        .tint(destructive ? .red : nil)
    }
}
