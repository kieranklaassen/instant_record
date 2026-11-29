# Actions: several writes as one

`sync_action` is for a change that is more than one row's columns: a transfer, a reorder, a counter. It runs at once on the device, is sent as one thing, and runs again on the server, which decides.

```ruby
class Account < ApplicationRecord
  include InstantRecord::Syncable

  sync_action :transfer

  def self.transfer(args)
    from = find(args["from_id"])
    raise InstantRecord::MutationRejected, "Not enough" if from.balance < args["amount"]

    from.update!(balance: from.balance - args["amount"])
    to = find(args["to_id"])
    to.update!(balance: to.balance + args["amount"])
  end
end

Account.perform_sync_action(:transfer, from_id: a.id, to_id: b.id, amount: 25)
InstantRecord.mutate("Account.transfer", { from_id: a.id, to_id: b.id, amount: 25 })   # the same
```

- **On the device** it runs inside a savepoint. Its rows are not queued one by one: one entry is, with the action's name and arguments.
- **On the server** it runs in one transaction, once for each id it is sent under. Jobs it enqueues wait for the commit.
- **Refused on the device**, by `MutationRejected` or a validation, it raises there and nothing is kept. **Refused by the server**, what it did on the device is undone, and the reason is a notice.
- Records it creates have the same ids on both sides.
- In a compiled app write it as `def self.name(args)`, with no block. Arguments are plain JSON values. A time sent as text names its zone: the server reads one that does not in `config.time_zone`.

## Who may run one

```ruby
server_only do
  authorize_sync_action(:transfer) { |identity, args| identity&.owns?(args["from_id"]) }
  authorize_sync_action { |action, identity, args| identity&.admin? }   # every other action of the model
end
```

`identity` is what [`scope_from`](security.md) answered. What the action writes must be allowed by `sync_scope`, `sync_partition`, `writable_by` and [`sync_operations`](security.md#which-operations) too. Code of the server's own that calls it is not held to them.
