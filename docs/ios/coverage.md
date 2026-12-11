# What of iOS 27.2 is covered

Written by `bundle exec rake native:audit` from `native/ios/coverage.yml`. Change that file and not this one. [The audit](audit.md) has the patterns and the reasons.

Deprecated names are left out. A modifier is listed once, however many forms it has, and one that is covered may not be so in every form.

| | Views | Modifiers | Frameworks | |
|---|---:|---:|---:|---|
| covered | 58 | 123 | 15 | from Ruby or a page now |
| view | 20 | 260 | 31 | write it in SwiftUI and register the view |
| add | 0 | 0 | 97 | a few lines with `capabilities.add` |
| target | 0 | 0 | 32 | needs an extension target of its own |
| entitlement | 0 | 0 | 50 | the app must carry an entitlement, and some Apple grants only when asked |
| internal | 73 | 26 | 77 | plumbing, nothing to reach |
| wont | 2 | 3 | 12 | left out, for the reason given |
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
| `Capsule` | `shape_view`, `styled clip` |
| `Circle` | `shape_view`, `styled clip` |
| `Color` | `styled color`, `styled background` |
| `ColorPicker` | `color_picker` |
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
| `Label` | `labeled` |
| `LabeledContent` | `labeled_value` |
| `LazyHStack` | `scroll` |
| `LazyVGrid` | `grid` |
| `LazyVStack` | `scroll` |
| `LinearGradient` | `gradient`, `styled gradient` |
| `Link` | `web_link` |
| `List` | `list` |
| `Menu` | `button`, `item` |
| `MultiDatePicker` | `days_picker` |
| `NavigationLink` | `row` |
| `NavigationStack` | `navigation` |
| `PasteButton` | `paste_button` |
| `Picker` | `picker` |
| `ProgressView` | `progress` |
| `RadialGradient` | `gradient` |
| `Rectangle` | `shape_view` |
| `RoundedRectangle` | `shape_view`, `styled corner` |
| `ScrollView` | `scroll` |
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
| `ViewThatFits` | `first_that_fits` |
| `VStack` | `stack` |
| `ZStack` | `layers` |

### Views: view

| | Why |
|---|---|
| `Canvas` | signature_pad draws on one, and no method gives you your own |
| `NavigationSplitView` | two_panes lays two parts side by side with no navigation between them |
| `Table` | data_table draws a Grid, which does not sort or select |

