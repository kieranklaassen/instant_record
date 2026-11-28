require "test_helper"
require "instant_record/compiler"
require "instant_record/compiler/toolchain_package"
require "instant_record/compiler/toolchain_setup"
require "open3"
require "rubygems/package"
require "stringio"
require "tmpdir"

class ToolchainPackageTest < ActiveSupport::TestCase
  Package = InstantRecord::Compiler::ToolchainPackage
  ToolchainGem = InstantRecord::Compiler::ToolchainGem
  Setup = InstantRecord::Compiler::ToolchainSetup
  BuildError = InstantRecord::Compiler::BuildError

  setup do
    @dir = File.realpath(Dir.mktmpdir("toolchain-package"))
    @saved = %w[INSTANT_RECORD_TOOLCHAIN INSTANT_RECORD_TOOLCHAIN_DIGEST GEM_HOME GEM_PATH XDG_CACHE_HOME].to_h { |name| [name, ENV[name]] }
  end

  teardown do
    @saved.each { |name, value| ENV[name] = value }
    FileUtils.remove_entry(@dir)
  end

  test "a folder of tools becomes a gem that holds them, their licences, no link and no path of this machine" do
    path, digest = build(tools("home/someone/tools"))
    spec = Gem::Package.new(path).spec
    assert_equal "instant_record-toolchain", spec.name
    assert_equal Gem::Platform.new(ToolchainGem.platform), spec.platform

    out = File.join(@dir, "out")
    Gem::Package.new(path).extract_files(out)
    data = JSON.parse(File.read(File.join(out, "toolchain.json")))
    assert_equal digest, data["digest"]
    assert_equal ToolchainGem.digest_of(data), digest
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
    assert_empty ToolchainGem.new(dir: out, data: data).altered
  end

  test "the same tools at another path under a home of the same length give the same digest" do
    one = build(tools("home/someone/tools")).last
    two = build(tools("home/anybody/tools"), home: "home/anybody").last
    assert_equal one, two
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

  test "the gem of no platform holds no tools" do
    path = Package.new(toolchain: nil, out_dir: "#{@dir}/pkg", out: StringIO.new).build
    spec = Gem::Package.new(path).spec
    assert_equal "ruby", spec.platform
    refute_includes spec.files, "toolchain.json"
  end

  test "neither gemspec makes RubyGems warn" do
    Package.new(toolchain: nil, out_dir: "#{@dir}/pkg", out: StringIO.new).build
    output, status = Open3.capture2e({ "RUBYOPT" => nil }, "gem", "build", "instant_record-toolchain.gemspec", "--output", "#{@dir}/x.gem", chdir: "#{@dir}/pkg/stage-ruby")
    assert status.success?, output
    refute_match(/WARNING/, output)
  end

  test "setup refuses a gem that is not the toolchain, is broken, or is not pinned, before RubyGems installs it" do
    assert_match(/No gem at/, assert_raises(BuildError) { setup_with("#{@dir}/none.gem") }.message)
    File.write("#{@dir}/broken.gem", "no")
    assert_match(/not a whole gem/, assert_raises(BuildError) { setup_with("#{@dir}/broken.gem") }.message)

    path, = build(tools("home/someone/tools"))
    ENV["GEM_HOME"] = "#{@dir}/gems"
    assert_match(/pinned/, assert_raises(BuildError) { setup_with(path) }.message)
    refute Dir.exist?("#{@dir}/gems/gems")
  end

  test "setup refuses a pinned list with another file beside it, changed bytes, or something to run" do
    path, digest = build(tools("home/someone/tools"))
    ENV["INSTANT_RECORD_TOOLCHAIN_DIGEST"] = digest
    ENV["GEM_HOME"] = "#{@dir}/gems"
    stage = "#{@dir}/pkg-home-someone/stage-#{ToolchainGem.platform}"
    {
      /rubygems_plugin.rb is not listed/ => -> { File.write("#{stage}/rubygems_plugin.rb", "exit") },
      /sqlite3.c has other bytes/ => -> { File.delete("#{stage}/rubygems_plugin.rb"); File.write("#{stage}/sqlite/sqlite3.c", "d") },
      /names rails/ => lambda {
        File.write("#{stage}/sqlite/sqlite3.c", "c")
        spec = "#{stage}/instant_record-toolchain.gemspec"
        File.write(spec, File.read(spec).sub(/^end\s*\z/, %(  spec.bindir = "spinel/bin"\n  spec.executables = ["rails"]\n  spec.files += ["spinel/bin/rails"]\nend\n)))
        File.write("#{stage}/spinel/bin/rails", "#!ruby")
      }
    }.each do |message, change|
      change.call
      output, status = Open3.capture2e({ "RUBYOPT" => nil, "INSTANT_RECORD_TOOLCHAIN_PLATFORM" => ToolchainGem.platform }, "gem", "build", "instant_record-toolchain.gemspec", "--output", path, chdir: stage)
      assert status.success?, output
      assert_match message, assert_raises(BuildError) { setup_with(path) }.message
      refute Dir.exist?("#{@dir}/gems/gems")
    end
  end

  test "setup with a gem of another version says what to do, and does not send the reader in a circle" do
    stub_singleton(ToolchainGem, :find, -> { raise ToolchainGem::Refused, "another version" }) do
      ENV.delete("INSTANT_RECORD_TOOLCHAIN")
      message = assert_raises(ToolchainGem::Refused) { Setup.new(out: StringIO.new).run }.message
      assert_match(/another version.*GEM=/m, message)
    end
  end

  test "setup does not call tools ready that are not there" do
    env = "#{@dir}/toolchain.env"
    File.write(env, "SPINEL_HOME=/nonexistent/spinel\n")
    ENV.delete("INSTANT_RECORD_TOOLCHAIN")
    assert_match(/spinel: not executable/, assert_raises(BuildError) { Setup.new(files: [env], out: StringIO.new).run }.message)
  end

  test "setup with nothing says what to give it, and takes a toolchain.env as it is" do
    stub_singleton(ToolchainGem, :find, -> {}) do
      ENV.delete("INSTANT_RECORD_TOOLCHAIN")
      message = assert_raises(InstantRecord::Compiler::Toolchain::Missing) { Setup.new(out: StringIO.new).run }.message
      assert_includes message, "GEM="
      assert_includes message, "FROM="
      out = StringIO.new
      Setup.new(files: [tools("home/someone/tools")], out: out).run
      assert_match(/^Ready.*toolchain.env, digest \h{64}/, out.string)
      File.delete(File.join(File.dirname(tools("home/someone/bare")), "wasi/VERSION"))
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

  def setup_with(path) = Setup.new(gem_file: path, out: StringIO.new).run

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
