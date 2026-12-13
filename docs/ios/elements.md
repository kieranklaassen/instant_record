# Styles on anything

Any element takes SwiftUI's modifiers, in the order you write them:

```ruby
text("Total").styled("font", "title2").styled("weight", "semibold").styled("color", "muted")
card { text "Hi" }.styled("padding", "8").styled("shadow", "6")
```

A name the app does not know does nothing, so newer Ruby is drawn by an older app. In development a name or a value that is not below is told of in the log, once, with the line that wrote it. [Motion](motion.md) has the motion styles, gestures and locals by example.

The renderer targets iOS 17 and macOS 14. Styles that need a newer OS list their minimum version below (and any fallback drawn on older versions); without a listed fallback they safely do nothing on older releases. Styles in the generated `SwiftUI` section follow SwiftUI's own minimum OS and safely do nothing where unavailable.

<!-- styles: written by rake native:audit from lib/instant_record/native/vocabulary.rb -->

### Text

| Name | Value |
|---|---|
| `font` | `largeTitle`, `title`, `title2`, `title3`, `headline`, `subheadline`, `body`, `callout`, `footnote`, `caption`, `caption2` |
| `weight` | `ultraLight`, `thin`, `light`, `regular`, `medium`, `semibold`, `bold`, `heavy`, `black` |
| `design` | `serif`, `rounded`, `monospaced`, `default` |
| `bold` | nothing, `true` or `false` |
| `italic` | nothing, `true` or `false` |
| `underline` | nothing, `true` or `false` |
| `strike` | nothing, `true` or `false` |
| `lines` | at most so many: a whole number |
| `align` | `leading`, `trailing`, `center` |
| `tracking` | a number |
| `line-spacing` | a number |
| `line-height` | from iOS 26 (macOS 26): `normal`, `tight`, `loose`, `variable`, `multiple` with a positive factor, `exact` with positive points, or `leading` with a non-negative increase |
| `case` | `upper`, `lower` |
| `monospaced` | no value |
| `selectable` | no value |
| `monospaced-text` | nothing, `true` or `false` |
| `scale` | the smallest it may shrink to: a number |
| `truncate` | `head`, `middle`, `tail` |
| `font-width` | `compressed`, `condensed`, `expanded`, `standard` |
| `face` | which of the theme's named faces, whatever the style: `title`, `ui`, `reading` |
| `type-size` | the largest the text may grow: `small`, `medium`, `large`, `xLarge`, `xxLarge`, `xxxLarge`, `accessibility1`, `accessibility2`, `accessibility3` |

### Room

| Name | Value |
|---|---|
| `padding` | a number, or nothing |
| `padding-x` | a number, or nothing |
| `padding-y` | a number, or nothing |
| `padding-top` | a number, or nothing |
| `padding-bottom` | a number, or nothing |
| `width` | a number |
| `height` | a number |
| `max-width` | a number |
| `fill` | `leading`, `trailing`, `top`, `bottom`, `topLeading`, `topTrailing`, `bottomLeading`, `bottomTrailing`, `center`, or nothing |
| `fill-width` | `leading`, `trailing`, `top`, `bottom`, `topLeading`, `topTrailing`, `bottomLeading`, `bottomTrailing`, `center`, or nothing |
| `fill-height` | `leading`, `trailing`, `top`, `bottom`, `topLeading`, `topTrailing`, `bottomLeading`, `bottomTrailing`, `center`, or nothing |
| `fixed` | no value |
| `ratio` | a number |
| `offset-x` | a number |
| `offset-y` | a number |
| `priority` | a number |
| `z` | a number |
| `coordinate-space` | a coordinate space name |
| `alignment-guide` | a guide (`leading`, `center`, `trailing`, `top`, `center-y`, `bottom`, `first-text-baseline`, `last-text-baseline`) and a finite offset |

### Look

