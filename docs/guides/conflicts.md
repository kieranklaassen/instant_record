# Conflicts

A model can choose how a column's conflicts resolve, and observe a value from the server that was dropped on the client:

```ruby
class Issue < ApplicationRecord
  include InstantRecord::Syncable

  sync_merge :state, :server_wins
  sync_merge :tags, :union

  # A value from the server that HLC ordering threw away. The block runs with
  # the losing attribute hash at the only moment it exists here — nothing is
  # assigned, no callback fires, and the gem keeps no copy.
  on_discarded_change { |attributes| Rails.logger.info("dropped #{attributes["title"].inspect}") }
end
```

A write of a record carries a Hybrid Logical Clock: a UTC time, a counter and the id of the browser (or the server) that made it. Writes a client's `sync_action` makes when the server applies it carry none; in a conflict they are dated by the record's `updated_at`. A browser corrects its clock by the server's time, and a clock more than `config.max_clock_drift` seconds (5 by default) ahead is pulled back to the server's. Earlier clocks are left as they are, so an offline edit keeps its age.

An edit also carries the version of the record it was made on. When the record has moved on since, the server compares each edited column with the change log from that version:

- **Nobody else changed the column:** the edit is kept, however old it is.
- **Somebody else did:** the column's `sync_merge` policy decides.
  - `:lww` (default): the write with the later clock wins; the incoming one wins a tie.
  - `:union`: additions and removals are both applied, for arrays, hashes, JSON arrays and objects in text, and comma-separated text. A hash key both sides changed goes to the later write.
  - `:server_wins`: the server's value stays.

If a base version is no longer in the log, every column counts as changed by somebody else, dated by the record's clock, unless that clock is the sender's own. An edit that keeps nothing is answered with the server's row.

**Edits queued offline.** Several edits of one column share a base version. Every one is kept, under every policy, while nobody else touches that column. Edits of other columns, by anyone, do not interrupt the queue. These still lose:

- Once another client or the server changes the column, the policy decides for each edit still queued. Under `:lww` that means edits made before the other change are dropped. The first one made after it is kept, and dates the column by the time the server merged it, so the rest of that queue is dropped as well.
- An edit whose clock is not later than the last one kept, under `:server_wins`; an older one under `:lww` too.
- Another client's edit made before the server merged the queue, when it arrives after: a merged column is dated by the merge.

**Values written around the models** (`update_columns`, SQL) are not logged when they are written. One that is there before a client's first edit of that version is logged with that edit, as if it were the client's, and the client's queue may overwrite it. One written after the first edit counts as the server's: `:server_wins` keeps it. Under `:lww` a later queued edit may replace it or be dropped, depending on what was merged before. Write a value that must hold through the model.

## Replaying an edit your own way

When the server's row replaces one with queued edits, those edits are put back on top of it. A model may say how, for a counter or a set:

```ruby
on_replay_mutation do |record, mutation|
  changes = mutation.changes_payload || {}
  next unless mutation.operation == "update" && changes.keys == ["likes", "updated_at"]

  record.likes += 1
  record
end
```

It is given the record and each queued mutation. `:destroy` removes the row. Anything else that is true keeps what the block made, and **the mutation's columns are then not put back by the gem**, so the block must do all of it. `nil` puts the columns back as usual.

## Clients on another schema

A phone or a tab may send a write made under an older schema. `upcast_outbox` changes its columns before the server applies it: see [migrating a browser database](../../compiled/README.md#migrate-an-existing-browser-database).
