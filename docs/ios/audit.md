# What iOS offers, and how you reach it

How common iOS design patterns are reached from this package, and why. Every View type, modifier and framework of the SDK, with how each is reached, is in [coverage](coverage.md), which `bundle exec rake native:audit` writes from the installed SDK and `native/ios/coverage.yml`.

- **Built in**: use it from Ruby or a page now. Coverage calls it covered.
- **Add**: a few lines with `capabilities.add`. It answers with values.
- **View**: a SwiftUI view you register. It draws.
- **Target**: needs an extension target of its own. The generator writes none yet.
- **Entitlement**: as Add or View, and the app must carry an entitlement, which Apple grants for some only when asked.

## Design patterns

| Pattern | How |
|---|---|
| Tabs, sidebar on iPad | Built in |
| Navigation stack, sheets | Built in |
| Lists, sections, swipe actions, pull to refresh | Built in |
| Menus, toolbars, title menu, floating button, toast | Built in |
| Toggle, slider, stepper, picker, date, colour | Built in |
| Grid, cards, paged views, horizontal scroll, disclosure | Built in |
| Progress, gauge, badge | Built in |
| Charts: bar, line, area, point, pie | Built in |
| Maps with pins | Built in |
| Picture, video, share sheet | Built in |
| Confirmations | Built in, from `confirm` in a Ruby screen or a page |
| Alerts | Built in, from a page |
| Offline, errors, retry, conflicts | Built in |
| Dark mode, Dynamic Type, VoiceOver labels | Built in |
| Search field in the screen, context menu, popover, dragging out | Built in |
| Two panes side by side | Built in |
| Search in the bar, dropping in, full-screen cover, a Ruby sheet's detents | View |
| Split navigation, inspector, multiple windows | View |
| Hero and zoom transitions, custom animation | View |
| Onboarding tips | View (TipKit) |

## Frameworks

[Coverage](coverage.md#frameworks) has each by name. They follow one rule: what answers is Add, what draws is View, what runs outside the app is Target. Underscored entries are overlays of two frameworks and have no use alone.

## Widgets

None yet. A widget is another process. It cannot load the compiled Ruby library in the memory iOS gives it, and it cannot share the app's SQLite file safely while the app writes to it. So it must be drawn from a snapshot: Ruby describes it with the elements above, the app writes the JSON to a shared App Group, and one generic extension draws it. With that, a hundred widgets are a hundred short Ruby files. It needs an App Group, a second target in the generated project, and a signing team.

## Why not every API by name

Objective-C methods could be called by name at run time. It was considered and not built. Newer frameworks are Swift only and cannot be reached that way, a server's page would be able to call anything, and Apple reviews for code that reaches undeclared APIs.
