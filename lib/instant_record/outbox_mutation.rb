module InstantRecord
  # Browser-local durable outbox. One row per write, created in the same
  # transaction as the record change. Drained in insertion order on sync.
  class OutboxMutation < ActiveRecord::Base
    self.table_name = "instant_record_outbox"

    serialize :changes_payload, coder: JSON
    serialize :rollback_payload, coder: JSON

    before_create { self.id ||= self.class.next_monotonic_id }
    # Set by a caller that deletes the write's clock itself, in the same transaction.
    attr_accessor :clock_apart

    after_destroy { InstantRecord::HLC.delete_mutation_hlc(id) unless clock_apart }

    scope :ordered, -> { order(:created_at, :id) }

    # Class methods rather than parameterized scopes so Roundhouse/Spinel AOT
    # compilation handles them identically to CRuby ActiveRecord.
    def self.matured(now = Time.now.utc)
      where("release_at IS NULL OR release_at <= :now", now: now)
    end

    def self.held(now = Time.now.utc)
      where("release_at IS NOT NULL AND release_at > :now", now: now)
    end

    # Lexicographically monotonic IDs using string timestamps + a per-process
    # sequence counter (no 64-bit integer math for wasm32 Spinel), so multiple
    # writes within the same millisecond preserve exact insertion order.
    def self.next_monotonic_id
      stamp = Time.now.utc.strftime("%Y%m%d%H%M%S%6N")
      if @last_id_stamp == stamp
        @last_id_seq = (@last_id_seq || 0) + 1
      else
        @last_id_stamp = stamp
        @last_id_seq = 0
      end
      "#{stamp}-#{format('%04x', @last_id_seq)}-#{SecureRandom.hex(6)}"
    end

    def held?(now = Time.now.utc)
      !release_at.nil? && release_at > now
    end

    def matured?(now = Time.now.utc)
      release_at.nil? || release_at <= now
    end

    def hlc
      InstantRecord::HLC.mutation_hlc(id)
    end

    def mutator?
      operation == "mutator"
    end

    def mutator_name
      changes_payload["mutator"] || record_id
    end

    def mutator_args
      changes_payload["args"] || {}
    end

    def touched_records
      Array(changes_payload["touched"])
    end

    # The records that learn of it when this comes back.
    def returned_records
      mutator? ? touched_records : [{ "type" => record_type, "id" => record_id }]
    end

    def as_mutation
      if mutator?
        {
          id: id,
          mutation_id: id,
          operation: "mutator",
          record_type: record_type,
          mutator: mutator_name,
          args: mutator_args
        }
      else
        payload = {
          id: id,
          record_type: record_type,
          record_id: record_id,
          operation: operation,
          changes: changes_payload,
          base_version: base_version
        }
        if has_attribute?(:schema_version) && self[:schema_version].present?
          payload[:schema_version] = self[:schema_version]
        end
        if (stamp = hlc)
          payload[:hlc] = stamp
        end
        payload
      end
    end
  end
end
