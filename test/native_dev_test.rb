require "test_helper"
require "stringio"
require "timeout"
require "tmpdir"
require "instant_record/native/dev/boot"
require "instant_record/native/dev/command"
require "instant_record/native/dev/pages"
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

  test "doors rejects out-of-range ports and header edge cases" do
    good = { "host" => "127.0.0.1:4000", "x-instant-record-development" => "1" }

    ["localhost:1", "127.0.0.1:65535", "[::1]:8080"].each do |host|
      assert_nil Dev::Doors.refusal(good.merge("host" => host)), host
    end
    ["localhost:0", "localhost:080", "127.0.0.1:65536", "[::1]:99999", "localhost:", "localhost:3000\n"].each do |host|
      assert Dev::Doors.refusal(good.merge("host" => host)), host.inspect
    end

    assert Dev::Doors.refusal(good.merge("x-instant-record-development" => "   "))
    assert Dev::Doors.refusal({ "Host" => "localhost:3000", "host" => "evil.test", "x-instant-record-development" => "1" })
    assert Dev::Doors.refusal(good.merge("Origin" => "http://evil.test"))
    assert Dev::Doors.refusal(good.merge("Origin" => "http://evil.test", "origin" => ""))
    assert Dev::Doors.refusal(good.merge("Sec-Fetch-Site" => "cross-site"))
    assert Dev::Doors.refusal(good.merge("X-Forwarded-For" => "203.0.113.1"))
    assert Dev::Doors.refusal(nil)
    assert_equal({ "host" => "a" }, Dev::Doors.headers("HTTP_HOST" => "a", "HTTP_" => "empty", 123 => "non-string"))
  end

  test "pages compiles wildcard routes as multi-segment globs while keeping params single-segment" do
    previous_routes = Dev::Pages.routes
    seen = []
    app = ->(env) do
      seen << [env["REQUEST_METHOD"], env["PATH_INFO"]]
      [200, { "content-type" => "text/plain" }, ["ok"]]
    end

    with_rails_application(app) do
      Dev::Pages.routes = ["GET /files/*path", "GET /files/*path/raw", "GET /notes/:id"]

      assert_equal ["200\ncontent-type: text/plain\n", "ok"], Dev::Pages.answer("GET /files/a HTTP/1.1\r\nHost: app\r\n\r\n")
      assert_equal ["200\ncontent-type: text/plain\n", "ok"], Dev::Pages.answer("GET /files/a/b/c.txt HTTP/1.1\r\nHost: app\r\n\r\n")
      assert_equal ["200\ncontent-type: text/plain\n", "ok"], Dev::Pages.answer("GET /files/a/b/raw HTTP/1.1\r\nHost: app\r\n\r\n")
      assert_equal Dev::Pages::NOT_FOUND, Dev::Pages.answer("GET /files/ HTTP/1.1\r\nHost: app\r\n\r\n")

      assert_equal ["200\ncontent-type: text/plain\n", "ok"], Dev::Pages.answer("GET /notes/42 HTTP/1.1\r\nHost: app\r\n\r\n")
      assert_equal Dev::Pages::NOT_FOUND, Dev::Pages.answer("GET /notes/42/extra HTTP/1.1\r\nHost: app\r\n\r\n")
    end
    assert_equal [["GET", "/files/a"], ["GET", "/files/a/b/c.txt"], ["GET", "/files/a/b/raw"], ["GET", "/notes/42"]], seen
  ensure
    Dev::Pages.routes = previous_routes || []
  end

  test "pages handles malformed requests, flexible HTTP/1.1 headers, bad percent-encoding, and null bytes safely" do
    previous_routes = Dev::Pages.routes
    received = nil
    app = ->(env) do
      received = env
      [200, { "content-type" => "text/plain" }, ["ok"]]
    end

    with_rails_application(app) do
      Dev::Pages.routes = ["GET /notes/*path", "GET /notes"]

      ["", nil, "\r\n\r\n", "GET\r\n\r\n", "GET HTTP/1.1\r\n\r\n", "GET  HTTP/1.1\r\n\r\n", "   \r\n\r\n",
       "GET /notes/%ZZ HTTP/1.1\r\n\r\n", "GET /notes/%2 HTTP/1.1\r\n\r\n", "GET /notes/%FF HTTP/1.1\r\n\r\n",
       "GET /notes/%00 HTTP/1.1\r\n\r\n", "GET /notes/a\0b HTTP/1.1\r\n\r\n"].each do |bad|
        assert_equal Dev::Pages::BAD_REQUEST, Dev::Pages.answer(bad), bad.inspect
      end
      assert_nil received

      req = "GET /notes/hello%20world HTTP/1.1\r\nHost:app\r\nX-Spaced:   val  \r\nX-Empty:\r\nMalformedHeader\r\n: no-name\r\nBad Name: nope\r\n\r\n"
      head, body = Dev::Pages.answer(req)
      assert_match(/\A200\n/, head)
      assert_equal "ok", body
      assert_equal "/notes/hello world", received["PATH_INFO"]
      assert_equal "app", received["HTTP_HOST"]
      assert_equal "val", received["HTTP_X_SPACED"]
      assert_equal "", received["HTTP_X_EMPTY"]
      refute received.key?("HTTP_MALFORMEDHEADER")
      refute received.key?("HTTP_")
      refute received.key?("HTTP_BAD_NAME")
    end
    ensure
      Dev::Pages.routes = previous_routes || []
    end

  test "pages combines duplicate HTTP headers per RFC 9110 and rejects invalid Content-Length, UTF-8, or NUL fields" do
    previous_routes = Dev::Pages.routes
    received = []
    app = ->(env) do
      received << env
      [200, { "content-type" => "text/plain" }, ["ok"]]
    end

    with_rails_application(app) do
      Dev::Pages.routes = ["GET /notes", "POST /notes"]

      req = [
        "POST /notes?q=caf%C3%A9&tag=café HTTP/1.1",
        "Host: app",
        "Cookie: a=1",
        "cookie: b=2",
        "Cookie: ",
        "Accept: text/html",
        "accept: application/json",
        "X-Custom: one",
        "X-Custom: ",
        "X-Custom: two",
        "X-Lead: ",
        "X-Lead: kept",
        "Content-Type: text/plain; charset=utf-8",
        "Content-Length: 4",
        "X-Note: café",
        "",
        "body"
      ].join("\r\n")

      head, body = Dev::Pages.answer(req)
      assert_match(/\A200\n/, head)
      assert_equal "ok", body
      assert_equal 1, received.size
      env = received.first
      assert_equal "a=1; b=2", env["HTTP_COOKIE"]
      assert_equal "text/html, application/json", env["HTTP_ACCEPT"]
      assert_equal "one, two", env["HTTP_X_CUSTOM"]
      assert_equal "kept", env["HTTP_X_LEAD"]
      assert_equal "text/plain; charset=utf-8", env["CONTENT_TYPE"]
      assert_equal "4", env["CONTENT_LENGTH"]
      assert_equal "café", env["HTTP_X_NOTE"]
      assert_equal Encoding::UTF_8, env["QUERY_STRING"].encoding
      assert_equal "q=caf%C3%A9&tag=café", env["QUERY_STRING"]

      received.clear
      bad_requests = [
        "POST /notes HTTP/1.1\r\nHost: app\r\nContent-Length: 2\r\nContent-Length: 2\r\n\r\nhi",
        "POST /notes HTTP/1.1\r\nHost: app\r\nContent-Length: 2\r\ncontent-length: 4\r\n\r\nhi",
        "POST /notes HTTP/1.1\r\nHost: app\r\nContent-Length: 2\r\nContent_Length: 2\r\n\r\nhi",
        "POST /notes HTTP/1.1\r\nHost: app\r\nContent-Length: abc\r\n\r\n",
        "POST /notes HTTP/1.1\r\nHost: app\r\nContent-Length: -5\r\n\r\n",
        "POST /notes HTTP/1.1\r\nHost: app\r\nContent-Length: +5\r\n\r\n",
        "POST /notes HTTP/1.1\r\nHost: app\r\nContent-Length: 2, 2\r\n\r\nhi",
        "POST /notes HTTP/1.1\r\nHost: app\r\nContent-Length: 2a\r\n\r\nhi",
        "POST /notes HTTP/1.1\r\nHost: app\r\nContent-Length: 2\n\r\n\r\nhi",
        "POST /notes HTTP/1.1\r\nHost: app\r\nContent-Length: \r\n\r\n",
        "GET /notes?q=\xFF HTTP/1.1\r\nHost: app\r\n\r\n".b,
        "GET /notes?q=a\0b HTTP/1.1\r\nHost: app\r\n\r\n",
        "GET /notes HTTP/1.1\r\nHost: app\r\nX-Note: \xFF\xFE\r\n\r\n".b,
        "GET /notes HTTP/1.1\r\nHost: app\r\nX-Note: a\0b\r\n\r\n",
        "GET /notes HTTP/1.1\r\nHost: app\r\nX-Note: trailing\0\r\n\r\n",
        "POST /notes HTTP/1.1\r\nHost: app\r\nContent-Type: text/plain\0\r\n\r\n",
        "GET /notes HTTP/1.1\r\nHost: app\n\r\n\r\n",
        "GET /notes HTTP/1.1\r\nHost: app\r\nCookie: a=1\n\r\n\r\n",
        "POST /notes HTTP/1.1\r\nHost: app\r\nContent-Type: application/x-www-form-urlencoded\n\r\n\r\ntitle=hi",
        "GET /notes HTTP/1.1\r\nHost: app\r\nX-Note: a\rb\r\n\r\n",
        "GET /notes?q=a\nb HTTP/1.1\r\nHost: app\r\n\r\n",
        "GET /notes\r HTTP/1.1\r\nHost: app\r\n\r\n"
      ]
      bad_requests.each do |bad|
        assert_equal Dev::Pages::BAD_REQUEST, Dev::Pages.answer(bad), bad.inspect
      end
      assert_empty received
    end
  ensure
    Dev::Pages.routes = previous_routes || []
  end

  test "pages reassembles split multi-byte UTF-8 body chunks and sanitizes response header CRLF" do
    previous_routes = Dev::Pages.routes
    chunks = ["Hello ".b, "\xE2\x9C".b, "\x93".b, " \xF0\x9F".b, "\x9A\x80".b]
    headers = {
      "content-type" => "text/html; charset=utf-8",
      "x-crlf" => "ok\r\nX-Injected: evil",
      "x-cr" => "a\rb",
      "set-cookie" => ["a=1; path=/", "b=2; path=/"],
      "x-bad\r\nname" => "ignored"
    }
    app = ->(_env) { [200, headers, chunks] }

    with_rails_application(app) do
      Dev::Pages.routes = ["GET /notes"]
      head, body = Dev::Pages.answer("GET /notes HTTP/1.1\r\nHost: app\r\n\r\n")
      assert_equal "Hello ✓ 🚀", body
      assert_equal Encoding::UTF_8, body.encoding
      assert body.valid_encoding?
      refute_includes head, "\r"
      refute_includes head, "\n\n"
      refute_match(/^X-Injected:/i, head)
      assert_includes head, "set-cookie: a=1; path=/\n"
      assert_includes head, "set-cookie: b=2; path=/\n"
      assert_includes head, "x-cr: ab\n"
      refute_includes head, "x-bad"
    end

    invalid_app = ->(_env) { [200, { "content-type" => "text/plain" }, ["\xFF\xFE".b]] }
    with_rails_application(invalid_app) do
      Dev::Pages.routes = ["GET /notes"]
      assert_raises(ArgumentError) { Dev::Pages.answer("GET /notes HTTP/1.1\r\nHost: app\r\n\r\n") }
    end
  ensure
    Dev::Pages.routes = previous_routes || []
  end

  test "runner refuses wait after stop, allows re-entrant wait, and stops stuck jobs idempotently" do
    # Re-entrant wait from inside @thread executes inline without deadlocking.
    runner = Dev::Runner.new
    assert_equal 42, Timeout.timeout(2) { runner.wait { runner.wait { 42 } } }
    nested_out = Queue.new
    runner.run { nested_out << runner.wait { 99 } }
    assert_equal 99, nested_out.pop(timeout: 2)
    assert_raises(ArgumentError) { Timeout.timeout(2) { runner.wait { runner.wait { raise ArgumentError, "inner" } } } }

    # Stop is idempotent and wait/run after stop do not deadlock.
    runner.stop
    runner.stop
    assert_equal false, runner.run { flunk "should not run after stop" }
    assert_raises(RuntimeError) { Timeout.timeout(2) { runner.wait { 1 } } }

    # Stop interrupts a stuck job promptly, unblocks queued waiters, and exits @thread cleanly.
    stuck_runner = Dev::Runner.new(patience: 10)
    entered = Queue.new
    stuck = Thread.new do
      stuck_runner.wait do
        entered << true
        loop { sleep 0.01 }
      end
    end
    stuck.report_on_exception = false
    assert entered.pop(timeout: 2)

    queued = Thread.new { stuck_runner.wait { :never } }
    queued.report_on_exception = false
    Timeout.timeout(2) { Thread.pass until stuck_runner.instance_variable_get(:@jobs).size == 1 }

    worker_thread = stuck_runner.instance_variable_get(:@thread)
    Timeout.timeout(2) { stuck_runner.stop }
    refute worker_thread.alive?
    assert_raises(Dev::Runner::Stuck) { Timeout.timeout(2) { stuck.value } }
    assert_raises(RuntimeError) { Timeout.timeout(2) { queued.value } }

    # Self-stop from inside @thread does not deadlock.
    self_runner = Dev::Runner.new
    self_thread = self_runner.instance_variable_get(:@thread)
    Timeout.timeout(2) { self_runner.wait { self_runner.stop; :ok } }
    Timeout.timeout(2) { self_thread.join }
    refute self_thread.alive?
  ensure
    runner&.stop
    stuck_runner&.stop
    self_runner&.stop
  end

  test "bridge clears NativeHost SLOTS after call returns or raises" do
    previous_routes = Dev::Pages.routes
    Dev::Pages.routes = ["GET /notes"]
    answer = Dev::Bridge.call("routes", "x" * 1024)
    assert answer.ok
    assert_equal "GET /notes", answer.out
    assert_empty NativeHost::SLOTS
    assert_nil NativeHost.exchange

    assert_raises(ArgumentError) { Dev::Bridge.call("render", JSON.generate("screen" => "no_such_screen")) }
    assert_empty NativeHost::SLOTS
    assert_nil NativeHost.exchange
  ensure
    Dev::Pages.routes = previous_routes || []
  end

  test "OnlyReplicas.ours? resolves ancestor symlinks and blocks symlink escapes" do
    previous_folder = Dev::Boot::OnlyReplicas.instance_variable_get(:@folder)
    Dir.mktmpdir do |base|
      real_base = File.realpath(base)
      folder = File.join(real_base, "dev")
      outside = File.join(real_base, "outside")
      sibling = File.join(real_base, "dev2")
      FileUtils.mkdir_p([File.join(folder, "replicas"), outside, sibling])

      alias_folder = File.join(real_base, "dev_alias")
      File.symlink(folder, alias_folder)
      File.symlink(outside, File.join(folder, "escape_dir"))
      File.symlink(File.join(outside, "missing.sqlite3"), File.join(folder, "dangling.sqlite3"))
      File.symlink(File.join(folder, "loop_b"), File.join(folder, "loop_a"))
      File.symlink(File.join(folder, "loop_a"), File.join(folder, "loop_b"))

      existing = File.join(folder, "replicas", "sim.sqlite3")
      File.write(existing, "")
      outside_file = File.join(outside, "server.sqlite3")
      File.write(outside_file, "")
      File.symlink(outside_file, File.join(folder, "escape_file.sqlite3"))

      Dev::Boot::OnlyReplicas.instance_variable_set(:@folder, File.realpath(folder))
      cfg = ->(database, adapter: "sqlite3") { Struct.new(:adapter, :database).new(adapter, database) }

      # Valid inside folder (existing, non-existent, nested non-existent, and via symlinked ancestor).
      assert Dev::Boot::OnlyReplicas.ours?(cfg.call(existing))
      assert Dev::Boot::OnlyReplicas.ours?(cfg.call(File.join(folder, "replicas", "new.sqlite3")))
      assert Dev::Boot::OnlyReplicas.ours?(cfg.call(File.join(folder, "new_sub", "deep", "new.sqlite3")))
      assert Dev::Boot::OnlyReplicas.ours?(cfg.call(File.join(alias_folder, "replicas", "new.sqlite3")))

      # Invalid: wrong adapter, special SQLite names, folder itself, sibling prefix, traversal, symlink escapes, loops.
      refute Dev::Boot::OnlyReplicas.ours?(cfg.call(existing, adapter: "postgresql"))
      refute Dev::Boot::OnlyReplicas.ours?(cfg.call(""))
      refute Dev::Boot::OnlyReplicas.ours?(cfg.call(":memory:"))
      refute Dev::Boot::OnlyReplicas.ours?(cfg.call("file:#{existing}"))
      refute Dev::Boot::OnlyReplicas.ours?(cfg.call("#{existing}\0"))
      refute Dev::Boot::OnlyReplicas.ours?(cfg.call(folder))
      refute Dev::Boot::OnlyReplicas.ours?(cfg.call(File.join(sibling, "a.sqlite3")))
      refute Dev::Boot::OnlyReplicas.ours?(cfg.call(File.join(folder, "..", "outside", "new.sqlite3")))
      refute Dev::Boot::OnlyReplicas.ours?(cfg.call(File.join(folder, "escape_file.sqlite3")))
      refute Dev::Boot::OnlyReplicas.ours?(cfg.call(File.join(folder, "escape_dir", "new.sqlite3")))
      refute Dev::Boot::OnlyReplicas.ours?(cfg.call(File.join(folder, "escape_dir", "..", "x.sqlite3")))
      refute Dev::Boot::OnlyReplicas.ours?(cfg.call(File.join(folder, "dangling.sqlite3")))
      refute Dev::Boot::OnlyReplicas.ours?(cfg.call(File.join(folder, "loop_a")))
    end
  ensure
    Dev::Boot::OnlyReplicas.instance_variable_set(:@folder, previous_folder)
  end

  test "Engine#remember caps history at 20 entries and Engine#run cleans up on exit" do
    Dir.mktmpdir do |root|
      Dev.prepare(root)
      engine = Dev::Engine.allocate
      engine.instance_variable_set(:@root, root)
      engine.instance_variable_set(:@redraws, {})
      engine.instance_variable_set(:@count, 0)
      engine.instance_variable_set(:@lock, Mutex.new)

      25.times do |i|
        engine.send(:remember, Time.now, ["app/screens/s#{i}.rb"])
        assert_operator engine.instance_variable_get(:@redraws).size, :<=, 20
      end
      assert_equal (6..25).to_a, engine.instance_variable_get(:@redraws).keys

      stopped = []
      runner = Object.new
      runner.define_singleton_method(:wait) { |&block| block.call }
      runner.define_singleton_method(:stop) { stopped << :runner }
      server = Object.new
      server.define_singleton_method(:start) { nil }
      server.define_singleton_method(:url) { "http://127.0.0.1:41234" }
      server.define_singleton_method(:key) { "k" }
      server.define_singleton_method(:stop) { stopped << :server }
      watcher = Object.new
      watcher.define_singleton_method(:start) { nil }
      watcher.define_singleton_method(:stop) { stopped << :watcher }
      app = Object.new
      executor = Object.new
      executor.define_singleton_method(:wrap) { |&block| block.call }
      app.define_singleton_method(:executor) { executor }
      runtime = Object.new
      runtime.define_singleton_method(:load_app) { nil }

      engine.instance_variable_set(:@app, app)
      engine.instance_variable_set(:@runner, runner)
      engine.instance_variable_set(:@server, server)
      engine.instance_variable_set(:@watcher, watcher)
      engine.instance_variable_set(:@runtime, runtime)
      engine.define_singleton_method(:say) { |_line| nil }

      # Run with a non-matching parent PID so the wait loop returns immediately.
      previous_parent = ENV["INSTANT_RECORD_DEV_PARENT"]
      ENV["INSTANT_RECORD_DEV_PARENT"] = "0"
      begin
        with_singleton_override(Dev::Bridge, :install, ->(_orig) { nil }) { engine.run }
      ensure
        ENV["INSTANT_RECORD_DEV_PARENT"] = previous_parent
      end

      assert_equal %i[watcher server runner], stopped
      assert_nil Dev.running(root)
      refute File.exist?(Dev.key_file(root))
    end
  end

  test "Engine#call answers STOPPED promptly when the runner has already stopped" do
    runner = Dev::Runner.new
    runner.stop

    engine = Dev::Engine.allocate
    engine.instance_variable_set(:@runner, runner)
    server = Dev::Server.new(call: engine.method(:call))
    engine.instance_variable_set(:@server, server)
    server.start

    uri = URI(server.url)
    headers = { "Content-Type" => "application/json", Dev::HEADER => "1", Dev::KEY_HEADER => server.key }
    reply = Timeout.timeout(2) do
      Net::HTTP.start(uri.host, uri.port) { |http| http.post("/call", JSON.generate("session" => "s1", "entry" => "cursor", "input" => ""), headers) }
    end

    assert_equal "200", reply.code
    assert_equal Dev::Server::STOPPED, JSON.parse(reply.body)
  ensure
    server&.stop
    runner&.stop
  end

  test "Engine#saved rescues SystemCallError per path and clamps reload and redraw elapsed durations" do
    Dir.mktmpdir do |root|
      engine = Dev::Engine.allocate
      engine.instance_variable_set(:@root, root)
      engine.instance_variable_set(:@redraws, {})
      engine.instance_variable_set(:@count, 0)
      engine.instance_variable_set(:@lock, Mutex.new)

      interrupted = 0
      changed = []
      told = []
      said = []
      runner = Object.new
      runner.define_singleton_method(:interrupt) { interrupted += 1 }
      runner.define_singleton_method(:run) { |&block| block.call; true }
      executor = Object.new
      executor.define_singleton_method(:wrap) { |&block| block.call }
      app = Object.new
      app.define_singleton_method(:executor) { executor }
      runtime = Object.new
      runtime.define_singleton_method(:changes) { |paths| changed << paths; true }
      server = Object.new
      server.define_singleton_method(:tell) { |news| told << news }

      engine.instance_variable_set(:@runner, runner)
      engine.instance_variable_set(:@app, app)
      engine.instance_variable_set(:@runtime, runtime)
      engine.instance_variable_set(:@server, server)
      engine.define_singleton_method(:say) { |line| said << line }

      vanished = File.join(root, "app/screens/vanished_screen.rb")
      unreadable = File.join(root, "app/screens/unreadable_screen.rb")
      surviving = File.join(root, "app/screens/surviving_screen.rb")
      FileUtils.mkdir_p(File.dirname(surviving))
      File.write(surviving, "class SurvivingScreen; end\n")

      # Future mtime on surviving file plus SystemCallError on sibling paths clamps to 0 ms.
      future = Time.now + 60
      with_singleton_override(File, :mtime, ->(orig, path) {
        raise Errno::ENOENT, path if path == vanished
        raise Errno::EACCES, path if path == unreadable
        return future if path == surviving

        orig.call(path)
      }) do
        engine.send(:saved, [vanished, unreadable, surviving])
      end

      assert_equal 1, interrupted
      assert_equal [[vanished, unreadable, surviving]], changed
      assert_equal 1, told.size
      assert_equal "redraw", told.first["type"]
      assert_match(/reloaded in 0 ms\z/, said.last)

      engine.send(:drawn, told.first["number"])
      assert_match(/on the screen 0 ms after the save\z/, said.last)

      # When all paths raise SystemCallError and Time.now moves backward before drawn, duration still clamps to 0 ms.
      t_save = Time.utc(2026, 12, 20, 12, 0, 10)
      t_earlier = Time.utc(2026, 12, 20, 12, 0, 5)
      with_singleton_override(File, :mtime, ->(_orig, path) { raise Errno::ENOENT, path }) do
        with_singleton_override(Time, :now, ->(_orig) { t_save }) do
          engine.send(:saved, [vanished])
        end
      end
      assert_match(/reloaded in 0 ms\z/, said.last)

      with_singleton_override(Time, :now, ->(_orig) { t_earlier }) do
        engine.send(:drawn, told.last["number"])
      end
      assert_match(/on the screen 0 ms after the save\z/, said.last)
    end
  end

  test "parity guards non-Hash children, rescues malformed CRuby JSON, and uses busy_timeout on copy" do
    # Non-Hash entries in children and non-Array children do not raise.
    left = { "kind" => "stack", "children" => ["oops", 123, nil, false] }
    right = { "kind" => "stack", "children" => [{ "kind" => "text" }, 456, { "kind" => "text" }] }
    diffs = Dev::Parity.differences(left, right)
    assert_equal 4, diffs.size
    assert_match(/screen > text\[0\]: "oops" under CRuby/, diffs[0])
    assert_match(/screen > \[1\]: 123 under CRuby, 456 compiled/, diffs[1])
    assert_match(/screen > text\[2\]: nil under CRuby/, diffs[2])
    assert_match(/screen > \[3\]: only under CRuby/, diffs[3])

    non_array = Dev::Parity.differences({ "kind" => "stack", "children" => "bad" }, { "kind" => "stack", "children" => [] })
    assert_equal ['screen children: "bad" under CRuby, [] compiled'], non_array

    false_children = Dev::Parity.differences({ "kind" => "stack", "children" => false }, { "kind" => "stack", "children" => [] })
    assert_equal ["screen children: false under CRuby, [] compiled"], false_children
    false_vs_nil = Dev::Parity.differences({ "kind" => "stack", "children" => false }, { "kind" => "stack" })
    assert_equal ["screen children: false under CRuby, nil compiled"], false_vs_nil

    # Malformed JSON from ruby.out is handled like host.call instead of raising JSON::ParserError.
    out = StringIO.new
    fake_runtime = Object.new
    fake_runtime.define_singleton_method(:call) do |_session, _entry, _input|
      Dev::Bridge::Answer.new(ok: true, out: "{not valid json", notice: "", reads: "", error: "")
    end
    fake_host = Object.new
    fake_host.define_singleton_method(:call) do |_entry, _input|
      Dev::Bridge::Answer.new(ok: true, out: '{"kind":"text","text":"hi"}', notice: "", reads: "", error: "")
    end
    parity = Dev::Parity.new(root: "/tmp", folder: "/tmp", library: "/tmp/host", out: out, runtime: fake_runtime)
    refute parity.send(:same?, Dev::Parity::Case.new("home", {}), fake_host)
    assert_includes out.string, "raised"

    # Parity#copy sets busy_timeout and copies a live WAL database while a writer holds a brief lock.
    Dir.mktmpdir do |root|
      source = File.join(root, "live.sqlite3")
      db = SQLite3::Database.new(source)
      db.execute("PRAGMA journal_mode = WAL")
      db.execute("CREATE TABLE notes (id TEXT PRIMARY KEY, title TEXT)")
      db.execute("INSERT INTO notes VALUES ('1', 'hello')")
      db.close

      p = Dev::Parity.new(root: root, folder: root, library: "/tmp/host", out: StringIO.new)
      FileUtils.mkdir_p(File.join(root, "parity"))
      observed_timeout = nil
      with_singleton_override(SQLite3::Database, :new, ->(orig, *args, **kwargs) {
        conn = orig.call(*args, **kwargs)
        orig_exec = conn.method(:execute)
        conn.define_singleton_method(:execute) do |sql, *rest|
          observed_timeout ||= orig_exec.call("PRAGMA busy_timeout").flatten.first
          orig_exec.call(sql, *rest)
        end
        conn
      }) do
        p.send(:copy, source, "cruby")
      end

      assert_operator observed_timeout.to_i, :>=, 1000
      copied = SQLite3::Database.new(File.join(root, "parity", "cruby.sqlite3"))
      assert_equal [["1", "hello"]], copied.execute("SELECT id, title FROM notes")
    ensure
      copied&.close
    end
  end

  test "parity rescues SystemCallError per file in replica discovery and staleness scan" do
    Dir.mktmpdir do |root|
      replicas = Dev.replicas(root)
      FileUtils.mkdir_p(replicas)
      older = File.join(replicas, "older.sqlite3")
      newer_db = File.join(replicas, "newer.sqlite3")
      vanished = File.join(replicas, "vanished.sqlite3")
      unreadable = File.join(replicas, "unreadable.sqlite3")
      hidden = File.join(replicas, ".hidden.sqlite3")
      [older, newer_db, vanished, unreadable, hidden].each { |file| File.write(file, "") }

      t1 = Time.utc(2026, 12, 20, 10, 0, 0)
      t2 = Time.utc(2026, 12, 20, 10, 1, 0)
      t3 = Time.utc(2026, 12, 20, 10, 2, 0)
      t4 = Time.utc(2026, 12, 20, 10, 3, 0)

      parity = Dev::Parity.new(root: root, folder: root, library: File.join(root, "host"), out: StringIO.new)

      # Vanished and unreadable candidates are dropped before max_by, hidden dotfiles are ignored, and WAL mtime promotes older.
      with_singleton_override(File, :mtime, ->(_orig, path) {
        case path
        when vanished then raise Errno::ENOENT, path
        when unreadable then raise Errno::EACCES, path
        when hidden then t4
        when older then t1
        when "#{older}-wal" then t3
        when newer_db then t2
        when "#{newer_db}-wal" then raise Errno::ENOENT, path
        else raise Errno::ENOENT, path
        end
      }) do
        assert_equal older, parity.send(:latest_replica)
      end

      # All candidates vanishing returns nil instead of raising on nil comparison.
      with_singleton_override(File, :mtime, ->(_orig, path) { raise Errno::ENOENT, path }) do
        assert_nil parity.send(:latest_replica)
      end

      # Unreadable replicas directory returns nil cleanly.
      with_singleton_override(Dir, :children, ->(_orig, _path) { raise Errno::EACCES, replicas }) do
        assert_nil parity.send(:latest_replica)
      end

      # Staleness scan skips per-file SystemCallError and still finds a newer source file.
      library = File.join(root, "host")
      File.write(library, "")
      screens = File.join(root, "app/screens")
      FileUtils.mkdir_p(screens)
      gone_screen = File.join(screens, "a_gone_screen.rb")
      denied_screen = File.join(screens, "b_denied_screen.rb")
      fresh_screen = File.join(screens, "c_fresh_screen.rb")
      [gone_screen, denied_screen, fresh_screen].each { |file| File.write(file, "") }

      with_singleton_override(File, :mtime, ->(_orig, path) {
        case path
        when library then t1
        when gone_screen then raise Errno::ENOENT, path
        when denied_screen then raise Errno::EACCES, path
        when fresh_screen then t2
        else t1
        end
      }) do
        assert_equal "app/screens/c_fresh_screen.rb", parity.send(:newer)
      end

      # Unreadable library returns nil cleanly.
      with_singleton_override(File, :mtime, ->(_orig, path) { raise Errno::EACCES, path }) do
        assert_nil parity.send(:newer)
      end
    end
  end

  test "parity copy reads rollback and WAL sources read-only without mutating source files" do
    Dir.mktmpdir do |root|
      parity = Dev::Parity.new(root: root, folder: root, library: File.join(root, "host"), out: StringIO.new)
      FileUtils.mkdir_p(File.join(root, "parity"))

      # 1. Rollback journal mode in a read-only directory (0444 file in 0555 dir).
      rb_dir = File.join(root, "ro_rollback")
      FileUtils.mkdir_p(rb_dir)
      rb_source = File.join(rb_dir, "source.sqlite3")
      db = SQLite3::Database.new(rb_source)
      db.execute("CREATE TABLE notes (id TEXT PRIMARY KEY, title TEXT)")
      db.execute("INSERT INTO notes VALUES ('1', 'rollback-row')")
      db.close
      rb_bytes = File.binread(rb_source)
      File.chmod(0o444, rb_source)
      File.chmod(0o555, rb_dir)

      observed_readonly = []
      with_singleton_override(SQLite3::Database, :new, ->(orig, *args, **kwargs) {
        observed_readonly << kwargs[:readonly]
        orig.call(*args, **kwargs)
      }) do
        parity.send(:copy, rb_source, "rb_copy")
      end
      assert_equal [true], observed_readonly
      assert_equal rb_bytes, File.binread(rb_source)
      rb_copied = SQLite3::Database.new(File.join(root, "parity", "rb_copy.sqlite3"))
      assert_equal [["1", "rollback-row"]], rb_copied.execute("SELECT id, title FROM notes")
      rb_copied.close
      rb_copied = nil

      # 2. Uncheckpointed WAL source (0444 main + 0444 -wal in writable dir) is copied without mutating or checkpointing.
      wal_builder_dir = File.join(root, "wal_builder")
      FileUtils.mkdir_p(wal_builder_dir)
      wal_build = File.join(wal_builder_dir, "build.sqlite3")
      writer = SQLite3::Database.new(wal_build)
      writer.execute("PRAGMA journal_mode = WAL")
      writer.execute("CREATE TABLE notes (id TEXT PRIMARY KEY, title TEXT)")
      writer.execute("INSERT INTO notes VALUES ('1', 'base-row')")
      writer.execute("PRAGMA wal_checkpoint(TRUNCATE)")
      reader = SQLite3::Database.new(wal_build)
      reader.execute("BEGIN")
      reader.execute("SELECT * FROM notes")
      writer.execute("INSERT INTO notes VALUES ('2', 'wal-row')")
      main_bytes = File.binread(wal_build)
      wal_bytes = File.binread("#{wal_build}-wal")
      reader.execute("ROLLBACK")
      reader.close
      reader = nil
      writer.close
      writer = nil

      wal_rw_dir = File.join(root, "wal_rw")
      FileUtils.mkdir_p(wal_rw_dir)
      wal_source = File.join(wal_rw_dir, "source.sqlite3")
      File.binwrite(wal_source, main_bytes)
      File.binwrite("#{wal_source}-wal", wal_bytes)
      File.chmod(0o444, wal_source, "#{wal_source}-wal")

      parity.send(:copy, wal_source, "wal_rw_copy")
      assert_equal main_bytes, File.binread(wal_source)
      assert_equal wal_bytes, File.binread("#{wal_source}-wal")
      wal_rw_copied = SQLite3::Database.new(File.join(root, "parity", "wal_rw_copy.sqlite3"))
      assert_equal [["1", "base-row"], ["2", "wal-row"]], wal_rw_copied.execute("SELECT id, title FROM notes ORDER BY id")
      wal_rw_copied.close
      wal_rw_copied = nil

      # 3. Missing source raises without creating an empty database file on disk.
      missing = File.join(root, "does_not_exist.sqlite3")
      assert_raises(SQLite3::CantOpenException) { parity.send(:copy, missing, "missing_copy") }
      refute File.exist?(missing)
    ensure
      reader&.close
      writer&.close
      rb_copied&.close
      wal_rw_copied&.close
      File.chmod(0o755, rb_dir) if rb_dir && Dir.exist?(rb_dir)
      File.chmod(0o644, rb_source) if rb_source && File.exist?(rb_source)
      File.chmod(0o644, wal_source) if wal_source && File.exist?(wal_source)
      File.chmod(0o644, "#{wal_source}-wal") if wal_source && File.exist?("#{wal_source}-wal")
    end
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

  test "replica build extracts schema_version consistently with BrowserMigrations and SchemaSafety on commented and multiline schemas" do
    require "instant_record/native/ship/schema_safety"

    Dir.mktmpdir do |root|
      schema_path = File.join(root, "db/schema.rb")
      FileUtils.mkdir_p(File.dirname(schema_path))
      source = <<~RUBY
        # ActiveRecord::Schema[8.0].define(version: 2025_01_01_000001) do
          # ActiveRecord::Schema[8.0].define(version: 2025_01_01_000002) do
        ActiveRecord::Schema[8.0].define(
          # version: 2025_01_01_000003
          version:   2026_12_01_000009 # old .define(version: 1)
        ) do
          create_table "notes", id: :string, force: :cascade do |t|
            t.string "title"
          end
          create_table "instant_record_sync_metadata", id: false, force: :cascade do |t|
            t.string "key", null: false, primary_key: true
            t.text "value"
            t.timestamps
          end
        end
      RUBY
      File.write(schema_path, source)

      expected = 20261201000009
      assert_equal expected, InstantRecord::Compiler::BrowserMigrations.schema_version(root)
      assert_equal expected, InstantRecord::Native::Ship::SchemaSafety.version(root)

      replica = Dev::Replica.new(folder: root, name: "sim", schema: schema_path, synced_tables: %w[notes])
      refute_empty replica.send(:statements, Dev::Replica.sqlite_schema(source, synced_tables: %w[notes]))

      seed_tables = ->(_orig, file, &_block) do
        SQLite3::Database.new(file) do |db|
          db.execute("CREATE TABLE notes (id TEXT PRIMARY KEY, title TEXT)")
          db.execute("CREATE TABLE instant_record_sync_metadata (key TEXT PRIMARY KEY NOT NULL, value TEXT, created_at TEXT, updated_at TEXT)")
        end
      end

      with_singleton_override(Dev::Boot::OnlyReplicas, :building, seed_tables) do
        assert replica.prepare
      end

      db = SQLite3::Database.new(replica.path)
      assert_equal format("%020d", expected), db.get_first_value("SELECT value FROM instant_record_sync_metadata WHERE key = 'schema_version'")
      db.close
      db = nil

      # Omitted version (even with a commented-out define line above) keeps the 20-zero stamp.
      omitted = <<~RUBY
        # ActiveRecord::Schema[8.0].define(version: 2025_01_01_000001) do
        ActiveRecord::Schema[8.0].define do
          create_table "instant_record_sync_metadata", id: false, force: :cascade do |t|
            t.string "key", null: false, primary_key: true
            t.text "value"
            t.timestamps
          end
        end
      RUBY
      File.write(schema_path, omitted)
      assert_nil InstantRecord::Compiler::BrowserMigrations.schema_version(root)
      assert_nil InstantRecord::Native::Ship::SchemaSafety.version(root)

      with_singleton_override(Dev::Boot::OnlyReplicas, :building, seed_tables) do
        assert replica.prepare
      end

      db = SQLite3::Database.new(replica.path)
      assert_equal "00000000000000000000", db.get_first_value("SELECT value FROM instant_record_sync_metadata WHERE key = 'schema_version'")

      # A pre-existing format-1 replica with the same schema text rebuilds to refresh its version stamp.
      normalized = Dev::Replica.sqlite_schema(omitted, synced_tables: %w[notes])
      stale_stamp = Digest::SHA256.hexdigest("1\n#{normalized}")
      db.execute("UPDATE instant_record_sync_metadata SET value = ? WHERE key = ?", [stale_stamp, Dev::Replica::STAMP])
      db.execute("UPDATE instant_record_sync_metadata SET value = ? WHERE key = 'schema_version'", ["00000020250101000001"])
      db.close
      db = nil

      with_singleton_override(Dev::Boot::OnlyReplicas, :building, seed_tables) do
        assert replica.prepare
        refute replica.prepare
      end

      db = SQLite3::Database.new(replica.path)
      assert_equal "00000000000000000000", db.get_first_value("SELECT value FROM instant_record_sync_metadata WHERE key = 'schema_version'")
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

  test "replica prepare and swap rollback remove stale companions before restoring before backup" do
    Dir.mktmpdir do |root|
      schema = File.join(root, "schema.rb")
      File.write(schema, replica_schema(version: "2026_12_01_000001"))
      replica = buildable_replica(folder: root, name: "sim", schema: schema, wal: true)
      assert replica.prepare

      db = SQLite3::Database.new(replica.path)
      db.execute("INSERT INTO notes (id, title) VALUES ('n1', 'from-before')")
      db.execute("PRAGMA wal_checkpoint(TRUNCATE)")

      # Keep a clean checkpointed copy as .before, then produce a real uncheckpointed WAL
      # whose frames would pollute .before if left beside @path during recovery.
      FileUtils.cp(replica.path, "#{replica.path}.before")
      reader = SQLite3::Database.new(replica.path)
      reader.execute("BEGIN")
      reader.execute("SELECT * FROM notes")
      db.execute("INSERT INTO notes (id, title) VALUES ('n2', 'stale-wal-row')")
      stale_wal = File.binread("#{replica.path}-wal")
      stale_shm = File.binread("#{replica.path}-shm")
      reader.execute("ROLLBACK")
      reader.close
      reader = nil
      db.close
      db = nil

      # Simulate a crash between File.rename(@path, before) and File.rename(building, @path):
      # @path is missing, @path.before exists, and stale -wal/-shm/-journal companions remain.
      FileUtils.rm_f(replica.path)
      File.binwrite("#{replica.path}-wal", stale_wal)
      File.binwrite("#{replica.path}-shm", stale_shm)
      File.write("#{replica.path}-journal", "stale-journal")

      refute replica.prepare
      assert File.exist?(replica.path)
      refute File.exist?("#{replica.path}.before")
      %w[-wal -shm -journal].each { |suffix| refute File.exist?("#{replica.path}#{suffix}"), "expected #{suffix} removed before restore" }

      restored = SQLite3::Database.new(replica.path)
      assert_equal [["ok"]], restored.execute("PRAGMA integrity_check")
      assert_equal %w[from-before], restored.execute("SELECT title FROM notes ORDER BY id").flatten
      restored.close
      restored = nil

      # Swap rollback also removes stale companions before renaming .before back to @path.
      File.write(schema, replica_schema(version: "2026_12_01_000002", extra_column: true))
      building = "#{replica.path}.building"
      with_singleton_override(File, :rename, ->(orig, from, to) {
        if from == building && to == replica.path
          File.binwrite("#{replica.path}-wal", stale_wal)
          File.binwrite("#{replica.path}-shm", stale_shm)
          File.write("#{replica.path}-journal", "stale-journal")
          raise Errno::EACCES, "simulated swap failure"
        end

        orig.call(from, to)
      }) do
        error = assert_raises(Dev::Replica::Unreadable) { replica.prepare }
        assert_includes error.message, "simulated swap failure"
      end

      assert File.exist?(replica.path)
      refute File.exist?("#{replica.path}.before")
      %w[-wal -shm -journal].each { |suffix| refute File.exist?("#{replica.path}#{suffix}"), "expected rollback to remove #{suffix}" }

      after_rollback = SQLite3::Database.new(replica.path)
      assert_equal [["ok"]], after_rollback.execute("PRAGMA integrity_check")
      assert_equal %w[from-before], after_rollback.execute("SELECT title FROM notes ORDER BY id").flatten
    ensure
      reader&.close
      db&.close
      restored&.close
      after_rollback&.close
    end
  end

  test "replica configures busy_timeout on SQLite connections opened by raw" do
    Dir.mktmpdir do |root|
      schema = File.join(root, "schema.rb")
      File.write(schema, replica_schema(version: "2026_12_01_000001"))
      replica = buildable_replica(folder: root, name: "sim", schema: schema)

      observed_timeouts = []
      with_singleton_override(SQLite3::Database, :new, ->(orig, *args, **kwargs) {
        conn = orig.call(*args, **kwargs)
        orig_close = conn.method(:close)
        conn.define_singleton_method(:close) do
          observed_timeouts << execute("PRAGMA busy_timeout").flatten.first unless closed?
          orig_close.call
        end
        conn
      }) do
        assert replica.prepare
        refute replica.prepare
      end

      refute_empty observed_timeouts
      assert observed_timeouts.all? { |ms| ms.to_i >= 1000 }, "expected busy_timeout >= 1000 on all raw connections, got #{observed_timeouts.inspect}"
      assert_equal [Dev::Replica::BUSY_TIMEOUT_MS], observed_timeouts.uniq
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
      runtime = Dev::Runtime.new(root: root, folder: root, models: -> { [] }, routes: -> { [] }, reload: ->(_paths) {})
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

  test "runtime normalizes trailing slashes on root without changing relative or symlink roots and matches only app db/schema.rb" do
    Dir.mktmpdir do |base|
      app_dir = File.join(base, "app_root")
      other_dir = File.join(base, "other_root")
      alias_dir = File.join(base, "app_alias")
      FileUtils.mkdir_p([File.join(app_dir, "app/screens"), File.join(app_dir, "lib"), File.join(app_dir, "db"), other_dir])
      File.symlink(app_dir, alias_dir)

      # Trailing slashes are stripped; relative and symlinked roots are not expanded or dereferenced.
      rel_runtime = Dev::Runtime.new(root: "rel_app///", folder: base, models: -> { [] }, routes: -> { [] })
      assert_equal "rel_app", rel_runtime.instance_variable_get(:@root)
      rel_error = RuntimeError.new("boom in rel_app/app/screens/home_screen.rb")
      rel_error.set_backtrace(["rel_app/app/screens/home_screen.rb:3:in 'body'"])
      assert_equal "RuntimeError: boom in app/screens/home_screen.rb\napp/screens/home_screen.rb:3", rel_runtime.describe(rel_error)

      alias_runtime = Dev::Runtime.new(root: "#{alias_dir}/", folder: base, models: -> { [] }, routes: -> { [] })
      assert_equal alias_dir, alias_runtime.instance_variable_get(:@root)
      alias_error = RuntimeError.new("boom in #{alias_dir}/app/screens/home_screen.rb")
      alias_error.set_backtrace(["#{alias_dir}/app/screens/home_screen.rb:5:in 'body'"])
      assert_equal "RuntimeError: boom in app/screens/home_screen.rb\napp/screens/home_screen.rb:5", alias_runtime.describe(alias_error)

      slash_runtime = Dev::Runtime.new(root: "/", folder: base, models: -> { [] }, routes: -> { [] })
      assert_equal "/", slash_runtime.instance_variable_get(:@root)
      slash_error = RuntimeError.new("boom in /app/models/note.rb")
      slash_error.set_backtrace(["/app/models/note.rb:7:in 'boom'"])
      assert_equal "RuntimeError: boom in /app/models/note.rb\napp/models/note.rb:7", slash_runtime.describe(slash_error)

      runtime = Dev::Runtime.new(root: "#{app_dir}///", folder: base, models: -> { [] }, routes: -> { [] }, reload: ->(_paths) {})
      runtime.define_singleton_method(:load_app) { nil }
      runtime.define_singleton_method(:settle_models) { nil }

      error = RuntimeError.new("failed at #{app_dir}/app/screens/home_screen.rb")
      error.set_backtrace(["#{app_dir}/app/screens/home_screen.rb:12:in 'body'"])
      assert_equal "RuntimeError: failed at app/screens/home_screen.rb\napp/screens/home_screen.rb:12", runtime.describe(error)

      lib_error = RuntimeError.new("failed in #{app_dir}/lib/helper.rb")
      lib_error.set_backtrace(["#{app_dir}/lib/helper.rb:4:in 'run'"])
      assert_equal "RuntimeError: failed in lib/helper.rb\nlib/helper.rb:4", runtime.describe(lib_error)

      broken_file = File.join(app_dir, "app/screens/broken_screen.rb")
      File.write(broken_file, "def broken(\n")
      refute runtime.changes([broken_file])
      assert_match(/\ASyntaxError: .*\napp\/screens\/broken_screen\.rb:\d+\z/m, runtime.trouble)
      refute runtime.instance_variable_get(:@serious)
      File.write(broken_file, "class BrokenScreen; end\n")
      assert runtime.changes([broken_file])

      # Unrelated files ending in db/schema.rb do not drop @connected.
      [
        File.join(app_dir, "foo_db/schema.rb"),
        File.join(app_dir, "app/models/db/schema.rb"),
        File.join(other_dir, "db/schema.rb"),
        "foo_db/schema.rb",
        "app/models/db/schema.rb"
      ].each do |unrelated|
        runtime.instance_variable_set(:@connected, "/fake/connected.sqlite3")
        assert runtime.changes([unrelated]), unrelated
        assert_equal "/fake/connected.sqlite3", runtime.instance_variable_get(:@connected), "expected #{unrelated.inspect} not to reset @connected"
      end

      # App's actual db/schema.rb (clean, double-slashed, or relative) resets @connected.
      [
        File.join(app_dir, "db/schema.rb"),
        "#{app_dir}//db/schema.rb",
        "db/schema.rb",
        "./db/schema.rb"
      ].each do |schema_path|
        runtime.instance_variable_set(:@connected, "/fake/connected.sqlite3")
        assert runtime.changes([schema_path]), schema_path
        assert_nil runtime.instance_variable_get(:@connected), "expected #{schema_path.inspect} to reset @connected"
      end
    end
  end

  test "runtime syntax_error handles transient file disappearance and type-change races without wedging serious" do
    Dir.mktmpdir do |root|
      screen = File.join(root, "app/screens/editing_screen.rb")
      FileUtils.mkdir_p(File.dirname(screen))
      File.write(screen, "class EditingScreen; end\n")

      runtime = Dev::Runtime.new(root: root, folder: root, models: -> { [] }, routes: -> { [] }, reload: ->(_paths) {})
      runtime.define_singleton_method(:load_app) { nil }
      runtime.define_singleton_method(:settle_models) { nil }

      [Errno::ENOENT, Errno::EISDIR, Errno::ENOTDIR].each do |race_error|
        with_singleton_override(Prism, :parse_file, ->(_orig, _path) { raise race_error, screen }) do
          assert runtime.changes([screen]), "expected #{race_error} race not to fail changes"
        end
        assert_nil runtime.trouble, "expected nil trouble after #{race_error}"
        refute runtime.instance_variable_get(:@serious), "expected @serious false after #{race_error}"
        assert_empty runtime.instance_variable_get(:@waiting)
      end

      # Non-race permission errors still surface as broken rather than being silently swallowed.
      with_singleton_override(Prism, :parse_file, ->(_orig, _path) { raise Errno::EACCES, screen }) do
        refute runtime.changes([screen])
      end
      assert_match(/Errno::EACCES/, runtime.trouble)
      assert runtime.instance_variable_get(:@serious)
    end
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

  test "server rejects stale, duplicate, and invalid /answer requests without stealing responses" do
    first_received = Queue.new
    allow_second = Queue.new
    second_received = Queue.new
    allow_finish = Queue.new

    server = Dev::Server.new(patience: 5, call: ->(_input, network, &answer) do
      Thread.new do
        first = network.call("GET /first")
        first_received << first
        allow_second.pop
        second = network.call("GET /second")
        second_received << second
        allow_finish.pop
        answer.call("ok" => true, "seen" => [first, second])
      end
    end)
    server.start
    uri = URI(server.url)
    headers = { "Content-Type" => "application/json", Dev::HEADER => "1", Dev::KEY_HEADER => server.key }
    post_json = ->(path, payload) do
      Timeout.timeout(2) do
        reply = Net::HTTP.start(uri.host, uri.port) { |http| http.post(path, JSON.generate(payload), headers) }
        assert_equal "200", reply.code
        JSON.parse(reply.body)
      end
    end

    wants1 = post_json.call("/call", {})
    assert_equal 1, wants1["number"]
    assert_equal "GET /first", wants1["wants"]
    call_id = wants1["call"]

    # Out-of-range, future, missing, and non-integer numbers fail immediately without blocking.
    [0, -1, 2, nil, "abc", { "nested" => 1 }].each do |bad_number|
      rejected = post_json.call("/answer", "call" => call_id, "number" => bad_number, "answer" => "200\nbogus")
      assert_equal false, rejected["ok"], "expected rejection for number=#{bad_number.inspect}"
      assert_kind_of String, rejected["error"]
    end

    # Valid /answer #1 blocks waiting for exchange #2; duplicate #1 must reject immediately and not steal wants #2.
    valid1 = Thread.new { post_json.call("/answer", "call" => call_id, "number" => 1, "answer" => "200\nfirst") }
    assert_equal "200\nfirst", first_received.pop(timeout: 2)

    dup1 = post_json.call("/answer", "call" => call_id, "number" => 1, "answer" => "200\ndup1")
    assert_equal false, dup1["ok"]
    allow_second << true

    wants2 = Timeout.timeout(2) { valid1.value }
    assert_equal 2, wants2["number"]
    assert_equal "GET /second", wants2["wants"]

    # Stale #1 while waiting on #2 must reject immediately without stealing #2's response.
    stale1 = post_json.call("/answer", "call" => call_id, "number" => 1, "answer" => "200\nstale1")
    assert_equal false, stale1["ok"]

    # Valid /answer #2 blocks waiting for final answer; duplicate #2 must reject immediately and not steal final answer.
    valid2 = Thread.new { post_json.call("/answer", "call" => call_id, "number" => 2, "answer" => "200\nsecond") }
    assert_equal "200\nsecond", second_received.pop(timeout: 2)

    dup2 = post_json.call("/answer", "call" => call_id, "number" => 2, "answer" => "200\ndup2")
    assert_equal false, dup2["ok"]
    allow_finish << true

    final = Timeout.timeout(2) { valid2.value }
    assert_equal({ "ok" => true, "seen" => ["200\nfirst", "200\nsecond"] }, final)

    ended = post_json.call("/answer", "call" => call_id, "number" => 2, "answer" => "200\nlate")
    assert_equal({ "ok" => false, "error" => "That call has ended." }, ended)
  ensure
    allow_second&.close
    allow_finish&.close
    server&.stop
  end

  test "server rejects /answer for a timed-out call immediately without blocking" do
    timed_out = Queue.new
    allow_finish = Queue.new

    server = Dev::Server.new(patience: 0.05, call: ->(_input, network, &answer) do
      Thread.new do
        timed_out << network.call("GET /slow")
        allow_finish.pop
        answer.call("ok" => true)
      end
    end)
    server.start
    uri = URI(server.url)
    headers = { "Content-Type" => "application/json", Dev::HEADER => "1", Dev::KEY_HEADER => server.key }

    wants = JSON.parse(Net::HTTP.start(uri.host, uri.port) { |http| http.post("/call", "{}", headers).body })
    assert_equal "0\n", timed_out.pop(timeout: 2)

    late = Timeout.timeout(2) do
      reply = Net::HTTP.start(uri.host, uri.port) do |http|
        http.post("/answer", JSON.generate("call" => wants["call"], "number" => wants["number"], "answer" => "200\nlate"), headers)
      end
      assert_equal "200", reply.code
      JSON.parse(reply.body)
    end
    assert_equal({ "ok" => false, "error" => "That call has ended." }, late)
  ensure
    allow_finish&.close
    server&.stop
  end

  test "server start is idempotent, refuses start after stop, and stop closes idle keep-alive peers and joins threads" do
    peer_thread = Queue.new
    server = Dev::Server.new(call: ->(_input, _network, &answer) do
      peer_thread << Thread.current
      answer.call("ok" => true)
    end)

    t1 = server.start
    t2 = server.start
    assert_same t1, t2
    assert t1.alive?

    uri = URI(server.url)
    socket = TCPSocket.new(uri.host, uri.port)
    body = "{}"
    socket.write("POST /call HTTP/1.1\r\nHost: 127.0.0.1:#{uri.port}\r\n#{Dev::HEADER}: 1\r\n#{Dev::KEY_HEADER}: #{server.key}\r\nContent-Type: application/json\r\nContent-Length: #{body.bytesize}\r\n\r\n#{body}")
    response = Timeout.timeout(2) { socket.readpartial(4096) }
    assert_includes response, "HTTP/1.1 200 OK"
    assert_includes response, '"ok":true'

    worker = peer_thread.pop(timeout: 2)
    assert worker.alive?

    Timeout.timeout(2) { server.stop }

    assert_nil Timeout.timeout(2) { socket.gets }
    refute t1.alive?
    refute worker.alive?
    assert_nil server.start

    unstarted = Dev::Server.new(call: ->(_input, _network, &answer) { answer.call("ok" => true) })
    unstarted.stop
    assert_nil unstarted.start
  ensure
    socket&.close
    server&.stop
    unstarted&.stop
  end

  test "server linearizes SSE hello and offline events under concurrent offline switches" do
    server = Dev::Server.new(call: ->(_input, _network, &answer) { answer.call("ok" => true) })
    # Deterministically flip offline right after the SSE response headers are written
    # (after subscription registration, before the hello event is serialized).
    tcp = server.instance_variable_get(:@socket)
    flipped = false
    tcp.define_singleton_method(:accept) do
      peer = super()
      unless flipped
        flipped = true
        peer.define_singleton_method(:write) do |data|
          written = super(data)
          if data.start_with?("HTTP/1.1 200 OK")
            server.offline = true
          end
          written
        end
      end
      peer
    end
    server.start
    uri = URI(server.url)
    event_request = "GET /events HTTP/1.1\r\nHost: 127.0.0.1:#{uri.port}\r\n#{Dev::HEADER}: 1\r\n#{Dev::KEY_HEADER}: #{server.key}\r\n\r\n"

    socket = TCPSocket.new(uri.host, uri.port)
    socket.write(event_request)
    events = read_sse_events(socket, count: 2)
    assert_equal({ "type" => "hello", "offline" => false }, events[0])
    assert_equal({ "type" => "offline", "on" => true }, events[1])
    socket.close
    socket = nil
    server.stop

    # Stress concurrent alternating offline flips against newly connecting SSE clients
    # on a fresh server so the closed probe socket above cannot race with `server.listening`.
    server = Dev::Server.new(call: ->(_input, _network, &answer) { answer.call("ok" => true) })
    server.start
    uri = URI(server.url)
    event_request = "GET /events HTTP/1.1\r\nHost: 127.0.0.1:#{uri.port}\r\n#{Dev::HEADER}: 1\r\n#{Dev::KEY_HEADER}: #{server.key}\r\n\r\n"
    flips_done = Queue.new
    flipper = Thread.new do
      100.times { |i| server.offline = i.even? }
      flips_done << true
    end

    clients = 12.times.map do
      Thread.new do
        client = TCPSocket.new(uri.host, uri.port)
        client.write(event_request)
        read_sse_events(client, until_type: "done")
      ensure
        client&.close
      end
    end

    assert flips_done.pop(timeout: 5)
    flipper.join
    final_offline = server.offline
    Timeout.timeout(2) { Thread.pass until server.listening == clients.size }
    server.tell("type" => "done")

    clients.each do |thread|
      stream = Timeout.timeout(5) { thread.value }
      hello = stream.first
      assert_equal "hello", hello["type"]
      state = hello["offline"]
      assert_includes [true, false], state
      stream[1..].each do |event|
        next unless event["type"] == "offline"

        refute_equal state, event["on"], "expected strictly alternating offline transition in #{stream.inspect}"
        state = event["on"]
      end
      assert_equal final_offline, state
    end
  ensure
    socket&.close
    server&.stop
    flipper&.join(2)
    clients&.each { |thread| thread.join(2) }
  end

  test "server honors HTTP/1.0 default close, HTTP/1.0 keep-alive, and HTTP/1.1 Connection: close" do
    calls = 0
    server = Dev::Server.new(call: ->(_input, _network, &answer) { calls += 1; answer.call("ok" => true, "n" => calls) })
    server.start
    uri = URI(server.url)
    auth = "Host: 127.0.0.1:#{uri.port}\r\n#{Dev::HEADER}: 1\r\n#{Dev::KEY_HEADER}: #{server.key}\r\nContent-Type: application/json\r\nContent-Length: 2\r\n"

    # HTTP/1.1 with Connection: close closes cleanly with Connection: close header.
    reply_11_close = raw_exchange(uri, "POST /call HTTP/1.1\r\n#{auth}Connection: close\r\n\r\n{}", close_write: false)
    assert_match(/\AHTTP\/1\.1 200 OK\r\n/, reply_11_close)
    assert_includes reply_11_close, "Connection: close\r\n"
    assert_equal({ "ok" => true, "n" => 1 }, JSON.parse(reply_11_close.split("\r\n\r\n", 2).last))

    # Multi-token case-insensitive Connection header with close closes even when keep-alive is also listed.
    reply_multi = raw_exchange(uri, "POST /call HTTP/1.1\r\n#{auth}Connection: Keep-Alive, CLOSE\r\n\r\n{}", close_write: false)
    assert_includes reply_multi, "Connection: close\r\n"
    assert_equal({ "ok" => true, "n" => 2 }, JSON.parse(reply_multi.split("\r\n\r\n", 2).last))

    # Error responses (404 / 400) also honor Connection: close.
    reply_404 = raw_exchange(uri, "POST /missing HTTP/1.1\r\n#{auth}Connection: close\r\n\r\n{}", close_write: false)
    assert_match(/\AHTTP\/1\.1 404 Not Found\r\n/, reply_404)
    assert_includes reply_404, "Connection: close\r\n"

    reply_400 = raw_exchange(uri, "POST /call HTTP/1.1\r\n#{auth}Connection: close\r\n\r\n{{", close_write: false)
    assert_match(/\AHTTP\/1\.1 400 Bad Request\r\n/, reply_400)
    assert_includes reply_400, "Connection: close\r\n"

    # HTTP/1.0 without Connection: keep-alive closes by default.
    reply_10_default = raw_exchange(uri, "POST /call HTTP/1.0\r\n#{auth}\r\n{}", close_write: false)
    assert_match(/\AHTTP\/1\.1 200 OK\r\n/, reply_10_default)
    assert_includes reply_10_default, "Connection: close\r\n"
    assert_equal({ "ok" => true, "n" => 3 }, JSON.parse(reply_10_default.split("\r\n\r\n", 2).last))

    # HTTP/1.0 with Connection: Keep-Alive stays open for a second request, then closes on a plain HTTP/1.0 request.
    socket_10 = TCPSocket.new(uri.host, uri.port)
    socket_10.write("POST /call HTTP/1.0\r\n#{auth}Connection: Keep-Alive\r\n\r\n{}")
    head1, body1 = read_http_response(socket_10)
    assert_match(/\AHTTP\/1\.1 200 OK\r\n/, head1)
    refute_includes head1, "Connection: close\r\n"
    assert_equal({ "ok" => true, "n" => 4 }, JSON.parse(body1))

    socket_10.write("POST /call HTTP/1.0\r\n#{auth}\r\n{}")
    head2, body2 = read_http_response(socket_10)
    assert_includes head2, "Connection: close\r\n"
    assert_equal({ "ok" => true, "n" => 5 }, JSON.parse(body2))
    assert_nil Timeout.timeout(2) { socket_10.gets }

    # HTTP/1.1 without Connection: close remains persistent across requests until Connection: close.
    socket_11 = TCPSocket.new(uri.host, uri.port)
    socket_11.write("POST /call HTTP/1.1\r\n#{auth}\r\n{}")
    head3, body3 = read_http_response(socket_11)
    refute_includes head3, "Connection: close\r\n"
    assert_equal({ "ok" => true, "n" => 6 }, JSON.parse(body3))

    socket_11.write("POST /call HTTP/1.1\r\n#{auth}Connection: close\r\n\r\n{}")
    head4, body4 = read_http_response(socket_11)
    assert_includes head4, "Connection: close\r\n"
    assert_equal({ "ok" => true, "n" => 7 }, JSON.parse(body4))
    assert_nil Timeout.timeout(2) { socket_11.gets }
  ensure
    socket_10&.close
    socket_11&.close
    server&.stop
  end

  test "server isolates drawn callback exceptions and keeps the connection healthy" do
    seen = []
    server = Dev::Server.new(
      call: ->(_input, _network, &answer) { answer.call("ok" => true) },
      drawn: ->(redraw) do
        raise "drawn boom #{redraw}" if redraw == 7

        seen << redraw
      end
    )
    server.start
    uri = URI(server.url)
    base_headers = "Host: 127.0.0.1:#{uri.port}\r\n#{Dev::HEADER}: 1\r\n#{Dev::KEY_HEADER}: #{server.key}\r\nContent-Type: application/json\r\n"

    socket = TCPSocket.new(uri.host, uri.port)
    bad_body = JSON.generate("redraw" => 7)
    socket.write("POST /drawn HTTP/1.1\r\n#{base_headers}Content-Length: #{bad_body.bytesize}\r\n\r\n#{bad_body}")
    head1, body1 = read_http_response(socket)
    assert_match(/\AHTTP\/1\.1 200 OK\r\n/, head1)
    assert_equal({ "ok" => false, "error" => "RuntimeError: drawn boom 7" }, JSON.parse(body1))

    # Non-coercible redraw value is also rescued cleanly on the same persistent connection.
    malformed_body = JSON.generate("redraw" => { "nested" => true })
    socket.write("POST /drawn HTTP/1.1\r\n#{base_headers}Content-Length: #{malformed_body.bytesize}\r\n\r\n#{malformed_body}")
    head2, body2 = read_http_response(socket)
    assert_match(/\AHTTP\/1\.1 200 OK\r\n/, head2)
    parsed2 = JSON.parse(body2)
    assert_equal false, parsed2["ok"]
    assert_match(/\ANoMethodError:/, parsed2["error"])

    # Non-positive or missing redraw values are ignored without invoking @drawn.
    [0, -3, nil].each do |ignored|
      ignored_body = JSON.generate(ignored.nil? ? {} : { "redraw" => ignored })
      socket.write("POST /drawn HTTP/1.1\r\n#{base_headers}Content-Length: #{ignored_body.bytesize}\r\n\r\n#{ignored_body}")
      head_ignored, body_ignored = read_http_response(socket)
      assert_match(/\AHTTP\/1\.1 200 OK\r\n/, head_ignored)
      assert_equal({}, JSON.parse(body_ignored))
    end
    assert_empty seen

    # Subsequent valid /drawn request on the same keep-alive socket succeeds.
    good_body = JSON.generate("redraw" => 8)
    socket.write("POST /drawn HTTP/1.1\r\n#{base_headers}Content-Length: #{good_body.bytesize}\r\n\r\n#{good_body}")
    head3, body3 = read_http_response(socket)
    assert_match(/\AHTTP\/1\.1 200 OK\r\n/, head3)
    assert_equal({}, JSON.parse(body3))
    assert_equal [8], seen
  ensure
    socket&.close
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

  test "command restores previous signal traps and stops its keys thread cleanly when input stays open" do
    signals = %w[INT TERM HUP]
    sentinels = signals.to_h { |name| [name, proc { :sentinel }] }
    originals = signals.to_h { |name| [name, trap(name, sentinels[name])] }

    Dir.mktmpdir do |root|
      reader, writer = IO.pipe
      out = StringIO.new
      listener = TCPServer.new("127.0.0.1", 0)
      answered = Thread.new do
        loop do
          peer = listener.accept
          peer.gets
          peer.write("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
          peer.close
        end
      rescue IOError
        nil
      end

      done_file = File.join(root, "switched")
      switched_to = nil
      writer.write("o\n")
      writer.flush

      engine = [RbConfig.ruby, "-e", "deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5; sleep 0.01 until File.exist?(#{done_file.inspect}) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline"]
      command = Dev::Command.new(root: root, port: listener.addr[1], out: out, input: reader, server: ["false"], engine: engine)
      spawned_keys_thread = nil
      command.define_singleton_method(:keys) do
        spawned_keys_thread = super()
      end

      status = with_singleton_override(Dev::Command, :switch, ->(_orig, _root, offline:) {
        switched_to = offline
        File.write(done_file, "1")
        { "offline" => offline }
      }) do
        Timeout.timeout(5) { command.run }
      end
      assert_equal 0, status
      assert_equal true, switched_to
      assert_includes out.string, "Offline: the app has no network."
      assert spawned_keys_thread
      refute spawned_keys_thread.alive?
      refute reader.closed?

      signals.each do |name|
        current = trap(name, sentinels[name])
        assert_same sentinels[name], current, "expected #{name} trap to be restored"
      end

      Dev.announce(root, url: "http://127.0.0.1:1", key: "k")
      assert_raises(ArgumentError) do
        Dev::Command.new(root: root, port: listener.addr[1], out: out, input: reader, server: ["false"], engine: ["true"]).run
      end
      signals.each do |name|
        current = trap(name, sentinels[name])
        assert_same sentinels[name], current, "expected #{name} trap to remain intact after early ArgumentError"
      end
    ensure
      Dev.withdraw(root) if root
      listener&.close
      answered&.kill
      reader&.close
      writer&.close
    end
  ensure
    originals&.each { |name, handler| trap(name, handler) }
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

  test "Command.switch validates running state, handles HTTP and JSON errors, and requires a Hash reply" do
    Dir.mktmpdir do |root|
      bad_states = [
        nil,
        "not-a-hash",
        {},
        { "url" => "http://127.0.0.1:4000" },
        { "key" => "k" },
        { "url" => 123, "key" => "k" },
        { "url" => "", "key" => "k" },
        { "url" => "http://127.0.0.1:4000", "key" => "" },
        { "url" => "http://127.0.0.1:4000", "key" => "bad\r\nkey" },
        { "url" => "http://127.0.0.1:4000", "key" => "bad\0key" },
        { "url" => "x", "key" => "k" },
        { "url" => "https://127.0.0.1:4000", "key" => "k" },
        { "url" => "http://bad host", "key" => "k" },
        { "url" => "http://127.0.0.1:0", "key" => "k" },
        { "url" => "http://127.0.0.1:99999", "key" => "k" }
      ]
      bad_states.each do |state|
        with_singleton_override(Dev, :running, ->(_orig, _root) { state }) do
          assert_nil Dev::Command.switch(root, offline: true), state.inspect
        end
      end

      responses = Queue.new
      request_lines = []
      server = TCPServer.new("127.0.0.1", 0)
      url = "http://127.0.0.1:#{server.addr[1]}"
      responder = Thread.new do
        loop do
          peer = server.accept
          begin
            first = peer.gets
            request_lines << first if first
            while (line = peer.gets)
              break if line == "\r\n" || line == "\n"
            end
            raw = responses.pop
            peer.write(raw) if raw
          ensure
            peer.close
          end
        end
      rescue IOError
        nil
      end

      with_singleton_override(Dev, :running, ->(_orig, _root) { { "url" => "#{url}/", "key" => "k" } }) do
        # Valid JSON Hash reply succeeds and normalizes trailing slashes before /switch.
        ok_body = JSON.generate("offline" => true, "listening" => 0)
        responses << "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: #{ok_body.bytesize}\r\nConnection: close\r\n\r\n#{ok_body}"
        assert_equal({ "offline" => true, "listening" => 0 }, Dev::Command.switch(root, offline: true))
        assert_match(%r{\APOST /switch HTTP/1\.1\r\n\z}, request_lines.last)

        # Invalid JSON, non-Hash JSON replies, non-2xx HTTP responses, malformed HTTP, and premature EOF all return nil.
        [
          "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 7\r\nConnection: close\r\n\r\n{broken",
          "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n[]",
          "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 4\r\nConnection: close\r\n\r\ntrue",
          "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 4\r\nConnection: close\r\n\r\nnull",
          "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 3\r\nConnection: close\r\n\r\n123",
          "HTTP/1.1 500 Internal Server Error\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}",
          "NOT AN HTTP RESPONSE\r\n\r\n",
          nil
        ].each do |raw|
          responses << raw
          assert_nil Dev::Command.switch(root, offline: true), raw.inspect
        end
      end
    ensure
      server&.close
      responder&.kill
      responder&.join(1)
    end
  end

  test "Command#watch returns cleanly on empty children and rescues Errno::ECHILD" do
    Dir.mktmpdir do |root|
      out = StringIO.new
      command = Dev::Command.new(root: root, port: 3000, out: out, input: StringIO.new)

      # Empty @children returns 0 immediately without calling Process.wait2.
      assert_equal 0, command.send(:watch)

      # Non-empty @children encountering Errno::ECHILD clears @children and returns 1.
      command.instance_variable_set(:@children, { 999_999 => "The development engine" })
      with_singleton_override(Process, :wait2, ->(_orig, *_args) { raise Errno::ECHILD }) do
        assert_equal 1, command.send(:watch)
      end
      assert_empty command.instance_variable_get(:@children)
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
      version = InstantRecord::Compiler::BrowserMigrations.schema_version_from_source(text).to_s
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

  def read_http_response(socket, timeout: 2)
    Timeout.timeout(timeout) do
      head = +""
      while (line = socket.gets("\n"))
        head << line
        break if line == "\r\n" || line == "\n"
      end
      length = head[/^Content-Length:\s*(\d+)\r?\n/i, 1].to_i
      body = length.positive? ? socket.read(length) : ""
      [head, body]
    end
  end

  def read_sse_events(socket, count: nil, until_type: nil, timeout: 5)
    Timeout.timeout(timeout) do
      while (line = socket.gets("\n"))
        break if line == "\r\n" || line == "\n"
      end
      events = []
      while (line = socket.gets("\n"))
        next unless line.start_with?("data: ")

        event = JSON.parse(line.delete_prefix("data: "))
        events << event
        break if count && events.size >= count
        break if until_type && event["type"] == until_type
      end
      events
    end
  end
end
