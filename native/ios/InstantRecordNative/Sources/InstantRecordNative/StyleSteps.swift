import SwiftUI

/// Small modifier steps and category renderers (`text`, `room`, `look`,
/// `shortcut`) dispatched from `RareStyleStep`.
struct ReducedSymbolEffect: ViewModifier {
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

struct ReducedAnimateEffect: ViewModifier {
    let value: String
    let drawn: Modified.Drawn
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        content.animation(reduced ? nil : Motion.curve(value), value: drawn)
    }
}

@MainActor
struct OnTaskStep: ViewModifier {
    let spec: Modified.TaskSpec
    let act: (String) -> Void

    func body(content: Content) -> some View {
        content.task(id: spec) {
            act(spec.action)
        }
    }
}

extension RareStyleStep {
    @ViewBuilder func text(_ name: String, _ value: String, _ view: Content) -> some View {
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

    @ViewBuilder func room(_ name: String, _ value: String, _ view: Content) -> some View {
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

    @ViewBuilder func look(_ name: String, _ value: String, _ view: Content) -> some View {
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

    // With Command held, on a keyboard. "return" and "escape" stand alone.
    @ViewBuilder func shortcut(_ view: Content, _ value: String) -> some View {
        switch value {
        case "return": view.keyboardShortcut(.defaultAction)
        case "escape": view.keyboardShortcut(.cancelAction)
        default: if value.count == 1, let key = value.first { view.keyboardShortcut(KeyEquivalent(key)) } else { view }
        }
    }
}
