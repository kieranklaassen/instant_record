# Ruby screens

A screen is one Ruby class in `app/screens`. It runs on the phone, reads your models from the phone's SQLite, and is drawn with stock iOS controls.

```ruby
# app/screens/catalog_screen.rb
class CatalogScreen < InstantRecord::Native::Screen
  def body
    navigation title: "Catalog" do
      list refreshable: true do
        Product.order(:name).each do |product|
          row id: product.id, link: "product", params: { "id" => product.id.to_s } do
            text product.name, style: "headline"
            text product.summary, tone: "secondary", lines: 2
            swipe "Save", action: "save", args: { "id" => product.id.to_s }
          end
        end
      end
    end
  end

  def perform(action, args, values)
    case action
    when "save" then Product.find(args.fetch("id", "")).update!(saved: true)
    end
  end
end
```

`body` describes the screen. `perform` answers taps. The write is local and syncs afterwards, so it works offline.

## Elements

| Method | Draws |
|---|---|
| `navigation title:` | the bar and its title |
| `list`, `section` (with optional `section_actions` from iOS 18), `row` | a list, its sections and header actions, its rows |
| `stack`, `spacer` | things side by side or one under another |
| `text`, `date`, `image` | words, a moment, an icon |
| `button`, `item`, `swipe` | a button, a menu's line, a row's swipe action |
| `toolbar`, `content_toolbar`, `toolbar_overflow_menu`, `bottom`, `safe_area_bar` (`edge:`, `alignment:`, `spacing:`), `field`, `search_bar` | bar buttons, `tab_view` sidebar content toolbar items (iOS 18.4+; no-op on macOS and non-sidebar contexts), navigation bar overflow menu items (iOS 27+), a pinned bar, an edge safe-area bar (`.safeAreaBar` from iOS 26, `.safeAreaInset` before), a text box, a navigation search bar |
| `tab_view` (with optional `customization:`) with `tab`, `tab_sidebar_header`, `tab_sidebar_footer`, `tab_sidebar_bottom_bar`, `tab_bottom_accessory`, `tab_bar` (with `room:`), `content_toolbar` | the system's tab bar under the whole app, each tab a navigation stack of its own, with optional persisted tab customization (`.tabViewCustomization` via `@AppStorage` on iOS 18+ / macOS 15+), sidebar chrome (iOS 18+, adapting to a sidebar when configured), sidebar content toolbar (iOS 18.4+; no-op on macOS and non-sidebar contexts), bottom accessory (iOS 26+), and a bar of your own in the place of the system's, over the first page of each tab |
| `more` | the next page of a long list |
| `toggle`, `slider`, `stepper`, `picker`, `date_picker`, `color_picker` | controls |
| `progress`, `gauge`, `labeled`, `divider` | how far, how full, words with an icon, a line |
| `picture`, `video`, `model_3d`, `share_link` | media by URL: an image, a film, a USDZ, a share button |
| `chart` (with optional `title:`, `summary:`, `x_label:`, `y_label:` for VoiceOver Audio Graphs) with `point`, `map_view` with `pin` | a chart, a map |
| `scroll` (with optional `to:` target id), `grid`, `card`, `pages`, `disclosure`, `outline` with `outline_branch` | arrangements outside a list |
| `secure_field`, `text_editor`, `search_field`, `days_picker`, `star_rating`, `photo_picker`, `signature_pad`, `paste_button`, `copy_button` | more controls |
| `confirm`, `alert` (with optional `suppress:` local and `suppress_label:`), `popover`, `full_screen`, `inspector` (with `presented:` local and `inspector_content`), `context_menu` with `held_content` and `held_menu`, `reorderable` | asking, alerting, showing, inspecting, holding, dragging |
| `empty_state`, `notice_banner`, `skeleton`, `chip`, `avatar_image`, `qr_code`, `audio_player`, `clock_text`, `countdown`, `labeled_value`, `web_link` | small ready-made parts |
| `group_box`, `settings_form`, `control_group`, `layers`, `data_table` (static `Grid` by default, or native sortable/selectable SwiftUI `Table` with `table_column`, `selection:`, `multiple:`, `sort:`, `sort_order:`, `sortable:`, `action:`, `sort_action:`, `height:`) with `table_line`, `two_panes`, `split_navigation` (with `split_sidebar`, optional `split_content`, and `split_detail`), `first_that_fits` (with `axis: "horizontal"` for words on a button or on one line), `shape_view`, `gradient`, `mesh_gradient`, `canvas` (with `canvas_rect`, `canvas_oval`, `canvas_line`, `canvas_path`), `path_shape` | more arrangements and vector drawing (`shape_view "concentric"` from iOS 26, `mesh_gradient` from iOS 18, `two_panes` `ArrangementView` from iOS 27.1; each falls back cleanly before) |
| `write_standing` | [how a record's write stands](../guides/write-status.md), with Amend, Retry and Let go |
| `glass_group` | things `styled("glass")`, drawn as one piece of glass from iOS 26 |
| `phase_animator`, `keyframe_animator` | declarative SwiftUI `PhaseAnimator` (`phases:`, `trigger:`, `duration:`, `animation:`) and `KeyframeAnimator` (`keyframes:`, `trigger:`, `repeating:`) containers respecting Reduce Motion |
| `accessibility_children`, `accessibility_representation` (with `accessibility_content`) | custom `.accessibilityChildren` and `.accessibilityRepresentation` views alongside visual content |
| `local_value`, `local_text`, `carousel`, `carousel_dots`, `drag_order` | [state the view keeps](motion.md#local-state), pages and an order under a finger |
| `edit_button`, `rename_button` | in a toolbar (or `context_menu`), the system's Edit for `reorderable` rows and Rename for `styled("on-rename", ...)` |
| `swift` | one of your [SwiftUI views](swiftui-views.md) |
| `web` | one of your [Rails pages](rails-pages.md), in the room that is left: beside a list, not in one |

A control keeps its value by `name` until the next action, and `perform` reads it in `values`. With an `action` it is performed at once. Amounts are strings:

```ruby
slider "volume", value: "0.5", min: "0", max: "1", action: "set_volume"
picker "sort", value: "new", style: "segmented" do
  option "Newest", "new"
  option "Oldest", "old"
end
chart style: "line" do
  days.each { |day| point day.name, day.total.to_s }
end
```

## Modifiers

Any element takes SwiftUI's modifiers by `styled`, in order. [Styles](elements.md) has every name and its values, and [motion](motion.md) what moves.

```ruby
field("mail", label: "Email").styled("content-type", "email").styled("autocorrect", "false").styled("submit", "send")
text("Total").styled("font-width", "condensed").styled("type-size", "xxLarge")
button("Save", action: "save").styled("shortcut", "s")
scroll { messages }.styled("anchor", "bottom").styled("dismiss-keyboard")
```

| Name | Value |
|---|---|
| `content-type` | `name`, `username`, `password`, `new-password`, `code`, `email`, `phone`, `url`, `organization`, `address`, `city`, `postcode`, `country` |
| `autocorrect` | `false` |
| `submit` | `done`, `go`, `send`, `join`, `route`, `search`, `next`, `continue` |
| `shortcut` | one character, pressed with Command, or `return` or `escape` |
| `line-spacing` | points |
| `font-width` | `compressed`, `condensed`, `expanded` |
| `type-size` | the largest the text may grow: `small` to `xxxLarge`, `accessibility1` to `accessibility3` |
| `anchor` | where what scrolls starts: `top`, `bottom`, `leading`, `trailing` |
| `dismiss-keyboard` | `interactively`, `immediately`, `never` |
| `draggable` | the text a drag carries |
| `on-drag` | non-empty plain-text payload for an `NSItemProvider`-backed drag |
| `on-drop` | `<action>` or `$<local>; <action>` accepting dropped plain text via `NSItemProvider` (passes `text`, JSON `items`, and `count` in `values`; pairs with `on-drag`) |
| `drop-destination` | an action performed when dragged text is dropped onto the view (passes `text`, JSON `items`, `count`, `x`, `y` in `values`) |
| `file-dialog-directory` | `documents`, `caches`, or `temporary` for the default directory of file dialogs |
| `dismissal-confirmation` | `<title>; $<presented>; <confirm-label>; <action>` to confirm before dismissing when the boolean local is `"true"` (from iOS 27 / macOS 15) |
| `cuttable` | text to cut to the clipboard, optionally followed by `;` and an action (passes `text` in `values`, from iOS 27 / macOS 13) |
| `paste-destination` | an action performed when text is pasted onto the view (passes `text`, JSON `items`, `count` in `values`, from iOS 27 / macOS 13) |
| `on-appear`, `on-disappear`, `on-rename` | an action performed when the view appears, disappears, or a `rename_button` fires |
| `on-task` | an action performed as a SwiftUI `.task`, or `<id>; <action>` to re-run when the id changes |
| `on-change` | `<local> <action>` or `<local>; <action>` to observe a local value and run an action when it changes (passes `<local>`, `value`, `old` in `values`) |
| `on-scroll-visibility` | `<action>` or `<threshold> <action>` (threshold in `0`..`1`, default `0.5`) to fire when a scrolled view crosses visibility (passes `visible` = `"true"`/`"false"`, from iOS 18) |
| `on-scroll-target-visibility` | `<action>` or `<threshold> <action>` (threshold in `0`..`1`, default `0.5`) to report visible scroll target IDs (`ids` JSON array, `count`, from iOS 18) |
| `on-scroll-phase` | `<action>` (passes `old` and `phase` = `idle`, `tracking`, `interacting`, `decelerating`, `animating`) or `$local` to track scroll phase, from iOS 18 |
| `on-scroll-geometry` | an action performed when quantized scroll geometry changes (passes `x`, `y`, `width`, `height`, `content_width`, `content_height`, from iOS 18) |
| `on-geometry` | an action performed when the view's quantized size changes (passes `width`, `height`, and `old_width`/`old_height` on resize) |
| `on-interactive-resize` | `<action>` (passes `resizing` = `"true"`/`"false"`), `<start>; <end>`, or `$local` to track interactive resizing (from iOS 26 / macOS 26) |
| `on-pencil-double-tap` | an action performed on Apple Pencil double-tap (passes `x`, `y` when hovering, from iOS 17.5 / macOS 14.5) |
| `on-pencil-squeeze` | an action performed on Apple Pencil squeeze (`phase` = `active`, `ended`, or `failed`, plus `x`, `y` when hovering, from iOS 17.5 / macOS 14.5) |
| `on-hover` | an action on pointer enter, two separated by `;` for enter and leave, or `$local` to track hover state in a local |
| `on-continuous-hover` | an action performed on continuous pointer hover updates (`phase` = `active` with `x`/`y`, or `ended`) |
| `focused` | `<local>` (`"true"`/`"false"`) or `<local>=<value>` for two-way focus binding with local state |
| `default-focus` | nothing, `true`, `false`, `<local>`, or `<local>=<value>` to set default focus (and optionally sync with local state) |
| `accessibility-focused` | `<local>` (`"true"`/`"false"`) or `<local>=<value>` for two-way assistive focus binding with local state |
| `accessibility-default-focus` | nothing, `true`, `false`, `<local>`, or `<local>=<value>` to set default assistive focus (from iOS 26 / macOS 26) |
| `search-focused` | `<local>` (`"true"`/`"false"`) or `<local>=<value>` for two-way search bar focus binding (from iOS 18) |
| `search-scopes` | `<local>; <scope1>, <scope2>, ...` (each `<label>` or `<value>=<label>`) to show search bar scope buttons synced with local state |
| `find-navigator` | `<local>` (`"true"`/`"false"`) for two-way find navigator presentation (from iOS 16, macOS 26) |
| `coordinate-space` | a non-empty name to attach a named coordinate space to the view |
| `alignment-guide` | `<guide> <offset>` (`leading`, `center`, `trailing`, `top`, `center-y`, `bottom`, `first-text-baseline`, or `last-text-baseline` plus a finite offset) |
| `on-key-press` | a key (`return`, `escape`, `space`, `tab`, `delete`, `up`, `down`, `left`, `right`, or one character) and an action (pair with `styled("focusable", "true automatic")` on non-interactive views) |
| `input-labels` | comma-separated spoken names for Voice Control |
| `custom-content` | `Label: Value` detail VoiceOver reads on demand |
| `accessibility-scroll-action` | an action performed on assistive scroll gestures (passes `edge` = `top`, `bottom`, `leading`, or `trailing`) |
| `accessibility-linked-group` | a non-empty identifier linking related accessibility elements within the screen's shared namespace |
| `accessibility-rotor-entry` | a non-empty identifier marking an accessibility rotor target in the screen's shared namespace |
| `accessibility-rotor` | `<label>; <entry1>, <entry2>, ...` (each `<id>` or `<id>: <entryLabel>`) adding a custom accessibility rotor targeting `accessibility-rotor-entry` views |
| `glass-union` | an identifier joining glass views into one shape inside a `glass_group`, from iOS 26 |
| `transform` | six numbers (`a b c d tx ty`) for a 2D affine transform |
| `projection` | six numbers (`a b c d tx ty`) for a 2D affine projection or sixteen numbers (`m11`..`m44`) for a 3D projection matrix |
| `navigation-document` | on `navigation`, an `http` or `https` URL for sharing and drag-and-drop |
| `user-activity` | a reverse-DNS `NSUserActivity` type with an optional title after a space |
| `on-continue-user-activity` | a reverse-DNS `NSUserActivity` type and an action to run when continuing an incoming activity |
| `external-events` | comma-separated `preferring` patterns, optionally followed by `;` and comma-separated `allowing` patterns (defaults to `preferring`) |
| `subtitle` | on `navigation`, the words under its title, from iOS 26 |

## Where a link goes

`link:` on a row, and `link:` and `sheet:` on a button or a menu item, take an address of any of the three kinds:

```ruby
row link: "product", params: { "id" => product.id.to_s }   # a Ruby screen
row link: "swift:MapView", params: { "at" => shop.place }  # a SwiftUI view
row link: "page:/orders/#{order.id}"                       # a Rails page
```

`replace:`, on a button or a menu item, puts a Ruby screen in the first screen's place instead of over this one. Nothing is left under it to go back to. Use it where the next screen keeps its data in another database, as another account's does. In a screen that was opened over the first, it takes that screen's place: the next step of a lesson, with the list still under it. The old screen stays on show until the new one is drawn.

## Testing

A screen is plain Ruby, so a test needs no simulator:

```ruby
tree = JSON.parse(CatalogScreen.new.json)
```

## Keep to plain Ruby

The phone's compiler has no `method_missing`, `instance_eval` or `send` to a computed name. `params:` and `args:` hold strings only, so write `product.id.to_s`.
