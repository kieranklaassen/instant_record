# Undo and drafts

## Hold a write for a moment

A held write is on this device and not sent. It can be taken back, also after a restart.

```ruby
InstantRecord.hold_for(10) { note.archive! }     # every save in the block
note.hold_for = 10; note.update!(title: "New")   # the next save
note.destroy!(hold_for: 10)

InstantRecord.held_mutations                      # what is held, with release_at
InstantRecord.cancel_pending(note.last_outbox_mutation_id)
```

Cancelling puts the row back as it was and drops the write. It answers `false`, and does neither, once the write was sent or a later write of the same record is queued. A `sync_action` is never held: it is sent at once. Once its time is up it is sent as any other. `record.write_status` calls it `held`, and [`let_go!`](write-status.md) cancels it. In React, `useUndoable({ durable, onCancel })` draws it.

## Try many changes before any is sent

A staging branch is a copy of the local database. Work in it, look at it in the real pages, and then take it or leave it.

```ruby
InstantRecord.branch!(name: "cleanup") do |branch|
  Note.where(state: "old").each(&:destroy!)
  branch.preview_diff
  branch.approve!     # or branch.discard!, which is also what leaving the block does
end
```

In a compiled app the page has `window.__spinel.branch` with `fork(name)`, `status()`, `approve({ conflict })` and `discard()`, and a bar over the page while one is open. Approving replays the branch's creates, updates and destroys on the database as it is by then:

- An update of a row that changed meanwhile is kept when its `updated_at` is the later (`conflict: "lww"`), or always (`"branch_wins"`). It is the whole update, and not column by column.
- A destroy is always made. A create whose id is there, and an update of a row that is gone, are skipped.
- **A `sync_action` made in a branch is not replayed**, and a held write is no longer held. What was skipped is in the answer's `conflicts`.
