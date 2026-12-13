import SwiftUI

/// SwiftUI's modifiers on anything a Ruby screen draws, in the order Ruby
/// gave them:
///
///     text("Hello").styled("font", "title2").styled("padding", "12").styled("glass")
///
/// A name this app does not know, or a value it cannot read, changes nothing,
/// so that newer Ruby is drawn by an older app.
struct Modified: ViewModifier {
    let list: [(name: String, value: String)]
    let act: (String) -> Void
    /// The element, whose every change `animate` is for. A widget has none.
    var node: Node?
    var route: Route? = nil
    var host: AppHost? = nil
    @Environment(\.theme) private var theme

    /// What an animated element is drawn from.
    fileprivate struct Drawn: Equatable {
        let styles: [String]
        let node: Node?
    }

    /// The styles an element names, also those it names for some of the time.
    static func named(_ text: String) -> Set<String> {
        guard !text.isEmpty else { return [] }
        return Set(parse(text).flatMap { one in
            one.name == "when" ? [one.name] + one.value.split(separator: " ", maxSplits: 3).dropFirst(2).prefix(1).map(String.init) : [one.name]
        })
    }

    /// "name value" a line, as Node#styled writes them.
    nonisolated static func parse(_ text: String) -> [(name: String, value: String)] {
        guard !text.isEmpty else { return [] }
        if let parsed = text.utf8.withContiguousStorageIfAvailable({ Self.parseUTF8($0) }) {
            return parsed
        }
        var copy = text
        return copy.withUTF8 { Self.parseUTF8($0) }
    }

    private nonisolated static func parseUTF8(_ buffer: UnsafeBufferPointer<UInt8>) -> [(name: String, value: String)] {
        guard let base = buffer.baseAddress else { return [] }
        let count = buffer.count
        var out: [(name: String, value: String)] = []
        out.reserveCapacity(4)
        var i = 0
        while i < count {
            var lineEnd = i
            while lineEnd < count && base[lineEnd] != 0x0A { lineEnd += 1 }
            var nameStart = i
            while nameStart < lineEnd && base[nameStart] == 0x20 { nameStart += 1 }
            if nameStart < lineEnd {
                var nameEnd = nameStart
                while nameEnd < lineEnd && base[nameEnd] != 0x20 { nameEnd += 1 }
                let name = String(decoding: UnsafeBufferPointer(start: base.advanced(by: nameStart), count: nameEnd - nameStart), as: UTF8.self)
                let valStart = nameEnd < lineEnd ? nameEnd + 1 : lineEnd
                let value = valStart < lineEnd
                    ? String(decoding: UnsafeBufferPointer(start: base.advanced(by: valStart), count: lineEnd - valStart), as: UTF8.self)
                    : ""
                out.append((name, value))
            }
            i = lineEnd < count ? lineEnd + 1 : count
        }
        return out
    }

    func body(content: Content) -> some View {
        content.modifier(StyleListModifier(list: list[...], fullList: list, act: act, node: node, theme: theme, route: route, host: host))
    }

    /// Which of the theme's faces the element asks for, if it asks.
    static func resolvedFace(in list: [(name: String, value: String)]) -> String? {
        for one in list.reversed() where one.name == "face" {
            return (one.value == "title" || one.value == "ui" || one.value == "reading") ? one.value : nil
        }
        return nil
    }

    nonisolated static func number<S: StringProtocol>(_ text: S) -> CGFloat? { Double(text).flatMap { $0.isFinite ? CGFloat($0) : nil } }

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

    private func color(_ text: String) -> Color? { Self.color(text, theme: theme) }

    static func font(_ text: String) -> Font? { style(text).map { Font.system($0) } }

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

