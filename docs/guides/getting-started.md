# Getting started

## 1. Install

```ruby
# Gemfile
gem "instant_record"
```

- **Rails 8.1.** The gemspec accepts any Rails 8, but the gem's migrations are `Migration[8.1]`: under Rails 8.0, `db:migrate` fails with `Unknown migration version "8.1"`.
- **Ruby 3.3 or newer.**
- **SQLite or PostgreSQL on the server.** The gem's tests run on SQLite and the demo's on PostgreSQL. No other database is tested.

To see it run before you build anything, `ARCHIVE=instant_record-try.tar.gz bin/rails instant_record:try` opens a prebuilt demo, offline. The archive is not published yet: [make or name one](../../compiled/README.md#try-a-demo-first).

The first compile fetches its compilers, pinned by digest, into a cache all your apps use; a server that compiles nothing fetches nothing. They are not published yet, so for now give `bin/rails instant_record:setup` a copy with `FILE=`, or use [tools you built](../../compiled/README.md#install-the-toolchain).

## 2. Make a model syncable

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

That is the whole opt-in, and it syncs every row to every client: [say who may have which](security.md) before you deploy. Write controllers and views as ever; in the browser they read and write the local database. [More on models](models.md).

## 3. Build the browser bundle

The install generator writes a commented `config/initializers/instant_record.rb`. Make the toolchain ready, check it, and compile:

```sh
bin/rails generate instant_record:install
bin/rails instant_record:setup
bin/rails db:migrate
bin/rails instant_record:doctor
bin/rails instant_record:compile
```

Wrap the routes that should run in the browser in `local_first do ... end` in `config/routes.rb`: the build then takes only those routes and the code they reach. With no such block it takes the whole app. On the server the block changes nothing.

Serve the generated site from `tmp/instant_record/compiled/web/dist`, or publish it directly from Rails with `config.instant_record.compiled_host` and `config.instant_record.build_on_precompile = :compiled`. See [building and deploying](../../compiled/README.md) for the toolchain and hosting settings.

## 4. Put it on a phone (experimental)

```sh
bin/rails generate instant_record:ios Shop --hybrid                    # Rails pages, no compiler
bin/rails generate instant_record:ios Shop --screen catalog            # Ruby screens and SwiftUI views
bin/rails generate instant_record:ios Shop --hybrid --screen catalog   # all three
bin/rails instant_record:dev                                           # edit Ruby screens and see them at once
```

[Getting started on iOS](../ios/getting-started.md).
