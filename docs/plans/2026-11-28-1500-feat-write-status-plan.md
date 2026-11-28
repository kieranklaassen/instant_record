---
title: Every Write Says How It Stands - Plan
type: feat
date: 2026-11-28
topic: write-status
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-plan-bootstrap
execution: code
---

# Every Write Says How It Stands - Plan

## Goal Capsule

- **Objective:** A person can see, beside any record they wrote, whether that write is held, waiting, accepted or sent back, with the server's reason and what they wrote, and can change it, send it again or let it go.
- **Means:** One read over the outbox, the notices and the 5xx quarantine (KTD1), with one small mark kept when a write is accepted (KTD2).
- **Execution profile:** One branch, `feat/write-status`. No push, no pull request, no merge: the caller lands it.
- **Stop conditions:** A change to the wire format or to what the server does turns out to be needed beyond an addition; a migration turns out to be needed.

## Product Contract

### Summary

`record.write_status` answers in the browser, in the native library and in a CRuby client. Each surface has a ready-made part that draws it.

### Problem Frame

Notices, the quarantine, the delay line and `sync_state` each hold a piece. None answers for one record. A write the server failed with 5xx until it was set aside shows nowhere a page looks, and an accepted write leaves no trace.

### Requirements

- R1. `record.write_status` gives the state of the record's last local write, when, the reason, and what was written. States: `held`, `waiting`, `settled`, `returned`, and `none` for a record this device has no write of its own to report on.
- R2. `amend!`, `retry!` and `let_go!` act on it, and `actions` lists those that apply.
- R3. `InstantRecord.write_statuses(records)` reads many with a number of queries that does not grow with the rows.
- R4. A returned write is reported after a restart, until a person settles it.
- R5. `settled` means the server accepted the write. It never claims that another client has seen it. The words on every surface and in the docs say so.
- R6. Several queued writes on one record give one status. Nothing a person wrote is dropped silently: an unresolved returned write outranks an accepted one.
- R7. A model declares `on_returned_write`, run on the client once for each returned write.
- R8. Ready-made parts: ERB helper and partial, React hook and component, Ruby screen element with its SwiftUI drawing.
- R9. Everything that exists keeps working: notices, their retry, fork and dismiss, `cancel_pending`, the poison-pill ledger, the banners.
- R10. No migration and no change to the wire format.

### Acceptance Examples

- AE1. Offline for days, three edits to one note: `waiting`, `queued` 3. Online: `settled`.
- AE2. The server refuses a create. The row is gone locally. `InstantRecord.write_status("Note", id)` is `returned` with the reason and the words. After a restart it still is. `amend!("title" => ...)` brings the record back and it is `waiting`.
- AE3. A create and an edit queued on it are both refused. `retry!` sends one create holding both.
- AE4. A held write amended stays held for what is left of its time, and the first text never leaves the device.
- AE5. A list of 200 notes takes as many queries as a list of 2.

### Scope Boundaries

- Not a history of writes, only the last.
- Not presence or read receipts (R5).
- A waiting write cannot be let go: it may already be on its way.
- Kotlin is not drawn.

## Planning Contract

### Key Technical Decisions

- KTD1. `InstantRecord::WriteStatus` in `lib/instant_record/write_status.rb` is computed, not stored. Sources: newest outbox row of the record (and `mutator` rows that touched it), active `SyncNotice` rows (and mutator notices that touched it), `quarantined:` metadata, the settled mark. Order: anything queued, then anything returned, then settled, then none. A newer queued write outranks an older returned one, whose count stays in `returned`; once nothing is queued the returned one shows again (R6).
- KTD2. On an accepted result `Client` sets `SyncMetadata` `settled:<Type>:<id>` to the moment this device heard. A skipped (overwritten) result sets none, and an accepted destroy removes the mark instead. One short row per record this device wrote. It goes with the record when destroyed, evicted from its window, or reset with its identity. No migration.
- KTD3. A 5xx-quarantined write is read from its ledger as `returned`, kind `failed`. Acting on it first turns the entry into a `SyncNotice`, so retry and dismissal have one path and the ledger's own API is unchanged.
- KTD4. `retry!` and `amend!` on several returned writes of one record send one write: their changes merged oldest first, as a create when one of them is a create, with the overrides last. The others are dismissed. `SyncNotice#retry!` does the write. It also learns to retry a mutator, which it raised on.
- KTD5. `amend!` on a held write saves the record with the held mutation named on it. `Syncable#record_outbox_mutation` then merges the saved changes into that outbox row with a new clock, keeps its `release_at` and `rollback_payload`, and inserts no row. A `waiting` one queues another write behind it, because the first may be in flight.
- KTD6. The `notices` bridge carries the new actions (`write_statuses`, `write_amend`, `write_retry`, `write_let_go`). No new export, header or shim. `SyncNoticesController` and the worker's form route get `sync_notices/records/:type/:id/...`. `write_statuses` is a readonly, idempotent action in the worker. The three writing actions go the way of retry and fork everywhere: `unlisted_changes` and `notify_changed` in the bridge, a saved database and a sync kick in the worker, `schedule.request()` in AppHost.
- KTD7. A pure acknowledgement stays quiet. Surfaces that show an unsettled status redraw on the `drain` notification (web) or after a pass that pushed (native), and at the moment a hold ends.
- KTD8. The screen element is `write_standing(facts, amend: "")` and takes `status.facts`, a hash of strings: the phone's compiler types methods by name over the whole app, so the element must not share `write_status`.
- KTD9. On the server `write_status` is `none` without a query.
- KTD10. `on_returned_write` runs at the three places a write comes back: a rejected or skipped result, the 5xx ledger and an inbound conflict. It runs after the transaction of each, and an error in it is logged and does not stop the sync.

