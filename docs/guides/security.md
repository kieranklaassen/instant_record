# Security: who may read and write what

Controllers load in both runtimes too — the browser runs them against local data, the server against its own database. Anything that depends on sessions, cookies, or secrets exists only on the server, so scope it there:

```ruby
class IssuesController < ApplicationController
  extend InstantRecord::RuntimeScoped

  server_only do
    before_action :authenticate_user!   # sessions and secrets: server only
  end

  browser_only do
    skip_forgery_protection             # no CSRF secrets in the local runtime
  end

  def index
    @issues = issues_scope.order(created_at: :desc)
  end

  private

  def issues_scope
    # Server: enforce per-user scoping. Browser: the local database already
    # holds only what the server synced to this client, so Issue.all IS the
    # scoped set.
    InstantRecord.browser? ? Issue.all : current_user.issues
  end
end
```

**Where authorization actually lives:** browser-side checks are UX, never enforcement — the user owns the client and everything in it. Real enforcement has exactly two places, both on the server:

1. **The mutations endpoint** — server-side validations and `server_only` model rules reject writes the client wasn't allowed to make; the client rolls back.
2. **What you sync down** — a client can only render what the change stream delivered to it. A model that declares `sync_scope`, or `syncable_to`, is sent only to the clients that may hold its rows (both below); every other model syncs to every client.

## Rows that belong to one client: `sync_scope`

```ruby
class Note < ApplicationRecord
  include InstantRecord::Syncable
  sync_scope :user_id   # the column that says whose row this is
end

# config/initializers/instant_record.rb
InstantRecord.config.scope_from = ->(request) { request.session[:user_id] }
```

`scope_from` reads a sync request's scope. With it and `sync_scope`, the sync endpoints keep a model's rows to their owner: the bootstrap, the change stream and history pages carry the rows whose column equals the request's scope, plus the rows where it is `NULL`, which belong to everyone. A create is stamped with the sender's scope whatever it claims, and a row of another scope cannot be changed or removed (the mutation is rejected, and the client rolls back). A request with no scope gets only the `NULL` rows and can write nothing to the model.

The default `scope_from` trusts a `scope` parameter, and the compiled site sends one: a random token it keeps in `localStorage`. That makes a browser its own scope with no sign-in, which is what the demo's Assistant uses. It is a capability, not authentication: anyone holding the token reads those rows. An app with accounts should read the scope from its session, as above.

A row's scope is fixed at create. A scoped model with a `sync_window` gets its window within the scope. The Ruby client (`InstantRecord::Client`) sends `config.sync_scope`, when set, as the `X-Instant-Record-Scope` header, which the default `scope_from` reads.


## Rules a column cannot say: `syncable_to` and `writable_by`

```ruby
class Note < ApplicationRecord
  include InstantRecord::Syncable

  server_only do
    # Which notes the asker may be sent.
    syncable_to { |user| user ? where(team_id: user.team_ids).or(where(public: true)) : where(public: true) }
    # Which they may create, change and delete. Without it, what is seen may be written.
    writable_by { |user| user ? where(author_id: user.id) : none }
  end
end

# config/initializers/instant_record.rb
InstantRecord.config.scope_from = ->(request) { User.find_by(id: request.session[:user_id]) }
```

Each block runs on the model, on the server, with whatever `scope_from` returned, and returns a relation. They are the same engine as `sync_scope`, and a model may declare both: `scope_from` is the one place an app says who is asking, and its answer's `to_s` is what a `sync_scope` column is compared with.

- **Bootstrap and history** carry the rows in the relation.
- **The change stream** asks the rule again when a change is sent, since it can depend on anything. A row the asker may see is sent as it stands now. A row they may not see is sent as an empty destroy: nothing to a client that never held it, and a removal from one that did, which is how a row that stops being shared leaves a browser.
- **A write** must leave the row inside `writable_by`, checked after it is applied and rolled back if not (`not permitted`). A row the asker cannot see answers as a missing one does: an update is `record not found`, a destroy is accepted and does nothing, and no rejection carries its attributes.

**When the person behind a browser changes.** The bootstrap carries a key for whoever asked: a digest of the identity's `sync_identity_key` if it answers one, else of its class and id, else of the identity as a string, and nobody at all has a key too. The client sends it back with every poll and write. A request under another key is a browser that synced as someone else: its poll is answered with one `reset` event, the client drops every row of the scoped models along with the writes it had queued to them, and it bootstraps again as whoever is there now. Writes that arrive under the old key are refused (`identity changed`). Models every client may see are left alone, and the poll after the new bootstrap starts from the old cursor so they miss nothing. An identity may answer `sync_reset_types` to name the models its key decides, when the rest follow something that did not change. The key is a name, not a credential: the server scopes every request by its own session whatever key it carries.

A session is a cookie, so the page and the sync endpoints must be one origin for it to arrive: serve the compiled site from the Rails app (`config.instant_record.compiled_host`) or put both behind one proxy. The mutations endpoint takes JSON only, so a cross-site form cannot write through someone's cookie. The demo's Auth page (`/auth`) is this section running: three people, a real session, and a panel that asks the sync server for everything.

Limits, as built: record ids are not secret (a change to a hidden row reaches every client as an empty destroy naming its id, and a create that reuses a hidden row's id is refused); a validation that looks at other rows, such as uniqueness, answers a refused write with a message about rows the sender cannot see; a stream that is open when the session changes keeps its identity until it closes (a poll lasts at most the SSE window); and a rule is one query per model per batch of changes.

A `server_only` controller filter protects the server-rendered surface; it cannot and need not protect the browser's local rendering.


## One tenant at a time: `sync_partition`

```ruby
class MailEntry < ApplicationRecord
  include InstantRecord::Syncable
  sync_partition :mailbox_id
end
```

A client that asks for a partition is sent that one's rows and changes, **of the models that declare `sync_partition` and of no others**. A request that names none is sent every other model, and no row of these. So an app with both kinds makes both kinds of request.

The default reads the `X-Instant-Record-Partition` header or the `sync_partition` parameter, which is a choice and no permission. Say on the model who may have which:

```ruby
server_only do
  authorize_partition { |partition, identity| identity && identity.mailbox_ids.map(&:to_s).include?(partition) }
end
```

A Ruby client sets `config.sync_partition`. In a compiled app nothing sets it for you: the page's worker takes the message `{ type: "instant_record.configure_headers", payload: { "X-Instant-Record-Partition": "support" } }`. An iOS app gives it in its `AppHost.Store`'s headers.

## Which operations

```ruby
server_only do
  sync_operations :create            # no client may update or destroy one
  writable_by(only: %i[create update]) { |user| where(author_id: user&.id) }
end
```

They hold inside a `sync_action` too, with `sync_scope`, `sync_partition` and `writable_by`: an action's own saves and destroys do nothing to a row that its sender could not. What your callbacks and `dependent: :destroy` do as a consequence is asked the other three alone, and writes with no callbacks (`update_all`, `upsert_all`, `delete_all`) are asked nothing and reach no other client.

A subclass has the rules of the class above it.

## Who may run an action

See [actions](actions.md#who-may-run-one). An action with no `authorize_sync_action` may be asked for by anyone the sync endpoint lets in.
