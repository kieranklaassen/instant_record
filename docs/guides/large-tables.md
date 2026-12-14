# Large tables and history

Tables with unbounded history (chat messages, events, logs) don't have to sync whole. Declare a **sync window** and only the newest rows reach clients:

```ruby
class Message < ApplicationRecord
  include InstantRecord::Syncable

  sync_window limit: 50, partition_by: :channel_id   # newest 50 per channel
end
```

Windows order by `(created_at, id)`, so a windowed model needs a `created_at` column — and an index on `(partition, created_at, id)` keeps the queries flat at depth.

The limit may be a constant, as `sync_window limit: PAGE_SIZE`. `bin/rails instant_record:compile` asks the loaded model for the number. A build without the app loaded, such as `InstantRecord::Compiler.build` with no `sync_windows:`, reads the source: an integer, or a constant the same file sets to one. It stops on anything else.

Declaring a window changes three things:

- **Fresh clients bootstrap.** A client that has never synced hydrates from `GET /instant_record/bootstrap` — current state, windowed per model, plus the change-log cursor — instead of replaying the whole change log. Windowless models still serialize in full.
- **Eviction.** `InstantRecord.start` in the browser arms a trim, on the next sync pass, of each windowed model back to its window per partition. Rows with `sync_state: "pending"` are never evicted. The compiled worker does not call it, so a compiled app keeps the pages it fetched unless its own code does.
- **History pages on demand.** Older rows stream in through keyset cursors (never OFFSET), applied idempotently with no outbox noise:

```ruby
InstantRecord.fetch_history(Message,
  partition: channel_id,
  before: { created_at: oldest.created_at.iso8601(6), id: oldest.id },
  limit: 50)
# => { ok: true, applied: 50, has_more: true }    — or :busy while a sync pass runs
```

In the browser this serves repeat scrolls and offline scrollback from the local database and only hits `GET /instant_record/records` for pages it doesn't hold. Page JavaScript reaches it through the dedicated worker (`widenWindow` in the `frontend/` package, or directly via `window.__spinel.worker` — never from inside a local request, since the Wasm VM cannot re-enter itself):

```js
// With the gem's frontend/ package:
import { widenWindow } from "instant_record"
const reply = await widenWindow({
  type: "Message",
  partition: channelId,
  before: { created_at: oldestAt, id: oldestId },
  limit: 50,
})

// Or directly against the compiled worker:
const channel = new MessageChannel()
channel.port1.onmessage = (event) => { /* { ok, applied, has_more, error } */ }
window.__spinel.worker.postMessage(
  {
    type: "instant_record.fetch_history",
    request: {
      type: "Message",
      partition: channelId,
      before: { created_at: oldestAt, id: oldestId },
      limit: 50,
    },
  },
  [channel.port2],
)
```

**Render the top of the scrollback server-side.** A windowed view needs a slot above its oldest row — a scroll-up sentinel, or a "beginning of history" marker once there's nothing left. Render that slot in the initial HTML even when you don't yet know which it is, and let JavaScript fill it in place. Injecting it after a probe shifts every row below it by its height on each load.

The Slack demo's infinite scroll is the reference wiring — a scroll check near the top, scroll anchoring, in-place DOM updates — in the Stimulus controller `demo/app/javascript/controllers/conversation_controller.js`.

## A shape: what a first page is made of

`sync_window` is a number of rows. `sync_shape` says which rows begin, and what comes with them. It is the server's, so it goes in `server_only`:

```ruby
class Conversation < ApplicationRecord
  include InstantRecord::Syncable

  server_only do
    sync_shape(
      limit: 50, max_limit: 200,
      roots: -> { where(state: "open") },
      include: ->(roots) { Message.where(conversation_id: roots.map(&:id)) },
      search: ->(words) { where("title LIKE ?", "%#{sanitize_sql_like(words)}%") },
      lookup: ->(id) { where(id: id) },
      background_fill: true
    )
  end
end
```

| | |
|---|---|
| `limit`, `min_limit`, `max_limit` | rows on a page: usual, fewest and most a client may ask |
| `roots` | which rows are pages' roots |
| `include` | rows that travel with a page of roots, of any synced model. Each is sent only if its own model's rules let the asker have it. `roots`, `search` and `lookup` run on what the asker may see, so begin from `where` and not from the class or `unscoped` |
| `search` | how the server widens a search beyond what the client has |
| `lookup` | how one row outside the pages is found, for a link to it |
| `background_fill`, `fill_page_size`, `fill_budget_bytes` | fetch older pages in the background, up to a size (24 MB in the browser when left alone) |

Roots are ordered by `(created_at, id)`, as a window is.