`ConcentricRectangle`, `ContainerRelativeShape`, `GeometryReader`, `InsettableShape`, `KeyframeAnimator`, `LazyHGrid`, `MeshGradient`, `OutlineGroup`, `Path`, `PhaseAnimator`, `RenameButton`, `RoundedRectangularShape`, `ScrollViewReader`, `Shape`, `UIViewControllerRepresentable`, `UIViewRepresentable`, `UnevenRoundedRectangle`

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
| `accessibilityAddTraits` | `styled heading`, `styled tap` |
| `accessibilityAdjustableAction` | `star_rating` |
| `accessibilityElement` | `row` |
| `accessibilityHidden` | `styled decorative` |
| `accessibilityHint` | `styled hint` |
| `accessibilityIdentifier` | `styled id` |
| `accessibilityLabel` | `styled label` |
| `accessibilityValue` | `styled value` |
| `accessibilityZoomAction` | `gesture on_pinch` |
| `allowsHitTesting` | `styled touches` |
| `animation` | `styled animate` |
| `aspectRatio` | `styled ratio` |
| `autocorrectionDisabled` | `styled autocorrect` |
| `background` | `styled background`, `styled material`, `styled gradient` |
| `badge` | `styled badge`, `page native_badge` |
| `blendMode` | `styled blend` |
| `blur` | `styled blur` |
| `bold` | `styled bold` |
| `brightness` | `styled brightness` |
| `buttonStyle` | `styled button` |
| `clipped` | `styled clip` |
| `clipShape` | `styled corner`, `styled clip` |
| `colorInvert` | `styled invert` |
| `confirmationDialog` | `confirm` |
| `containerRelativeFrame` | `carousel` |
| `contentMargins` | `carousel` |
| `contentShape` | `styled tap` |
| `contentTransition` | `styled number`, `styled content` |
| `contextMenu` | `context_menu` |
| `contrast` | `styled contrast` |
| `controlSize` | `styled size` |
| `defaultScrollAnchor` | `styled anchor` |
| `disabled` | `styled disabled` |
| `draggable` | `styled draggable` |
| `dynamicTypeSize` | `styled type-size` |
| `fixedSize` | `styled fixed` |
| `font` | `styled font`, `styled face` |
| `fontDesign` | `styled design` |
| `fontWeight` | `styled weight` |
| `fontWidth` | `styled font-width` |
| `foregroundStyle` | `styled color` |
| `frame` | `styled width`, `styled height`, `styled max-width`, `styled fill`, `styled fill-width`, `styled fill-height` |
| `gesture` | `gesture on_drag`, `gesture on_swipe_away`, `gesture on_pinch`, `drag_order` |
| `glassEffect` | `styled glass` |
| `glassEffectID` | `styled glass-id` |
| `grayscale` | `styled grayscale` |
| `help` | `styled help` |
| `hidden` | `styled hidden` |
| `hueRotation` | `styled hue` |
| `ignoresSafeArea` | `styled safe` |
| `italic` | `styled italic` |
| `keyboardShortcut` | `styled shortcut` |
| `keyboardType` | `styled keyboard` |
| `keyframeAnimator` | `styled keyframes`, `styled keyframes-loop` |
| `labelsHidden` | `styled labels` |
| `layoutPriority` | `styled priority` |
| `lineLimit` | `styled lines` |
| `lineSpacing` | `styled line-spacing` |
| `listRowBackground` | `styled row-background` |
| `listRowInsets` | `styled insets` |
| `listRowSeparator` | `styled separator` |
| `listStyle` | `styled list` |
| `matchedGeometryEffect` | `styled matched` |
| `matchedTransitionSource` | `styled opens` |
| `minimumScaleFactor` | `styled scale` |
| `monospacedDigit` | `styled monospaced` |
| `multilineTextAlignment` | `styled align` |
| `navigationDestination` | `row` |
| `navigationSubtitle` | `styled subtitle` |
| `navigationTitle` | `navigation` |
| `navigationTransition` | `styled opens` |
| `offset` | `styled offset-x`, `styled offset-y` |
| `onLongPressGesture` | `styled long-press`, `gesture on_hold` |
| `onSubmit` | `search_field` |
| `onTapGesture` | `styled tap`, `gesture on_taps` |
| `opacity` | `styled opacity` |
| `overlay` | `layers`, `styled border` |
| `padding` | `styled padding`, `styled padding-x`, `styled padding-y`, `styled padding-top`, `styled padding-bottom` |
| `phaseAnimator` | `styled phases` |
| `pickerStyle` | `picker` |
| `popover` | `popover` |
| `presentationCompactAdaptation` | `popover` |
| `privacySensitive` | `styled private` |
| `redacted` | `styled redacted`, `skeleton` |
| `refreshable` | `list`, `gesture on_pull` |
| `rotation3DEffect` | `styled rotate-3d` |
| `rotationEffect` | `styled rotate` |
| `safeAreaInset` | `bottom` |
| `saturation` | `styled saturation` |
| `scaledToFill` | `avatar_image` |
| `scaledToFit` | `picture` |
| `scaleEffect` | `styled zoom` |
| `scrollDismissesKeyboard` | `styled dismiss-keyboard` |
| `scrollIndicators` | `styled indicators` |
| `scrollPosition` | `carousel` |
| `scrollTargetBehavior` | `styled snap`, `carousel` |
| `scrollTargetLayout` | `scroll`, `styled snap` |
| `scrollTransition` | `styled scroll-effect` |
| `sensoryFeedback` | `styled haptic` |
| `shadow` | `styled shadow` |
| `sheet` | `item` |
| `simultaneousGesture` | `gesture on_turn` |
| `strikethrough` | `styled strike` |
| `submitLabel` | `styled submit` |
| `swipeActions` | `swipe` |
| `symbolEffect` | `styled symbol`, `styled symbol-change` |
| `symbolRenderingMode` | `styled rendering` |
| `tabViewStyle` | `pages` |
| `textCase` | `styled case` |
| `textContentType` | `styled content-type` |
| `textInputAutocapitalization` | `styled keyboard` |
| `textSelection` | `styled selectable` |
| `tint` | `styled tint` |
| `toolbar` | `toolbar` |
| `toolbarTitleMenu` | `page native_bar` |
| `tracking` | `styled tracking` |
| `transition` | `styled enter`, `styled leave` |
| `truncationMode` | `styled truncate` |
| `underline` | `styled underline` |
| `visualEffect` | `styled parallax` |
| `zIndex` | `styled z` |

### Modifiers: view

