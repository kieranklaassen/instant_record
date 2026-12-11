// Written by `bundle exec rake native:generate` from the iOS 27.2 SDK. Do not edit it.
import SwiftUI

/// The modifiers no one wrote by hand. `Modified` hands on the names it
/// does not know, and a value that cannot be read changes nothing.
@MainActor enum GeneratedModifiers {
    static let names: Set<String> = [
        "accessibility-activation-point",
        "accessibility-direct-touch",
        "accessibility-drag-point",
        "accessibility-drop-point",
        "accessibility-heading",
        "accessibility-ignores-invert-colors",
        "accessibility-remove-traits",
        "accessibility-responds-to-user-interaction",
        "accessibility-scroll-status",
        "accessibility-shows-large-content-viewer",
        "accessibility-sort-priority",
        "accessibility-text-content-type",
        "allowed-dynamic-range",
        "allows-tightening",
        "allows-window-activation-events",
        "arrangement-view-style",
        "assistive-access-navigation-icon",
        "background-extension-effect",
        "background-style",
        "badge-prominence",
        "baseline-offset",
        "button-border-shape",
        "button-repeat-behavior",
        "button-sizing",
        "color-multiply",
        "compositing-group",
        "container-background",
        "container-corner-offset",
        "control-group-style",
        "date-picker-style",
        "default-adaptable-tab-bar-placement",
        "default-hover-effect",
        "default-tab-bar-placement",
        "defers-system-gestures",
        "delete-disabled",
        "disclosure-group-style",
        "drawing-group",
        "file-dialog-browser-options",
        "file-dialog-confirmation-label",
        "file-dialog-customization-id",
        "file-dialog-imports-unresolved-aliases",
        "file-dialog-message",
        "file-exporter-filename-label",
        "find-disabled",
        "flips-for-right-to-left-layout-direction",
        "focus-effect-disabled",
        "focusable",
        "form-style",
        "gauge-style",
        "glass-effect-transition",
        "grid-cell-anchor",
        "grid-cell-columns",
        "grid-cell-unsized-axes",
        "grid-column-alignment",
        "group-box-style",
        "hand-gesture-shortcut",
        "header-prominence",
        "hover-effect",
        "hover-effect-disabled",
        "image-scale",
        "index-view-style",
        "inspector-column-width",
        "interactive-dismiss-disabled",
        "invalidatable-content",
        "kerning",
        "label-icon-to-title-spacing",
        "label-reserved-icon-width",
        "label-style",
        "labeled-content-style",
        "labels-visibility",
        "layout-direction-behavior",
        "list-item-tint",
        "list-row-separator-tint",
        "list-row-spacing",
        "list-section-index-visibility",
        "list-section-margins",
        "list-section-separator",
        "list-section-separator-tint",
        "list-section-spacing",
        "luminance-to-alpha",
        "material-active-appearance",
        "menu-action-dismiss-behavior",
        "menu-indicator",
        "menu-order",
        "menu-style",
        "move-disabled",
        "navigation-bar-back-button-hidden",
        "navigation-bar-title-display-mode",
        "navigation-link-indicator-visibility",
        "navigation-split-view-column-width",
        "navigation-split-view-style",
        "on-open-url",
        "overlay-arrangement-edge",
        "palette-selection-effect",
        "persistent-system-overlays",
        "position",
        "preferred-color-scheme",
        "presentation-background",
        "presentation-background-interaction",
        "presentation-content-interaction",
        "presentation-corner-radius",
        "presentation-drag-indicator",
        "presentation-placement",
        "presentation-sizing",
        "progress-view-style",
        "replace-disabled",
        "safe-area-padding",
        "scene-padding",
        "scroll-bounce-behavior",
        "scroll-clip-disabled",
        "scroll-content-background",
        "scroll-disabled",
        "scroll-edge-effect-hidden",
        "scroll-edge-effect-style",
        "scroll-indicators-flash",
        "search-completion",
        "search-dictation-behavior",
        "search-presentation-toolbar-behavior",
        "search-suggestions",
        "search-toolbar-behavior",
        "section-index-label",
        "selection-disabled",
        "slider-thumb-visibility",
        "speech-adjusted-pitch",
        "speech-always-includes-punctuation",
        "speech-announcements-queued",
        "speech-spells-out-characters",
        "split-arrangement-fixed-layout-size",
        "split-arrangement-layout-ratio",
        "split-arrangement-layout-size",
        "spring-loading-behavior",
        "submit-scope",
        "swipe-actions-container",
        "symbol-color-rendering-mode",
        "symbol-effects-removed",
        "symbol-variable-value-mode",
        "symbol-variant",
        "tab-bar-minimize-behavior",
        "tab-view-search-activation",
        "table-column-headers",
        "table-style",
        "text-editor-style",
        "text-field-style",
        "text-input-border-shape",
        "text-input-formatting-control-visibility",
        "text-scale",
        "text-selection-affinity",
        "toggle-style",
        "toolbar-background",
        "toolbar-background-visibility",
        "toolbar-color-scheme",
        "toolbar-minimization-behavior",
        "toolbar-minimization-restoration",
        "toolbar-minimization-safe-area-adjustment",
        "toolbar-role",
        "toolbar-title-alignment",
        "toolbar-title-display-mode",
        "toolbar-vertical-behavior",
        "toolbar-vertical-compression-behavior",
        "toolbar-visibility",
        "type-select-equivalent",
        "typesetting-language",
        "unredacted",
        "window-toolbar-full-screen-visibility",
        "writing-direction",
        "writing-tools-affordance-visibility",
        "writing-tools-behavior",
    ]

