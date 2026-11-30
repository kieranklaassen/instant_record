require "test_helper"

class MailEntryTest < ActiveSupport::TestCase
  # The latest mark of one teammate decides; with none, mail someone else wrote is unread.
  # Ties in time fall to the later server_version.
  test "UNREAD follows each teammate's latest mark, whatever marks came before" do
    MailEntry.delete_all
    base = Time.utc(2026, 1, 1)
    rows = []
    expected = []
    runs = (0..3).flat_map { |size| %w[read unread].repeated_permutation(size).to_a }
    %w[rae maya].each do |author|
      runs.each do |marks|
        [false, true].each do |same_time|
          id = "message-#{author}-#{marks.join("-")}-#{same_time}"
          rows << { id: id, mailbox_id: "support", kind: "message", author: author, created_at: base, server_version: 1 }
          marks.each_with_index do |kind, at|
            rows << { id: "#{id}-#{at}", mailbox_id: "support", kind: kind, author: "maya", parent_id: id,
              created_at: same_time ? base : base + at, server_version: at + 2 }
          end
          # Another teammate's marks, marks in another inbox and replies say nothing about Maya's.
          opposite = marks.last == "read" ? "unread" : "read"
          rows << { id: "#{id}-theo", mailbox_id: "support", kind: opposite, author: "theo", parent_id: id, created_at: base + 60, server_version: 9 }
          rows << { id: "#{id}-billing", mailbox_id: "billing", kind: opposite, author: "maya", parent_id: id, created_at: base + 60, server_version: 9 }
          rows << { id: "#{id}-reply", mailbox_id: "support", kind: "reply", author: "maya", parent_id: id, created_at: base + 60, server_version: 9 }
          expected << id if marks.empty? ? author != "maya" : marks.last == "unread"
        end
      end
    end
    rows.each { |row| row.reverse_merge!(parent_id: nil) }
    MailEntry.insert_all!(rows.map { |row| row.merge(updated_at: row[:created_at]) })

    unread = MailEntry.open_messages.where(mailbox_id: "support").where(MailEntry::UNREAD, member: "maya")
    assert_equal expected.sort, unread.pluck(:id).sort
    assert_equal expected.size, unread.count
  end
end