| | Why |
|---|---|
| `alert` | confirm asks with a confirmation dialog |
| `dropDestination` | `styled draggable` gives, and nothing in Ruby takes |
| `environment` | `styled scheme` sets the colour scheme, and nothing else can be set from Ruby |
| `formStyle` | settings_form has one style |
| `fullScreenCover` | a menu item's `sheet:` is a sheet |
| `gaugeStyle` | gauge has one style |
| `imageScale` | image has one scale |
| `kerning` | `styled tracking` is close |
| `listRowSeparatorTint` | the theme sets it |
| `monospaced` | `styled design monospaced` is close |
| `navigationBarBackButtonHidden` | used for pages, which have a back of their own |
| `navigationBarTitleDisplayMode` | large on the first screen and inline on the others |
| `onAppear` | `more` hears of it, and `perform("open")` is the screen's |
| `preferredColorScheme` | `styled scheme` sets it for an element and what it holds, not for the window |
| `presentationBackground` | the theme sets it |
| `presentationDetents` | the share sheet of a page has them, a Ruby screen's sheet does not |
| `progressViewStyle` | progress keeps the system's |
| `scrollContentBackground` | the theme sets it |
| `searchable` | search_field draws a field in the screen, not in the bar |
| `textFieldStyle` | the theme sets it |

