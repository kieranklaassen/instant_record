---
title: Motion, Gestures and Local State in Ruby Screens - Plan
type: feat
date: 2026-11-28
topic: ruby-motion
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-plan-bootstrap
execution: code
---

# Motion, Gestures and Local State in Ruby Screens - Plan

## Goal Capsule

- **Objective:** A Rails developer makes a Ruby screen move, answer a finger and keep small state of its own without writing Swift, and a mistyped style is told to them before it reaches a phone.
- **Means:** Styles, gestures and local writes are strings Ruby declares once; new Swift runs them per frame (KTD1, KTD2, KTD3). One Ruby table holds the vocabulary (KTD4).
- **Authority:** The task text, then `AGENTS.md`, then this plan. The human is not at the keyboard, so choices here are assumptions to correct afterwards.
- **Stop conditions:** A screen with no motion draws measurably slower, or the Spinel sample no longer compiles.
- **Execution profile:** One branch, `feat/ruby-motion`, from `282d47c`. Local commits only: nothing is pushed or merged.

## Product Contract

### Summary

Ruby names the intent (a spring, a drag and its threshold, a matched transition, a value that lives in the view). SwiftUI runs it and calls `perform` once, when it ends.

### Problem Frame

Before this, 104 of 412 SwiftUI modifiers were covered, and gestures, transitions and bindings all needed a SwiftUI view. `styled` took any string: a misspelt name did nothing and said nothing.

### Requirements

Motion:

- R1. An element can declare how it enters, leaves and changes, with a curve, a duration and a place in a stagger.
- R2. Elements with an identity animate when they are inserted, moved or removed.
- R3. Two elements can share matched geometry, and a row can zoom into the screen it opens from iOS 18. Before that the screen is pushed as usual.
- R4. Scroll-linked effects, phase loops, keyframes, symbol effects and haptics on change can be declared.

Gestures:

- R5. Drag with axis and threshold, swiping a card away, long press, magnify, rotate, tap count, drag to reorder outside a list, and pull. Each performs one named action, once, with strings in `args` and `values`.
- R6. Each gesture has an accessible action that does the same thing.

Local state:

- R7. A named local value is written by a control, a tap or a carousel and read by other elements, with no call into Ruby. Show and hide, a selected index and a text's length work.
- R8. What a control writes still reaches `perform` in `values`.

Vocabulary:

- R9. One Ruby table of style names and value kinds is what the tests, `docs/ios/elements.md` and `native:audit` read.
- R10. In development an unknown name or a bad value is warned about, once each. At run time an older app ignores what it does not know.

All of it:

- R11. With Reduce Motion nothing travels, spins, scales or loops. What enters and leaves fades.
- R12. An element with no motion pays nothing: no added view, no added lookup. A list of 500 rows is measured before and after.
- R13. Compiled Ruby stays plain: hashes of strings, no metaprogramming, no method name Rails has. It has RBS and is in the sample screen, which Spinel must compile to the same bytes.
- R14. `native/ios/coverage.yml` claims only what the Swift uses.

### Scope Boundaries

