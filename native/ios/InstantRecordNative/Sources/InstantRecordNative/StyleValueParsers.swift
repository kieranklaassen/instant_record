import SwiftUI

/// Vocabulary token converters and value parsers for `Modified` styles.
extension Modified {
    static func validFace(_ value: String?) -> String? {
        guard let value, value == "title" || value == "ui" || value == "reading" else { return nil }
        return value
    }

    /// Which of the theme's faces the element asks for, if it asks.
    static func resolvedFace(in list: [(name: String, value: String)]) -> String? {
        for one in list.reversed() where one.name == "face" {
            return validFace(one.value)
        }
        return nil
    }

    nonisolated static func number<S: StringProtocol>(_ text: S) -> CGFloat? { Double(text).flatMap { $0.isFinite ? CGFloat($0) : nil } }

    nonisolated static func opacity(_ text: String) -> Double {
        Double(min(max(number(text) ?? 1, 0), 1))
    }

    static func color(_ text: String, theme: Theme) -> Color? {
        switch text {
        case "tint": theme.tint
        case "ink", "primary": theme.ink
        case "muted", "secondary": theme.muted
        case "accent": theme.accent
        case "surface": theme.surface
        case "page": theme.page
        case "fill": theme.fill
        case "red": .red
        case "orange": .orange
        case "yellow": .yellow
        case "green": .green
        case "mint": .mint
        case "teal": .teal
        case "cyan": .cyan
        case "blue": .blue
        case "indigo": .indigo
        case "purple": .purple
        case "pink": .pink
        case "brown": .brown
        case "gray": .gray
        case "white": .white
        case "black": .black
        case "clear": .clear
        default: Color(hex: text)
        }
    }

    static func font(_ text: String) -> Font? { style(text).map { Font.system($0) } }

    static func font(_ text: String, theme: Theme, face: String?) -> Font? {
        style(text).flatMap { theme.font($0, face: face) } ?? font(text)
    }

    static func style(_ text: String) -> Font.TextStyle? {
        switch text {
        case "largeTitle": .largeTitle
        case "title": .title
        case "title2": .title2
        case "title3": .title3
        case "headline": .headline
        case "subheadline": .subheadline
        case "body": .body
        case "callout": .callout
        case "footnote": .footnote
        case "caption": .caption
        case "caption2": .caption2
        default: nil
        }
    }

    /// The largest the person's text size may make it.
    static func typeSize(_ text: String) -> DynamicTypeSize? {
        switch text {
        case "small": .small
        case "medium": .medium
        case "large": .large
        case "xLarge": .xLarge
        case "xxLarge": .xxLarge
        case "xxxLarge": .xxxLarge
        case "accessibility1": .accessibility1
        case "accessibility2": .accessibility2
        case "accessibility3": .accessibility3
        default: nil
        }
    }

    static func weight(_ text: String) -> Font.Weight? {
        switch text {
        case "ultraLight": .ultraLight
        case "thin": .thin
        case "light": .light
        case "regular": .regular
        case "medium": .medium
        case "semibold": .semibold
        case "bold": .bold
        case "heavy": .heavy
        case "black": .black
        default: nil
        }
    }

    nonisolated static func alignment(_ text: String) -> Alignment {
        switch text {
        case "leading": .leading
        case "trailing": .trailing
        case "top": .top
        case "bottom": .bottom
        case "topLeading": .topLeading
        case "topTrailing": .topTrailing
        case "bottomLeading": .bottomLeading
        case "bottomTrailing": .bottomTrailing
        default: .center
        }
    }

    nonisolated static func detents(_ text: String) -> Set<PresentationDetent> {
        guard !text.isEmpty else { return [] }
        var out: Set<PresentationDetent> = []
        for token in text.split(whereSeparator: \.isWhitespace) {
            switch token {
            case "medium":
                out.insert(.medium)
            case "large":
                out.insert(.large)
            default:
                if let n = Self.number(token), n > 0 {
                    out.insert(n <= 1 ? .fraction(n) : .height(n))
                }
            }
        }
        return out
    }

    enum MaskShape: Equatable, Sendable {
        case capsule
        case circle
        case rounded(CGFloat)
    }

    nonisolated static func maskShape(_ text: String) -> MaskShape? {
        switch containerShape(text) {
        case .capsule: .capsule
        case .circle: .circle
        case .rounded(let radius): .rounded(radius)
        case .rectangle, nil: nil
        }
    }

    enum ContainerShapeKind: Equatable, Sendable {
        case capsule
        case circle
        case rectangle
        case rounded(CGFloat)
    }

    nonisolated static func containerShape(_ text: String) -> ContainerShapeKind? {
        guard !text.isEmpty else { return nil }
        let parts = text.split(whereSeparator: \.isWhitespace)
        switch parts.first {
        case "capsule" where parts.count == 1:
            return .capsule
        case "circle" where parts.count == 1:
            return .circle
        case "rectangle" where parts.count == 1:
            return .rectangle
        case "rounded" where parts.count == 1:
            return .rounded(12)
        case "rounded" where parts.count == 2:
            guard let n = Self.number(parts[1]) else { return nil }
            return .rounded(max(0, n))
        default:
            return nil
        }
    }

