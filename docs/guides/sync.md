# Sync

The dedicated worker sends queued writes and follows the Rails change stream (`GET /events`). One worker per origin and scope holds the stream and shares what arrives with the other tabs. It closes the stream a few seconds after every tab is hidden and opens it again from its cursor.
To host the sync server on a different origin, set `SYNC_ENDPOINT` when compiling.

Behind the scenes:

- **First load** — a new client hydrates from a bootstrap snapshot (current state plus the sync cursor, [windowed per model](large-tables.md)) and remembers its position, so later visits paint from the local database and fetch only what's new.
- **Every write** — committed locally first, then delivered to the server in the background. Offline just means "delivered later"; queued writes survive reloads.
- **Other clients** — every accepted change streams to all connected clients over SSE, and their pages re-render from local data. Concurrent edits are merged column by column ([how](conflicts.md)).
- **Rejections** — if the server refuses a write (failed validation, server-only rule), the client rolls the local record back to server state and stops retrying. The attempt is kept as a sync notice (`InstantRecord.sync_notices`), and so is an edit that lost every column it changed. An edit that lost only some of them leaves no notice.

## What reaches other clients

Creates, updates and destroys made through the models are logged and streamed. When a client's destroy takes other synced records with it (`dependent: :destroy`), each is logged too, children first, with its own scope and partition. These are not logged:

- Rows a callback creates or updates while a client's mutation is applied, and rows it destroys while a client's create or update is applied. Writes made in a `sync_action` are logged.
- Rows removed or changed without callbacks: by a foreign key, by `dependent: :nullify`, by a bulk update or delete, or by `update_columns`.
- `touch`.

An update that finds its row already destroyed is rejected with `record not found`, and what its callbacks wrote is undone. When the server applies a client's `sync_action`, it raises `ActiveRecord::RecordNotFound` there. A server-side update that finds no row logs nothing.


## What the endpoints send

A change event and a record payload have the same form: `type`, `id`, `version`, `attributes` and, when the server has one, `hlc`. An event adds `operation`, and a destroy carries version 0 and no attributes. `GET /bootstrap` answers `cursor`, `records`, `identity` and `server_time`, with `fill` when a model declares a background history fill. `GET /records` answers `records`, `has_more`, `server_time` and, after a page with rows, `next_before` (a page of a `sync_window` model holds at most 200 rows). Every event carries `server_time`. `sync_state` is never sent.


## A client's headers

A **Ruby** client (a script, a job, the MCP server's CRuby side) sends what it is configured with:

```ruby
InstantRecord.configure do |config|
  config.auth_token = token                  # Authorization: Bearer …
  config.headers = -> { { "X-App" => "1" } } # a Hash, or something that answers one
  config.sync_scope = "visitor-1"            # X-Instant-Record-Scope
  config.sync_partition = "support"          # X-Instant-Record-Partition
end
```

Initializers are not part of a compiled app, so these do nothing in one. There the session's cookie says who it is, and the page may give its worker headers with the message `instant_record.configure_headers`. Across origins only the gem's own headers are allowed through. An iOS app sends its `AppHost.Store`'s headers.

On the server `config.authenticate_request` is called with each sync request but a preflight, and refuses one by raising `InstantRecord::Unauthorized` or `InstantRecord::Forbidden`.

## What went wrong, and what is waiting

| | |
|---|---|
| `InstantRecord.pending_count`, `held_count` | writes that can be sent now, and writes held. One behind a held write of its record is in neither |
| `InstantRecord.sync_notices` | writes refused or overwritten, kept until someone decides |
| `record.write_status` | [how one record's last write stands](write-status.md) |

`<%= instant_record_sync_notices %>` draws the notices with Retry, Fork and Dismiss, and `useSyncNotices` gives them to React. A write the server itself fails on three times (`config.max_server_error_retries`) is set aside: `write_status` says so, and it is in `sync_notices` only once someone acts on it. A 502, 503, 504 or 520 to 530 does not count: the write waits until there is a server.

`ActiveSupport::Notifications` carries `bootstrap`, `drain`, `poll`, `stream`, `fetch_history`, `reset`, `offline`, `notice`, `cancel_pending` and `poison_pill` (a write set aside), each as `<event>.instant_record`.

## Scaling the SSE stream

A browser holds one open stream per origin and scope, so a server is sized for that many open streams. The engine's stream endpoint is a plain Rack streaming body (no `ActionController::Live`) that releases its database connection between polls. Under Puma each open stream holds a request thread for its whole window, so a few streams can use up a small thread pool and starve writes. Under Falcon each stream is a fiber.

**Recommendation:** Puma is fine for development and a handful of clients. For more, run [Falcon](https://github.com/socketry/falcon), as the demo's `bin/dev` does:

```ruby
# Gemfile
gem "falcon", require: false
```

```ruby
# config/application.rb — fiber-scoped execution state under Falcon only
config.active_support.isolation_level = :fiber if defined?(Falcon)
```

```sh
bundle exec falcon serve --bind http://localhost:3000
```

The server looks at the change log every 0.5 seconds while a stream is open. Reopening with `?after=<cursor>` (or `Last-Event-ID`) replays anything a dropped connection missed, and `?window=0` sends what is new and closes. The window is `config.instant_record.sse_window_seconds` (25 by default, sized for Puma; raise it under Falcon), and `config.instant_record.sse_heartbeat_seconds` (15 by default) sends `: hb` comments so proxies do not close idle streams. `demo/script/sse_load_spike.rb` measures delivery under load on your own machine.

The worker sends queued writes when they are made, at boot and on reconnect, and retries with exponential backoff.
