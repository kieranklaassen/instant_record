---
name: native-sdk-audit
description: Compare the installed iOS SDK with what InstantRecord's native renderer covers and close the gaps. Use when a new Xcode or iOS SDK is installed, when `rake native:audit` reports symbols that are not classified, or when adding a SwiftUI element, modifier or framework to the Ruby screen DSL.
---

# Native SDK audit

`native/ios/coverage.yml` gives every SwiftUI View type, View modifier and
framework its place. It is kept by hand. `docs/ios/coverage.md` is written
from it and is never edited.

## 1. Run it

```sh
xcodebuild -version                  # the Xcode that xcode-select names
bundle exec rake native:audit          # says what is missing, writes the page
bundle exec rake "native:audit[check]" # writes nothing, fails on anything open
```

Without Xcode the SDK is not read, and only the file is held to the sources. A
clean run there says nothing about a new release.

The audit compares names. A new form of a modifier that already has a place is
not reported, so read Apple's release notes as well.

## 2. Classify each new symbol

| Status | When | Value |
|---|---|---|
| `covered` | Ruby or a page reaches it now | what covers it, with commas between |
| `view` | it draws or wants a gesture or a binding | a note, or nothing |
| `add` | it answers with values (`capabilities.add`) | a note, or nothing |
| `target` | it runs outside the app | a note, or nothing |
| `entitlement` | the app must carry an entitlement | a note, or nothing |
| `internal` | plumbing, overlays (`_A_B`), style configurations | nothing |
| `wont` | left out | the reason, always |

`covered` takes `list` (a public method of Screen), `styled glass` (a name in
`lib/instant_record/native/vocabulary.rb`), `gesture on_drag` (a method of Node), `capability audio.play` or `page native_bar`. The audit
checks that each exists and that a Swift source uses the symbol. It cannot check that they belong together: read the Swift before
you write `covered`. A style the renderer fixes, such as `gaugeStyle`, is `view` with a note.

Say so in the note when a framework was placed by its interface alone.
"is not in this SDK" means a name was renamed, deprecated or removed. Delete it once the oldest Xcode in use has no such name.
Set `sdk:` to the new version when nothing is left.

## 3. Close a gap

A modifier with plain values is cheapest, then an element. What needs a
binding Ruby cannot hold, a gesture or an animation stays `view`.

A modifier:

1. A line in `lib/instant_record/native/vocabulary.rb`: its name and what its value may be.
2. A `case` in `Modifiers.swift`, or for what moves in `Motion.swift` with its name in `Motion.names`. A name drawn in `text`, `room` or `look`
   also goes into the list in `apply`.
3. An example in `test/native/sample_screen.rb`. `rake native:audit` writes the table in `docs/ios/elements.md`.

An element:

1. The method in `lib/instant_record/native/screen.rb`.
2. Its signature in `sig/instant_record/native.rbs`.
3. Its kind in `kinds` and its drawing in `MoreElements.swift` (or
   `Elements.swift`). A kind missing from `kinds` draws nothing.
4. A use of it in `test/native/sample_screen.rb`, and a line in `docs/ios/ruby-screens.md`.

Then change its place in `coverage.yml` and run the audit again.

The package supports iOS 17 and macOS 14. Put anything newer behind
`#available(iOS 26, macOS 26, *)` with a fallback, and what is iOS only behind `#if os(iOS)`. Never
trap on a value Ruby gives: an unreadable one changes nothing. Comments are plain sentences.

## 4. Rules for the Ruby

From `docs/solutions/2026-11-19-native-screens-are-typed-twice.md`. Read it first: two compilers type a screen,
and a disagreement crashes on the phone with nothing failing at build time.

- Arguments are strings, `min: "0"`. A yes or no may be a boolean keyword.
- Hash defaults are `Node.strings`, never `{}`. Hashes for `params:` and
  `args:` hold strings only. One of another kind loosens the field for every screen.
- Types live in `sig/instant_record/native.rbs`. Inline RBS does not survive
  Roundhouse, and it takes no signature for `initialize` or an instance variable.
- No mixins into screens, no `method_missing`, `instance_eval` or computed `send`.
- A method's name must be unusual. The compiler types methods by name across
  the whole app, so avoid Rails and ActiveRecord names (`params`, `group`, `order`, `map`, `table`, `select`, `count`,
  `form`, `label`, `link_to`, `time_zone`). Hence `data_table`, `map_view`, `group_box`, `settings_form`.

## 5. Check

```sh
bundle exec rake test
(cd native/ios/InstantRecordNative && swift test)
(cd native/ios/InstantRecordNative && xcodebuild -scheme InstantRecordNative -destination 'generic/platform=iOS Simulator' build)
INSTANT_RECORD_TOOLCHAIN=config/instant_record_toolchain.env bundle exec rake test TEST=test/native_spinel_test.rb
bundle exec rake "compile:native[iphonesimulator]"
bundle exec rake "native:audit[check]"
```

The fourth is the native compile check and skips without a toolchain: a skip
is not a pass. The fifth is the full build, about six minutes, and is the only
one that runs both compilers.
For a typing question, emit only and read the `.rbs` under
`compiled/.build-native/wasm-tree/app/models`. `swift build` on the Mac does not compile `#if os(iOS)`, so run
xcodebuild too. Look at the result in a simulator before calling it done.
Follow AGENTS.md for the branch and the merge.
