# What was proven, and where

Written by `bundle exec rake native:prove` from `native/ios/proof/results.json`. Do not edit it. Each line is the last run of one check, and a check that has not run says so. [How to run them](../../native/ios/proof/README.md).

40 passed, 2 failed, 6 did not run. A commit with a `+` had changes that were not committed.

The checks are of 3 commits: a25d457, 3f6cc0f, 0c9c140. What came after a line's commit was not seen by it.

Nothing here ran on a real iPhone unless a line names one. A check that passed was seen in that place, on that commit, and no more than that.

## Rails pages under native tabs and bars

`hybrid`. Needs no toolchain: its Ruby screens are asked of the server.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| Tabs come from the servers config | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| Styles and scripts are present | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| A bars button follows its address | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| A menus line clicks an element the page hides | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| A form shows its toast and back passes over it | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| Segments change the page | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| A confirmed delete and a cancelled one | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | **fail**: XCTAssertTrue failed - Not there to tap: "Cancel" Button |
| A link leads to another page and back | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| A link opens a Ruby screen with SwiftUI and a page in it | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| A link opens a Ruby screen as a sheet | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| A link opens a SwiftUI view | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| A Ruby tab opens a page a view and a sheet | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| A SwiftUI tab is drawn | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| A lost server offers a retry | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |

## Controls in Ruby screens

`gallery`. Needs no toolchain: its Ruby screens are asked of the server.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| Controls in order can be scrolled to | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| A toggle and a stepper reach Ruby | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| A picker reaches Ruby | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| Typed words reach Ruby | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| A confirmation is asked and heard | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| Controls in order can be scrolled to | iPad | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| A toggle and a stepper reach Ruby | iPad | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| A picker reaches Ruby | iPad | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| Typed words reach Ruby | iPad | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| A confirmation is asked and heard | iPad | iOS 27.2 (24B8117) | 2026-11-29 | a25d457 | pass |
| Controls in order can be scrolled to | iPhone Duo | iOS 27.2 (24B91016s) | 2026-11-29 | a25d457 | pass |
| A toggle and a stepper reach Ruby | iPhone Duo | iOS 27.2 (24B91016s) | 2026-11-29 | a25d457 | pass |
| A picker reaches Ruby | iPhone Duo | iOS 27.2 (24B91016s) | 2026-11-29 | a25d457 | pass |
| Typed words reach Ruby | iPhone Duo | iOS 27.2 (24B91016s) | 2026-11-29 | a25d457 | pass |
| A confirmation is asked and heard | iPhone Duo | iOS 27.2 (24B91016s) | 2026-11-29 | a25d457 | pass |

## The Mac app

`mac`. Needs no toolchain: its Ruby screens are asked of the server.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| The Mac app builds | Mac | macOS 27.0 | 2026-11-29 | a25d457 | pass |
| The Mac app launches and loads its first page | Mac | macOS 27.0 | 2026-11-29 | a25d457 | pass: its first page and script were asked for; nothing was tapped |

## A compiled app with no server

`compiled`. Needs the compiler toolchain.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| A page is drawn with no server and its styles and scripts are there | iPhone |  | 2026-11-29 | 3f6cc0f | not run: the simulator did not start: xcrun simctl bootstatus took longer than 600 seconds |
| A forms write is kept through a kill | iPhone |  | 2026-11-29 | 3f6cc0f | not run: the simulator did not start: xcrun simctl bootstatus took longer than 600 seconds |
| A link leads to another page drawn here | iPhone |  | 2026-11-29 | 3f6cc0f | not run: the simulator did not start: xcrun simctl bootstatus took longer than 600 seconds |

## A compiled app with a server

`synced`. Needs the compiler toolchain.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| A write made offline reaches the server when it returns | iPhone |  | 2026-11-29 | 3f6cc0f | not run: the simulator did not start: xcrun simctl bootstatus took longer than 600 seconds |
| A Ruby screen sees what a page wrote | iPhone |  | 2026-11-29 | 3f6cc0f | not run: the simulator did not start: xcrun simctl bootstatus took longer than 600 seconds |

## Widgets on disk

`widgets`. Needs the compiler toolchain.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| A snapshot for each size is on disk and follows the data | iPhone |  | 2026-11-29 | 3f6cc0f | not run: the simulator did not start: xcrun simctl bootstatus took longer than 600 seconds |

## Changing account

`accounts`. Needs the compiler toolchain.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| Each account has its own records | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | 0c9c140 | pass |
| An account is there offline and its write stays its own | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | 0c9c140 | pass |
| A page is the other accounts after a switch | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | 0c9c140 | pass |

## A release over the air

`release`. Needs the compiler toolchain.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| A signed release is taken and used offline | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | 0c9c140 | pass |

## A release that must not be used

`broken_release`. Needs the compiler toolchain.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| A broken release is refused and the one before stays | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | 0c9c140 | pass |
| A release signed with another key is not taken | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | 0c9c140 | pass |
| A release in use that never opens is rolled back | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | 0c9c140 | **fail**: XCTAssertTrue failed - Did not see: Edition one |

## An app with no server, from the generator

`standalone`. Needs the compiler toolchain.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| A row is written and is there after a kill | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | 0c9c140 | pass |
| A forms words are kept | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | 0c9c140 | pass |
| It speaks of no server | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | 0c9c140 | pass |
| A model that is not syncable keeps no outbox | iPhone | iOS 27.2 (24B8117) | 2026-11-29 | 0c9c140 | pass: 2 rows written, 0 in instant_record_outbox |
