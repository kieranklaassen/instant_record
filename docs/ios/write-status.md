# How a write stands

A write is made on the phone and sent afterwards. `write_status` says where it is:

```ruby
status = note.write_status

status.state       # "held", "waiting", "settled", "returned" or "none"
status.at          # since when
status.reason      # why the server refused it
status.wrote       # what the person wrote, by column
status.actions     # which of "amend", "retry" and "let_go" apply
```

| State | Means |
|---|---|
| `held` | Kept on this device until `release_at` (`hold_for`). |
| `waiting` | On this device. The server has not answered. |
| `settled` | The server accepted it. It does not mean that anyone else has seen it. |
| `returned` | The server refused it, a newer change overwrote it, or the server kept failing on it. What was written is kept. |
| `none` | This device has no write of its own to report. |

`at` is when the write was made for `held` and `waiting`, when it came back for `returned`, and for `settled` when this device heard that it was accepted.

The same Ruby works in a screen, in a page drawn on the device and in the browser. On the server it is always `none` and asks nothing.

## Acting on it

```ruby
status.amend!("title" => "A shorter title")   # change it, and send it again
status.retry!                                 # send a returned write again as it was
status.let_go!                                # undo a held write, put a returned one away
```

Each answers the new status, and raises `ArgumentError` where `actions` does not have it. An amend the model refuses raises `ActiveRecord::RecordInvalid` and changes nothing.

- A held write is amended where it lies. The first version never leaves the device, and it stays held for what is left of its time.
- Behind a waiting write another is queued, because the first may be on its way. A waiting write cannot be let go.
- Several returned writes of one record are sent again as one.

A record whose creation was refused is gone from the device. Ask by name and id: `InstantRecord.write_status("Note", id)`.

## In a screen

```ruby
def body
  notes = Note.order(:created_at).to_a
  standings = InstantRecord.write_statuses(notes)
  list do
    notes.each do |note|
      row id: note.id do
        text note.title
        write_standing standings[note.id].facts, amend: "title"
      end
    end
  end
end
```

`write_statuses` takes records of one model and runs as many queries for a long list as for one record. `write_standing` draws the sentence, the reason and what was written, with Amend, Retry, Undo and Let go where they apply. The buttons are the app's own, and `perform` hears nothing of them. A settled write shows nothing unless you add `settled: true`.

For a view of your own, read the same strings in Swift:

```swift
let status = WriteStatus(node.args)
host.changeWrite(.amend, type: status.recordType, id: status.recordId, overrides: ["title": "New"])
```

## In a page

```erb
<% statuses = InstantRecord.write_statuses(@notes) %>
<% @notes.each do |note| %>
  <%= instant_record_write_status(statuses[note.id], amend: ["title"]) %>
<% end %>
```

## Hearing of it in the model

```ruby
class Note < ApplicationRecord
  include InstantRecord::Syncable

  on_returned_write { |status| Draft.keep(status.wrote) }
end
```

It runs on the device only, once for each write that came back. It does not run on the server. An error in it is logged and the sync goes on. Do not `retry!` in it without a limit: a write the server always refuses would come back each time. A retry never takes the place of a newer change that is still queued.

An action is on the write that was shown. When another has been made since, it is refused and says so.

## Several writes on one record

Anything queued is reported first, and `queued` says how many. A write that came back earlier is counted in `returned` and shows again once nothing is queued. It outranks a settled one until a person settles it.

## What is kept

Nothing but the moment a write was accepted: one short entry per record this device wrote, in `instant_record_sync_metadata`. It goes when the record is destroyed, leaves its window or belongs to another person. Records accepted before this version say `none`. There is no migration.

The banner and its sheet (`SyncNotice`) are unchanged, and show the refused writes of the whole app.
