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
    struct Drawn: Equatable {
        let styles: [String]
        let node: Node?
    }

    func body(content: Content) -> some View {
        content.modifier(StyleListModifier(list: list[...], fullList: list, act: act, node: node, theme: theme, route: route, host: host))
    }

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

struct StyleStep: ViewModifier {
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
        case "font": if let font = Modified.font(value, theme: theme, face: face) { view.font(font) } else { view }
        case "weight": view.fontWeight(Modified.weight(value))
        case "bold": view.bold(value != "false")
        case "lines": view.lineLimit(Int(value))
        case "monospaced": view.monospacedDigit()
        case "padding": if let n = number(value) { view.padding(n) } else { view.padding() }
        case "padding-x": view.padding(.horizontal, number(value))
        case "padding-y": view.padding(.vertical, number(value))
        case "color": if let color = color(value) { view.foregroundStyle(color) } else { view }
        case "background": if let color = color(value) { view.background(color) } else { view }
        case "corner": view.clipShape(UnevenRoundedRectangle(cornerRadii: Modified.cornerRadii(value), style: .continuous))
        case "opacity": view.opacity(Modified.opacity(value))
        case "badge": view.badge(value)
        case "fill-width": view.frame(maxWidth: .infinity, alignment: Modified.alignment(value))
        default:
            view.modifier(RareStyleStep(name: name, value: value, index: index, fullList: fullList, act: act, node: node, theme: theme, face: face, route: route, host: host))
        }
    }
}

struct RareStyleStep: ViewModifier {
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

    private var nodeArgs: [String: String] { node?.args ?? [:] }

    func number(_ text: String) -> CGFloat? { Modified.number(text) }
    func color(_ text: String) -> Color? { Modified.color(text, theme: theme) }

    private func perform(_ action: String, values: [String: String]) {
        if let host, let route {
            host.perform(action, args: nodeArgs, values: values, on: route)
        } else {
            act(action)
        }
    }

    @ViewBuilder private func applyIf<M: ViewModifier>(_ view: Content, _ modifier: M?) -> some View {
        if let modifier {
            view.modifier(modifier)
        } else {
            view
        }
    }

    private func anchored<Plan, M: ViewModifier>(
        _ resolve: () -> Plan?,
        anchor: (Plan) -> Int,
        make: (Plan) -> M
    ) -> M? {
        guard let plan = resolve(), anchor(plan) == index else { return nil }
        return make(plan)
    }

