# The Inbox on Inertia and React: what held

Date: 2026-11-19. Answers `docs/brainstorms/2026-11-19-inbox-inertia-react-requirements.md`.

## The answer

InstantRecord works under Inertia, and the page stays an ordinary Inertia page. Its state is its props and its address. Reading is a partial reload, writing is a form post, and nothing holds a second copy of the data. What the page does hold is small and short-lived: the marks, held archives and replies that are on their way, laid over the props until the next reload answers.

Inertia 3 already has the two seams this needed, and the gem's `frontend/` package fills each with one small file:

- **Live props.** A page object names, under `liveProps`, the events each prop listens for, and Inertia reloads a prop when its event arrives: throttled, paused in a hidden tab, repeated on reconnect. `frontend/live.js` is a transport over the gem's `instant-record:records-changed`, with one event per synced model.
- **A pluggable HTTP client.** In the compiled runtime `frontend/http.js` sends Inertia's requests to the app's own controller in the worker, so a partial reload is answered by the local database and no request reaches Rails.

`createInertiaApp({ ...instantRecord(), resolve, setup })` wires both.

## How a change reaches the screen

1. Sync or a local write touches the local database and the gem fires its event.
2. Inertia marks the props made of the changed models dirty and reloads them, once per burst.
3. The controller answers from the local database. Inertia merges the props and re-renders.
4. Rows are memoized on their own data, so a change to one conversation redraws one row. The list is virtual, so only the rows on screen exist.

A new conversation is `useForm`: Rails redirects back and the answer carries fresh props. A reply, a mark and an archive are `write`, a form post that does not visit, followed by one partial reload, with the change drawn at once from the page's own overlay.

## What it cost

About 400 lines at first, about 900 after the polish, none of which knows about mail. They ship in the gem, in `frontend/`, as a package an app installs with `npm install "$(bundle show instant_record)/frontend"`:

| File | Job |
| --- | --- |
| `live.js` | The live transport |
| `http.js` | The HTTP client for the compiled runtime |
| `window.js` | `useLiveWindow` (a list prop that widens with the scroll), `useLiveParam` (a query parameter and the props that depend on it), `useStableRows` |
| `LiveList.js` | A react-virtuoso list that holds the reader's place while rows arrive above |
| `keyboard.js`, `focus.js` | `useKeyboardNavigation`: a focused row, a scroll registry, focus that survives a redraw |
| `chord.js`, `shortcuts.js` | `useShortcuts`: one table of bindings (keys, label, group, when it applies) that the key handler, the key list and the key caps on buttons all read |
| `range.js`, `selection.js` | `useSelection`: a set of selected ids with an anchor, a range to any row, select all |
| `held.js`, `undo.js` | `useUndoable`: a write held for five seconds so it can be taken back, sent when the time passes or the page is left |

The second half of that table came with the polish of 2026-11-19 (`docs/plans/2026-11-19-0536-feat-inbox-polish-plan.md`), which also added `write` to `http.js`: a form post that does not visit, so marking twenty rows does not redraw the page twenty times. The package has since added `files.js` / `file.js` (`fileStore`, `useFile`), `notices.js` / `sync-notices.js`, and `write-status.js` / `write-statuses.js` (`frontend/index.js`). The files that hold logic and no React are tested directly with Node (`frontend/*.test.js`), since the package has no dependencies of its own to import React from.

In Ruby, `lib/instant_record/inertia/renderer.rb` adds `live:` to `render inertia:` (with `X-Instant-Record-Reads` read tracking), and `lib/instant_record/inertia.rb` provides `InstantRecord::Inertia::Page` (`JsonObject`, `JsonArray`), shared by Rails and the compiled WASI/Spinel runtime so one controller path builds the Inertia page object and `liveProps` on both sides.

## What the change signal says

`instant-record:records-changed` carries `detail.changes`, a list of structured row deltas `{ type, id, op, changed_columns, attrs }` bounded by `InstantRecord::Client::MAX_LISTED_CHANGES` (200) and `InstantRecord::Client::MAX_NOTICE_BYTES` (65,536) in `lib/instant_record/client.rb`, plus optional read tracking (`detail.reads` from `X-Instant-Record-Reads`). `frontend/live.js` skips reloads for unaffected models, tables, or partitions (`affectsReads`, `filterChanges`). Pure self-acknowledged writes stay quiet on `records_changed` (while reconciliations emit structured row deltas); a bootstrap, an eviction, a reset, or a batch past the listing or byte budget sends `changes: null` and every live prop reloads.

`frontend/live.js` also provides `applyRowDeltas`, `patchProp`, and `createLiveTransport({ patch })` / `liveTransport.registerPatcher` for surgical in-place row patching when a page registers a patcher. The Inbox page itself still relies on partial reloads rather than patching rows by value: a mail row is derived from several records (its unread mark is a query), so a single `MailEntry` delta does not carry the derived row.

## What is still missing