    nonisolated static func corners(_ text: String) -> RectangleCornerRadii? {
        guard text.contains(where: \.isWhitespace) else { return nil }
        let parts = text.split(whereSeparator: \.isWhitespace)
        guard parts.count == 4,
              let tl = Self.number(parts[0]),
              let tr = Self.number(parts[1]),
              let br = Self.number(parts[2]),
              let bl = Self.number(parts[3]) else { return nil }
        return RectangleCornerRadii(
            topLeading: max(0, tl),
            bottomLeading: max(0, bl),
            bottomTrailing: max(0, br),
            topTrailing: max(0, tr)
        )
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

    nonisolated static func dialogIconSymbol(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : Icons.symbol(trimmed)
    }

    nonisolated static func actionName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated static func inputLabels(_ raw: String) -> [String] {
        raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    struct CustomContentSpec: Equatable, Sendable {
        let label: String
        let value: String
    }

    nonisolated static func customContent(_ raw: String) -> CustomContentSpec? {
        guard let colon = raw.firstIndex(of: ":") else { return nil }
        let label = raw[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
        let value = raw[raw.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, !value.isEmpty else { return nil }
        return CustomContentSpec(label: label, value: value)
    }

    struct UserActivitySpec: Equatable, Sendable {
        let type: String
        let title: String?
    }

    struct ContinueUserActivitySpec: Equatable, Sendable {
        let type: String
        let action: String
    }

    nonisolated static func userActivity(_ raw: String) -> UserActivitySpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
        guard let first = parts.first else { return nil }
        let type = String(first)
        guard isReverseDNS(type) else { return nil }
        let title = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return UserActivitySpec(type: type, title: title.isEmpty ? nil : title)
    }

    nonisolated static func continueUserActivity(_ raw: String) -> ContinueUserActivitySpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
        guard parts.count == 2 else { return nil }
        let type = String(parts[0])
        guard isReverseDNS(type) else { return nil }
        let action = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !action.isEmpty else { return nil }
        return ContinueUserActivitySpec(type: type, action: action)
    }

    private nonisolated static func isReverseDNS(_ value: String) -> Bool {
        let segments = value.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count >= 2 else { return false }
        return segments.allSatisfy { segment in
            guard let first = segment.first, first.isASCII, first.isLetter || first.isNumber else { return false }
            return segment.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        }
    }

    nonisolated static func transform(_ raw: String) -> CGAffineTransform? {
        let parts = raw.split(whereSeparator: \.isWhitespace)
        guard parts.count == 6,
              let a = Self.number(parts[0]),
              let b = Self.number(parts[1]),
              let c = Self.number(parts[2]),
              let d = Self.number(parts[3]),
              let tx = Self.number(parts[4]),
              let ty = Self.number(parts[5]) else { return nil }
        return CGAffineTransform(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
    }

    struct HoverSpec: Equatable, Sendable {
        let enter: String
        let leave: String?

        nonisolated func handle(hovering: Bool, perform: (String) -> Void) {
            if hovering {
                perform(enter)
            } else if let leave {
                perform(leave)
            }
        }
    }

    nonisolated static func hoverSpec(_ raw: String) -> HoverSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("$") {
            let local = String(trimmed.dropFirst())
            guard !local.isEmpty, !local.contains(where: \.isWhitespace), !local.contains(";") else { return nil }
            return HoverSpec(enter: "local:set \(local) true", leave: "local:set \(local) false")
        }
        let parts = trimmed.split(separator: ";", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let enter = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !enter.isEmpty else { return nil }
        if parts.count == 1 {
            return HoverSpec(enter: enter, leave: nil)
        }
        let leave = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !leave.isEmpty else { return nil }
        return HoverSpec(enter: enter, leave: leave)
    }

    struct KeyPressSpec: Equatable, Sendable {
        let key: KeyEquivalent
        let action: String

        nonisolated func handle(_ pressed: KeyEquivalent, modifiers: EventModifiers = [], perform: (String) -> Void) -> KeyPress.Result {
            guard pressed == key, modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
            perform(action)
            return .handled
        }
    }

    struct TaskSpec: Hashable, Sendable {
        let id: String?
        let action: String
    }

    nonisolated static func taskSpec(_ raw: String) -> TaskSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ";", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        if parts.count == 1 {
            return TaskSpec(id: nil, action: trimmed)
        }
        let id = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let action = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !action.isEmpty else { return nil }
        return TaskSpec(id: id, action: action)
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

    nonisolated static func keyPress(_ raw: String) -> KeyPressSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
        guard parts.count == 2, let key = keyEquivalent(String(parts[0])) else { return nil }
        let action = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !action.isEmpty else { return nil }
        return KeyPressSpec(key: key, action: action)
    }

    nonisolated static func navigationDocumentURL(_ raw: String) -> URL? {
        guard let url = URL.web(raw), let host = url.host, !host.isEmpty else { return nil }
        return url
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
                    let radius = max(0, Modified.number(one.value) ?? 12)
                    corner = Modified.corners(one.value) ?? RectangleCornerRadii(
                        topLeading: radius, bottomLeading: radius, bottomTrailing: radius, topTrailing: radius
                    )
                case "opacity":
                    guard stage < 4 else { return nil }
                    stage = 4
                    opacity = Double(min(max(Modified.number(one.value) ?? 1, 0), 1))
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
            let font = fontToken.flatMap { token in
                Modified.style(token).flatMap { theme.font($0, face: face) } ?? Modified.font(token)
            }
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
        let face: String? = (scan.face == "title" || scan.face == "ui" || scan.face == "reading") ? scan.face : nil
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

private struct ReducedSymbolEffect: ViewModifier {
    let value: String
    @Environment(\.accessibilityReduceMotion) private var reduced

    @ViewBuilder func body(content: Content) -> some View {
        if reduced {
            content
        } else {
            switch value {
            case "pulse": content.symbolEffect(.pulse)
            case "variable": content.symbolEffect(.variableColor)
            case "bounce": if #available(iOS 18, macOS 15, *) { content.symbolEffect(.bounce) } else { content }
            case "wiggle": if #available(iOS 18, macOS 15, *) { content.symbolEffect(.wiggle) } else { content }
            case "rotate": if #available(iOS 18, macOS 15, *) { content.symbolEffect(.rotate) } else { content }
            case "breathe": if #available(iOS 18, macOS 15, *) { content.symbolEffect(.breathe) } else { content }
            default: content
            }
        }
    }
}

private struct ReducedAnimateEffect: ViewModifier {
    let value: String
    let drawn: Modified.Drawn
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        content.animation(reduced ? nil : Motion.curve(value), value: drawn)
    }
}

@MainActor
private struct OnTaskStep: ViewModifier {
    let spec: Modified.TaskSpec
    let act: (String) -> Void

    func body(content: Content) -> some View {
        content.task(id: spec) {
            act(spec.action)
        }
    }
}

private struct StyleStep: ViewModifier {
    let name: String
    let value: String
    let index: Int
    let fullList: [(name: String, value: String)]
    let act: (String) -> Void
    let node: Node?
    let theme: Theme
    let face: String?
    let route: Route?
    let host: AppHost?

    private func number(_ text: String) -> CGFloat? { Modified.number(text) }
    private func color(_ text: String) -> Color? { Modified.color(text, theme: theme) }

    func body(content: Content) -> some View {
        apply(name, value, to: content)
    }

    // Hot modifiers live in a small switch so common steps avoid constructing the full modifier enum.
    @ViewBuilder private func apply(_ name: String, _ value: String, to view: Content) -> some View {
        switch name {
        case "font": if let font = Modified.style(value).flatMap({ theme.font($0, face: face) }) ?? Modified.font(value) { view.font(font) } else { view }
        case "weight": view.fontWeight(Modified.weight(value))
        case "bold": view.bold(value != "false")
        case "lines": view.lineLimit(Int(value))
        case "monospaced": view.monospacedDigit()
        case "padding": if let n = number(value) { view.padding(n) } else { view.padding() }
        case "padding-x": view.padding(.horizontal, number(value))
        case "padding-y": view.padding(.vertical, number(value))
        case "color": if let color = color(value) { view.foregroundStyle(color) } else { view }
        case "background": if let color = color(value) { view.background(color) } else { view }
        case "corner":
            let radius = max(0, number(value) ?? 12)
            let radii = Modified.corners(value) ?? RectangleCornerRadii(topLeading: radius, bottomLeading: radius, bottomTrailing: radius, topTrailing: radius)
            view.clipShape(UnevenRoundedRectangle(cornerRadii: radii, style: .continuous))
        case "opacity": view.opacity(Double(min(max(number(value) ?? 1, 0), 1)))
        case "badge": view.badge(value)
        case "fill-width": view.frame(maxWidth: .infinity, alignment: Modified.alignment(value))
        default:
            view.modifier(RareStyleStep(name: name, value: value, index: index, fullList: fullList, act: act, node: node, theme: theme, face: face, route: route, host: host))
        }
    }
}

private struct RareStyleStep: ViewModifier {
    let name: String
    let value: String
    let index: Int
    let fullList: [(name: String, value: String)]
    let act: (String) -> Void
    let node: Node?
    let theme: Theme
    let face: String?
    let route: Route?
    let host: AppHost?

    private func number(_ text: String) -> CGFloat? { Modified.number(text) }
    private func color(_ text: String) -> Color? { Modified.color(text, theme: theme) }
    private func perform(_ action: String, values: [String: String]) {
        if let host, let route {
            host.perform(action, args: node?.args ?? [:], values: values, on: route)
        } else {
            act(action)
        }
    }

    func body(content: Content) -> some View {
        apply(name, value, to: content)
    }

    @ViewBuilder private func apply(_ name: String, _ value: String, to view: Content) -> some View {
        switch name {
        // Text
        case "design", "italic", "underline", "strike", "align", "tracking", "case", "monospaced-text", "selectable", "scale", "truncate", "line-spacing", "line-height", "font-width", "type-size", "face":
            text(name, value, view)
        // Room
        case "padding-top", "padding-bottom", "width", "height", "max-width", "fill", "fill-height", "fixed", "ratio", "offset-x", "offset-y", "priority", "z":
            room(name, value, view)
        // Look
        case "tint", "border", "shadow", "blur", "glass", "material", "clip", "mask", "container-shape", "saturation", "contrast", "brightness", "grayscale", "hue", "invert", "blend", "gradient":
            look(name, value, view)
        default: behave(name, value, view)
        }
    }

    @ViewBuilder private func text(_ name: String, _ value: String, _ view: Content) -> some View {
        switch name {
        case "face": view  // the text, or "font", sets it: it needs the style
        case "design": view.fontDesign(Modified.fontDesign(value))
        case "italic": view.italic(value != "false")
        case "underline": view.underline(value != "false")
        case "strike": view.strikethrough(value != "false")
        case "align": view.multilineTextAlignment(Modified.textAlignment(value))
        case "tracking": view.tracking(number(value) ?? 0)
        case "case": view.textCase(Modified.textCase(value))
        case "monospaced-text": view.monospaced(value != "false")
        case "selectable": view.textSelection(.enabled)
        case "line-spacing": view.lineSpacing(max(0, number(value) ?? 0))
        case "line-height": lineHeight(view, value)
        case "font-width": view.fontWidth(Modified.fontWidth(value))
        case "type-size": if let size = Modified.typeSize(value) { view.dynamicTypeSize(...size) } else { view }
        case "scale": view.minimumScaleFactor(min(max(number(value) ?? 1, 0.1), 1))
        default: view.truncationMode(Modified.truncationMode(value))
        }
    }

    @ViewBuilder private func room(_ name: String, _ value: String, _ view: Content) -> some View {
        switch name {
        case "padding-top": view.padding(.top, number(value))
        case "padding-bottom": view.padding(.bottom, number(value))
        case "width": view.frame(width: number(value).map { max(0, $0) })
        case "height": view.frame(height: number(value).map { max(0, $0) })
        case "max-width": view.frame(maxWidth: number(value).map { max(0, $0) })
        case "fill": view.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: Modified.alignment(value))
        case "fill-height": view.frame(maxHeight: .infinity, alignment: Modified.alignment(value))
        case "fixed": view.fixedSize()
        case "ratio": if let n = number(value), n > 0 { view.aspectRatio(n, contentMode: .fit) } else { view }
        case "offset-x": view.offset(x: number(value) ?? 0)
        case "offset-y": view.offset(y: number(value) ?? 0)
        case "priority": view.layoutPriority(Double(number(value) ?? 0))
        default: view.zIndex(Double(number(value) ?? 0))
        }
    }

    @ViewBuilder private func look(_ name: String, _ value: String, _ view: Content) -> some View {
        switch name {
        case "tint": view.tint(color(value))
        case "border":
            let spec = Modified.borderSpec(value, theme: theme)
            let stroke = spec.color ?? theme.hairline ?? .gray.opacity(0.3)
            view
                .border(spec.rectangular ? stroke : .clear, width: spec.rectangular ? spec.width : 0)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(spec.rectangular ? .clear : stroke, lineWidth: spec.rectangular ? 0 : spec.width))
        case "shadow": view.shadow(color: .black.opacity(0.18), radius: max(0, number(value) ?? 6), y: 2)
        case "blur": view.blur(radius: max(0, number(value) ?? 0))
        case "glass": glass(view)
        case "material": view.background(.regularMaterial)
        case "clip": if value == "capsule" { view.clipShape(Capsule()) } else if value == "circle" { view.clipShape(Circle()) } else { view.clipped() }
        case "mask":
            switch Modified.maskShape(value) {
            case .capsule: view.mask { Capsule() }
            case .circle: view.mask { Circle() }
            case .rounded(let radius): view.mask { RoundedRectangle(cornerRadius: radius, style: .continuous) }
            case nil: view
            }
        case "container-shape":
            switch Modified.containerShape(value) {
            case .capsule: view.containerShape(Capsule())
            case .circle: view.containerShape(Circle())
            case .rectangle: view.containerShape(Rectangle())
            case .rounded(let radius): view.containerShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            case nil: view
            }
        case "saturation": view.saturation(Double(number(value) ?? 1))
        case "contrast": view.contrast(Double(number(value) ?? 1))
        case "brightness": view.brightness(Double(number(value) ?? 0))
        case "grayscale": view.grayscale(Double(number(value) ?? 1))
        case "hue": view.hueRotation(.degrees(Double(number(value) ?? 0)))
        case "invert": view.colorInvert()
        case "blend": view.blendMode(Modified.blendMode(value))
        default:
            view.background(LinearGradient(colors: value.split(separator: " ").compactMap { color(String($0)) }, startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }

    @ViewBuilder private func glass(_ view: Content) -> some View {
        if #available(iOS 26, macOS 26, *) { view.glassEffect() } else { view.background(.ultraThinMaterial, in: Capsule()) }
    }

    @ViewBuilder private func lineHeight(_ view: Content, _ value: String) -> some View {
        if #available(iOS 26, macOS 26, *), let spec = Modified.lineHeight(value) {
            switch spec {
            case .normal: view.lineHeight(.normal)
            case .tight: view.lineHeight(.tight)
            case .loose: view.lineHeight(.loose)
            case .variable: view.lineHeight(.variable)
            case .multiple(let factor): view.lineHeight(.multiple(factor: factor))
            case .exact(let points): view.lineHeight(.exact(points: points))
            case .leading(let increase): view.lineHeight(.leading(increase: increase))
            }
        } else {
            view
        }
    }

    @ViewBuilder private func behave(_ name: String, _ value: String, _ view: Content) -> some View {
        switch name {
        case "rotate": view.rotationEffect(.degrees(Double(number(value) ?? 0)))
        case "rotate-3d": view.rotation3DEffect(.degrees(Double(number(value) ?? 0)), axis: (x: 0, y: 1, z: 0))
        case "zoom": view.scaleEffect(number(value) ?? 1)
        case "transform": if let affine = Modified.transform(value) { view.transformEffect(affine) } else { view }
        case "projection": if let matrix = FocusScopeAndClipboardModifiers.projectionTransform(value) { view.projectionEffect(matrix) } else { view }
        case "hidden": if value == "false" { view } else { view.hidden() }
        case "disabled": view.disabled(value != "false")
        case "label": view.accessibilityLabel(value)
        case "hint": view.accessibilityHint(value)
        case "value": view.accessibilityValue(value)
        case "input-labels":
            let labels = Modified.inputLabels(value)
            if labels.isEmpty { view } else { view.accessibilityInputLabels(labels) }
        case "custom-content":
            if let content = Modified.customContent(value) {
                view.accessibilityCustomContent(Text(content.label), Text(content.value))
            } else {
                view
            }
        case "accessibility-scroll-action":
            if let spec = PencilAndEventModifiers.accessibilityScrollActionSpec(value) {
                view.modifier(AccessibilityScrollActionStep(spec: spec, perform: perform))
            } else {
                view
            }
        case "heading": view.accessibilityAddTraits(.isHeader)
        case "decorative": view.accessibilityHidden(true)
        case "id": view.accessibilityIdentifier(value)
        case "redacted": view.redacted(reason: .placeholder)
        case "private": view.privacySensitive()
        case "tap": view.contentShape(Rectangle()).onTapGesture { act(value) }.accessibilityAddTraits(.isButton)
        case "long-press": view.onLongPressGesture { act(value) }
        case "on-appear": if let action = Modified.actionName(value) { view.onAppear { act(action) } } else { view }
        case "on-disappear": if let action = Modified.actionName(value) { view.onDisappear { act(action) } } else { view }
        case "on-rename": if let action = Modified.actionName(value) { view.renameAction { act(action) } } else { view }
        case "on-task":
            if let spec = Modified.taskSpec(value) {
                view.modifier(OnTaskStep(spec: spec, act: act))
            } else {
                view
            }
        case "on-change":
            if let spec = InteractiveModifiers.onChangeSpec(value), let host, let route {
                view.modifier(OnChangeStep(spec: spec, route: route, host: host, args: node?.args ?? [:]))
            } else {
                view
            }
        case "on-hover":
            if let spec = Modified.hoverSpec(value) {
                view.onHover { hovering in
                    spec.handle(hovering: hovering, perform: act)
                }
            } else {
                view
            }
        case "on-continuous-hover":
            if let spec = InteractiveModifiers.continuousHoverSpec(value) {
                view.modifier(OnContinuousHoverStep(spec: spec, perform: perform))
            } else {
                view
            }
        case "focused", "default-focus":
            if let host, let route,
               let plan = InteractiveModifiers.FocusStylePlan.resolve(from: fullList),
               plan.anchorIndex == index {
                view.modifier(FocusStep(plan: plan, route: route, host: host))
            } else {
                view
            }
        case "accessibility-focused", "accessibility-default-focus":
            if let host, let route,
               let plan = FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: fullList),
               plan.anchorIndex == index {
                view.modifier(AccessibilityFocusStep(plan: plan, route: route, host: host))
            } else {
                view
            }
        case "search-focused":
            if let host, let route,
               let plan = ScrollAndSearchModifiers.SearchFocusStylePlan.resolve(from: fullList),
               plan.anchorIndex == index {
                view.modifier(SearchFocusedStep(spec: plan.focusSpec, route: route, host: host))
            } else {
                view
            }
        case "search-scopes":
            if let host, let route,
               let plan = FocusScopeAndClipboardModifiers.SearchScopesStylePlan.resolve(from: fullList),
               plan.anchorIndex == index {
                view.modifier(SearchScopesStep(spec: plan.spec, route: route, host: host))
            } else {
                view
            }
        case "search-selection":
            if let host, let route,
               let plan = ScrollAndSearchModifiers.SearchSelectionStylePlan.resolve(from: fullList),
               plan.anchorIndex == index {
                view.modifier(SearchSelectionStep(spec: plan.spec, node: node, route: route, host: host))
            } else {
                view
            }
        case "find-navigator":
            if let host, let route,
               let plan = ScrollAndSearchModifiers.FindNavigatorStylePlan.resolve(from: fullList),
               plan.anchorIndex == index {
                view.modifier(FindNavigatorStep(spec: plan.spec, route: route, host: host))
            } else {
                view
            }
        case "on-scroll-visibility":
            if let spec = ScrollAndSearchModifiers.scrollVisibilitySpec(value) {
                view.modifier(OnScrollVisibilityStep(spec: spec, perform: perform))
            } else {
                view
            }
        case "on-scroll-target-visibility":
            if let spec = ScrollAndSearchModifiers.scrollVisibilitySpec(value) {
                view.modifier(OnScrollTargetVisibilityStep(spec: spec, perform: perform))
            } else {
                view
            }
        case "on-scroll-phase":
            if let spec = ScrollAndSearchModifiers.scrollPhaseSpec(value) {
                view.modifier(OnScrollPhaseStep(spec: spec, perform: perform))
            } else {
                view
            }
        case "on-scroll-geometry":
            if let spec = ScrollAndSearchModifiers.scrollGeometrySpec(value) {
                view.modifier(OnScrollGeometryStep(spec: spec, perform: perform))
            } else {
                view
            }
        case "on-geometry":
            if let spec = ScrollAndSearchModifiers.geometrySpec(value) {
                view.modifier(OnGeometryStep(spec: spec, perform: perform))
            } else {
                view
            }
        case "on-interactive-resize":
            if let spec = AccessibilityAndLayoutModifiers.interactiveResizeSpec(value), let host, let route {
                view.modifier(OnInteractiveResizeStep(spec: spec, route: route, host: host, args: node?.args ?? [:]))
            } else {
                view
            }
        case "on-pencil-double-tap":
            if let spec = PencilAndEventModifiers.pencilDoubleTapSpec(value) {
                view.modifier(OnPencilDoubleTapStep(spec: spec, perform: perform))
            } else {
                view
            }
        case "on-pencil-squeeze":
            if let spec = PencilAndEventModifiers.pencilSqueezeSpec(value) {
                view.modifier(OnPencilSqueezeStep(spec: spec, perform: perform))
            } else {
                view
            }
        case "coordinate-space":
            if let space = ScrollAndSearchModifiers.coordinateSpaceName(value) {
                view.coordinateSpace(.named(space))
            } else {
                view
            }
        case "alignment-guide":
            if let spec = AccessibilityAndLayoutModifiers.alignmentGuideSpec(value) {
                view.modifier(AlignmentGuideStep(spec: spec))
            } else {
                view
            }
        case "on-key-press":
            if let spec = Modified.keyPress(value) {
                view.onKeyPress(keys: [spec.key]) { press in
                    spec.handle(press.key, modifiers: press.modifiers, perform: act)
                }
            } else {
                view
            }
        case "button": button(view, value)
        case "size": view.controlSize(Modified.controlSize(value))
        case "symbol": view.modifier(ReducedSymbolEffect(value: value))
        case "rendering": view.symbolRenderingMode(Modified.symbolRendering(value))
        case "animate": view.modifier(ReducedAnimateEffect(value: value, drawn: Modified.Drawn(styles: fullList.map { $0.name + " " + $0.value }, node: node)))
        case "number": view.contentTransition(.numericText())
        case "separator": view.listRowSeparator(value == "hidden" ? .hidden : .visible)
        case "row-background": view.listRowBackground(color(value))
        case "insets": view.listRowInsets(EdgeInsets(top: number(value) ?? 0, leading: number(value) ?? 0, bottom: number(value) ?? 0, trailing: number(value) ?? 0))
        case "list": list(view, value)
        case "labels": if value == "hidden" { view.labelsHidden() } else { view }
        case "indicators": view.scrollIndicators(value == "hidden" ? .hidden : .automatic)
        case "snap": view.scrollTargetBehavior(.viewAligned)
        case "anchor": view.defaultScrollAnchor(Modified.scrollAnchor(value))
        case "dismiss-keyboard": view.scrollDismissesKeyboard(Modified.dismissKeyboardMode(value))
        case "autocorrect": view.autocorrectionDisabled(value == "false")
        case "submit": view.submitLabel(Modified.submitLabelValue(value))
        case "content-type": contentType(view, value)
        case "shortcut": shortcut(view, value)
        case "copyable":
            if #available(iOS 27, macOS 13, *), !value.isEmpty {
                view.copyable([value])
            } else {
                view
            }
        case "cuttable":
            if let spec = FocusScopeAndClipboardModifiers.cuttableSpec(value) {
                view.modifier(CuttableStep(spec: spec, perform: perform))
            } else {
                view
            }
        case "paste-destination":
            if let spec = FocusScopeAndClipboardModifiers.pasteDestinationSpec(value) {
                view.modifier(PasteDestinationStep(spec: spec, perform: perform))
            } else {
                view
            }
        case "dialog-icon":
            #if !os(visionOS)
            view.dialogIcon(Modified.dialogIconSymbol(value).map { Image(systemName: $0) })
            #else
            view
            #endif
        case "dismissal-confirmation":
            if let host, let route,
               let plan = DropAndDialogModifiers.DismissalConfirmationStylePlan.resolve(from: fullList),
               plan.anchorIndex == index {
                view.modifier(DismissalConfirmationStep(spec: plan.spec, route: route, host: host, args: node?.args ?? [:]))
            } else {
                view
            }
        case "file-dialog-directory":
            #if os(iOS) || os(macOS)
            if let directory = DropAndDialogModifiers.fileDialogDirectory(value) {
                view.fileDialogDefaultDirectory(directory.url)
            } else {
                view
            }
            #else
            view
            #endif
        case "file-dialog-url-enabled":
            if let plan = FileDialogModifiers.FileDialogURLEnabledStylePlan.resolve(from: fullList),
               plan.anchorIndex == index {
                view.modifier(FileDialogURLEnabledStep(spec: plan.spec))
            } else {
                view
            }
        case "file-importer":
            if let host, let route,
               let plan = FileDialogModifiers.FileImporterStylePlan.resolve(from: fullList),
               plan.anchorIndex == index {
                view.modifier(FileImporterStep(spec: plan.spec, route: route, host: host, args: node?.args ?? [:]))
            } else {
                view
            }
        case "file-exporter":
            if let host, let route,
               let plan = FileDialogModifiers.FileExporterStylePlan.resolve(from: fullList),
               plan.anchorIndex == index {
                view.modifier(FileExporterStep(spec: plan.spec, route: route, host: host, args: node?.args ?? [:]))
            } else {
                view
            }
        case "file-mover":
            if let host, let route,
               let plan = FileDialogModifiers.FileMoverStylePlan.resolve(from: fullList),
               plan.anchorIndex == index {
                view.modifier(FileMoverStep(spec: plan.spec, route: route, host: host, args: node?.args ?? [:]))
            } else {
                view
            }
        case "draggable": view.draggable(value)
        case "on-drag":
            if let payload = AccessibilityAndLayoutModifiers.onDragPayload(value) {
                view.modifier(OnDragStep(payload: payload))
            } else {
                view
            }
        case "on-drop":
            if let host, let route,
               let plan = DropAndDialogModifiers.OnDropStylePlan.resolve(from: fullList),
               plan.anchorIndex == index {
                view.modifier(OnDropStep(spec: plan.spec, route: route, host: host, args: node?.args ?? [:]))
            } else {
                view
            }
        case "drop-destination":
            if let spec = InteractiveModifiers.dropDestinationSpec(value) {
                view.modifier(DropDestinationStep(spec: spec, perform: perform))
            } else {
                view
            }
        case "navigation-document": if let url = Modified.navigationDocumentURL(value) { view.navigationDocument(url) } else { view }
        case "user-activity":
            if let spec = Modified.userActivity(value) {
                let title = spec.title
                view.userActivity(spec.type) { activity in
                    activity.title = title
                }
            } else {
                view
            }
        case "on-continue-user-activity":
            if let spec = Modified.continueUserActivity(value) {
                view.onContinueUserActivity(spec.type) { _ in
                    act(spec.action)
                }
            } else {
                view
            }
        case "external-events":
            if let plan = PencilAndEventModifiers.ExternalEventsStylePlan.resolve(from: fullList),
               plan.anchorIndex == index {
                view.modifier(ExternalEventsStep(spec: plan.spec))
            } else {
                view
            }
        case "subtitle": if #available(iOS 26, macOS 11, *) { view.navigationSubtitle(value) } else { view }
        case "scheme": view.environment(\.colorScheme, value == "dark" ? .dark : .light)
        case "keyboard": keyboard(view, value)
        case "safe": view.ignoresSafeArea()
        case "detents":
            let parsed = Modified.detents(value)
            if parsed.isEmpty { view } else { view.presentationDetents(parsed) }
        case "help": view.help(value)
        default:
            if GeneratedModifiers.names.contains(name) {
                GeneratedModifiers.apply(name, value, to: AnyView(view), theme: theme)
            } else {
                view
            }
        }
    }

    @ViewBuilder private func button(_ view: Content, _ value: String) -> some View {
        switch value {
        case "prominent": view.buttonStyle(.borderedProminent)
        case "bordered": view.buttonStyle(.bordered)
        case "plain": view.buttonStyle(.plain)
        case "glass": if #available(iOS 26, macOS 26, *) { view.buttonStyle(.glass) } else { view.buttonStyle(.bordered) }
        case "glass-prominent": if #available(iOS 26, macOS 26, *) { view.buttonStyle(.glassProminent) } else { view.buttonStyle(.borderedProminent) }
        default: view.buttonStyle(.borderless)
        }
    }

    @ViewBuilder private func list(_ view: Content, _ value: String) -> some View {
        switch value {
        case "plain": view.listStyle(.plain)
        case "sidebar": view.listStyle(.sidebar)
        #if os(iOS)
        case "grouped": view.listStyle(.grouped)
        case "inset": view.listStyle(.insetGrouped)
        #endif
        default: view
        }
    }

    // What the field is for, so that the phone can fill it in.
    @ViewBuilder private func contentType(_ view: Content, _ value: String) -> some View {
        #if os(iOS)
        let type: UITextContentType? = switch value {
        case "name": .name
        case "username": .username
        case "password": .password
        case "new-password": .newPassword
        case "code": .oneTimeCode
        case "email": .emailAddress
        case "phone": .telephoneNumber
        case "url": .URL
        case "organization": .organizationName
        case "address": .fullStreetAddress
        case "city": .addressCity
        case "postcode": .postalCode
        case "country": .countryName
        default: nil
        }
        if let type { view.textContentType(type) } else { view }
        #else
        view
        #endif
    }

    // With Command held, on a keyboard. "return" and "escape" stand alone.
    @ViewBuilder private func shortcut(_ view: Content, _ value: String) -> some View {
        switch value {
        case "return": view.keyboardShortcut(.defaultAction)
        case "escape": view.keyboardShortcut(.cancelAction)
        default: if value.count == 1, let key = value.first { view.keyboardShortcut(KeyEquivalent(key)) } else { view }
        }
    }

    @ViewBuilder private func keyboard(_ view: Content, _ value: String) -> some View {
        #if os(iOS)
        let type: UIKeyboardType = switch value {
        case "email": .emailAddress
        case "number": .numberPad
        case "decimal": .decimalPad
        case "phone": .phonePad
        case "url": .URL
        default: .default
        }
        view.keyboardType(type)
            .textInputAutocapitalization((value == "email" || value == "url") ? .never : .sentences)
        #else
        view
        #endif
    }
}
