require "test_helper"
require "stringio"
require "timeout"
require "tmpdir"
require "instant_record/native/dev/command"
require "instant_record/native/dev/parity"
require "instant_record/native/dev/replica"
require "instant_record/native/dev/runner"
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

  def raw_exchange(uri, raw, close_write: true, timeout: 2)
    socket = TCPSocket.new(uri.host, uri.port)
    socket.write(raw)
    socket.close_write if close_write
    Timeout.timeout(timeout) { socket.read }
  ensure
    socket&.close
  end
end
