# Concepts

Shared domain vocabulary for this project — entities, named processes, and status concepts with project-specific meaning. Seeded with core domain vocabulary, then accretes as ce-compound and ce-compound-refresh process learnings; direct edits are fine. Glossary only, not a spec or catch-all.

## InstantRecord sync

### Outbox
The local durable queue of mutations written on the device that have not yet been acknowledged by the authoritative server.

Writes are committed locally first, may be held temporarily for undo before release, drain in bounded batches during a **Sync pass**, and are quarantined into a **Sync notice** if the server permanently refuses them.

### Sync pass
One bounded synchronization exchange between a client's local database and the authoritative server.

A pass evicts rows past each **Sync window**, drains ready **Outbox** mutations, and either bootstraps an uninitialized database or pulls inbound changes after the saved cursor — never both in the same pass. When a pass or stream event triggers a server reset, a follow-up pass bootstraps the cleared database.

### Sync scope
A per-model ownership boundary that restricts a model's rows, change stream, and writes to the visitor or account identified on the request, keeping private records isolated across clients.

### Sync partition
A tenant or workspace slice of a synced model (such as one shared mailbox) that a client activates and syncs independently of other partitions, authorized per requester on the server.

### Sync window
The newest contiguous slice of a syncable model's rows that a fresh client receives on bootstrap, declared with a positive limit and optional partition key.

Older records outside the window are loaded on demand as a **History page** and evicted again on later **Sync pass**es when they fall past the window.

### History page
One keyset-paginated batch of older records fetched into the local database behind a **Sync window**, keyed by a composite cursor (typically creation time plus identifier).

Serving a history page reaches the authoritative server only when the requested slice is not already contiguous locally, and never advances the live change cursor.

### Sync notice
A persisted local record of an **Outbox** mutation that the server rejected or conflicted with, kept until the user retries, amends, forks, or dismisses it.

Notices belong to the active user session and are cleared alongside unsent UI state when the active identity changes.

### Shell snapshot
A prebuilt SQLite database file matching a schema fingerprint that hydrates a brand-new client on first boot before falling back to a bootstrap **Sync pass**.

A shell snapshot is skipped when an existing database is restarting after a server reset so local state outside the reset scope is preserved.

## Compiled and native runtimes

### Compiled runtime
The ahead-of-time compiled form of the Rails application's client-eligible Ruby (models, controllers, views, or **Native screen**s) that runs locally against an embedded SQLite database — either as a WebAssembly module in a browser worker or as a native C library linked into a mobile app.

### Live prop
An Inertia page prop bound to one or more synced models so that local database changes automatically trigger a throttled partial reload or surgical in-place row patch from the **Compiled runtime**.

### Native screen
A declarative mobile screen written in Ruby that renders a tree of typed UI nodes to JSON for the host's native renderer and handles user taps and form submissions as actions against the local database.

### Development engine
A local Rails process running in client mode against isolated SQLite replicas that stands in for the **Compiled runtime** during native app development, reloading edited screens and models without rebuilding the native library.

### Database lease
A single-transaction, page-level borrow of a native app's WAL-mode SQLite database that lets an embedded web view's WebAssembly SQLite read and atomically commit whole database pages without opening a second conflicting SQLite handle on the same file.

## Demo conversation UI

### Fragment contract
The server-rendered HTML partial (and its data attributes) that both the Rails server and the **Compiled runtime** emit as the single shape for conversation state, so client JavaScript reads cursors and pagination flags from those attributes instead of a parallel JSON API.

### History sentinel
The server-rendered slot above the oldest message that shows the state of **History page** loading (idle, loading, offline, or beginning reached) and updates in place so the message list never shifts.

It does not trigger loading on its own; scrolling within a threshold distance near the top of the message scroller (earlier called the *prefetch margin*) starts the next load.

## Flagged ambiguities

- An early Slack demo plan preferred "HTML+Rails only" and rejected Stimulus controllers; demo UI JS now conventionally uses Stimulus. The plan's anti-Stimulus stance is historical for that decision record, not current guidance.
