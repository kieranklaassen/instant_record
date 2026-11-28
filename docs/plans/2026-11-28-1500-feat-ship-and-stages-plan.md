---
title: One Command Ships It, To Some Phones First - Plan
type: feat
date: 2026-11-28
topic: ship-and-stages
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-plan-bootstrap
execution: code
---

# One Command Ships It, To Some Phones First - Plan

## Goal Capsule

- **Objective:** A developer runs one command and is told how a change reaches a phone, and a release goes to some phones before all of them and can be taken back.
- **Means:** A classifier of the git diff, and signed static files each phone decides from (KTD1-KTD6).
- **Stop conditions:** A change to lists already published, or a weaker signature, downgrade or path rule.

## Product Contract

### Requirements

- R1. `bin/rails instant_record:ship` reads the diff since the last shipped marker, says deploy, release or App Store build with a reason for each file, and does nothing. `ACT=1` runs the local steps. It never deploys and never uploads: it prints those commands.
- R2. What it cannot place is a build.
- R3. It keeps and fills `built`.
- R4. It refuses a release whose schema is unsafe for a phone on an older build, or one with queued writes.
- R5. Releases are offered by channel and percentage, decided by each phone from a random install id.
- R6. A recalled release is left at the next check for the one before, or the library. Numbers only rise.
- R7. A patch against the release before is tried first. A whole file is fetched when it does not give the file's digest.
- R8. A server that replays an old signed list cannot keep a phone on a recalled release for ever.
- R9. An app may take an outcome report at its own server. It carries no identifier but the install id.
- R10. Lists already published still work, and apps already installed still take releases.

### Scope Boundaries

- No service that knows the phones, no upload, no deploy.
- No change to where a release keeps its records (idea 1).

## Planning Contract

### Key Technical Decisions

- KTD1. **A second signed list.** `channels/<channel>.json` says which releases are offered, to what share, and which are recalled. `release.json` stays as it is for apps that name no channel. An app that names one reads only its channel's list: falling back to `release.json` would let a server hide a recall by answering 404.
- KTD2. **Both rules of R8.** The list has a `sequence` the phone never goes back from, and a date it is good until. A phone that is answered, and has had no list in date, leaves its release for the library. One that is not answered at all is offline, and keeps it. That limit is written in the docs.
- KTD3. **Patches are in the release's own list**, by digest, as an optional key. An app that does not know the key fetches whole files, so `requires` stays 1. The channel list is `requires: 2`.
- KTD4. **The patch format is our own copy-and-insert.** bsdiff is not installed, and suffix sorting a 12 MB file in Ruby is slow.
- KTD5. **Three markers.** One marker would forget a screen's change when a release of pages goes out. `config/instant_record_shipped.json` holds the commit last deployed, released and built. What `ACT=1` makes is pending until `instant_record:shipped` confirms it, since only a person knows it was uploaded.
- KTD6. **Code compiled into both** (a model, a migration) is a build when the app has Ruby screens: the library would otherwise draw with the old one.

### Assumptions made for the user

- `ship` offers a new release to 10% of `stable`. `instant_record:release` offers to everyone, as today.
- A list is good for 90 days.
- Lowering a percentage takes a release from nobody. Recalling does.
- The first ship, with no marker, is a build.
- A dropped, renamed or retyped column, or a new required one with no default, is refused for a release even with an upcaster when the older build cannot store the rows it is sent.

## Units

- U1. `native/release_patch.rb`, `ReleasePatch.swift`: make and apply. Tests with Ruby's patches applied in Swift.
- U2. `native/release_stages.rb` and `Release`: channel lists, offers, recall, renew, patches.
- U3. `ReleaseStages.swift`, small edits to `Releases.swift`, `HybridSite.swift`, `HybridHost.swift`: choose, recall, age, install id.
- U4. `ReleaseOutcomes.swift`, `NativeOutcomesController`, one route.
- U5. `native/ship/*.rb`, `lib/tasks/instant_record_ship.rake`: classifier, marker, schema safety, steps.
- U6. `docs/ios/updates.md`, CHANGELOG.

## Verification Contract

`bundle exec rake test`; `swift test` and an iOS Simulator build in `native/ios/InstantRecordNative`; the demo's `bin/rails test`. Nothing compiled by Spinel changes. Ruby-signed files are committed as Swift fixtures, and a Ruby test holds them to what Ruby writes.

## Definition of Done

R1-R10 each have a test, and the docs say what is limited.
