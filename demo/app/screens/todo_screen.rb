# The website's Todo page on a phone: what is open, then what is done, and a
# field under them. A write lands in the phone's database first, and the
# server may still refuse it.
class TodoScreen < InstantRecord::Native::Screen
  def body
    issues = Issue.order(created_at: :desc, id: :desc).to_a
    waiting = issues.reject { |issue| done?(issue) }
    done = issues.select { |issue| done?(issue) }
    standings = InstantRecord.write_statuses(issues)
    navigation title: "Todo" do
      list refreshable: true do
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
          text "Try the title “reject me”. The phone saves it, then the server's rule rejects it and it leaves the list.", style: "footnote", tone: "secondary"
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

  # The whole line is the button that ticks it.
  def line(issue, standing)
    id = issue.id.to_s
    finished = done?(issue)
    row id: id do
      tick = button issue.title, action: "toggle", args: { "id" => id }, image: finished ? "checkmark.circle.fill" : "circle"
      tick.styled("color", finished ? "muted" : "ink")
      tick.styled("strike") if finished
      tick.styled("label", "#{issue.title}, #{finished ? "done" : "open"}")
      tick.styled("hint", finished ? "Opens it again" : "Marks it done")
      write_standing standing.facts, amend: "title" if standing && (standing.returned? || standing.held?)
      swipe "Delete", action: "delete", args: { "id" => id }, role: "destructive", image: "trash"
    end
  end
end
