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
    }

    // What a style names is left to it: of two, SwiftUI takes the inner.
    static func resolve(node: Node, styled: String, hasWith: Bool, renderTheme: RenderTheme) -> Resolved {
        let props = node.props
        let theme = renderTheme.theme
        if props.isEmpty && styled.isEmpty {
            let font = (renderTheme.hasCustomFonts ? theme.font(.body, reading: true, face: nil) : nil) ?? .system(.body, design: theme.reading)
            return Resolved(words: Text(verbatim: node.text).font(font).foregroundStyle(theme.ink), lines: nil)
        }
        let styleName = props["style"] ?? ""
        let style = Self.style(styleName)
        let reading = styleName.isEmpty
        // A text with no style is running text, set in the theme's reading
        // face. Every other style is a label, in the face of the controls.
        let face: Font.Design = reading ? theme.reading : theme.ui
        let tone = Self.tone(props["tone"] ?? "", theme: theme)
        let rawWith = !styled.isEmpty ? styled : (hasWith ? (props["with"] ?? "") : "")

        if rawWith.isEmpty {
            let font = (renderTheme.hasCustomFonts ? theme.font(style, reading: reading, face: nil) : nil) ?? .system(style, design: face)
            let words = Text(verbatim: node.text).font(font).foregroundStyle(tone)
            let lines = props["lines"].flatMap(Self.parseLines)
            return Resolved(words: words, lines: lines)
        } else {
            let scanned = Self.scan(rawWith)
            let themed = renderTheme.hasCustomFonts ? theme.font(style, reading: reading, face: scanned.face) : nil
            let words = Self.styledText(node.text, style: style, themed: themed, face: face, tone: tone, hasFont: scanned.font, hasDesign: scanned.design, hasColor: scanned.color)
            let lines = scanned.lines ? nil : props["lines"].flatMap(Self.parseLines)
            return Resolved(words: words, lines: lines)
        }
    }

    private static func parseLines(_ raw: String) -> Int? {
        switch raw {
        case "1": 1
        case "2": 2
        case "3": 3
        default: Int(raw)
        }
    }

    private struct Scanned {
        var font = false
        var design = false
        var color = false
        var lines = false
        var face: String?
    }

    private static func scan(_ rawWith: String) -> Scanned {
        var out = Scanned()
        for one in Modified.parse(rawWith) {
            switch one.name {
            case "font": out.font = true
            case "design": out.design = true
            case "color": out.color = true
            case "lines": out.lines = true
            case "face": out.face = one.value
            case "when":
                let parts = one.value.split(separator: " ", maxSplits: 3)
                if parts.count > 2 {
                    switch parts[2] {
                    case "font": out.font = true
                    case "design": out.design = true
                    case "color": out.color = true
                    case "lines": out.lines = true
                    default: break
                    }
                }
            default: break
            }
        }
        return out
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
    @ViewBuilder static func view(node: Node, hasWith: Bool, renderTheme: RenderTheme) -> some View {
        let resolved = Icons.resolve(node.text)
        let base = Image(systemName: resolved.symbol)
            .imageScale(.small)
            .accessibilityLabel(resolved.spoken)
            .accessibilityHidden(resolved.spoken.isEmpty)
        if hasWith, let with = node.props["with"], Modified.named(with).contains("color") {
            base
        } else {
            let theme = renderTheme.theme
            let tone = node.props.isEmpty ? theme.ink : TextNodeStyle.tone(node.props["tone"] ?? "", theme: theme)
            base.foregroundStyle(tone)
        }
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
