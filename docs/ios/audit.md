# What iOS offers, and how you reach it

How common iOS design patterns are reached from this package, and why. Every View type, modifier and framework of the SDK, with how each is reached, is in [coverage](coverage.md), which `bundle exec rake native:audit` writes from the installed SDK and `native/ios/coverage.yml`.

- **Built in**: use it from Ruby or a page now. Coverage calls it covered.
- **Add**: a few lines with `capabilities.add`. It answers with values.
- **View**: a SwiftUI view you register. It draws.
- **Target**: needs an extension target of its own. The generator writes one for widgets.
- **Entitlement**: as Add or View, and the app must carry an entitlement, which Apple grants for some only when asked.

## Design patterns

| Pattern | How |
|---|---|
| Tabs, sidebar on iPad | Built in |
| Navigation stack, sheets, sheet detents | Built in |
| Lists, sections, swipe actions, pull to refresh | Built in |
| Menus, toolbars, title menu, floating button, toast | Built in |
| Toggle, slider, stepper, picker, date, colour | Built in |
| Grid, cards, paged views, horizontal scroll, disclosure | Built in |
| Progress, gauge, badge | Built in |
| Charts: bar, line, area, point, pie | Built in |
| Maps with pins | Built in |
| Picture, video, share sheet | Built in |
| Confirmations | Built in, from `confirm` in a Ruby screen or a page |
| Alerts | Built in, from `alert` in a Ruby screen or a page |
| Offline, errors, retry, conflicts | Built in |
| Dark mode, Dynamic Type, VoiceOver labels and chart audio graphs | Built in |
| Search field and search in the bar, context menu, popover, dragging out and dropping in | Built in |
| Two panes side by side, split navigation, inspector, full-screen cover | Built in |
| Sortable and selectable tables | Built in |
| Multiple windows | View |
| Matched and zoom transitions, springs, phases, key frames, scroll effects, haptics | Built in: [motion](motion.md) |
| Drag, swipe away, hold, pinch, turn, reorder outside a list | Built in |
| State that lives in the view | Built in |
| Shaders, custom layouts, text renderers | View |
| Onboarding tips | View (TipKit) |

## Frameworks

[Coverage](coverage.md#frameworks) has each by name. They follow one rule: what answers is Add, what draws is View, what runs outside the app is Target. Underscored entries are overlays of two frameworks and have no use alone.

## Widgets

Built in: a widget is a short Ruby class, drawn from a snapshot by a process of its own. [Widgets](widgets.md) has the gallery.

## Why not every API by name

Objective-C methods could be called by name at run time. It was considered and not built. Newer frameworks are Swift only and cannot be reached that way, a server's page would be able to call anything, and Apple reviews for code that reaches undeclared APIs.