- Not planned: gestures on rows of a `list`. They fight the list's own scrolling and swipe actions, and `swipe`, `refreshable` and `reorderable` exist there.
- Not planned: custom transitions of `list` rows on insertion. UIKit owns those. They animate with the list's own motion, under the declared curve.
- Not planned: a zoom in a stack the app did not make (`HybridPage`'s pushed pages).
- Not planned: widgets. WidgetKit runs none of this, and its allow-list already drops unknown names.

## Planning Contract

### Key Technical Decisions

- KTD1. **Everything rides in `props["with"]`.** `NodeView` already asks for that one prop and takes a bare path when it is empty, so R12 holds by construction. An older app ignores unknown lines, so R10's second half does too. Rejected: a new `Node` field, which costs an allocation per node in Ruby and a decode per node in Swift.
- KTD2. **A gesture is one line, `gesture {json}`.** The JSON is a `Node` written by the same `Node#write`: its kind is the gesture, and it has its own `action`, `args` and `props`. Node methods (`on_drag`, `on_swipe_away`, `on_hold`, `on_pinch`, `on_turn`, `on_taps`, `on_pull`) write it. Swift decodes a line once and keeps the result.
- KTD3. **A local write is an action string.** `local:set tab 2`, `local:toggle open` and `local:step page 1` are answered by `AppHost.perform`, as `native:` actions are, so buttons, taps, gestures and controls can all write. The host keeps the values by route, one observable box per name. `local_value` is one prop on the root node and no child, so a screen's layout and identities stay as they were. Two stores and one rule: text fields, and controls with an `action`, keep using `typed`, which `perform` clears. A control with no action whose name is declared writes the box, which lasts. A reader looks in `typed`, then in the box. `perform` gets the boxes under `typed` in `values`, read on the main thread. Exception to R10: an app older than this sends `local:` actions to Ruby, whose `case` ignores them, and which then forgets what was typed. Compiled Ruby and its renderer ship in one app, so only the development server can meet this.
- KTD4. **The vocabulary is not compiled.** `lib/instant_record/native/vocabulary.rb` is loaded by CRuby only. In a local environment the engine prepends a check to `Node#styled`. Compiled code has no check. Rejected: a check inside `styled`, which would put the table on the phone.
- KTD5. **A zoom is declared on the link.** The row's `opens zoom` registers its route with the stack. A screen's own description arrives after the push has begun, so a name on the screen would come too late. The pushed place looks itself up once, when it is made.
- KTD6. **Order is fixed for motion and as given for styles.** Plain styles apply in Ruby's order. Then effects, then gestures, then transition and showing. Only an element that names one of these builds the extra layer.
- KTD7. **`when` swaps a style's value by a local.** `when "liked true zoom 1.3"` uses a resting value (1 for `zoom` and `opacity`, 0 for offsets) otherwise, so the view keeps its shape and SwiftUI interpolates. A style with no resting value (`color`, `font`) needs an explicit `else`, and the vocabulary refuses one without.
- KTD8. **Reorder outside a list puts `order` in `args`.** `reorderable` does the same, so a screen can answer both with one branch. Other gestures report in `values`.

- KTD9. **The container animates.** `animate` is keyed on the whole node and on what locals resolved to, so a `list` or `stack` that names it animates children that come, go and move. A removed child cannot animate itself. A local write runs inside `withAnimation`. A transition is the outermost layer.
- KTD10. **One pan, locked to its axis.** From iOS 18 a drag is a UIKit pan that begins only along its axis, so it lives inside a scroll, and a cancelled pan returns to rest. On iOS 17 it is a `DragGesture`. Taps of a higher count are attached inside `tap`, so that both work.
- KTD11. **A screen being popped keeps its last drawing** until it is gone. The host forgets it as the pop begins, and a zoom back would shrink an empty view.

### High-Level Technical Design

```mermaid
flowchart LR
  Ruby["Ruby body"] -->|with: lines of strings| Node
  Node -->|empty| Bare["drawn as before"]
  Node -->|named styles| Modified
  Modified -->|motion names| Motion["Motion.swift"]
  Modified -->|gesture lines| Gestures["Gestures.swift"]
  Motion --> Local["LocalState.swift"]
  Gestures -->|once, at the end| Host["AppHost.perform"]
  Host -->|local: prefix| Local
  Host -->|otherwise| Perform["Ruby perform"]
```

### Assumptions

- The sample screen is `test/native/sample_screen.rb`. The demo's screens are not changed.
- A local lasts while its screen is on show, as what is typed does.
- An accessible action's name is the gesture's `label:`. Without one it is the action's name with spaces.
- `on_pull` takes the place of `refreshable` on the same list, and syncs after its action.
- By-eye verification uses a throwaway app over the package with the screens answered by CRuby, which is the same JSON the compiled library gives.

## Implementation Units

### U1. The vocabulary

- **Goal:** One table, a check, a page and an audit. **Requirements:** R9, R10.
- **Files:** `lib/instant_record/native/vocabulary.rb`, `lib/instant_record/native/sdk_audit.rb`, `lib/instant_record/engine.rb`, `docs/ios/elements.md`, `test/native_vocabulary_test.rb`, `test/native_sdk_audit_test.rb`.
- **Approach:** Names by group, each with a kind. `problem(name, value)` gives a sentence or nil. The audit reads the table in place of scanning Swift, and fails when the table and the Swift disagree.
- **Test scenarios:** every existing name with a good and a bad value; an unknown name is told with its nearest; the table equals the names in Swift; every word of a kind is in Swift; the page matches; a warning is given once; a style still renders after a warning.
- **Verification:** `bundle exec rake test`, `native:audit[check]`.

### U2. Ruby: gestures, locals, identity

- **Goal:** The words a screen writes. **Requirements:** R2, R5, R7, R13.
- **Files:** `lib/instant_record/native/node.rb`, `lib/instant_record/native/screen.rb`, `sig/instant_record/native.rbs`, `test/native/sample_screen.rb`, `test/native_screen_test.rb`.
- **Approach:** Node methods for gestures and `keyed`. Screen methods `local_value`, `local_set`, `local_toggle`, `local_step`, `local_text`, `carousel`, `carousel_dots`, `drag_order`, and `name:` on `disclosure`.
- **Test scenarios:** each gesture's JSON; args with quotes and newlines; two swipes on one card; a node with none writes the bytes it did before; Spinel prints CRuby's bytes.

### U3. Swift: local state

- **Goal:** Values by route and name. **Requirements:** R7, R8.
- **Files:** `LocalState.swift`, small hooks in `AppHost.swift`, `Elements.swift`, `MoreElements.swift`, `ScreenView.swift`; `LocalStateTests.swift`.
- **Test scenarios:** set, toggle, step with bounds; no engine call for a `local:` action; a changed declaration wins; a screen put away forgets; a local reaches `values`; an unknown command changes nothing.

### U4. Swift: motion

- **Goal:** R1 to R4, R11. **Files:** `Motion.swift`, `Modifiers.swift`, `ScreenView.swift`, `HybridView.swift`; `MotionTests.swift`.
- **Test scenarios:** curves, effects, frames and phases parse and refuse nonsense; `when` resolves to the value or to rest; Reduce Motion picks fade; every motion name draws.

### U5. Swift: gestures

- **Goal:** R5, R6. **Files:** `Gestures.swift`; `GestureTests.swift`.
- **Test scenarios:** threshold, axis and edge decide; below the threshold nothing is performed; merged swipes choose by edge; one commit per gesture; labels; reorder order and its accessible moves.

### U6. Docs, coverage, proof

- **Goal:** R12, R14. **Files:** `docs/ios/motion.md`, `docs/ios/README.md`, `docs/ios/audit.md`, `native/ios/coverage.yml`, `docs/ios/coverage.md`, `.claude/skills/native-sdk-audit/SKILL.md`, `CHANGELOG.md`.
- **Approach:** Measure 500 rows at `282d47c` and at the head with the same test file. Record a list insert, a zoom, a card drag and a carousel in an `ir-idea7` simulator.
- **Test expectation:** none for the docs, beyond the audit's own check.

## Verification Contract

- `bundle exec rake test`
- `INSTANT_RECORD_TOOLCHAIN=… bundle exec ruby -Itest -Ilib test/native_spinel_test.rb`
- `swift test` in `native/ios/InstantRecordNative`, and `xcodebuild -scheme InstantRecordNative` for the iOS Simulator
- `bundle exec rake "native:audit[check]"`
- One native build under `lockf -k /tmp/ir-compile.lock`
- 500 rows: the head's median is within noise of the base's.

## Definition of Done

- R1 to R14 hold, or what does not is named in the report.
- Every command above passed on the final commit, or its failure is reported.
- The four recordings exist and were looked at.
- No abandoned code is left in the diff, and the simulator made for this is deleted.
