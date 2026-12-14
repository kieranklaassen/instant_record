# Ruby screens on iPhone

The guides, and the other two ways to make an app (SwiftUI views and Rails
pages with native bars), are in [docs/ios](../../docs/ios/README.md). This is
the reference for the renderer, sync and the demo app.

A Rails app's screens, written in Ruby, drawn with stock iOS controls. The
app's models, its sync client and its screens are compiled to a C library
that runs inside the app. `InstantRecordNative` is a Swift package with no
dependencies: it runs that library, decodes each screen's JSON and draws it.
`Inbox` is the demo site as an app: Todo, Chat, Assistant, Auth and the Inbox.

## Your own app

In a Rails app that uses InstantRecord, with screens in `app/screens` and the
toolchain `compiled/README.md` describes:

```sh
bin/rails generate instant_record:ios Shop --screen catalog
bin/rails "instant_record:native[iphonesimulator]"
xcodebuild -project native/ios/Shop/Shop.xcodeproj -scheme Shop -destination 'platform=iOS Simulator,name=iPhone 17' build
```

The generator writes a thin app in `native/ios/Shop`: the first screen's
name, the server's address, and the Xcode project. The project file is
generated from the Swift files in the folder. After adding one, run the
generator again with `--force`. `XcodeProject.new(packages: { "Maps" =>
"../../maps" })` links another Swift package by its path from the app's
folder.

## The demo app

```sh
ruby compiled/pipeline/build_native.rb iphonesimulator
cd demo && bin/rails db:prepare && bundle exec falcon serve --bind http://localhost:3000
cd native/ios/Inbox
xcodebuild -project Inbox.xcodeproj -scheme Inbox -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath build build
xcrun simctl boot "iPhone 17"
xcrun simctl install booted build/Build/Products/Debug-iphonesimulator/Inbox.app
xcrun simctl launch booted dev.instantrecord.Inbox -server http://localhost:3000
```

It opens on the list of demos (`demo/app/screens/demos_screen.rb`). Todo,
Chat, Assistant and Auth share one database and open over that list. Each
teammate's inbox has a database of its own, so it takes the list's place, and
its Demos button leads back. `-screen mailbox` starts in the inbox.

`InboxApp.swift` lists the launch arguments: the member and inbox, a token,
the dev mode, the sync timer and a reset. The server, member, inbox and
token are kept in the app's settings, so the app opened again from the home
screen, with no arguments, asks the same server. Launch it with other
values to change them. `-reset YES` empties the local databases, signs out
and makes the phone a new visitor. The token is kept as a plain setting,
which is enough for a demo token. `ruby native/ios/Inbox/project.rb` writes
`Inbox.xcodeproj` again.

## A screen

A screen is one Ruby class in `app/screens`. `mailbox_screen.rb` is the
screen named `mailbox`. It is opened with named params, draws itself in
`body`, and answers taps in `perform`.

```ruby
class MailboxScreen < InstantRecord::Native::Screen
  def body
    navigation title: param("inbox").capitalize do
      list refreshable: true do
        messages.each do |entry|
          row id: entry.id, link: "thread", params: { "inbox" => param("inbox"), "thread" => entry.id.to_s } do
            stack "horizontal" do
              text entry.author, style: "headline", lines: 1
              spacer
              date entry.created_at.utc.iso8601(6), style: "caption", tone: "secondary"
            end
            text entry.subject.to_s, lines: 1
            swipe "Archive", action: "archive", args: { "id" => entry.id.to_s }, role: "destructive", image: "archive"
          end
        end
        more "older:#{param("inbox")}", query: below(messages.last) if older?
      end
      toolbar do
        button "View", image: "filter", position: "trailing" do
          item "Unread", replace: "mailbox", params: { "inbox" => param("inbox"), "filter" => "unread" }
          item "Mark as read", action: "read_all"
        end
      end
    end
  end

  def perform(action, args, values)
    case action
    when "archive" then archive(args.fetch("id", ""))
    when "read_all" then read_all
    end
  end
end
```

