import SwiftUI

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
