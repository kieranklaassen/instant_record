import SwiftUI

/// Concrete zero-branch leaf builders shared by fast unrolled containers.
/// All style resolution delegates to `TextNodeStyle`, `DateNodeStyle`,
/// `ImageNodeStyle`, and `ModifiedLeafStyle` so there is a single source of truth.
@MainActor
enum FastLeaf {
    static func textOrDate(_ node: Node, context: RenderContext) -> some View {
        let resolved: TextNodeStyle.Resolved
        let rawWith = node.props.isEmpty ? "" : (node.props["with"] ?? "")
        if rawWith.isEmpty {
            if node.kind == "date" {
                resolved = TextNodeStyle.Resolved(
                    words: DateNodeStyle.view(node: node, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch),
                    lines: nil,
                    consumedCount: 0
                )
            } else {
                resolved = TextNodeStyle.resolve(node: node, styled: "", renderTheme: context.renderTheme)
            }
        } else {
            let parsed = ParsedStyle.of(rawWith)
            if node.kind == "date" {
                resolved = DateNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch)
            } else {
                resolved = TextNodeStyle.resolve(node: node, styled: "", parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
            }
        }
        return TextNodeStyle.render(resolved, lineLimit: context.lineLimit)
    }

    static func textOrOpacity(_ node: Node, context: RenderContext) -> some View {
        let rawWith = node.props.isEmpty ? "" : (node.props["with"] ?? "")
        if rawWith.isEmpty {
            let resolved: TextNodeStyle.Resolved = node.kind == "date"
                ? TextNodeStyle.Resolved(
                    words: DateNodeStyle.view(node: node, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch),
                    lines: nil,
                    consumedCount: 0
                )
                : TextNodeStyle.resolve(node: node, styled: "", renderTheme: context.renderTheme)
            return resolved.words.opacity(1).lineLimit(resolved.lines ?? context.lineLimit)
        }
        let parsed = ParsedStyle.of(rawWith)
        let resolved: TextNodeStyle.Resolved = node.kind == "date"
            ? DateNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch)
            : TextNodeStyle.resolve(node: node, styled: "", parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
        if let boxSpec = parsed.textTailBoxSpec, resolved.consumedCount == parsed.textTailStart {
            let effectiveLines: Int? = if let innerLines = resolved.lines { innerLines } else if let boxLines = boxSpec.lines { boxLines } else { context.lineLimit }
            return resolved.words.opacity(boxSpec.opacity).lineLimit(effectiveLines)
        }
        return resolved.words.opacity(1).lineLimit(resolved.lines ?? context.lineLimit)
    }

    static func bareTextOrDate(_ node: Node, context: RenderContext) -> Text {
        let rawWith = node.props.isEmpty ? "" : (node.props["with"] ?? "")
        if rawWith.isEmpty {
            if node.kind == "date" {
                return DateNodeStyle.view(node: node, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch)
            }
            return TextNodeStyle.resolve(node: node, styled: "", renderTheme: context.renderTheme).words
        }
        let parsed = ParsedStyle.of(rawWith)
        if node.kind == "date" {
            return DateNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch).words
        }
        return TextNodeStyle.resolve(node: node, styled: "", parsedWith: parsed, consume: true, renderTheme: context.renderTheme).words
    }

    static func pillText(_ node: Node, context: RenderContext) -> some View {
        let rawWith = node.props["with"] ?? ""
        let parsed = ParsedStyle.of(rawWith)
        let resolved: TextNodeStyle.Resolved = node.kind == "date"
            ? DateNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch)
            : TextNodeStyle.resolve(node: node, styled: "", parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
        let boxSpec = parsed.textTailBoxSpec!
        return TextNodeStyle.render(resolved, lineLimit: context.lineLimit)
            .padding(boxSpec.insets)
            .background(boxSpec.backgroundToken.flatMap { Modified.color($0, theme: context.theme) } ?? .clear)
            .clipShape(UnevenRoundedRectangle(cornerRadii: boxSpec.corner!, style: .continuous))
    }

    static func barePillText(_ node: Node, context: RenderContext) -> some View {
        let rawWith = node.props["with"] ?? ""
        let parsed = ParsedStyle.of(rawWith)
        let resolved: TextNodeStyle.Resolved = node.kind == "date"
            ? DateNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme, dateEpoch: context.dateEpoch)
            : TextNodeStyle.resolve(node: node, styled: "", parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
        let boxSpec = parsed.textTailBoxSpec!
        return resolved.words
            .padding(boxSpec.insets)
            .background(
                boxSpec.backgroundToken.flatMap { Modified.color($0, theme: context.theme) } ?? .clear,
                in: RoundedRectangle(cornerRadius: boxSpec.corner!.topLeading, style: .continuous)
            )
    }

    static func spokenTintedImage(_ node: Node, context: RenderContext) -> some View {
        let rawWith = node.props.isEmpty ? "" : (node.props["with"] ?? "")
        let parsed: ParsedStyle? = rawWith.isEmpty ? nil : ParsedStyle.of(rawWith)
        let resolved = ImageNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
        return ImageNodeStyle.renderSpokenTinted(resolved, color: resolved.color ?? context.renderTheme.ink)
    }

    static func tintedImage(_ node: Node, context: RenderContext) -> some View {
        let rawWith = node.props.isEmpty ? "" : (node.props["with"] ?? "")
        let parsed: ParsedStyle? = rawWith.isEmpty ? nil : ParsedStyle.of(rawWith)
        let resolved = ImageNodeStyle.resolve(node: node, parsedWith: parsed, consume: true, renderTheme: context.renderTheme)
        return ImageNodeStyle.renderTinted(resolved, color: resolved.color ?? context.renderTheme.ink)
    }
}
