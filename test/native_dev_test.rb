require "test_helper"
require "stringio"
require "timeout"
require "tmpdir"
require "instant_record/native/dev/command"
require "instant_record/native/dev/parity"
require "instant_record/native/dev/replica"
require "instant_record/native/dev/runner"
require "instant_record/native/dev/runtime"
require "instant_record/native/dev/server"
require "instant_record/native/dev/watcher"

# The parts of the development engine, apart. NativeDevEngineTest runs it whole.
class NativeDevTest < ActiveSupport::TestCase
  Dev = InstantRecord::Native::Dev

  test "a request is taken from a program on this Mac, by a loopback name" do
    good = { "host" => "127.0.0.1:4000", "x-instant-record-development" => "1" }

    ["127.0.0.1", "localhost:3000", "[::1]:3000", "LOCALHOST"].each { |host| assert_nil Dev::Doors.refusal(good.merge("host" => host)), host }
    ["evil.test", "localhost.evil.test", "127.0.0.1.evil.test:3000", "localhost:3000@evil.test", "0.0.0.0", "192.168.1.4:3000", "", nil].each do |host|
      assert Dev::Doors.refusal(good.merge("host" => host)), host.inspect
    end
    assert_equal({ "host" => "a", "x-forwarded-for" => "b" }, Dev::Doors.headers("HTTP_HOST" => "a", "HTTP_X_FORWARDED_FOR" => "b", "PATH_INFO" => "/"))
  end

  test "a schema written by PostgreSQL is read for SQLite" do
    given = <<~RUBY
      enable_extension "plpgsql"
      create_enum "mood", ["sad"]
      create_table "things", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
        t.jsonb "data", default: {}, null: false
        t.string "tags", default: [], array: true
        t.enum "mood", default: "sad", enum_type: "mood"
        t.inet "address", comment: "where, it is"
        t.uuid "token", default: -> { "gen_random_uuid()" }, null: false
        t.datetime "at", default: -> { "CURRENT_TIMESTAMP" }, null: false
        t.decimal "price", precision: 10, scale: 2
        t.index "lower((name)::text)", name: "by_name"
        t.index ["data"], name: "by_data", using: :gin
        t.index ["token"], name: "by_token", unique: true, include: ["data"]
        t.check_constraint "price > 0"
      end
      add_foreign_key "things", "owners"
      add_foreign_key "things", "parts"
    RUBY

    assert_equal <<~RUBY, Dev::Replica.sqlite_schema(given, synced_tables: %w[things parts])
      create_table "things", id: :string do |t|
        t.json "data", default: {}, null: false
        t.json "tags", default: []
        t.string "mood", default: "sad"
        t.string "address"
        t.string "token", null: false
        t.datetime "at", default: -> { "CURRENT_TIMESTAMP" }, null: false
        t.decimal "price", precision: 10, scale: 2
        t.index "lower((name))", name: "by_name"
        t.index ["token"], name: "by_token", unique: true
      end
      add_foreign_key "things", "parts"
    RUBY
  end

  test "a replica's name is no path" do
    ["../x", "a/b", "", "a.b", "x" * 121, nil].each do |name|
      assert_raises(ArgumentError, name.inspect) { Dev::Replica.new(folder: "/tmp", name: name, schema: "", synced_tables: []) }
    end
  end

  test "fresh replica prepare removes stale companions on a zero-byte file and checkpoints building" do
    Dir.mktmpdir do |root|
      schema = File.join(root, "schema.rb")
      File.write(schema, replica_schema(version: "2026_12_01_000001"))
      replica = buildable_replica(folder: root, name: "sim", schema: schema, wal: true)

      File.write(replica.path, "")
      %w[-wal -shm -journal].each { |suffix| File.write("#{replica.path}#{suffix}", "stale") }

      assert replica.prepare
      %w[-wal -shm -journal].each { |suffix| refute File.exist?("#{replica.path}#{suffix}"), "expected #{suffix} removed" }

      db = SQLite3::Database.new(replica.path)
      assert_equal "00000020261201000001", db.get_first_value("SELECT value FROM instant_record_sync_metadata WHERE key = 'schema_version'")
      assert_not_nil db.get_first_value("SELECT value FROM instant_record_sync_metadata WHERE key = ?", [Dev::Replica::STAMP])
      assert_equal [], db.execute("SELECT title FROM notes").flatten
    ensure
      db&.close
    end
  end

  test "replica replace refuses busy wal_checkpoint and preserves the database and wal" do
    Dir.mktmpdir do |root|
      schema = File.join(root, "schema.rb")
      File.write(schema, replica_schema(version: "2026_12_01_000001"))
      replica = buildable_replica(folder: root, name: "sim", schema: schema)
      assert replica.prepare

      writer = SQLite3::Database.new(replica.path)
      writer.execute("PRAGMA journal_mode = WAL")
      writer.execute("INSERT INTO notes (id, title) VALUES ('n1', 'before-wal')")
      writer.execute("PRAGMA wal_checkpoint(TRUNCATE)")

      reader = SQLite3::Database.new(replica.path)
      reader.execute("BEGIN")
      reader.execute("SELECT * FROM notes")

      writer.execute("INSERT INTO notes (id, title) VALUES ('n2', 'uncheckpointed')")
      assert File.exist?("#{replica.path}-wal")
      assert_operator File.size("#{replica.path}-wal"), :>, 0

      File.write(schema, replica_schema(version: "2026_12_01_000002", extra_column: true))
      error = assert_raises(Dev::Replica::Unreadable) { replica.prepare }
      assert_match(/busy/i, error.message)
      assert File.exist?(replica.path)
      assert File.exist?("#{replica.path}-wal")
      assert_operator File.size("#{replica.path}-wal"), :>, 0

      reader.execute("ROLLBACK")
      reader.close
      reader = nil
      writer.close
      writer = nil

      check_db = SQLite3::Database.new(replica.path)
      assert_equal %w[before-wal uncheckpointed], check_db.execute("SELECT title FROM notes ORDER BY title").flatten
      check_db.close
      check_db = nil

      assert replica.prepare
      migrated = SQLite3::Database.new(replica.path)
      assert_equal %w[before-wal uncheckpointed], migrated.execute("SELECT title FROM notes ORDER BY title").flatten
    ensure
      reader&.close
      writer&.close
      check_db&.close
      migrated&.close
    end
  end

  test "replica replace restores before backup and raises Unreadable when final rename fails" do
    Dir.mktmpdir do |root|
      schema = File.join(root, "schema.rb")
      File.write(schema, replica_schema(version: "2026_12_01_000001"))
      replica = buildable_replica(folder: root, name: "sim", schema: schema)
      assert replica.prepare

      db = SQLite3::Database.new(replica.path)
      db.execute("INSERT INTO notes (id, title) VALUES ('n1', 'keep-me')")
      db.close
      db = nil

      File.write(schema, replica_schema(version: "2026_12_01_000002", extra_column: true))
      building = "#{replica.path}.building"
      with_singleton_override(File, :rename, ->(orig, from, to) {
        raise Errno::EACCES, "simulated rename failure" if from == building && to == replica.path

        orig.call(from, to)
      }) do
        error = assert_raises(Dev::Replica::Unreadable) { replica.prepare }
        assert_includes error.message, "simulated rename failure"
      end

      assert File.exist?(replica.path)
      refute File.exist?("#{replica.path}.before")
      refute File.exist?(building)

      restored = SQLite3::Database.new(replica.path)
      assert_equal %w[keep-me], restored.execute("SELECT title FROM notes ORDER BY title").flatten
    ensure
      db&.close
      restored&.close
    end
  end

  test "replica keep_before prunes backups in glob-metacharacter directories without same-microsecond collisions" do
    Dir.mktmpdir do |root|
      folder = File.join(root, "app[1]")
      FileUtils.mkdir_p(folder)
      schema = File.join(root, "schema.rb")
      File.write(schema, replica_schema(version: "2026_12_01_000001"))
      replica = Dev::Replica.new(folder: folder, name: "sim", schema: schema, synced_tables: [])

      unrelated = File.join(folder, "other.sqlite3.before-20260101000000000000")
      File.write(unrelated, "unrelated")

      frozen = Time.utc(2026, 12, 11, 10, 0, 0, 123456)
      with_singleton_override(Time, :now, ->(_orig) { frozen }) do
        7.times do |i|
          File.write("#{replica.path}.before", "backup-#{i + 1}")
          replica.send(:keep_before)
        end
      end

      prefix = "#{File.basename(replica.path)}.before-"
      kept = Dir.children(folder).select { |entry| entry.start_with?(prefix) }.sort
      assert_equal Dev::Replica::KEPT, kept.size
      assert_equal %w[backup-3 backup-4 backup-5 backup-6 backup-7], kept.map { |entry| File.read(File.join(folder, entry)) }
      assert File.exist?(unrelated)

      # Suffix crossing from 4 digits (-9999) to 5 digits (-10000) keeps -10000 and prunes -9995
      # (would fail under plain lexicographic sort, where "-10000" sorts before "-9995".."-9999").
      kept.each { |entry| File.delete(File.join(folder, entry)) }
      stem = "#{prefix}#{frozen.strftime("%Y%m%d%H%M%S%6N")}"
      (9995..9999).each { |n| File.write(File.join(folder, format("%s-%04d", stem, n)), "backup-#{n}") }
      with_singleton_override(Time, :now, ->(_orig) { frozen }) do
        File.write("#{replica.path}.before", "backup-10000")
        replica.send(:keep_before)
      end
      after_cross = Dir.children(folder).select { |entry| entry.start_with?(prefix) }
      assert_equal Dev::Replica::KEPT, after_cross.size
      refute File.exist?(File.join(folder, "#{stem}-9995"))
      assert File.exist?(File.join(folder, "#{stem}-10000"))
      assert_equal "backup-10000", File.read(File.join(folder, "#{stem}-10000"))
    end
  end

  test "watcher check before start initializes cleanly and detects later changes" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "app/models"))
      file = File.join(root, "app/models/a.rb")
      File.write(file, "1")
      said = nil
      watcher = Dev::Watcher.new(root) { |paths| said = paths }

      watcher.check
      assert_nil said

      File.write(file, "22")
      watcher.check
      assert_equal [file], said
    end
  end

  test "watcher start and stop are idempotent and stop shuts down cooperatively without interrupting an in-flight callback" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "app/models"))
      file = File.join(root, "app/models/a.rb")
      File.write(file, "1")

      # Idempotent stop before start, idempotent start, and prompt wake from a long sleep.
      idle = Dev::Watcher.new(root, every: 10) { |_paths| nil }
      idle.stop
      t1 = idle.start
      t2 = idle.start
      assert_same t1, t2

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      idle.stop
      idle.stop
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 1.0
      refute t1.alive?

      # Cooperative shutdown waits for an in-flight callback to finish cleanly, and a concurrent
      # start during shutdown waits for the stopping thread and spawns a live replacement.
      entered = Queue.new
      release = Queue.new
      completed = Queue.new
      restarted_seen = Queue.new
      callbacks = 0
      watcher = Dev::Watcher.new(root, every: 0.01) do |paths|
        callbacks += 1
        if callbacks == 1
          entered << true
          release.pop
          completed << true
        else
          restarted_seen << paths
        end
      end
      thread = watcher.start
      File.write(file, "22")
      assert entered.pop(timeout: 2)

      stopper = Thread.new { watcher.stop }
      Timeout.timeout(2) { Thread.pass until watcher.instance_variable_get(:@stopped) && stopper.status == "sleep" }
      restarter = Thread.new { watcher.start }
      Timeout.timeout(2) { Thread.pass until restarter.status == "sleep" }
      release << true

      Timeout.timeout(2) { stopper.join }
      replacement = Timeout.timeout(2) { restarter.value }
      assert_equal true, completed.pop(true)
      refute thread.alive?
      assert replacement.alive?
      refute_same thread, replacement

      File.write(file, "333")
      assert_equal [file], restarted_seen.pop(timeout: 2)
      Timeout.timeout(2) { watcher.stop }
      refute replacement.alive?
      watcher.stop

      # Self-stop from inside the callback does not deadlock and exits cleanly.
      self_stopped = Queue.new
      self_watcher = nil
      self_watcher = Dev::Watcher.new(root, every: 0.01) do |_paths|
        self_watcher.stop
        self_stopped << true
      end
      self_thread = self_watcher.start
      File.write(file, "4444")
      assert self_stopped.pop(timeout: 2)
      Timeout.timeout(2) { self_thread.join }
      refute self_thread.alive?
    ensure
      release&.close
      idle&.stop
      watcher&.stop
      self_watcher&.stop
    end
  end

  test "runtime cleans up current session on failed boot after resume and preserves primary open error on broken rollback" do
    saved_client_ivars = InstantRecord::Client.instance_variables.to_h { |name| [name, InstantRecord::Client.instance_variable_get(name)] }
    Dir.mktmpdir do |root|
      runtime = Dev::Runtime.new(root: root, folder: root, models: -> { [] }, routes: -> { [] })
      behaviors = {}
      runtime.define_singleton_method(:prepared) do |name|
        action = behaviors[:prepared]&.call(name)
        raise action if action.is_a?(Exception)

        File.join(root, "#{name}.sqlite3")
      end
      runtime.define_singleton_method(:connect) do |path|
        action = behaviors[:connect]&.call(path)
        raise action if action.is_a?(Exception)

        @connected = path
      end

      # Boot phone A and give it in-memory client state.
      assert runtime.call("phone-a", "boot", "a").ok
      session_a = runtime.instance_variable_get(:@sessions).fetch("phone-a")
      InstantRecord::Client.instance_variable_set(:@test_half_event, "partial-a")

      # Phone C fails boot before resume: phone A stays current and keeps its live state.
      behaviors[:prepared] = ->(name) { ArgumentError.new("bad name") if name == "bad-name" }
      refute runtime.call("phone-c", "boot", "bad-name").ok
      assert_nil runtime.instance_variable_get(:@sessions)["phone-c"]
      assert_same session_a, runtime.instance_variable_get(:@current)
      assert_equal "partial-a", InstantRecord::Client.instance_variable_get(:@test_half_event)
      behaviors.clear

      # Phone B passes prepared and resume, then fails in connect: deleted session is cleared from @current and forgotten.
      behaviors[:connect] = ->(path) do
        if path.end_with?("b.sqlite3")
          InstantRecord::Client.instance_variable_set(:@test_half_event, "dirty-b")
          RuntimeError.new("connect failed")
        end
      end
      failed_boot = runtime.call("phone-b", "boot", "b")
      refute failed_boot.ok
      assert_includes failed_boot.error, "connect failed"
      assert_nil runtime.instance_variable_get(:@sessions)["phone-b"]
      assert_nil runtime.instance_variable_get(:@current)
      refute InstantRecord::Client.instance_variable_defined?(:@test_half_event)
      assert_equal({ :@test_half_event => "partial-a" }, session_a.memory.slice(:@test_half_event))
      behaviors.clear

      # Failed open with a broken rollback still surfaces the primary open error and leaves @connected nil.
      behaviors[:connect] = ->(path) do
        if path.end_with?("second.sqlite3")
          RuntimeError.new("primary open error")
        elsif path.end_with?("a.sqlite3")
          RuntimeError.new("secondary rollback error")
        end
      end
      failed_open = runtime.call("phone-a", "open", "second")
      refute failed_open.ok
      assert_includes failed_open.error, "primary open error"
      refute_includes failed_open.error, "secondary rollback error"
      assert_equal File.join(root, "a.sqlite3"), session_a.path
      assert_nil runtime.instance_variable_get(:@connected)
    end
  ensure
    (InstantRecord::Client.instance_variables - saved_client_ivars.keys).each do |name|
      InstantRecord::Client.remove_instance_variable(name)
    end
    saved_client_ivars.each { |name, value| InstantRecord::Client.instance_variable_set(name, value) }
  end

  test "the watcher says what was saved, added and removed, and nothing a bundler or an editor leaves" do
    Dir.mktmpdir do |root|
      %w[app/screens app/views/notes app/models app/widgets app/assets/builds].each { |folder| FileUtils.mkdir_p(File.join(root, folder)) }
      write = ->(path, text) { File.write(File.join(root, path), text) }
      write.("app/screens/a_screen.rb", "1")
      write.("app/models/b.rb", "1")
      said = nil
      watcher = Dev::Watcher.new(root) { |paths| said = paths.map { |path| path.delete_prefix("#{root}/") }.sort }
      watcher.instance_variable_set(:@seen, watcher.send(:look))

      watcher.check
      assert_nil said
      write.("app/screens/a_screen.rb", "22")
      write.("app/views/notes/index.html.erb", "1")
      write.("app/widgets/c.rb", "1")
      File.delete(File.join(root, "app/models/b.rb"))
      write.("app/assets/builds/x.css", "1")
      write.("app/screens/.a_screen.rb.swp", "1")
      write.("app/screens/4913", "1")
      watcher.check

      assert_equal %w[app/models/b.rb app/screens/a_screen.rb app/views/notes/index.html.erb app/widgets/c.rb], said
    end
  end

  test "what is added to a folder that is there, to a new one and where there was none is found by the next look" do
    Dir.mktmpdir do |root|
      said = nil
      watcher = Dev::Watcher.new(root) { |paths| said = paths.map { |path| path.delete_prefix("#{root}/") } }
      watcher.instance_variable_set(:@seen, watcher.send(:look))
      %w[app/models/a.rb app/models/b.rb app/models/in/here/c.rb config/routes.rb config/routes/api.rb config/locales/en.yml db/schema.rb].each do |path|
        FileUtils.mkdir_p(File.dirname(File.join(root, path)))
        File.write(File.join(root, path), "1")
        watcher.check
        assert_equal [path], said
        File.write(File.join(root, path), "22")
        said = nil
        watcher.check
        assert_equal [path], said
      end
    end
  end

  test "what is added on a file system whose times are coarse is found within a second" do
    Dir.mktmpdir do |root|
      folder = File.join(root, "app/models")
      FileUtils.mkdir_p(folder)
      then_ = File.mtime(folder)
      said = nil
      watcher = Dev::Watcher.new(root) { |paths| said = paths }
      watcher.instance_variable_set(:@seen, watcher.send(:look))
      File.write(File.join(folder, "a.rb"), "1")
      File.utime(then_, then_, folder)
      Dev::Watcher::LISTED.times { watcher.check }
      assert_equal [File.join(folder, "a.rb")], said
    end
  end

  test "a folder made while folders are listed is watched from then on" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "app"))
      said = nil
      made = 0
      # One, and then more than one listing waits for.
      [1, 5].each do |count|
        watcher = Dev::Watcher.new(root) { |paths| said = paths }
        wanted = made + count
        watcher.define_singleton_method(:changed_at) do |folder|
          FileUtils.mkdir_p(File.join(root, "app/late#{made += 1}/in")) if folder == "app" && made < wanted
          super(folder)
        end
        watcher.instance_variable_set(:@seen, watcher.send(:look))
        watcher.send(:look) until made == wanted
        watcher.send(:look)
        file = File.join(root, "app/late#{made}/in/a.rb")
        File.write(file, "1")
        said = nil
        watcher.check
        assert_equal [file], said
      end
    end
  end

  test "a job that fails is not the next one's failure" do
    runner = Dev::Runner.new
    assert_raises(RuntimeError) { runner.wait { raise "no" } }
    capture_io { runner.run { raise "no" }; assert_equal 3, runner.wait { 3 } }
  ensure
    runner&.stop
  end

  test "a job that does not end is stopped by a save, and the next one is not" do
    runner = Dev::Runner.new(patience: 0.1)
    stuck = Thread.new { runner.wait { loop { sleep 0.01 } } }
    stuck.report_on_exception = false
    sleep 0.3
    runner.interrupt
    assert_raises(Dev::Runner::Stuck) { stuck.value }
    runner.interrupt
    assert_equal 3, runner.wait { 3 }
  ensure
    runner&.stop
  end

  test "a phone that does not answer for the network is one with none" do
    heard = Queue.new
    server = Dev::Server.new(patience: 0.05, call: ->(_input, network, &answer) { Thread.new { heard << network.call("GET x"); answer.call({ "ok" => true }) } })
    server.start
    uri = URI(server.url)
    reply = Net::HTTP.start(uri.host, uri.port) { |http| http.post("/call", "{}", { "Content-Type" => "application/json", Dev::HEADER => "1", Dev::KEY_HEADER => server.key }) }

    assert_equal "GET x", JSON.parse(reply.body)["wants"]
    assert_equal "0\n", heard.pop(timeout: 5)
  ensure
    server&.stop
  end

  test "malformed headers and invalid or duplicate content-length are rejected with 400 and closed" do
    called = 0
    server = Dev::Server.new(call: ->(_input, _network, &answer) { called += 1; answer.call("ok" => true) })
    server.start
    uri = URI(server.url)
    auth = "Host: 127.0.0.1:#{uri.port}\r\n#{Dev::HEADER}: 1\r\n#{Dev::KEY_HEADER}: #{server.key}\r\nContent-Type: application/json\r\n"

    bad_requests = [
      "POST /call HTTP/1.1\r\n#{auth}Content-Length: abc\r\n\r\n{}",
      "POST /call HTTP/1.1\r\n#{auth}Content-Length: -5\r\n\r\n",
      "POST /call HTTP/1.1\r\n#{auth}Content-Length: 10abc\r\n\r\n",
      "POST /call HTTP/1.1\r\n#{auth}Content-Length: 10, 10\r\n\r\n",
      "POST /call HTTP/1.1\r\n#{auth}Content-Length: \r\n\r\n",
      "POST /call HTTP/1.1\r\n#{auth}Content-Length: 2\r\nContent-Length: 2\r\n\r\n{}",
      "POST /call HTTP/1.1\r\n#{auth}Content-Length: 2\r\nContent-Length: 4\r\n\r\n{}",
      "POST /call HTTP/1.1\r\n#{auth}BrokenHeaderWithoutColon\r\nContent-Length: 2\r\n\r\n{}",
      "POST /call HTTP/1.1\r\n#{auth}: empty-name\r\nContent-Length: 2\r\n\r\n{}",
      "POST /call HTTP/1.1\r\n#{auth}Content-Length : 2\r\n\r\n{}",
      "POST /call HTTP/1.1\r\n#{auth}Host: 127.0.0.1:#{uri.port}\r\nContent-Length: 2\r\n\r\n{}",
      "POST /call HTTP/1.1\r\n#{auth}Transfer-Encoding: chunked\r\n\r\n0\r\n\r\n",
      "POST /call HTTP/1.1\r\n#{auth}X-Injected: a\rb\r\nContent-Length: 2\r\n\r\n{}"
    ]

    bad_requests.each do |raw|
      reply = raw_exchange(uri, raw, close_write: false)
      assert_match(/\AHTTP\/1\.1 400 Bad Request\r\n/, reply, raw.inspect)
      assert_includes reply, "Connection: close\r\n", raw.inspect
    end
    assert_equal 0, called
  ensure
    server&.stop
  end

  test "oversized content-length returns 413 for callers and 403 for strangers without reading the body" do
    called = 0
    server = Dev::Server.new(call: ->(_input, _network, &answer) { called += 1; answer.call("ok" => true) })
    server.start
    uri = URI(server.url)
    oversized = Dev::Server::LIMIT + 1

    good_raw = "POST /call HTTP/1.1\r\nHost: 127.0.0.1:#{uri.port}\r\n#{Dev::HEADER}: 1\r\n#{Dev::KEY_HEADER}: #{server.key}\r\nContent-Type: application/json\r\nContent-Length: #{oversized}\r\n\r\n"
    good_reply = raw_exchange(uri, good_raw, close_write: false)
    assert_match(/\AHTTP\/1\.1 413 Content Too Large\r\n/, good_reply)
    assert_includes good_reply, "Connection: close\r\n"

    stranger_raw = "POST /call HTTP/1.1\r\nHost: 127.0.0.1:#{uri.port}\r\n#{Dev::HEADER}: 1\r\n#{Dev::KEY_HEADER}: #{"0" * 64}\r\nContent-Type: application/json\r\nContent-Length: #{oversized}\r\n\r\n"
    stranger_reply = raw_exchange(uri, stranger_raw, close_write: false)
    assert_match(/\AHTTP\/1\.1 403 Forbidden\r\n/, stranger_reply)
    assert_includes stranger_reply, "Connection: close\r\n"

    assert_equal 0, called
  ensure
    server&.stop
  end

  test "oversized request and header lines without newline are rejected without header desync" do
    called = 0
    server = Dev::Server.new(call: ->(_input, _network, &answer) { called += 1; answer.call("ok" => true) })
    server.start
    uri = URI(server.url)

    prefix = "X-Pad: "
    smuggled_header = "#{prefix}#{"a" * (Dev::Server::LINE_LIMIT - prefix.bytesize)}#{Dev::KEY_HEADER}: #{server.key}\r\n"
    header_raw = "POST /call HTTP/1.1\r\nHost: 127.0.0.1:#{uri.port}\r\n#{Dev::HEADER}: 1\r\nContent-Type: application/json\r\nContent-Length: 2\r\n#{smuggled_header}\r\n{}"
    header_reply = raw_exchange(uri, header_raw, close_write: false)
    assert_match(/\AHTTP\/1\.1 431 Request Header Fields Too Large\r\n/, header_reply)
    assert_includes header_reply, "Connection: close\r\n"

    request_line_raw = "POST /#{"a" * Dev::Server::LINE_LIMIT} HTTP/1.1\r\nHost: 127.0.0.1:#{uri.port}\r\n#{Dev::HEADER}: 1\r\n#{Dev::KEY_HEADER}: #{server.key}\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}"
    request_line_reply = raw_exchange(uri, request_line_raw, close_write: false)
    assert_match(/\AHTTP\/1\.1 400 Bad Request\r\n/, request_line_reply)
    assert_includes request_line_reply, "Connection: close\r\n"

    assert_equal 0, called
  ensure
    server&.stop
  end

  test "truncated body on premature EOF closes cleanly without bogus 413 or partial execution" do
    called = 0
    server = Dev::Server.new(call: ->(_input, _network, &answer) { called += 1; answer.call("ok" => true) })
    server.start
    uri = URI(server.url)
    auth = "Host: 127.0.0.1:#{uri.port}\r\n#{Dev::HEADER}: 1\r\n#{Dev::KEY_HEADER}: #{server.key}\r\nContent-Type: application/json\r\n"

    [
      "POST /call HTTP/1.1\r\n#{auth}",
      "POST /call HTTP/1.1\r\n#{auth}Content-Length: 100\r\n\r\n",
      "POST /call HTTP/1.1\r\n#{auth}Content-Length: 100\r\n\r\n{}"
    ].each do |raw|
      assert_equal "", raw_exchange(uri, raw), raw.inspect
    end
    assert_equal 0, called

    reply = Net::HTTP.start(uri.host, uri.port) { |http| http.post("/call", "{}", { "Content-Type" => "application/json", Dev::HEADER => "1", Dev::KEY_HEADER => server.key }) }
    assert_equal "200", reply.code
    assert_equal({ "ok" => true }, JSON.parse(reply.body))
    assert_equal 1, called
  ensure
    server&.stop
  end

  test "synchronous exception in call cleans up and returns error without hanging" do
    should_fail = true
    server = Dev::Server.new(call: ->(_input, _network, &answer) do
      raise "boom" if should_fail

      answer.call("ok" => true)
    end)
    server.start
    uri = URI(server.url)
    headers = { "Content-Type" => "application/json", Dev::HEADER => "1", Dev::KEY_HEADER => server.key }

    reply = Timeout.timeout(2) do
      Net::HTTP.start(uri.host, uri.port) { |http| http.post("/call", "{}", headers) }
    end
    assert_equal "200", reply.code
    assert_equal({ "ok" => false, "error" => "RuntimeError: boom" }, JSON.parse(reply.body))
    assert_empty server.instance_variable_get(:@calls)

    should_fail = false
    ok_reply = Net::HTTP.start(uri.host, uri.port) { |http| http.post("/call", "{}", headers) }
    assert_equal "200", ok_reply.code
    assert_equal({ "ok" => true }, JSON.parse(ok_reply.body))
  ensure
    server&.stop
  end

  test "stop unblocks calls waiting on answer promptly and is idempotent" do
    heard = Queue.new
    finished = Queue.new
    server = Dev::Server.new(patience: 10, call: ->(_input, network, &answer) do
      Thread.new do
        heard << network.call("GET /slow")
        answer.call("ok" => true)
        finished << true
      end
    end)
    server.start
    uri = URI(server.url)
    reply = Net::HTTP.start(uri.host, uri.port) { |http| http.post("/call", "{}", { "Content-Type" => "application/json", Dev::HEADER => "1", Dev::KEY_HEADER => server.key }) }
    assert_equal "GET /slow", JSON.parse(reply.body)["wants"]

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    server.stop
    server.stop

    assert_equal "0\n", heard.pop(timeout: 2)
    assert finished.pop(timeout: 2)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2.0
  ensure
    server&.stop
  end

  test "stop unblocks in-flight begin_call and continue promptly" do
    entered = Queue.new
    resumed = Queue.new
    gate = Queue.new
    server = Dev::Server.new(patience: 10, call: ->(input, network, &_answer) do
      if input["mode"] == "continue"
        Thread.new do
          network.call("GET /step")
          resumed << true
          gate.pop
        end
      else
        entered << true
      end
    end)
    server.start
    uri = URI(server.url)
    headers = { "Content-Type" => "application/json", Dev::HEADER => "1", Dev::KEY_HEADER => server.key }

    begin_client = Thread.new do
      Net::HTTP.start(uri.host, uri.port) { |http| http.post("/call", JSON.generate("mode" => "begin"), headers) }
    end
    assert entered.pop(timeout: 2)

    wants = JSON.parse(Net::HTTP.start(uri.host, uri.port) { |http| http.post("/call", JSON.generate("mode" => "continue"), headers) }.body)
    continue_client = Thread.new do
      Net::HTTP.start(uri.host, uri.port) { |http| http.post("/answer", JSON.generate("call" => wants["call"], "number" => wants["number"], "answer" => "200\nok"), headers) }
    end
    assert resumed.pop(timeout: 2)

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    server.stop
    begin_reply = Timeout.timeout(2) { begin_client.value }
    continue_reply = Timeout.timeout(2) { continue_client.value }
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2.0
    assert_equal false, JSON.parse(begin_reply.body)["ok"]
    assert_equal false, JSON.parse(continue_reply.body)["ok"]
  ensure
    gate&.close
    server&.stop
  end

  test "parity names each place two trees differ" do
    tree = ->(text, *children) { { "kind" => "stack", "text" => text, "props" => { "a" => "1" }, "children" => children } }
    leaf = { "kind" => "text", "text" => "x", "props" => {}, "children" => [] }

    assert_empty Dev::Parity.differences(tree.("t", leaf), tree.("t", leaf))
    assert_equal ["screen text: \"t\" under CRuby, \"u\" compiled", "screen > text[0] text: \"x\" under CRuby, \"y\" compiled", "screen > text[1]: only under CRuby"],
      Dev::Parity.differences(tree.("t", leaf, leaf), tree.("u", leaf.merge("text" => "y")))
    assert_equal ["screen props.a: \"1\" under CRuby, nil compiled"], Dev::Parity.differences(tree.("t"), tree.("t").merge("props" => {}))
    assert_match(/raised/, Dev::Parity.differences("raised No", tree.("t")).first)
  end

  test "parity says when there is no library" do
    Dir.mktmpdir do |root|
      error = assert_raises(Dev::Parity::Unready) { Dev::Parity.run(root: root) }
      assert_includes error.message, "bin/rails instant_record:native"
    end
  end

  test "the command starts a server only where none answers, and ends both with the first that ends" do
    Dir.mktmpdir do |root|
      listener = TCPServer.new("127.0.0.1", 0)
      out = StringIO.new
      answered = Thread.new { loop { peer = listener.accept; peer.gets; peer.write("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"); peer.close } }
      Dev::Command.new(root: root, port: listener.addr[1], out: out, input: StringIO.new, server: ["false"], engine: ["true"]).run
      assert_includes out.string, "Using the Rails server"
      answered.kill
      port = listener.addr[1]
      listener.close

      mark = File.join(root, "ended")
      server = [RbConfig.ruby, "-e", "trap('TERM') { File.write('#{mark}', '1'); exit }; sleep"]
      status = Dev::Command.new(root: root, port: port, out: out, input: StringIO.new, server: server, engine: [RbConfig.ruby, "-e", "sleep 1; exit 3"]).run

      assert_equal 1, status
      assert_includes out.string, "The development engine stopped."
      assert File.exist?(mark)
    end
  end

  test "an engine whose process is gone is no engine, and reset wants it stopped" do
    Dir.mktmpdir do |root|
      Dev.announce(root, url: "http://127.0.0.1:1", key: "k")
      assert_equal "k", Dev.running(root)["key"]
      assert_raises(ArgumentError) { Dev.announce(root, url: "x", key: "other") }
      assert_raises(ArgumentError) { Dev::Command.reset(root) }
      Dev.withdraw(root)
      assert_nil Dev.running(root)

      # What one that was killed leaves behind.
      File.open(Dev.key_file(root), "w", 0o600) { |file| file.write(JSON.generate(url: "x", key: "k")) }
      assert_nil Dev.running(root)
      assert_nil Dev::Command.switch(root, offline: true)
      File.write(File.join(Dev.replicas(root), "a.sqlite3"), "")
      assert_equal 1, Dev::Command.reset(root)
    end
  end

  test "a generated app uses it in a debug build alone" do
    Dir[File.expand_path("../lib/generators/instant_record/ios/templates/*App.swift.tt", __dir__)].each do |file|
      text = File.read(file)
      assert_includes text, "#if DEBUG\n        let engine: Engine = DevelopmentEngine(", file
      assert_not_includes text.gsub(/#if DEBUG.*?#else/m, ""), "DevelopmentEngine", file
    end
    sources = Dir[File.expand_path("../native/ios/InstantRecordNative/Sources/**/*.swift", __dir__)]
    sources.each do |file|
      outside = File.read(file).gsub(/^ *#if DEBUG.*?^ *#endif/m, "")
      outside = "" if File.read(file).start_with?("#if DEBUG")
      assert_no_match(/Development(Engine|Trouble|\.offline)|developmentTrouble|\.developing/, outside, file)
    end
  end

  private

  def replica_schema(version:, extra_column: false)
    extra = extra_column ? %(    t.string "colour", default: "red"\n) : ""
    <<~RUBY
      ActiveRecord::Schema[8.0].define(version: #{version}) do
        create_table "notes", id: :string, force: :cascade do |t|
          t.string "title"
      #{extra}  end
        create_table "instant_record_sync_metadata", id: false, force: :cascade do |t|
          t.string "key", null: false, primary_key: true
          t.text "value"
          t.timestamps
        end
      end
    RUBY
  end

  def buildable_replica(folder:, name:, schema:, wal: false)
    replica = Dev::Replica.new(folder: folder, name: name, schema: schema, synced_tables: %w[notes])
    replica.define_singleton_method(:build) do |file, text, wanted|
      version = text[/define\(version: ([\d_]+)/, 1].to_s.delete("_")
      raw(file) do |db|
        db.execute("PRAGMA journal_mode = WAL") if wal
        extra = text.include?('"colour"') ? ', colour TEXT DEFAULT "red"' : ""
        db.execute("CREATE TABLE notes (id TEXT PRIMARY KEY, title TEXT#{extra})")
        db.execute("CREATE TABLE instant_record_sync_metadata (key TEXT PRIMARY KEY NOT NULL, value TEXT, created_at TEXT, updated_at TEXT)")
        put(db, Dev::Replica::STAMP, wanted)
        put(db, "schema_version", version.rjust(20, "0"))
      end
    end
    replica
  end

  def with_singleton_override(target, method_name, replacement)
    orig = target.method(method_name)
    backup = :"__original_#{method_name}_for_test"
    target.singleton_class.alias_method(backup, method_name)
    target.singleton_class.define_method(method_name) { |*args, **kwargs, &block| replacement.call(orig, *args, **kwargs, &block) }
    yield
  ensure
    target.singleton_class.remove_method(method_name)
    target.singleton_class.alias_method(method_name, backup)
    target.singleton_class.remove_method(backup)
  end

  def raw_exchange(uri, raw, close_write: true, timeout: 2)
    socket = TCPSocket.new(uri.host, uri.port)
    socket.write(raw)
    socket.close_write if close_write
    Timeout.timeout(timeout) { socket.read }
  ensure
    socket&.close
  end
end
