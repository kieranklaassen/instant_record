# What of iOS 27.2 is covered

Written by `bundle exec rake native:audit` from `native/ios/coverage.yml`. Change that file and not this one. [The audit](audit.md) has the patterns and the reasons.

Deprecated names are left out. A modifier is listed once, however many forms it has, and one that is covered may not be so in every form.

| | Views | Modifiers | Frameworks | |
|---|---:|---:|---:|---|
| covered | 71 | 364 | 15 | from Ruby or a page now |
| view | 7 | 18 | 31 | write it in SwiftUI and register the view |
| add | 0 | 0 | 97 | a few lines with `capabilities.add` |
| target | 0 | 0 | 32 | needs an extension target of its own |
| entitlement | 0 | 0 | 50 | the app must carry an entitlement, and some Apple grants only when asked |
| internal | 73 | 26 | 77 | plumbing, nothing to reach |
| wont | 2 | 4 | 12 | left out, for the reason given |
| all | 153 | 412 | 314 | |

A bare name is a method of a [Ruby screen](ruby-screens.md). `styled` names go to `.styled(name, value)` on any element, `gesture` names are called on one, `capability` is [the device's](capabilities.md), and `page` is a helper of a [Rails page](rails-pages.md).

## Views

### Views: covered

| | By |
|---|---|
| `AngularGradient` | `gradient` |
| `ArrangementView` | `two_panes` |
| `AsyncImage` | `picture`, `avatar_image` |
| `Button` | `button` |
| `Canvas` | `canvas` |
| `Capsule` | `shape_view`, `styled clip` |
| `Circle` | `shape_view`, `styled clip` |
| `Color` | `styled color`, `styled background` |
| `ColorPicker` | `color_picker` |
| `ConcentricRectangle` | `shape_view` |
| `ContainerRelativeShape` | `shape_view` |
| `ContentUnavailableView` | `empty_state` |
| `ControlGroup` | `control_group` |
| `DatePicker` | `date_picker` |
| `DisclosureGroup` | `disclosure` |
| `Divider` | `divider` |
| `EditButton` | `edit_button` |
| `Ellipse` | `shape_view` |
| `EllipticalGradient` | `gradient` |
| `Form` | `settings_form` |
| `Gauge` | `gauge` |
| `GlassEffectContainer` | `glass_group` |
| `Grid` | `data_table` |
| `GridRow` | `table_line` |
| `GroupBox` | `group_box` |
| `HStack` | `stack` |
| `Image` | `image` |
| `KeyframeAnimator` | `keyframe_animator` |
| `Label` | `labeled` |
| `LabeledContent` | `labeled_value` |
| `LazyHGrid` | `grid` |
| `LazyHStack` | `scroll` |
| `LazyVGrid` | `grid` |
| `LazyVStack` | `scroll` |
| `LinearGradient` | `gradient`, `styled gradient` |
| `Link` | `web_link` |
| `List` | `list` |
| `Menu` | `button`, `item` |
| `MeshGradient` | `mesh_gradient` |
| `MultiDatePicker` | `days_picker` |
| `NavigationLink` | `row` |
| `NavigationSplitView` | `split_navigation` |
| `NavigationStack` | `navigation` |
| `OutlineGroup` | `outline` |
| `PasteButton` | `paste_button` |
| `Path` | `path_shape` |
| `PhaseAnimator` | `phase_animator` |
| `Picker` | `picker` |
| `ProgressView` | `progress` |
| `RadialGradient` | `gradient` |
| `Rectangle` | `shape_view` |
| `RenameButton` | `rename_button` |
| `RoundedRectangle` | `shape_view`, `styled mask`, `styled border` |
| `ScrollView` | `scroll` |
| `ScrollViewReader` | `scroll` |
| `Section` | `section` |
| `SecureField` | `secure_field` |
| `ShareLink` | `share_link` |
| `Slider` | `slider` |
| `Spacer` | `spacer` |
| `Stepper` | `stepper` |
| `TabView` | `pages`, `tab_view` |
| `Text` | `text` |
| `TextEditor` | `text_editor` |
| `TextField` | `field` |
| `TimelineView` | `clock_text` |
| `Toggle` | `toggle` |
| `UnevenRoundedRectangle` | `styled corner` |
| `ViewThatFits` | `first_that_fits` |
| `VStack` | `stack` |
| `ZStack` | `layers` |

### Views: view

| | Why |
|---|---|
| `Table` | data_table draws a Grid, which does not sort or select |

`GeometryReader`, `InsettableShape`, `RoundedRectangularShape`, `Shape`, `UIViewControllerRepresentable`, `UIViewRepresentable`

### Views: internal

`AnyShape`, `AnyView`, `ArrangementViewStyleConfiguration.Primary`, `ArrangementViewStyleConfiguration.Secondary`, `AutomaticTextEditorStyle.Body`, `ButtonBorderShape`, `ButtonStyleConfiguration.Label`, `ControlGroupStyleConfiguration.Content`, `ControlGroupStyleConfiguration.Label`, `DatePickerStyleConfiguration.Label`, `DebugReplaceableView`, `DefaultButtonLabel`, `DefaultDateProgressLabel`, `DefaultDocumentGroupLaunchActions`, `DefaultGlassEffectShape`, `DefaultNewDocumentButtonLabel`, `DefaultShareLinkLabel`, `DefaultTabLabel`, `DisclosureGroupStyleConfiguration.Content`, `DisclosureGroupStyleConfiguration.Label`, `DynamicViewContent`, `EditableCollectionContent`, `EmptyView`, `EquatableView`, `FillShapeView`, `ForEach`, `FormStyleConfiguration.Content`, `GaugeStyleConfiguration.CurrentValueLabel`, `GaugeStyleConfiguration.Label`, `GaugeStyleConfiguration.MarkedValueLabel`, `GaugeStyleConfiguration.MaximumValueLabel`, `GaugeStyleConfiguration.MinimumValueLabel`, `Group`, `GroupBoxStyleConfiguration.Content`, `GroupBoxStyleConfiguration.Label`, `GroupElementsOfContent`, `GroupSectionsOfContent`, `LabeledContentStyleConfiguration.Content`, `LabeledContentStyleConfiguration.Label`, `LabeledControlGroupContent`, `LabeledToolbarItemGroupContent`, `LabelStyleConfiguration.Icon`, `LabelStyleConfiguration.Title`, `MenuStyleConfiguration.Content`, `MenuStyleConfiguration.Label`, `ModifiedContent`, `OffsetShape`, `OutlineSubgroupChildren`, `PlaceholderContentView`, `PresentedWindowContent`, `PreviewModifierContent`, `PrimitiveButtonStyleConfiguration.Label`, `ProgressViewStyleConfiguration.CurrentValueLabel`, `ProgressViewStyleConfiguration.Label`, `RotatedShape`, `ScaledShape`, `SearchUnavailableContent.Actions`, `SearchUnavailableContent.Description`, `SearchUnavailableContent.Label`, `SectionConfiguration.Actions`, `ShapeView`, `StrokeBorderShapeView`, `StrokeShapeView`, `SubscriptionView`, `Subview`, `SubviewsCollection`, `SubviewsCollectionSlice`, `TabContentBuilder.Content`, `TextInputBorderShape`, `ToggleStyleConfiguration.Label`, `TransformedShape`, `TupleContent`, `TupleView`

### Views: wont

| | Why |
|---|---|
| `DocumentLaunchView` | an app here keeps its records in SQLite and is not built on documents |
| `NewDocumentButton` | an app here keeps its records in SQLite and is not built on documents |

## Modifiers

### Modifiers: covered

| | By |
|---|---|
| `accessibilityAction` | `drag_order` |
| `accessibilityActions` | `gesture on_drag`, `gesture on_swipe_away`, `gesture on_hold`, `gesture on_turn`, `gesture on_taps`, `gesture on_pull` |
| `accessibilityActivationPoint` | `styled accessibility-activation-point` |
| `accessibilityAddTraits` | `styled heading`, `styled tap` |
| `accessibilityAdjustableAction` | `star_rating` |
| `accessibilityChildren` | `accessibility_children` |
| `accessibilityCustomContent` | `styled custom-content` |
| `accessibilityDefaultFocus` | `styled accessibility-default-focus` |
| `accessibilityDirectTouch` | `styled accessibility-direct-touch` |
| `accessibilityDragPoint` | `styled accessibility-drag-point` |
| `accessibilityDropPoint` | `styled accessibility-drop-point` |
| `accessibilityElement` | `row` |
| `accessibilityFocused` | `styled accessibility-focused` |
| `accessibilityHeading` | `styled accessibility-heading` |
| `accessibilityHidden` | `styled decorative` |
| `accessibilityHint` | `styled hint` |
| `accessibilityIdentifier` | `styled id` |
| `accessibilityIgnoresInvertColors` | `styled accessibility-ignores-invert-colors` |
| `accessibilityInputLabels` | `styled input-labels` |
| `accessibilityLabel` | `styled label` |
| `accessibilityLinkedGroup` | `styled accessibility-linked-group` |
| `accessibilityRemoveTraits` | `styled accessibility-remove-traits` |
| `accessibilityRepresentation` | `accessibility_representation` |
| `accessibilityRespondsToUserInteraction` | `styled accessibility-responds-to-user-interaction` |
| `accessibilityRotor` | `styled accessibility-rotor` |
| `accessibilityRotorEntry` | `styled accessibility-rotor-entry` |
| `accessibilityScrollAction` | `styled accessibility-scroll-action` |
| `accessibilityScrollStatus` | `styled accessibility-scroll-status` |
| `accessibilityShowsLargeContentViewer` | `styled accessibility-shows-large-content-viewer` |
| `accessibilitySortPriority` | `styled accessibility-sort-priority` |
| `accessibilityTextContentType` | `styled accessibility-text-content-type` |
| `accessibilityValue` | `styled value` |
| `accessibilityZoomAction` | `gesture on_pinch` |
| `alert` | `alert` |
| `alignmentGuide` | `styled alignment-guide` |
| `allowedDynamicRange` | `styled allowed-dynamic-range` |
| `allowsHitTesting` | `styled touches` |
| `allowsTightening` | `styled allows-tightening` |
| `allowsWindowActivationEvents` | `styled allows-window-activation-events` |
| `animation` | `styled animate` |
| `arrangementViewStyle` | `styled arrangement-view-style` |
| `aspectRatio` | `styled ratio` |
| `assistiveAccessNavigationIcon` | `styled assistive-access-navigation-icon` |
| `autocorrectionDisabled` | `styled autocorrect` |
| `background` | `styled background`, `styled material`, `styled gradient` |
| `backgroundExtensionEffect` | `styled background-extension-effect` |
| `backgroundStyle` | `styled background-style` |
| `badge` | `styled badge`, `page native_badge` |
| `badgeProminence` | `styled badge-prominence` |
| `baselineOffset` | `styled baseline-offset` |
| `blendMode` | `styled blend` |
| `blur` | `styled blur` |
| `bold` | `styled bold` |
| `border` | `styled border` |
| `brightness` | `styled brightness` |
| `buttonBorderShape` | `styled button-border-shape` |
| `buttonRepeatBehavior` | `styled button-repeat-behavior` |
| `buttonSizing` | `styled button-sizing` |
| `buttonStyle` | `styled button` |
| `clipped` | `styled clip` |
| `clipShape` | `styled corner`, `styled clip` |
| `colorInvert` | `styled invert` |
| `colorMultiply` | `styled color-multiply` |
| `compositingGroup` | `styled compositing-group` |
| `confirmationDialog` | `confirm` |
| `containerBackground` | `styled container-background` |
| `containerCornerOffset` | `styled container-corner-offset` |
| `containerRelativeFrame` | `carousel` |
| `containerShape` | `styled container-shape` |
| `contentMargins` | `carousel` |
| `contentShape` | `styled tap` |
| `contentToolbar` | `content_toolbar` |
| `contentTransition` | `styled number`, `styled content` |
| `contextMenu` | `context_menu` |
| `contrast` | `styled contrast` |
| `controlGroupStyle` | `styled control-group-style` |
| `controlSize` | `styled size` |
| `coordinateSpace` | `styled coordinate-space` |
| `copyable` | `styled copyable` |
| `cuttable` | `styled cuttable` |
| `datePickerStyle` | `styled date-picker-style` |
| `defaultAdaptableTabBarPlacement` | `styled default-adaptable-tab-bar-placement` |
| `defaultFocus` | `styled default-focus` |
| `defaultHoverEffect` | `styled default-hover-effect` |
| `defaultScrollAnchor` | `styled anchor` |
| `defaultTabBarPlacement` | `styled default-tab-bar-placement` |
| `defersSystemGestures` | `styled defers-system-gestures` |
| `deleteDisabled` | `styled delete-disabled` |
| `dialogIcon` | `styled dialog-icon` |
| `dialogSuppressionToggle` | `alert`, `confirm` |
| `disabled` | `styled disabled` |
| `disclosureGroupStyle` | `styled disclosure-group-style` |
| `dismissalConfirmationDialog` | `styled dismissal-confirmation` |
| `draggable` | `styled draggable` |
| `drawingGroup` | `styled drawing-group` |
| `dropDestination` | `styled drop-destination` |
| `dynamicTypeSize` | `styled type-size` |
| `fileDialogBrowserOptions` | `styled file-dialog-browser-options` |
| `fileDialogConfirmationLabel` | `styled file-dialog-confirmation-label` |
| `fileDialogCustomizationID` | `styled file-dialog-customization-id` |
| `fileDialogDefaultDirectory` | `styled file-dialog-directory` |
| `fileDialogImportsUnresolvedAliases` | `styled file-dialog-imports-unresolved-aliases` |
| `fileDialogMessage` | `styled file-dialog-message` |
| `fileDialogURLEnabled` | `styled file-dialog-url-enabled` |
| `fileExporter` | `styled file-exporter` |
| `fileExporterFilenameLabel` | `styled file-exporter-filename-label` |
| `fileImporter` | `styled file-importer` |
| `fileMover` | `styled file-mover` |
| `findDisabled` | `styled find-disabled` |
| `findNavigator` | `styled find-navigator` |
| `fixedSize` | `styled fixed` |
| `flipsForRightToLeftLayoutDirection` | `styled flips-for-right-to-left-layout-direction` |
| `focusable` | `styled focusable` |
| `focused` | `styled focused` |
| `focusEffectDisabled` | `styled focus-effect-disabled` |
| `font` | `styled font`, `styled face` |
| `fontDesign` | `styled design` |
| `fontWeight` | `styled weight` |
| `fontWidth` | `styled font-width` |
| `foregroundStyle` | `styled color` |
| `formStyle` | `styled form-style` |
| `frame` | `styled width`, `styled height`, `styled max-width`, `styled fill`, `styled fill-width`, `styled fill-height` |
| `fullScreenCover` | `full_screen` |
| `gaugeStyle` | `styled gauge-style` |
| `gesture` | `gesture on_drag`, `gesture on_swipe_away`, `gesture on_pinch`, `drag_order` |
| `glassEffect` | `styled glass` |
| `glassEffectID` | `styled glass-id` |
| `glassEffectTransition` | `styled glass-effect-transition` |
| `glassEffectUnion` | `styled glass-union` |
| `grayscale` | `styled grayscale` |
| `gridCellAnchor` | `styled grid-cell-anchor` |
| `gridCellColumns` | `styled grid-cell-columns` |
| `gridCellUnsizedAxes` | `styled grid-cell-unsized-axes` |
| `gridColumnAlignment` | `styled grid-column-alignment` |
| `groupBoxStyle` | `styled group-box-style` |
| `handGestureShortcut` | `styled hand-gesture-shortcut` |
| `handlesExternalEvents` | `styled external-events` |
| `headerProminence` | `styled header-prominence` |
| `help` | `styled help` |
| `hidden` | `styled hidden` |
| `highPriorityGesture` | `gesture on_taps`, `gesture on_drag`, `gesture on_hold`, `gesture on_swipe_away`, `gesture on_pinch`, `gesture on_turn` |
| `hoverEffect` | `styled hover-effect` |
| `hoverEffectDisabled` | `styled hover-effect-disabled` |
| `hueRotation` | `styled hue` |
| `ignoresSafeArea` | `styled safe` |
| `imageScale` | `styled image-scale` |
| `indexViewStyle` | `styled index-view-style` |
| `inspector` | `inspector` |
| `inspectorColumnWidth` | `styled inspector-column-width` |
| `interactiveDismissDisabled` | `styled interactive-dismiss-disabled` |
| `invalidatableContent` | `styled invalidatable-content` |
| `italic` | `styled italic` |
| `kerning` | `styled kerning` |
| `keyboardShortcut` | `styled shortcut` |
| `keyboardType` | `styled keyboard` |
| `keyframeAnimator` | `styled keyframes`, `styled keyframes-loop` |
| `labeledContentStyle` | `styled labeled-content-style` |
| `labelIconToTitleSpacing` | `styled label-icon-to-title-spacing` |
| `labelReservedIconWidth` | `styled label-reserved-icon-width` |
| `labelsHidden` | `styled labels` |
| `labelStyle` | `styled label-style` |
| `labelsVisibility` | `styled labels-visibility` |
| `layoutDirectionBehavior` | `styled layout-direction-behavior` |
| `layoutPriority` | `styled priority` |
| `lineHeight` | `styled line-height` |
| `lineLimit` | `styled lines` |
| `lineSpacing` | `styled line-spacing` |
| `listItemTint` | `styled list-item-tint` |
| `listRowBackground` | `styled row-background` |
| `listRowInsets` | `styled insets` |
| `listRowSeparator` | `styled separator` |
| `listRowSeparatorTint` | `styled list-row-separator-tint` |
| `listRowSpacing` | `styled list-row-spacing` |
| `listSectionIndexVisibility` | `styled list-section-index-visibility` |
| `listSectionMargins` | `styled list-section-margins` |
| `listSectionSeparator` | `styled list-section-separator` |
| `listSectionSeparatorTint` | `styled list-section-separator-tint` |
| `listSectionSpacing` | `styled list-section-spacing` |
| `listStyle` | `styled list` |
| `luminanceToAlpha` | `styled luminance-to-alpha` |
| `mask` | `styled mask` |
| `matchedGeometryEffect` | `styled matched` |
| `matchedTransitionSource` | `styled opens` |
| `materialActiveAppearance` | `styled material-active-appearance` |
| `menuActionDismissBehavior` | `styled menu-action-dismiss-behavior` |
| `menuIndicator` | `styled menu-indicator` |
| `menuOrder` | `styled menu-order` |
| `menuStyle` | `styled menu-style` |
| `minimumScaleFactor` | `styled scale` |
| `monospaced` | `styled monospaced-text` |
| `monospacedDigit` | `styled monospaced` |
| `moveDisabled` | `styled move-disabled` |
| `multilineTextAlignment` | `styled align` |
| `navigationBarBackButtonHidden` | `styled navigation-bar-back-button-hidden` |
| `navigationBarTitleDisplayMode` | `styled navigation-bar-title-display-mode` |
| `navigationDestination` | `row` |
| `navigationDocument` | `styled navigation-document` |
| `navigationLinkIndicatorVisibility` | `styled navigation-link-indicator-visibility` |
| `navigationSplitViewColumnWidth` | `styled navigation-split-view-column-width` |
| `navigationSplitViewStyle` | `styled navigation-split-view-style` |
| `navigationSubtitle` | `styled subtitle` |
| `navigationTitle` | `navigation` |
| `navigationTransition` | `styled opens` |
| `offset` | `styled offset-x`, `styled offset-y` |
| `onAppear` | `styled on-appear` |
| `onChange` | `styled on-change` |
| `onContinueUserActivity` | `styled on-continue-user-activity` |
| `onContinuousHover` | `styled on-continuous-hover` |
| `onDisappear` | `styled on-disappear` |
| `onDrag` | `styled on-drag` |
| `onDrop` | `styled on-drop` |
| `onGeometryChange` | `styled on-geometry` |
| `onHover` | `styled on-hover` |
| `onInteractiveResizeChange` | `styled on-interactive-resize` |
| `onKeyPress` | `styled on-key-press` |
| `onLongPressGesture` | `styled long-press`, `gesture on_hold` |
| `onOpenURL` | `styled on-open-url` |
| `onPencilDoubleTap` | `styled on-pencil-double-tap` |
| `onPencilSqueeze` | `styled on-pencil-squeeze` |
| `onScrollGeometryChange` | `styled on-scroll-geometry` |
| `onScrollPhaseChange` | `styled on-scroll-phase` |
| `onScrollTargetVisibilityChange` | `styled on-scroll-target-visibility` |
| `onScrollVisibilityChange` | `styled on-scroll-visibility` |
| `onSubmit` | `search_field` |
| `onTapGesture` | `styled tap`, `gesture on_taps` |
| `opacity` | `styled opacity` |
| `overlay` | `layers`, `styled border` |
| `overlayArrangementEdge` | `styled overlay-arrangement-edge` |
| `padding` | `styled padding`, `styled padding-x`, `styled padding-y`, `styled padding-top`, `styled padding-bottom` |
| `paletteSelectionEffect` | `styled palette-selection-effect` |
| `pasteDestination` | `styled paste-destination` |
| `persistentSystemOverlays` | `styled persistent-system-overlays` |
| `phaseAnimator` | `styled phases` |
| `pickerStyle` | `picker` |
| `popover` | `popover` |
| `position` | `styled position` |
| `preferredColorScheme` | `styled preferred-color-scheme` |
| `presentationBackground` | `styled presentation-background` |
| `presentationBackgroundInteraction` | `styled presentation-background-interaction` |
| `presentationCompactAdaptation` | `popover` |
| `presentationContentInteraction` | `styled presentation-content-interaction` |
| `presentationCornerRadius` | `styled presentation-corner-radius` |
| `presentationDetents` | `styled detents` |
| `presentationDragIndicator` | `styled presentation-drag-indicator` |
| `presentationPlacement` | `styled presentation-placement` |
| `presentationSizing` | `styled presentation-sizing` |
| `privacySensitive` | `styled private` |
| `progressViewStyle` | `styled progress-view-style` |
| `projectionEffect` | `styled projection` |
| `redacted` | `styled redacted`, `skeleton` |
| `refreshable` | `list`, `gesture on_pull` |
| `renameAction` | `styled on-rename` |
| `replaceDisabled` | `styled replace-disabled` |
| `rotation3DEffect` | `styled rotate-3d` |
| `rotationEffect` | `styled rotate` |
| `safeAreaBar` | `safe_area_bar` |
| `safeAreaInset` | `bottom` |
| `safeAreaPadding` | `styled safe-area-padding` |
| `saturation` | `styled saturation` |
| `scaledToFill` | `avatar_image` |
| `scaledToFit` | `picture` |
| `scaleEffect` | `styled zoom` |
| `scenePadding` | `styled scene-padding` |
| `scrollBounceBehavior` | `styled scroll-bounce-behavior` |
| `scrollClipDisabled` | `styled scroll-clip-disabled` |
| `scrollContentBackground` | `styled scroll-content-background` |
| `scrollDisabled` | `styled scroll-disabled` |
| `scrollDismissesKeyboard` | `styled dismiss-keyboard` |
| `scrollEdgeEffectHidden` | `styled scroll-edge-effect-hidden` |
| `scrollEdgeEffectStyle` | `styled scroll-edge-effect-style` |
| `scrollIndicators` | `styled indicators` |
| `scrollIndicatorsFlash` | `styled scroll-indicators-flash` |
| `scrollPosition` | `carousel` |
| `scrollTargetBehavior` | `styled snap`, `carousel` |
| `scrollTargetLayout` | `scroll`, `styled snap` |
| `scrollTransition` | `styled scroll-effect` |
| `searchable` | `search_bar` |
| `searchCompletion` | `styled search-completion` |
| `searchDictationBehavior` | `styled search-dictation-behavior` |
| `searchFocused` | `styled search-focused` |
| `searchPresentationToolbarBehavior` | `styled search-presentation-toolbar-behavior` |
| `searchScopes` | `styled search-scopes` |
| `searchSelection` | `styled search-selection` |
| `searchSuggestions` | `styled search-suggestions` |
| `searchToolbarBehavior` | `styled search-toolbar-behavior` |
| `sectionActions` | `section_actions` |
| `sectionIndexLabel` | `styled section-index-label` |
| `selectionDisabled` | `styled selection-disabled` |
| `sensoryFeedback` | `styled haptic` |
| `shadow` | `styled shadow` |
| `sheet` | `item` |
| `simultaneousGesture` | `gesture on_turn` |
| `sliderThumbVisibility` | `styled slider-thumb-visibility` |
| `speechAdjustedPitch` | `styled speech-adjusted-pitch` |
| `speechAlwaysIncludesPunctuation` | `styled speech-always-includes-punctuation` |
| `speechAnnouncementsQueued` | `styled speech-announcements-queued` |
| `speechSpellsOutCharacters` | `styled speech-spells-out-characters` |
| `splitArrangementFixedLayoutSize` | `styled split-arrangement-fixed-layout-size` |
| `splitArrangementLayoutRatio` | `styled split-arrangement-layout-ratio` |
| `splitArrangementLayoutSize` | `styled split-arrangement-layout-size` |
| `springLoadingBehavior` | `styled spring-loading-behavior` |
| `strikethrough` | `styled strike` |
| `submitLabel` | `styled submit` |
| `submitScope` | `styled submit-scope` |
| `swipeActions` | `swipe` |
| `swipeActionsContainer` | `styled swipe-actions-container` |
| `symbolColorRenderingMode` | `styled symbol-color-rendering-mode` |
| `symbolEffect` | `styled symbol`, `styled symbol-change` |
| `symbolEffectsRemoved` | `styled symbol-effects-removed` |
| `symbolRenderingMode` | `styled rendering` |
| `symbolVariableValueMode` | `styled symbol-variable-value-mode` |
| `symbolVariant` | `styled symbol-variant` |
| `tabBarMinimizeBehavior` | `styled tab-bar-minimize-behavior` |
| `tableColumnHeaders` | `styled table-column-headers` |
| `tableStyle` | `styled table-style` |
| `tabViewBottomAccessory` | `tab_bottom_accessory` |
| `tabViewCustomization` | `tab_view` |
| `tabViewSearchActivation` | `styled tab-view-search-activation` |
| `tabViewSidebarBottomBar` | `tab_sidebar_bottom_bar` |
| `tabViewSidebarFooter` | `tab_sidebar_footer` |
| `tabViewSidebarHeader` | `tab_sidebar_header` |
| `tabViewStyle` | `pages` |
| `task` | `styled on-task` |
| `textCase` | `styled case` |
| `textContentType` | `styled content-type` |
| `textEditorStyle` | `styled text-editor-style` |
| `textFieldStyle` | `styled text-field-style` |
| `textInputAutocapitalization` | `styled keyboard` |
| `textInputBorderShape` | `styled text-input-border-shape` |
| `textInputFormattingControlVisibility` | `styled text-input-formatting-control-visibility` |
| `textScale` | `styled text-scale` |
| `textSelection` | `styled selectable` |
| `textSelectionAffinity` | `styled text-selection-affinity` |
| `tint` | `styled tint` |
| `toggleStyle` | `styled toggle-style` |
| `toolbar` | `toolbar` |
| `toolbarBackground` | `styled toolbar-background` |
| `toolbarBackgroundVisibility` | `styled toolbar-background-visibility` |
| `toolbarColorScheme` | `styled toolbar-color-scheme` |
| `toolbarMinimizationBehavior` | `styled toolbar-minimization-behavior` |
| `toolbarMinimizationRestoration` | `styled toolbar-minimization-restoration` |
| `toolbarMinimizationSafeAreaAdjustment` | `styled toolbar-minimization-safe-area-adjustment` |
| `toolbarRole` | `styled toolbar-role` |
| `toolbarTitleAlignment` | `styled toolbar-title-alignment` |
| `toolbarTitleDisplayMode` | `styled toolbar-title-display-mode` |
| `toolbarTitleMenu` | `page native_bar` |
| `toolbarVerticalBehavior` | `styled toolbar-vertical-behavior` |
| `toolbarVerticalCompressionBehavior` | `styled toolbar-vertical-compression-behavior` |
| `toolbarVisibility` | `styled toolbar-visibility` |
| `tracking` | `styled tracking` |
| `transformEffect` | `styled transform` |
| `transition` | `styled enter`, `styled leave` |
| `truncationMode` | `styled truncate` |
| `typeSelectEquivalent` | `styled type-select-equivalent` |
| `typesettingLanguage` | `styled typesetting-language` |
| `underline` | `styled underline` |
| `unredacted` | `styled unredacted` |
| `userActivity` | `styled user-activity` |
| `visualEffect` | `styled parallax` |
| `windowToolbarFullScreenVisibility` | `styled window-toolbar-full-screen-visibility` |
| `writingDirection` | `styled writing-direction` |
| `writingToolsAffordanceVisibility` | `styled writing-tools-affordance-visibility` |
| `writingToolsBehavior` | `styled writing-tools-behavior` |
| `zIndex` | `styled z` |

### Modifiers: view

| | Why |
|---|---|
| `environment` | `styled scheme` sets the colour scheme, and nothing else can be set from Ruby |
| `scrollInputBehavior` | every ScrollInputKind is watchOS- or visionOS-only |

`accessibilityChartDescriptor`, `asyncImageURLSession`, `attributedTextFormattingDefinition`, `colorEffect`, `distortionEffect`, `dragConfiguration`, `dragContainer`, `dragContainerSelection`, `dropConfiguration`, `layerEffect`, `onDragSessionUpdated`, `onDropSessionUpdated`, `onHingeChange`, `reorderContainer`, `sceneAccessory`, `textRenderer`

### Modifiers: internal

`accessibilityLabeledPair`, `anchorPreference`, `backgroundPreferenceValue`, `containerValue`, `defaultAppStorage`, `environmentObject`, `equatable`, `focusedObject`, `focusedSceneObject`, `focusedSceneValue`, `focusedValue`, `geometryGroup`, `id`, `interactionActivityTrackingTag`, `itemProvider`, `layoutValue`, `modifier`, `onPreferenceChange`, `onReceive`, `overlayPreferenceValue`, `preference`, `tag`, `transaction`, `transformAnchorPreference`, `transformEnvironment`, `transformPreference`

### Modifiers: wont

| | Why |
|---|---|
| `documentBrowserContextMenu` | an app here keeps its records in SQLite and is not built on documents |
| `documentLaunchSubtitle` | an app here keeps its records in SQLite and is not built on documents |
| `documentLaunchTitle` | an app here keeps its records in SQLite and is not built on documents |
| `toolbarOverflowMenu` | it shows a More button also when it is empty, so `toolbar_overflow_menu` puts a ToolbarOverflowMenu in the bar |

## Frameworks

### Frameworks: covered

| | By |
|---|---|
| `AVFoundation` | `capability audio.play`, `capability audio.record`, `capability speech.speak`, `capability torch.set` |
| `AVKit` | `video` |
| `Charts` | `chart`, `point` |
| `CoreImage` | `qr_code` |
| `CoreLocation` | `capability location.current` |
| `LocalAuthentication` | `capability biometrics.check` |
| `MapKit` | `map_view`, `pin` |
| `Network` | `capability network.status` |
| `PhotosUI` | `photo_picker` |
| `SceneKit` | `model_3d` |
| `Security` | `capability keychain.set` |
| `SwiftUI` | `list`, `styled font` |
| `UIKit` | `capability haptics.play`, `capability clipboard.write`, `capability battery.status` |
| `UserNotifications` | `capability notifications.schedule` |
| `WebKit` | `web`, `page native_bar` |

### Frameworks: view

| | Why |
|---|---|
| `AccessorySetupKit` | a picker, or add |
| `GameplayKit` | or add, where it draws nothing |
| `MessageUI` | or add, where it only sends |
| `RealityKit` | model_3d shows a USDZ with SceneKit |
| `StickerKit` | by its headers alone |
| `TouchController` | by its headers alone |

`ARKit`, `AVRouting`, `Cinematic`, `ContactsUI`, `CoreAudioKit`, `CoreLocationUI`, `EventKitUI`, `ImagePlayground`, `LinkPresentation`, `LocalAuthenticationEmbeddedUI`, `Metal`, `MetalFX`, `MetalKit`, `PaperKit`, `PDFKit`, `PencilKit`, `QuartzCore`, `QuickLook`, `ReplayKit`, `RoomPlan`, `SafariServices`, `SecurityUI`, `SpriteKit`, `TipKit`, `VisionKit`

### Frameworks: add

| | Why |
|---|---|
| `AudioAccessoryKit` | by its interface alone, not tried |
| `AVSystemRouting` | by its interface alone, not tried |
| `BackgroundTasks` | with setup at launch |
| `BrowserKit` | by its interface alone, not tried |
| `CallKit` | with setup at launch, and PushKit's entitlement to be called |
| `Combine` | the renderer itself uses it |
| `Contacts` | or a view, with ContactsUI |
| `CoreAI` | by its interface alone, not tried |
| `CoreData` | the app's records are in the phone's SQLite, so for data of its own only |
| `CoreHaptics` | haptics.play uses UIKit's |
| `CoreMediaIO` | by its interface alone, not tried |
| `CoreSpotlight` | with setup at launch |
| `CryptoKit` | the renderer itself uses it to check files |
| `DataDetection` | by its interface alone, not tried |
| `DeviceCheck` | App Attest carries an entitlement |
| `EventKit` | or a view, with EventKitUI |
| `ImageIO` | photo_picker uses it to shrink a photo |
| `ImmersiveMediaSupport` | by its interface alone, not tried |
| `Intents` | donations, its handling is a target |
| `LinkSecurity` | by its interface alone, not tried |
| `LiveCommunicationKit` | with setup at launch |
| `MediaIntelligence` | by its interface alone, not tried |
| `MediaIntents` | by its interface alone, not tried |
| `MusicKit` | with the MusicKit service on for the app |
| `MusicUnderstanding` | by its interface alone, not tried |
| `NowPlaying` | its remote sessions are a target |
| `PermissionKit` | by its interface alone, not tried |
| `RelevanceKit` | by its interface alone, not tried |
| `ScreenCaptureKit` | by its interface alone, not tried |
| `ShazamKit` | with the ShazamKit service on for the app |
| `StateReporting` | by its interface alone, not tried |
| `StoreKit` | or a view, for its shop |
| `SuggestedActions` | by its interface alone, not tried |
| `SwiftData` | the app's records are in the phone's SQLite, so for data of its own only |
| `Translation` | or a view, for its sheet |
| `TrustInsights` | by its interface alone, not tried |
| `USDKit` | by its interface alone, not tried |

`Accelerate`, `Accessibility`, `AdAttributionKit`, `AdServices`, `AdSupport`, `AlarmKit`, `AppTrackingTransparency`, `AudioToolbox`, `AudioUnit`, `BusinessChat`, `CFNetwork`, `CoreAudio`, `CoreBluetooth`, `CoreGraphics`, `CoreMedia`, `CoreMIDI`, `CoreML`, `CoreMotion`, `CoreTelephony`, `CoreText`, `CoreTransferable`, `CoreVideo`, `CreateML`, `CreateMLComponents`, `DockKit`, `ExternalAccessory`, `FoundationModels`, `GameController`, `GameKit`, `GeoToolbox`, `GSS`, `ImageCaptureCore`, `JavaScriptCore`, `ManagedApp`, `MediaAccessibility`, `MediaPlayer`, `MediaToolbox`, `MetalPerformancePrimitives`, `MetalPerformanceShaders`, `MetalPerformanceShadersGraph`, `MetricKit`, `MLCompute`, `ModelIO`, `MultipeerConnectivity`, `NaturalLanguage`, `NearbyInteraction`, `OSLog`, `PHASE`, `Photos`, `QuickLookThumbnailing`, `ScreenTime`, `SoundAnalysis`, `Speech`, `SystemConfiguration`, `TabularData`, `UniformTypeIdentifiers`, `VideoToolbox`, `Vision`, `WatchConnectivity`, `WorkoutKit`

### Frameworks: target

| | Why |
|---|---|
| `AccessoryLiveActivities` | by its interface alone, not tried |
| `AccessoryNotifications` | by its interface alone, not tried |
| `AppIntents` | no target, but Swift in the app that is read at build time |
| `AppManagedFeatures` | by its interface alone, not tried |
| `HomeExtensions` | by its name alone, not tried |
| `MediaDevice` | by its interface alone, not tried |
| `StickerFoundation` | stickers of a Messages extension, by its name alone |
| `VisualIntelligence` | Swift in the app that is read at build time, with AppIntents |

`AccessoryTransportExtension`, `ActivityKit`, `AppClip`, `AppMigrationKit`, `BackgroundAssets`, `ContactProvider`, `CrashReportExtension`, `CryptoTokenKit`, `DeviceDiscoveryExtension`, `ExtensionFoundation`, `ExtensionKit`, `FileProvider`, `FileProviderUI`, `IdentityDocumentServices`, `IdentityDocumentServicesUI`, `IdentityLookup`, `IdentityLookupUI`, `IntentsUI`, `LockedCameraCapture`, `ManagedSettingsUI`, `Messages`, `TranslationUIProvider`, `UserNotificationsUI`, `WidgetKit`

### Frameworks: entitlement

| | Why |
|---|---|
| `Assignables` | by its name or headers alone, not tried |
| `AuthenticationServices` | Sign in with Apple and passkeys, a web sign-in needs none |
| `AutomatedDeviceEnrollment` | by its name or headers alone, not tried |
| `ClassKitUI` | by its name or headers alone, not tried |
| `DeviceActivity` | and a target, for its monitor and reports |
| `EnergyKit` | by its name or headers alone, not tried |
| `ManagedAppDistribution` | by its name or headers alone, not tried |
| `ManagedSettings` | with FamilyControls |
| `Matter` | with MatterSupport |
| `MediaSetup` | by its name or headers alone, not tried |
| `ServicesAccountLinking` | by its name or headers alone, not tried |
| `TelephonyMessagingKit` | by its name or headers alone, not tried |
| `WiFiInfrastructure` | by its name or headers alone, not tried |
| `WirelessInsights` | by its name or headers alone, not tried |

`AutomaticAssessmentConfiguration`, `BrowserEngineCore`, `BrowserEngineKit`, `CarKey`, `CarPlay`, `ClassKit`, `CloudKit`, `CoreNFC`, `DeclaredAgeRange`, `DeviceDiscoveryUI`, `ExposureNotification`, `FamilyControls`, `FinanceKit`, `FinanceKitUI`, `GameSave`, `GroupActivities`, `HealthKit`, `HealthKitUI`, `HomeKit`, `JournalingSuggestions`, `MarketplaceKit`, `MatterSupport`, `NetworkExtension`, `PassKit`, `ProximityReader`, `PushKit`, `PushToTalk`, `SafetyKit`, `SecureElementCredential`, `SensitiveContentAnalysis`, `SensorKit`, `SharedWithYou`, `ThreadNetwork`, `VideoSubscriberAccount`, `WeatherKit`, `WiFiAware`

### Frameworks: internal

| | Why |
|---|---|
| `AppIntentsTypeSupport` | AppIntents' |
| `AVFAudio` | AVFoundation's |
| `ComputeGraph` | RealityKit's |
| `RealityFoundation` | RealityKit's |
| `SharedWithYouCore` | SharedWithYou's |
| `SwiftUICore` | SwiftUI's |
| `Symbols` | SwiftUI's, whose symbols image and labeled draw |
| `SystemExtensions` | a Mac's |

`_AdAttributionKit_StoreKit`, `_AppIntents_HealthKit`, `_AppIntents_SwiftUI`, `_AppIntents_UIKit`, `_AuthenticationServices_SwiftUI`, `_AVKit_SwiftUI`, `_Contacts_AppIntents`, `_CoreData_CloudKit`, `_CoreLocation_SwiftUI`, `_CoreLocationUI_SwiftUI`, `_CoreMotion_SwiftUI`, `_CoreNFC_UIKit`, `_CoreSpotlight_FoundationModels`, `_DataDetection_SwiftUI`, `_DeviceActivity_SwiftUI`, `_DeviceDiscoveryUI_SwiftUI`, `_FinanceKit_AppIntents`, `_FoundationModels_SwiftUI`, `_FoundationModels_UIKit`, `_GameController_SwiftUI`, `_GeoToolbox_AppIntents`, `_GroupActivities_UIKit`, `_HomeKit_SwiftUI`, `_Intents_TipKit`, `_LinkPresentation_AppIntents`, `_LocationEssentials`, `_ManagedAppDistribution_SwiftUI`, `_MapKit_SwiftUI`, `_MarketplaceKit_UIKit`, `_MediaIntents_AppIntents`, `_MediaPlayer_AppIntents`, `_MusicKit_SwiftUI`, `_NearbyInteraction_SwiftUI`, `_NowPlaying_AppIntents`, `_PassKit_SwiftUI`, `_PermissionKit_SwiftUI`, `_PermissionKit_UIKit`, `_Photos_AppIntents`, `_PhotosUI_SwiftUI`, `_PhotosUI_WidgetKit`, `_QuickLook_SwiftUI`, `_RealityKit_ComputeGraph`, `_RealityKit_SwiftUI`, `_RelevanceKit_MapKit`, `_SceneKit_SwiftUI`, `_ScreenCaptureKit_SwiftUI`, `_SecureElementCredential_SwiftUI`, `_SecureElementCredential_UIKit`, `_SharedWithYou_AppIntents`, `_SpriteKit_SwiftUI`, `_StoreKit_SwiftUI`, `_SwiftData_CoreData`, `_SwiftData_SwiftUI`, `_Translation_SwiftUI`, `_USDKit_RealityKit`, `_UserNotifications_AppIntents`, `_Vision_FoundationModels`, `_WebKit_SwiftUI`, `_WorkoutKit_SwiftUI`, `ColorSync`, `CoreAudioTypes`, `CoreFoundation`, `CoreServices`, `DeveloperToolsSupport`, `Foundation`, `IOKit`, `IOSurface`, `LightweightCodeRequirements`, `MobileCoreServices`

### Frameworks: wont

| | Why |
|---|---|
| `Accounts` | deprecated |
| `AddressBook` | deprecated for Contacts |
| `AddressBookUI` | deprecated for ContactsUI |
| `AssetsLibrary` | deprecated for Photos |
| `ClockKit` | deprecated for WidgetKit |
| `GLKit` | deprecated for Metal |
| `iAd` | deprecated, Apple has closed the service |
| `NotificationCenter` | deprecated for WidgetKit |
| `OpenAL` | deprecated for AVFoundation |
| `OpenGLES` | deprecated for Metal |
| `Social` | deprecated, the share sheet is share_link |
| `Twitter` | deprecated |
