require "test_helper"
require "instant_record/try"
require "net/http"
require "socket"
require "stringio"
require "tmpdir"

class TryTest < ActiveSupport::TestCase
  Try = InstantRecord::Try

  setup do
    @dir = File.realpath(Dir.mktmpdir("try"))
    @saved = ENV["XDG_CACHE_HOME"]
    ENV["XDG_CACHE_HOME"] = File.join(@dir, "cache")
    @site = File.join(@dir, "site")
    FileUtils.mkdir_p(File.join(@site, "assets"))
    File.write(File.join(@site, "index.html"), "<p>shell</p>")
    File.binwrite(File.join(@site, "app-1.wasm"), "\0asm")
    File.write(File.join(@site, "app-1.wasm.br"), "packed")
    File.write(File.join(@dir, "secret.txt"), "secret")
  end

  teardown do
    ENV["XDG_CACHE_HOME"] = @saved
    @server&.close
    @thread&.join(1)
    FileUtils.remove_entry(@dir)
  end

  test "a site is packed the same twice, without its compressed copies, and opened from the archive offline" do
    one = Try.pack(site: @site, out: File.join(@dir, "my files/one.tar.gz"))
    two = Try.pack(site: @site, out: File.join(@dir, "two.tar.gz"))
    assert_equal File.binread(one), File.binread(two)

    ENV["INSTANT_RECORD_TOOLCHAIN_OFFLINE"] = "1"
    folder = Try.folder(archive: one)
    assert_equal "<p>shell</p>", File.read(File.join(folder, "index.html"))
    assert_equal "\0asm".b, File.binread(File.join(folder, "app-1.wasm"))
    refute File.exist?(File.join(folder, "app-1.wasm.br"))
  ensure
    ENV.delete("INSTANT_RECORD_TOOLCHAIN_OFFLINE")
  end

  test "an archive of another digest, a broken one, a missing one and a folder that is no site are refused" do
    archive = Try.pack(site: @site, out: File.join(@dir, "one.tar.gz"))
    assert_raises(InstantRecord::Compiler::PinnedArchive::Error) { Try.folder(archive: archive, sha256: "0" * 64) }
    File.binwrite(archive, File.binread(archive, 60))
    assert_raises(Try::Error) { Try.folder(archive: archive) }
    assert_raises(Try::Error) { Try.folder(archive: File.join(@dir, "none.tar.gz")) }
    assert_raises(Try::Error) { Try.folder(site: @dir) }
    assert_raises(Try::Error) { Try.folder(archive: archive, sha256: "xyz") }
  end

  test "until the archive is published, the message says what to name" do
    assert_nil Try::ARCHIVE_SHA256
    error = assert_raises(Try::Error) { Try.folder }
    assert_includes error.message, "not published yet"
    assert_includes error.message, "ARCHIVE="
  end

  test "an archive that leaves its folder or holds a link is refused and nothing is kept" do
    { "../out.txt" => nil, "link" => "/etc/hosts" }.each do |name, target|
      archive = File.join(@dir, "bad.tar.gz")
      Zlib::GzipWriter.open(archive) do |gzip|
        Gem::Package::TarWriter.new(gzip) do |tar|
          target ? tar.add_symlink(name, target, 0o644) : tar.add_file_simple(name, 0o644, 1) { |entry| entry.write("x") }
        end
      end
      assert_raises(Try::Error) { Try.folder(archive: archive) }
      refute File.exist?(File.join(@dir, "cache/instant_record/try/out.txt"))
      assert_empty Dir.glob(File.join(@dir, "cache/instant_record/try/try-*"))
    end
  end

  test "a tar that ends early, a name like a home and a port that is none are said" do
    whole = Try.pack(site: @site, out: File.join(@dir, "one.tar.gz"))
    tar = Zlib::GzipReader.open(whole, &:read)
    cut = File.join(@dir, "cut.tar.gz")
    Zlib::GzipWriter.open(cut) { |gzip| gzip.write(tar[0, 700]) }
    Zlib::GzipWriter.open(home = File.join(@dir, "home.tar.gz")) do |gzip|
      Gem::Package::TarWriter.new(gzip) { |out| out.add_file_simple("~nouser/x", 0o644, 1) { |entry| entry.write("x") } }
    end
    [cut, home].each { |archive| assert_raises(Try::Error) { Try.folder(archive: archive) } }
    [-1, 70_000].each { |port| assert_raises(Try::Error) { Try.run(site: @site, port: port, open: false) } }
    long = File.join(@site, "x" * 150)
    File.write(long, "x")
    assert_raises(Try::Error) { Try.pack(site: @site, out: File.join(@dir, "long.tar.gz")) }
  end

  test "files come with their type, a page gets the shell, and a missing file does not" do
    serve
    wasm = get("/app-1.wasm")
    assert_equal ["200", "application/wasm", "\0asm".b], [wasm.code, wasm["content-type"], wasm.body.b]
    assert_equal "<p>shell</p>", get("/todos/1?x=1", "Accept" => "text/html").body
    %w[/ /email].each { |path| assert_equal "<p>shell</p>", get(path, "Accept" => "*/*").body, path }
    assert_equal "404", get("/assets/none.js").code
    assert_equal "", Net::HTTP.start("127.0.0.1", @server.port) { |http| http.head("/app-1.wasm") }.body.to_s
  end

  test "sync is not answered, other methods and other hosts are refused, and no path leaves the folder" do
    serve
    assert_equal "", raw("/instant_record/bootstrap")
    assert_equal "", raw("/instant_record")
    # Closing before reading the POST body can yield RST instead of FIN on macOS loopback.
    assert_raises(EOFError, Errno::ECONNRESET) { Net::HTTP.post(URI("#{@server.url}instant_record/mutations"), "{}") }
    assert_equal "405", Net::HTTP.post(URI("#{@server.url}index.html"), "{}").code
    assert_equal "403", get("/index.html", "Host" => "evil.example").code
    File.symlink(File.join(@dir, "secret.txt"), File.join(@site, "assets/out"))
    ["/../secret.txt", "/%2e%2e/secret.txt", "/assets/%2e%2e/%2e%2e/secret.txt", "/assets/out", "/%00", "/%zz"].each do |path|
      response = raw(path)
      refute_includes response, "secret"
      assert_match(/\AHTTP\/1\.1 40[04]/, response, path)
    end
  end

  test "answered POSTs drain cleanly without resetting the connection, and half-open clients get EOF immediately" do
    serve
    headers = { "Content-Type" => "application/json" }
    50.times do |i|
      body = i.even? ? "{}" : ("x" * 200_000)
      response = Net::HTTP.post(URI("#{@server.url}index.html"), body, headers)
      assert_equal "405", response.code
      assert_equal "GET and HEAD only\n", response.body
    end

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    5.times do
      response = raw("/index.html")
      assert_match(/\AHTTP\/1\.1 200 OK\r\n/, response)
      assert_includes response, "<p>shell</p>"
    end
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    assert_operator elapsed, :<, 0.4, "half-open raw requests stalled waiting for drain (#{elapsed.round(3)}s)"
  end

  test "a port in use gives way to a free one, on this machine only" do
    taken = TCPServer.new("127.0.0.1", 0)
    @server = Try::Server.new(root: @site, port: taken.addr[1])
    refute_equal taken.addr[1], @server.port
    assert_equal "127.0.0.1", @server.instance_variable_get(:@socket).addr[3]
  ensure
    taken&.close
  end

  private

  def serve
    @server = Try::Server.new(root: @site, port: 0)
    @thread = Thread.new { @server.run }
  end

  def get(path, headers = {})
    Net::HTTP.start("127.0.0.1", @server.port) { |http| http.get(path, headers) }
  end

  def raw(path)
    TCPSocket.open("127.0.0.1", @server.port) do |socket|
      socket.write("GET #{path} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
      socket.read
    end
  end
end