    static func apply(_ name: String, _ value: String, to view: AnyView, theme: Theme) -> AnyView {
        #if os(iOS)
        switch name {
        case "accessibility-activation-point": return accessibilityActivationPoint(view, value, theme)
        case "accessibility-direct-touch": return accessibilityDirectTouch(view, value, theme)
        case "accessibility-drag-point": return accessibilityDragPoint(view, value, theme)
        case "accessibility-drop-point": return accessibilityDropPoint(view, value, theme)
        case "accessibility-heading": return accessibilityHeading(view, value, theme)
        case "accessibility-ignores-invert-colors": return accessibilityIgnoresInvertColors(view, value, theme)
        case "accessibility-remove-traits": return accessibilityRemoveTraits(view, value, theme)
        case "accessibility-responds-to-user-interaction": return accessibilityRespondsToUserInteraction(view, value, theme)
        case "accessibility-scroll-status": return accessibilityScrollStatus(view, value, theme)
        case "accessibility-shows-large-content-viewer": return accessibilityShowsLargeContentViewer(view, value, theme)
        case "accessibility-sort-priority": return accessibilitySortPriority(view, value, theme)
        case "accessibility-text-content-type": return accessibilityTextContentType(view, value, theme)
        case "allowed-dynamic-range": return allowedDynamicRange(view, value, theme)
        case "allows-tightening": return allowsTightening(view, value, theme)
        case "allows-window-activation-events": return allowsWindowActivationEvents(view, value, theme)
        case "arrangement-view-style": return arrangementViewStyle(view, value, theme)
        case "assistive-access-navigation-icon": return assistiveAccessNavigationIcon(view, value, theme)
        case "background-extension-effect": return backgroundExtensionEffect(view, value, theme)
        case "background-style": return backgroundStyle(view, value, theme)
        case "badge-prominence": return badgeProminence(view, value, theme)
        case "baseline-offset": return baselineOffset(view, value, theme)
        case "button-border-shape": return buttonBorderShape(view, value, theme)
        case "button-repeat-behavior": return buttonRepeatBehavior(view, value, theme)
        case "button-sizing": return buttonSizing(view, value, theme)
        case "color-multiply": return colorMultiply(view, value, theme)
        case "compositing-group": return compositingGroup(view, value, theme)
        case "container-background": return containerBackground(view, value, theme)
        case "container-corner-offset": return containerCornerOffset(view, value, theme)
        case "control-group-style": return controlGroupStyle(view, value, theme)
        case "date-picker-style": return datePickerStyle(view, value, theme)
        case "default-adaptable-tab-bar-placement": return defaultAdaptableTabBarPlacement(view, value, theme)
        case "default-hover-effect": return defaultHoverEffect(view, value, theme)
        case "default-tab-bar-placement": return defaultTabBarPlacement(view, value, theme)
        case "defers-system-gestures": return defersSystemGestures(view, value, theme)
        case "delete-disabled": return deleteDisabled(view, value, theme)
        case "disclosure-group-style": return disclosureGroupStyle(view, value, theme)
        case "drawing-group": return drawingGroup(view, value, theme)
        case "file-dialog-browser-options": return fileDialogBrowserOptions(view, value, theme)
        case "file-dialog-confirmation-label": return fileDialogConfirmationLabel(view, value, theme)
        case "file-dialog-customization-id": return fileDialogCustomizationID(view, value, theme)
        case "file-dialog-imports-unresolved-aliases": return fileDialogImportsUnresolvedAliases(view, value, theme)
        case "file-dialog-message": return fileDialogMessage(view, value, theme)
        case "file-exporter-filename-label": return fileExporterFilenameLabel(view, value, theme)
        case "find-disabled": return findDisabled(view, value, theme)
        case "flips-for-right-to-left-layout-direction": return flipsForRightToLeftLayoutDirection(view, value, theme)
        case "focus-effect-disabled": return focusEffectDisabled(view, value, theme)
        case "focusable": return focusable(view, value, theme)
        case "form-style": return formStyle(view, value, theme)
        case "gauge-style": return gaugeStyle(view, value, theme)
        case "glass-effect-transition": return glassEffectTransition(view, value, theme)
        case "grid-cell-anchor": return gridCellAnchor(view, value, theme)
        case "grid-cell-columns": return gridCellColumns(view, value, theme)
        case "grid-cell-unsized-axes": return gridCellUnsizedAxes(view, value, theme)
        case "grid-column-alignment": return gridColumnAlignment(view, value, theme)
        case "group-box-style": return groupBoxStyle(view, value, theme)
        case "hand-gesture-shortcut": return handGestureShortcut(view, value, theme)
        case "header-prominence": return headerProminence(view, value, theme)
        case "hover-effect": return hoverEffect(view, value, theme)
        case "hover-effect-disabled": return hoverEffectDisabled(view, value, theme)
        case "image-scale": return imageScale(view, value, theme)
        case "index-view-style": return indexViewStyle(view, value, theme)
        case "inspector-column-width": return inspectorColumnWidth(view, value, theme)
        case "interactive-dismiss-disabled": return interactiveDismissDisabled(view, value, theme)
        case "invalidatable-content": return invalidatableContent(view, value, theme)
        case "kerning": return kerning(view, value, theme)
        case "label-icon-to-title-spacing": return labelIconToTitleSpacing(view, value, theme)
        case "label-reserved-icon-width": return labelReservedIconWidth(view, value, theme)
        case "label-style": return labelStyle(view, value, theme)
        case "labeled-content-style": return labeledContentStyle(view, value, theme)
        case "labels-visibility": return labelsVisibility(view, value, theme)
        case "layout-direction-behavior": return layoutDirectionBehavior(view, value, theme)
        case "list-item-tint": return listItemTint(view, value, theme)
        case "list-row-separator-tint": return listRowSeparatorTint(view, value, theme)
        case "list-row-spacing": return listRowSpacing(view, value, theme)
        case "list-section-index-visibility": return listSectionIndexVisibility(view, value, theme)
        case "list-section-margins": return listSectionMargins(view, value, theme)
        case "list-section-separator": return listSectionSeparator(view, value, theme)
        case "list-section-separator-tint": return listSectionSeparatorTint(view, value, theme)
        case "list-section-spacing": return listSectionSpacing(view, value, theme)
        case "luminance-to-alpha": return luminanceToAlpha(view, value, theme)
        case "material-active-appearance": return materialActiveAppearance(view, value, theme)
        case "menu-action-dismiss-behavior": return menuActionDismissBehavior(view, value, theme)
        case "menu-indicator": return menuIndicator(view, value, theme)
        case "menu-order": return menuOrder(view, value, theme)
        case "menu-style": return menuStyle(view, value, theme)
        case "move-disabled": return moveDisabled(view, value, theme)
        case "navigation-bar-back-button-hidden": return navigationBarBackButtonHidden(view, value, theme)
        case "navigation-bar-title-display-mode": return navigationBarTitleDisplayMode(view, value, theme)
        case "navigation-link-indicator-visibility": return navigationLinkIndicatorVisibility(view, value, theme)
        case "navigation-split-view-column-width": return navigationSplitViewColumnWidth(view, value, theme)
        case "navigation-split-view-style": return navigationSplitViewStyle(view, value, theme)
        case "on-open-url": return onOpenURL(view, value, theme)
        case "overlay-arrangement-edge": return overlayArrangementEdge(view, value, theme)
        case "palette-selection-effect": return paletteSelectionEffect(view, value, theme)
        case "persistent-system-overlays": return persistentSystemOverlays(view, value, theme)
        case "position": return position(view, value, theme)
        case "preferred-color-scheme": return preferredColorScheme(view, value, theme)
        case "presentation-background": return presentationBackground(view, value, theme)
        case "presentation-background-interaction": return presentationBackgroundInteraction(view, value, theme)
        case "presentation-content-interaction": return presentationContentInteraction(view, value, theme)
        case "presentation-corner-radius": return presentationCornerRadius(view, value, theme)
        case "presentation-drag-indicator": return presentationDragIndicator(view, value, theme)
        case "presentation-placement": return presentationPlacement(view, value, theme)
        case "presentation-sizing": return presentationSizing(view, value, theme)
        case "progress-view-style": return progressViewStyle(view, value, theme)
        case "replace-disabled": return replaceDisabled(view, value, theme)
        case "safe-area-padding": return safeAreaPadding(view, value, theme)
        case "scene-padding": return scenePadding(view, value, theme)
        case "scroll-bounce-behavior": return scrollBounceBehavior(view, value, theme)
        case "scroll-clip-disabled": return scrollClipDisabled(view, value, theme)
        case "scroll-content-background": return scrollContentBackground(view, value, theme)
        case "scroll-disabled": return scrollDisabled(view, value, theme)
        case "scroll-edge-effect-hidden": return scrollEdgeEffectHidden(view, value, theme)
        case "scroll-edge-effect-style": return scrollEdgeEffectStyle(view, value, theme)
        case "scroll-indicators-flash": return scrollIndicatorsFlash(view, value, theme)
        case "search-completion": return searchCompletion(view, value, theme)
        case "search-dictation-behavior": return searchDictationBehavior(view, value, theme)
        case "search-presentation-toolbar-behavior": return searchPresentationToolbarBehavior(view, value, theme)
        case "search-suggestions": return searchSuggestions(view, value, theme)
        case "search-toolbar-behavior": return searchToolbarBehavior(view, value, theme)
        case "section-index-label": return sectionIndexLabel(view, value, theme)
        case "selection-disabled": return selectionDisabled(view, value, theme)
        case "slider-thumb-visibility": return sliderThumbVisibility(view, value, theme)
        case "speech-adjusted-pitch": return speechAdjustedPitch(view, value, theme)
        case "speech-always-includes-punctuation": return speechAlwaysIncludesPunctuation(view, value, theme)
        case "speech-announcements-queued": return speechAnnouncementsQueued(view, value, theme)
        case "speech-spells-out-characters": return speechSpellsOutCharacters(view, value, theme)
        case "split-arrangement-fixed-layout-size": return splitArrangementFixedLayoutSize(view, value, theme)
        case "split-arrangement-layout-ratio": return splitArrangementLayoutRatio(view, value, theme)
        case "split-arrangement-layout-size": return splitArrangementLayoutSize(view, value, theme)
        case "spring-loading-behavior": return springLoadingBehavior(view, value, theme)
        case "submit-scope": return submitScope(view, value, theme)
        case "swipe-actions-container": return swipeActionsContainer(view, value, theme)
        case "symbol-color-rendering-mode": return symbolColorRenderingMode(view, value, theme)
        case "symbol-effects-removed": return symbolEffectsRemoved(view, value, theme)
        case "symbol-variable-value-mode": return symbolVariableValueMode(view, value, theme)
        case "symbol-variant": return symbolVariant(view, value, theme)
        case "tab-bar-minimize-behavior": return tabBarMinimizeBehavior(view, value, theme)
        case "tab-view-search-activation": return tabViewSearchActivation(view, value, theme)
        case "table-column-headers": return tableColumnHeaders(view, value, theme)
        case "table-style": return tableStyle(view, value, theme)
        case "text-editor-style": return textEditorStyle(view, value, theme)
        case "text-field-style": return textFieldStyle(view, value, theme)
        case "text-input-border-shape": return textInputBorderShape(view, value, theme)
        case "text-input-formatting-control-visibility": return textInputFormattingControlVisibility(view, value, theme)
        case "text-scale": return textScale(view, value, theme)
        case "text-selection-affinity": return textSelectionAffinity(view, value, theme)
        case "toggle-style": return toggleStyle(view, value, theme)
        case "toolbar-background": return toolbarBackground(view, value, theme)
        case "toolbar-background-visibility": return toolbarBackgroundVisibility(view, value, theme)
        case "toolbar-color-scheme": return toolbarColorScheme(view, value, theme)
        case "toolbar-minimization-behavior": return toolbarMinimizationBehavior(view, value, theme)
        case "toolbar-minimization-restoration": return toolbarMinimizationRestoration(view, value, theme)
        case "toolbar-minimization-safe-area-adjustment": return toolbarMinimizationSafeAreaAdjustment(view, value, theme)
        case "toolbar-role": return toolbarRole(view, value, theme)
        case "toolbar-title-alignment": return toolbarTitleAlignment(view, value, theme)
        case "toolbar-title-display-mode": return toolbarTitleDisplayMode(view, value, theme)
        case "toolbar-vertical-behavior": return toolbarVerticalBehavior(view, value, theme)
        case "toolbar-vertical-compression-behavior": return toolbarVerticalCompressionBehavior(view, value, theme)
        case "toolbar-visibility": return toolbarVisibility(view, value, theme)
        case "type-select-equivalent": return typeSelectEquivalent(view, value, theme)
        case "typesetting-language": return typesettingLanguage(view, value, theme)
        case "unredacted": return unredacted(view, value, theme)
        case "window-toolbar-full-screen-visibility": return windowToolbarFullScreenVisibility(view, value, theme)
        case "writing-direction": return writingDirection(view, value, theme)
        case "writing-tools-affordance-visibility": return writingToolsAffordanceVisibility(view, value, theme)
        case "writing-tools-behavior": return writingToolsBehavior(view, value, theme)
        default: return view
        }
        #else
        return view
        #endif
    }

    #if os(iOS)
    // The words of a value, the last one taking what is left. "-" is no word.
    private static func words(_ value: String, _ count: Int) -> [String?] {
        let found = value.split(separator: " ", maxSplits: max(count - 1, 0)).map(String.init)
        return (0..<count).map { $0 < found.count && found[$0] != "-" ? found[$0] : nil }
    }

    private static func number(_ word: String) -> Double? { Double(word).flatMap { $0.isFinite ? $0 : nil } }

    private static func flag(_ word: String) -> Bool? { word == "true" ? true : word == "false" ? false : nil }