    private func hostedAnchored<Plan, M: ViewModifier>(
        _ resolve: () -> Plan?,
        anchor: (Plan) -> Int,
        make: (Plan, Route, AppHost) -> M
    ) -> M? {
        guard let host, let route, let plan = resolve(), anchor(plan) == index else { return nil }
        return make(plan, route, host)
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
            applyIf(view, PencilAndEventModifiers.accessibilityScrollActionSpec(value).map { AccessibilityScrollActionStep(spec: $0, perform: perform) })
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
            applyIf(view, Modified.taskSpec(value).map { OnTaskStep(spec: $0, act: act) })
        case "on-change":
            if let spec = InteractiveModifiers.onChangeSpec(value), let host, let route {
                view.modifier(OnChangeStep(spec: spec, route: route, host: host, args: nodeArgs))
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
            applyIf(view, InteractiveModifiers.continuousHoverSpec(value).map { OnContinuousHoverStep(spec: $0, perform: perform) })
        case "focused", "default-focus":
            applyIf(view, hostedAnchored({ InteractiveModifiers.FocusStylePlan.resolve(from: fullList) }, anchor: \.anchorIndex) { plan, route, host in
                FocusStep(plan: plan, route: route, host: host)
            })
        case "accessibility-focused", "accessibility-default-focus":
            applyIf(view, hostedAnchored({ FocusScopeAndClipboardModifiers.AccessibilityFocusStylePlan.resolve(from: fullList) }, anchor: \.anchorIndex) { plan, route, host in
                AccessibilityFocusStep(plan: plan, route: route, host: host)
            })
        case "search-focused":
            applyIf(view, hostedAnchored({ ScrollAndSearchModifiers.SearchFocusStylePlan.resolve(from: fullList) }, anchor: \.anchorIndex) { plan, route, host in
                SearchFocusedStep(spec: plan.focusSpec, route: route, host: host)
            })
        case "search-scopes":
            applyIf(view, hostedAnchored({ FocusScopeAndClipboardModifiers.SearchScopesStylePlan.resolve(from: fullList) }, anchor: \.anchorIndex) { plan, route, host in
                SearchScopesStep(spec: plan.spec, route: route, host: host)
            })
        case "search-selection":
            applyIf(view, hostedAnchored({ ScrollAndSearchModifiers.SearchSelectionStylePlan.resolve(from: fullList) }, anchor: \.anchorIndex) { plan, route, host in
                SearchSelectionStep(spec: plan.spec, node: node, route: route, host: host)
            })
        case "find-navigator":
            applyIf(view, hostedAnchored({ ScrollAndSearchModifiers.FindNavigatorStylePlan.resolve(from: fullList) }, anchor: \.anchorIndex) { plan, route, host in
                FindNavigatorStep(spec: plan.spec, route: route, host: host)
            })
        case "on-scroll-visibility":
            applyIf(view, ScrollAndSearchModifiers.scrollVisibilitySpec(value).map { OnScrollVisibilityStep(spec: $0, perform: perform) })
        case "on-scroll-target-visibility":
            applyIf(view, ScrollAndSearchModifiers.scrollVisibilitySpec(value).map { OnScrollTargetVisibilityStep(spec: $0, perform: perform) })
        case "on-scroll-phase":
            applyIf(view, ScrollAndSearchModifiers.scrollPhaseSpec(value).map { OnScrollPhaseStep(spec: $0, perform: perform) })
        case "on-scroll-geometry":
            applyIf(view, ScrollAndSearchModifiers.scrollGeometrySpec(value).map { OnScrollGeometryStep(spec: $0, perform: perform) })
        case "on-geometry":
            applyIf(view, ScrollAndSearchModifiers.geometrySpec(value).map { OnGeometryStep(spec: $0, perform: perform) })
        case "on-interactive-resize":
            if let spec = AccessibilityAndLayoutModifiers.interactiveResizeSpec(value), let host, let route {
                view.modifier(OnInteractiveResizeStep(spec: spec, route: route, host: host, args: nodeArgs))
            } else {
                view
            }
        case "on-pencil-double-tap":
            applyIf(view, PencilAndEventModifiers.pencilDoubleTapSpec(value).map { OnPencilDoubleTapStep(spec: $0, perform: perform) })
        case "on-pencil-squeeze":
            applyIf(view, PencilAndEventModifiers.pencilSqueezeSpec(value).map { OnPencilSqueezeStep(spec: $0, perform: perform) })
        case "coordinate-space":
            if let space = ScrollAndSearchModifiers.coordinateSpaceName(value) {
                view.coordinateSpace(.named(space))
            } else {
                view
            }
        case "alignment-guide":
            applyIf(view, AccessibilityAndLayoutModifiers.alignmentGuideSpec(value).map { AlignmentGuideStep(spec: $0) })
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
        case "insets":
            let inset = number(value) ?? 0
            view.listRowInsets(EdgeInsets(top: inset, leading: inset, bottom: inset, trailing: inset))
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
            applyIf(view, FocusScopeAndClipboardModifiers.cuttableSpec(value).map { CuttableStep(spec: $0, perform: perform) })
        case "paste-destination":
            applyIf(view, FocusScopeAndClipboardModifiers.pasteDestinationSpec(value).map { PasteDestinationStep(spec: $0, perform: perform) })
        case "dialog-icon":
            #if !os(visionOS)
            view.dialogIcon(Modified.dialogIconSymbol(value).map { Image(systemName: $0) })
            #else
            view
            #endif
        case "dismissal-confirmation":
            applyIf(view, hostedAnchored({ DropAndDialogModifiers.DismissalConfirmationStylePlan.resolve(from: fullList) }, anchor: \.anchorIndex) { plan, route, host in
                DismissalConfirmationStep(spec: plan.spec, route: route, host: host, args: nodeArgs)
            })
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
            applyIf(view, anchored({ FileDialogModifiers.FileDialogURLEnabledStylePlan.resolve(from: fullList) }, anchor: \.anchorIndex) { plan in
                FileDialogURLEnabledStep(spec: plan.spec)
            })
        case "file-importer":
            applyIf(view, hostedAnchored({ FileDialogModifiers.FileImporterStylePlan.resolve(from: fullList) }, anchor: \.anchorIndex) { plan, route, host in
                FileImporterStep(spec: plan.spec, route: route, host: host, args: nodeArgs)
            })
        case "file-exporter":
            applyIf(view, hostedAnchored({ FileDialogModifiers.FileExporterStylePlan.resolve(from: fullList) }, anchor: \.anchorIndex) { plan, route, host in
                FileExporterStep(spec: plan.spec, route: route, host: host, args: nodeArgs)
            })
        case "file-mover":
            applyIf(view, hostedAnchored({ FileDialogModifiers.FileMoverStylePlan.resolve(from: fullList) }, anchor: \.anchorIndex) { plan, route, host in
                FileMoverStep(spec: plan.spec, route: route, host: host, args: nodeArgs)
            })
        case "draggable": view.draggable(value)
        case "on-drag":
            applyIf(view, AccessibilityAndLayoutModifiers.onDragPayload(value).map { OnDragStep(payload: $0) })
        case "on-drop":
            applyIf(view, hostedAnchored({ DropAndDialogModifiers.OnDropStylePlan.resolve(from: fullList) }, anchor: \.anchorIndex) { plan, route, host in
                OnDropStep(spec: plan.spec, route: route, host: host, args: nodeArgs)
            })
        case "drop-destination":
            applyIf(view, InteractiveModifiers.dropDestinationSpec(value).map { DropDestinationStep(spec: $0, perform: perform) })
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
            applyIf(view, anchored({ PencilAndEventModifiers.ExternalEventsStylePlan.resolve(from: fullList) }, anchor: \.anchorIndex) { plan in
                ExternalEventsStep(spec: plan.spec)
            })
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
