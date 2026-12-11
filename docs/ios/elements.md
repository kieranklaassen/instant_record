# Styles on anything

Any element takes SwiftUI's modifiers, in the order you write them:

```ruby
text("Total").styled("font", "title2").styled("weight", "semibold").styled("color", "muted")
card { text "Hi" }.styled("padding", "8").styled("shadow", "6")
```

A name the app does not know does nothing, so newer Ruby is drawn by an older app. In development a name or a value that is not below is told of in the log, once, with the line that wrote it. [Motion](motion.md) has the motion styles, gestures and locals by example.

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
| `case` | `upper`, `lower` |
| `monospaced` | no value |
| `selectable` | no value |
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

### Look

| Name | Value |
|---|---|
| `color` | a colour |
| `background` | a colour |
| `tint` | a colour, or nothing |
| `border` | a colour, or nothing |
| `corner` | a number, or nothing |
| `shadow` | a number, or nothing |
| `blur` | a number, or nothing |
| `opacity` | a number |
| `glass` | no value |
| `material` | no value |
| `clip` | `capsule`, `circle`, or nothing |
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
| `rendering` | `hierarchical`, `palette`, `multicolor`, `monochrome` |

### Behaviour

| Name | Value |
|---|---|
| `tap` | an action's name |
| `long-press` | an action's name |
| `button` | `prominent`, `bordered`, `plain`, `glass`, `glass-prominent`, `borderless` |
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
| `symbol` | without end: `pulse`, `variable`, `bounce`, `wiggle`, `rotate`, `breathe` |
| `symbol-change` | each time `trigger` changes: `pulse`, `variable`, `bounce`, `wiggle`, `rotate`, `breathe` |
| `haptic` | each time `trigger` changes: `success`, `warning`, `error`, `selection`, `impact`, `light`, `heavy`, `increase`, `decrease`, `alignment` |
| `trigger` | or `$` and a local's name: words, or nothing |
| `shown` | a local's name, then the value it must have, or `!` and one it must not |
| `when` | a local's name, its value, a style and its value, and `else` with another |
| `glass-id` | in a `glass_group`, from iOS 26: words |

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
| `draggable` | words |
| `subtitle` | words |
| `scheme` | `dark`, `light` |
| `safe` | no value |
| `redacted` | no value |
| `private` | no value |

<!-- /styles -->

Colours are `tint`, `ink`, `muted`, `accent`, `surface`, `page`, `fill`, a system colour by its name, or `#RRGGBB`.
