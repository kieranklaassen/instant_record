require "test_helper"
require "instant_record/compiler"
require "instant_record/compiler/toolchain_package"
require "instant_record/compiler/toolchain_setup"
require "stringio"
require "tmpdir"

class ToolchainPackageTest < ActiveSupport::TestCase
  Package = InstantRecord::Compiler::ToolchainPackage
  PackedToolchain = InstantRecord::Compiler::PackedToolchain
  Setup = InstantRecord::Compiler::ToolchainSetup
  BuildError = InstantRecord::Compiler::BuildError

  setup do
    @dir = File.realpath(Dir.mktmpdir("toolchain-package"))
    @saved = %w[INSTANT_RECORD_TOOLCHAIN INSTANT_RECORD_TOOLCHAIN_MIRROR INSTANT_RECORD_TOOLCHAIN_OFFLINE XDG_CACHE_HOME].to_h { |name| [name, ENV.delete(name)] }
    ENV["XDG_CACHE_HOME"] = File.join(@dir, "cache")
  end

  teardown do
    @saved.each { |name, value| ENV[name] = value }
    FileUtils.remove_entry(@dir)
  end

  test "a folder of tools becomes an archive that holds them, their licences, no link and no path of this machine" do
    path, digest = build(tools("home/someone/tools"))
    assert_equal "instant_record-toolchain-0.1.0-#{PackedToolchain.platform}.tar.gz", File.basename(path)
    out = PackedToolchain.fetch(lock: lock(path, digest), file: path).dir
    data = JSON.parse(File.read(File.join(out, "toolchain.json")))
    assert_equal digest, data["digest"]
    assert_equal PackedToolchain.digest_of(data), digest
    assert_equal "3.54.1", data["parts"]["sqlite"]

    files = data["files"].map(&:first)
    %w[spinel/bin/spinel spinel/Makefile spinel/builtins/a.rb spinel/packages/json/sp_json.c bin/roundhouse sqlite/sqlite3.c
       web/node_modules/vite/bin/vite.js web/node_modules/.bin/vite licenses/spinel/LICENSE licenses/roundhouse/LICENSE-MIT
       licenses/roundhouse-crates.txt LICENSES.md].each { |rel| assert_includes files, rel }
    refute files.any? { |rel| rel.include?("packages/json/build/") || rel.include?(".vite-temp") }
    Dir.glob("#{out}/**/*", File::FNM_DOTMATCH).each do |file|
      refute File.symlink?(file), file
      refute_includes File.binread(file), @dir, file if File.file?(file)
    end
    assert_empty PackedToolchain.new(dir: out, data: data).altered
  end

  test "the same tools at another path under a home of the same length give the same digest" do
    before = ENV["SOURCE_DATE_EPOCH"]
    one, two = [["1000000000", "someone"], ["1500000000", "anybody"]].map do |epoch, who|
      ENV["SOURCE_DATE_EPOCH"] = epoch
      build(tools("home/#{who}/tools"), home: "home/#{who}").tap { assert_equal epoch, ENV["SOURCE_DATE_EPOCH"] }
    end
    ENV["SOURCE_DATE_EPOCH"] = before
    assert_equal one.last, two.last
    assert_equal(*[one, two].map { |path, _| Digest::SHA256.file(path).hexdigest })
  end

  test "a tool that is missing, an SDK of another version and packages of another lock are named" do
    env = tools("home/someone/tools")
    root = File.dirname(env)
    File.write(File.join(root, "wasi/VERSION"), "33.0\n")
    assert_match(/WASI SDK is 33.0, and 34.0 is pinned/, assert_raises(BuildError) { build(env) }.message)

    File.write(File.join(root, "wasi/VERSION"), "34.0\n")
    lock = File.join(root, "web/node_modules/.package-lock.json")
    good = File.read(lock)
    File.write(lock, good.sub("sha512", "sha000"))
    assert_match(/is not what compiled\/web\/package-lock.json pins: node_modules\/vite/, assert_raises(BuildError) { build(env) }.message)

    File.write(lock, good)
    File.delete(File.join(root, "spinel/lib/libspinel_rt.a"))
    assert_match(/libspinel_rt.a is missing/, assert_raises(BuildError) { build(env) }.message)
  end

  test "tools are not packed for a platform they are not for" do
    error = assert_raises(BuildError) { Package.new(toolchain: InstantRecord::Compiler::Toolchain.load(tools("home/someone/tools")), out_dir: "#{@dir}/pkg", platform: "x86_64-plan9", out: StringIO.new).build }
    assert_match(/not x86_64-plan9's/, error.message)
    assert_raises(BuildError) { Package.wasi_download("x86_64-plan9") }
  end

  test "setup takes a copy of the pinned archive, and no other" do
    path, digest = build(tools("home/someone/tools"))
    assert_raises(BuildError) { setup_with("#{@dir}/none.tar.gz") }
    assert_match(/is not the pinned toolchain/, assert_raises(BuildError) { setup_with(path) }.message) if PackedToolchain.lock.dig("platforms", PackedToolchain.platform)
    pinned = lock(path, digest)
    stub_singleton(PackedToolchain, :lock, -> { pinned }) do
      out = StringIO.new
      ENV["INSTANT_RECORD_TOOLCHAIN_OFFLINE"] = "1"
      # Its SDK is fetched next, and there is no network.
      assert_match(/wasi-sdk is not in/, assert_raises(BuildError) { Setup.new(archive: path, out: out).run }.message)
      assert PackedToolchain.find
    end
  end

  test "setup does not call tools ready that are not there" do
    env = "#{@dir}/toolchain.env"
    File.write(env, "SPINEL_HOME=/nonexistent/spinel\n")
    ENV.delete("INSTANT_RECORD_TOOLCHAIN")
    assert_match(/spinel: not executable/, assert_raises(BuildError) { Setup.new(files: [env], out: StringIO.new).run }.message)
  end

  test "setup with nothing says what to give it, and takes a toolchain.env as it is" do
    unpublished = { "version" => "0.1.0", "platforms" => {} }
    stub_singleton(PackedToolchain, :lock, -> { unpublished }) do
      assert_match(/toolchain.env/, assert_raises(InstantRecord::Compiler::Toolchain::Missing) { Setup.new(out: StringIO.new).run }.message)
      out = StringIO.new
      Setup.new(files: [tools("home/someone/tools")], out: out).run
      assert_match(/^Ready.*toolchain.env, digest \h{64}/, out.string)
      tools("home/someone/bare")
      bare = "#{@dir}/bare.env"
      File.write(bare, File.read("#{@dir}/home/someone/bare/toolchain.env").lines.grep_v(/WASI_SDK|WEB_NODE/).join)
      out = StringIO.new
      Setup.new(files: [bare], out: out).run
      assert_match(/A browser build also needs:.*wasi clang.*Ready for native builds:/m, out.string)
    end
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

  def setup_with(path) = Setup.new(archive: path, out: StringIO.new).run

  def lock(path, digest)
    { "version" => "0.1.0", "platforms" => { PackedToolchain.platform => { "archive" => Digest::SHA256.file(path).hexdigest, "digest" => digest } } }
  end

  # strip and codesign need real programs, and these are text.
  def build(env, home: "home/someone")
    out_dir = File.join(@dir, "pkg-#{home.tr('/', '-')}")
    package = Package.new(toolchain: InstantRecord::Compiler::Toolchain.load(env), out_dir: out_dir, home: File.join(@dir, home), out: StringIO.new)
    package.instance_variable_get(:@runner).define_singleton_method(:run) do |args, **options|
      %w[strip codesign].include?(args.first) ? "" : super(args, **options)
    end
    [package.build, package.digest]
  end

  def tools(place)
    root = File.join(@dir, place)
    vite = JSON.parse(File.read(InstantRecord::Compiler.gem_root.join("compiled/web/package-lock.json")))["packages"]["node_modules/vite"]
    texts = {
      "spinel/Makefile" => "RE_SRC = a\n", "spinel/LICENSE" => "MIT", "spinel/vendor/prism/LICENSE.md" => "MIT",
      "spinel/vendor/rbs/BSDL" => "b", "spinel/vendor/rbs/COPYING" => "c", "spinel/lib/libspinel_rt.a" => "rt",
      "spinel/lib/wasm32-wasi/libspinel_rt.a" => "rt", "spinel/builtins/a.rb" => "a", "spinel/packages/json/sp_json.c" => "c",
      "spinel/packages/json/build/complete" => "made in #{root}", "roundhouse/LICENSE-APACHE" => "A", "roundhouse/LICENSE-MIT" => "M",
      "sqlite/sqlite3.c" => "c", "sqlite/sqlite3.h" => %(#define SQLITE_VERSION        "3.54.1"\n), "sqlite/sqlite3ext.h" => "h",
      "wasi/VERSION" => "34.0\nllvm\n", "web/node_modules/.package-lock.json" => JSON.generate("packages" => { "node_modules/vite" => vite }),
      "web/node_modules/vite/bin/vite.js" => "//", "web/node_modules/vite/package.json" => %({"version":"8"}), "web/node_modules/.vite-temp/x" => "x"
    }
    programs = { "spinel/bin/spinel" => "spinel", "spinel/bin/spin" => "spin", "spinel/bin/spinel_rbs_extract" => "rbs", "roundhouse/target/release/roundhouse" => "built at #{root}/src" }
    texts.merge(programs).each do |rel, text|
      path = File.join(root, rel)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, text)
    end
    programs.each_key { |rel| File.chmod(0o755, File.join(root, rel)) }
    FileUtils.mkdir_p(File.join(root, "web/node_modules/.bin"))
    File.symlink("../vite/bin/vite.js", File.join(root, "web/node_modules/.bin/vite"))
    assert system("git", "init", "-q", File.join(root, "roundhouse"))
    File.join(root, "toolchain.env").tap do |env|
      File.write(env, "T=#{root}\nSPINEL_HOME=$T/spinel\nROUNDHOUSE_BIN=$T/roundhouse/target/release/roundhouse\nWASI_SDK=$T/wasi\nSQLITE_SRC=$T/sqlite\nWEB_NODE_MODULES=$T/web/node_modules\nCACHE=$T/cache\n")
    end
  end
end
