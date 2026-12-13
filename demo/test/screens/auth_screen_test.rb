require "test_helper"

class AuthScreenTest < ActiveSupport::TestCase
  # A phone keeps what it heard of the session in its own store, which Rails
  # has none of (test/integration/native_demos_test.rb covers the real one).
  class OnAPhone < AuthScreen
    cattr_accessor :store, default: {}

    private

    def kept(name) = store.fetch(name, "")
    def keep(name, value) = store[name] = value
  end

  ADA = { "person" => "ada", "role" => "admin", "since" => "2026-12-13T09:00:00Z", "notes_on_server" => "6", "notes_for_you" => "4" }.freeze

  setup do
    OnAPhone.store = {}
    AuthNote.delete_all
  end

  test "asks for the session when it appears" do
    assert_equal "on-appear native:session.show", found("list").first.props["with"]
  end

  test "signed out, the people are offered and the form is not" do
    assert_includes texts, "Signed out."
    assert_equal %w[ada ben cleo], sign_ins
    assert_empty found("field")
    assert_not_includes found("button").map(&:text), "Sign out"
  end

  test "signed in, it says who, as what, and how many notes are for them" do
    hear "native:session.sign_in", ADA

    assert_includes texts, "Signed in as Ada."
    assert_equal({ "Role" => "admin", "Notes on the server" => "6", "Notes this session may be sent" => "4" }, found("labeled").to_h { |node| [node.text, node.props["value"]] })
    assert_equal %w[ben cleo], sign_ins
    assert_equal %w[title body], found("field").map { |node| node.props["name"] }
    assert_includes found("button").map(&:text), "Sign out"
  end

  test "a sign-in that failed says why and leaves the session as it was" do
    hear "native:session.sign_in", ADA
    hear "native:session.sign_in", { "error" => "You are offline." }

    assert_includes texts, "Signed in as Ada."
    assert_includes texts, "You are offline."
    hear "native:session.sign_out", {}
    assert_includes texts, "Signed out."
    assert_not_includes texts, "You are offline."
  end

  test "asking for the session with no network changes nothing and says nothing" do
    hear "native:session.show", ADA
    hear "native:session.show", { "error" => "You are offline." }

    assert_includes texts, "Signed in as Ada."
    assert_not_includes texts, "You are offline."
  end

  test "a note is written as the person signed in, for the audience chosen" do
    screen.perform("add", {}, { "title" => "Early", "body" => "Nobody yet" })
    assert_equal 0, AuthNote.count, "nobody is signed in"

    hear "native:session.sign_in", ADA
    screen.perform("add", {}, { "title" => " Rota ", "body" => "Mondays", "audience" => "admins" })
    screen.perform("add", {}, { "title" => "Mine" })
    assert_raises(ActiveRecord::RecordInvalid, "a form that was refused keeps what was typed") { screen.perform("add", {}, { "title" => "  ", "body" => "Long" }) }

    assert_equal [["Rota", "Mondays", "admins", "ada"], ["Mine", "", "owner", "ada"]], AuthNote.order(:created_at).pluck(:title, :body, :audience, :owner_id)
    assert_equal ["Notes on this phone (2)"], found("section").map(&:text).grep(/phone/)
  end

  test "every note can be deleted here, whoever wrote it" do
    note = AuthNote.create!(owner_id: "ben", audience: "everyone", title: "Welcome", body: "Hello")
    assert_includes texts, "Everyone. Written by Ben."

    screen.perform("delete", { "id" => "missing" }, {})
    screen.perform("delete", found("swipe").first.args, {})
    assert_not AuthNote.exists?(note.id)
  end

  private

  def screen = OnAPhone.new
  def hear(action, values) = screen.perform(action, {}, values)
  def nodes(node = screen.render) = [node] + node.children.flat_map { |child| nodes(child) }
  def found(kind) = nodes.select { |node| node.kind == kind }
  def texts = found("text").map(&:text)
  def sign_ins = found("button").select { |button| button.action == "native:session.sign_in" }.map { |button| button.args["person"] }
end
