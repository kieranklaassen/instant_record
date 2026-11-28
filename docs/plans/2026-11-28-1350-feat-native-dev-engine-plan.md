---
title: Native Development Engine - Plan
type: feat
date: 2026-11-28
topic: native-dev-engine
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-plan-bootstrap
execution: code
---

# Native Development Engine - Plan

## Goal Capsule

- **Objective:** A developer saves a Ruby screen, model or view and sees it in the running iPhone app about a second later, with the app's local records, queued writes, notices and place kept.
- **Means:** The app's Ruby runs under CRuby on the Mac, over a SQLite replica for each app and simulator, and answers the Swift `Engine` protocol (KTD1, KTD2).
- **Authority:** Requirements win over decisions, and decisions over units. `AGENTS.md` and the common brief of 2026-11-28 govern delivery.
- **Execution profile:** One branch, `feat/native-dev-loop`. Commits only. No push, no merge, no pull request.
- **Stop conditions:** The shared bridge cannot run under CRuby, or a web page can be shown to drive the engine.
- **Remaining work:** The caller merges.

---

## Product Contract

### Summary

`bin/rails instant_record:dev` starts Rails and, beside it, a development engine. A debug build finds the engine through its own server and uses it for everything it would ask of the compiled library. Saving a file redraws the app. `bin/rails instant_record:dev:parity` then says whether the compiled library draws the same.

### Problem Frame

An edit to a Ruby screen needs a build of 8 to 30 minutes, or `-dev YES`, which has no database, no sync and no notices, and shows an edit after a pull. So the fast loop turns off what the library is for.

### Requirements

**The engine**

- R1. The engine answers `boot`, `open`, `render`, `action`, `sync_plan`, `sync`, `stream`, `cursor`, `notices`, `history`, `request` and `routes` with the compiled library's inputs and outputs, and gives its notice and error after each.
- R2. Its data is a SQLite file on the Mac, one for each database of each app on each simulator. Data removed on the phone is removed there.
- R3. Offline use, optimistic writes, rejections and notices are the gem's own `Client` code. A switch simulates having no network.
- R4. Pages drawn on the device are drawn by it, from the app's own router, controllers and views.
- R5. One command starts it.

**The loop**

- R6. Saving a file in `app/screens`, `app/widgets`, `app/models` or `app/views` redraws what is on show within about a second, over a connection kept open.
- R7. A redraw keeps the screens pushed, the sheet and what is typed.
- R8. An error is shown over the screen and goes with the next good save.

**The app**

- R9. A debug build of a generated app uses the engine when it answers at launch, and the library otherwise.
- R10. A release build contains none of it.

**Trust**

- R11. It answers in a local environment, to a local request, in JSON, with no CORS headers.
- R12. A web page in the developer's browser cannot drive it, also by DNS rebinding.

**Proof**

- R13. A command renders each screen with sample params under CRuby and in the compiled library, and lists where the trees differ.
- R14. The time from save to screen is measured in the simulator and reported.
- R15. `docs/ios/getting-started.md` describes the loop.

### Scope Boundaries

- Considered and not built: changing engine while the app runs. The two have different databases, so a swap would change a person's rows under them. The choice is made at launch.
- Considered and not built: a real iPhone over the network. R11 allows local requests only. A phone falls back to the library.
- Considered and not built: several databases in one Rails app (`connects_to`). Only the primary one is the replica.
- Considered and not built: the prebuilt shell snapshot in this mode. It is a file the phone downloads, and the replica is on the Mac. The bootstrap gives the same rows.
- Considered and not built: cutting the web view's own requests when offline is simulated. Those are server pages, which have no offline.
- `HTTPEngine` and `native_dev` stay, because apps generated earlier name them.

## Planning Contract

### Key Technical Decisions

