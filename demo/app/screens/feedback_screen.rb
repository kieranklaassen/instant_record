# A note to the people who make the app, in a sheet from the mailbox's View
# menu. A note is mail from the member to the inbox: it is written on the
# phone, shows at once, and goes out with the next sync. Under the form are the
# member's latest notes, each with how its write stands.
class FeedbackScreen < InstantRecord::Native::Screen
  SUBJECT = "Feedback"
  SHOWN = 5

  def member = param("member")
  def inbox = param("inbox")
  def mail = MailAccess.new(member, inbox)

  def body
    unless mail.allowed?
      navigation(title: "Feedback") { text "This inbox is not yours to write to.", tone: "secondary" }
      return
    end

    sent = notes
    standings = InstantRecord.write_statuses(sent)
    navigation title: "Feedback" do
      list do
        section "Sent with your note" do
          labeled_value "From", member
          labeled_value "Inbox", inbox
        end
        unless sent.empty?
          section "Your notes" do
            sent.each do |note|
              row id: note.id do
                text note.body.to_s
                date note.created_at.utc.iso8601(6), style: "caption", tone: "secondary"
                standing = standings[note.id.to_s]
                write_standing standing.facts if standing && standing.state != "none"
              end
            end
          end
        end
      end
      bottom do
        field "note", label: "What should we know?", multiline: true
        button "Send", action: "send", image: "send"
      end
    end
  end

  # "send" carries what was typed as `note`.
  def perform(action, args, values)
    mail = self.mail
    return unless action == "send" && mail.allowed?

    words = values.fetch("note", "").strip
    mail.write(SUBJECT, words) unless words.empty?
  end

  private

  def notes
    MailEntry.where(mailbox_id: inbox, kind: "message", author: member, subject: SUBJECT).order(created_at: :desc, id: :desc).limit(SHOWN).to_a
  end
end
