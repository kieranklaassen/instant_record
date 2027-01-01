# Ruby screens compiled to a native library: what held

Date: 2026-11-19. Answers `docs/plans/2026-11-19-0630-feat-native-ruby-views-plan.md`, units U1 to U4 (originally run on Linux x86_64 before iOS linking landed; build references below reflect the pure-Ruby compiler pipeline).

## The answer

The demo, with screens written in Ruby (`InstantRecord::Native::Screen`), goes through Roundhouse and Spinel and comes out as a C library that renders screens as JSON, takes taps, and syncs with the Rails endpoint. A screen compiled with Spinel prints the same bytes as under CRuby (`test/native_spinel_test.rb`), and integration tests drive the built library against the sync endpoint (`demo/test/integration/native_inbox_test.rb` and `demo/test/integration/native_demos_test.rb`).

## What was believed and was wrong

- **A class may define `to_json`.** The compiled runtime gives every object a `to_json` of its own and that one won, so a screen printed the runtime's generic JSON. A node now writes itself with `json` (`lib/instant_record/native/node/writer.rb`). Under Spinel, pick a name the runtime does not own.
- **The browser's SQLite settings carry over.** `PRAGMA locking_mode = EXCLUSIVE` and `journal_mode = MEMORY` suit one in-memory connection in a worker. Against a file on disk the app's second connection failed with "database is locked". `InstantRecord::Compiler::EntryBuilder.write_native_entry` drops both and sets only `cache_size = -4000`.
- **The browser's entry is the native entry with the host swapped.** It also sets `InstantRecord::Client.streaming = true`, because in the browser the page holds the event stream and the worker never polls. Left in, a native `sync` pushed and bootstrapped but never pulled again. A review found it, since the first tests fed every remote change through `stream`. The native entry turns streaming off, and `native_inbox_test.rb` syncs twice with a server write between.
- **The demo still compiled on `main`.** It did not: at the time, the demo's server-only `MailShell` and `Email::ShellBuildJob` (since replaced by `InstantRecord::Shell`) named `Mailbox`, which the client staging omitted, and Roundhouse stopped at emit. Server-only code that names a non-staged class has to stay out of the staged client tree (inside `server_only` or unreachable from local-first routes under `InstantRecord::Compiler::AppStage`).
- **A lookup's fallback can be a harmless default.** The generated `case` that finds a screen by name (`NativeScreens.find` in `EntryBuilder`) returned an empty screen for a name nobody wrote, where CRuby raised. It raises `ArgumentError` now, and the host reports the message through `ir_error`.

## Smaller facts

- Roundhouse rejects a nested `def` inside `server_only` or `browser_only`. `InstantRecord::Compiler::GemVendor` (`lib/instant_record/compiler/gem_vendor.rb`) runs `AstLowerer` across `app/models/`, `app/controllers/`, `app/helpers/`, `app/screens/`, and `lib/instant_record/` to strip `server_only` and unwrap `browser_only`/`client_only` blocks before Roundhouse sees them.
- The runtime writes `storage/secret_key_base` under the working directory when `SECRET_KEY_BASE` is unset. The shim (`compiled/pipeline/native_shim.c`, `fresh_secret`) sets a fresh one at boot, since a phone app cannot write beside its binary.
- Spinel's FFI copies a string result, so the shim may free a slot after handing it over.
- A node's fields are strings. A `nil` or an integer given to `text` or `id:` builds a tree and fails in `json`.

## Open

- `libspinel_rt.a` is still linked beside `libinstant_record_app.a` for cross-compiled iOS targets (`lib/instant_record/compiler/native_build.rb`), not archived inside it.

*(Resolved since the initial run: render and action inputs now use JSON objects rather than newline-separated fields; screen naming lives once in `InstantRecord::Native.class_name`, called by `EntryBuilder.discover_screens`; and `compiled/pipeline/native/instant_record_native.h` documents that `ir_exchange_fn` blocks and must enforce a timeout.)*
