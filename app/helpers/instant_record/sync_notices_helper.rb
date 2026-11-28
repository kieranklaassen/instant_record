module InstantRecord
  # View helpers for surfacing quarantined InstantRecord::SyncNotice rows in
  # Hotwire / ERB pages. Works in both CRuby Rails and compiled browser builds.
  module SyncNoticesHelper
    def instant_record_sync_notices(notices: nil, record_type: nil, record_id: nil, mount_path: nil, return_to: nil, id: "instant-record-sync-notices")
      list =
        if notices.nil?
          scope = InstantRecord::SyncNotice.active.recent
          scope = scope.where(record_type: record_type.to_s) if record_type
          scope = scope.where(record_id: record_id.to_s) if record_id
          scope.to_a
        else
          Array(notices)
        end

      base = (mount_path || instant_record_mount_path).to_s.sub(%r{/+\z}, "")
      back = return_to || (respond_to?(:request) && request ? request.fullpath : "/")

      render partial: "instant_record/sync_notices/notices", locals: {
        notices: list,
        base_path: "#{base}/sync_notices",
        return_to: back,
        dom_id: id
      }
    end

    # How one write stands, drawn beside its record:
    #
    #   <% statuses = InstantRecord.write_statuses(@notes) %>
    #   <%= instant_record_write_status(statuses[note.id], amend: ["title"]) %>
    #
    # `amend` names the columns a person may change; only those that were
    # written are offered. A settled write is not shown without `settled: true`.
    # The server has no writes of its own, so there it shows nothing.
    def instant_record_write_status(status, amend: [], settled: false, mount_path: nil, return_to: nil)
      base = (mount_path || instant_record_mount_path).to_s.sub(%r{/+\z}, "")
      back = return_to || (respond_to?(:request) && request ? request.fullpath : "/")
      fields = status.actions.include?("amend") ? amend.map { |name| name.to_s }.select { |name| status.wrote.key?(name) } : []

      render partial: "instant_record/write_statuses/write_status", locals: {
        status: status,
        shown: status.held? || status.waiting? || status.returned? || (settled && status.settled?),
        at: InstantRecord::WriteStatus.stamp(status.at).to_s,
        release_at: InstantRecord::WriteStatus.stamp(status.release_at).to_s,
        amendable: fields,
        base_path: "#{base}/sync_notices/writes",
        return_to: back
      }
    end

    def instant_record_notice_diff(notice)
      notice.respond_to?(:field_diffs) ? notice.field_diffs : []
    end

    private

    def instant_record_mount_path
      if defined?(Rails) && Rails.application && Rails.application.config.respond_to?(:instant_record)
        configured = Rails.application.config.instant_record.mount_path
        return configured if configured.is_a?(String)
      end
      InstantRecord::DEFAULT_MOUNT_PATH
    end
  end
end