- KTD1. **A second Rails process, booted as the client, with no way to the server's database.** `InstantRecord.browser?` is decided as classes load (`server_only`, `client_only`), so one process cannot be both the server and the phone. Before `initialize!` the process sets `InstantRecord::Host`, as the compiled app's host adapter does, drops every `DATABASE_URL`, and replaces all the app's database configurations with SQLite files of its own. A database other than the primary one is an empty file, so its tables are missing and never the server's.
- KTD2. **The bridge is the compiled one.** `EntryBuilder.bridge` gives the Ruby that Spinel compiles. The process evaluates that same text, with its slots in memory, and replaces only what names the compiled web server and SQLite adapter (`handle_request`, the outbox export and import, `open`). Sync cannot drift from the compiled app, and an edit another branch makes to the bridge is in both. As the compiled `open` does, it compares the synced models with `compiled_models` and forgets the cursor when they differ, on open and after each reload.
- KTD3. **The app makes every network request.** `sync` asks for the network in the middle of a call. The call is then answered with the request, and the app sends the answer in a second message, so `AppHost` keeps its rule that a pass is answered from what was fetched.
- KTD4. **One Ruby thread runs everything.** Calls, reloads and database changes are jobs on it, as the app has one engine thread. State `Client` holds in memory is kept for each session and put back before its call.
- KTD5. **A small HTTP server of its own, on 127.0.0.1, on a free port.** No server gem is certain to be in an app's bundle, and the connection kept open must not hold one of Rails' threads.
- KTD6. **Found through Rails, opened with a key only a file holds.** The engine writes its address and a random key to a 0600 file in a 0700 folder under `tmp`. `POST <mount>/native/dev` answers with the file's path and nothing else. An app in the simulator runs as the developer and reads it. That ties an app to its own project, with no port to agree on, and no other user of the Mac and no web page is handed the key. The app asks only a loopback server.
- KTD7. **What a browser always sends is refused.** Both doors refuse a request with `Origin`, `Referer`, `Cookie`, `Forwarded`, or any `Sec-` or `X-Forwarded-` header, and one whose raw `Host` is not a loopback name. Both require a header a page cannot send without a preflight, and answer no preflight. The engine's door also needs the key, compared in constant time. The `Host` rule is what stops DNS rebinding.
- KTD8. **The replica is named by the phone's own file.** The app makes sure a file is at the database path, empty when the library never wrote one, and keeps a random name on it as an extended attribute. A file that is deleted takes its name with it, so the next open gets an empty replica. An empty file is a new database to the library. The simulator's identifier is part of the name, so a cloned simulator has its own.
- KTD9. **The schema is `db/schema.rb`, read for SQLite.** PostgreSQL-only words are mapped, and it is only ever loaded into a new file. A changed schema builds a new file beside the old, copies every row of every table on the columns both have, then swaps them and keeps the old one as a backup. That keeps held writes, notices and rows with no server. The file carries `schema_version` and `compiled_models` as the compiled app writes them.
- KTD10. **An unparsable save keeps the old classes.** A syntax error is found before anything is unloaded, so sync goes on. An error on load is kept and every screen answers with it until a save is good.
- KTD11. **The app says when it has drawn.** It answers a redraw's number after the frame that shows it, so the command prints the time from the file's own modification to the screen.
- KTD12. **Sample params are in `config/native_samples.yml`, not in the screens.** A hash in a screen's file is compiled and can loosen the type of every screen's params.

### High-Level Technical Design

```mermaid
sequenceDiagram
  participant App as Debug app
  participant Rails as Rails (port 3000)
  participant Eng as Development engine (127.0.0.1)
  App->>Rails: POST native/dev (JSON, loopback)
  Rails-->>App: where the key file is
  App->>Eng: POST /call boot
  App->>Eng: GET /events (kept open)
  App->>Eng: POST /call sync
  Eng-->>App: wants GET events?after=7
  App->>Eng: POST /answer (what was fetched)
  Eng-->>App: out, notice
  Note over Eng: a file is saved, checked, reloaded
  Eng-->>App: redraw 12
  App->>Eng: POST /call render
  App->>Eng: POST /drawn 12
```

```mermaid
stateDiagram-v2
  [*] --> Good
  Good --> Unparsable: save does not parse
  Good --> Unloadable: save raises on load
  Unparsable --> Good: good save
  Unloadable --> Good: good save
  Unparsable --> Unloadable: parses, raises on load
```

