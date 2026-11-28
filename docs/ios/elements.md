# Styles on anything

Any element takes SwiftUI's modifiers, in the order you write them:

```ruby
text("Total").styled("font", "title2").styled("weight", "semibold").styled("color", "muted")
card { text "Hi" }.styled("padding", "8").styled("shadow", "6")
```

A name the app does not know does nothing, so newer Ruby is drawn by an older app.

| About | Names |
|---|---|
| Text | `font`, `weight`, `design`, `bold`, `italic`, `underline`, `strike`, `lines`, `align`, `tracking`, `case`, `monospaced`, `selectable`, `scale`, `truncate`, `line-spacing`, `font-width`, `type-size` |
| Room | `padding` (`-x`, `-y`, `-top`, `-bottom`), `width`, `height`, `max-width`, `fill`, `fill-width`, `fill-height`, `fixed`, `ratio`, `offset-x`, `offset-y`, `priority`, `z` |
| Look | `color`, `background`, `tint`, `corner`, `border`, `shadow`, `opacity`, `blur`, `glass`, `material`, `clip`, `saturation`, `contrast`, `brightness`, `grayscale`, `hue`, `invert`, `blend`, `gradient` |
| Behaviour | `tap`, `long-press` (an action's name), `button`, `size`, `disabled`, `hidden`, `keyboard`, `help`, `rotate`, `rotate-3d`, `zoom`, `animate`, `number`, `symbol`, `rendering` |
| Lists | `separator`, `row-background`, `insets`, `list`, `indicators`, `snap`, `labels`, `badge` |
| Spoken | `label`, `hint`, `value`, `heading`, `decorative`, `id` |
| Typing | `content-type`, `autocorrect`, `submit`, `dismiss-keyboard`, `shortcut` |
| Other | `anchor`, `draggable`, `subtitle`, `scheme`, `safe`, `redacted`, `private` |

Colours are `tint`, `ink`, `muted`, `accent`, `surface`, `page`, `fill`, a system colour by its name, or `#RRGGBB`.