1. **Derived rows by value.** Simple row lists can now patch in place via `applyRowDeltas` / `patchProp`, but a derived view like Inbox still reloads its prop because an unread mark or thread summary spans several records.
2. **`live:` upstream.** `lib/instant_record/engine.rb` prepends `InstantRecord::Inertia::Renderer` (`lib/instant_record/inertia/renderer.rb`) to `InertiaRails::Renderer` behind `if defined?(::InertiaRails::Renderer)`, which is private to `inertia_rails`. Because Inbox now uses `InstantRecord::Inertia::Page.for_request`, no demo test exercises `render inertia: ..., live:`, so an `inertia_rails` upgrade that renames or moves `InertiaRails::Renderer` skips the prepend silently.

*(Resolved since the initial run: HTTP headers now pass through the WASI worker bridge (`frontend/http.js` sends `X-Inertia`, `X-Inertia-Partial-Component`, `X-Inertia-Partial-Data`, and `X-Inertia-Partial-Except` via `fetch`), `_inertia=1` / `_only=` query parameters are gone, and `demo/app/controllers/email/mailboxes_controller.rb` uses one `InstantRecord::Inertia::Page.for_request` path in both Rails and the compiled runtime.)*

## The open questions, answered

1. **The compiled build.** It serves the same React bundle. The controller builds the Inertia page object with `InstantRecord::Inertia::Page.for_request` in both runtimes (`index.html.erb` for a first load, JSON for an Inertia visit).
2. **Where the read runs.** In the worker's SQLite, through the app's controller. There is no SQL from JavaScript, and none was needed.
3. **Build tooling.** Vite writes the compiled React bundles under `demo/app/assets/builds/` (`inbox.js`, and later `todos.js` via `demo/package.json`), and Propshaft serves them. `bin/rails test` and `assets:precompile` build them first.
4. **Older mail.** One data path. The address carries `limit`; scrolling widens the local window (`instant_record.fetch_history`), then the limit. A reload returns to the same depth.

## Verified in the compiled runtime

Later the same day the toolchain was built in a cloud thread (Roundhouse `b937108ce`, Spinel `7c56323d2`, WASI SDK 34, SQLite 3.54.1 built to an amalgamation from its GitHub source) and the demo was compiled and run in Chromium beside a local Rails sync server. What ran there:

- a walk of the Inbox in the real worker: j/k, Enter, reply, archive, older mail fetched from the sync server, compose, reload, with no page error;
- two workers in separate profiles: a message sent in one reached the other in under a second, as a change event carrying `{ type: "MailEntry", id }`, in the same document;
- `compiled/test/shared-inbox.mjs` (offline reply, reload, inbox switch, teammate delivery, archive, versioned script check) and `compiled/test/mail-volume.mjs --incoming` (10,000 messages), both brought up to the new page. `mail-volume.mjs` also passes against the Rails-served page.

What that run found and fixed:

- the layout asked for `controller_path`, which a Roundhouse layout does not have: the bundle's script tag moved into the two roots;
- the first page sat in a `raw` script element behind a `gsub`: it now sits in an escaped `data-page` attribute that `instantRecord()` hands to Inertia;
- the compiled build of `main` did not build at all: the historical `MailShell` and `Email::ShellBuildJob` (since replaced by `InstantRecord::Shell`) named the server's `Mailbox` and had to be excluded from the browser's copy;
- the source drawer still listed the removed Stimulus controller;
- a link to a conversation deep in the list opened the newest one in a browser that had not scrolled that far, in both runtimes: the list now widens to hold the conversation the address names, and a row's link carries its depth.

## Not verified

- `compiled/test/mail-volume.mjs` with `--all` (the whole inbox) and `--mobile`, and the other compiled tests (`full-demo`, `sync-inspector`, `release-upgrade` and the rest), none of which this change touched at the time;
- any browser but Chromium.

*(Resolved since the initial run: `/assets/inbox.js` now carries a `?v=<digest>` content hash in compiled builds, verified by `compiled/test/shared-inbox.mjs` alongside shell preloading.)*

## Two things the polish got wrong first

- **A refused form opened Inertia's error window.** `onHttpException` on a `useForm` post suppresses that window only when it returns `false`. A callback that shows its own notice and returns nothing gets both.
- **A key that submits skips the browser's validation.** Mod+Enter called the form's post directly, so `required` and `type=email` never ran. A submit from a key asks first: `fields.reportValidity()`, then post.

## Left out on purpose

Search came after this was written: `/` focuses it, and `compiled/test/offline-inbox.mjs` runs it, the background fill and the shell snapshot (`?shell=1`) with this page in a compiled build. Range selection, bulk actions and undo were left out of the first round and built in the polish that followed. That polish leaves out, on purpose: undo for a sent reply (the write landing at once is what the demo shows), an unarchive on the server (undo holds the write instead, so the mail log stays append-only), and one request for a bulk action (it is one light write per conversation and then one reload).

`compiled/test/shared-inbox.mjs` has since been verified against the compiled runtime with the updated markup (`.mail-row-link`, `.mail-reply-prompt`, Send button) and `write` through `window.fetch`, which the worker intercepts (`frontend/http.js`).