- **Values travel by name.** `params:` is what a row or item opens another
  screen with, and `args:` is what a button or swipe hands `perform`. Names
  and values are strings, so write `entry.id.to_s`. Nothing is packed into
  one string and split again.
- **A pushed screen is told it opened**: `perform("open", {}, {})`. The
  conversation marks its message read there.
- **A menu item with `replace:`** puts that screen in the first screen's
  place, as choosing another account does. With `link:` it opens the screen
  over this one, as a row does. With `sheet:` it brings the screen up as a
  sheet. The screen is told it opened, like a pushed one, and is forgotten
  when the sheet is put away. A sheet that Ruby draws gets a bar for its
  title and buttons. One that is a single `swift` view is shown as it is,
  since such a view brings its own bar.
- **Layout is in the Ruby.** `spacer` pushes what follows to the far edge,
  and `lines:` caps a text. The renderer adds no rules of its own.
- **Icons are named by meaning** (`archive`, `filter`, `person`, `inbox`,
  `unread`, `read`, `send`, `compose`), and `Icons.swift` picks the SF
  Symbol and what it is called aloud. A name it does not know is used as an
  SF Symbol name.
- **`more`** stands for the rest of a list that is still on the server. When
  it scrolls into view the app fetches `records?<query>` from the sync
  address and hands the page to the library, and the screen leaves it out
  once nothing more is there.

### Forms

```ruby
bottom do
  field "body", label: "Reply", multiline: true
  button "Send", action: "reply", image: "send"
end
```

What is typed stays on the phone, by screen, through redraws and a trip back
and forth. It reaches `perform` as `values["body"]` with the next action from
that screen and is forgotten once that action has been performed. A button
beside fields cannot be pressed while they are all blank. `bottom` pins its
contents under the screen, above the keyboard.

### A view written in SwiftUI

A screen can hand its data to a view the app wrote by hand, the way a Rails
action hands a React page its props with `render inertia:`.

```ruby
swift "ConversationView" do
  prop "subject", entry.subject.to_s
  flag "archived", archived?(entry)
  number "replies", replies.size
  time "sent", entry.created_at.utc.iso8601(6)
  props "messages" do
    replies.each do |reply|
      record do
        prop "author", reply.author
        prop "body", reply.body
      end
    end
  end
end
```

```swift
// Once at launch, handed to the AppHost
var views = Screens()
views.register("ConversationView") { props, actions in
    ConversationView(props: props, actions: actions)
}

// In the view
props["subject"]                 // String
props.bool("archived")           // Bool
props.int("replies")             // Int
props.date("sent")               // Date?
props.list("messages")           // [Props]
actions.perform("archive")       // reaches the screen's perform, like any tap
```

A prop that was not sent, or is read as another kind than it was sent as,
reads as empty, false, zero or nil. `actions.perform` can carry arguments:
`actions.perform("archive", ["id": id])`.

Used inside a list, `swift` puts one hand-written view among stock ones, as a
partial would. A name nobody registered shows a warning in its place.

### A sheet: the feedback form

The Inbox's View menu ends with "Send feedback". The item says
`sheet: "feedback"`, and the renderer brings that screen up over the mailbox.
`demo/app/screens/feedback_screen.rb` draws it from stock elements: who is
writing, the member's latest notes with how each write stands, and a field
with Send pinned under them. A note is mail from the member to the inbox, so it
is kept on the phone with no network and goes out with the next sync. Pull the
sheet down to put it away.

## What the renderer draws

| Element | Drawn as |
|---|---|
| `navigation title:` | the bar's title: large on the first screen, inline on pushed ones |
| `list`, `section` | `List`, `Section`; `refreshable: true` adds pull to refresh |
| `row` | a list row kept by its `id` and read aloud as one thing; with `link:` a `NavigationLink` |
| `stack`, `spacer` | `VStack` or `HStack`, `Spacer` |
| `text`, `date`, `image` | `Text` in a system style, a date in the phone's language, an icon |
| `button`, `swipe` | `Button`, a swipe action; a destructive swipe is tinted red |
| `toolbar` | bar buttons on the side `position:` names; a button with `item`s is a `Menu` |
| `field`, `bottom` | `TextField` (one that grows with `multiline:`), a bar pinned under the screen |
| `more` | a spinner at the foot of the list while the next page loads, or a line to tap when it could not |
| `swift` | the registered SwiftUI view |
| `web` | a page Rails serves, with no bar of its own |

