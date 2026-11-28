# What was proven, and where

Written by `bundle exec rake native:prove` from `native/ios/proof/results.json`. Do not edit it. Each line is the last run of one check, and a check that has not run says so. [How to run them](../../native/ios/proof/README.md).

35 passed, 0 failed, 13 did not run. A commit with a `+` had changes that were not committed.

Nothing here ran on a real iPhone unless a line names one. A check that passed was seen in that place, on that commit, and no more than that.

## Rails pages under native tabs and bars

`hybrid`. Needs no toolchain: its Ruby screens are asked of the server.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| Tabs come from the servers config | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 4acc8ce+ | pass |
| Styles and scripts are present | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 4acc8ce+ | pass |
| A bars button follows its address | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 4acc8ce+ | pass |
| A menus line clicks an element the page hides | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 4acc8ce+ | pass |
| A form shows its toast and back passes over it | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 4acc8ce+ | pass |
| Segments change the page | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 4acc8ce+ | pass |
| A confirmed delete and a cancelled one | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 4acc8ce+ | pass |
| A link leads to another page and back | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 4acc8ce+ | pass |
| A link opens a Ruby screen with SwiftUI and a page in it | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 4acc8ce+ | pass |
| A link opens a Ruby screen as a sheet | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 4acc8ce+ | pass |
| A link opens a SwiftUI view | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 4acc8ce+ | pass |
| A Ruby tab opens a page a view and a sheet | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 4acc8ce+ | pass |
| A SwiftUI tab is drawn | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 4acc8ce+ | pass |
| A lost server offers a retry | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 4acc8ce+ | pass |

## Controls in Ruby screens

`gallery`. Needs no toolchain: its Ruby screens are asked of the server.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| Controls are drawn and can be reached | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | dfa5d2d+ | pass |
| A toggle and a stepper reach Ruby | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | dfa5d2d+ | pass |
| A picker reaches Ruby | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | dfa5d2d+ | pass |
| Typed words reach Ruby | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | dfa5d2d+ | pass |
| A confirmation is asked and heard | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | dfa5d2d+ | pass |
| Controls are drawn and can be reached | iPad | iOS 27.2 (24B8117) | 2026-11-28 | dfa5d2d+ | pass |
| A toggle and a stepper reach Ruby | iPad | iOS 27.2 (24B8117) | 2026-11-28 | dfa5d2d+ | pass |
| A picker reaches Ruby | iPad | iOS 27.2 (24B8117) | 2026-11-28 | dfa5d2d+ | pass |
| Typed words reach Ruby | iPad | iOS 27.2 (24B8117) | 2026-11-28 | dfa5d2d+ | pass |
| A confirmation is asked and heard | iPad | iOS 27.2 (24B8117) | 2026-11-28 | dfa5d2d+ | pass |
| Controls are drawn and can be reached | iPhone Duo | iOS 27.2 (24B91016s) | 2026-11-28 | dfa5d2d+ | pass |
| A toggle and a stepper reach Ruby | iPhone Duo | iOS 27.2 (24B91016s) | 2026-11-28 | dfa5d2d+ | pass |
| A picker reaches Ruby | iPhone Duo | iOS 27.2 (24B91016s) | 2026-11-28 | dfa5d2d+ | pass |
| Typed words reach Ruby | iPhone Duo | iOS 27.2 (24B91016s) | 2026-11-28 | dfa5d2d+ | pass |
| A confirmation is asked and heard | iPhone Duo | iOS 27.2 (24B91016s) | 2026-11-28 | dfa5d2d+ | pass |

## The Mac app

`mac`. Needs no toolchain: its Ruby screens are asked of the server.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| The Mac app builds | Mac | macOS 27.0 | 2026-11-28 | 4acc8ce+ | pass |
| The Mac app launches and loads its first page | Mac | macOS 27.0 | 2026-11-28 | 4acc8ce+ | pass: its first page was asked for; nothing was tapped |

## A compiled app with no server

`compiled`. Needs the compiler toolchain.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| A page is drawn with no server and its styles and scripts are there | iPhone |  |  |  | not run: never run |
| A forms write is kept through a kill | iPhone |  |  |  | not run: never run |
| A link leads to another page drawn here | iPhone |  |  |  | not run: never run |

## A compiled app with a server

`synced`. Needs the compiler toolchain.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| A write made offline reaches the server when it returns | iPhone |  |  |  | not run: never run |
| A Ruby screen sees what a page wrote | iPhone |  |  |  | not run: never run |

## Widgets on disk

`widgets`. Needs the compiler toolchain.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| A snapshot for each size is on disk and follows the data | iPhone |  |  |  | not run: never run |

## Changing account

`accounts`. Needs the compiler toolchain.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| Each account has its own records | iPhone |  |  |  | not run: never run |
| An account is there offline and its write stays its own | iPhone |  |  |  | not run: never run |
| A page is the other accounts after a switch | iPhone |  |  |  | not run: never run |

## A release over the air

`release`. Needs the compiler toolchain.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| A signed release is taken and used offline | iPhone |  |  |  | not run: never run |

## A release that must not be used

`broken_release`. Needs the compiler toolchain.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| A broken release is refused and the one before stays | iPhone |  |  |  | not run: never run |
| A release signed with another key is not taken | iPhone |  |  |  | not run: never run |
| A release in use that never opens is rolled back | iPhone |  |  |  | not run: never run |

## An app with no server, from the generator

`standalone`. Needs the compiler toolchain.

| Check | Device | OS | Date | Commit | Result |
|---|---|---|---|---|---|
| A row is written and is there after a kill | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 2ba7655+ | pass |
| A forms words are kept | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 2ba7655+ | pass |
| It speaks of no server | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 2ba7655+ | pass |
| A model that is not syncable keeps no outbox | iPhone | iOS 27.2 (24B8117) | 2026-11-28 | 2ba7655+ | pass: 2 rows written, 0 in instant_record_outbox |
