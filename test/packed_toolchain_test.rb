require "test_helper"
require "instant_record/compiler"
require "stringio"
require "tmpdir"

class PackedToolchainTest < ActiveSupport::TestCase
  Toolchain = InstantRecord::Compiler::Toolchain
  PackedToolchain = InstantRecord::Compiler::PackedToolchain
  BuildError = InstantRecord::Compiler::BuildError
  NAMES = %w[INSTANT_RECORD_TOOLCHAIN INSTANT_RECORD_TOOLCHAIN_MIRROR INSTANT_RECORD_TOOLCHAIN_OFFLINE XDG_CACHE_HOME].freeze

  setup do
    @dir = File.realpath(Dir.mktmpdir("packed-toolchain"))
    @saved = NAMES.to_h { |name| [name, ENV.delete(name)] }
    ENV["XDG_CACHE_HOME"] = File.join(@dir, "cache")
    @gem, @digest = write_gem
    @archive = File.join(@dir, "instant_record-toolchain-0.1.0-arm64-darwin.tar.gz")
    assert system("tar", "-czf", @archive, "-C", File.dirname(@gem), "toolchain")
    @lock = { "version" => "0.1.0", "platforms" => { "arm64-darwin" => { "archive" => Digest::SHA256.file(@archive).hexdigest, "digest" => @digest, "published" => true } } }
  end

  teardown do
    @saved.each { |name, value| ENV[name] = value }
    FileUtils.remove_entry(@dir)
  end

  test "the checked-in lock and package have one version, and pins are digests" do
    require "instant_record/compiler/toolchain_package"
    lock = PackedToolchain.lock
    assert_equal InstantRecord::Compiler::ToolchainPackage::VERSION, lock["version"]
    assert_operator lock["platforms"].size, :>, 0
    lock["platforms"].each_value { |pin| %w[archive digest].each { |name| assert_match(/\A[0-9a-f]{64}\z/, pin.fetch(name)) } }
  end

  test "a pinned toolchain names every tool, and a cache of its own" do
    toolchain = find
    assert_equal File.join(@gem, "spinel"), toolchain["SPINEL_HOME"]
    assert_includes toolchain["CACHE"], @digest[0, 16]
    assert_equal({ "source" => "fetched", "version" => "0.1.0", "digest" => @digest }, toolchain.identity)
  end

  test "nothing is fetched by looking, and the first that asks fetches once, for all apps" do
    assert_nil PackedToolchain.find(lock: @lock, platform: "arm64-darwin")
    ENV["INSTANT_RECORD_TOOLCHAIN_OFFLINE"] = "1"
    message = assert_raises(BuildError) { PackedToolchain.fetch(lock: @lock, platform: "arm64-darwin") }.message
    assert_match(%r{could not be fetched from https://github.com/.*/toolchain-0.1.0/instant_record-toolchain-0.1.0-arm64-darwin.tar.gz}, message)

    ENV["INSTANT_RECORD_TOOLCHAIN_MIRROR"] = @dir
    fetched = PackedToolchain.fetch(lock: @lock, platform: "arm64-darwin")
    assert_empty fetched.altered
    fetched.check!
    assert fetched.dir.start_with?(File.join(@dir, "cache"))
    File.delete(@archive)
    ENV.delete("INSTANT_RECORD_TOOLCHAIN_MIRROR")
    assert_equal fetched.dir, PackedToolchain.find(lock: @lock, platform: "arm64-darwin").dir
    assert_equal fetched.dir, PackedToolchain.fetch(lock: @lock, platform: "arm64-darwin").dir
  end

  test "one that is not published is taken from a file or a mirror, and the network is not asked" do
    lock = @lock.merge("platforms" => { "arm64-darwin" => @lock["platforms"]["arm64-darwin"].merge("published" => false) })
    message = assert_raises(Toolchain::Missing) { PackedToolchain.fetch(lock: lock, platform: "arm64-darwin") }.message
    assert_match(/not published yet.*FILE=instant_record-toolchain-0.1.0-arm64-darwin.tar.gz.*toolchain.env/, message)
    assert_equal @digest, PackedToolchain.fetch(lock: lock, platform: "arm64-darwin", file: @archive).identity["digest"]
    assert PackedToolchain.fetch(lock: lock, platform: "arm64-darwin")
  end

  test "what a compile writes beside the tools does not have them fetched again, and a tool that is gone is named" do
    toolchain = PackedToolchain.fetch(lock: @lock, platform: "arm64-darwin", file: @archive)
    FileUtils.mkdir_p(File.join(toolchain.dir, "spinel/packages/json/build"))
    File.write(File.join(toolchain.dir, "spinel/packages/json/build/a.o"), "o")
    again = PackedToolchain.find(lock: @lock, platform: "arm64-darwin")
    again.check!
    File.delete(File.join(toolchain.dir, "bin/roundhouse"))
    assert_match(/bin\/roundhouse is missing.*Remove .* and run/, assert_raises(PackedToolchain::Refused) { again.check! }.message)
  end

  test "a cache that others can write is refused also when the tools are there" do
    toolchain = PackedToolchain.fetch(lock: @lock, platform: "arm64-darwin", file: @archive)
    File.chmod(0o777, File.dirname(toolchain.dir))
    assert_match(/can be written by others/, assert_raises(BuildError) { PackedToolchain.find(lock: @lock, platform: "arm64-darwin") }.message)
  end

  test "a file that is given is the one that is used, and puts a damaged one right" do
    toolchain = PackedToolchain.fetch(lock: @lock, platform: "arm64-darwin", file: @archive)
    File.delete(File.join(toolchain.dir, "bin/roundhouse"))
    assert_raises(BuildError) { PackedToolchain.fetch(lock: @lock, platform: "arm64-darwin", file: "/nope.tar.gz") }
    PackedToolchain.fetch(lock: @lock, platform: "arm64-darwin", file: @archive).check!
  end

  test "an archive with other bytes is not unpacked" do
    File.write(@archive, "x", mode: "a")
    message = assert_raises(BuildError) { PackedToolchain.fetch(lock: @lock, platform: "arm64-darwin", file: @archive) }.message
    assert_match(/is not the pinned toolchain/, message)
    assert_nil PackedToolchain.find(lock: @lock, platform: "arm64-darwin")
  end

  test "a platform with no tools, another platform, another version and another digest are refused, and say why" do
    assert_match(/No tools are packed for x86_64-linux.*toolchain.env/, assert_raises(Toolchain::Missing) { PackedToolchain.fetch(lock: @lock, platform: "x86_64-linux") }.message)
    assert_nil PackedToolchain.find(lock: @lock, platform: "x86_64-linux")
    assert_refused(/is for arm64-darwin, and this machine is x86_64-linux/, platform: "x86_64-linux")
    assert_refused(/is pinned to 0.2.0/, lock: @lock.merge("version" => "0.2.0"))
    other = { "arm64-darwin" => @lock["platforms"]["arm64-darwin"].merge("digest" => "a" * 64) }
    assert_refused(/has the digest #{@digest}, and instant_record .* is pinned to 0.1.0, #{"a" * 64}/, lock: @lock.merge("platforms" => other))
  end

  test "a machine's platform leaves out the version of its system and keeps musl" do
    { "arm64-darwin-27" => "arm64-darwin", "x86_64-linux" => "x86_64-linux", "x86_64-linux-gnu" => "x86_64-linux", "x86_64-linux-musl" => "x86_64-linux-musl" }.each do |name, expected|
      assert_equal expected, PackedToolchain.platform(Gem::Platform.new(name)), name
    end
  end

  test "a browser build with the packed tools and no SDK stops offline before it compiles anything" do
    ENV["INSTANT_RECORD_TOOLCHAIN_OFFLINE"] = "1"
    build = InstantRecord::Compiler::WasmBuild.new(workspace: File.join(@dir, "work"), gem_root: InstantRecord::Compiler.gem_root, toolchain: find, out: StringIO.new)
    build.define_singleton_method(:emit_tree) { |**| flunk "compiled" }
    error = assert_raises(BuildError) { build.run }
    assert_match(/could not be fetched.*setup/m, error.message)
  end

  test "parity tests pass over the example and take the packed tools" do
    require "instant_record/testing"
    root = Pathname(File.join(@dir, "app"))
    FileUtils.mkdir_p(root.join("config"))
    File.write(root.join("config/instant_record_toolchain.env"), "TOOLS=/path/to/a/working/folder\nSPINEL_HOME=$TOOLS/spinel\n")
    home, ENV["HOME"] = ENV["HOME"], @dir
    toolchain = find
    stub_singleton(PackedToolchain, :find, -> { toolchain }) do
      assert_same toolchain, InstantRecord::Testing.send(:find_toolchain, nil, [root])
    end
  ensure
    ENV["HOME"] = home
  end

  test "a list changed after the build is refused, and so is one that cannot be read" do
    file = File.join(@gem, "toolchain.json")
    File.write(file, File.read(file).sub("sqlite/sqlite3.c", "sqlite/sqlite3.d"))
    assert_refused(/was changed/)
    File.write(file, "{")
    assert_refused(/cannot be read/)
  end

  test "a changed compiler stops a build, a changed file fails the doctor by name, and a umask does neither" do
    toolchain = find
    toolchain.check!
    Dir.glob("#{@gem}/**/*").each { |path| File.chmod(File.stat(path).mode & 0o700, path) }
    toolchain.check!
    assert_empty toolchain.altered

    path = File.join(@gem, "sqlite/sqlite3.c")
    File.write(path, File.read(path).tr("q", "p"))
    toolchain.check!
    report = toolchain.doctor(target: :native)
    refute report.ok?
    assert_includes report.to_s, "sqlite/sqlite3.c has other bytes"

    File.write(File.join(@gem, "spinel/bin/spinel"), "x" * File.size(File.join(@gem, "spinel/bin/spinel")))
    error = assert_raises(PackedToolchain::Refused) { toolchain.check! }
    assert_includes error.message, "spinel/bin/spinel has other bytes"
  end

  test "the SDK is fetched when a build asks, and not when the doctor looks" do
    mirror = File.join(@dir, "mirror")
    FileUtils.mkdir_p(mirror)
    FileUtils.cp(File.join(@dir, "sdk-1.tar.gz"), mirror)
    toolchain = find
    assert_includes toolchain.doctor(target: :wasm).to_s, "not fetched yet: run"
    refute File.exist?(toolchain["WASI_SDK"])

    ENV["INSTANT_RECORD_TOOLCHAIN_OFFLINE"] = "1"
    error = assert_raises(BuildError) { toolchain.fetch("WASI_SDK") }
    assert_includes error.message, ":setup"
    ENV["INSTANT_RECORD_TOOLCHAIN_MIRROR"] = mirror
    assert_equal toolchain["WASI_SDK"], toolchain.fetch("WASI_SDK")
    assert File.executable?(toolchain.join("WASI_SDK", "bin/clang"))
  end

  test "the order: the one given, the environment, a filled file, the packed tools, a message" do
    env = write_env("mine.env", "SPINEL_HOME=/opt/spinel\n")
    other = write_env("other.env", "SPINEL_HOME=/opt/other\n")
    stub_singleton(PackedToolchain, :find, -> { :packed }) do
      assert_equal env, Toolchain.resolve(given: env, files: [other]).path
      ENV["INSTANT_RECORD_TOOLCHAIN"] = env
      assert_equal env, Toolchain.resolve(files: [other]).path
      ENV["INSTANT_RECORD_TOOLCHAIN"] = "/no/such.env"
      error = assert_raises(Toolchain::Missing) { Toolchain.resolve(files: [other]) }
      assert_includes error.message, "/no/such.env"
      ENV.delete("INSTANT_RECORD_TOOLCHAIN")
      assert_equal other, Toolchain.resolve(files: ["/no/such.env", other]).path
      assert_equal :packed, Toolchain.resolve(files: ["/no/such.env"])
    end
    stub_singleton(PackedToolchain, :find, -> {}) do
      assert_nil Toolchain.find
      error = assert_raises(Toolchain::Missing) { stub_singleton(PackedToolchain, :unavailable, -> {}) { Toolchain.resolve(fetch: false) } }
      assert_match(/\ANo compiler toolchain yet\. The first compile fetches it, as does .*setup\.\z/, error.message)
      stub_singleton(PackedToolchain, :fetch, -> { :fetched }) { assert_equal :fetched, Toolchain.resolve }
    end
  end

  test "the example as copied does not hide the packed tools, and one with a real tool does" do
    example = write_env("example.env", File.read(InstantRecord::Compiler.gem_root.join("compiled/toolchain.env.example")))
    old = write_env("old.env", "TOOLS=/path/to/a/working/folder\nSPINEL_HOME=$TOOLS/spinel\nCACHE=$TOOLS/cache\n")
    kept = write_env("kept.env", "TOOLS=/path/to/a/working/folder\nSPINEL_HOME=/opt/spinel\nCACHE=$TOOLS/cache\n")
    stub_singleton(PackedToolchain, :find, -> { :packed }) do
      assert_equal :packed, Toolchain.resolve(files: [example, old])
      assert_equal kept, Toolchain.resolve(files: [kept]).path
    end
  end

  test "an env file's digest follows its tools and not their place, and takes an absent SDK" do
    digests = %w[one two].map do |name|
      spinel = File.join(@dir, name, "spinel[1]")
      FileUtils.mkdir_p(File.join(spinel, "lib"))
      File.write(File.join(spinel, "lib/a.h"), "a")
      toolchain = Toolchain.new(path: "x", values: { "SPINEL_HOME" => spinel })
      [toolchain.identity, spinel]
    end
    assert_equal digests[0][0], digests[1][0]
    assert_equal "env", digests[0][0]["source"]
    refute_includes digests[0][0].to_json, @dir
    nested = File.join(digests[1][1], "packages/cgi/cgi")
    FileUtils.mkdir_p(nested)
    File.write(File.join(nested, "util.rb"), "b")
    refute_equal digests[0][0], Toolchain.new(path: "x", values: { "SPINEL_HOME" => digests[1][1] }).identity
  end

  private

  def stub_singleton(target, method_name, replacement)
    singleton = target.singleton_class
    was_private = singleton.private_method_defined?(method_name, false)
    had_own_method = was_private || singleton.method_defined?(method_name, false)
    original = singleton.instance_method(method_name) if had_own_method
    singleton.remove_method(method_name) if had_own_method
    singleton.define_method(method_name, &replacement)
    yield
  ensure
    singleton.remove_method(method_name) if singleton.method_defined?(method_name, false) || singleton.private_method_defined?(method_name, false)
    if had_own_method
      singleton.define_method(method_name, original)
      singleton.private(method_name) if was_private
    end
  end

  def find(lock: @lock, platform: "arm64-darwin")
    PackedToolchain.open(@gem, lock: lock, platform: platform)
  end

  def assert_refused(pattern, **options)
    error = assert_raises(PackedToolchain::Refused) { find(**options) }
    assert_match pattern, error.message
  end

  def write_env(name, text)
    File.join(@dir, name).tap { |path| File.write(path, text) }
  end

  def write_gem
    sdk = File.join(@dir, "sdk-1/bin")
    FileUtils.mkdir_p(sdk)
    %w[clang llvm-ar llvm-strip].each { |tool| File.write(File.join(sdk, tool), "#!/bin/sh\n") && File.chmod(0o755, File.join(sdk, tool)) }
    archive = File.join(@dir, "sdk-1.tar.gz")
    assert system("tar", "-czf", archive, "-C", @dir, "sdk-1")

    gem = File.join(@dir, "packed/toolchain")
    files = { "spinel/bin/spinel" => true, "spinel/bin/spin" => true, "bin/roundhouse" => true, "sqlite/sqlite3.c" => false, "spinel/lib/libspinel_rt.a" => false }
    listed = files.map do |rel, executable|
      path = File.join(gem, rel)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "content of #{rel}")
      File.chmod(executable ? 0o755 : 0o644, path)
      [rel, Digest::SHA256.file(path).hexdigest, File.size(path), executable]
    end
    data = {
      "format" => 1, "version" => "0.1.0", "platform" => "arm64-darwin", "parts" => {},
      "downloads" => [{ "key" => "WASI_SDK", "name" => "wasi-sdk", "url" => "https://example.invalid/sdk-1.tar.gz", "sha256" => Digest::SHA256.file(archive).hexdigest }],
      "files" => listed
    }
    digest = PackedToolchain.digest_of(data)
    File.write(File.join(gem, "toolchain.json"), JSON.generate({ "digest" => digest, **data }))
    [gem, digest]
  end
end