    struct BorderSpec: Equatable, Sendable {
        let color: Color?
        let width: CGFloat
        let rectangular: Bool
    }

    static func borderSpec(_ text: String, theme: Theme) -> BorderSpec {
        guard !text.isEmpty else {
            return BorderSpec(color: nil, width: 1, rectangular: false)
        }
        var parts = text.split(whereSeparator: \.isWhitespace)[...]
        var rectangular = false
        if parts.first == "rectangle" {
            rectangular = true
            parts = parts.dropFirst()
        }
        guard let colorToken = parts.first else {
            return BorderSpec(color: nil, width: 1, rectangular: rectangular)
        }
        let parsedColor = Self.color(String(colorToken), theme: theme)
        let width: CGFloat
        if parts.count == 2, let n = Self.number(parts[parts.index(after: parts.startIndex)]) {
            width = max(0, n)
        } else {
            width = 1
        }
        return BorderSpec(color: parsedColor, width: width, rectangular: rectangular)
    }

    enum LineHeightSpec: Equatable, Sendable {
        case normal
        case tight
        case loose
        case variable
        case multiple(CGFloat)
        case exact(CGFloat)
        case leading(CGFloat)
    }

    nonisolated static func lineHeight(_ text: String) -> LineHeightSpec? {
        guard !text.isEmpty else { return nil }
        let parts = text.split(whereSeparator: \.isWhitespace)
        switch parts.first {
        case "normal" where parts.count == 1:
            return .normal
        case "tight" where parts.count == 1:
            return .tight
        case "loose" where parts.count == 1:
            return .loose
        case "variable" where parts.count == 1:
            return .variable
        case "multiple" where parts.count == 2:
            guard let n = Self.number(parts[1]), n > 0 else { return nil }
            return .multiple(n)
        case "exact" where parts.count == 2:
            guard let n = Self.number(parts[1]), n > 0 else { return nil }
            return .exact(n)
        case "leading" where parts.count == 2:
            guard let n = Self.number(parts[1]), n >= 0 else { return nil }
            return .leading(n)
        default:
            return nil
        }
    }

    nonisolated static func keyEquivalent(_ raw: String) -> KeyEquivalent? {
        switch raw {
        case "return": return .return
        case "escape": return .escape
        case "space": return .space
        case "tab": return .tab
        case "delete": return .delete
        case "delete-forward": return .deleteForward
        case "up": return .upArrow
        case "down": return .downArrow
        case "left": return .leftArrow
        case "right": return .rightArrow
        case "home": return .home
        case "end": return .end
        case "page-up": return .pageUp
        case "page-down": return .pageDown
        default:
            guard raw.count == 1,
                  let char = raw.first,
                  !char.isWhitespace,
                  !char.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
                return nil
            }
            return KeyEquivalent(char)
        }
    }

    static func fontDesign(_ text: String) -> Font.Design {
        switch text {
        case "serif": .serif
        case "rounded": .rounded
        case "monospaced": .monospaced
        default: .default
        }
    }

    static func textAlignment(_ text: String) -> TextAlignment {
        switch text {
        case "leading": .leading
        case "trailing": .trailing
        default: .center
        }
    }

    static func textCase(_ text: String) -> Text.Case? {
        switch text {
        case "upper": .uppercase
        case "lower": .lowercase
        default: nil
        }
    }

    static func fontWidth(_ text: String) -> Font.Width {
        switch text {
        case "compressed": .compressed
        case "condensed": .condensed
        case "expanded": .expanded
        default: .standard
        }
    }

    static func truncationMode(_ text: String) -> Text.TruncationMode {
        switch text {
        case "head": .head
        case "middle": .middle
        default: .tail
        }
    }

    static func blendMode(_ text: String) -> BlendMode {
        switch text {
        case "multiply": .multiply
        case "screen": .screen
        case "overlay": .overlay
        default: .normal
        }
    }

    static func controlSize(_ text: String) -> ControlSize {
        switch text {
        case "mini": .mini
        case "small": .small
        case "large": .large
        case "extraLarge": .extraLarge
        default: .regular
        }
    }

    static func symbolRendering(_ text: String) -> SymbolRenderingMode {
        switch text {
        case "hierarchical": .hierarchical
        case "palette": .palette
        case "multicolor": .multicolor
        default: .monochrome
        }
    }

    static func scrollAnchor(_ text: String) -> UnitPoint {
        switch text {
        case "top": .top
        case "bottom": .bottom
        case "leading": .leading
        case "trailing": .trailing
        default: .center
        }
    }

    static func dismissKeyboardMode(_ text: String) -> ScrollDismissesKeyboardMode {
        switch text {
        case "immediately": .immediately
        case "never": .never
        default: .interactively
        }
    }

    static func submitLabelValue(_ text: String) -> SubmitLabel {
        switch text {
        case "done": .done
        case "go": .go
        case "send": .send
        case "join": .join
        case "route": .route
        case "search": .search
        case "next": .next
        case "continue": .continue
        default: .return
        }
    }
}
