# The website's Todo page on a phone: what is open, then what is done, and a
# field under them. A write lands in the phone's database first, and the
# server may still refuse it.
class TodoScreen < InstantRecord::Native::Screen
  extend InstantRecord::RuntimeScoped

  def body
    issues = Issue.order(created_at: :desc, id: :desc).to_a
    waiting = issues.reject { |issue| done?(issue) }
    done = issues.select { |issue| done?(issue) }
    standings = InstantRecord.write_statuses(issues)
    refused = refused_issues
    navigation title: "Todo" do
      list refreshable: true do
        unless refused.empty?
          section "Not accepted (#{refused.size})" do
            refused.each { |standing| write_standing(standing.facts, amend: "title").keyed(standing.record_id) }
          end
        end
        section "Open (#{waiting.size})" do
          waiting.each { |issue| line(issue, standings[issue.id.to_s]) }
          text "Nothing to do. Add an issue below.", tone: "secondary" if waiting.empty?
        end
        unless done.empty?
          section "Done (#{done.size})" do
            done.each { |issue| line(issue, standings[issue.id.to_s]) }
          end
        end
        section do
          text "Try the title “reject me”. The phone saves it, then the server's rule rejects it, and you can change it and send it again.", style: "footnote", tone: "secondary"
        end
      end
      bottom do
        field "title", label: "Add an issue"
        button "Add", action: "add", image: "send"
      end
    end
  end

  # "add" carries what was typed as `title`. "toggle" and "delete" name an
  # issue by its `id`.
  def perform(action, args, values)
    case action
    when "add"
      title = values.fetch("title", "").strip
      Issue.create!(title: title) unless title.empty?
    when "toggle"
      issue = Issue.find_by(id: args.fetch("id", ""))
      issue.update!(state: done?(issue) ? "open" : "done") if issue
    when "delete"
      issue = Issue.find_by(id: args.fetch("id", ""))
      issue.destroy! if issue
    end
  end

  private

  def done?(issue) = issue.state == "done"

  # The whole line is the button that ticks it. A write on its way may be sent
  # while it is being changed, so only one that came back can be.
  def line(issue, standing)
    id = issue.id.to_s
    finished = done?(issue)
    row id: id do
      tick = button issue.title, action: "toggle", args: { "id" => id }, image: finished ? "checkmark.circle.fill" : "circle"
      tick.styled("color", finished ? "muted" : "ink")
      tick.styled("strike") if finished
      tick.styled("label", "#{issue.title}, #{finished ? "done" : "open"}")
      tick.styled("hint", finished ? "Opens it again" : "Marks it done")
      write_standing standing.facts, amend: standing.returned? ? "title" : "" if standing && standing.state != "none"
      swipe "Delete", action: "delete", args: { "id" => id }, role: "destructive", image: "trash"
    end
  end

  # A new issue the server refused is in no list, since the server never had
  # it. What was typed stays here until it is sent again or let go.
  client_only do
    def refused_issues
      InstantRecord.sync_notices.where(record_type: "Issue", operation: "create").to_a.map { |notice| InstantRecord.write_status("Issue", notice.record_id) }
    end
  end

  server_only do
    def refused_issues = []
  end
end