| Name | Value |
|---|---|
| `color` | a colour |
| `background` | a colour |
| `tint` | a colour, or nothing |
| `border` | a colour with an optional width, or `rectangle` with an optional colour and width, or nothing |
| `corner` | a number, or four non-negative numbers (`topLeading topTrailing bottomTrailing bottomLeading`), or nothing |
| `shadow` | a number, or nothing |
| `blur` | a number, or nothing |
| `opacity` | a number |
| `glass` | from iOS 26 (macOS 26; ultra-thin material capsule before): no value |
| `material` | no value |
| `clip` | `capsule`, `circle`, or nothing |
| `mask` | `capsule`, `circle`, or `rounded` with an optional corner radius |
| `container-shape` | `capsule`, `circle`, `rectangle`, or `rounded` with an optional corner radius |
| `saturation` | a number |
| `contrast` | a number |
| `brightness` | a number |
| `grayscale` | a number, or nothing |
| `hue` | a number |
| `invert` | no value |
| `blend` | `multiply`, `screen`, `overlay`, `normal` |
| `gradient` | colours with spaces between |
| `rotate` | a number |
| `rotate-3d` | a number |
| `zoom` | a number |
| `transform` | six numbers (`a b c d tx ty`) for an affine transform |
| `projection` | six numbers (`a b c d tx ty`) for an affine transform or sixteen numbers (`m11` through `m44`) for a 3D projection matrix |
| `rendering` | `hierarchical`, `palette`, `multicolor`, `monochrome` |

### Behaviour

| Name | Value |
|---|---|
| `tap` | an action's name |
| `long-press` | an action's name |
| `on-appear` | an action's name |
| `on-disappear` | an action's name |
| `on-rename` | an action's name |
| `on-task` | an action's name, or an id and an action with `;` between |
| `on-change` | a local's name and an action's name, with a space or `;` between |
| `on-scroll-visibility` | from iOS 18 (macOS 15): an action's name, or a visibility threshold from `0` to `1` and an action's name |
| `on-scroll-target-visibility` | reports visible target ids (`ids` JSON array, `count`), from iOS 18 (macOS 15): an action's name, or a visibility threshold from `0` to `1` and an action's name |
| `on-scroll-phase` | from iOS 18 (macOS 15): an action's name, or `$` and a local's name |
| `on-scroll-geometry` | reports quantized scroll geometry (`x`, `y`, `width`, `height`, `content_width`, `content_height`), from iOS 18 (macOS 15): an action's name |
| `on-geometry` | reports quantized view size (`width`, `height`, and previous `old_width`, `old_height` on resize): an action's name |
| `on-interactive-resize` | runs when interactive resizing starts or stops (passes `resizing` = `true`/`false` for a single action), from iOS 26 (macOS 26): an action's name, two with `;` between for start and end, or `$` and a local's name |
| `on-pencil-double-tap` | runs when Apple Pencil is double-tapped (passes `x`, `y` when hovering), from iOS 17.5 (macOS 14.5): an action's name |
| `on-pencil-squeeze` | runs when Apple Pencil is squeezed (`phase` = `active`, `ended`, or `failed`, plus `x`, `y` when hovering), from iOS 17.5 (macOS 14.5): an action's name |
| `on-hover` | an action's name, two with `;` between for enter and leave, or `$` and a local's name |
| `on-continuous-hover` | tracks pointer movement and exit over the view: an action's name |
| `on-key-press` | a key (one character or `return`, `escape`, `space`, `tab`, `delete`, `delete-forward`, `up`, `down`, `left`, `right`, `home`, `end`, `page-up`, `page-down`) and an action's name |
| `focused` | a local's name, or a local's name and value with `=` between |
| `default-focus` | `true`, `false`, a local's name, or a local's name and value with `=` between, or nothing |
| `search-focused` | syncs search bar focus, from iOS 18 (macOS 15): a local's name, or a local's name and value with `=` between |
| `search-scopes` | shows scope buttons in the search bar: a local's name, `;`, and one or more comma-separated scopes (`Label` or `value=Label`) |
| `search-selection` | syncs search bar text selection (`start..end`), from iOS 26 (macOS 26): a local's name |
| `find-navigator` | presents the find navigator when true, from iOS 16 (macOS 26): a local's name |
| `button` | `glass` and `glass-prominent` from iOS 26 (fall back to `bordered` and `prominent` before): `prominent`, `bordered`, `plain`, `glass`, `glass-prominent`, `borderless` |
| `size` | `mini`, `small`, `large`, `extraLarge`, `regular` |
| `disabled` | nothing, `true` or `false` |
| `hidden` | nothing, `true` or `false` |
| `keyboard` | `email`, `number`, `decimal`, `phone`, `url`, `default` |
| `help` | words |
| `touches` | whether a finger reaches it: nothing, `true` or `false` |
| `gesture` | written by the `on_` methods |

