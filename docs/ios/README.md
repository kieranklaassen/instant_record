# iOS guides

There are three ways to put a Rails app on an iPhone with InstantRecord. They mix freely in one app.

| | Ruby screens | SwiftUI views | Rails pages |
|---|---|---|---|
| You write | Ruby in `app/screens` | SwiftUI, fed typed props from Ruby | HTML, with native helpers |
| Drawn by | stock iOS controls | your view | a web view under native tabs and bars |
| Data | the phone's own SQLite | the phone's own SQLite, through Ruby | the phone's own SQLite, or your server |
| Works offline | yes | yes | yes, those compiled in (`local_first`) |
| A change ships with | an App Store build | an App Store build | a deploy, for those the server draws |
| Needs the compiled library | yes | for props from Ruby, yes | to work offline |
| Guide | [Ruby screens](ruby-screens.md) | [SwiftUI views](swiftui-views.md) | [Rails pages](rails-pages.md) |

Start with Rails pages when you want to ship often. Write a Ruby screen where a list must open at once and work offline. Write SwiftUI where a view needs to draw each frame itself, or more of a device feature than Ruby reaches. [Mixing the three](mixing.md) explains how each opens the others.

[Kinds of app](kinds.md): all native or mixed, with a server or without.

1. [Getting started](getting-started.md): from a Rails app to a running simulator
2. [Ruby screens](ruby-screens.md): the Ruby DSL, [styles on anything](elements.md), and [motion, gestures and local state](motion.md)
3. [SwiftUI views](swiftui-views.md): props and actions, typed
4. [Rails pages](rails-pages.md): native tabs, bars, buttons and menus from HTML
5. [Mixing the three](mixing.md): tabs, links and embedding
6. [The device](capabilities.md): sound, haptics, location and any other API
7. [iPhone, iPad, Mac and iPhone Duo](platforms.md)
8. [Widgets](widgets.md): the home and lock screen, in Ruby
9. [How a write stands](../guides/write-status.md): waiting, accepted or sent back, and what to do about it
10. [Updates without an app build](updates.md)
11. [Audit](audit.md): iOS's patterns, and how you reach each
12. [Coverage](coverage.md): every view, modifier and framework of the SDK, and what covers it
13. [Proof](proof.md): what was run in the simulator and on the Mac, when, and what was not

[native/ios/README.md](../../native/ios/README.md) is the reference for the renderer, themes, sync and the demo app, which is Todo, Chat, Assistant, Auth and the Inbox in Ruby screens.
