# What the iPhone app's simulator tests find on the server (native/ios/ui-test.sh).
# A small fixed inbox: sixty messages in Support, so there is a page of older mail to load, one of
# them with a reply, and one message in Billing. Ids are fixed so a test can
# name the row it means.
MailEntry.delete_all
Mailbox.delete_all
support = Mailbox.create!(id: "support")
billing = Mailbox.create!(id: "billing")
started = Time.utc(2026, 11, 1, 9)

(1..60).each do |n|
  id = format("ui-%02d", n)
  entry = support.append!(id: id, author: "Rae #{n}", attributes: { kind: "message", address: "rae#{n}@example.test", subject: "Question #{n}", body: "Could you look at number #{n}?" })
  entry.update_columns(created_at: started + n.minutes)
end
support.append!(id: "ui-reply", author: "theo", attributes: { kind: "reply", parent_id: "ui-60", body: "Looking at it now." })
billing.append!(id: "ui-b1", author: "Sam", attributes: { kind: "message", address: "sam@example.test", subject: "October invoice", body: "Could you send a copy?" })

# And for the other demos: an issue, a channel with two more pages of older
# messages, the Auth demo's notes, and one chat that was answered.
Issue.create!(title: "Fix the header")
ENV["SLACK_BACKFILL_MESSAGES"] = "150"
Slack::Seeds.apply
AuthNote.seed_demo
AssistantChat.create!(id: "ui-chat", title: "What syncs first?")
AssistantTurn.create!(assistant_chat_id: "ui-chat", prompt: "What syncs first?", engine: "server", author: "Guide", reply: "The newest of everything.\n\n- fifty messages of a channel\n- every issue")

# A channel whose second page is replies only, which add nothing to the
# conversation: the page after it is asked for all the same. Its oldest
# message is the one they answer.
Channel.create!(id: "channel-history", name: "history", kind: "channel")
history = Time.utc(2026, 11, 2, 9)
rows = [{ id: "history-parent", body: "Which grid for the annual report?", parent_message_id: nil, created_at: history }]
rows += (1..60).map { |n| { id: format("history-reply-%02d", n), body: "Twelve columns, reply #{n}.", parent_message_id: "history-parent", created_at: history + n.minutes } }
rows += (1..50).map { |n| { id: format("history-%02d", n), body: "Back to the poster, #{n}.", parent_message_id: nil, created_at: history + 1.day + n.minutes } }
Message.insert_all(rows.map { |row| row.merge(channel_id: "channel-history", chat_user_id: "bot-max", server_version: 1, sync_state: "synced", updated_at: row[:created_at]) })