### Motion

| Name | Value |
|---|---|
| `animate` | `default`, `spring`, `bouncy`, `snappy`, `smooth`, `ease-in`, `ease-out`, `ease-in-out`, `linear`, then seconds, bounce and `delay` with seconds, or nothing |
| `enter` | as it is put in or taken out: one or more of `fade`, `scale`, `blur`, `top`, `bottom`, `leading`, `trailing`, or `none` |
| `leave` | as it is put in or taken out: one or more of `fade`, `scale`, `blur`, `top`, `bottom`, `leading`, `trailing`, or `none` |
| `appear` | the first time it is on show: one or more of `fade`, `scale`, `blur`, `top`, `bottom`, `leading`, `trailing`, or `none` |
| `stagger` | its place, counted from 0, then the seconds between two |
| `content` | how what it says changes: `fade`, `number`, `number-down`, `interpolate`, `none` |
| `number` | no value |
| `matched` | a name, and `follow` on all but one of those that share it |
| `opens` | on a row, from iOS 18: `zoom` |
| `scroll-effect` | one or more of `fade`, `scale`, `blur`, `top`, `bottom`, `leading`, `trailing`, or `none` |
| `parallax` | points it lags as it scrolls by: a number |
| `phases` | phases with `;` between, each a list of `scale`, `opacity`, `rotate`, `x`, `y`, `blur` with a number |
| `keyframes` | each time `trigger` changes: frames with `;` between, each its seconds and a list as for `phases` |
| `keyframes-loop` | frames with `;` between, each its seconds and a list as for `phases` |
| `symbol` | without end (`bounce`, `wiggle`, `rotate`, `breathe` from iOS 18): `pulse`, `variable`, `bounce`, `wiggle`, `rotate`, `breathe` |
| `symbol-change` | each time `trigger` changes (`wiggle`, `rotate`, `breathe` from iOS 18; `bounce` before): `pulse`, `variable`, `bounce`, `wiggle`, `rotate`, `breathe` |
| `haptic` | each time `trigger` changes: `success`, `warning`, `error`, `selection`, `impact`, `light`, `heavy`, `increase`, `decrease`, `alignment` |
| `trigger` | or `$` and a local's name: words, or nothing |
| `shown` | a local's name, then the value it must have, or `!` and one it must not |
| `when` | a local's name, its value, a style and its value, and `else` with another |
| `glass-id` | in a `glass_group`, from iOS 26: words |
| `glass-union` | joins glass views into one shape in a `glass_group`, from iOS 26: a union identifier |

### Lists

| Name | Value |
|---|---|
| `separator` | `hidden`, `visible` |
| `row-background` | a colour |
| `insets` | a number |
| `list` | `plain`, `sidebar`, `grouped`, `inset` |
| `indicators` | `hidden`, `automatic` |
| `snap` | no value |
| `labels` | `hidden`, `visible` |
| `badge` | words, or nothing |

### Spoken

| Name | Value |
|---|---|
| `label` | words, or nothing |
| `hint` | words, or nothing |
| `value` | words, or nothing |
| `id` | words, or nothing |
| `input-labels` | for Voice Control: one or more labels with commas between |
| `custom-content` | extra detail VoiceOver reads on demand: a label and value with `:` between (such as `Author: Ada`) |
| `accessibility-scroll-action` | runs on assistive scroll gestures (passes `edge` = `top`, `bottom`, `leading`, or `trailing`): an action's name |
| `accessibility-linked-group` | links related accessibility elements into one group: a non-empty identifier |
| `accessibility-rotor-entry` | marks a target for an accessibility rotor: a non-empty identifier |
| `accessibility-rotor` | adds a custom accessibility rotor targeting `accessibility-rotor-entry` views: a rotor label, `;`, and one or more comma-separated entries (`id` or `id: Label`) |
| `accessibility-focused` | syncs assistive focus with local state: a local's name, or a local's name and value with `=` between |
| `accessibility-default-focus` | sets default assistive focus, from iOS 26 (macOS 26): `true`, `false`, a local's name, or a local's name and value with `=` between, or nothing |
| `heading` | no value |
| `decorative` | no value |

