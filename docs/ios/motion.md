# Motion, gestures and local state

Ruby says what should happen. SwiftUI runs it each frame, and calls `perform` once, when it ends. An element that names none of this costs nothing.

## Coming, going and changing

```ruby
stack do
  tasks.each_with_index do |task, place|
    card { text task.name }.keyed(task.id.to_s)
      .styled("enter", "fade leading").styled("leave", "fade scale").styled("stagger", place.to_s)
  end
end.styled("animate", "spring 0.5 0.2")
```

`animate` on what holds them animates every change in it: what is put in, moved or taken out. What stands beside it moves at once, so name it on what should move together. `keyed` says who each one is, and `row id:` does the same. In a `list` the rows move as iOS moves them, and `enter` and `leave` mean nothing.

| Style | Value |
|---|---|
| `animate` | `spring`, `bouncy`, `snappy`, `smooth`, `ease-in`, `ease-out`, `ease-in-out` or `linear`, then seconds, bounce, and `delay` with seconds: `spring 0.4 0.2 delay 0.1` |
| `enter`, `leave`, `appear` | `fade`, `scale`, `blur`, `top`, `bottom`, `leading`, `trailing`, several at once, or `none` |
| `stagger` | its place from 0, then the seconds between two: `3 0.08` |
| `content` | how what it says changes: `fade`, `number`, `number-down`, `interpolate` |

`enter` is for what is put into a screen that is on show. `appear` is for the first time it is seen. In a lazy `scroll` or `list` that can be again after it was scrolled far away.

## From one place to another

```ruby
row(id: photo.id.to_s, link: "photo", params: { "id" => photo.id.to_s }) { picture photo.url }.styled("opens", "zoom")
```

The screen grows out of the row and goes back into it, from iOS 18. Before that, and in a stack Rails pages open, it is pushed as usual.

`styled("matched", "hero")` on two elements of one screen makes the second grow out of the first. While both are on show, give one of them `hero follow`.

## Scrolling, loops, symbols and haptics

```ruby
card { text "Hi" }.styled("scroll-effect", "fade scale")
picture("/hill.jpg").styled("parallax", "40")
text("Live").styled("phases", "opacity 1; opacity 0.4").styled("animate", "ease-in-out 0.8")
image("bell").styled("keyframes", "0.1 rotate 15; 0.1 rotate -15; 0.1 rotate 0").styled("trigger", unread.to_s)
image("heart.fill").styled("symbol-change", "bounce").styled("haptic", "success").styled("trigger", liked.to_s)
```

A phase or a frame lists `scale`, `opacity`, `rotate`, `x`, `y` and `blur`. `phases` go round. `keyframes` run each time `trigger` changes, and `keyframes-loop` without end. Without a `trigger` they follow what the element says. `$` and a local's name makes the local the trigger.

## Gestures

```ruby
card { text person.name }
  .keyed(person.id.to_s)
  .on_swipe_away("skip", edge: "leading", args: { "id" => person.id.to_s }, label: "Skip")
  .on_swipe_away("keep", edge: "trailing", args: { "id" => person.id.to_s }, label: "Keep")
```

| Method | When it performs | In `values` |
|---|---|---|
| `on_drag(action, axis:, threshold:)` | let go beyond `threshold` points. It springs back. `axis` is `horizontal`, `vertical` or `any` | `x`, `y`, `edge` |
| `on_swipe_away(action, edge:, threshold:)` | it has left by `leading`, `trailing`, `top` or `bottom`. One call an edge | `edge` |
| `on_hold(action, seconds:)` | held that long | |
| `on_pinch(action, least:, most:)` | the fingers leave | `scale` |
| `on_turn(action)` | the fingers leave | `degrees` |
| `on_taps(action, count:)` | tapped so often. `styled("tap")` beside it answers to one | |
| `on_pull(action)` | a `scroll` or a `list` is pulled, in place of `refreshable`. The app syncs after it | |
| `drag_order(action:, axis:) { }` | outside a list, a child held and moved is let go | `order` in `args`, as for `reorderable` |

All take `args:` and all but `drag_order` a `label:`. All except `on_pull` and `drag_order` also accept `priority: "high"` to attach via SwiftUI's `highPriorityGesture`. A card that Ruby keeps comes back after a moment. Give each card `keyed`. A pinch and a turn go back to rest: what lasts is what Ruby draws next.

A drag begins only along its axis, so what scrolls around it still scrolls. On rows of a `list` use `swipe`, `refreshable` and `reorderable`: these gestures would fight the list's own. A `pages` or `carousel` takes sideways drags for itself.

## Local state

A value the view keeps, by name. Writing and reading it calls no Ruby.

```ruby
local_value "tab", "0"
picker("tab", style: "segmented") { option "Open", "0"; option "Done", "1" }
text("Open ones").styled("shown", "tab 0")
text("Done ones").styled("shown", "tab 1").styled("enter", "fade")

button "More", action: local_toggle("open")
text("The small print").styled("shown", "open")
image("chevron.down").styled("when", "open true rotate 180").styled("animate", "snappy")

field "note", label: "Note"
local_text "note", shows: "left", limit: "280", after: " left"

carousel("page", height: "220", peek: "24") { photos.each { |photo| picture(photo.url).keyed(photo.id.to_s) } }
carousel_dots "page", photos.size.to_s
```

| Writes it | Reads it |
|---|---|
| `local_set(name, value)`, `local_toggle(name)`, `local_step(name, by, least, most)`: actions, for anything that takes one | `styled("shown", "tab 1")`, or `tab !1`, or a name alone for `true` |
| a control of that name with no `action` | `styled("when", "tab 1 color tint else muted")` |
| `carousel(name)`, `carousel_dots(name, count)` | `local_text(name, shows:)`: `value`, `length`, or `left` of a `limit` |
| `disclosure(label, name:)` | `styled("trigger", "$tab")` |

- A local lasts while its screen is on show. A screen opened again begins afresh.
- When Ruby declares another first value than last time, that one wins.
- Locals reach `perform` in `values`. What is typed wins over a local of its name.
- A `field` is never a local: it shows what is typed, or what Ruby gave it, and what is typed is forgotten once it is sent. A `local_text` of its name reads what is typed, and otherwise the local, so give `local_value` the same first value as the field.
- A control with an `action` is Ruby's, and is no local.
- `when` needs an `else` for `color`, `background`, `tint`, `border`, `font`, `weight`, `width` and `height`. `zoom`, `opacity`, `rotate`, `rotate-3d`, `offset-x`, `offset-y`, `blur`, `saturation`, `contrast`, `brightness`, `grayscale`, `hue`, `padding` and `corner` have a resting value, such as 1 for `zoom`. No other style can be swapped. The local's own value is one word there.
- A name holds no space.

An app older than this sends `local_` actions to Ruby's `perform`, as any other, and forgets what was typed.

## For everyone

With Reduce Motion what enters, leaves and appears fades, and what appears does not wait for a `delay`. The rest of what is above stands still, and a card fades where it would have flown. A finger is still followed. Each gesture is also an action VoiceOver offers, by its `label` or else its action's name. A pinch answers to VoiceOver's zoom. `carousel_dots` is adjustable. An element with gestures is read as one, unless it holds a control or what scrolls.

## Misspelt

[Styles](elements.md) lists every name and value. In development a wrong one is in the log, once, with its line:

```
[instant_record] styled("opacty") is no style this version knows. Did you mean "opacity"? (app/screens/home_screen.rb:12)
```

The table is `lib/instant_record/native/vocabulary.rb`. The phone does not hold it.
