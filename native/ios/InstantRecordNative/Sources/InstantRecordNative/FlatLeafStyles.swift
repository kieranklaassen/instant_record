import SwiftUI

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
