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
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduced

    /// What an animated element is drawn from.
    private struct Drawn: Equatable {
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
        return text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 1)
            return parts.first.map { (String($0), parts.count > 1 ? String(parts[1]) : "") }
        }
    }

    func body(content: Content) -> some View {
        list.reduce(AnyView(content)) { view, one in AnyView(apply(one.name, one.value, to: view)) }
    }

    /// Which of the theme's faces the element asks for, if it asks.
    private var face: String? {
        guard let value = list.last(where: { $0.name == "face" })?.value else { return nil }
        return (value == "title" || value == "ui" || value == "reading") ? value : nil
    }

    private nonisolated static func number<S: StringProtocol>(_ text: S) -> CGFloat? { Double(text).flatMap { $0.isFinite ? CGFloat($0) : nil } }
    private func number(_ text: String) -> CGFloat? { Self.number(text) }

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

    private func weight(_ text: String) -> Font.Weight? {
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

    nonisolated static func navigationDocumentURL(_ raw: String) -> URL? {
        guard let url = URL.web(raw), let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    private func fontDesign(_ text: String) -> Font.Design {
        switch text {
        case "serif": .serif
        case "rounded": .rounded
        case "monospaced": .monospaced
        default: .default
        }
    }

    private func textAlignment(_ text: String) -> TextAlignment {
        switch text {
        case "leading": .leading
        case "trailing": .trailing
        default: .center
        }
    }

    private func textCase(_ text: String) -> Text.Case? {
        switch text {
        case "upper": .uppercase
        case "lower": .lowercase
        default: nil
        }
    }

    private func fontWidth(_ text: String) -> Font.Width {
        switch text {
        case "compressed": .compressed
        case "condensed": .condensed
        case "expanded": .expanded
        default: .standard
        }
    }

    private func truncationMode(_ text: String) -> Text.TruncationMode {
        switch text {
        case "head": .head
        case "middle": .middle
        default: .tail
        }
    }

    private func blendMode(_ text: String) -> BlendMode {
        switch text {
        case "multiply": .multiply
        case "screen": .screen
        case "overlay": .overlay
        default: .normal
        }
    }

    private func controlSize(_ text: String) -> ControlSize {
        switch text {
        case "mini": .mini
        case "small": .small
        case "large": .large
        case "extraLarge": .extraLarge
        default: .regular
        }
    }

    private func symbolRendering(_ text: String) -> SymbolRenderingMode {
        switch text {
        case "hierarchical": .hierarchical
        case "palette": .palette
        case "multicolor": .multicolor
        default: .monochrome
        }
    }

    private func scrollAnchor(_ text: String) -> UnitPoint {
        switch text {
        case "top": .top
        case "bottom": .bottom
        case "leading": .leading
        case "trailing": .trailing
        default: .center
        }
    }

    private func dismissKeyboardMode(_ text: String) -> ScrollDismissesKeyboardMode {
        switch text {
        case "immediately": .immediately
        case "never": .never
        default: .interactively
        }
    }

    private func submitLabelValue(_ text: String) -> SubmitLabel {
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

    @ViewBuilder private func apply(_ name: String, _ value: String, to view: AnyView) -> some View {
        switch name {
        // Text
        case "font", "weight", "design", "bold", "italic", "underline", "strike", "lines", "align", "tracking", "case", "monospaced", "monospaced-text", "selectable", "scale", "truncate", "line-spacing", "line-height", "font-width", "type-size", "face":
            text(name, value, view)
        // Room
        case "padding", "padding-x", "padding-y", "padding-top", "padding-bottom", "width", "height", "max-width", "fill", "fill-width", "fill-height", "fixed", "ratio", "offset-x", "offset-y", "priority", "z":
            room(name, value, view)
        // Look
        case "color", "background", "tint", "corner", "border", "shadow", "opacity", "blur", "glass", "material", "clip", "mask", "container-shape", "saturation", "contrast", "brightness", "grayscale", "hue", "invert", "blend", "gradient":
            look(name, value, view)
        default: behave(name, value, view)
        }
    }

    @ViewBuilder private func text(_ name: String, _ value: String, _ view: AnyView) -> some View {
        switch name {
        case "font": if let font = Self.style(value).flatMap({ theme.font($0, face: face) }) ?? Self.font(value) { view.font(font) } else { view }
        case "face": view  // the text, or "font", sets it: it needs the style
        case "weight": view.fontWeight(weight(value))
        case "design": view.fontDesign(fontDesign(value))
        case "bold": view.bold(value != "false")
        case "italic": view.italic(value != "false")
        case "underline": view.underline(value != "false")
        case "strike": view.strikethrough(value != "false")
        case "lines": view.lineLimit(Int(value))
        case "align": view.multilineTextAlignment(textAlignment(value))
        case "tracking": view.tracking(number(value) ?? 0)
        case "case": view.textCase(textCase(value))
        case "monospaced": view.monospacedDigit()
        case "monospaced-text": view.monospaced(value != "false")
        case "selectable": view.textSelection(.enabled)
        case "line-spacing": view.lineSpacing(max(0, number(value) ?? 0))
        case "line-height": lineHeight(view, value)
        case "font-width": view.fontWidth(fontWidth(value))
        case "type-size": if let size = Self.typeSize(value) { view.dynamicTypeSize(...size) } else { view }
        case "scale": view.minimumScaleFactor(min(max(number(value) ?? 1, 0.1), 1))
        default: view.truncationMode(truncationMode(value))
        }
    }

    @ViewBuilder private func room(_ name: String, _ value: String, _ view: AnyView) -> some View {
        switch name {
        case "padding": if let n = number(value) { view.padding(n) } else { view.padding() }
        case "padding-x": view.padding(.horizontal, number(value))
        case "padding-y": view.padding(.vertical, number(value))
        case "padding-top": view.padding(.top, number(value))
        case "padding-bottom": view.padding(.bottom, number(value))
        case "width": view.frame(width: number(value).map { max(0, $0) })
        case "height": view.frame(height: number(value).map { max(0, $0) })
        case "max-width": view.frame(maxWidth: number(value).map { max(0, $0) })
        case "fill": view.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: Self.alignment(value))
        case "fill-width": view.frame(maxWidth: .infinity, alignment: Self.alignment(value))
        case "fill-height": view.frame(maxHeight: .infinity, alignment: Self.alignment(value))
        case "fixed": view.fixedSize()
        case "ratio": if let n = number(value), n > 0 { view.aspectRatio(n, contentMode: .fit) } else { view }
        case "offset-x": view.offset(x: number(value) ?? 0)
        case "offset-y": view.offset(y: number(value) ?? 0)
        case "priority": view.layoutPriority(Double(number(value) ?? 0))
        default: view.zIndex(Double(number(value) ?? 0))
        }
    }

    @ViewBuilder private func look(_ name: String, _ value: String, _ view: AnyView) -> some View {
        switch name {
        case "color": if let color = color(value) { view.foregroundStyle(color) } else { view }
        case "background": if let color = color(value) { view.background(color) } else { view }
        case "tint": view.tint(color(value))
        case "corner":
            let radius = max(0, number(value) ?? 12)
            let radii = Self.corners(value) ?? RectangleCornerRadii(topLeading: radius, bottomLeading: radius, bottomTrailing: radius, topTrailing: radius)
            view.clipShape(UnevenRoundedRectangle(cornerRadii: radii, style: .continuous))
        case "border":
            let spec = Self.borderSpec(value, theme: theme)
            let stroke = spec.color ?? theme.hairline ?? .gray.opacity(0.3)
            view
                .border(spec.rectangular ? stroke : .clear, width: spec.rectangular ? spec.width : 0)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(spec.rectangular ? .clear : stroke, lineWidth: spec.rectangular ? 0 : spec.width))
        case "shadow": view.shadow(color: .black.opacity(0.18), radius: max(0, number(value) ?? 6), y: 2)
        case "opacity": view.opacity(Double(min(max(number(value) ?? 1, 0), 1)))
        case "blur": view.blur(radius: max(0, number(value) ?? 0))
        case "glass": glass(view)
        case "material": view.background(.regularMaterial)
        case "clip": if value == "capsule" { view.clipShape(Capsule()) } else if value == "circle" { view.clipShape(Circle()) } else { view.clipped() }
        case "mask":
            switch Self.maskShape(value) {
            case .capsule: view.mask { Capsule() }
            case .circle: view.mask { Circle() }
            case .rounded(let radius): view.mask { RoundedRectangle(cornerRadius: radius, style: .continuous) }
            case nil: view
            }
        case "container-shape":
            switch Self.containerShape(value) {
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
        case "blend": view.blendMode(blendMode(value))
        default:
            view.background(LinearGradient(colors: value.split(separator: " ").compactMap { color(String($0)) }, startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }

    @ViewBuilder private func glass(_ view: AnyView) -> some View {
        if #available(iOS 26, macOS 26, *) { view.glassEffect() } else { view.background(.ultraThinMaterial, in: Capsule()) }
    }

    @ViewBuilder private func lineHeight(_ view: AnyView, _ value: String) -> some View {
        if #available(iOS 26, macOS 26, *), let spec = Self.lineHeight(value) {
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

    @ViewBuilder private func behave(_ name: String, _ value: String, _ view: AnyView) -> some View {
        switch name {
        case "rotate": view.rotationEffect(.degrees(Double(number(value) ?? 0)))
        case "rotate-3d": view.rotation3DEffect(.degrees(Double(number(value) ?? 0)), axis: (x: 0, y: 1, z: 0))
        case "zoom": view.scaleEffect(number(value) ?? 1)
        case "transform": if let affine = Self.transform(value) { view.transformEffect(affine) } else { view }
        case "hidden": if value == "false" { view } else { view.hidden() }
        case "disabled": view.disabled(value != "false")
        case "badge": view.badge(value)
        case "label": view.accessibilityLabel(value)
        case "hint": view.accessibilityHint(value)
        case "value": view.accessibilityValue(value)
        case "input-labels":
            let labels = Self.inputLabels(value)
            if labels.isEmpty { view } else { view.accessibilityInputLabels(labels) }
        case "custom-content":
            if let content = Self.customContent(value) {
                view.accessibilityCustomContent(Text(content.label), Text(content.value))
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
        case "on-appear": if let action = Self.actionName(value) { view.onAppear { act(action) } } else { view }
        case "on-disappear": if let action = Self.actionName(value) { view.onDisappear { act(action) } } else { view }
        case "on-rename": if let action = Self.actionName(value) { view.renameAction { act(action) } } else { view }
        case "button": button(view, value)
        case "size": view.controlSize(controlSize(value))
        case "symbol": if reduced { view } else { symbol(view, value) }
        case "rendering": view.symbolRenderingMode(symbolRendering(value))
        case "animate": view.animation(reduced ? nil : Motion.curve(value), value: Drawn(styles: list.map { $0.name + " " + $0.value }, node: node))
        case "number": view.contentTransition(.numericText())
        case "separator": view.listRowSeparator(value == "hidden" ? .hidden : .visible)
        case "row-background": view.listRowBackground(color(value))
        case "insets": view.listRowInsets(EdgeInsets(top: number(value) ?? 0, leading: number(value) ?? 0, bottom: number(value) ?? 0, trailing: number(value) ?? 0))
        case "list": list(view, value)
        case "labels": if value == "hidden" { view.labelsHidden() } else { view }
        case "indicators": view.scrollIndicators(value == "hidden" ? .hidden : .automatic)
        case "snap": view.scrollTargetBehavior(.viewAligned)
        case "anchor": view.defaultScrollAnchor(scrollAnchor(value))
        case "dismiss-keyboard": view.scrollDismissesKeyboard(dismissKeyboardMode(value))
        case "autocorrect": view.autocorrectionDisabled(value == "false")
        case "submit": view.submitLabel(submitLabelValue(value))
        case "content-type": contentType(view, value)
        case "shortcut": shortcut(view, value)
        case "copyable":
            if #available(iOS 27, macOS 13, *), !value.isEmpty {
                view.copyable([value])
            } else {
                view
            }
        case "dialog-icon":
            #if !os(visionOS)
            view.dialogIcon(Self.dialogIconSymbol(value).map { Image(systemName: $0) })
            #else
            view
            #endif
        case "draggable": view.draggable(value)
        case "navigation-document": if let url = Self.navigationDocumentURL(value) { view.navigationDocument(url) } else { view }
        case "user-activity":
            if let spec = Self.userActivity(value) {
                let title = spec.title
                view.userActivity(spec.type) { activity in
                    activity.title = title
                }
            } else {
                view
            }
        case "subtitle": if #available(iOS 26, macOS 11, *) { view.navigationSubtitle(value) } else { view }
        case "scheme": view.environment(\.colorScheme, value == "dark" ? .dark : .light)
        case "keyboard": keyboard(view, value)
        case "safe": view.ignoresSafeArea()
        case "detents":
            let parsed = Self.detents(value)
            if parsed.isEmpty { view } else { view.presentationDetents(parsed) }
        case "help": view.help(value)
        default: GeneratedModifiers.apply(name, value, to: view, theme: theme)
        }
    }

    @ViewBuilder private func button(_ view: AnyView, _ value: String) -> some View {
        switch value {
        case "prominent": view.buttonStyle(.borderedProminent)
        case "bordered": view.buttonStyle(.bordered)
        case "plain": view.buttonStyle(.plain)
        case "glass": if #available(iOS 26, macOS 26, *) { view.buttonStyle(.glass) } else { view.buttonStyle(.bordered) }
        case "glass-prominent": if #available(iOS 26, macOS 26, *) { view.buttonStyle(.glassProminent) } else { view.buttonStyle(.borderedProminent) }
        default: view.buttonStyle(.borderless)
        }
    }

    @ViewBuilder private func symbol(_ view: AnyView, _ value: String) -> some View {
        switch value {
        case "pulse": view.symbolEffect(.pulse)
        case "variable": view.symbolEffect(.variableColor)
        case "bounce": if #available(iOS 18, macOS 15, *) { view.symbolEffect(.bounce) } else { view }
        case "wiggle": if #available(iOS 18, macOS 15, *) { view.symbolEffect(.wiggle) } else { view }
        case "rotate": if #available(iOS 18, macOS 15, *) { view.symbolEffect(.rotate) } else { view }
        case "breathe": if #available(iOS 18, macOS 15, *) { view.symbolEffect(.breathe) } else { view }
        default: view
        }
    }

    @ViewBuilder private func list(_ view: AnyView, _ value: String) -> some View {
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
    @ViewBuilder private func contentType(_ view: AnyView, _ value: String) -> some View {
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
    @ViewBuilder private func shortcut(_ view: AnyView, _ value: String) -> some View {
        switch value {
        case "return": view.keyboardShortcut(.defaultAction)
        case "escape": view.keyboardShortcut(.cancelAction)
        default: if value.count == 1, let key = value.first { view.keyboardShortcut(KeyEquivalent(key)) } else { view }
        }
    }

    @ViewBuilder private func keyboard(_ view: AnyView, _ value: String) -> some View {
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
