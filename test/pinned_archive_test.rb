require "test_helper"
require "instant_record/compiler/pinned_archive"
require "open3"
require "socket"
require "stringio"
require "tmpdir"

class PinnedArchiveTest < ActiveSupport::TestCase
  PinnedArchive = InstantRecord::Compiler::PinnedArchive

  setup do
    @dir = File.realpath(Dir.mktmpdir("pinned"))
    @root = File.join(@dir, "cache")
    source = File.join(@dir, "tools-1.0")
    FileUtils.mkdir_p(File.join(source, "bin"))
    File.write(File.join(source, "bin/clang-23"), "#!/bin/sh\n")
    File.chmod(0o755, File.join(source, "bin/clang-23"))
    File.symlink("clang-23", File.join(source, "bin/clang"))
    File.write(File.join(source, "extra"), "not needed")
    @archive = File.join(@dir, "tools-1.0.tar.gz")
    assert system("tar", "-czf", @archive, "-C", @dir, "tools-1.0")
    @sha256 = Digest::SHA256.file(@archive).hexdigest
    @saved = %w[INSTANT_RECORD_TOOLCHAIN_MIRROR INSTANT_RECORD_TOOLCHAIN_OFFLINE].to_h { |name| [name, ENV.delete(name)] }
  end

  teardown do
    @saved.each { |name, value| ENV[name] = value }
    @server&.close
    FileUtils.remove_entry(@dir)
  end

  test "a local archive is unpacked once, without its top folder, with links and only the members asked for" do
    archive = local(members: ["bin"])
    refute archive.present?
    path = archive.ensure!
    assert File.executable?(File.join(path, "bin/clang"))
    refute File.exist?(File.join(path, "extra"))

    File.delete(@archive)
    assert_equal path, archive.ensure!
  end

  test "an unpacked tree that was cut short or changed is fetched again" do
    archive = local
    path = archive.ensure!
    File.delete(File.join(path, "extra"))
    refute archive.present?
    archive.ensure!
    assert File.file?(File.join(path, "extra"))
    File.chmod(0o644, File.join(path, "bin/clang-23"))
    refute archive.present?
  end

  test "a cache others can write is refused" do
    FileUtils.mkdir_p(@root)
    File.chmod(0o777, @root)
    assert_match(/can be written by others/, assert_raises(PinnedArchive::Error) { local.ensure! }.message)
  end

  test "nor is what others may have put there used" do
    local.ensure!
    File.chmod(0o777, @root)
    assert_raises(PinnedArchive::Error) { local.ensure! }
  end

  test "a file named by path is read whatever the mirror says, and whatever its name holds" do
    ENV["INSTANT_RECORD_TOOLCHAIN_MIRROR"] = "http://example.invalid"
    odd = File.join(@dir, "a [b]?#%.tar.gz")
    FileUtils.cp(@archive, odd)
    path = PinnedArchive.new(name: "tools", file: odd, sha256: @sha256, root: @root) { |archive, tree| FileUtils.cp(archive, tree) }.ensure!
    assert File.file?(File.join(path, File.basename(odd)))
  end

  test "a download follows a redirect and makes no second request" do
    requests = serve do |path|
      path == "/tools-1.0.tar.gz" ? "HTTP/1.1 302 Found\r\nLocation: /real\r\nContent-Length: 0\r\n\r\n" : ok(File.binread(@archive))
    end
    archive = pinned("#{@url}/tools-1.0.tar.gz")
    2.times { assert File.file?(File.join(archive.ensure!, "extra")) }
    assert_equal ["/tools-1.0.tar.gz", "/real"], requests
  end

  test "a corrupt download is refused with both digests and leaves nothing" do
    serve { ok(File.binread(@archive).reverse) }
    error = assert_raises(PinnedArchive::Error) { pinned("#{@url}/tools-1.0.tar.gz").ensure! }
    assert_includes error.message, @sha256
    assert_includes error.message, Digest::SHA256.hexdigest(File.binread(@archive).reverse)
    assert_empty Dir.children(@root).reject { |name| name.end_with?(".lock") }
  end

  test "a download that stops early leaves nothing" do
    serve { "HTTP/1.1 200 OK\r\nContent-Length: #{File.size(@archive)}\r\n\r\n#{File.binread(@archive, 40)}" }
    assert_raises(PinnedArchive::Error) { pinned("#{@url}/tools-1.0.tar.gz").ensure! }
    assert_empty Dir.children(@root).reject { |name| name.end_with?(".lock") }
  end

  test "an answer with a wrong length says what to do and leaves nothing" do
    serve { "HTTP/1.1 200 OK\r\nContent-Length: abc\r\nConnection: close\r\n\r\nhello" }
    error = assert_raises(PinnedArchive::Error) { pinned("#{@url}/tools-1.0.tar.gz").ensure! }
    assert_includes error.message, "wrong Content-Length format"
    assert_includes error.message, "setup-command"
    assert_empty Dir.children(@root).reject { |name| name.end_with?(".lock") }
  end

  test "offline names the reason, the mirror and the command" do
    refused = TCPServer.new("127.0.0.1", 0).then { |server| server.addr[1].tap { server.close } }
    error = assert_raises(PinnedArchive::Error) { pinned("http://127.0.0.1:#{refused}/tools-1.0.tar.gz").ensure! }
    assert_includes error.message, "setup-command"
    assert_includes error.message, "INSTANT_RECORD_TOOLCHAIN_MIRROR"

    ENV["INSTANT_RECORD_TOOLCHAIN_OFFLINE"] = "1"
    error = assert_raises(PinnedArchive::Error) { pinned("https://example.invalid/tools-1.0.tar.gz").ensure! }
    assert_includes error.message, "INSTANT_RECORD_TOOLCHAIN_OFFLINE is set"
  end

  test "a mirror folder serves offline, and a missing file in it says so" do
    ENV["INSTANT_RECORD_TOOLCHAIN_OFFLINE"] = "1"
    ENV["INSTANT_RECORD_TOOLCHAIN_MIRROR"] = @dir
    assert File.directory?(pinned("https://example.invalid/tools-1.0.tar.gz").ensure!)
    error = assert_raises(PinnedArchive::Error) { pinned("https://example.invalid/other.tar.gz", sha256: "0" * 64).ensure! }
    assert_includes error.message, File.join(@dir, "other.tar.gz")
  end

  test "http to another machine is refused, also by redirect" do
    assert_raises(PinnedArchive::Error) { pinned("http://example.invalid/tools-1.0.tar.gz").ensure! }
    serve { "HTTP/1.1 302 Found\r\nLocation: http://example.invalid/tools-1.0.tar.gz\r\nContent-Length: 0\r\n\r\n" }
    error = assert_raises(PinnedArchive::Error) { pinned("#{@url}/tools-1.0.tar.gz").ensure! }
    assert_includes error.message, "https only"
  end

  test "a folder a stopped unpack left is replaced" do
    archive = local
    FileUtils.mkdir_p(archive.path)
    File.write(File.join(archive.path, "half"), "")
    refute archive.present?
    archive.ensure!
    refute File.exist?(File.join(archive.path, "half"))
  end

  test "two processes unpack once" do
    requests = serve { ok(File.binread(@archive)) }
    script = <<~RUBY
      require "instant_record/compiler/pinned_archive"
      InstantRecord::Compiler::PinnedArchive.new(name: "tools", url: #{"#{@url}/tools-1.0.tar.gz".inspect}, sha256: #{@sha256.inspect}, root: #{@root.inspect}, out: $stdout).ensure!
    RUBY
    runs = Array.new(2) { Thread.new { Open3.capture2e({ "RUBYOPT" => nil }, RbConfig.ruby, "-I#{File.expand_path("../lib", __dir__)}", "-e", script) } }.map(&:value)
    runs.each { |output, status| assert status.success?, output }
    assert_equal 1, requests.size
  end

  test "an archive with no digest is not taken" do
    assert_raises(ArgumentError) { pinned("https://example.invalid/x.tar.gz", sha256: nil) }
  end

  private

  def pinned(url, sha256: @sha256, members: nil)
    PinnedArchive.new(name: "tools", url: url, sha256: sha256, root: @root, members: members, command: "setup-command", out: StringIO.new)
  end

  def local(members: nil)
    PinnedArchive.new(name: "tools", file: @archive, sha256: @sha256, root: @root, members: members)
  end

  def ok(body) = "HTTP/1.1 200 OK\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n".b + body

  def serve
    @server&.close
    @server = TCPServer.new("127.0.0.1", 0)
    @url = "http://127.0.0.1:#{@server.addr[1]}"
    requests = []
    server = @server
    Thread.new do
      while (client = server.accept)
        path = client.gets.split(" ")[1]
        nil while client.gets != "\r\n"
        requests << path
        client.write(yield(path))
        client.close
      end
    rescue IOError, SystemCallError
      nil
    end
    requests
  end
end