### Typing

| Name | Value |
|---|---|
| `content-type` | `name`, `username`, `password`, `new-password`, `code`, `email`, `phone`, `url`, `organization`, `address`, `city`, `postcode`, `country` |
| `autocorrect` | nothing, `true` or `false` |
| `submit` | `done`, `go`, `send`, `join`, `route`, `search`, `next`, `continue`, `return` |
| `dismiss-keyboard` | `immediately`, `never`, `interactively`, or nothing |
| `shortcut` | one character, pressed with Command, or `return` or `escape` |

### Other

| Name | Value |
|---|---|
| `anchor` | `top`, `bottom`, `leading`, `trailing`, `center` |
| `copyable` | from iOS 27 (macOS 13): words |
| `cuttable` | from iOS 27 (macOS 13): text to cut, optionally followed by `;` and an action's name |
| `paste-destination` | accepts pasted text (passes `text`, JSON `items`, and `count`), from iOS 27 (macOS 13): an action's name |
| `dialog-icon` | on `alert` or `confirm`, an icon name or SF Symbol: words, or nothing |
| `dismissal-confirmation` | confirms before dismissing when its local is `true`, from iOS 27 (macOS 15): a title, `$` and a boolean local's name, a confirm button label, and an action's name, separated by `;` |
| `file-dialog-directory` | default directory for file dialogs: `documents`, `caches`, `temporary` |
| `file-dialog-url-enabled` | filters selectable URLs in file dialogs: one or more `;`-separated clauses: `directories`, `ext: <extensions>`, `prefix: <prefixes>`, or `contains: <substrings>` |
| `file-importer` | presents a file importer when its local is `true` (passes `status`, `count`, `files` JSON, and first file metadata/text): `$` and a boolean local's name, one or more comma-separated content types (`plain-text`, `utf8-text`, `json`, `csv`, `tsv`, `html`, `xml`, `pdf`, `image`, `png`, `jpeg`, `audio`, `movie`, `zip`, `folder`, `data`, `item`), optional `single` or `multiple`, and an action's name, separated by `;` |
| `file-exporter` | exports a UTF-8 local string via a file exporter when its local is `true` (passes `status`, `filename` or `error`): `$` and a boolean local's name, `$` and a content local's name, a content type (`plain-text`, `utf8-text`, `json`, `csv`, `tsv`, `html`, `xml`, `data`), optional default filename, and an action's name, separated by `;` |
| `file-mover` | moves a sandbox-confined file when its local is `true` (passes `status`, `filename` or `error`): `$` and a boolean local's name, a sandbox path (`documents`, `caches`, `temporary` followed by `/<path>`) or `$` and a path local's name, and an action's name, separated by `;` |
| `draggable` | words |
| `on-drag` | starts a drag carrying plain text: a non-empty plain-text payload |
| `on-drop` | accepts dropped plain text via `NSItemProvider` (passes `text`, JSON `items`, and `count`, pairs with `on-drag`): an action's name, or `$` and a local's name followed by `;` and an action's name |
| `drop-destination` | accepts dropped text (pairs with `draggable`): an action's name |
| `navigation-document` | on `navigation`, the document URL for sharing and drag-and-drop: an `http` or `https` URL |
| `user-activity` | advertises an `NSUserActivity` for Handoff while on show: a reverse-DNS activity type (such as `com.example.view`), with an optional title after a space |
| `on-continue-user-activity` | handles an incoming Handoff or Spotlight `NSUserActivity`: a reverse-DNS activity type (such as `com.example.view`) and an action's name |
| `external-events` | routes incoming URLs or Handoff activities to this view's scene: comma-separated event patterns for `preferring`, optionally followed by `;` and comma-separated patterns for `allowing` (defaults to `preferring`) |
| `subtitle` | on `navigation`, from iOS 26 (macOS 11): words |
| `scheme` | `dark`, `light` |
| `safe` | no value |
| `redacted` | no value |
| `private` | no value |
| `detents` | on a sheet: one or more of `medium`, `large`, a fraction up to `1`, or a height in points |