```mermaid
flowchart TB
  L[Debug app boots] --> A{Server is loopback?}
  A -->|no| Lib[Library]
  A -->|yes| B{native/dev answers?}
  B -->|no| Lib
  B -->|yes| C{engine boots the replica?}
  C -->|no| Lib
  C -->|yes| Dev[Development engine until the app ends]
```

### Assumptions

- `app/widgets` does not exist today: a widget is a file in `app/screens`. It is watched all the same. All of `app` is watched, since controllers and helpers draw pages too.
- A simulator counts as a local request. A real iPhone does not.
- Discovery needs no setting: running the command is the consent.
- Writes made in the development replica and in the phone's own file are two queues. Each goes out when its database is open.
- With the engine gone mid-session the app says so over the screen and reconnects.

### Risks

- CRuby takes Ruby the compiler refuses. R13 and the static linter are the answer, and the guide says to run them.
- Client code that enqueues a job or sends mail can do so here, and cannot in the compiled app. Mail is not delivered from this process.
- Another branch edits `AppHost`, `LocalPages` or the generator templates. Edits there are a few lines.

## Implementation Units

### U1. The client process

- **Goal:** A Rails app boots as a client on SQLite and answers the entries.
- **Requirements:** R1, R2, R3, R4
- **Files:** `lib/instant_record/native/dev/boot.rb`, `lib/instant_record/native/dev/bridge.rb`, `lib/instant_record/native/dev/replica.rb`, `lib/instant_record/native/dev/pages.rb`, `lib/instant_record/native/dev/runtime.rb`, `test/native_dev_runtime_test.rb`, `test/native_dev_replica_test.rb`
- **Approach:** KTD1, KTD2, KTD4, KTD8, KTD9. A page is dispatched to the app's own Rack stack, without host authorization, reloading and forgery checks, which `LocalPages.own` stands for. Only the routes the compiled app would hold are answered.
- **Patterns:** `lib/instant_record/testing/cruby_host_bridge.rb`, `compiled/pipeline/native_shim.c`.
- **Test scenarios:**
  - A write by `action` queues one outbox row, and the notice lists it.
  - `sync_plan`, then `sync` with an applied result, empties the outbox.
  - A rejected result restores the row and gives a notice, and `notices` lists, retries and dismisses it.
  - `sync` offline leaves the write queued and raises nothing.
  - Opening another database shows its rows and not the first's. One that will not open leaves the first open.
  - Two sessions with a half-received stream frame each do not mix.
  - An unknown entry and an unknown screen give the library's error text.
  - A schema with `jsonb`, `uuid`, an extension and a foreign key to an unsynced table loads. A changed schema keeps queued and held writes, notices and rows.
  - A server database that is configured is neither read nor written, also by a model with `connects_to`.
  - A model that begins to sync makes the next pass a bootstrap.
- **Verification:** The unit tests, and the demo's screens through a real process.

### U2. The server and the watcher

- **Goal:** Calls, the kept connection and reloads over HTTP, safe from a web page.
- **Requirements:** R6, R8, R11, R12
- **Dependencies:** U1
- **Files:** `lib/instant_record/native/dev/server.rb`, `lib/instant_record/native/dev/watcher.rb`, `lib/instant_record/native/dev/doors.rb`, `app/controllers/instant_record/native_dev_controller.rb`, `config/routes.rb`, `test/native_dev_server_test.rb`, `test/native_dev_watcher_test.rb`, `demo/test/integration/native_dev_engine_test.rb`
- **Approach:** KTD3, KTD5, KTD6, KTD7, KTD10, KTD11.
- **Test scenarios:**
  - No key, a wrong key, an `Origin`, a `Sec-Fetch-Site`, a `Cookie`, a `Host` of another name, a form content type and an `OPTIONS` are each refused, and none runs a call.
  - A call that wants the network is continued by its answer. One never answered ends as offline and frees the thread.
  - A save pushes a redraw. A save that does not parse makes `render` answer with file and line while `cursor` still works. The next good save clears it.
  - A client that went away does not stop the others.
  - `native/dev` is 404 in production, from another machine, with no engine running, or with a dead one's file.
- **Verification:** Tests, and a page in a real browser that tries each way in.

### U3. The command

