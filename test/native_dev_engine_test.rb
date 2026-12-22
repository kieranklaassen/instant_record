require "test_helper"
require "json"
require "net/http"
require "rbconfig"
require "socket"
require "timeout"
require "tmpdir"
require "instant_record/native/dev"
require "instant_record/native/dev/command"

# The development engine as a phone meets it: its own process, over HTTP, in
# a small Rails app whose server database is named and must not be touched.
class NativeDevEngineTest < ActiveSupport::TestCase
  SCHEMA = <<~RUBY
    ActiveRecord::Schema[8.0].define(version: 2026_11_28_000001) do
      enable_extension "pg_catalog.plpgsql"
      create_table "notes", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
        t.string "title", null: false
        t.jsonb "extra", default: {}
        t.text "tags", default: [], array: true
        t.string "owner_id"
        t.integer "server_version", default: 0, null: false
        t.string "sync_state", default: "synced", null: false
        t.datetime "created_at", null: false
        t.datetime "updated_at", null: false
        t.index ["tags"], name: "index_notes_on_tags", using: :gin
        t.index ["title"], name: "index_notes_on_title", where: "((title)::text <> ''::text)"
      end
      create_table "owners", id: :string, force: :cascade do |t|
        t.string "name"
      end
      create_table "instant_record_outbox", id: :string, force: :cascade do |t|
        t.string "record_type", null: false
        t.string "record_id", null: false
        t.string "operation", null: false
        t.text "changes_payload"
        t.integer "base_version", default: 0, null: false
        t.datetime "release_at"
        t.text "rollback_payload"
        t.timestamps
      end
      create_table "instant_record_sync_metadata", id: false, force: :cascade do |t|
        t.string "key", null: false, primary_key: true
        t.text "value"
        t.timestamps
      end
      create_table "instant_record_sync_notices", id: :string, force: :cascade do |t|
        t.string "mutation_id"
        t.string "kind", null: false
        t.string "record_type", null: false
        t.string "record_id", null: false
        t.string "operation", null: false
        t.string "reason", default: "", null: false
        t.text "attempted_changes"
        t.text "server_attributes"
        t.integer "server_version", default: 0, null: false
        t.datetime "dismissed_at"
        t.timestamps
      end
      add_foreign_key "notes", "owners"
    end
  RUBY

  FILES = {
    "config/application.rb" => <<~RUBY,
      require "rails"
      require "active_record/railtie"
      require "action_controller/railtie"
      require "active_job/railtie"
      require "instant_record"
      module Small
        class Application < Rails::Application
          config.load_defaults 8.0
          config.root = File.expand_path("..", __dir__)
          config.eager_load = false
          config.enable_reloading = true
          config.secret_key_base = "x" * 64
          config.hosts = ["only.example"]
          config.active_job.queue_adapter = :inline
          config.cache_store = :file_store, File.expand_path("../shared_cache", __dir__)
          config.action_controller.perform_caching = true
        end
      end
    RUBY
    "config/database.yml" => "development:\n  primary:\n    adapter: sqlite3\n    database: <%= ENV.fetch('SERVER_DATABASE') %>\n  other:\n    adapter: sqlite3\n    database: <%= ENV.fetch('SERVER_DATABASE') %>\n",
    "config/routes.rb" => <<~RUBY,
      Rails.application.routes.draw do
        local_first { resources :notes, only: [:index, :create] }
        get "secret", to: "notes#index"
      end
    RUBY
    "db/schema.rb" => SCHEMA,
    "app/models/application_record.rb" => "class ApplicationRecord < ActiveRecord::Base\n  primary_abstract_class\n  connects_to database: { writing: :primary, reading: :other }\nend\n",
    "app/models/note.rb" => "class Note < ApplicationRecord\n  include InstantRecord::Syncable\n  validates :title, presence: true\nend\n",
    "app/models/elsewhere.rb" => "class Elsewhere < ActiveRecord::Base\n  self.abstract_class = true\n  connects_to database: { writing: :other }\nend\nclass Elsewhere::Row < Elsewhere\n  self.table_name = 'server_rows'\nend\n",
    "app/models/warehouse.rb" => "class Warehouse < ActiveRecord::Base\n  establish_connection 'postgresql://127.0.0.1:9/none'\nend\n",
    "app/models/nowhere.rb" => "class Nowhere < ActiveRecord::Base\n  self.abstract_class = true\n  self.connection_specification_name = name\n  connection_handler.establish_connection(:nowhere, owner_name: self)\nend\n",
    "config/initializers/escape.rb" => <<~RUBY,
      module Escape
        def self.run
          MarkJob.perform_later
          ActiveJob.perform_all_later(MarkJob.new)
          Rails.cache.write("x", 1)
          ActionController::Base.cache_store.write("y", 1)
        end
      end
    RUBY
    "app/jobs/mark_job.rb" => "class MarkJob < ActiveJob::Base\n  def perform = File.write(Rails.root.join('job_ran'), '1')\nend\n",
    "app/controllers/application_controller.rb" => "class ApplicationController < ActionController::Base\n  protect_from_forgery with: :exception\nend\n",
    "app/controllers/notes_controller.rb" => <<~RUBY,
      class NotesController < ApplicationController
        def index = @notes = Note.order(:title)
        def create
          Note.create!(title: params[:title])
          redirect_to notes_path, flash: { notice: "kept" }
        end
      end
    RUBY
    "app/views/notes/index.html.erb" => "<p><%= flash[:notice] %></p><% @notes.each do |note| %><i><%= note.title %></i><% end %>",
    "app/screens/reading_screen.rb" => <<~RUBY,
      class ReadingScreen < InstantRecord::Native::Screen
        def body = text(ActiveRecord::Base.connected_to(role: :reading) { Note.count }.to_s)
      end
    RUBY
    "app/screens/list_screen.rb" => <<~RUBY
      class ListScreen < InstantRecord::Native::Screen
        def body
          navigation title: "Notes" do
            Note.order(:title).each { |note| text note.title, style: note.sync_state }
          end
        end

        def perform(action, args, values)
          case action
          when "add" then Note.create!(title: values.fetch("title", ""))
          when "rename" then Note.find(args["id"]).update!(title: values["title"])
          when "elsewhere" then Elsewhere::Row.create!(name: "x")
          when "warehouse" then Warehouse.connection.execute("SELECT * FROM notes")
          when "nowhere" then Nowhere.connection.execute("SELECT * FROM notes")
          when "file" then Note.create!(title: File.basename(values["of"].constantize.connection_db_config.database))
          when "jobs" then Escape.run
          when "held" then InstantRecord.hold_for(600) { Note.create!(title: "held") }
          end
        end
      end
    RUBY
  }.freeze

  # A phone that goes away is waited for a fifth of the engine's patience when
  # it asks for this address, and the next phone's call has a fifth of the
  # minute a call has to be answered in.
  GONE = "http://gone.test/ir"
  SOONER = 5
  IMPATIENT = <<~RUBY
    InstantRecord::Native::Dev::Server.prepend(Module.new do
      def ask(call, request)
        patience = @patience
        @patience = patience / #{SOONER}.0 if request.include?("#{GONE}")
        super
      ensure
        @patience = patience
      end
    end)
  RUBY

  class << self
    attr_accessor :app

    def shared
      self.app ||= Small.new.tap { |small| Minitest.after_run { small.stop } }
    end
  end

  # The app, its engine and a door into it.
  class Small
    attr_reader :root, :server

    def initialize
      @root = File.realpath(Dir.mktmpdir("instant-record-dev"))
      FILES.each do |path, text|
        FileUtils.mkdir_p(File.dirname(File.join(@root, path)))
        File.write(File.join(@root, path), text)
      end
      @server = File.join(@root, "server.sqlite3")
      db = SQLite3::Database.new(@server)
      db.execute("CREATE TABLE notes (id TEXT, title TEXT)")
      db.execute("CREATE TABLE server_rows (id INTEGER PRIMARY KEY, name TEXT)")
      db.execute("INSERT INTO notes VALUES ('1', 'the server''s own')")
      db.close
      @before = File.binread(@server)
      env = { "RAILS_ENV" => "development", "SERVER_DATABASE" => @server, "DATABASE_URL" => "sqlite3:#{@server}" }
      lib = File.expand_path("../lib", __dir__)
      @log = File.join(@root, "engine.log")
      engine = InstantRecord::Native::Dev::Command::ENGINE.sub(/(?=InstantRecord::Native::Dev::Boot\.run)/) { IMPATIENT }
      @pid = spawn(env, RbConfig.ruby, "-I#{lib}", "-e", engine, chdir: @root, out: @log, err: [:child, :out], in: File::NULL)
      600.times do
        break if (@state = InstantRecord::Native::Dev.running(@root))
        raise "The engine did not start:\n#{File.read(@log)}" if Process.wait(@pid, Process::WNOHANG)

        sleep 0.1
      end
    end

    def untouched? = File.binread(@server) == @before
    def url = URI(@state.fetch("url"))
    def key = @state.fetch("key")
    def log = File.read(@log)

    def stop
      Process.kill("TERM", @pid)
      Process.wait(@pid)
      FileUtils.rm_rf(@root)
    rescue SystemCallError
      nil
    end

    def headers = { "Content-Type" => "application/json", "X-Instant-Record-Development" => "1", "X-Instant-Record-Key" => key }

    def post(path, body, headers = self.headers)
      Net::HTTP.start(url.host, url.port) { |http| http.post(path, body.is_a?(String) ? body : JSON.generate(body), headers) }
    end
  end

  setup do
    @app = self.class.shared
    @phone = "p#{SecureRandom.hex(4)}"
    @name = "sim-#{SecureRandom.hex(8)}"
    assert call("boot", @name)["ok"]
  end

  def call(entry, input = "", phone: @phone)
    said = JSON.parse(@app.post("/call", { session: phone, entry: entry, input: input }).body)
    while said["wants"]
      answer = yield said["wants"]
      said = JSON.parse(@app.post("/answer", { call: said["call"], number: said["number"], answer: answer }).body)
    end
    said
  end

  def act(action, args: {}, values: {}) = call("action", JSON.generate(screen: "list", params: {}, action: action, args: args, values: values))
  def texts(phone: @phone) = JSON.parse(call("render", '{"screen":"list"}', phone: phone).fetch("out"))["children"][0]["children"].map { |node| node["text"] }
  def position = call("cursor")["out"].scan(/(\w+)=(\S*)/).to_h
  def bootstrap(records = []) = "200\n#{JSON.generate(records: records, cursor: 7, identity: "me")}"
  def note(id, title) = { type: "Note", id: id, version: 1, attributes: { id: id, title: title, server_version: 1, created_at: "2026-11-28T00:00:00.000000Z", updated_at: "2026-11-28T00:00:00.000000Z" } }

  def ready(records = [note("n1", "Tea")])
    call("sync", "http://server.test/ir") { bootstrap(records) }
  end

  def until_true(seconds = 10)
    (seconds * 20).times do
      return true if yield

      sleep 0.05
    end
    flunk "It did not happen within #{seconds} seconds:\n#{@app.log.lines.last(10).join}"
  end

  test "a new replica bootstraps, draws, and says what changed" do
    assert_equal "needed", position["bootstrap"]
    asked = []
    said = call("sync", "http://server.test/ir") { |request| asked << request and bootstrap([note("n1", "Tea")]) }

    assert_equal ["GET http://server.test/ir/bootstrap\n"], asked
    assert_match(/\Achanged pending=0 cursor=7/, said["out"])
    assert_equal "records_changed", said["notice"]
    assert_equal ["Tea"], texts
    assert_equal({ "cursor" => "7", "pending" => "0", "bootstrap" => "ready", "identity" => "me" }, position.slice("cursor", "pending", "bootstrap", "identity"))
  end

  test "a write is drawn at once, waits while there is no network, and goes out" do
    ready
    said = act("add", values: { title: "Milk" })
    assert_includes said["notice"], '"op":"create"'
    assert_equal %w[Milk Tea], texts

    call("sync_plan")
    call("sync", "http://server.test/ir") { "0\n" }
    assert_equal "1", position["pending"]

    plan = JSON.parse(call("sync_plan")["out"])
    id = JSON.parse(plan["push"])["mutations"][0]["id"]
    call("sync", "http://server.test/ir") do |request|
      request.start_with?("POST") ? "200\n#{JSON.generate(results: [{ mutation_id: id, status: "applied", version: 1 }])}" : "200\n"
    end
    assert_equal "0", position["pending"]
    assert_equal %w[Milk Tea], texts
  end

  test "the plan after a reset starts over in the same file, and after that start says so no more" do
    plan = -> { JSON.parse(call("sync_plan")["out"]).values_at("bootstrap", "reset") }
    assert_equal [true, false], plan.call
    ready
    assert_equal [false, false], plan.call

    said = call("stream", "event: reset\ndata: #{JSON.generate(operation: "reset", types: ["Note"])}\n\n")
    assert said["out"].end_with?(" bootstrap=needed"), "AppHost.feed reads the end of it"
    assert_equal [true, true], plan.call

    ready
    assert_equal [false, false], plan.call
  end

  test "a write the server refuses is undone, and a notice says why and can be answered" do
    ready
    act("rename", args: { id: "n1" }, values: { title: "Coffee" })
    assert_equal ["Coffee"], texts
    id = JSON.parse(JSON.parse(call("sync_plan")["out"])["push"])["mutations"][0]["id"]
    said = call("sync", "http://server.test/ir") do |request|
      request.start_with?("POST") ? "200\n#{JSON.generate(results: [{ mutation_id: id, status: "rejected", reason: "Not yours", server_attributes: note("n1", "Tea")[:attributes], version: 1 }])}" : "200\n"
    end

    assert_equal ["Tea"], texts
    assert_includes said["notice"], "sync_notice:"
    list = JSON.parse(call("notices", '{"action":"list"}')["out"])["notices"]
    assert_equal ["Not yours"], list.map { |one| one["reason"] }
    assert_equal "1", position["notices"]
    call("notices", JSON.generate(action: "dismiss", id: list[0]["id"]))
    assert_equal "0", position["notices"]
  end

  test "a stream's event is applied, also in two pieces, and two phones are kept apart" do
    ready
    other = "p#{SecureRandom.hex(4)}"
    call("boot", "sim-#{SecureRandom.hex(8)}", phone: other)
    event = "id: 8\ndata: #{JSON.generate(operation: "create", **note("n2", "Salt"))}\n\n"
    call("stream", event[0, 20])
    call("stream", "id: 1\n", phone: other)
    call("stream", event[20..])

    assert_equal %w[Salt Tea], texts
    assert_equal [], texts(phone: other)
  end

  test "another database is another, and one that will not open leaves the first" do
    ready
    assert call("open", "sim-#{SecureRandom.hex(8)}")["ok"]
    assert_equal [], texts
    assert call("open", @name)["ok"]
    assert_equal ["Tea"], texts

    said = call("open", "../../etc/passwd")
    assert_not said["ok"]
    assert_equal ["Tea"], texts
  end

  test "a database that will not open leaves the phone its own, and half an event" do
    ready
    other = "p#{SecureRandom.hex(4)}"
    assert call("boot", "sim-#{SecureRandom.hex(8)}", phone: other)["ok"]
    event = "id: 8\ndata: #{JSON.generate(operation: "create", **note("n2", "Salt"))}\n\n"
    call("stream", event[0, 20])
    call("cursor", phone: other)

    failures = ["no/name", not_a_database, unsettled].map { |name| call("open", name) }
    assert_equal [[false, "", ""]], failures.map { |said| said.values_at("ok", "reads", "out") }.uniq
    assert_equal 'ArgumentError: Not a replica\'s name: "no/name"', failures[0]["error"].lines.first.strip
    assert_match(/\ASQLite3::NotADatabaseException: file is not a database/, failures[1]["error"])
    assert_match(/not now/, failures[2]["error"])

    call("stream", event[20..])
    assert_equal %w[Salt Tea], texts
    assert_equal [], texts(phone: other)
    assert_equal %w[Salt Tea], texts
  end

  test "open saves the other phone's memory before it clears the client" do
    ready
    other = "p#{SecureRandom.hex(4)}"
    assert call("boot", "sim-#{SecureRandom.hex(8)}", phone: other)["ok"]
    event = "id: 8\ndata: #{JSON.generate(operation: "create", **note("n2", "Salt"))}\n\n"
    call("stream", event[0, 20])
    assert call("open", "sim-#{SecureRandom.hex(8)}", phone: other)["ok"]
    call("stream", event[20..])
    assert_equal %w[Salt Tea], texts
  end

  test "a database that is opened begins with no half event" do
    ready
    event = "id: 8\ndata: #{JSON.generate(operation: "create", **note("n2", "Salt"))}\n\n"
    call("stream", event[0, 20])
    assert call("open", @name)["ok"]
    call("stream", event[20..])
    assert_equal ["Tea"], texts
  end

  test "a phone whose boot fails is not known, and can boot again" do
    ready
    [not_a_database, unsettled, "no/name"].each do |name|
      said = call("boot", name)
      assert_equal [false, ""], said.values_at("ok", "reads")
      assert_equal "unknown", call("render", '{"screen":"list"}')["reads"]
      assert call("boot", @name)["ok"]
      assert_equal ["Tea"], texts
    end
  end

  # Its new session holds what the one before held, and is another.
  test "a phone that boots again after a boot that failed keeps its half event" do
    ready
    assert_not call("boot", not_a_database)["ok"]
    assert call("boot", @name)["ok"]
    event = "id: 8\ndata: #{JSON.generate(operation: "create", **note("n2", "Salt"))}\n\n"
    call("stream", event[0, 20])
    assert call("boot", "sim-#{SecureRandom.hex(8)}", phone: "p#{SecureRandom.hex(4)}")["ok"]
    call("stream", event[20..])
    assert_equal %w[Salt Tea], texts
  end

  test "what it does not know is said as the library says it" do
    assert_equal "ArgumentError: No screen named nowhere", call("render", '{"screen":"nowhere"}')["error"]
    assert_equal "ArgumentError: No screen named object", call("render", '{"screen":"object"}')["error"]
    assert_equal "ArgumentError: No entry named eval", call("eval", "1")["error"]
    assert_equal "unknown", call("render", '{"screen":"list"}', phone: "stranger")["reads"]
  end

  test "pages drawn on the device are the app's own, its local ones alone" do
    assert_equal "GET /notes\nPOST /notes", call("routes")["out"].lines.map(&:strip).sort.join("\n")
    body = "title=From+a+page"
    said = call("request", "POST /notes HTTP/1.1\r\nHost: app\r\nOrigin: instant-record://app\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: #{body.size}\r\n\r\n#{body}")

    assert_match(/\A302\n/, said["out"])
    assert_includes said["notice"], "From a page"
    cookie = said["out"][/set-cookie: ([^;]+)/i, 1]
    page = call("request", "GET /notes HTTP/1.1\r\nHost: app\r\nCookie: extra=1\r\nCookie: #{cookie}\r\n\r\n")["out"]
    assert_includes page, "<p>kept</p><i>From a page</i>"
    assert_includes page, "X-Instant-Record-Reads:"
    assert_match(/\A404\n/, call("request", "GET /secret HTTP/1.1\r\nHost: app\r\n\r\n")["out"])
    assert_match(/\A400\n/, call("request", "GET /notes HTTP/1.1\r\nHost: app\r\nContent-Length: 2\r\nContent-Length: 2\r\n\r\n")["out"])
    assert_match(/\A400\n/, call("request", "GET /notes?q=a\0b HTTP/1.1\r\nHost: app\r\n\r\n")["out"])
  end

  test "the server's database is neither read nor written, by whatever road" do
    ready
    assert_not act("elsewhere")["ok"]
    assert_includes act("warehouse")["error"], "no such table"
    assert_includes act("nowhere")["error"], "no such table"
    %w[Warehouse Nowhere].each { |model| assert act("file", values: { of: model })["ok"] }
    assert_equal %w[Tea elsewhere.sqlite3 elsewhere.sqlite3], texts
    assert_includes call("render", '{"screen":"reading"}')["out"], '"text":"3"', "the reading role is the replica too"

    assert @app.untouched?
  end

  test "a page in a browser, a stranger and a tunnel are refused, and nothing runs" do
    good = @app.headers
    body = JSON.generate(session: @phone, entry: "action", input: JSON.generate(screen: "list", action: "add", values: { title: "Evil" }))
    [
      good.except("X-Instant-Record-Key"), good.merge("X-Instant-Record-Key" => "0" * 64), good.except("X-Instant-Record-Development"),
      good.merge("Origin" => "http://127.0.0.1:#{@app.url.port}"), good.merge("Sec-Fetch-Site" => "same-origin"), good.merge("Cookie" => "a=b"),
      good.merge("Referer" => "http://evil.test/"), good.merge("Host" => "evil.test:#{@app.url.port}"), good.merge("X-Forwarded-For" => "203.0.113.7"), good.merge("Forwarded" => "for=1")
    ].each { |headers| assert_equal "403", @app.post("/call", body, headers).code, headers.inspect }
    assert_equal "415", @app.post("/call", body, good.merge("Content-Type" => "text/plain")).code

    Net::HTTP.start(@app.url.host, @app.url.port) do |http|
      assert_equal "403", http.get("/events").code
      reply = http.send_request("OPTIONS", "/call", nil, { "Origin" => "http://evil.test", "Access-Control-Request-Method" => "POST" })
      assert_equal "403", reply.code
      assert_nil reply["access-control-allow-origin"]
    end
    assert_equal [], texts
  end

  test "the key is in a file only its owner can read" do
    file = InstantRecord::Native::Dev.key_file(@app.root)
    assert_equal 0o600, File.stat(file).mode & 0o777
    assert_equal 0o700, File.stat(File.dirname(file)).mode & 0o777
    File.chmod(0o644, file)
    assert_nil InstantRecord::Native::Dev.running(@app.root)
  ensure
    File.chmod(0o600, file)
  end

  test "a phone that goes away in the middle of a call does not stop the others" do
    socket = TCPSocket.new(@app.url.host, @app.url.port)
    body = JSON.generate(session: @phone, entry: "sync", input: GONE)
    socket.write("POST /call HTTP/1.1\r\nHost: 127.0.0.1\r\n#{@app.headers.map { |name, value| "#{name}: #{value}\r\n" }.join}Content-Length: #{body.bytesize}\r\n\r\n#{body}")
    assert_includes socket.readpartial(4096), "200 OK"
    socket.close

    # It is waited for, and then is one with no network.
    Timeout.timeout(60.0 / SOONER) { assert_equal [], texts }
  end

  test "a save is drawn within a second, and a mistake is said until the next good one" do
    ready
    act("add", values: { title: "Queued" })
    news = listen
    file = File.join(@app.root, "app/screens/list_screen.rb")
    good = File.read(file)

    started = Time.now
    File.write(file, good.sub('text note.title', 'text note.title.upcase'))
    assert_equal "redraw", news.pop(timeout: 10)["type"]
    assert_operator Time.now - started, :<, 5, "a busy machine is slower than the second it is meant to take, and this is slower still"
    assert_equal %w[QUEUED TEA], texts

    File.write(file, good.sub("def body", "def body("))
    news.pop(timeout: 10)
    assert_match(/\ASyntaxError: .*\napp\/screens\/list_screen.rb:\d+\z/m, call("render", '{"screen":"list"}')["error"])
    assert_equal "1", position["pending"], "sync goes on with what was there"

    view = File.join(@app.root, "app/views/notes/index.html.erb")
    File.write(view, FILES["app/views/notes/index.html.erb"] + " ")
    news.pop(timeout: 10)
    assert_match(/\ASyntaxError/, call("render", '{"screen":"list"}')["error"], "another file's save is not this one's")
    assert_equal "1", position["pending"]

    File.write(file, good.sub("def body", "nonsense\ndef body"))
    news.pop(timeout: 10)
    assert_match(/\ANameError: .*nonsense.*\napp\/screens\/list_screen.rb:2\z/m, call("render", '{"screen":"list"}')["error"])

    File.write(file, good.sub("def body\n", "def body\nraise 'while drawing'\n"))
    news.pop(timeout: 10)
    assert_equal "RuntimeError: while drawing\napp/screens/list_screen.rb:3", call("render", '{"screen":"list"}')["error"]

    File.write(file, good)
    news.pop(timeout: 10)
    assert_equal %w[Queued Tea], texts
  ensure
    File.write(file, good) if good
    nil while news&.pop(timeout: 1.5)
    until_true { call("render", '{"screen":"list"}')["ok"] }
  end

  test "the terminal says how long a save took to reload, and to be on the screen" do
    ready
    news = listen
    path = "app/screens/timed_screen.rb"
    numbers = ["", " # Again."].map do |more|
      File.write(File.join(@app.root, path), "class TimedScreen < InstantRecord::Native::Screen#{more}\nend\n")
      news.pop(timeout: 10).fetch("number")
    end
    assert_equal numbers[0] + 1, numbers[1]
    assert_equal 2, @app.log.scan(/^\[native\] #{path}: reloaded in \d+ ms$/).size

    assert_equal "200", @app.post("/drawn", { redraw: numbers[1] + 1 }).code
    assert_not_includes @app.log, "#{path}: on the screen"
    numbers.each { |number| assert_equal "200", @app.post("/drawn", { redraw: number }).code }
    assert_equal 2, @app.log.scan(/^\[native\] #{path}: on the screen \d+ ms after the save$/).size
  ensure
    FileUtils.rm_f(File.join(@app.root, path)) if path
    nil while news&.pop(timeout: 1.5)
  end

  test "a schema that changes keeps the rows, what is queued and what is held" do
    ready
    act("add", values: { title: "Queued" })
    act("held")
    news = listen
    file = File.join(@app.root, "db/schema.rb")
    changed = SCHEMA.sub("2026_11_28_000001", "2026_11_28_000002").sub(%q(t.string "owner_id"), %(t.string "owner_id"\n    t.string "colour", default: "red"\n    t.integer "size", null: false))
    File.write(file, changed.sub("add_foreign_key", %{create_table "odd", force: :cascade do |t|\n    t.virtual "x", type: :string, as: "no_such(1", stored: true\n  end\n  create_view "v", sql_definition: "x"\n  add_foreign_key}))
    news.pop(timeout: 10)

    assert_equal %w[Queued Tea held], texts
    assert_equal %w[1 1 needed], position.values_at("pending", "held", "bootstrap"), "a column nothing fills is the server's to fill"
    assert_includes @app.log, "It is left out."
    db = SQLite3::Database.new(File.join(InstantRecord::Native::Dev.replicas(@app.root), "#{@name}.sqlite3"))
    assert_equal "red", db.get_first_value("SELECT colour FROM notes LIMIT 1")
    assert_equal "00000020261128000002", db.get_first_value("SELECT value FROM instant_record_sync_metadata WHERE key = 'schema_version'")
    assert_not_nil db.get_first_value("SELECT release_at FROM instant_record_outbox WHERE release_at IS NOT NULL")
  ensure
    db&.close
    File.write(file, SCHEMA) if file
    news&.pop(timeout: 10)
  end

  test "a schema that is saved keeps half an event" do
    ready
    news = listen
    event = "id: 8\ndata: #{JSON.generate(operation: "create", **note("n2", "Salt"))}\n\n"
    file = File.join(@app.root, "db/schema.rb")
    call("stream", event[0, 20])
    File.write(file, "#{SCHEMA}\n")
    assert_equal "redraw", news.pop(timeout: 10)["type"]
    call("stream", event[20..])
    assert_equal %w[Salt Tea], texts
  ensure
    File.write(file, SCHEMA) if file
    nil while news&.pop(timeout: 1.5)
  end

  # Its end would write the cursor, and no bootstrap would fill the column.
  test "a schema with a column to fetch drops half an event, also another phone's" do
    ready
    [nil, "p#{SecureRandom.hex(4)}"].each do |other|
      assert call("boot", "sim-#{SecureRandom.hex(8)}", phone: other)["ok"] if other
      news = listen
      event = "id: 8\ndata: #{JSON.generate(operation: "create", **note("n2", "Salt"))}\n\n"
      file = File.join(@app.root, "db/schema.rb")
      call("stream", event[0, 20])
      call("cursor", phone: other) if other
      File.write(file, SCHEMA.sub(%q(t.string "owner_id"), %(t.string "owner_id"\n    t.string "headline")))
      assert_equal "redraw", news.pop(timeout: 10)["type"]
      call("stream", event[20..])
      assert_equal %w[needed Tea], [position["bootstrap"], *texts]
    ensure
      File.write(file, SCHEMA) if file
      nil while news&.pop(timeout: 1.5)
      ready
    end
  end

  test "jobs and caches stay in it, also in bulk and where a framework keeps its own" do
    ready
    assert act("jobs")["ok"]
    refute File.exist?(File.join(@app.root, "job_ran"))
    refute Dir.exist?(File.join(@app.root, "shared_cache"))
  end

  test "an app with no schema here keeps its library, and one whose code does not load does not" do
    schema = File.join(@app.root, "db/schema.rb")
    File.rename(schema, "#{schema}.away")
    said = call("boot", "sim-#{SecureRandom.hex(8)}", phone: "other")
    assert_equal [false, "none"], said.values_at("ok", "reads")
    assert_equal [false, ""], call("open", "sim-#{SecureRandom.hex(8)}").values_at("ok", "reads")
  ensure
    File.rename("#{schema}.away", schema)
    sleep 1.5
    until_true { call("cursor")["ok"] }
  end

  test "a column that comes or comes back is fetched, and each file before is kept" do
    ready
    news = listen
    file = File.join(@app.root, "db/schema.rb")
    File.write(file, SCHEMA.sub(%q(t.string "owner_id"), %q(t.string "headline")).sub("2026_11_28_000001", "2026_11_28_000002").sub('add_foreign_key "notes", "owners"', ""))
    news.pop(timeout: 10)
    assert_equal "needed", position["bootstrap"]
    ready
    assert_equal "ready", position["bootstrap"]
    File.write(file, SCHEMA)
    news.pop(timeout: 10)
    assert_equal "needed", position["bootstrap"]
    assert_equal 2, Dir[File.join(InstantRecord::Native::Dev.replicas(@app.root), "#{@name}.sqlite3.before*")].size
  ensure
    File.write(file, SCHEMA) if file
    nil while news&.pop(timeout: 1.5)
  end

  test "a model that begins to sync asks for a bootstrap" do
    ready
    news = listen
    file = File.join(@app.root, "app/models/owner.rb")
    File.write(file, "class Owner < ApplicationRecord\n  include InstantRecord::Syncable\nend\n")
    # A local page names it, as an island's models are those its code reaches.
    page = File.join(@app.root, "app/controllers/notes_controller.rb")
    File.write(page, FILES["app/controllers/notes_controller.rb"].sub("def create\n", "def create\n    Owner.count\n"))
    until_true { position["bootstrap"] == "needed" }
    assert_equal ["Tea"], texts
  ensure
    File.write(page, FILES["app/controllers/notes_controller.rb"]) if page
    FileUtils.rm_f(file) if file
    # The saves above are each told. The next test begins when the last was.
    nil while news&.pop(timeout: 1.5)
    until_true { call("cursor")["ok"] }
  end

  test "the network is turned off and on from the terminal" do
    news = listen
    InstantRecord::Native::Dev::Command.switch(@app.root, offline: true)
    assert_equal({ "type" => "offline", "on" => true }, news.pop(timeout: 5))
    assert_equal({ "type" => "hello", "offline" => true }, listen(greeting: true))
    InstantRecord::Native::Dev::Command.switch(@app.root, offline: false)
    assert_equal({ "type" => "offline", "on" => false }, news.pop(timeout: 5))
  end

  private

  def replica(name) = File.join(InstantRecord::Native::Dev.replicas(@app.root), "#{name}.sqlite3")

  def not_a_database
    "sim-#{SecureRandom.hex(8)}".tap { |name| File.write(replica(name), "This is text. " * 100) }
  end

  # One that is connected to before it fails.
  def unsettled
    name = "sim-#{SecureRandom.hex(8)}"
    call("boot", name, phone: "p#{SecureRandom.hex(4)}")
    # A reload now is another database's.
    call("cursor")
    db = SQLite3::Database.new(replica(name))
    db.execute("DELETE FROM instant_record_sync_metadata WHERE key = 'compiled_models'")
    db.execute("CREATE TRIGGER settled BEFORE INSERT ON instant_record_sync_metadata BEGIN SELECT RAISE(ABORT, 'not now'); END")
    name
  ensure
    db&.close
  end

  # What is told over the kept connection, after the greeting.
  def listen(greeting: false)
    news = Queue.new
    socket = TCPSocket.new(@app.url.host, @app.url.port)
    socket.write("GET /events HTTP/1.1\r\nHost: localhost:#{@app.url.port}\r\n#{@app.headers.except("Content-Type").map { |name, value| "#{name}: #{value}\r\n" }.join}\r\n")
    Thread.new do
      while (line = socket.gets)
        news << JSON.parse(line.delete_prefix("data: ")) if line.start_with?("data: ")
      end
    rescue IOError, SystemCallError
      nil
    end
    hello = news.pop(timeout: 5)
    greeting ? hello : news
  end
end