### SwiftUI

| Name | Value |
|---|---|
| `accessibility-activation-point` | values in order, with `-` for Swift's own: `zero`, `center`, `leading`, `trailing`, `top`, `bottom`, `topLeading`, `topTrailing`, `bottomLeading`, `bottomTrailing`; then nothing, `true` or `false` |
| `accessibility-direct-touch` | values in order, with `-` for Swift's own: nothing, `true` or `false`; then `silentOnTouch`, `requiresActivation`, or nothing |
| `accessibility-drag-point` | values in order, with `-` for Swift's own: `zero`, `center`, `leading`, `trailing`, `top`, `bottom`, `topLeading`, `topTrailing`, `bottomLeading`, `bottomTrailing`; then words |
| `accessibility-drop-point` | values in order, with `-` for Swift's own: `zero`, `center`, `leading`, `trailing`, `top`, `bottom`, `topLeading`, `topTrailing`, `bottomLeading`, `bottomTrailing`; then words |
| `accessibility-heading` | `unspecified`, `h1`, `h2`, `h3`, `h4`, `h5`, `h6` |
| `accessibility-ignores-invert-colors` | nothing, `true` or `false` |
| `accessibility-remove-traits` | `isButton`, `isHeader`, `isSelected`, `isLink`, `isSearchField`, `isImage`, `playsSound`, `isKeyboardKey`, `isStaticText`, `isSummaryElement`, `updatesFrequently`, `startsMediaSession`, `allowsDirectInteraction`, `causesPageTurn`, `isModal`, `isToggle`, `isTabBar` |
| `accessibility-responds-to-user-interaction` | values in order, with `-` for Swift's own: nothing, `true` or `false`; then nothing, `true` or `false` |
| `accessibility-scroll-status` | words |
| `accessibility-shows-large-content-viewer` | no value |
| `accessibility-sort-priority` | a number |
| `accessibility-text-content-type` | `plain`, `console`, `fileSystem`, `messaging`, `narrative`, `sourceCode`, `spreadsheet`, `wordProcessing` |
| `allowed-dynamic-range` | `standard`, `constrainedHigh`, `high` |
| `allows-tightening` | nothing, `true` or `false` |
| `allows-window-activation-events` | nothing, `true` or `false` |
| `arrangement-view-style` | `split`, `overlay`, `automatic` |
| `assistive-access-navigation-icon` | words |
| `background-extension-effect` | nothing, `true` or `false` |
| `background-style` | a colour |
| `badge-prominence` | `decreased`, `standard`, `increased` |
| `baseline-offset` | a number |
| `button-border-shape` | `automatic`, `capsule`, `roundedRectangle`, `circle` |
| `button-repeat-behavior` | `automatic`, `enabled`, `disabled` |
| `button-sizing` | `automatic`, `flexible`, `fitted` |
| `color-multiply` | a colour |
| `compositing-group` | no value |
| `container-background` | values in order, with `-` for Swift's own: a colour; then `navigation`, `navigationSplitView` |
| `container-corner-offset` | values in order, with `-` for Swift's own: `top`, `leading`, `bottom`, `trailing`, `all`, `horizontal`, `vertical`; then nothing, `true` or `false` |
| `control-group-style` | `palette`, `automatic`, `navigation`, `menu`, `compactMenu` |
| `date-picker-style` | `wheel`, `automatic`, `graphical`, `compact` |
| `default-adaptable-tab-bar-placement` | `automatic`, `tabBar`, `sidebar`, or nothing |
| `default-hover-effect` | `automatic`, `highlight`, `lift` |
| `default-tab-bar-placement` | `automatic`, `tabBar`, `sidebar` |
| `defers-system-gestures` | `top`, `leading`, `bottom`, `trailing`, `all`, `horizontal`, `vertical` |
| `delete-disabled` | nothing, `true` or `false` |
| `disclosure-group-style` | `automatic` |
| `drawing-group` | values in order, with `-` for Swift's own: nothing, `true` or `false`; then `nonLinear`, `linear`, `extendedLinear`, or nothing |
| `file-dialog-browser-options` | `enumeratePackages`, `includeHiddenFiles`, `displayFileExtensions` |
| `file-dialog-confirmation-label` | words |
| `file-dialog-customization-id` | words |
| `file-dialog-imports-unresolved-aliases` | nothing, `true` or `false` |
| `file-dialog-message` | words |
| `file-exporter-filename-label` | words |
| `find-disabled` | nothing, `true` or `false` |
| `flips-for-right-to-left-layout-direction` | nothing, `true` or `false` |
| `focus-effect-disabled` | nothing, `true` or `false` |
| `focusable` | values in order, with `-` for Swift's own: nothing, `true` or `false`; then `activate`, `edit`, `automatic` |
| `form-style` | `columns`, `grouped`, `automatic` |
| `gauge-style` | `accessoryCircularCapacity`, `linearCapacity`, `accessoryLinear`, `accessoryLinearCapacity`, `automatic`, `accessoryCircular` |
| `glass-effect-transition` | `matchedGeometry`, `materialize`, `identity` |
| `grid-cell-anchor` | `zero`, `center`, `leading`, `trailing`, `top`, `bottom`, `topLeading`, `topTrailing`, `bottomLeading`, `bottomTrailing` |
| `grid-cell-columns` | a whole number |
| `grid-cell-unsized-axes` | `horizontal`, `vertical` |
| `grid-column-alignment` | `leading`, `center`, `trailing`, `listRowSeparatorLeading`, `listRowSeparatorTrailing` |
| `group-box-style` | `automatic` |
| `hand-gesture-shortcut` | values in order, with `-` for Swift's own: `primaryAction`; then nothing, `true` or `false` |
| `header-prominence` | `standard`, `increased` |
| `hover-effect` | values in order, with `-` for Swift's own: `automatic`, `highlight`, `lift`, or nothing; then nothing, `true` or `false` |
| `hover-effect-disabled` | nothing, `true` or `false` |
| `image-scale` | `small`, `medium`, `large` |
| `index-view-style` | `page` |
| `inspector-column-width` | values in order, with `-` for Swift's own: a number, or nothing; then a number; then a number, or nothing |
| `interactive-dismiss-disabled` | nothing, `true` or `false` |
| `invalidatable-content` | nothing, `true` or `false` |
| `kerning` | a number |
| `label-icon-to-title-spacing` | a number |
| `label-reserved-icon-width` | a number |
| `label-style` | `automatic`, `iconOnly`, `titleAndIcon`, `titleOnly` |
| `labeled-content-style` | `automatic` |
| `labels-visibility` | `automatic`, `visible`, `hidden` |
| `layout-direction-behavior` | `fixed`, `mirrors` |
| `list-item-tint` | a colour |
| `list-row-separator-tint` | values in order, with `-` for Swift's own: a colour; then `top`, `bottom`, `all`, or nothing |
| `list-row-spacing` | a number |
| `list-section-index-visibility` | `automatic`, `visible`, `hidden` |
| `list-section-margins` | values in order, with `-` for Swift's own: `top`, `leading`, `bottom`, `trailing`, `all`, `horizontal`, `vertical`, or nothing; then a number |
| `list-section-separator` | values in order, with `-` for Swift's own: `automatic`, `visible`, `hidden`; then `top`, `bottom`, `all`, or nothing |
| `list-section-separator-tint` | values in order, with `-` for Swift's own: a colour; then `top`, `bottom`, `all`, or nothing |
| `list-section-spacing` | a number |
| `luminance-to-alpha` | no value |
| `material-active-appearance` | `automatic`, `active`, `matchWindow` |
| `menu-action-dismiss-behavior` | `automatic`, `enabled`, `disabled` |
| `menu-indicator` | `automatic`, `visible`, `hidden` |
| `menu-order` | `automatic`, `priority`, `fixed` |
| `menu-style` | `button`, `automatic` |
| `move-disabled` | nothing, `true` or `false` |
| `navigation-bar-back-button-hidden` | nothing, `true` or `false` |
| `navigation-bar-title-display-mode` | `automatic`, `inline`, `large` |
| `navigation-link-indicator-visibility` | `automatic`, `visible`, `hidden` |
| `navigation-split-view-column-width` | values in order, with `-` for Swift's own: a number, or nothing; then a number; then a number, or nothing |
| `navigation-split-view-style` | `balanced`, `prominentDetail`, `automatic` |
| `on-open-url` | nothing, `true` or `false` |
| `overlay-arrangement-edge` | `top`, `bottom` |
| `palette-selection-effect` | `automatic`, `custom` |
| `persistent-system-overlays` | `automatic`, `visible`, `hidden` |
| `position` | values in order, with `-` for Swift's own: a number, or nothing; then a number, or nothing |
| `preferred-color-scheme` | `light`, `dark` |
| `presentation-background` | a colour |
| `presentation-background-interaction` | `automatic`, `enabled`, `disabled` |
| `presentation-content-interaction` | `automatic`, `resizes`, `scrolls` |
| `presentation-corner-radius` | a number |
| `presentation-drag-indicator` | `automatic`, `visible`, `hidden` |
| `presentation-placement` | `automatic`, `leading`, `center`, `trailing` |
| `presentation-sizing` | `form`, `page`, `fitted`, `automatic` |
| `progress-view-style` | `linear`, `circular`, `automatic` |
| `replace-disabled` | nothing, `true` or `false` |
| `safe-area-padding` | values in order, with `-` for Swift's own: `top`, `leading`, `bottom`, `trailing`, `all`, `horizontal`, `vertical`, or nothing; then a number, or nothing |
| `scene-padding` | values in order, with `-` for Swift's own: `minimum`; then `top`, `leading`, `bottom`, `trailing`, `all`, `horizontal`, `vertical`, or nothing |
| `scroll-bounce-behavior` | values in order, with `-` for Swift's own: `automatic`, `always`, `basedOnSize`; then `horizontal`, `vertical`, or nothing |
| `scroll-clip-disabled` | nothing, `true` or `false` |
| `scroll-content-background` | `automatic`, `visible`, `hidden` |
| `scroll-disabled` | nothing, `true` or `false` |
| `scroll-edge-effect-hidden` | values in order, with `-` for Swift's own: nothing, `true` or `false`; then `top`, `leading`, `bottom`, `trailing`, `all`, `horizontal`, `vertical`, or nothing |
| `scroll-edge-effect-style` | values in order, with `-` for Swift's own: `automatic`, `hard`, `soft`; then `top`, `leading`, `bottom`, `trailing`, `all`, `horizontal`, `vertical` |
| `scroll-indicators-flash` | nothing, `true` or `false` |
| `search-completion` | words |
| `search-dictation-behavior` | `automatic` |
| `search-presentation-toolbar-behavior` | `automatic`, `avoidHidingContent` |
| `search-suggestions` | values in order, with `-` for Swift's own: `automatic`, `visible`, `hidden`; then `menu`, `content` |
| `search-toolbar-behavior` | `automatic`, `minimize` |
| `section-index-label` | words |
| `selection-disabled` | nothing, `true` or `false` |
| `slider-thumb-visibility` | `automatic`, `visible`, `hidden` |
| `speech-adjusted-pitch` | a number |
| `speech-always-includes-punctuation` | nothing, `true` or `false` |
| `speech-announcements-queued` | nothing, `true` or `false` |
| `speech-spells-out-characters` | nothing, `true` or `false` |
| `split-arrangement-fixed-layout-size` | values in order, with `-` for Swift's own: nothing, `true` or `false`; then nothing, `true` or `false` |
| `split-arrangement-layout-ratio` | values in order, with `-` for Swift's own: a number, or nothing; then a number, or nothing; then a number, or nothing; then a number, or nothing; then a number, or nothing; then a number, or nothing |
| `split-arrangement-layout-size` | values in order, with `-` for Swift's own: a number, or nothing; then a number, or nothing; then a number, or nothing; then a number, or nothing; then a number, or nothing; then a number, or nothing |
| `spring-loading-behavior` | `automatic`, `enabled`, `disabled` |
| `submit-scope` | nothing, `true` or `false` |
| `swipe-actions-container` | no value |
| `symbol-color-rendering-mode` | `flat`, `gradient` |
| `symbol-effects-removed` | nothing, `true` or `false` |
| `symbol-variable-value-mode` | `color`, `draw` |
| `symbol-variant` | `none`, `circle`, `square`, `rectangle`, `fill`, `slash` |
| `tab-bar-minimize-behavior` | `automatic`, `onScrollDown`, `onScrollUp`, `never` |
| `tab-view-search-activation` | `automatic`, `searchTabSelection` |
| `table-column-headers` | `automatic`, `visible`, `hidden` |
| `table-style` | `inset`, `automatic` |
| `text-editor-style` | `automatic`, `plain` |
| `text-field-style` | `automatic`, `bordered`, `plain` |
| `text-input-border-shape` | `automatic`, `capsule`, `roundedRectangle` |
| `text-input-formatting-control-visibility` | values in order, with `-` for Swift's own: `automatic`, `visible`, `hidden`; then `contextMenu`, `inputAssistant`, `all` |
| `text-scale` | values in order, with `-` for Swift's own: `secondary`; then nothing, `true` or `false` |
| `text-selection-affinity` | `automatic`, `upstream`, `downstream` |
| `toggle-style` | `button`, `automatic`, `switch` |
| `toolbar-background` | values in order, with `-` for Swift's own: a colour; then `automatic`, `bottomBar`, `navigationBar`, `tabBar`, `statusBar` |
| `toolbar-background-visibility` | values in order, with `-` for Swift's own: `automatic`, `visible`, `hidden`; then `automatic`, `bottomBar`, `navigationBar`, `tabBar`, `statusBar` |
| `toolbar-color-scheme` | values in order, with `-` for Swift's own: `light`, `dark`; then `automatic`, `bottomBar`, `navigationBar`, `tabBar`, `statusBar` |
| `toolbar-minimization-behavior` | values in order, with `-` for Swift's own: `automatic`, `onScrollDown`, `onScrollUp`, `never`; then `automatic`, `bottomBar`, `navigationBar`, `tabBar`, `statusBar` |
| `toolbar-minimization-restoration` | values in order, with `-` for Swift's own: `automatic`, `atScrollEdge`; then `automatic`, `bottomBar`, `navigationBar`, `tabBar`, `statusBar` |
| `toolbar-minimization-safe-area-adjustment` | values in order, with `-` for Swift's own: `automatic`, `enabled`, `disabled`; then `automatic`, `bottomBar`, `navigationBar`, `tabBar`, `statusBar` |
| `toolbar-role` | `automatic`, `navigationStack`, `browser`, `editor` |
| `toolbar-title-alignment` | `automatic`, `leading`, `center` |
| `toolbar-title-display-mode` | `automatic`, `large`, `inlineLarge`, `inline` |
| `toolbar-vertical-behavior` | `automatic`, `disabled` |
| `toolbar-vertical-compression-behavior` | `automatic`, `prefersToolbarItems`, `prefersTabBar` |
| `toolbar-visibility` | values in order, with `-` for Swift's own: `automatic`, `visible`, `hidden`; then `automatic`, `bottomBar`, `navigationBar`, `tabBar`, `statusBar` |
| `type-select-equivalent` | words |
| `typesetting-language` | values in order, with `-` for Swift's own: `automatic`; then nothing, `true` or `false` |
| `unredacted` | no value |
| `window-toolbar-full-screen-visibility` | `automatic` |
| `writing-direction` | `layoutBased`, `contentBased` |
| `writing-tools-affordance-visibility` | `automatic`, `visible`, `hidden` |
| `writing-tools-behavior` | `automatic`, `complete`, `limited`, `disabled` |

<!-- /styles -->

Colours are `tint`, `ink`, `muted`, `accent`, `surface`, `page`, `fill`, a system colour by its name, or `#RRGGBB`.
