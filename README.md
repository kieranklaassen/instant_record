# InstantRecord

Rails models that run in the browser, sync to your server, and keep working offline.

**[Try the live demo →](https://instant-record.kieranklaassen.com)** — a Rails app compiled with Spinel, running against SQLite in your tab. Open Todo in two windows to see the same records, inspect local queries in `/console`, or visit `/receipts` to measure boot and query time on your device.

## The Problem

Apps like Linear feel instant because they never make you wait on the network: every read and write hits a **local** database, the UI renders from local data, and syncing with the server happens in the background. No spinners, no loading states, and offline works for free.

Building that today means a JavaScript sync engine, a client-side store, an API layer, and client-side state management — a whole second data architecture that leaves Rails behind.

InstantRecord is a bet that Rails developers can have local-first without leaving Ruby:

- **Instant** — `Issue.create!` commits to SQLite in the browser and the UI re-renders immediately. The network is never in the hot path.
- **Durable** — every write records a mutation in the same local transaction, so nothing is lost to a crash, a reload, or a dead connection.
- **Convergent** — a background loop drains mutations to your Rails server (the source of truth) and streams everyone else's changes back over SSE.
- **Still just Rails** — the same `ApplicationRecord` model file runs on both sides. Validations, scopes, callbacks — no API client, no duplicate schema, no JavaScript data layer.

:construction: **This is a proof of concept.** The core loop is built and demonstrated: instant optimistic writes, offline-durable outbox, two clients converging over SSE, and server rejections rolling back cleanly. See [What's proven](#whats-proven).

## The Two Runtimes

The same model file loads into two Ruby runtimes, each with its own database:

|  | In the browser | On the server |
|---|---|---|
| Ruby | Rails code compiled by Spinel to WebAssembly in a dedicated worker | CRuby, under Puma or Falcon |
| Database | SQLite, in the origin's private file system (OPFS), or in IndexedDB where a worker cannot open that | Your Rails database: SQLite or PostgreSQL |
| Writes | **Optimistic** — instant local commit, queued for sync | **Authoritative** — validated, versioned, logged |
| Your controllers & views | Run here when the page is served by the dedicated worker | Run here at `localhost:3000` |

```mermaid
flowchart LR
  subgraph tab [Your browser tab]
    UI[Your views] --> VM["Your compiled Rails app"]
    VM --> DB[(SQLite)]
  end
  VM -->|mutations up| S[Your Rails app on a server]
  S --> P[(Server database)]
  S -->|changes down over SSE| VM
```

## Documentation

**[All guides](docs/README.md)**, by what you want to do. The ones most people read first:

| | |
|---|---|
| [Models, controllers and runtimes](docs/guides/models.md) | what runs where |
| [Sync](docs/guides/sync.md), [conflicts](docs/guides/conflicts.md) and [write status](docs/guides/write-status.md) | what happens to a write |
| [Security](docs/guides/security.md) | who may read and write what. Read it before you deploy |
| [Compiling and deploying](compiled/README.md) | the browser build |
| [iOS](docs/ios/README.md) | iPhone, iPad and Mac: Ruby screens, SwiftUI, Rails pages, widgets, over-the-air updates |
| [Configuration and commands](docs/guides/configuration.md) | every option |

## Quick start

### 1. Install

```ruby
# Gemfile
gem "instant_record"
```

- **Rails 8.1.** The gemspec accepts any Rails 8, but the gem's migrations are `Migration[8.1]`: under Rails 8.0, `db:migrate` fails with `Unknown migration version "8.1"`.
- **Ruby 3.3 or newer.**
- **SQLite or PostgreSQL on the server.** The gem's tests run on SQLite and the demo's on PostgreSQL. No other database is tested.

To see it run before you build anything, `ARCHIVE=instant_record-try.tar.gz bin/rails instant_record:try` opens a prebuilt demo, offline. The archive is not published yet: [make or name one](compiled/README.md#try-a-demo-first).

The first compile fetches its compilers, pinned by digest, into a cache all your apps use; a server that compiles nothing fetches nothing. They are not published yet, so for now give `bin/rails instant_record:setup` a copy with `FILE=`, or use [tools you built](compiled/README.md#install-the-toolchain).

### 2. Make a model syncable

```ruby
class Issue < ApplicationRecord
  include InstantRecord::Syncable

  validates :title, presence: true
end
```

```ruby
create_table :issues, id: :string do |t|
  t.string  :title, null: false
  t.integer :server_version, default: 0, null: false
  t.string  :sync_state, default: "synced", null: false
  t.timestamps
end
```

That is the whole opt-in, and it syncs every row to every client: [say who may have which](docs/guides/security.md) before you deploy. Write controllers and views as ever; in the browser they read and write the local database. [More on models](docs/guides/models.md).

### 3. Build the browser bundle

The install generator writes a commented `config/initializers/instant_record.rb`. Make the toolchain ready, check it, and compile:

```sh
bin/rails generate instant_record:install
bin/rails instant_record:setup
bin/rails db:migrate
bin/rails instant_record:doctor
bin/rails instant_record:compile
```

Wrap the routes that should run in the browser in `local_first do ... end` in `config/routes.rb`: the build then takes only those routes and the code they reach. With no such block it takes the whole app. On the server the block changes nothing.

Serve the generated site from `tmp/instant_record/compiled/web/dist`, or publish it directly from Rails with `config.instant_record.compiled_host` and `config.instant_record.build_on_precompile = :compiled`. See [building and deploying](compiled/README.md) for the toolchain and hosting settings.

### 4. Put it on a phone (experimental)

```sh
bin/rails generate instant_record:ios Shop --hybrid                    # Rails pages, no compiler
bin/rails generate instant_record:ios Shop --screen catalog            # Ruby screens and SwiftUI views
bin/rails generate instant_record:ios Shop --hybrid --screen catalog   # all three
bin/rails instant_record:dev                                           # edit Ruby screens and see them at once
```

[Getting started on iOS](docs/ios/getting-started.md).

## What it does

| Feature | Guide |
|---|---|
| Local writes, an outbox that survives, a change stream | [Sync](docs/guides/sync.md) |
| Column-by-column merging, `sync_merge` | [Conflicts](docs/guides/conflicts.md) |
| Held, waiting, settled or returned, and what to do about it | [Write status](docs/guides/write-status.md) |
| Undo that survives a restart, staging branches | [Undo and drafts](docs/guides/undo.md) |
| Several writes as one: `sync_action` | [Actions](docs/guides/actions.md) |
| `sync_scope`, `syncable_to`, `writable_by`, `sync_partition` | [Security](docs/guides/security.md) |
| `sync_window`, `sync_shape`, history on demand | [Large tables](docs/guides/large-tables.md) |
| A file with a record, resumable | [Files](docs/guides/files.md) |
| Live props, lists, keyboard, undo in React | [Inertia and React](docs/guides/react.md) |
| A local database for an agent | [MCP and CLI](docs/guides/mcp.md) |
| Ruby screens, SwiftUI, native tabs around Rails pages | [iOS](docs/ios/README.md) |
| Motion and gestures in Ruby, device APIs, widgets | [Motion](docs/ios/motion.md), [the device](docs/ios/capabilities.md), [widgets](docs/ios/widgets.md) |
| Signed releases to some phones first, recall | [Updates without an app build](docs/ios/updates.md) |
| Parity, chaos, traces, the schema lock | [Testing and diagnosing](docs/guides/testing.md) |

## What's proven

Shown on [the demo](docs/guides/demo.md):

- The browser compiles and loads the Spinel WebAssembly module, opens SQLite and handles requests locally. Visit `/receipts` for measurements on your own device.
- Instant optimistic create with local persistence across reloads.
- Two independent clients converging through POST + SSE, including fresh-client catch-up.
- Server rejection reconciled by rolling the local record back.
- ~5,000 seeded messages in one channel: a fresh client bootstraps only the newest window per conversation, and older pages stream in on scroll.
- Browser tests exercise multi-tab offline writes, release upgrades, local migrations, retries and server reconciliation.

## Roadmap ideas

Out of scope for the PoC, on purpose: CRDTs, Postgres logical replication, several files to a record or a file that changes (a record carries one file: `sync_file`), a sign-in of the gem's own (it scopes the sync endpoints by whatever your app's session says: `sync_scope`, `syncable_to`), and migration generators. The Inbox demo runs as an Inertia page in React, with its props kept live from the local database: `docs/solutions/2026-11-19-inbox-on-inertia.md` says what held and what the gem would need to offer it properly.

## History

View the [changelog](CHANGELOG.md).

## Contributing

Everyone is encouraged to help improve this project. Here are a few ways you can help:

- [Report bugs](https://github.com/kieranklaassen/instant_record/issues)
- Fix bugs and [submit pull requests](https://github.com/kieranklaassen/instant_record/pulls)
- Write, clarify, or fix documentation
- Suggest or add new features

To get started with development:

```sh
git clone https://github.com/kieranklaassen/instant_record.git
cd instant_record
bundle install
bundle exec rake test
```