## How it looks

`AppView(host: host, theme: .cora)` gives the app a look. A `Theme`
(`Theme.swift`) is a few colours and two faces: the page, a row's surface, a
quiet fill, a hairline, ink, muted ink, the tint of links and buttons, an
accent fill with the ink that goes on it, the face of labels and controls,
and the face of what is read, and how round a card is. The stock elements use it: a list's ground,
rows and separators, `tone: "secondary"` and `tone: "accent"`, the status
line, the reply box and its bar, the foot of a list, and the bar's titles.
A `text` with no `style:` is running text and is set in the reading face.
A hand-written view reads the same value with `@Environment(\.theme)`.

With no theme the app is iOS as it comes (`Theme.system`), which is what a
generated app starts with.

The Inbox uses `Theme.cora`: warm paper (#FBF8F2), white rows, stone ink
(#302B26), one blue (#2F6CA3 for links, #86B2D9 as a fill under dark text),
flat, with hairlines. In the dark it is the same ramp from the other end:
a stone-950 page, stone-900 rows, stone-100 ink and the lighter blue.
Cora's own typefaces are licensed and are not in this repo. The system's
rounded face stands in for headlines and controls and its serif for a
message's subject and body. Sizes are system text styles, so Dynamic Type
works as before, and a test holds every text and ground pair to AA contrast
in both appearances.

A sheet takes the theme too: its paper, its tint and its faces.

### An app's own fonts

A font file (`.ttf` or `.otf`) put in the app's folder, beside its Swift
files, is in the Xcode project the next time the generator writes it, and the
renderer registers it when the app starts. The theme names it by its
PostScript name:

```swift
var theme = Theme.system
theme.titleFont = "Charter-Roman"   // largeTitle to headline, and the bar's titles
theme.uiFont = "Inter-Medium"        // the smaller styles, labels, buttons, tabs
theme.readingFont = "Charter-Roman" // a `text` with no style
```

Each size is the style's own, relative to it, so Dynamic Type still scales
it. A named face stands in for `ui` or `reading`; leave one nil and that part
keeps the system's face. A `styled("font", ...)` takes the theme's face too.
Fonts are the app's to license: keep the files in the app's repository.

## Sync, and what the app tells you

Every call into the library runs on one thread, and none of them waits for
the network. A sync pass asks the library what it will want (`sync_plan`,
`cursor`), fetches that on another queue, and then lets the library sync
against those answers alone. A tap made meanwhile is performed and drawn
first, and what it wrote goes out with a pass of its own.

The app decides when to sync (`SyncSchedule.swift`). A tap asks for a pass,
and taps close together share one. A pass that could not reach the server,
was refused, or left writes waiting is tried again after 5 seconds, then 10,
up to a minute. The network coming back runs one at once. While the app is
in front it follows the server's events (`StreamClient.swift`): it asks
`events?after=<cursor>`, hands what arrives to the library, and asks again a
second after a clean end, so a change made elsewhere shows without a touch.

One line over the navigation bar says, in this order: what went wrong ("Could not
sync: POST /mutations answered 401", or what Ruby raised), that the app is
offline, or how many changes are waiting to send. An error stays until it is
dismissed or a pass succeeds. A screen that cannot be drawn keeps the last
one that could.

Each account has its own SQLite file, because one file syncs with one
address. The app says which (`AppHost.Store`). The files are kept: nothing
deletes one but a launch with `-reset YES`.

Switching account does not wait for the network. The host closes the
database being left, opens the other (`ir_open`) and draws it from what is
on the phone, and only then syncs it. The words for a first sync
(`AppView(waiting:)`) show only for a file that has never synced. Writes still waiting in the database being left
get one pass first, for at most a second (`leaveWithin`). What did not go
out by then waits in that file until it is opened again.

When someone signs in or out, tell the host with `askerChanged()`. The server
sees who asks by what `prepare` puts on each request. `askerChanged` asks for
the events again as that person and syncs, and the server answers by having
the phone drop the rows that were someone else's and start over. The file
stays, with what it keeps of its own and the writes of models that belong to
nobody. Their writes to their own rows go too, so `await host.refresh()`
before the session changes sends what waits. An app that gives each account a
file changes the store instead.

## Developing: no rebuild after an edit

```sh
cd demo && bin/rails instant_record:dev
```

A debug build of the Inbox then uses the development engine: its screens,
models and sync under CRuby on the Mac, over a database of its own, drawn
again at each save ([getting started](../../docs/ios/getting-started.md#while-developing)).
`-dev NO` keeps the library.

The mode before it, `HTTPEngine` with `config.instant_record.native_dev = true`,
asks Rails for each screen and has no database. Apps generated earlier use it
with `-dev YES`. Its endpoints run a screen's actions as whoever the params
name. They answer 404 unless that setting is on, the environment is local, and
the request comes from this machine with a JSON content type, and they send no
CORS headers, so a web page open in the developer's browser cannot reach them.

## The token and the session

`Transport` takes a `prepare` closure that sees every request before it
goes. The demo app's is `DemoSession.prepare`. An inbox's requests get
`Authorization: Bearer <token>` when the app was launched with `-token` and
the inbox is that member's. `bin/rails 'inbox:token[maya]'` prints one.

In the demo this is not what keeps mail private. Its members are public
personas, and a request with no token is served, so that the browser demo
works as before. Started with `INBOX_REQUIRE_TOKEN=1` the demo refuses a
request without a valid token. The gem's own sync endpoints do not check
it. An app with private data must require the token and take the member
from it, not from the address.

The Auth demo signs in with Rails' own session cookie. Its screen names
`native:session.sign_in` and `native:session.sign_out`, which `DemoSession`
registers as capabilities: it sends what waits, and changes nothing while
some of it is left. Then it posts to Rails, keeps the cookie in the Keychain,
puts it on the requests of the shared database and calls `askerChanged()`.
Requests are told to leave cookies alone, because each
`URLSession` has a jar of its own that would go on sending the old one.

## Tests

- `swift test` in `InstantRecordNative` runs the package's tests on the Mac.
- `native/ios/ui-test.sh` runs the demo app's flows in the simulator. It
  recreates a database of its own (`postgres:///instant_record_native_ui`),
  seeds it with fixed records, starts the demo with a token required, and
  stops it afterwards, so it can be run again and again. Of the Inbox it
  covers open and read, reply, archive, switching inbox, unread only, the feedback form, opening
  again with no arguments, older mail, a message
  arriving with no touch, pull to refresh, an archive the server refuses,
  an archive made offline that goes out when the server returns, and the
  main controls in dark mode at the largest text size. Of the other demos:
  an issue added offline, a title the server refuses that is changed and
  sent again, older messages on the way up, a reply in a thread, a question
  Rails answers, each person's notes coming and going with the session, and
  a session that outlives the app. The script refuses to start when something already answers on its port.

## What has run, and what has not

On macOS arm64 with Xcode 27.2, in the iPhone 17 simulator on iOS 26.5:
everything above for the Inbox, and a fresh `rails new` app with one synced
model and one screen, generated, built and launched twice.

Less of Todo, Chat, Assistant and Auth has run. On 2026-12-13, at aba6e38, 22
of the app's 24 flows passed in the iPhone 17 simulator. One failed on a slow
start and passed alone. `testAPageOfRepliesAloneIsFollowedByTheNextPage` fails,
on a spinner whose frame is empty for a moment. Not run yet: those four demos in
the dark at the largest text, and any flow, or `swift test`, since AppHost,
FileStore, Node and MoreElements were split into more files.

Not signed or run on a phone. No Android renderer. A tab bar
comes with a hybrid app ([docs/ios](../../docs/ios/README.md)), which was run in
the iPhone 17 simulator on iOS 27.2 against a Rails app with Turbo, in
an earlier form of its helpers, with its Ruby screens asked of Rails (`-dev`) and not compiled.
