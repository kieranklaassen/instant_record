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
}
