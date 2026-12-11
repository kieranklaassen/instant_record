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
        Set(parse(text).flatMap { one in
            one.name == "when" ? [one.name] + one.value.split(separator: " ", maxSplits: 3).dropFirst(2).prefix(1).map(String.init) : [one.name]
        })
    }

    /// "name value" a line, as Node#styled writes them.
    static func parse(_ text: String) -> [(name: String, value: String)] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 1)
            return parts.first.map { (String($0), parts.count > 1 ? String(parts[1]) : "") }
        }
    }

    func body(content: Content) -> some View {
        list.reduce(AnyView(content)) { view, one in AnyView(apply(one.name, one.value, to: view)) }
    }

    /// Which of the theme's faces the element asks for, if it asks.
    private var face: String? { list.last { $0.name == "face" }.map(\.value).flatMap { ["title", "ui", "reading"].contains($0) ? $0 : nil } }

    private func number(_ text: String) -> CGFloat? { Double(text).flatMap { $0.isFinite ? CGFloat($0) : nil } }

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
        ["small": .small, "medium": .medium, "large": .large, "xLarge": .xLarge, "xxLarge": .xxLarge, "xxxLarge": .xxxLarge,
         "accessibility1": .accessibility1, "accessibility2": .accessibility2, "accessibility3": .accessibility3][text]
    }

    private func weight(_ text: String) -> Font.Weight? {
        ["ultraLight": .ultraLight, "thin": .thin, "light": .light, "regular": .regular, "medium": .medium,
         "semibold": .semibold, "bold": .bold, "heavy": .heavy, "black": .black][text]
    }

    private func alignment(_ text: String) -> Alignment {
        ["leading": .leading, "trailing": .trailing, "top": .top, "bottom": .bottom, "topLeading": .topLeading,
         "topTrailing": .topTrailing, "bottomLeading": .bottomLeading, "bottomTrailing": .bottomTrailing][text] ?? .center
    }

    @ViewBuilder private func apply(_ name: String, _ value: String, to view: AnyView) -> some View {
        switch name {
        // Text
        case "font", "weight", "design", "bold", "italic", "underline", "strike", "lines", "align", "tracking", "case", "monospaced", "selectable", "scale", "truncate", "line-spacing", "font-width", "type-size", "face":
            text(name, value, view)
        // Room
        case "padding", "padding-x", "padding-y", "padding-top", "padding-bottom", "width", "height", "max-width", "fill", "fill-width", "fill-height", "fixed", "ratio", "offset-x", "offset-y", "priority", "z":
            room(name, value, view)
        // Look
        case "color", "background", "tint", "corner", "border", "shadow", "opacity", "blur", "glass", "material", "clip", "saturation", "contrast", "brightness", "grayscale", "hue", "invert", "blend", "gradient":
            look(name, value, view)
        default: behave(name, value, view)
        }
    }

    @ViewBuilder private func text(_ name: String, _ value: String, _ view: AnyView) -> some View {
        switch name {
        case "font": if let font = Self.style(value).flatMap({ theme.font($0, face: face) }) ?? Self.font(value) { view.font(font) } else { view }
        case "face": view  // the text, or "font", sets it: it needs the style
        case "weight": view.fontWeight(weight(value))
        case "design": view.fontDesign(["serif": .serif, "rounded": .rounded, "monospaced": .monospaced][value] ?? .default)
        case "bold": view.bold(value != "false")
        case "italic": view.italic(value != "false")
        case "underline": view.underline(value != "false")
        case "strike": view.strikethrough(value != "false")
        case "lines": view.lineLimit(Int(value))
        case "align": view.multilineTextAlignment(["leading": .leading, "trailing": .trailing][value] ?? .center)
        case "tracking": view.tracking(number(value) ?? 0)
        case "case": view.textCase(["upper": .uppercase, "lower": .lowercase][value])
        case "monospaced": view.monospacedDigit()
        case "selectable": view.textSelection(.enabled)
        case "line-spacing": view.lineSpacing(max(0, number(value) ?? 0))
        case "font-width": view.fontWidth(["compressed": .compressed, "condensed": .condensed, "expanded": .expanded][value] ?? .standard)
        case "type-size": if let size = Self.typeSize(value) { view.dynamicTypeSize(...size) } else { view }
        case "scale": view.minimumScaleFactor(min(max(number(value) ?? 1, 0.1), 1))
        default: view.truncationMode(["head": .head, "middle": .middle][value] ?? .tail)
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
        case "fill": view.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment(value))
        case "fill-width": view.frame(maxWidth: .infinity, alignment: alignment(value))
        case "fill-height": view.frame(maxHeight: .infinity, alignment: alignment(value))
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
        case "corner": view.clipShape(RoundedRectangle(cornerRadius: max(0, number(value) ?? 12), style: .continuous))
        case "border": view.overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(color(value) ?? theme.hairline ?? .gray.opacity(0.3)))
        case "shadow": view.shadow(color: .black.opacity(0.18), radius: max(0, number(value) ?? 6), y: 2)
        case "opacity": view.opacity(Double(min(max(number(value) ?? 1, 0), 1)))
        case "blur": view.blur(radius: max(0, number(value) ?? 0))
        case "glass": glass(view)
        case "material": view.background(.regularMaterial)
        case "clip": if value == "capsule" { view.clipShape(Capsule()) } else if value == "circle" { view.clipShape(Circle()) } else { view.clipped() }
        case "saturation": view.saturation(Double(number(value) ?? 1))
        case "contrast": view.contrast(Double(number(value) ?? 1))
        case "brightness": view.brightness(Double(number(value) ?? 0))
        case "grayscale": view.grayscale(Double(number(value) ?? 1))
        case "hue": view.hueRotation(.degrees(Double(number(value) ?? 0)))
        case "invert": view.colorInvert()
        case "blend": view.blendMode(["multiply": .multiply, "screen": .screen, "overlay": .overlay][value] ?? .normal)
        default:
            view.background(LinearGradient(colors: value.split(separator: " ").compactMap { color(String($0)) }, startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }

    @ViewBuilder private func glass(_ view: AnyView) -> some View {
        if #available(iOS 26, macOS 26, *) { view.glassEffect() } else { view.background(.ultraThinMaterial, in: Capsule()) }
    }

    @ViewBuilder private func behave(_ name: String, _ value: String, _ view: AnyView) -> some View {
        switch name {
        case "rotate": view.rotationEffect(.degrees(Double(number(value) ?? 0)))
        case "rotate-3d": view.rotation3DEffect(.degrees(Double(number(value) ?? 0)), axis: (x: 0, y: 1, z: 0))
        case "zoom": view.scaleEffect(number(value) ?? 1)
        case "hidden": if value == "false" { view } else { view.hidden() }
        case "disabled": view.disabled(value != "false")
        case "badge": view.badge(value)
        case "label": view.accessibilityLabel(value)
        case "hint": view.accessibilityHint(value)
        case "value": view.accessibilityValue(value)
        case "heading": view.accessibilityAddTraits(.isHeader)
        case "decorative": view.accessibilityHidden(true)
        case "id": view.accessibilityIdentifier(value)
        case "redacted": view.redacted(reason: .placeholder)
        case "private": view.privacySensitive()
        case "tap": view.contentShape(Rectangle()).onTapGesture { act(value) }.accessibilityAddTraits(.isButton)
        case "long-press": view.onLongPressGesture { act(value) }
        case "button": button(view, value)
        case "size": view.controlSize(["mini": .mini, "small": .small, "large": .large, "extraLarge": .extraLarge][value] ?? .regular)
        case "symbol": if reduced { view } else { symbol(view, value) }
        case "rendering": view.symbolRenderingMode(["hierarchical": .hierarchical, "palette": .palette, "multicolor": .multicolor][value] ?? .monochrome)
        case "animate": view.animation(reduced ? nil : Motion.curve(value), value: Drawn(styles: list.map { $0.name + " " + $0.value }, node: node))
        case "number": view.contentTransition(.numericText())
        case "separator": view.listRowSeparator(value == "hidden" ? .hidden : .visible)
        case "row-background": view.listRowBackground(color(value))
        case "insets": view.listRowInsets(EdgeInsets(top: number(value) ?? 0, leading: number(value) ?? 0, bottom: number(value) ?? 0, trailing: number(value) ?? 0))
        case "list": list(view, value)
        case "labels": if value == "hidden" { view.labelsHidden() } else { view }
        case "indicators": view.scrollIndicators(value == "hidden" ? .hidden : .automatic)
        case "snap": view.scrollTargetBehavior(.viewAligned)
        case "anchor": view.defaultScrollAnchor(["top": .top, "bottom": .bottom, "leading": .leading, "trailing": .trailing][value] ?? .center)
        case "dismiss-keyboard": view.scrollDismissesKeyboard(["immediately": .immediately, "never": .never][value] ?? .interactively)
        case "autocorrect": view.autocorrectionDisabled(value == "false")
        case "submit": view.submitLabel(["done": .done, "go": .go, "send": .send, "join": .join, "route": .route, "search": .search, "next": .next, "continue": .continue][value] ?? .return)
        case "content-type": contentType(view, value)
        case "shortcut": shortcut(view, value)
        case "draggable": view.draggable(value)
        case "subtitle": if #available(iOS 26, macOS 11, *) { view.navigationSubtitle(value) } else { view }
        case "scheme": view.environment(\.colorScheme, value == "dark" ? .dark : .light)
        case "keyboard": keyboard(view, value)
        case "safe": view.ignoresSafeArea()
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
        let types: [String: UITextContentType] = [
            "name": .name, "username": .username, "password": .password, "new-password": .newPassword, "code": .oneTimeCode,
            "email": .emailAddress, "phone": .telephoneNumber, "url": .URL, "organization": .organizationName,
            "address": .fullStreetAddress, "city": .addressCity, "postcode": .postalCode, "country": .countryName]
        if let type = types[value] { view.textContentType(type) } else { view }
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
        view.keyboardType(["email": .emailAddress, "number": .numberPad, "decimal": .decimalPad, "phone": .phonePad, "url": .URL][value] ?? .default)
            .textInputAutocapitalization(["email", "url"].contains(value) ? .never : .sentences)
        #else
        view
        #endif
    }
}