### Assumptions

- The reason shown for several returned writes is the create's when one was refused, else the newest; `reasons` holds all.
- `at` for `settled` is when this device heard, not the server's clock.
- Marks are not kept for records accepted before this version: those say `none`.

### Sequencing

U1, U2, then U3 to U5 in any order, U6 last.

## Implementation Units

### U1. The status and its actions

- **Goal:** R1 to R7, R9, R10 in Ruby.
- **Requirements:** R1-R7, R9, R10; AE1-AE5.
- **Files:** `lib/instant_record/write_status.rb` (new), `lib/instant_record/client.rb`, `lib/instant_record/syncable.rb`, `lib/instant_record/sync_notice.rb`, `lib/instant_record.rb`, `lib/instant_record/compiler/gem_vendor.rb`, `test/write_status_test.rb` (new).
- **Approach:** KTD1-KTD5, KTD9, KTD10.
- **Test Scenarios:** each state; long offline spell; several queued; returned after `forget_database` and reconnect; 5xx ledger; mutator; held amend and let go; query count for 2 and 200; mark removed on destroy, eviction and reset; callback once at each of the three places, and an error in it; an accepted destroy leaves no mark.
- **Verification:** `bundle exec rake test`.

### U2. Bridge and parity

- **Goal:** the same answers in every runtime.
- **Requirements:** R1, R2, R4.
- **Dependencies:** U1.
- **Files:** `lib/instant_record/compiler/entry_builder.rb`, `lib/instant_record/testing/**`, `compiled/pipeline/native/instant_record_native.h` (comment), `test/dual_runtime_parity_test.rb`.
- **Approach:** one `WriteStatus.answer(input)` for the bridge and for the CRuby host; a parity scenario compares waiting, returned, amended, settled.
- **Test Scenarios:** scenario in CRuby always; WASM and native when compiled.
- **Verification:** `InstantRecord::Testing.verify_parity`, and one native build under the lock.

### U3. ERB

- **Goal:** `instant_record_write_status(record)`, with a batch form for lists.
- **Requirements:** R3, R5, R8.
- **Dependencies:** U1.
- **Files:** `app/helpers/instant_record/write_status_helper.rb`, `app/views/instant_record/write_statuses/_write_status.html.erb`, `app/controllers/instant_record/sync_notices_controller.rb`, `config/routes.rb`, `lib/instant_record/engine.rb`, `compiled/web/src/reactor-runtime.js`, `compiled/web/src/main.js`, tests beside each.
- **Test Scenarios:** words of each state, escaping, forms only for `actions`, open-redirect guard, server draws nothing.
- **Verification:** gem tests and `node --test compiled/web/src/*.test.js`.

### U4. React

- **Goal:** `useWriteStatus`, `useWriteStatuses`, `WriteStatus`.
- **Requirements:** R3, R5, R8.
- **Files:** `frontend/write-statuses.js`, `frontend/write-status.js`, `frontend/index.js`, `frontend/write-statuses.test.js`.
- **Test Scenarios:** one call for many records; refresh on drain and at release; actions; failure keeps the last list.
- **Verification:** `node --test frontend/*.test.js`.

### U5. Ruby screens and SwiftUI

- **Goal:** `write_standing` drawn on the phone.
- **Requirements:** R5, R8.
- **Files:** `lib/instant_record/native/screen.rb`, `sig/instant_record/native.rbs`, `test/native/sample_screen.rb`, `native/ios/InstantRecordNative/Sources/InstantRecordNative/WriteStatus.swift` (new), `ScreenView.swift`, `AppHost.swift`, tests.
- **Test Scenarios:** element parity, Spinel sample, decode, actions reach the engine, redraw after a push only when an unsettled status shows.
- **Verification:** Spinel sample test, `swift test`, simulator `xcodebuild`, `native:audit[check]`, native build.

### U6. Docs

- **Goal:** README, `docs/ios`, CHANGELOG, CONCEPTS.
- **Requirements:** R5.
- **Files:** `README.md`, `docs/ios/write-status.md`, `docs/ios/README.md`, `docs/ios/ruby-screens.md`, `CHANGELOG.md`.
- **Verification:** links resolve.

## Verification Contract

`bundle exec rake test`; `node --test compiled/web/src/*.test.js frontend/*.test.js`; `swift test` and an iOS Simulator build of `InstantRecordNative`; `bundle exec rake "native:audit[check]"`; the Spinel sample test; one native build under `/tmp/ir-compile.lock`; `cd demo && bin/rails test` when the demo changes.

## Definition of Done

Every requirement has a test that fails without it, the commands above pass or their failure is reported, docs say what `settled` does not mean, and no abandoned code is left.