`accessibilityActivationPoint`, `accessibilityChartDescriptor`, `accessibilityChildren`, `accessibilityCustomContent`, `accessibilityDefaultFocus`, `accessibilityDirectTouch`, `accessibilityDragPoint`, `accessibilityDropPoint`, `accessibilityFocused`, `accessibilityHeading`, `accessibilityIgnoresInvertColors`, `accessibilityInputLabels`, `accessibilityLinkedGroup`, `accessibilityRemoveTraits`, `accessibilityRepresentation`, `accessibilityRespondsToUserInteraction`, `accessibilityRotor`, `accessibilityRotorEntry`, `accessibilityScrollAction`, `accessibilityScrollStatus`, `accessibilityShowsLargeContentViewer`, `accessibilitySortPriority`, `accessibilityTextContentType`, `alignmentGuide`, `allowedDynamicRange`, `allowsTightening`, `allowsWindowActivationEvents`, `arrangementViewStyle`, `assistiveAccessNavigationIcon`, `asyncImageURLSession`, `attributedTextFormattingDefinition`, `backgroundExtensionEffect`, `backgroundStyle`, `badgeProminence`, `baselineOffset`, `border`, `buttonBorderShape`, `buttonRepeatBehavior`, `buttonSizing`, `colorEffect`, `colorMultiply`, `compositingGroup`, `containerBackground`, `containerCornerOffset`, `containerShape`, `contentToolbar`, `controlGroupStyle`, `coordinateSpace`, `copyable`, `cuttable`, `datePickerStyle`, `defaultAdaptableTabBarPlacement`, `defaultFocus`, `defaultHoverEffect`, `defaultTabBarPlacement`, `defersSystemGestures`, `deleteDisabled`, `dialogIcon`, `dialogSuppressionToggle`, `disclosureGroupStyle`, `dismissalConfirmationDialog`, `distortionEffect`, `dragConfiguration`, `dragContainer`, `dragContainerSelection`, `drawingGroup`, `dropConfiguration`, `fileDialogBrowserOptions`, `fileDialogConfirmationLabel`, `fileDialogCustomizationID`, `fileDialogDefaultDirectory`, `fileDialogImportsUnresolvedAliases`, `fileDialogMessage`, `fileDialogURLEnabled`, `fileExporter`, `fileExporterFilenameLabel`, `fileImporter`, `fileMover`, `findDisabled`, `findNavigator`, `flipsForRightToLeftLayoutDirection`, `focusable`, `focused`, `focusEffectDisabled`, `glassEffectTransition`, `glassEffectUnion`, `gridCellAnchor`, `gridCellColumns`, `gridCellUnsizedAxes`, `gridColumnAlignment`, `groupBoxStyle`, `handGestureShortcut`, `handlesExternalEvents`, `headerProminence`, `highPriorityGesture`, `hoverEffect`, `hoverEffectDisabled`, `indexViewStyle`, `inspector`, `inspectorColumnWidth`, `interactiveDismissDisabled`, `invalidatableContent`, `labeledContentStyle`, `labelIconToTitleSpacing`, `labelReservedIconWidth`, `labelStyle`, `labelsVisibility`, `layerEffect`, `layoutDirectionBehavior`, `lineHeight`, `listItemTint`, `listRowSpacing`, `listSectionIndexVisibility`, `listSectionMargins`, `listSectionSeparator`, `listSectionSeparatorTint`, `listSectionSpacing`, `luminanceToAlpha`, `mask`, `materialActiveAppearance`, `menuActionDismissBehavior`, `menuIndicator`, `menuOrder`, `menuStyle`, `moveDisabled`, `navigationDocument`, `navigationLinkIndicatorVisibility`, `navigationSplitViewColumnWidth`, `navigationSplitViewStyle`, `onChange`, `onContinueUserActivity`, `onContinuousHover`, `onDisappear`, `onDrag`, `onDragSessionUpdated`, `onDrop`, `onDropSessionUpdated`, `onGeometryChange`, `onHingeChange`, `onHover`, `onInteractiveResizeChange`, `onKeyPress`, `onOpenURL`, `onPencilDoubleTap`, `onPencilSqueeze`, `onScrollGeometryChange`, `onScrollPhaseChange`, `onScrollTargetVisibilityChange`, `onScrollVisibilityChange`, `overlayArrangementEdge`, `paletteSelectionEffect`, `pasteDestination`, `persistentSystemOverlays`, `position`, `presentationBackgroundInteraction`, `presentationContentInteraction`, `presentationCornerRadius`, `presentationDragIndicator`, `presentationPlacement`, `presentationSizing`, `projectionEffect`, `renameAction`, `reorderContainer`, `replaceDisabled`, `safeAreaBar`, `safeAreaPadding`, `sceneAccessory`, `scenePadding`, `scrollBounceBehavior`, `scrollClipDisabled`, `scrollDisabled`, `scrollEdgeEffectHidden`, `scrollEdgeEffectStyle`, `scrollIndicatorsFlash`, `scrollInputBehavior`, `searchCompletion`, `searchDictationBehavior`, `searchFocused`, `searchPresentationToolbarBehavior`, `searchScopes`, `searchSelection`, `searchSuggestions`, `searchToolbarBehavior`, `sectionActions`, `sectionIndexLabel`, `selectionDisabled`, `sliderThumbVisibility`, `speechAdjustedPitch`, `speechAlwaysIncludesPunctuation`, `speechAnnouncementsQueued`, `speechSpellsOutCharacters`, `splitArrangementFixedLayoutSize`, `splitArrangementLayoutRatio`, `splitArrangementLayoutSize`, `springLoadingBehavior`, `submitScope`, `swipeActionsContainer`, `symbolColorRenderingMode`, `symbolEffectsRemoved`, `symbolVariableValueMode`, `symbolVariant`, `tabBarMinimizeBehavior`, `tableColumnHeaders`, `tableStyle`, `tabViewBottomAccessory`, `tabViewCustomization`, `tabViewSearchActivation`, `tabViewSidebarBottomBar`, `tabViewSidebarFooter`, `tabViewSidebarHeader`, `task`, `textEditorStyle`, `textInputBorderShape`, `textInputFormattingControlVisibility`, `textRenderer`, `textScale`, `textSelectionAffinity`, `toggleStyle`, `toolbarBackground`, `toolbarBackgroundVisibility`, `toolbarColorScheme`, `toolbarMinimizationBehavior`, `toolbarMinimizationRestoration`, `toolbarMinimizationSafeAreaAdjustment`, `toolbarOverflowMenu`, `toolbarRole`, `toolbarTitleAlignment`, `toolbarTitleDisplayMode`, `toolbarVerticalBehavior`, `toolbarVerticalCompressionBehavior`, `toolbarVisibility`, `transformEffect`, `typeSelectEquivalent`, `typesettingLanguage`, `unredacted`, `userActivity`, `windowToolbarFullScreenVisibility`, `writingDirection`, `writingToolsAffordanceVisibility`, `writingToolsBehavior`

### Modifiers: internal

`accessibilityLabeledPair`, `anchorPreference`, `backgroundPreferenceValue`, `containerValue`, `defaultAppStorage`, `environmentObject`, `equatable`, `focusedObject`, `focusedSceneObject`, `focusedSceneValue`, `focusedValue`, `geometryGroup`, `id`, `interactionActivityTrackingTag`, `itemProvider`, `layoutValue`, `modifier`, `onPreferenceChange`, `onReceive`, `overlayPreferenceValue`, `preference`, `tag`, `transaction`, `transformAnchorPreference`, `transformEnvironment`, `transformPreference`

### Modifiers: wont

| | Why |
|---|---|
| `documentBrowserContextMenu` | an app here keeps its records in SQLite and is not built on documents |
| `documentLaunchSubtitle` | an app here keeps its records in SQLite and is not built on documents |
| `documentLaunchTitle` | an app here keeps its records in SQLite and is not built on documents |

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
