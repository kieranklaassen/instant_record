# Written by `bundle exec rake native:generate` from the iOS 27.2 SDK. Do not edit it.
#
# Each style's values in order: the kind, the words of a choice, and
# whether it may be left to Swift's default. The first line of each is
# the modifier it is.
module InstantRecord
  module Native
    module Vocabulary
      GENERATED = {
        # accessibilityActivationPoint(_:isEnabled:)
        "accessibility-activation-point" => [[:words, "zero center leading trailing top bottom topLeading topTrailing bottomLeading bottomTrailing", false], [:flag, "", false]],
        # accessibilityDirectTouch(_:options:)
        "accessibility-direct-touch" => [[:flag, "", true], [:words, "silentOnTouch requiresActivation", true]],
        # accessibilityDragPoint(_:description:)
        "accessibility-drag-point" => [[:words, "zero center leading trailing top bottom topLeading topTrailing bottomLeading bottomTrailing", false], [:text, "", false]],
        # accessibilityDropPoint(_:description:)
        "accessibility-drop-point" => [[:words, "zero center leading trailing top bottom topLeading topTrailing bottomLeading bottomTrailing", false], [:text, "", false]],
        # accessibilityHeading(_:)
        "accessibility-heading" => [[:words, "unspecified h1 h2 h3 h4 h5 h6", false]],
        # accessibilityIgnoresInvertColors(_:)
        "accessibility-ignores-invert-colors" => [[:flag, "", true]],
        # accessibilityRemoveTraits(_:)
        "accessibility-remove-traits" => [[:words, "isButton isHeader isSelected isLink isSearchField isImage playsSound isKeyboardKey isStaticText isSummaryElement updatesFrequently startsMediaSession allowsDirectInteraction causesPageTurn isModal isToggle isTabBar", false]],
        # accessibilityRespondsToUserInteraction(_:isEnabled:)
        "accessibility-responds-to-user-interaction" => [[:flag, "", false], [:flag, "", false]],
        # accessibilityScrollStatus(_:)
        "accessibility-scroll-status" => [[:text, "", false]],
        # accessibilityShowsLargeContentViewer()
        "accessibility-shows-large-content-viewer" => [],
        # accessibilitySortPriority(_:)
        "accessibility-sort-priority" => [[:number, "", false]],
        # accessibilityTextContentType(_:)
        "accessibility-text-content-type" => [[:words, "plain console fileSystem messaging narrative sourceCode spreadsheet wordProcessing", false]],
        # allowedDynamicRange(_:)
        "allowed-dynamic-range" => [[:words, "standard constrainedHigh high", false]],
        # allowsTightening(_:)
        "allows-tightening" => [[:flag, "", true]],
        # allowsWindowActivationEvents(_:)
        "allows-window-activation-events" => [[:flag, "", true]],
        # arrangementViewStyle(_:)
        "arrangement-view-style" => [[:words, "split overlay automatic", false]],
        # assistiveAccessNavigationIcon(systemImage:)
        "assistive-access-navigation-icon" => [[:text, "", false]],
        # backgroundExtensionEffect(isEnabled:)
        "background-extension-effect" => [[:flag, "", true]],
        # backgroundStyle(_:)
        "background-style" => [[:color, "", false]],
        # badgeProminence(_:)
        "badge-prominence" => [[:words, "decreased standard increased", false]],
        # baselineOffset(_:)
        "baseline-offset" => [[:number, "", false]],
        # buttonBorderShape(_:)
        "button-border-shape" => [[:words, "automatic capsule roundedRectangle circle", false]],
        # buttonRepeatBehavior(_:)
        "button-repeat-behavior" => [[:words, "automatic enabled disabled", false]],
        # buttonSizing(_:)
        "button-sizing" => [[:words, "automatic flexible fitted", false]],
        # colorMultiply(_:)
        "color-multiply" => [[:color, "", false]],
        # compositingGroup()
        "compositing-group" => [],
        # containerBackground(_:for:)
        "container-background" => [[:color, "", false], [:words, "navigation navigationSplitView", false]],
        # containerCornerOffset(_:sizeToFit:)
        "container-corner-offset" => [[:words, "top leading bottom trailing all horizontal vertical", false], [:flag, "", true]],
        # controlGroupStyle(_:)
        "control-group-style" => [[:words, "palette automatic navigation menu compactMenu", false]],
        # datePickerStyle(_:)
        "date-picker-style" => [[:words, "wheel automatic graphical compact", false]],
        # defaultAdaptableTabBarPlacement(_:)
        "default-adaptable-tab-bar-placement" => [[:words, "automatic tabBar sidebar", true]],
        # defaultHoverEffect(_:)
        "default-hover-effect" => [[:words, "automatic highlight lift", false]],
        # defaultTabBarPlacement(_:)
        "default-tab-bar-placement" => [[:words, "automatic tabBar sidebar", false]],
        # defersSystemGestures(on:)
        "defers-system-gestures" => [[:words, "top leading bottom trailing all horizontal vertical", false]],
        # deleteDisabled(_:)
        "delete-disabled" => [[:flag, "", true]],
        # disclosureGroupStyle(_:)
        "disclosure-group-style" => [[:words, "automatic", false]],
        # drawingGroup(opaque:colorMode:)
        "drawing-group" => [[:flag, "", true], [:words, "nonLinear linear extendedLinear", true]],
        # fileDialogBrowserOptions(_:)
        "file-dialog-browser-options" => [[:words, "enumeratePackages includeHiddenFiles displayFileExtensions", false]],
        # fileDialogConfirmationLabel(_:)
        "file-dialog-confirmation-label" => [[:text, "", false]],
        # fileDialogCustomizationID(_:)
        "file-dialog-customization-id" => [[:text, "", false]],
        # fileDialogImportsUnresolvedAliases(_:)
        "file-dialog-imports-unresolved-aliases" => [[:flag, "", true]],
        # fileDialogMessage(_:)
        "file-dialog-message" => [[:text, "", false]],
        # fileExporterFilenameLabel(_:)
        "file-exporter-filename-label" => [[:text, "", false]],
        # findDisabled(_:)
        "find-disabled" => [[:flag, "", true]],
        # flipsForRightToLeftLayoutDirection(_:)
        "flips-for-right-to-left-layout-direction" => [[:flag, "", true]],
        # focusEffectDisabled(_:)
        "focus-effect-disabled" => [[:flag, "", true]],
        # focusable(_:interactions:)
        "focusable" => [[:flag, "", true], [:words, "activate edit automatic", false]],
        # formStyle(_:)
        "form-style" => [[:words, "columns grouped automatic", false]],
        # gaugeStyle(_:)
        "gauge-style" => [[:words, "accessoryCircularCapacity linearCapacity accessoryLinear accessoryLinearCapacity automatic accessoryCircular", false]],
        # glassEffectTransition(_:)
        "glass-effect-transition" => [[:words, "matchedGeometry materialize identity", false]],
        # gridCellAnchor(_:)
        "grid-cell-anchor" => [[:words, "zero center leading trailing top bottom topLeading topTrailing bottomLeading bottomTrailing", false]],
        # gridCellColumns(_:)
        "grid-cell-columns" => [[:whole, "", false]],
        # gridCellUnsizedAxes(_:)
        "grid-cell-unsized-axes" => [[:words, "horizontal vertical", false]],
        # gridColumnAlignment(_:)
        "grid-column-alignment" => [[:words, "leading center trailing listRowSeparatorLeading listRowSeparatorTrailing", false]],
        # groupBoxStyle(_:)
        "group-box-style" => [[:words, "automatic", false]],
        # handGestureShortcut(_:isEnabled:)
        "hand-gesture-shortcut" => [[:words, "primaryAction", false], [:flag, "", true]],
        # headerProminence(_:)
        "header-prominence" => [[:words, "standard increased", false]],
        # hoverEffect(_:isEnabled:)
        "hover-effect" => [[:words, "automatic highlight lift", true], [:flag, "", true]],
        # hoverEffectDisabled(_:)
        "hover-effect-disabled" => [[:flag, "", true]],
        # imageScale(_:)
        "image-scale" => [[:words, "small medium large", false]],
        # indexViewStyle(_:)
        "index-view-style" => [[:words, "page", false]],
        # inspectorColumnWidth(min:ideal:max:)
        "inspector-column-width" => [[:number, "", true], [:number, "", false], [:number, "", true]],
        # interactiveDismissDisabled(_:)
        "interactive-dismiss-disabled" => [[:flag, "", true]],
        # invalidatableContent(_:)
        "invalidatable-content" => [[:flag, "", true]],
        # kerning(_:)
        "kerning" => [[:number, "", false]],
        # labelIconToTitleSpacing(_:)
        "label-icon-to-title-spacing" => [[:number, "", false]],
        # labelReservedIconWidth(_:)
        "label-reserved-icon-width" => [[:number, "", false]],
        # labelStyle(_:)
        "label-style" => [[:words, "automatic iconOnly titleAndIcon titleOnly", false]],
        # labeledContentStyle(_:)
        "labeled-content-style" => [[:words, "automatic", false]],
        # labelsVisibility(_:)
        "labels-visibility" => [[:words, "automatic visible hidden", false]],
        # layoutDirectionBehavior(_:)
        "layout-direction-behavior" => [[:words, "fixed mirrors", false]],
        # listItemTint(_:)
        "list-item-tint" => [[:color, "", false]],
        # listRowSeparatorTint(_:edges:)
        "list-row-separator-tint" => [[:color, "", false], [:words, "top bottom all", true]],
        # listRowSpacing(_:)
        "list-row-spacing" => [[:number, "", false]],
        # listSectionIndexVisibility(_:)
        "list-section-index-visibility" => [[:words, "automatic visible hidden", false]],
        # listSectionMargins(_:_:)
        "list-section-margins" => [[:words, "top leading bottom trailing all horizontal vertical", true], [:number, "", false]],
        # listSectionSeparator(_:edges:)
        "list-section-separator" => [[:words, "automatic visible hidden", false], [:words, "top bottom all", true]],
        # listSectionSeparatorTint(_:edges:)
        "list-section-separator-tint" => [[:color, "", false], [:words, "top bottom all", true]],
        # listSectionSpacing(_:)
        "list-section-spacing" => [[:number, "", false]],
        # luminanceToAlpha()
        "luminance-to-alpha" => [],
        # materialActiveAppearance(_:)
        "material-active-appearance" => [[:words, "automatic active matchWindow", false]],
        # menuActionDismissBehavior(_:)
        "menu-action-dismiss-behavior" => [[:words, "automatic enabled disabled", false]],
        # menuIndicator(_:)
        "menu-indicator" => [[:words, "automatic visible hidden", false]],
        # menuOrder(_:)
        "menu-order" => [[:words, "automatic priority fixed", false]],
        # menuStyle(_:)
        "menu-style" => [[:words, "button automatic", false]],
        # moveDisabled(_:)
        "move-disabled" => [[:flag, "", true]],
        # navigationBarBackButtonHidden(_:)
        "navigation-bar-back-button-hidden" => [[:flag, "", true]],
        # navigationBarTitleDisplayMode(_:)
        "navigation-bar-title-display-mode" => [[:words, "automatic inline large", false]],
        # navigationLinkIndicatorVisibility(_:)
        "navigation-link-indicator-visibility" => [[:words, "automatic visible hidden", false]],
        # navigationSplitViewColumnWidth(min:ideal:max:)
        "navigation-split-view-column-width" => [[:number, "", true], [:number, "", false], [:number, "", true]],
        # navigationSplitViewStyle(_:)
        "navigation-split-view-style" => [[:words, "balanced prominentDetail automatic", false]],
        # onOpenURL(prefersInApp:)
        "on-open-url" => [[:flag, "", true]],
        # overlayArrangementEdge(_:)
        "overlay-arrangement-edge" => [[:words, "top bottom", false]],
        # paletteSelectionEffect(_:)
        "palette-selection-effect" => [[:words, "automatic custom", false]],
        # persistentSystemOverlays(_:)
        "persistent-system-overlays" => [[:words, "automatic visible hidden", false]],
        # position(x:y:)
        "position" => [[:number, "", true], [:number, "", true]],
        # preferredColorScheme(_:)
        "preferred-color-scheme" => [[:words, "light dark", false]],
        # presentationBackground(_:)
        "presentation-background" => [[:color, "", false]],
        # presentationBackgroundInteraction(_:)
        "presentation-background-interaction" => [[:words, "automatic enabled disabled", false]],
        # presentationContentInteraction(_:)
        "presentation-content-interaction" => [[:words, "automatic resizes scrolls", false]],
        # presentationCornerRadius(_:)
        "presentation-corner-radius" => [[:number, "", false]],
        # presentationDragIndicator(_:)
        "presentation-drag-indicator" => [[:words, "automatic visible hidden", false]],
        # presentationPlacement(_:)
        "presentation-placement" => [[:words, "automatic leading center trailing", false]],
        # presentationSizing(_:)
        "presentation-sizing" => [[:words, "form page fitted automatic", false]],
        # progressViewStyle(_:)
        "progress-view-style" => [[:words, "linear circular automatic", false]],
        # replaceDisabled(_:)
        "replace-disabled" => [[:flag, "", true]],
        # safeAreaPadding(_:_:)
        "safe-area-padding" => [[:words, "top leading bottom trailing all horizontal vertical", true], [:number, "", true]],
        # scenePadding(_:edges:)
        "scene-padding" => [[:words, "minimum", false], [:words, "top leading bottom trailing all horizontal vertical", true]],
        # scrollBounceBehavior(_:axes:)
        "scroll-bounce-behavior" => [[:words, "automatic always basedOnSize", false], [:words, "horizontal vertical", true]],
        # scrollClipDisabled(_:)
        "scroll-clip-disabled" => [[:flag, "", true]],
        # scrollContentBackground(_:)
        "scroll-content-background" => [[:words, "automatic visible hidden", false]],
        # scrollDisabled(_:)
        "scroll-disabled" => [[:flag, "", true]],
        # scrollEdgeEffectHidden(_:for:)
        "scroll-edge-effect-hidden" => [[:flag, "", true], [:words, "top leading bottom trailing all horizontal vertical", true]],
        # scrollEdgeEffectStyle(_:for:)
        "scroll-edge-effect-style" => [[:words, "automatic hard soft", false], [:words, "top leading bottom trailing all horizontal vertical", false]],
        # scrollIndicatorsFlash(onAppear:)
        "scroll-indicators-flash" => [[:flag, "", true]],
        # searchCompletion(_:)
        "search-completion" => [[:text, "", false]],
        # searchDictationBehavior(_:)
        "search-dictation-behavior" => [[:words, "automatic", false]],
        # searchPresentationToolbarBehavior(_:)
        "search-presentation-toolbar-behavior" => [[:words, "automatic avoidHidingContent", false]],
        # searchSuggestions(_:for:)
        "search-suggestions" => [[:words, "automatic visible hidden", false], [:words, "menu content", false]],
        # searchToolbarBehavior(_:)
        "search-toolbar-behavior" => [[:words, "automatic minimize", false]],
        # sectionIndexLabel(_:)
        "section-index-label" => [[:text, "", false]],
        # selectionDisabled(_:)
        "selection-disabled" => [[:flag, "", true]],
        # sliderThumbVisibility(_:)
        "slider-thumb-visibility" => [[:words, "automatic visible hidden", false]],
        # speechAdjustedPitch(_:)
        "speech-adjusted-pitch" => [[:number, "", false]],
        # speechAlwaysIncludesPunctuation(_:)
        "speech-always-includes-punctuation" => [[:flag, "", true]],
        # speechAnnouncementsQueued(_:)
        "speech-announcements-queued" => [[:flag, "", true]],
        # speechSpellsOutCharacters(_:)
        "speech-spells-out-characters" => [[:flag, "", true]],
        # splitArrangementFixedLayoutSize(horizontal:vertical:)
        "split-arrangement-fixed-layout-size" => [[:flag, "", true], [:flag, "", true]],
        # splitArrangementLayoutRatio(minHorizontal:idealHorizontal:maxHorizontal:minVertical:idealVertical:maxVertical:)
        "split-arrangement-layout-ratio" => [[:number, "", true], [:number, "", true], [:number, "", true], [:number, "", true], [:number, "", true], [:number, "", true]],
        # splitArrangementLayoutSize(minWidth:idealWidth:maxWidth:minHeight:idealHeight:maxHeight:)
        "split-arrangement-layout-size" => [[:number, "", true], [:number, "", true], [:number, "", true], [:number, "", true], [:number, "", true], [:number, "", true]],
        # springLoadingBehavior(_:)
        "spring-loading-behavior" => [[:words, "automatic enabled disabled", false]],
        # submitScope(_:)
        "submit-scope" => [[:flag, "", true]],
        # swipeActionsContainer()
        "swipe-actions-container" => [],
        # symbolColorRenderingMode(_:)
        "symbol-color-rendering-mode" => [[:words, "flat gradient", false]],
        # symbolEffectsRemoved(_:)
        "symbol-effects-removed" => [[:flag, "", true]],
        # symbolVariableValueMode(_:)
        "symbol-variable-value-mode" => [[:words, "color draw", false]],
        # symbolVariant(_:)
        "symbol-variant" => [[:words, "none circle square rectangle fill slash", false]],
        # tabBarMinimizeBehavior(_:)
        "tab-bar-minimize-behavior" => [[:words, "automatic onScrollDown onScrollUp never", false]],
        # tabViewSearchActivation(_:)
        "tab-view-search-activation" => [[:words, "automatic searchTabSelection", false]],
        # tableColumnHeaders(_:)
        "table-column-headers" => [[:words, "automatic visible hidden", false]],
        # tableStyle(_:)
        "table-style" => [[:words, "inset automatic", false]],
        # textEditorStyle(_:)
        "text-editor-style" => [[:words, "automatic plain", false]],
        # textFieldStyle(_:)
        "text-field-style" => [[:words, "automatic bordered plain", false]],
        # textInputBorderShape(_:)
        "text-input-border-shape" => [[:words, "automatic capsule roundedRectangle", false]],
        # textInputFormattingControlVisibility(_:for:)
        "text-input-formatting-control-visibility" => [[:words, "automatic visible hidden", false], [:words, "contextMenu inputAssistant all", false]],
        # textScale(_:isEnabled:)
        "text-scale" => [[:words, "secondary", false], [:flag, "", true]],
        # textSelectionAffinity(_:)
        "text-selection-affinity" => [[:words, "automatic upstream downstream", false]],
        # toggleStyle(_:)
        "toggle-style" => [[:words, "button automatic switch", false]],
        # toolbarBackground(_:for:)
        "toolbar-background" => [[:color, "", false], [:words, "automatic bottomBar navigationBar tabBar statusBar", false]],
        # toolbarBackgroundVisibility(_:for:)
        "toolbar-background-visibility" => [[:words, "automatic visible hidden", false], [:words, "automatic bottomBar navigationBar tabBar statusBar", false]],
        # toolbarColorScheme(_:for:)
        "toolbar-color-scheme" => [[:words, "light dark", false], [:words, "automatic bottomBar navigationBar tabBar statusBar", false]],
        # toolbarMinimizationBehavior(_:for:)
        "toolbar-minimization-behavior" => [[:words, "automatic onScrollDown onScrollUp never", false], [:words, "automatic bottomBar navigationBar tabBar statusBar", false]],
        # toolbarMinimizationRestoration(_:for:)
        "toolbar-minimization-restoration" => [[:words, "automatic atScrollEdge", false], [:words, "automatic bottomBar navigationBar tabBar statusBar", false]],
        # toolbarMinimizationSafeAreaAdjustment(_:for:)
        "toolbar-minimization-safe-area-adjustment" => [[:words, "automatic enabled disabled", false], [:words, "automatic bottomBar navigationBar tabBar statusBar", false]],
        # toolbarRole(_:)
        "toolbar-role" => [[:words, "automatic navigationStack browser editor", false]],
        # toolbarTitleAlignment(_:)
        "toolbar-title-alignment" => [[:words, "automatic leading center", false]],
        # toolbarTitleDisplayMode(_:)
        "toolbar-title-display-mode" => [[:words, "automatic large inlineLarge inline", false]],
        # toolbarVerticalBehavior(_:)
        "toolbar-vertical-behavior" => [[:words, "automatic disabled", false]],
        # toolbarVerticalCompressionBehavior(_:)
        "toolbar-vertical-compression-behavior" => [[:words, "automatic prefersToolbarItems prefersTabBar", false]],
        # toolbarVisibility(_:for:)
        "toolbar-visibility" => [[:words, "automatic visible hidden", false], [:words, "automatic bottomBar navigationBar tabBar statusBar", false]],
        # typeSelectEquivalent(_:)
        "type-select-equivalent" => [[:text, "", false]],
        # typesettingLanguage(_:isEnabled:)
        "typesetting-language" => [[:words, "automatic", false], [:flag, "", true]],
        # unredacted()
        "unredacted" => [],
        # windowToolbarFullScreenVisibility(_:)
        "window-toolbar-full-screen-visibility" => [[:words, "automatic", false]],
        # writingDirection(strategy:)
        "writing-direction" => [[:words, "layoutBased contentBased", false]],
        # writingToolsAffordanceVisibility(_:)
        "writing-tools-affordance-visibility" => [[:words, "automatic visible hidden", false]],
        # writingToolsBehavior(_:)
        "writing-tools-behavior" => [[:words, "automatic complete limited disabled", false]]
      }.freeze
    end
  end
end