- **Goal:** `bin/rails instant_record:dev`, with `:offline`, `:online` and `:reset`.
- **Requirements:** R3, R5
- **Dependencies:** U2
- **Files:** `lib/tasks/instant_record_dev.rake`, `lib/instant_record/native/dev/command.rb`, `lib/instant_record/native/dev.rb`, `test/native_dev_command_test.rb`
- **Approach:** It uses a server that already answers at `PORT`, and starts `bin/rails server` otherwise. Typing `o` turns the network off or on. Both children end with it.
- **Test scenarios:**
  - Outside a local environment it stops with a sentence.
  - A server that answers is not started twice.
  - Both children end on an interrupt, and the key file goes.
- **Verification:** Run in the demo.

### U4. The app

- **Goal:** The debug app uses it, redraws, and shows errors.
- **Requirements:** R4, R7, R8, R9, R10
- **Dependencies:** U2
- **Files:** `native/ios/InstantRecordNative/Sources/InstantRecordNative/Development.swift`, `.../DevelopmentView.swift`, `.../AppHost.swift`, `.../ScreenView.swift`, `.../HybridView.swift`, `.../LocalPages.swift`, `lib/generators/instant_record/ios/templates/App.swift.tt`, `.../HybridApp.swift.tt`, `native/ios/Inbox/Inbox/InboxApp.swift`, `native/ios/InstantRecordNative/Tests/InstantRecordNativeTests/DevelopmentTests.swift`, `test/native_xcode_project_test.rb`
- **Approach:** All of it inside `#if DEBUG`. `AppHost` asks its engine whether it is developing. Nothing is added to the `Engine` protocol.
- **Test scenarios:**
  - No answer, a 404, or a server that is not loopback: the library boots and every call goes to it.
  - An answer: calls go to the engine, and a wanted request is answered from what the host fetched.
  - A redraw keeps the path, the sheet and the typed values.
  - An error is published, and a good draw clears it.
  - Offline: a pass reports offline, the stream stops, history and file transfers fail, and all come back.
  - An engine that was started again is found again. After a lost answer, an `action`, a `request` that is not a GET, and a `notices` that is not a list are not sent again.
  - A deleted database file gets another replica, and a copy of one on another simulator does too.
- **Verification:** `swift test`, a simulator build, a release build searched for the names, and the running app.

### U5. Parity

- **Goal:** `bin/rails instant_record:dev:parity`.
- **Requirements:** R13
- **Dependencies:** U1
- **Files:** `lib/instant_record/native/dev/parity.rb`, `lib/tasks/instant_record_dev.rake`, `test/native_dev_parity_test.rb`
- **Approach:** KTD12. Each side gets its own copy of one replica. A widget is drawn once for each family.
- **Test scenarios:**
  - Equal trees report nothing and exit 0. A text, a missing child and an error on one side are each named by path and exit 1.
  - A screen with no samples is drawn with no params.
  - A missing library, and one older than a screen, are said.
  - A replica's `schema_version` stops the library from running old migrations on it.
- **Verification:** The demo's screens against its compiled host.

### U6. Guide and measurement

- **Goal:** R14 and R15.
- **Dependencies:** U3, U4, U5
- **Files:** `docs/ios/getting-started.md`, `native/ios/README.md`, `CHANGELOG.md`
- Test expectation: none -- documentation and a measurement.
- **Verification:** Every command in the guide is run.

## Verification Contract

| Command | Proves |
|---|---|
| `bundle exec rake test` | the gem |
| `cd demo && PARALLEL_WORKERS=1 bin/rails test` | the demo, on a throwaway PostgreSQL |
| `swift test` in `native/ios/InstantRecordNative` | the Swift package |
| `xcodebuild -scheme InstantRecordNative` for the simulator, debug and release | it builds, and release has none of it |
| `bundle exec ruby -Itest -Ilib test/native_spinel_test.rb` | only if compiled Ruby changed |
| the app in a simulator named `ir-idea3` | R6 to R9, R14 |

## Definition of Done

- Every requirement is met, or its gap is in the report.
- Nothing compiled into the library changed, or a native build passed.
- The simulator, database and servers made for this are gone.
- No code from an approach that was dropped remains.