    // accessibilityActivationPoint(_ activationPoint: UnitPoint, isEnabled: Bool) -> ModifiedContent<Self, AccessibilityAttachmentModifier>
    private static func accessibilityActivationPoint(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 18.0, *) else { return view }
        let word = words(value, 2)
        let a0: UnitPoint
        switch word[0] {
        case nil: return view
        case "zero": a0 = .zero
        case "center": a0 = .center
        case "leading": a0 = .leading
        case "trailing": a0 = .trailing
        case "top": a0 = .top
        case "bottom": a0 = .bottom
        case "topLeading": a0 = .topLeading
        case "topTrailing": a0 = .topTrailing
        case "bottomLeading": a0 = .bottomLeading
        case "bottomTrailing": a0 = .bottomTrailing
        default: return view
        }
        let a1: Bool
        switch word[1] {
        case nil: return view
        case let given?: guard let read = flag(given) else { return view }; a1 = read
        }
        return AnyView(view.accessibilityActivationPoint(a0, isEnabled: a1))
    }

    // accessibilityDirectTouch(_ isDirectTouchArea: Bool = true, options: AccessibilityDirectTouchOptions = []) -> ModifiedContent<Self, AccessibilityAttachmentModifier>
    private static func accessibilityDirectTouch(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        let a1: AccessibilityDirectTouchOptions
        switch word[1] {
        case nil: a1 = []
        case "silentOnTouch": a1 = .silentOnTouch
        case "requiresActivation": a1 = .requiresActivation
        default: return view
        }
        return AnyView(view.accessibilityDirectTouch(a0, options: a1))
    }

    // accessibilityDragPoint(_ point: UnitPoint, description: Text) -> ModifiedContent<Self, AccessibilityAttachmentModifier>
    private static func accessibilityDragPoint(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: UnitPoint
        switch word[0] {
        case nil: return view
        case "zero": a0 = .zero
        case "center": a0 = .center
        case "leading": a0 = .leading
        case "trailing": a0 = .trailing
        case "top": a0 = .top
        case "bottom": a0 = .bottom
        case "topLeading": a0 = .topLeading
        case "topTrailing": a0 = .topTrailing
        case "bottomLeading": a0 = .bottomLeading
        case "bottomTrailing": a0 = .bottomTrailing
        default: return view
        }
        let a1: Text
        switch word[1] {
        case nil: return view
        case let given?: a1 = Text(verbatim: given)
        }
        return AnyView(view.accessibilityDragPoint(a0, description: a1))
    }

    // accessibilityDropPoint(_ point: UnitPoint, description: Text) -> ModifiedContent<Self, AccessibilityAttachmentModifier>
    private static func accessibilityDropPoint(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: UnitPoint
        switch word[0] {
        case nil: return view
        case "zero": a0 = .zero
        case "center": a0 = .center
        case "leading": a0 = .leading
        case "trailing": a0 = .trailing
        case "top": a0 = .top
        case "bottom": a0 = .bottom
        case "topLeading": a0 = .topLeading
        case "topTrailing": a0 = .topTrailing
        case "bottomLeading": a0 = .bottomLeading
        case "bottomTrailing": a0 = .bottomTrailing
        default: return view
        }
        let a1: Text
        switch word[1] {
        case nil: return view
        case let given?: a1 = Text(verbatim: given)
        }
        return AnyView(view.accessibilityDropPoint(a0, description: a1))
    }

    // accessibilityHeading(_ level: AccessibilityHeadingLevel) -> ModifiedContent<Self, AccessibilityAttachmentModifier>
    private static func accessibilityHeading(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: AccessibilityHeadingLevel
        switch word[0] {
        case nil: return view
        case "unspecified": a0 = .unspecified
        case "h1": a0 = .h1
        case "h2": a0 = .h2
        case "h3": a0 = .h3
        case "h4": a0 = .h4
        case "h5": a0 = .h5
        case "h6": a0 = .h6
        default: return view
        }
        return AnyView(view.accessibilityHeading(a0))
    }

    // accessibilityIgnoresInvertColors(_ active: Bool = true)
    private static func accessibilityIgnoresInvertColors(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.accessibilityIgnoresInvertColors(a0))
    }

    // accessibilityRemoveTraits(_ traits: AccessibilityTraits) -> ModifiedContent<Self, AccessibilityAttachmentModifier>
    private static func accessibilityRemoveTraits(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: AccessibilityTraits
        switch word[0] {
        case nil: return view
        case "isButton": a0 = .isButton
        case "isHeader": a0 = .isHeader
        case "isSelected": a0 = .isSelected
        case "isLink": a0 = .isLink
        case "isSearchField": a0 = .isSearchField
        case "isImage": a0 = .isImage
        case "playsSound": a0 = .playsSound
        case "isKeyboardKey": a0 = .isKeyboardKey
        case "isStaticText": a0 = .isStaticText
        case "isSummaryElement": a0 = .isSummaryElement
        case "updatesFrequently": a0 = .updatesFrequently
        case "startsMediaSession": a0 = .startsMediaSession
        case "allowsDirectInteraction": a0 = .allowsDirectInteraction
        case "causesPageTurn": a0 = .causesPageTurn
        case "isModal": a0 = .isModal
        case "isToggle": a0 = .isToggle
        case "isTabBar": a0 = .isTabBar
        default: return view
        }
        return AnyView(view.accessibilityRemoveTraits(a0))
    }

    // accessibilityRespondsToUserInteraction(_ respondsToUserInteraction: Bool, isEnabled: Bool) -> ModifiedContent<Self, AccessibilityAttachmentModifier>
    private static func accessibilityRespondsToUserInteraction(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 18.0, *) else { return view }
        let word = words(value, 2)
        let a0: Bool
        switch word[0] {
        case nil: return view
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        let a1: Bool
        switch word[1] {
        case nil: return view
        case let given?: guard let read = flag(given) else { return view }; a1 = read
        }
        return AnyView(view.accessibilityRespondsToUserInteraction(a0, isEnabled: a1))
    }

    // accessibilityScrollStatus(_ status: Text, isEnabled: Bool = true) -> ModifiedContent<Self, AccessibilityAttachmentModifier>
    private static func accessibilityScrollStatus(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 1)
        let a0: Text
        switch word[0] {
        case nil: return view
        case let given?: a0 = Text(verbatim: given)
        }
        return AnyView(view.accessibilityScrollStatus(a0))
    }

    // accessibilityShowsLargeContentViewer()
    private static func accessibilityShowsLargeContentViewer(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        return AnyView(view.accessibilityShowsLargeContentViewer())
    }

    // accessibilitySortPriority(_ sortPriority: Double) -> ModifiedContent<Self, AccessibilityAttachmentModifier>
    private static func accessibilitySortPriority(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Double
        switch word[0] {
        case nil: return view
        case let given?: guard let read = number(given) else { return view }; a0 = read
        }
        return AnyView(view.accessibilitySortPriority(a0))
    }

    // accessibilityTextContentType(_ value: AccessibilityTextContentType) -> ModifiedContent<Self, AccessibilityAttachmentModifier>
    private static func accessibilityTextContentType(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: AccessibilityTextContentType
        switch word[0] {
        case nil: return view
        case "plain": a0 = .plain
        case "console": a0 = .console
        case "fileSystem": a0 = .fileSystem
        case "messaging": a0 = .messaging
        case "narrative": a0 = .narrative
        case "sourceCode": a0 = .sourceCode
        case "spreadsheet": a0 = .spreadsheet
        case "wordProcessing": a0 = .wordProcessing
        default: return view
        }
        return AnyView(view.accessibilityTextContentType(a0))
    }

    // allowedDynamicRange(_ range: Image.DynamicRange?)
    private static func allowedDynamicRange(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Image.DynamicRange
        switch word[0] {
        case nil: return view
        case "standard": a0 = .standard
        case "constrainedHigh": a0 = .constrainedHigh
        case "high": a0 = .high
        default: return view
        }
        return AnyView(view.allowedDynamicRange(a0))
    }

    // allowsTightening(_ flag: Bool)
    private static func allowsTightening(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.allowsTightening(a0))
    }

    // allowsWindowActivationEvents(_ value: Bool?)
    private static func allowsWindowActivationEvents(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 18.0, *) else { return view }
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.allowsWindowActivationEvents(a0))
    }

    // arrangementViewStyle(_ style: some ArrangementViewStyle)
    private static func arrangementViewStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 27.1, *) else { return view }
        let word = words(value, 1)
        switch word[0] {
        case "split": return AnyView(view.arrangementViewStyle(.split))
        case "overlay": return AnyView(view.arrangementViewStyle(.overlay))
        case "automatic": return AnyView(view.arrangementViewStyle(.automatic))
        default: return view
        }
    }

    // assistiveAccessNavigationIcon(systemImage: String)
    private static func assistiveAccessNavigationIcon(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 1)
        let a0: String
        switch word[0] {
        case nil: return view
        case let given?: a0 = given
        }
        return AnyView(view.assistiveAccessNavigationIcon(systemImage: a0))
    }

    // @MainActor @preconcurrency func backgroundExtensionEffect(isEnabled: Bool)
    private static func backgroundExtensionEffect(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.backgroundExtensionEffect(isEnabled: a0))
    }

    // backgroundStyle<S>(_ style: S) where S : ShapeStyle
    private static func backgroundStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Color
        switch word[0] {
        case nil: return view
        case let given?: guard let read = Modified.color(given, theme: theme) else { return view }; a0 = read
        }
        return AnyView(view.backgroundStyle(a0))
    }

    // badgeProminence(_ prominence: BadgeProminence)
    private static func badgeProminence(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: BadgeProminence
        switch word[0] {
        case nil: return view
        case "decreased": a0 = .decreased
        case "standard": a0 = .standard
        case "increased": a0 = .increased
        default: return view
        }
        return AnyView(view.badgeProminence(a0))
    }

    // baselineOffset(_ baselineOffset: CGFloat)
    private static func baselineOffset(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: CGFloat
        switch word[0] {
        case nil: return view
        case let given?: guard let read = number(given) else { return view }; a0 = CGFloat(read)
        }
        return AnyView(view.baselineOffset(a0))
    }

    // buttonBorderShape(_ shape: ButtonBorderShape)
    private static func buttonBorderShape(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: ButtonBorderShape
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "capsule": a0 = .capsule
        case "roundedRectangle": a0 = .roundedRectangle
        case "circle": a0 = .circle
        default: return view
        }
        return AnyView(view.buttonBorderShape(a0))
    }

    // buttonRepeatBehavior(_ behavior: ButtonRepeatBehavior)
    private static func buttonRepeatBehavior(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: ButtonRepeatBehavior
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "enabled": a0 = .enabled
        case "disabled": a0 = .disabled
        default: return view
        }
        return AnyView(view.buttonRepeatBehavior(a0))
    }

    // buttonSizing(_ sizing: ButtonSizing)
    private static func buttonSizing(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 1)
        let a0: ButtonSizing
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "flexible": a0 = .flexible
        case "fitted": a0 = .fitted
        default: return view
        }
        return AnyView(view.buttonSizing(a0))
    }

    // colorMultiply(_ color: Color)
    private static func colorMultiply(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Color
        switch word[0] {
        case nil: return view
        case let given?: guard let read = Modified.color(given, theme: theme) else { return view }; a0 = read
        }
        return AnyView(view.colorMultiply(a0))
    }

    // compositingGroup()
    private static func compositingGroup(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        return AnyView(view.compositingGroup())
    }

    // containerBackground<S>(_ style: S, for container: ContainerBackgroundPlacement) where S : ShapeStyle
    private static func containerBackground(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: Color
        switch word[0] {
        case nil: return view
        case let given?: guard let read = Modified.color(given, theme: theme) else { return view }; a0 = read
        }
        let a1: ContainerBackgroundPlacement
        switch word[1] {
        case nil: return view
        case "navigation": if #available(iOS 18.0, *) { a1 = .navigation } else { return view }
        case "navigationSplitView": if #available(iOS 18.0, *) { a1 = .navigationSplitView } else { return view }
        default: return view
        }
        return AnyView(view.containerBackground(a0, for: a1))
    }

    // containerCornerOffset(_ edges: Edge.Set, sizeToFit: Bool = false)
    private static func containerCornerOffset(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 2)
        let a0: Edge.Set
        switch word[0] {
        case nil: return view
        case "top": a0 = .top
        case "leading": a0 = .leading
        case "bottom": a0 = .bottom
        case "trailing": a0 = .trailing
        case "all": a0 = .all
        case "horizontal": a0 = .horizontal
        case "vertical": a0 = .vertical
        default: return view
        }
        let a1: Bool
        switch word[1] {
        case nil: a1 = false
        case let given?: guard let read = flag(given) else { return view }; a1 = read
        }
        return AnyView(view.containerCornerOffset(a0, sizeToFit: a1))
    }

    // controlGroupStyle<S>(_ style: S) where S : ControlGroupStyle
    private static func controlGroupStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        switch word[0] {
        case "palette": return AnyView(view.controlGroupStyle(.palette))
        case "automatic": return AnyView(view.controlGroupStyle(.automatic))
        case "navigation": return AnyView(view.controlGroupStyle(.navigation))
        case "menu": return AnyView(view.controlGroupStyle(.menu))
        case "compactMenu": return AnyView(view.controlGroupStyle(.compactMenu))
        default: return view
        }
    }

    // datePickerStyle<S>(_ style: S) where S : DatePickerStyle
    private static func datePickerStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        switch word[0] {
        case "wheel": return AnyView(view.datePickerStyle(.wheel))
        case "automatic": return AnyView(view.datePickerStyle(.automatic))
        case "graphical": return AnyView(view.datePickerStyle(.graphical))
        case "compact": return AnyView(view.datePickerStyle(.compact))
        default: return view
        }
    }

    // defaultAdaptableTabBarPlacement(_ defaultPlacement: AdaptableTabBarPlacement = .automatic)
    private static func defaultAdaptableTabBarPlacement(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 18.0, *) else { return view }
        let word = words(value, 1)
        let a0: AdaptableTabBarPlacement
        switch word[0] {
        case nil: a0 = .automatic
        case "automatic": a0 = .automatic
        case "tabBar": a0 = .tabBar
        case "sidebar": a0 = .sidebar
        default: return view
        }
        return AnyView(view.defaultAdaptableTabBarPlacement(a0))
    }

    // defaultHoverEffect(_ effect: HoverEffect?)
    private static func defaultHoverEffect(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: HoverEffect
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "highlight": a0 = .highlight
        case "lift": a0 = .lift
        default: return view
        }
        return AnyView(view.defaultHoverEffect(a0))
    }

    // defaultTabBarPlacement(_ defaultPlacement: AdaptableTabBarPlacement)
    private static func defaultTabBarPlacement(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 27.0, *) else { return view }
        let word = words(value, 1)
        let a0: AdaptableTabBarPlacement
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "tabBar": a0 = .tabBar
        case "sidebar": a0 = .sidebar
        default: return view
        }
        return AnyView(view.defaultTabBarPlacement(a0))
    }

    // defersSystemGestures(on edges: Edge.Set)
    private static func defersSystemGestures(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Edge.Set
        switch word[0] {
        case nil: return view
        case "top": a0 = .top
        case "leading": a0 = .leading
        case "bottom": a0 = .bottom
        case "trailing": a0 = .trailing
        case "all": a0 = .all
        case "horizontal": a0 = .horizontal
        case "vertical": a0 = .vertical
        default: return view
        }
        return AnyView(view.defersSystemGestures(on: a0))
    }

    // deleteDisabled(_ isDisabled: Bool)
    private static func deleteDisabled(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.deleteDisabled(a0))
    }

    // disclosureGroupStyle<S>(_ style: S) where S : DisclosureGroupStyle
    private static func disclosureGroupStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        switch word[0] {
        case "automatic": return AnyView(view.disclosureGroupStyle(.automatic))
        default: return view
        }
    }

    // drawingGroup(opaque: Bool = false, colorMode: ColorRenderingMode = .nonLinear)
    private static func drawingGroup(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: Bool
        switch word[0] {
        case nil: a0 = false
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        let a1: ColorRenderingMode
        switch word[1] {
        case nil: a1 = .nonLinear
        case "nonLinear": a1 = .nonLinear
        case "linear": a1 = .linear
        case "extendedLinear": a1 = .extendedLinear
        default: return view
        }
        return AnyView(view.drawingGroup(opaque: a0, colorMode: a1))
    }

    // fileDialogBrowserOptions(_ options: FileDialogBrowserOptions)
    private static func fileDialogBrowserOptions(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: FileDialogBrowserOptions
        switch word[0] {
        case nil: return view
        case "enumeratePackages": a0 = .enumeratePackages
        case "includeHiddenFiles": a0 = .includeHiddenFiles
        case "displayFileExtensions": a0 = .displayFileExtensions
        default: return view
        }
        return AnyView(view.fileDialogBrowserOptions(a0))
    }

    // fileDialogConfirmationLabel(_ label: Text?)
    private static func fileDialogConfirmationLabel(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Text
        switch word[0] {
        case nil: return view
        case let given?: a0 = Text(verbatim: given)
        }
        return AnyView(view.fileDialogConfirmationLabel(a0))
    }

    // fileDialogCustomizationID(_ id: String)
    private static func fileDialogCustomizationID(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: String
        switch word[0] {
        case nil: return view
        case let given?: a0 = given
        }
        return AnyView(view.fileDialogCustomizationID(a0))
    }

    // fileDialogImportsUnresolvedAliases(_ imports: Bool)
    private static func fileDialogImportsUnresolvedAliases(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.fileDialogImportsUnresolvedAliases(a0))
    }

    // fileDialogMessage(_ message: Text?)
    private static func fileDialogMessage(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Text
        switch word[0] {
        case nil: return view
        case let given?: a0 = Text(verbatim: given)
        }
        return AnyView(view.fileDialogMessage(a0))
    }

    // fileExporterFilenameLabel(_ label: Text?)
    private static func fileExporterFilenameLabel(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Text
        switch word[0] {
        case nil: return view
        case let given?: a0 = Text(verbatim: given)
        }
        return AnyView(view.fileExporterFilenameLabel(a0))
    }

    // findDisabled(_ isDisabled: Bool = true)
    private static func findDisabled(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.findDisabled(a0))
    }

    // flipsForRightToLeftLayoutDirection(_ enabled: Bool)
    private static func flipsForRightToLeftLayoutDirection(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.flipsForRightToLeftLayoutDirection(a0))
    }

    // focusEffectDisabled(_ disabled: Bool = true)
    private static func focusEffectDisabled(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.focusEffectDisabled(a0))
    }

    // focusable(_ isFocusable: Bool = true, interactions: FocusInteractions)
    private static func focusable(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        let a1: FocusInteractions
        switch word[1] {
        case nil: return view
        case "activate": a1 = .activate
        case "edit": a1 = .edit
        case "automatic": a1 = .automatic
        default: return view
        }
        return AnyView(view.focusable(a0, interactions: a1))
    }

    // formStyle<S>(_ style: S) where S : FormStyle
    private static func formStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        switch word[0] {
        case "columns": return AnyView(view.formStyle(.columns))
        case "grouped": return AnyView(view.formStyle(.grouped))
        case "automatic": return AnyView(view.formStyle(.automatic))
        default: return view
        }
    }

    // gaugeStyle<S>(_ style: S) where S : GaugeStyle
    private static func gaugeStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        switch word[0] {
        case "accessoryCircularCapacity": return AnyView(view.gaugeStyle(.accessoryCircularCapacity))
        case "linearCapacity": return AnyView(view.gaugeStyle(.linearCapacity))
        case "accessoryLinear": return AnyView(view.gaugeStyle(.accessoryLinear))
        case "accessoryLinearCapacity": return AnyView(view.gaugeStyle(.accessoryLinearCapacity))
        case "automatic": return AnyView(view.gaugeStyle(.automatic))
        case "accessoryCircular": return AnyView(view.gaugeStyle(.accessoryCircular))
        default: return view
        }
    }

    // @MainActor @preconcurrency func glassEffectTransition(_ transition: GlassEffectTransition)
    private static func glassEffectTransition(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 1)
        let a0: GlassEffectTransition
        switch word[0] {
        case nil: return view
        case "matchedGeometry": a0 = .matchedGeometry
        case "materialize": a0 = .materialize
        case "identity": a0 = .identity
        default: return view
        }
        return AnyView(view.glassEffectTransition(a0))
    }

    // gridCellAnchor(_ anchor: UnitPoint)
    private static func gridCellAnchor(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: UnitPoint
        switch word[0] {
        case nil: return view
        case "zero": a0 = .zero
        case "center": a0 = .center
        case "leading": a0 = .leading
        case "trailing": a0 = .trailing
        case "top": a0 = .top
        case "bottom": a0 = .bottom
        case "topLeading": a0 = .topLeading
        case "topTrailing": a0 = .topTrailing
        case "bottomLeading": a0 = .bottomLeading
        case "bottomTrailing": a0 = .bottomTrailing
        default: return view
        }
        return AnyView(view.gridCellAnchor(a0))
    }

    // gridCellColumns(_ count: Int)
    private static func gridCellColumns(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Int
        switch word[0] {
        case nil: return view
        case let given?: guard let read = Int(given) else { return view }; a0 = read
        }
        return AnyView(view.gridCellColumns(a0))
    }

    // gridCellUnsizedAxes(_ axes: Axis.Set)
    private static func gridCellUnsizedAxes(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Axis.Set
        switch word[0] {
        case nil: return view
        case "horizontal": a0 = .horizontal
        case "vertical": a0 = .vertical
        default: return view
        }
        return AnyView(view.gridCellUnsizedAxes(a0))
    }

    // gridColumnAlignment(_ guide: HorizontalAlignment)
    private static func gridColumnAlignment(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: HorizontalAlignment
        switch word[0] {
        case nil: return view
        case "leading": a0 = .leading
        case "center": a0 = .center
        case "trailing": a0 = .trailing
        case "listRowSeparatorLeading": a0 = .listRowSeparatorLeading
        case "listRowSeparatorTrailing": a0 = .listRowSeparatorTrailing
        default: return view
        }
        return AnyView(view.gridColumnAlignment(a0))
    }

    // groupBoxStyle<S>(_ style: S) where S : GroupBoxStyle
    private static func groupBoxStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        switch word[0] {
        case "automatic": return AnyView(view.groupBoxStyle(.automatic))
        default: return view
        }
    }

    // handGestureShortcut(_ shortcut: HandGestureShortcut, isEnabled: Bool = true)
    private static func handGestureShortcut(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 18.0, *) else { return view }
        let word = words(value, 2)
        let a0: HandGestureShortcut
        switch word[0] {
        case nil: return view
        case "primaryAction": a0 = .primaryAction
        default: return view
        }
        let a1: Bool
        switch word[1] {
        case nil: a1 = true
        case let given?: guard let read = flag(given) else { return view }; a1 = read
        }
        return AnyView(view.handGestureShortcut(a0, isEnabled: a1))
    }

    // headerProminence(_ prominence: Prominence)
    private static func headerProminence(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Prominence
        switch word[0] {
        case nil: return view
        case "standard": a0 = .standard
        case "increased": a0 = .increased
        default: return view
        }
        return AnyView(view.headerProminence(a0))
    }

    // hoverEffect(_ effect: HoverEffect = .automatic, isEnabled: Bool = true)
    private static func hoverEffect(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: HoverEffect
        switch word[0] {
        case nil: a0 = .automatic
        case "automatic": a0 = .automatic
        case "highlight": a0 = .highlight
        case "lift": a0 = .lift
        default: return view
        }
        let a1: Bool
        switch word[1] {
        case nil: a1 = true
        case let given?: guard let read = flag(given) else { return view }; a1 = read
        }
        return AnyView(view.hoverEffect(a0, isEnabled: a1))
    }

    // hoverEffectDisabled(_ disabled: Bool = true)
    private static func hoverEffectDisabled(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.hoverEffectDisabled(a0))
    }

    // imageScale(_ scale: Image.Scale)
    private static func imageScale(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Image.Scale
        switch word[0] {
        case nil: return view
        case "small": a0 = .small
        case "medium": a0 = .medium
        case "large": a0 = .large
        default: return view
        }
        return AnyView(view.imageScale(a0))
    }

    // indexViewStyle<S>(_ style: S) where S : IndexViewStyle
    private static func indexViewStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        switch word[0] {
        case "page": return AnyView(view.indexViewStyle(.page))
        default: return view
        }
    }

    // inspectorColumnWidth(min: CGFloat? = nil, ideal: CGFloat, max: CGFloat? = nil)
    private static func inspectorColumnWidth(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 3)
        let a0: CGFloat?
        switch word[0] {
        case nil: a0 = nil
        case let given?: guard let read = number(given) else { return view }; a0 = CGFloat(read)
        }
        let a1: CGFloat
        switch word[1] {
        case nil: return view
        case let given?: guard let read = number(given) else { return view }; a1 = CGFloat(read)
        }
        let a2: CGFloat?
        switch word[2] {
        case nil: a2 = nil
        case let given?: guard let read = number(given) else { return view }; a2 = CGFloat(read)
        }
        return AnyView(view.inspectorColumnWidth(min: a0, ideal: a1, max: a2))
    }

    // interactiveDismissDisabled(_ isDisabled: Bool = true)
    private static func interactiveDismissDisabled(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.interactiveDismissDisabled(a0))
    }

    // invalidatableContent(_ invalidatable: Bool = true)
    private static func invalidatableContent(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.invalidatableContent(a0))
    }

    // kerning(_ kerning: CGFloat)
    private static func kerning(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: CGFloat
        switch word[0] {
        case nil: return view
        case let given?: guard let read = number(given) else { return view }; a0 = CGFloat(read)
        }
        return AnyView(view.kerning(a0))
    }

    // labelIconToTitleSpacing(_ value: CGFloat)
    private static func labelIconToTitleSpacing(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 1)
        let a0: CGFloat
        switch word[0] {
        case nil: return view
        case let given?: guard let read = number(given) else { return view }; a0 = CGFloat(read)
        }
        return AnyView(view.labelIconToTitleSpacing(a0))
    }

    // labelReservedIconWidth(_ value: CGFloat)
    private static func labelReservedIconWidth(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 1)
        let a0: CGFloat
        switch word[0] {
        case nil: return view
        case let given?: guard let read = number(given) else { return view }; a0 = CGFloat(read)
        }
        return AnyView(view.labelReservedIconWidth(a0))
    }

    // labelStyle<S>(_ style: S) where S : LabelStyle
    private static func labelStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        switch word[0] {
        case "automatic": return AnyView(view.labelStyle(.automatic))
        case "iconOnly": return AnyView(view.labelStyle(.iconOnly))
        case "titleAndIcon": return AnyView(view.labelStyle(.titleAndIcon))
        case "titleOnly": return AnyView(view.labelStyle(.titleOnly))
        default: return view
        }
    }

    // labeledContentStyle<S>(_ style: S) where S : LabeledContentStyle
    private static func labeledContentStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        switch word[0] {
        case "automatic": return AnyView(view.labeledContentStyle(.automatic))
        default: return view
        }
    }

    // labelsVisibility(_ visibility: Visibility)
    private static func labelsVisibility(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 18.0, *) else { return view }
        let word = words(value, 1)
        let a0: Visibility
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "visible": a0 = .visible
        case "hidden": a0 = .hidden
        default: return view
        }
        return AnyView(view.labelsVisibility(a0))
    }

    // layoutDirectionBehavior(_ behavior: LayoutDirectionBehavior)
    private static func layoutDirectionBehavior(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: LayoutDirectionBehavior
        switch word[0] {
        case nil: return view
        case "fixed": a0 = .fixed
        case "mirrors": a0 = .mirrors
        default: return view
        }
        return AnyView(view.layoutDirectionBehavior(a0))
    }

    // listItemTint(_ tint: Color?)
    private static func listItemTint(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Color
        switch word[0] {
        case nil: return view
        case let given?: guard let read = Modified.color(given, theme: theme) else { return view }; a0 = read
        }
        return AnyView(view.listItemTint(a0))
    }

    // listRowSeparatorTint(_ color: Color?, edges: VerticalEdge.Set = .all)
    private static func listRowSeparatorTint(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: Color
        switch word[0] {
        case nil: return view
        case let given?: guard let read = Modified.color(given, theme: theme) else { return view }; a0 = read
        }
        let a1: VerticalEdge.Set
        switch word[1] {
        case nil: a1 = .all
        case "top": a1 = .top
        case "bottom": a1 = .bottom
        case "all": a1 = .all
        default: return view
        }
        return AnyView(view.listRowSeparatorTint(a0, edges: a1))
    }

    // listRowSpacing(_ spacing: CGFloat?)
    private static func listRowSpacing(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: CGFloat
        switch word[0] {
        case nil: return view
        case let given?: guard let read = number(given) else { return view }; a0 = CGFloat(read)
        }
        return AnyView(view.listRowSpacing(a0))
    }

    // listSectionIndexVisibility(_ visibility: Visibility)
    private static func listSectionIndexVisibility(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 1)
        let a0: Visibility
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "visible": a0 = .visible
        case "hidden": a0 = .hidden
        default: return view
        }
        return AnyView(view.listSectionIndexVisibility(a0))
    }

    // listSectionMargins(_ edges: Edge.Set = .all, _ length: CGFloat?)
    private static func listSectionMargins(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 2)
        let a0: Edge.Set
        switch word[0] {
        case nil: a0 = .all
        case "top": a0 = .top
        case "leading": a0 = .leading
        case "bottom": a0 = .bottom
        case "trailing": a0 = .trailing
        case "all": a0 = .all
        case "horizontal": a0 = .horizontal
        case "vertical": a0 = .vertical
        default: return view
        }
        let a1: CGFloat
        switch word[1] {
        case nil: return view
        case let given?: guard let read = number(given) else { return view }; a1 = CGFloat(read)
        }
        return AnyView(view.listSectionMargins(a0, a1))
    }

    // listSectionSeparator(_ visibility: Visibility, edges: VerticalEdge.Set = .all)
    private static func listSectionSeparator(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: Visibility
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "visible": a0 = .visible
        case "hidden": a0 = .hidden
        default: return view
        }
        let a1: VerticalEdge.Set
        switch word[1] {
        case nil: a1 = .all
        case "top": a1 = .top
        case "bottom": a1 = .bottom
        case "all": a1 = .all
        default: return view
        }
        return AnyView(view.listSectionSeparator(a0, edges: a1))
    }

    // listSectionSeparatorTint(_ color: Color?, edges: VerticalEdge.Set = .all)
    private static func listSectionSeparatorTint(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: Color
        switch word[0] {
        case nil: return view
        case let given?: guard let read = Modified.color(given, theme: theme) else { return view }; a0 = read
        }
        let a1: VerticalEdge.Set
        switch word[1] {
        case nil: a1 = .all
        case "top": a1 = .top
        case "bottom": a1 = .bottom
        case "all": a1 = .all
        default: return view
        }
        return AnyView(view.listSectionSeparatorTint(a0, edges: a1))
    }

    // listSectionSpacing(_ spacing: CGFloat)
    private static func listSectionSpacing(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: CGFloat
        switch word[0] {
        case nil: return view
        case let given?: guard let read = number(given) else { return view }; a0 = CGFloat(read)
        }
        return AnyView(view.listSectionSpacing(a0))
    }

    // luminanceToAlpha()
    private static func luminanceToAlpha(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        return AnyView(view.luminanceToAlpha())
    }

    // materialActiveAppearance(_ appearance: MaterialActiveAppearance)
    private static func materialActiveAppearance(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 18.0, *) else { return view }
        let word = words(value, 1)
        let a0: MaterialActiveAppearance
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "active": a0 = .active
        case "matchWindow": a0 = .matchWindow
        default: return view
        }
        return AnyView(view.materialActiveAppearance(a0))
    }

    // menuActionDismissBehavior(_ behavior: MenuActionDismissBehavior)
    private static func menuActionDismissBehavior(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: MenuActionDismissBehavior
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "enabled": a0 = .enabled
        case "disabled": a0 = .disabled
        default: return view
        }
        return AnyView(view.menuActionDismissBehavior(a0))
    }

    // menuIndicator(_ visibility: Visibility)
    private static func menuIndicator(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Visibility
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "visible": a0 = .visible
        case "hidden": a0 = .hidden
        default: return view
        }
        return AnyView(view.menuIndicator(a0))
    }

    // menuOrder(_ order: MenuOrder)
    private static func menuOrder(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: MenuOrder
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "priority": a0 = .priority
        case "fixed": a0 = .fixed
        default: return view
        }
        return AnyView(view.menuOrder(a0))
    }

    // menuStyle<S>(_ style: S) where S : MenuStyle
    private static func menuStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        switch word[0] {
        case "button": return AnyView(view.menuStyle(.button))
        case "automatic": return AnyView(view.menuStyle(.automatic))
        default: return view
        }
    }

    // moveDisabled(_ isDisabled: Bool)
    private static func moveDisabled(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.moveDisabled(a0))
    }

    // navigationBarBackButtonHidden(_ hidesBackButton: Bool = true)
    private static func navigationBarBackButtonHidden(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.navigationBarBackButtonHidden(a0))
    }

    // navigationBarTitleDisplayMode(_ displayMode: NavigationBarItem.TitleDisplayMode)
    private static func navigationBarTitleDisplayMode(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: NavigationBarItem.TitleDisplayMode
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "inline": a0 = .inline
        case "large": a0 = .large
        default: return view
        }
        return AnyView(view.navigationBarTitleDisplayMode(a0))
    }

    // @MainActor @export(implementation) @preconcurrency func navigationLinkIndicatorVisibility(_ visibility: Visibility)
    private static func navigationLinkIndicatorVisibility(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Visibility
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "visible": a0 = .visible
        case "hidden": a0 = .hidden
        default: return view
        }
        return AnyView(view.navigationLinkIndicatorVisibility(a0))
    }

    // navigationSplitViewColumnWidth(min: CGFloat? = nil, ideal: CGFloat, max: CGFloat? = nil)
    private static func navigationSplitViewColumnWidth(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 3)
        let a0: CGFloat?
        switch word[0] {
        case nil: a0 = nil
        case let given?: guard let read = number(given) else { return view }; a0 = CGFloat(read)
        }
        let a1: CGFloat
        switch word[1] {
        case nil: return view
        case let given?: guard let read = number(given) else { return view }; a1 = CGFloat(read)
        }
        let a2: CGFloat?
        switch word[2] {
        case nil: a2 = nil
        case let given?: guard let read = number(given) else { return view }; a2 = CGFloat(read)
        }
        return AnyView(view.navigationSplitViewColumnWidth(min: a0, ideal: a1, max: a2))
    }

    // navigationSplitViewStyle<S>(_ style: S) where S : NavigationSplitViewStyle
    private static func navigationSplitViewStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        switch word[0] {
        case "balanced": return AnyView(view.navigationSplitViewStyle(.balanced))
        case "prominentDetail": return AnyView(view.navigationSplitViewStyle(.prominentDetail))
        case "automatic": return AnyView(view.navigationSplitViewStyle(.automatic))
        default: return view
        }
    }

    // @MainActor @preconcurrency func onOpenURL(prefersInApp: Bool)
    private static func onOpenURL(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.onOpenURL(prefersInApp: a0))
    }

    // overlayArrangementEdge(_ edge: VerticalEdge?)
    private static func overlayArrangementEdge(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 27.1, *) else { return view }
        let word = words(value, 1)
        let a0: VerticalEdge
        switch word[0] {
        case nil: return view
        case "top": a0 = .top
        case "bottom": a0 = .bottom
        default: return view
        }
        return AnyView(view.overlayArrangementEdge(a0))
    }

    // paletteSelectionEffect(_ effect: PaletteSelectionEffect)
    private static func paletteSelectionEffect(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: PaletteSelectionEffect
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "custom": a0 = .custom
        default: return view
        }
        return AnyView(view.paletteSelectionEffect(a0))
    }

    // persistentSystemOverlays(_ visibility: Visibility)
    private static func persistentSystemOverlays(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Visibility
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "visible": a0 = .visible
        case "hidden": a0 = .hidden
        default: return view
        }
        return AnyView(view.persistentSystemOverlays(a0))
    }

    // position(x: CGFloat = 0, y: CGFloat = 0)
    private static func position(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: CGFloat
        switch word[0] {
        case nil: a0 = 0
        case let given?: guard let read = number(given) else { return view }; a0 = CGFloat(read)
        }
        let a1: CGFloat
        switch word[1] {
        case nil: a1 = 0
        case let given?: guard let read = number(given) else { return view }; a1 = CGFloat(read)
        }
        return AnyView(view.position(x: a0, y: a1))
    }

    // preferredColorScheme(_ colorScheme: ColorScheme?)
    private static func preferredColorScheme(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: ColorScheme
        switch word[0] {
        case nil: return view
        case "light": a0 = .light
        case "dark": a0 = .dark
        default: return view
        }
        return AnyView(view.preferredColorScheme(a0))
    }

    // presentationBackground<S>(_ style: S) where S : ShapeStyle
    private static func presentationBackground(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Color
        switch word[0] {
        case nil: return view
        case let given?: guard let read = Modified.color(given, theme: theme) else { return view }; a0 = read
        }
        return AnyView(view.presentationBackground(a0))
    }

    // presentationBackgroundInteraction(_ interaction: PresentationBackgroundInteraction)
    private static func presentationBackgroundInteraction(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: PresentationBackgroundInteraction
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "enabled": a0 = .enabled
        case "disabled": a0 = .disabled
        default: return view
        }
        return AnyView(view.presentationBackgroundInteraction(a0))
    }

    // presentationContentInteraction(_ behavior: PresentationContentInteraction)
    private static func presentationContentInteraction(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: PresentationContentInteraction
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "resizes": a0 = .resizes
        case "scrolls": a0 = .scrolls
        default: return view
        }
        return AnyView(view.presentationContentInteraction(a0))
    }

    // presentationCornerRadius(_ cornerRadius: CGFloat?)
    private static func presentationCornerRadius(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: CGFloat
        switch word[0] {
        case nil: return view
        case let given?: guard let read = number(given) else { return view }; a0 = CGFloat(read)
        }
        return AnyView(view.presentationCornerRadius(a0))
    }

    // presentationDragIndicator(_ visibility: Visibility)
    private static func presentationDragIndicator(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Visibility
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "visible": a0 = .visible
        case "hidden": a0 = .hidden
        default: return view
        }
        return AnyView(view.presentationDragIndicator(a0))
    }

    // presentationPlacement(_ placement: PresentationPlacement)
    private static func presentationPlacement(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 27.0, *) else { return view }
        let word = words(value, 1)
        let a0: PresentationPlacement
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "leading": a0 = .leading
        case "center": a0 = .center
        case "trailing": a0 = .trailing
        default: return view
        }
        return AnyView(view.presentationPlacement(a0))
    }

    // presentationSizing(_ sizing: some PresentationSizing)
    private static func presentationSizing(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 18.0, *) else { return view }
        let word = words(value, 1)
        switch word[0] {
        case "form": return AnyView(view.presentationSizing(.form))
        case "page": return AnyView(view.presentationSizing(.page))
        case "fitted": return AnyView(view.presentationSizing(.fitted))
        case "automatic": return AnyView(view.presentationSizing(.automatic))
        default: return view
        }
    }

    // progressViewStyle<S>(_ style: S) where S : ProgressViewStyle
    private static func progressViewStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        switch word[0] {
        case "linear": return AnyView(view.progressViewStyle(.linear))
        case "circular": return AnyView(view.progressViewStyle(.circular))
        case "automatic": return AnyView(view.progressViewStyle(.automatic))
        default: return view
        }
    }

    // replaceDisabled(_ isDisabled: Bool = true)
    private static func replaceDisabled(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.replaceDisabled(a0))
    }

    // safeAreaPadding(_ edges: Edge.Set = .all, _ length: CGFloat? = nil)
    private static func safeAreaPadding(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: Edge.Set
        switch word[0] {
        case nil: a0 = .all
        case "top": a0 = .top
        case "leading": a0 = .leading
        case "bottom": a0 = .bottom
        case "trailing": a0 = .trailing
        case "all": a0 = .all
        case "horizontal": a0 = .horizontal
        case "vertical": a0 = .vertical
        default: return view
        }
        let a1: CGFloat?
        switch word[1] {
        case nil: a1 = nil
        case let given?: guard let read = number(given) else { return view }; a1 = CGFloat(read)
        }
        return AnyView(view.safeAreaPadding(a0, a1))
    }

    // scenePadding(_ padding: ScenePadding, edges: Edge.Set = .all)
    private static func scenePadding(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: ScenePadding
        switch word[0] {
        case nil: return view
        case "minimum": a0 = .minimum
        default: return view
        }
        let a1: Edge.Set
        switch word[1] {
        case nil: a1 = .all
        case "top": a1 = .top
        case "leading": a1 = .leading
        case "bottom": a1 = .bottom
        case "trailing": a1 = .trailing
        case "all": a1 = .all
        case "horizontal": a1 = .horizontal
        case "vertical": a1 = .vertical
        default: return view
        }
        return AnyView(view.scenePadding(a0, edges: a1))
    }

    // scrollBounceBehavior(_ behavior: ScrollBounceBehavior, axes: Axis.Set = [.vertical])
    private static func scrollBounceBehavior(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: ScrollBounceBehavior
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "always": a0 = .always
        case "basedOnSize": a0 = .basedOnSize
        default: return view
        }
        let a1: Axis.Set
        switch word[1] {
        case nil: a1 = [.vertical]
        case "horizontal": a1 = .horizontal
        case "vertical": a1 = .vertical
        default: return view
        }
        return AnyView(view.scrollBounceBehavior(a0, axes: a1))
    }

    // scrollClipDisabled(_ disabled: Bool = true)
    private static func scrollClipDisabled(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.scrollClipDisabled(a0))
    }

    // scrollContentBackground(_ visibility: Visibility)
    private static func scrollContentBackground(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Visibility
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "visible": a0 = .visible
        case "hidden": a0 = .hidden
        default: return view
        }
        return AnyView(view.scrollContentBackground(a0))
    }

    // scrollDisabled(_ disabled: Bool)
    private static func scrollDisabled(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.scrollDisabled(a0))
    }

    // scrollEdgeEffectHidden(_ hidden: Bool = true, for edges: Edge.Set = .all)
    private static func scrollEdgeEffectHidden(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 2)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        let a1: Edge.Set
        switch word[1] {
        case nil: a1 = .all
        case "top": a1 = .top
        case "leading": a1 = .leading
        case "bottom": a1 = .bottom
        case "trailing": a1 = .trailing
        case "all": a1 = .all
        case "horizontal": a1 = .horizontal
        case "vertical": a1 = .vertical
        default: return view
        }
        return AnyView(view.scrollEdgeEffectHidden(a0, for: a1))
    }

    // scrollEdgeEffectStyle(_ style: ScrollEdgeEffectStyle?, for edges: Edge.Set)
    private static func scrollEdgeEffectStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 2)
        let a0: ScrollEdgeEffectStyle
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "hard": a0 = .hard
        case "soft": a0 = .soft
        default: return view
        }
        let a1: Edge.Set
        switch word[1] {
        case nil: return view
        case "top": a1 = .top
        case "leading": a1 = .leading
        case "bottom": a1 = .bottom
        case "trailing": a1 = .trailing
        case "all": a1 = .all
        case "horizontal": a1 = .horizontal
        case "vertical": a1 = .vertical
        default: return view
        }
        return AnyView(view.scrollEdgeEffectStyle(a0, for: a1))
    }

    // scrollIndicatorsFlash(onAppear: Bool)
    private static func scrollIndicatorsFlash(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.scrollIndicatorsFlash(onAppear: a0))
    }

    // searchCompletion(_ completion: String)
    private static func searchCompletion(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: String
        switch word[0] {
        case nil: return view
        case let given?: a0 = given
        }
        return AnyView(view.searchCompletion(a0))
    }

    // searchDictationBehavior(_ dictationBehavior: TextInputDictationBehavior)
    private static func searchDictationBehavior(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: TextInputDictationBehavior
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        default: return view
        }
        return AnyView(view.searchDictationBehavior(a0))
    }

    // searchPresentationToolbarBehavior(_ behavior: SearchPresentationToolbarBehavior)
    private static func searchPresentationToolbarBehavior(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 17.1, *) else { return view }
        let word = words(value, 1)
        let a0: SearchPresentationToolbarBehavior
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "avoidHidingContent": a0 = .avoidHidingContent
        default: return view
        }
        return AnyView(view.searchPresentationToolbarBehavior(a0))
    }

    // searchSuggestions(_ visibility: Visibility, for placements: SearchSuggestionsPlacement.Set)
    private static func searchSuggestions(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: Visibility
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "visible": a0 = .visible
        case "hidden": a0 = .hidden
        default: return view
        }
        let a1: SearchSuggestionsPlacement.Set
        switch word[1] {
        case nil: return view
        case "menu": a1 = .menu
        case "content": a1 = .content
        default: return view
        }
        return AnyView(view.searchSuggestions(a0, for: a1))
    }

    // searchToolbarBehavior(_ behavior: SearchToolbarBehavior)
    private static func searchToolbarBehavior(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 1)
        let a0: SearchToolbarBehavior
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "minimize": a0 = .minimize
        default: return view
        }
        return AnyView(view.searchToolbarBehavior(a0))
    }

    // sectionIndexLabel(_ label: Text?)
    private static func sectionIndexLabel(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 1)
        let a0: Text
        switch word[0] {
        case nil: return view
        case let given?: a0 = Text(verbatim: given)
        }
        return AnyView(view.sectionIndexLabel(a0))
    }

    // selectionDisabled(_ isDisabled: Bool = true)
    private static func selectionDisabled(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.selectionDisabled(a0))
    }

    // sliderThumbVisibility(_ visibility: Visibility)
    private static func sliderThumbVisibility(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 1)
        let a0: Visibility
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "visible": a0 = .visible
        case "hidden": a0 = .hidden
        default: return view
        }
        return AnyView(view.sliderThumbVisibility(a0))
    }

    // speechAdjustedPitch(_ value: Double)
    private static func speechAdjustedPitch(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Double
        switch word[0] {
        case nil: return view
        case let given?: guard let read = number(given) else { return view }; a0 = read
        }
        return AnyView(view.speechAdjustedPitch(a0))
    }

    // speechAlwaysIncludesPunctuation(_ value: Bool = true)
    private static func speechAlwaysIncludesPunctuation(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.speechAlwaysIncludesPunctuation(a0))
    }

    // speechAnnouncementsQueued(_ value: Bool = true)
    private static func speechAnnouncementsQueued(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.speechAnnouncementsQueued(a0))
    }

    // speechSpellsOutCharacters(_ value: Bool = true)
    private static func speechSpellsOutCharacters(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.speechSpellsOutCharacters(a0))
    }

    // splitArrangementFixedLayoutSize(horizontal: Bool = true, vertical: Bool = true)
    private static func splitArrangementFixedLayoutSize(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 27.1, *) else { return view }
        let word = words(value, 2)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        let a1: Bool
        switch word[1] {
        case nil: a1 = true
        case let given?: guard let read = flag(given) else { return view }; a1 = read
        }
        return AnyView(view.splitArrangementFixedLayoutSize(horizontal: a0, vertical: a1))
    }

    // splitArrangementLayoutRatio(minHorizontal: CGFloat? = nil, idealHorizontal: CGFloat? = nil, maxHorizontal: CGFloat? = nil, minVertical: CGFloat? = nil, idealVertical: CGFloat? = nil, maxVertical: CGFloat? = nil)
    private static func splitArrangementLayoutRatio(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 27.1, *) else { return view }
        let word = words(value, 6)
        let a0: CGFloat?
        switch word[0] {
        case nil: a0 = nil
        case let given?: guard let read = number(given) else { return view }; a0 = CGFloat(read)
        }
        let a1: CGFloat?
        switch word[1] {
        case nil: a1 = nil
        case let given?: guard let read = number(given) else { return view }; a1 = CGFloat(read)
        }
        let a2: CGFloat?
        switch word[2] {
        case nil: a2 = nil
        case let given?: guard let read = number(given) else { return view }; a2 = CGFloat(read)
        }
        let a3: CGFloat?
        switch word[3] {
        case nil: a3 = nil
        case let given?: guard let read = number(given) else { return view }; a3 = CGFloat(read)
        }
        let a4: CGFloat?
        switch word[4] {
        case nil: a4 = nil
        case let given?: guard let read = number(given) else { return view }; a4 = CGFloat(read)
        }
        let a5: CGFloat?
        switch word[5] {
        case nil: a5 = nil
        case let given?: guard let read = number(given) else { return view }; a5 = CGFloat(read)
        }
        return AnyView(view.splitArrangementLayoutRatio(minHorizontal: a0, idealHorizontal: a1, maxHorizontal: a2, minVertical: a3, idealVertical: a4, maxVertical: a5))
    }

    // splitArrangementLayoutSize(minWidth: CGFloat? = nil, idealWidth: CGFloat? = nil, maxWidth: CGFloat? = nil, minHeight: CGFloat? = nil, idealHeight: CGFloat? = nil, maxHeight: CGFloat? = nil)
    private static func splitArrangementLayoutSize(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 27.1, *) else { return view }
        let word = words(value, 6)
        let a0: CGFloat?
        switch word[0] {
        case nil: a0 = nil
        case let given?: guard let read = number(given) else { return view }; a0 = CGFloat(read)
        }
        let a1: CGFloat?
        switch word[1] {
        case nil: a1 = nil
        case let given?: guard let read = number(given) else { return view }; a1 = CGFloat(read)
        }
        let a2: CGFloat?
        switch word[2] {
        case nil: a2 = nil
        case let given?: guard let read = number(given) else { return view }; a2 = CGFloat(read)
        }
        let a3: CGFloat?
        switch word[3] {
        case nil: a3 = nil
        case let given?: guard let read = number(given) else { return view }; a3 = CGFloat(read)
        }
        let a4: CGFloat?
        switch word[4] {
        case nil: a4 = nil
        case let given?: guard let read = number(given) else { return view }; a4 = CGFloat(read)
        }
        let a5: CGFloat?
        switch word[5] {
        case nil: a5 = nil
        case let given?: guard let read = number(given) else { return view }; a5 = CGFloat(read)
        }
        return AnyView(view.splitArrangementLayoutSize(minWidth: a0, idealWidth: a1, maxWidth: a2, minHeight: a3, idealHeight: a4, maxHeight: a5))
    }

    // springLoadingBehavior(_ behavior: SpringLoadingBehavior)
    private static func springLoadingBehavior(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: SpringLoadingBehavior
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "enabled": a0 = .enabled
        case "disabled": a0 = .disabled
        default: return view
        }
        return AnyView(view.springLoadingBehavior(a0))
    }

    // submitScope(_ isBlocking: Bool = true)
    private static func submitScope(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.submitScope(a0))
    }

    // swipeActionsContainer()
    private static func swipeActionsContainer(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 27.0, *) else { return view }
        return AnyView(view.swipeActionsContainer())
    }

    // symbolColorRenderingMode(_ mode: SymbolColorRenderingMode?)
    private static func symbolColorRenderingMode(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 1)
        let a0: SymbolColorRenderingMode
        switch word[0] {
        case nil: return view
        case "flat": a0 = .flat
        case "gradient": a0 = .gradient
        default: return view
        }
        return AnyView(view.symbolColorRenderingMode(a0))
    }

    // symbolEffectsRemoved(_ isEnabled: Bool = true)
    private static func symbolEffectsRemoved(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Bool
        switch word[0] {
        case nil: a0 = true
        case let given?: guard let read = flag(given) else { return view }; a0 = read
        }
        return AnyView(view.symbolEffectsRemoved(a0))
    }

    // symbolVariableValueMode(_ mode: SymbolVariableValueMode?)
    private static func symbolVariableValueMode(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 1)
        let a0: SymbolVariableValueMode
        switch word[0] {
        case nil: return view
        case "color": a0 = .color
        case "draw": a0 = .draw
        default: return view
        }
        return AnyView(view.symbolVariableValueMode(a0))
    }

    // symbolVariant(_ variant: SymbolVariants)
    private static func symbolVariant(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: SymbolVariants
        switch word[0] {
        case nil: return view
        case "none": a0 = .none
        case "circle": a0 = .circle
        case "square": a0 = .square
        case "rectangle": a0 = .rectangle
        case "fill": a0 = .fill
        case "slash": a0 = .slash
        default: return view
        }
        return AnyView(view.symbolVariant(a0))
    }

    // tabBarMinimizeBehavior(_ behavior: TabBarMinimizeBehavior)
    private static func tabBarMinimizeBehavior(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 1)
        let a0: TabBarMinimizeBehavior
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "onScrollDown": a0 = .onScrollDown
        case "onScrollUp": a0 = .onScrollUp
        case "never": a0 = .never
        default: return view
        }
        return AnyView(view.tabBarMinimizeBehavior(a0))
    }

    // tabViewSearchActivation(_ activation: TabSearchActivation)
    private static func tabViewSearchActivation(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 1)
        let a0: TabSearchActivation
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "searchTabSelection": a0 = .searchTabSelection
        default: return view
        }
        return AnyView(view.tabViewSearchActivation(a0))
    }

    // tableColumnHeaders(_ visibility: Visibility)
    private static func tableColumnHeaders(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Visibility
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "visible": a0 = .visible
        case "hidden": a0 = .hidden
        default: return view
        }
        return AnyView(view.tableColumnHeaders(a0))
    }

    // tableStyle<S>(_ style: S) where S : TableStyle
    private static func tableStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        switch word[0] {
        case "inset": return AnyView(view.tableStyle(.inset))
        case "automatic": return AnyView(view.tableStyle(.automatic))
        default: return view
        }
    }

    // textEditorStyle(_ style: some TextEditorStyle)
    private static func textEditorStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        switch word[0] {
        case "automatic": return AnyView(view.textEditorStyle(.automatic))
        case "plain": return AnyView(view.textEditorStyle(.plain))
        default: return view
        }
    }

    // textFieldStyle<S>(_ style: S) where S : TextFieldStyle
    private static func textFieldStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        switch word[0] {
        case "automatic": return AnyView(view.textFieldStyle(.automatic))
        case "bordered": if #available(iOS 27.0, *) { return AnyView(view.textFieldStyle(.bordered)) } else { return view }
        case "plain": return AnyView(view.textFieldStyle(.plain))
        default: return view
        }
    }

    // textInputBorderShape(_ shape: TextInputBorderShape)
    private static func textInputBorderShape(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 27.0, *) else { return view }
        let word = words(value, 1)
        let a0: TextInputBorderShape
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "capsule": a0 = .capsule
        case "roundedRectangle": a0 = .roundedRectangle
        default: return view
        }
        return AnyView(view.textInputBorderShape(a0))
    }

    // textInputFormattingControlVisibility(_ visibility: Visibility, for placement: TextInputFormattingControlPlacement.Set)
    private static func textInputFormattingControlVisibility(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 2)
        let a0: Visibility
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "visible": a0 = .visible
        case "hidden": a0 = .hidden
        default: return view
        }
        let a1: TextInputFormattingControlPlacement.Set
        switch word[1] {
        case nil: return view
        case "contextMenu": a1 = .contextMenu
        case "inputAssistant": a1 = .inputAssistant
        case "all": a1 = .all
        default: return view
        }
        return AnyView(view.textInputFormattingControlVisibility(a0, for: a1))
    }

    // textScale(_ scale: Text.Scale, isEnabled: Bool = true)
    private static func textScale(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: Text.Scale
        switch word[0] {
        case nil: return view
        case "secondary": a0 = .secondary
        default: return view
        }
        let a1: Bool
        switch word[1] {
        case nil: a1 = true
        case let given?: guard let read = flag(given) else { return view }; a1 = read
        }
        return AnyView(view.textScale(a0, isEnabled: a1))
    }

    // textSelectionAffinity(_ affinity: TextSelectionAffinity)
    private static func textSelectionAffinity(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 18.0, *) else { return view }
        let word = words(value, 1)
        let a0: TextSelectionAffinity
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "upstream": a0 = .upstream
        case "downstream": a0 = .downstream
        default: return view
        }
        return AnyView(view.textSelectionAffinity(a0))
    }

    // toggleStyle<S>(_ style: S) where S : ToggleStyle
    private static func toggleStyle(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        switch word[0] {
        case "button": return AnyView(view.toggleStyle(.button))
        case "automatic": return AnyView(view.toggleStyle(.automatic))
        case "switch": return AnyView(view.toggleStyle(.`switch`))
        default: return view
        }
    }

    // toolbarBackground<S>(_ style: S, for bars: ToolbarPlacement...) where S : ShapeStyle
    private static func toolbarBackground(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: Color
        switch word[0] {
        case nil: return view
        case let given?: guard let read = Modified.color(given, theme: theme) else { return view }; a0 = read
        }
        let a1: ToolbarPlacement
        switch word[1] {
        case nil: return view
        case "automatic": a1 = .automatic
        case "bottomBar": a1 = .bottomBar
        case "navigationBar": a1 = .navigationBar
        case "tabBar": a1 = .tabBar
        case "statusBar": if #available(iOS 27.0, *) { a1 = .statusBar } else { return view }
        default: return view
        }
        return AnyView(view.toolbarBackground(a0, for: a1))
    }

    // toolbarBackgroundVisibility(_ visibility: Visibility, for bars: ToolbarPlacement...)
    private static func toolbarBackgroundVisibility(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 18.0, *) else { return view }
        let word = words(value, 2)
        let a0: Visibility
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "visible": a0 = .visible
        case "hidden": a0 = .hidden
        default: return view
        }
        let a1: ToolbarPlacement
        switch word[1] {
        case nil: return view
        case "automatic": a1 = .automatic
        case "bottomBar": a1 = .bottomBar
        case "navigationBar": a1 = .navigationBar
        case "tabBar": a1 = .tabBar
        case "statusBar": if #available(iOS 27.0, *) { a1 = .statusBar } else { return view }
        default: return view
        }
        return AnyView(view.toolbarBackgroundVisibility(a0, for: a1))
    }

    // toolbarColorScheme(_ colorScheme: ColorScheme?, for bars: ToolbarPlacement...)
    private static func toolbarColorScheme(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: ColorScheme
        switch word[0] {
        case nil: return view
        case "light": a0 = .light
        case "dark": a0 = .dark
        default: return view
        }
        let a1: ToolbarPlacement
        switch word[1] {
        case nil: return view
        case "automatic": a1 = .automatic
        case "bottomBar": a1 = .bottomBar
        case "navigationBar": a1 = .navigationBar
        case "tabBar": a1 = .tabBar
        case "statusBar": if #available(iOS 27.0, *) { a1 = .statusBar } else { return view }
        default: return view
        }
        return AnyView(view.toolbarColorScheme(a0, for: a1))
    }

    // toolbarMinimizationBehavior(_ behavior: ToolbarMinimizationBehavior, for bars: ToolbarPlacement...)
    private static func toolbarMinimizationBehavior(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 27.0, *) else { return view }
        let word = words(value, 2)
        let a0: ToolbarMinimizationBehavior
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "onScrollDown": a0 = .onScrollDown
        case "onScrollUp": a0 = .onScrollUp
        case "never": a0 = .never
        default: return view
        }
        let a1: ToolbarPlacement
        switch word[1] {
        case nil: return view
        case "automatic": a1 = .automatic
        case "bottomBar": a1 = .bottomBar
        case "navigationBar": a1 = .navigationBar
        case "tabBar": a1 = .tabBar
        case "statusBar": a1 = .statusBar
        default: return view
        }
        return AnyView(view.toolbarMinimizationBehavior(a0, for: a1))
    }

    // toolbarMinimizationRestoration(_ restoration: ToolbarMinimizationRestoration, for bars: ToolbarPlacement...)
    private static func toolbarMinimizationRestoration(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 27.0, *) else { return view }
        let word = words(value, 2)
        let a0: ToolbarMinimizationRestoration
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "atScrollEdge": a0 = .atScrollEdge
        default: return view
        }
        let a1: ToolbarPlacement
        switch word[1] {
        case nil: return view
        case "automatic": a1 = .automatic
        case "bottomBar": a1 = .bottomBar
        case "navigationBar": a1 = .navigationBar
        case "tabBar": a1 = .tabBar
        case "statusBar": a1 = .statusBar
        default: return view
        }
        return AnyView(view.toolbarMinimizationRestoration(a0, for: a1))
    }

    // toolbarMinimizationSafeAreaAdjustment(_ adjustment: ToolbarMinimizationSafeAreaAdjustment, for bars: ToolbarPlacement...)
    private static func toolbarMinimizationSafeAreaAdjustment(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 27.0, *) else { return view }
        let word = words(value, 2)
        let a0: ToolbarMinimizationSafeAreaAdjustment
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "enabled": a0 = .enabled
        case "disabled": a0 = .disabled
        default: return view
        }
        let a1: ToolbarPlacement
        switch word[1] {
        case nil: return view
        case "automatic": a1 = .automatic
        case "bottomBar": a1 = .bottomBar
        case "navigationBar": a1 = .navigationBar
        case "tabBar": a1 = .tabBar
        case "statusBar": a1 = .statusBar
        default: return view
        }
        return AnyView(view.toolbarMinimizationSafeAreaAdjustment(a0, for: a1))
    }

    // toolbarRole(_ role: ToolbarRole)
    private static func toolbarRole(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: ToolbarRole
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "navigationStack": a0 = .navigationStack
        case "browser": a0 = .browser
        case "editor": a0 = .editor
        default: return view
        }
        return AnyView(view.toolbarRole(a0))
    }

    // toolbarTitleAlignment(_ alignment: ToolbarTitleAlignment)
    private static func toolbarTitleAlignment(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 27.2, *) else { return view }
        let word = words(value, 1)
        let a0: ToolbarTitleAlignment
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "leading": a0 = .leading
        case "center": a0 = .center
        default: return view
        }
        return AnyView(view.toolbarTitleAlignment(a0))
    }

    // toolbarTitleDisplayMode(_ mode: ToolbarTitleDisplayMode)
    private static func toolbarTitleDisplayMode(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: ToolbarTitleDisplayMode
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "large": a0 = .large
        case "inlineLarge": a0 = .inlineLarge
        case "inline": a0 = .inline
        default: return view
        }
        return AnyView(view.toolbarTitleDisplayMode(a0))
    }

    // toolbarVerticalBehavior(_ behavior: ToolbarVerticalBehavior)
    private static func toolbarVerticalBehavior(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 27.1, *) else { return view }
        let word = words(value, 1)
        let a0: ToolbarVerticalBehavior
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "disabled": a0 = .disabled
        default: return view
        }
        return AnyView(view.toolbarVerticalBehavior(a0))
    }

    // toolbarVerticalCompressionBehavior(_ behavior: ToolbarVerticalCompressionBehavior)
    private static func toolbarVerticalCompressionBehavior(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 27.1, *) else { return view }
        let word = words(value, 1)
        let a0: ToolbarVerticalCompressionBehavior
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "prefersToolbarItems": a0 = .prefersToolbarItems
        case "prefersTabBar": a0 = .prefersTabBar
        default: return view
        }
        return AnyView(view.toolbarVerticalCompressionBehavior(a0))
    }

    // toolbarVisibility(_ visibility: Visibility, for bars: ToolbarPlacement...)
    private static func toolbarVisibility(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 18.0, *) else { return view }
        let word = words(value, 2)
        let a0: Visibility
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "visible": a0 = .visible
        case "hidden": a0 = .hidden
        default: return view
        }
        let a1: ToolbarPlacement
        switch word[1] {
        case nil: return view
        case "automatic": a1 = .automatic
        case "bottomBar": a1 = .bottomBar
        case "navigationBar": a1 = .navigationBar
        case "tabBar": a1 = .tabBar
        case "statusBar": if #available(iOS 27.0, *) { a1 = .statusBar } else { return view }
        default: return view
        }
        return AnyView(view.toolbarVisibility(a0, for: a1))
    }

    // typeSelectEquivalent(_ text: Text?)
    private static func typeSelectEquivalent(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 1)
        let a0: Text
        switch word[0] {
        case nil: return view
        case let given?: a0 = Text(verbatim: given)
        }
        return AnyView(view.typeSelectEquivalent(a0))
    }

    // typesettingLanguage(_ language: TypesettingLanguage, isEnabled: Bool = true)
    private static func typesettingLanguage(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        let word = words(value, 2)
        let a0: TypesettingLanguage
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        default: return view
        }
        let a1: Bool
        switch word[1] {
        case nil: a1 = true
        case let given?: guard let read = flag(given) else { return view }; a1 = read
        }
        return AnyView(view.typesettingLanguage(a0, isEnabled: a1))
    }

    // unredacted()
    private static func unredacted(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        return AnyView(view.unredacted())
    }

    // windowToolbarFullScreenVisibility(_ visibility: WindowToolbarFullScreenVisibility)
    private static func windowToolbarFullScreenVisibility(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 18.0, *) else { return view }
        let word = words(value, 1)
        let a0: WindowToolbarFullScreenVisibility
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        default: return view
        }
        return AnyView(view.windowToolbarFullScreenVisibility(a0))
    }

    // writingDirection(strategy: Text.WritingDirectionStrategy)
    private static func writingDirection(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 26.0, *) else { return view }
        let word = words(value, 1)
        let a0: Text.WritingDirectionStrategy
        switch word[0] {
        case nil: return view
        case "layoutBased": a0 = .layoutBased
        case "contentBased": a0 = .contentBased
        default: return view
        }
        return AnyView(view.writingDirection(strategy: a0))
    }

    // writingToolsAffordanceVisibility(_ visibility: Visibility)
    private static func writingToolsAffordanceVisibility(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 18.4, *) else { return view }
        let word = words(value, 1)
        let a0: Visibility
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "visible": a0 = .visible
        case "hidden": a0 = .hidden
        default: return view
        }
        return AnyView(view.writingToolsAffordanceVisibility(a0))
    }

    // writingToolsBehavior(_ behavior: WritingToolsBehavior)
    private static func writingToolsBehavior(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {
        guard #available(iOS 18.0, *) else { return view }
        let word = words(value, 1)
        let a0: WritingToolsBehavior
        switch word[0] {
        case nil: return view
        case "automatic": a0 = .automatic
        case "complete": a0 = .complete
        case "limited": a0 = .limited
        case "disabled": a0 = .disabled
        default: return view
        }
        return AnyView(view.writingToolsBehavior(a0))
    }
    #endif
}
