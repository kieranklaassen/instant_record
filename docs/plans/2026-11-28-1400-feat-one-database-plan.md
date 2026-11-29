---
title: One Database per Device - Plan
type: feat
date: 2026-11-28
topic: one-database
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-plan-bootstrap
execution: code
---

# One Database per Device - Plan

## Goal Capsule

- **Objective:** A release taken over the air reads and writes the phone's own SQLite file. Ruby screens, pages of the library and pages of a release see the same rows at once, with no network.
- **Stop conditions:** Corruption is worse than not shipping. If one file cannot be shared safely, build the relay and say why, or stop and report.
- **Execution:** On `feat/one-database`, local commits only. Nobody is at the keyboard: assumptions are recorded here.

## Requirements

- R1. A release that can share keeps no records of its own in the web view.
- R2. One owner at a time. Two engines never hold a transaction on the file together.
- R3. A process killed at any point leaves a file that passes `PRAGMA integrity_check` and holds every write that was answered, and no half of another.
- R4. A release whose schema is not the library's does not touch the file. No row is lost in going from one to the other.
- R5. A queued write keeps its id. Only the library syncs the file.
- R6. A release, a library or a package that does not support this behaves as it does today.
- R7. Only this app's own pages reach the bridge, and one account's page never reaches another account's file.
- R8. A release is tried on a copy of the file, so a broken one harms nothing.

## What the evidence says

- The library does not keep a plain file. It opens it in WAL mode, with a 256 MB memory map and a pool of 8 connections (`runtime/db.rb` of the emitted tree; seen live: header bytes 18 and 19 are 2, and 465 KB of a new database lay in `-wal`). The WASM SQLite is built with `SQLITE_OMIT_WAL`. Reading and writing the raw file from the bridge, as the task first supposed, misses what is in the WAL and corrupts it on write.
- The WASM SQLite journals in memory with `synchronous = 0`. Page writes passed straight through have no protection from a kill in mid-transaction.
- A second SQLite linked into the process (Apple's) would share POSIX locks with the first, which is the documented way to corrupt a file. Ruled out.
- `sqlite_dbpage` (a compile option of the SQLite the library already carries, 3.54.1) reads and writes whole pages inside an ordinary transaction, through the WAL, with that SQLite's own locks.
- `unix-dotfile` is the WASM SQLite's lock: a directory in the worker's memory file system. Its removal marks the end of each transaction, which the worker can see.

## Decisions

- KTD1. **The library's own SQLite serves the pages**, on its own connection, through `sqlite_dbpage`, under `BEGIN IMMEDIATE`. WAL, locking and crash safety stay SQLite's. Rejected: raw file reads and writes (above); byte-range locks in the bridge (OFD locks do work within one process on macOS, verified, but solve only the locking half); the library closed while a release owns the file (Ruby screens would go dark, or need a second way to be drawn).
- KTD2. **A lease for each call into the WASM module.** It parks the engine's thread, so a Ruby screen waits for at most one call. The worker keeps what SQLite writes in memory, and hands it over at the end of the call in one commit, up to the last finished transaction. A trap, a refused commit or a call that leaves a transaction open drops the rest and the instance with it. A lease unused for 3 seconds, or 15 seconds old, is rolled back.
- KTD3. **Page 1 is read with the header of a rollback database** (bytes 18 and 19) and a change counter of the bridge's own, which moves when anyone else wrote. The WASM SQLite runs with `locking_mode = NORMAL` when the host says `shared`, so each transaction looks at that counter.
- KTD4. **Schemas must be the same.** The signed list carries `database`: a format number and the schema fingerprint the library also carries. Not the same: the release keeps a database of its own, as today. One that shared before and no longer can leaves the pages to the library. Migrating the file from a release is refused: an older library would then write it.
- KTD5. **The library syncs.** In a release that shares there is no drain, stream or fill; its `sync` asks the host for a pass.
- KTD6. **Trials on a copy**, made with the backup API.
- KTD7. **A release's own database left over** from before sharing: drained before the change when there is a network, and what is still queued in it is carried over with its ids by the first worker that can open it.

## Units

- U1. `compiled/pipeline/native_pages.c`, the header, `NativeBuild`, `LibraryEngine`. Tests: a C harness over the real SQLite with a pool in WAL mode, killed in mid-commit.
- U2. `DatabaseLender.swift`, `LocalPages`, `Releases`, `HybridSite`, `HybridTab`, `AppHost`, `ReleaseTrial`. Swift tests.
- U3. `compiled/web/src/shared-database.js`, `app-host-core.js`, `reactor-runtime.js`, `main.js`; `EntryBuilder`. Node tests.
- U4. `database` in the release list. Ruby test.
- U5. Proof with the real library and site in a WKWebView, in the iOS Simulator too. `docs/ios/updates.md`.

## Assumptions

- A schema change reaches a phone's shared file only with an App Store build.
- A release's pages hold what the library holds: no background fill of history.
