# InstantRecord

Rails models that run in the browser and on the phone, sync to your server, and keep working offline.

**[Try the live demo →](https://instant-record.kieranklaassen.com)**

```ruby
class Issue < ApplicationRecord
  include InstantRecord::Syncable
end
```

`Issue.create!` commits to SQLite on the device and the page is drawn at once. The write is sent to your Rails server in the background, and everyone else's changes come back. It is the same model, controller and view on both sides: no API, no JavaScript data layer.

:construction: A proof of concept. [How it works, and what is proven](docs/guides/how-it-works.md#whats-proven).

## Start

```ruby
gem "instant_record"   # Rails 8.1, Ruby 3.3 or newer
```

```sh
bin/rails generate instant_record:install
bin/rails db:migrate
bin/rails instant_record:compile
```

The compilers are not published yet: [getting started](docs/guides/getting-started.md) says how to get them. A synced table needs a string id and two columns, and by default every row goes to every client. Read [security](docs/guides/security.md) before you deploy.

## Guides

| | |
|---|---|
| What you need to begin | [Getting started](docs/guides/getting-started.md) |
| What runs where | [Models, controllers and runtimes](docs/guides/models.md) |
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
| The compilers, the browser build, a Rails deploy | [Compiling and deploying](compiled/README.md) |
| Every option and command | [Configuration](docs/guides/configuration.md) |
| The demo | [Run it](docs/guides/demo.md) |

[All guides](docs/README.md) · [Changelog](CHANGELOG.md)

## Contributing

[Report a bug](https://github.com/kieranklaassen/instant_record/issues), or clone the repository and run `bundle install && bundle exec rake test`. [AGENTS.md](AGENTS.md) is how we work.
