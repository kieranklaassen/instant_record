require "instant_record/sync_endpoint"

module InstantRecord
  # Keyset-cursor history pages, search widening, and single-record lookups for
  # shaped (`sync_shape`) and windowed (`sync_window`) models. Never uses
  # OFFSET, so page cost stays flat at any depth.
  class RecordsController < ActionController::API
    include SyncEndpoint

    # Independent of any model's window size: the ceiling a client can
    # request in one page.
    HARD_LIMIT = 200

    def index
      SyncScope.authenticate!(request)
      identity = SyncScope.identity(request)
      partition = SyncScope.partition(request, identity)
      eager_load_models!

      model = resolve_model(partition)
      return head :not_found unless model

      if SyncScope.partitioned?(model)
        part_value = SyncScope.partition_value(model, partition)
        return head :forbidden if part_value.nil?

        SyncScope.authorize_partition!(model, part_value, identity, request)
      end

      base = SyncScope.visible(model, identity, partition: partition)
      if (shape = model.instant_record_sync_shape)
        return render_shape(shape, base, SyncScope::Asker.new(identity, partition: partition, request: request))
      end

      window = model.instant_record_sync_window
      return head :unprocessable_entity unless window
      return head :bad_request if window.partition_by && params[:partition].blank?

      before_at = parse_time(params[:before_created_at])
      return head :bad_request if before_at.nil? || params[:before_id].blank?

      limit = (params[:limit].presence || window.limit).to_i.clamp(1, HARD_LIMIT)
      below = window.keyset_below(at: before_at, id: params[:before_id], partition: params[:partition], scope: base)
      below = below.where("#{model.quoted_table_name}.created_at <= ?", before_at) if SyncShape.needs_range?(model)

      result = PayloadBatch.page_payloads(below, limit: limit, allow_nil_cursor: false)
      render_page(records: result[:records], has_more: result[:has_more], next_before: result[:next_before])
    end

    private

    def resolve_model(partition)
      return InstantRecord.synced_model(params[:type]) if params[:type].present?
      return nil if partition.nil?

      models = SyncScope.models_for(partition)
      models.one? ? models.first : nil
    end

    def render_shape(shape, base, asker)
      lookup_id = params[:id].presence || params[:lookup].presence || params[:thread].presence
      if lookup_id
        records =
          if shape.respond_to?(:lookup_payloads)
            shape.lookup_payloads(base, lookup_id, asker: asker)
          else
            InstantRecord.record_payloads(shape.lookup(base, lookup_id, asker: asker))
          end
        return render_page(records: records, has_more: false)
      end

      searching = params[:search].present?
      return head :bad_request unless searching || params[:before_id].present?
      return head :bad_request if searching && !shape.searchable?

      before_at = nil
      if params[:before_id].present?
        before_at = parse_time(params[:before_created_at])
        return head :bad_request if before_at.nil?
      end

      page_options = {
        before_at: before_at,
        before_id: params[:before_id].presence,
        limit: params[:limit].presence,
        search: params[:search].presence,
        asker: asker
      }
      if shape.respond_to?(:page_payloads)
        result = shape.page_payloads(base, **page_options)
        records = result[:records]
      else
        result = shape.page(base, **page_options)
        records = InstantRecord.record_payloads(result[:records])
      end
      render_page(records: records, has_more: result[:has_more], next_before: result[:next_before])
    end

    def render_page(records:, has_more:, next_before: nil)
      payload = {
        records: records,
        has_more: has_more,
        server_time: InstantRecord::HLC.iso_now
      }
      payload[:next_before] = next_before if next_before
      render json: payload
    end

    # Time.zone.parse returns nil for unparseable input but raises
    # ArgumentError for out-of-range components ("25:61"); treat both as a bad
    # cursor so a crafted param is a 400, not a 500.
    def parse_time(value)
      Time.zone.parse(value.to_s)
    rescue ArgumentError
      nil
    end
  end
end
