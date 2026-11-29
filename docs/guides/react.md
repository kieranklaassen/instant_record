# Inertia and React

If your app uses `inertia_rails`, pass `live:` to `render inertia:` to bind props to synced models:

```ruby
render inertia: "Email/Inbox",
  live: { mail: MailEntry, thread: MailEntry },
  props: { mail: -> { ... }, thread: -> { ... } }
```

Install the gem's `frontend/` package (`npm install "$(bundle show instant_record)/frontend"`) and spread `instantRecord()` into `createInertiaApp`:

```js
import { createInertiaApp } from "@inertiajs/react"
import { instantRecord } from "instant_record"

createInertiaApp({ ...instantRecord(), resolve, setup })
```

In the compiled runtime, Inertia visits execute against the local SQLite database and reload only the props whose synced models changed. The package also exports `LiveList`, `useLiveWindow`, `useLiveParam`, `useLiveSearch`, `useHistory`, `useStableRows`, `useKeyboardNavigation`, `useShortcuts`, `useSelection`, `useUndoable`, `useWriteStatus`, `useWriteStatuses`, `WriteStatus`, and `write`.

#### What a page read

A tracked render answers with an `X-Instant-Record-Reads` header naming the tables and synced models its SQL read (`SELECT` and `WITH` queries, apart from schema queries and the outbox, sync metadata, change log and ledger). The server sends it for Inertia renders that read a table, the compiled runtime for every request, even one that read nothing. In the compiled runtime, live props skip a change to a table or model the page did not read.

A read of a table is narrowed to the values of a column when *every* query on that table in the render limits that column with `=` or `IN` to known values, `AND`ed at the top level of its `WHERE`. The columns considered are `id`, any name ending in `_id`, and the columns named by `sync_window partition_by:` and `sync_scope`. Values from several queries are added together.

Other conditions (a range, `NULL`, an expression) are passed over: they do not narrow, and do not stop another column from narrowing. It counts as a read of the whole table when any query on it has a top-level `OR` in its `WHERE`, or when no column is left that every query limits. A statement with a top-level `UNION`, `INTERSECT` or `EXCEPT` narrows nothing (an apostrophe or `(` in a comment or a quoted name before it can hide it). Any other is judged by its top-level `WHERE` alone: a table it reads more than once (a self-join, a subquery on the same table) is narrowed by that `WHERE`, so a change only its other reads need can be missed. A change whose row does not carry the column, or that moves the row to another value, counts as touching the read.

## The pieces

| | |
|---|---|
| `LiveList`, `useLiveWindow`, `useHistory` | a virtual list that widens as it scrolls |
| `useLiveParam`, `useLiveSearch`, `useStableRows` | a page's parameter and search, kept live |
| `useKeyboardNavigation`, `useShortcuts`, `useSelection` | a focused row, key bindings, rows picked |
| `useUndoable` | [writes that can be taken back](undo.md) |
| `useSyncNotices`, `diffNotice` | [writes that were refused](sync.md#what-went-wrong-and-what-is-waiting) |
| `useWriteStatus`, `useWriteStatuses`, `WriteStatus` | [how a write stands](write-status.md) |
| `fileStore`, `useFile` | [files](files.md) |
| `write` | a form post that visits nothing |
