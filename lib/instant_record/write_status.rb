module InstantRecord
  # How a record's last local write stands:
  #
  #   status = note.write_status
  #   status.state      # "held", "waiting", "settled", "returned" or "none"
  #   status.at         # since when
  #   status.reason     # why the server refused it
  #   status.wrote      # what the person wrote
  #   status.actions    # which of amend, retry and let_go apply
  #   status.amend!("title" => "A shorter title")
  #
  # held::     kept on this device until `release_at` (hold_for).
  # waiting::  on this device, and the server has not answered yet.
  # settled::  the server accepted it. That is all it says: another client may
  #            not have seen it.
  # returned:: the server refused it, a newer change overwrote it, or the server
  #            kept failing on it. What was written is kept until it is amended,
  #            sent again or let go.
  # none::     this device has no write of its own to report on.
  #
  # Nothing is stored for it but the moment a write was accepted. The rest is
  # read from the outbox, the sync notices and the writes set aside after server
  # errors. A queued write counts as the last one, also where an older one came
  # back: `returned` says how many did, and they show again once nothing is queued.
  class WriteStatus
    # SyncMetadata key: the moment this device heard that a write was accepted.
    SETTLED_PREFIX = "settled:".freeze

    # What a person reads, in one sentence, for each state.
    LABELS = {
      "none" => "",
      "held" => "Not sent yet. You can still undo it.",
      "waiting" => "Saved on this device. Waiting for the server.",
      "settled" => "The server has it.",
      "returned" => "Not accepted."
    }.freeze

    # Ids in one query. SQLite takes a bounded number of them.
    BATCH = 400

    attr_reader :record_type, :record_id, :state, :at, :operation, :mutation_id, :reason, :reasons,
      :kind, :wrote, :server_attributes, :release_at, :queued, :returned, :actions

    def initialize(record_type, record_id)
      @record_type = record_type.to_s
      @record_id = record_id.to_s
      @state = "none"
      @at = nil
      @operation = ""
      @mutation_id = ""
      @reason = ""
      @reasons = []
      @kind = ""
      @wrote = {}
      @server_attributes = {}
      @release_at = nil
      @queued = 0
      @returned = 0
      @actions = []
    end

    def held? = @state == "held"
    def waiting? = @state == "waiting"
    def settled? = @state == "settled"
    def returned? = @state == "returned"

    # One sentence for a person. See LABELS.
    def label
      return "The server did not confirm it." if @kind == "failed"

      LABELS.fetch(@state, "")
    end

    # Change what was written. A held write is changed where it lies, so the
    # first version never leaves the device, and stays held for what is left of
    # its time. Behind a waiting one another write is queued. A returned one is
    # sent again with the changes. Answers how the record stands then.
    def amend!(changes)
      require_action!("amend")
      case @state
      when "held" then amend_held(changes)
      when "waiting" then amend_waiting(changes)
      else resend(changes)
      end
      WriteStatus.find(@record_type, @record_id)
    end

    # Send a returned write again as it was.
    def retry!
      require_action!("retry")
      resend({})
      WriteStatus.find(@record_type, @record_id)
    end

    # Give up a write: a held one is undone, a returned one is put away.
    def let_go!
      require_action!("let_go")
      if @state == "held"
        done = Client.cancel_pending(@mutation_id)
        raise ArgumentError, "The write has been sent already" unless done
      else
        SyncNotice.transaction do
          WriteStatus.claim_notices(@record_type, @record_id).each { |notice| notice.dismiss! }
        end
      end
      WriteStatus.find(@record_type, @record_id)
    end

    # A form sends every field it shows, as text. Those left as they were are
    # not changes, and keep what they were: a number, nothing at all, a list.
    def changed_from(fields)
      out = {}
      fields.each { |name, value| out[name] = value unless @wrote.key?(name) && @wrote[name].to_s == value.to_s }
      out
    end

    # For JSON: the bridges, the React hook and the Swift app read this.
    def as_status
      {
        "record_type" => @record_type,
        "record_id" => @record_id,
        "state" => @state,
        "label" => label,
        "at" => WriteStatus.stamp(@at),
        "release_at" => WriteStatus.stamp(@release_at),
        "operation" => @operation,
        "mutation_id" => @mutation_id,
        "kind" => @kind,
        "reason" => @reason,
        "reasons" => @reasons,
        "wrote" => @wrote,
        "server_attributes" => @server_attributes,
        "queued" => @queued,
        "returned" => @returned,
        "actions" => @actions
      }
    end

    # The same as strings by name, which is what a Ruby screen's element takes:
    # `write_standing note.write_status.facts`. What was written is there under
    # "wrote:" and the column's name.
    #: () -> Hash[String, String]
    def facts
      out = { "state" => @state }
      out["label"] = label
      out["type"] = @record_type
      out["id"] = @record_id
      out["mutation"] = @mutation_id
      out["at"] = WriteStatus.stamp(@at).to_s
      out["release_at"] = WriteStatus.stamp(@release_at).to_s
      out["reason"] = @reason
      out["kind"] = @kind
      out["queued"] = @queued.to_s
      out["returned"] = @returned.to_s
      out["actions"] = @actions.join(" ")
      @wrote.each { |name, value| out["wrote:" + name.to_s] = value.to_s unless value.nil? }
      out
    end

    # -- Reading.

    # How one record stands, by its model's name and its id: the record itself
    # may be gone, as a refused create is.
    def self.find(record_type, record_id)
      lookup(record_type.to_s, [record_id.to_s]).fetch(record_id.to_s)
    end

    # How each of many records of one model stands, by id.
    def self.of(records)
      list = records.to_a
      return {} if list.empty?

      type = list.first.class.name
      ids = []
      list.each do |record|
        raise ArgumentError, "Give write_statuses records of one model" unless record.class.name == type

        ids << record.id.to_s
      end
      lookup(type, ids)
    end

    # The queries are as many for a screenful as for one record. The server has
    # no writes of its own and is asked nothing.
    def self.lookup(record_type, ids)
      found = {}
      ids.each { |id| found[id] = new(record_type, id) }
      return found unless InstantRecord.browser?

      now = Time.now.utc
      acting = {}
      mutator_mutations.each do |mutation|
        touched_ids(mutation.touched_records, record_type).each { |id| (acting[id] ||= []) << mutation }
      end
      elsewhere = {}
      (failed_notices(record_type) + mutator_notices).each do |notice|
        concerned_ids(notice, record_type).each { |id| (elsewhere[id] ||= []) << notice }
      end
      found.keys.each_slice(BATCH) do |slice|
        queued = {}
        OutboxMutation.where(record_type: record_type, record_id: slice).ordered.each do |mutation|
          (queued[mutation.record_id.to_s] ||= []) << mutation unless mutation.mutator?
        end
        back = {}
        SyncNotice.active.where(record_type: record_type, record_id: slice).each do |notice|
          (back[notice.record_id.to_s] ||= []) << notice unless notice.operation == "mutator"
        end
        marks = {}
        SyncMetadata.where(key: slice.map { |id| settled_key(record_type, id) }).each { |entry| marks[entry.key] = entry.value }
        slice.each do |id|
          waiting = (queued[id] || []) + (acting[id] || [])
          returned = (back[id] || []) + (elsewhere[id] || [])
          found[id].read(oldest_first(waiting), oldest_written_first(returned), marks[settled_key(record_type, id)], now)
        end
      end
      found
    end

    # Called once by `lookup` with what was found, oldest first. :nodoc:
    def read(waiting, returned, settled_at, now)
      @queued = waiting.size
      @returned = returned.size
      if waiting.any?
        read_queued(waiting.last, now)
        # There is no row to change until what created it is sent again.
        @actions.delete("amend") if returned.any? { |notice| notice.operation == "create" }
      elsif returned.any?
        read_returned(returned)
      elsif settled_at
        @state = "settled"
        @at = Client.parse_time(settled_at.to_s)
      end
      self
    end

    # One write that came back, on its own, whatever else is queued on the record.
    def self.of_returned(record_type, record_id, notice)
      new(record_type.to_s, record_id.to_s).read([], [notice], nil, Time.now.utc)
    end

    # -- Acting, from a page, a worker or an app: one JSON-ready answer.

    # `input` has "action" ("write_statuses", "write_amend", "write_retry" or
    # "write_let_go"), "type", and "ids" or "id" and "overrides". With
    # "mutation_id" it acts on the write that was shown, and on no later one.
    def self.answer(input)
      action = input["action"].to_s
      type = input["type"].to_s
      if action == "write_statuses"
        ids = Array(input["ids"]).map { |id| id.to_s }
        list = lookup(type, ids).values
        return { "ok" => true, "statuses" => list.map { |status| status.as_status } }
      end

      shown = input["mutation_id"].to_s
      standing = find(type, input["id"].to_s)
      raise ArgumentError, "This write has changed since it was shown" unless shown.empty? || shown == standing.mutation_id

      status = act_on(standing, action, input["overrides"])
      {
        "ok" => true,
        "action" => action,
        "statuses" => [status.as_status],
        "notices" => SyncNotice.active.recent.map { |notice| notice.as_notice }
      }
    end

    def self.act_on(status, action, overrides)
      case action
      when "write_amend" then status.amend!(status.changed_from(SyncNotice.normalize_hash(overrides)))
      when "write_retry" then status.retry!
      when "write_let_go" then status.let_go!
      else raise ArgumentError, "Unknown write action: #{action}"
      end
    end

    # -- The mark of an accepted write.

    def self.settled_key(record_type, record_id)
      "#{SETTLED_PREFIX}#{record_type}:#{record_id}"
    end

    # The server accepted this mutation. A record that is gone keeps no mark.
    # +kept+ holds the entries read in this transaction, by key (Rebaser.kept_for).
    def self.settle(mutation, kept)
      at = Time.now.utc.iso8601(TIME_PRECISION)
      if mutation.mutator?
        mutation.touched_records.each do |entry|
          if entry["op"] == "destroy"
            forget(entry["type"], entry["id"])
          else
            SyncMetadata.set(settled_key(entry["type"], entry["id"]), at)
          end
        end
      elsif mutation.operation == "destroy"
        forget(mutation.record_type, mutation.record_id)
      else
        key = settled_key(mutation.record_type, mutation.record_id)
        mark = kept[key]
        if mark
          mark.update!(value: at)
        else
          SyncMetadata.create!(key: key, value: at)
        end
      end
    end

    def self.forget(record_type, record_id)
      SyncMetadata.delete(settled_key(record_type, record_id))
    end

    # "Mail::Entry" begins as "Mail" does.
    def self.mark_of?(key, record_type)
      prefix = "#{SETTLED_PREFIX}#{record_type}:"
      key.start_with?(prefix) && !key.start_with?(prefix + ":")
    end

    # Rows that left without callbacks, as an eviction's do, leave their marks.
    def self.forget_missing(model)
      prefix = "#{SETTLED_PREFIX}#{model.name}:"
      marks = SyncMetadata.where("key >= :from AND key < :to", from: prefix, to: prefix.chop + ";").to_a
      marks = marks.select { |entry| mark_of?(entry.key, model.name) }
      ids = marks.map { |entry| entry.key[prefix.length..] }
      kept = {}
      ids.each_slice(BATCH) { |slice| model.where(id: slice).each { |record| kept[record.id.to_s] = true } }
      marks.each { |entry| entry.destroy unless kept[entry.key[prefix.length..]] }
    end

    # -- Parts of the above.

    def self.stamp(time)
      time ? time.utc.iso8601(TIME_PRECISION) : nil
    end

    # The ids of one model's records in what an action touched, each once.
    def self.touched_ids(entries, record_type)
      ids = []
      entries.each { |entry| ids << entry["id"].to_s if entry["type"].to_s == record_type }
      ids.uniq
    end

    # An action that came back names no record of its own: what it touched does.
    def self.concerned_ids(notice, record_type)
      ids = []
      if notice.operation == "mutator"
        ids = touched_ids(Array(SyncNotice.normalize_hash(notice.attempted_changes)["touched"]), record_type)
      elsif notice.record_type == record_type
        ids << notice.record_id.to_s
      end
      ids
    end

    def self.concerns?(notice, record_type, record_id)
      concerned_ids(notice, record_type).include?(record_id)
    end

    def self.oldest_first(rows)
      rows.sort_by { |row| stamp(row.created_at).to_s + " " + row.id.to_s }
    end

    # In the order they were written, which a mutation's id says, and not the
    # order they came back. An id of another kind, and none, count by the clock.
    def self.oldest_written_first(notices)
      notices.sort_by do |notice|
        id = notice.mutation_id.to_s
        id.length > 20 && id[20] == "-" ? id : notice.created_at.utc.strftime("%Y%m%d%H%M%S%6N")
      end
    end

    def self.mutator_mutations
      OutboxMutation.where(operation: "mutator").ordered.to_a
    end

    def self.mutator_notices
      SyncNotice.active.where(operation: "mutator").to_a
    end

    # What the server kept failing on, as notices that are not saved.
    def self.failed_notices(record_type)
      list = []
      Client.quarantined_entries.each do |entry|
        list << failed_notice(entry) if entry["record_type"] == record_type || entry["operation"] == "mutator"
      end
      list
    end

    def self.failed_notice(entry)
      SyncNotice.new(
        mutation_id: entry["mutation_id"].to_s,
        kind: "failed",
        record_type: entry["record_type"].to_s,
        record_id: entry["record_id"].to_s,
        operation: entry["operation"].to_s,
        reason: entry["error"].to_s,
        attempted_changes: SyncNotice.normalize_hash(entry["changes"]),
        server_attributes: {},
        created_at: Client.parse_time(entry["quarantined_at"].to_s)
      )
    end

    # Every notice of a record, saved: what the server kept failing on becomes
    # one here, so that sending it again and putting it away have one path.
    def self.claim_notices(record_type, record_id)
      failed_notices(record_type).each do |notice|
        next unless concerns?(notice, record_type, record_id)

        SyncNotice.record!(
          mutation_id: notice.mutation_id, kind: "rejected", record_type: notice.record_type, record_id: notice.record_id,
          operation: notice.operation, reason: notice.reason, attempted_changes: notice.attempted_changes
        )
        SyncMetadata.delete("#{Client::QUARANTINE_PREFIX}#{notice.mutation_id}")
      end
      rows = SyncNotice.active.where(record_type: record_type, record_id: record_id).to_a
      mine = rows.reject { |notice| notice.operation == "mutator" }
      mine += mutator_notices.select { |notice| concerns?(notice, record_type, record_id) }
      oldest_written_first(mine)
    end

    private

    def read_queued(mutation, now)
      held = mutation.held?(now)
      @state = held ? "held" : "waiting"
      @at = mutation.created_at
      @release_at = held ? mutation.release_at : nil
      @operation = mutation.operation
      @mutation_id = mutation.id
      @wrote = mutation.mutator? ? mutation.mutator_args : written(mutation.changes_payload)
      # An action's arguments are not columns: it is changed once it has come back.
      return if mutation.mutator?

      @actions << "amend" unless mutation.operation == "destroy"
      @actions << "let_go" if held
    end

    def read_returned(notices)
      last = notices.last
      refused = notices.find { |notice| notice.operation == "create" } || last
      @state = "returned"
      @at = last.created_at
      @operation = last.operation
      @mutation_id = last.mutation_id.to_s
      @kind = last.kind
      @reason = refused.reason.to_s
      @reasons = notices.map { |notice| notice.reason.to_s }.uniq
      @server_attributes = SyncNotice.normalize_hash(last.server_attributes)
      @wrote = {}
      if last.operation == "mutator"
        @wrote = SyncNotice.normalize_hash(SyncNotice.normalize_hash(last.attempted_changes)["args"])
      else
        notices.each { |notice| @wrote = @wrote.merge(written(notice.attempted_changes)) unless notice.operation == "mutator" }
      end
      @actions = last.operation == "destroy" ? %w[retry let_go] : %w[amend retry let_go]
    end

    def row?
      model = InstantRecord.synced_model(@record_type)
      !model.nil? && !model.find_by(id: @record_id).nil?
    end

    # The columns that writes still queued on the record hold, as they stand.
    def queued_changes
      out = {}
      OutboxMutation.where(record_type: @record_type, record_id: @record_id).ordered.each do |mutation|
        out = out.merge(written(mutation.changes_payload)) unless mutation.mutator?
      end
      out
    end

    # What a person wrote, without the gem's own columns.
    def written(payload)
      out = {}
      SyncNotice.normalize_hash(payload).each { |name, value| out[name] = value unless SyncNotice::NON_WRITABLE_COLUMNS.include?(name) }
      out
    end

    def require_action!(action)
      return if @actions.include?(action)

      done = { "amend" => "amended", "retry" => "retried", "let_go" => "let go" }
      raise ArgumentError, "A write that is #{@state} cannot be #{done[action]}"
    end

    def record!
      model = InstantRecord.synced_model(@record_type)
      raise ArgumentError, "Unknown synced model: #{@record_type}" unless model

      record = model.find_by(id: @record_id)
      raise ArgumentError, "The record is gone" unless record

      record
    end

    def writable(record, changes)
      allowed = record.class.column_names - SyncNotice::NON_WRITABLE_COLUMNS
      out = {}
      changes.each { |name, value| out[name.to_s] = value if allowed.include?(name.to_s) }
      out
    end

    def amend_held(changes)
      record = record!
      # A staging branch hands over the writes it added, and not a change to one
      # from before it.
      return amend_held_in_branch(record, changes) if InstantRecord.branched?

      OutboxMutation.transaction do
        mutation = OutboxMutation.find_by(id: @mutation_id)
        raise ArgumentError, "The write has been sent already" unless mutation && mutation.held?

        record.amend_outbox_mutation(mutation)
        record.update!(writable(record, changes))
      end
    end

    def amend_held_in_branch(record, changes)
      record.hold_for = [@release_at.to_f - Time.now.to_f, 0.0].max
      record.update!(writable(record, changes))
    end

    def amend_waiting(changes)
      record = record!
      record.update!(writable(record, changes))
    end

    # One write for all that came back, however many writes it was: their
    # changes oldest first, as a create when one of them was. The others are put
    # away with it.
    def resend(changes)
      SyncNotice.transaction do
        unconfirmed = WriteStatus.failed_notices(@record_type).map { |notice| notice.mutation_id.to_s }
        notices = WriteStatus.claim_notices(@record_type, @record_id)
        last = notices.last
        raise ArgumentError, "Nothing has come back" unless last

        if last.operation == "mutator"
          same = changes.empty? && unconfirmed.include?(last.mutation_id.to_s) ? last.mutation_id.to_s : nil
          last.retry!(changes, same)
        else
          rows = notices.reject { |notice| notice.operation == "mutator" }
          base = last
          merged = {}
          unless last.operation == "destroy"
            base = rows.find { |notice| notice.operation == "create" } || last
            rows.each { |notice| merged = merged.merge(SyncNotice.normalize_hash(notice.attempted_changes)) }
          end
          newer = queued_changes
          if base.operation == "destroy"
            raise ArgumentError, "A newer change of this record is waiting" if newer.any?
          elsif base.operation == "create"
            merged = merged.merge(newer)
          else
            raise ArgumentError, "The record is gone" if SyncNotice.normalize_hash(base.server_attributes).empty? && !row?
            # What was written since stays.
            merged = merged.reject { |name, _value| newer.key?(name) }
          end
          sent = merged.merge(changes)
          if newer.any? && base.operation == "update" && written(sent).empty?
            base.dismiss!
          else
            base.update!(attempted_changes: merged) unless newer.empty?
            base.retry!(sent)
          end
          rows.each { |notice| notice.dismiss! unless notice.id == base.id }
        end
      end
    end
  end
end
