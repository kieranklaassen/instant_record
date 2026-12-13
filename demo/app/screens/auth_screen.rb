# The website's Auth page on a phone: who the server says is signed in, and
# the notes that person was sent. The session is the server's own cookie. The
# app holds it and says so to the server (`native:session.*`, DemoSession in
# native/ios/Inbox); what it hears back is kept, so the screen is the same
# with no network. Nothing here decides who may see a note: the list is
# whatever this phone was sent.
class AuthScreen < InstantRecord::Native::Screen
  extend InstantRecord::RuntimeScoped

  FACTS = ["person", "role", "since", "notes_on_server", "notes_for_you"].freeze

  def body
    person = kept("person")
    notes = AuthNote.order(created_at: :desc, id: :desc).to_a
    standings = InstantRecord.write_statuses(notes)
    navigation title: "Auth" do
      page = list refreshable: true do
        section("The session, as the server sees it") { session(person) }
        section("Sign in as") { people(person) }
        section "Notes on this phone (#{notes.size})" do
          text "Nothing here for you yet.", tone: "secondary" if notes.empty?
          notes.each { |note| line(note, standings[note.id.to_s]) }
        end
        section do
          text "Delete is offered on every note on purpose. Delete one that is not yours: it goes, the server refuses the write, and it comes back.", style: "footnote", tone: "secondary"
        end
        section("Write a note") { form(person) }
      end
      page.styled("on-appear", "native:session.show")
    end
  end

  # What the app hears of the session arrives under the name it was asked by.
  # "add" carries a note's `title`, `body` and `audience`, and "delete" names
  # one by its `id`.
  def perform(action, args, values)
    case action
    when "native:session.show" then heard(values) unless values.key?("error")
    when "native:session.sign_in", "native:session.sign_out"
      heard(values) unless values.key?("error")
      keep("error", values.fetch("error", ""))
    when "add" then write_note(values)
    when "delete"
      note = AuthNote.find_by(id: args.fetch("id", ""))
      note.destroy! if note
    end
  end

  private

  def session(person)
    on_server = kept("notes_on_server")
    for_you = kept("notes_for_you")
    since = kept("since")
    problem = kept("error")
    text(person.empty? ? "Signed out." : "Signed in as #{AuthPerson.name_for(person)}.", style: "headline")
    labeled_value "Role", kept("role") unless person.empty?
    labeled_value "Notes on the server", on_server unless on_server.empty?
    labeled_value "Notes this session may be sent", for_you unless for_you.empty?
    unless since.empty?
      stack "horizontal" do
        # A label as the rows above have: a text with no style is set to be read.
        text "Signed in", style: "body"
        spacer
        date since, tone: "secondary"
      end
    end
    button "Sign out", action: "native:session.sign_out" unless person.empty?
    text(problem).styled("color", "red") unless problem.empty?
  end

  def people(person)
    AuthPerson::IDS.each do |id|
      name = "#{AuthPerson.name_for(id)}, #{AuthPerson.role_for(id)}"
      if id == person
        labeled name, image: "checkmark"
      else
        button name, action: "native:session.sign_in", args: { "person" => "#{id}" }, image: "person"
      end
    end
    text "No passwords here, so you can be anyone. A real app puts its own sign-in in this spot. The cookie, and everything after it, is real.", style: "footnote", tone: "secondary"
  end

  # A write on its way may be sent while it is being changed, so only one that
  # came back can be.
  def line(note, standing)
    id = note.id.to_s
    row id: id do
      text note.title, style: "headline"
      text note.body.to_s unless note.body.to_s.empty?
      text "#{AuthNote.audience_label(note.audience)}. Written by #{AuthPerson.name_for(note.owner_id)}.", style: "caption", tone: "secondary"
      write_standing standing.facts, amend: standing.returned? ? "title body" : "" if standing && standing.state != "none"
      swipe "Delete", action: "delete", args: { "id" => id }, role: "destructive", image: "trash"
    end
  end

  def form(person)
    if person.empty?
      text "Sign in to write a note.", tone: "secondary"
      return
    end
    field "title", label: "Title"
    field "body", label: "What it says", multiline: true
    picker "audience", label: "Who may see it", value: "owner" do
      option "Only me", "owner"
      option "Signed-in people", "members"
      option "Admins and me", "admins"
      option "Everyone", "everyone"
    end
    button "Add note", action: "add"
    text "It will be written as #{AuthPerson.name_for(person)}.", style: "footnote", tone: "secondary"
  end

  # The owner is a convenience and not a rule: the server takes it from its
  # own session, and refuses a note written in someone else's name. A note with
  # no title is refused here, and what was typed stays in the form.
  def write_note(values)
    person = kept("person")
    return if person.empty?
    AuthNote.create!(owner_id: person, audience: values.fetch("audience", "owner"), title: values.fetch("title", "").strip, body: values.fetch("body", "").strip)
  end

  def heard(values)
    FACTS.each { |name| keep(name, values.fetch(name, "")) }
    keep("error", "")
  end

  # What was last heard of the session, in this phone's own key-value store.
  client_only do
    def kept(name) = InstantRecord::SyncMetadata.get("auth:" + name).to_s
    def keep(name, value) = InstantRecord::SyncMetadata.set("auth:" + name, value)
  end

  # Rails draws this screen for nobody: it has a session of its own to ask.
  server_only do
    def kept(name) = ""
    def keep(name, value) = nil
  end
end
