require "test_helper"
require "tmpdir"
require "open3"
require "rake"
require "instant_record/native/ship"
require "instant_record/native/ship/schema_safety"

class NativeShipTest < ActiveSupport::TestCase
  Ship = InstantRecord::Native::Ship

  APP = <<~SWIFT
    // let releases = Releases(source: old, key: "x", built: 1)
    let home = URL(string: "https://shop.example/a")! // Releases(built: 2)
    let releases = Releases(source: server.appending(path: "native_release"), key: "a//b", built: 20_260_101_000_000, channel: "stable")
  SWIFT

  FILES = {
    "README.md" => "x", "app/views/todos/index.html.erb" => "x", "app/views/about/show.html.erb" => "x",
    "app/models/todo.rb" => "class Todo; end", "app/models/invoice.rb" => "class Invoice; end", "app/screens/todo_screen.rb" => "x",
    "app/assets/a.css" => "a{}", "app/jobs/mail_job.rb" => "x", "config/native.yml" => "tabs: []", "config/routes.rb" => "x",
    "lib/odd.rb" => "x", "native/ios/Shop/ShopApp.swift" => APP, "native/ios/Shop/LibraryEngine.swift" => "x",
    "native/ios/Shop.xcodeproj/project.pbxproj" => "x", "db/schema.rb" => "ActiveRecord::Schema[8.0].define(version: 2026_01_01_000001) do\nend\n"
  }.freeze
  STAGED = %w[app/views/todos/index.html.erb app/models/todo.rb app/screens/todo_screen.rb].freeze

  def in_app(files = FILES, sub: nil)
    Dir.mktmpdir do |dir|
      top = File.realpath(dir)
      root = sub ? File.join(top, sub) : top
      FileUtils.mkdir_p(root)
      put(root, files)
      git(top, "init", "-q")
      commit(top)
      yield root, top
    end
  end

  def put(root, files)
    files.each do |path, text|
      FileUtils.mkdir_p(File.dirname(File.join(root, path)))
      File.write(File.join(root, path), text)
    end
  end

  def git(dir, *arguments)
    out, status = Open3.capture2e("git", "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", *arguments, chdir: dir)
    assert status.success?, out
    out
  end

  def commit(dir)
    git(dir, "add", "-A")
    git(dir, "commit", "-qm", "x", "--allow-empty")
  end

  def ship(root, **options) = Ship.new(root: root, staged: STAGED, **options)

  def shipped(root, at: 1)
    ship(root).marker.record(:build, commit: ship(root).head, at: at, number: 1, schema: 1)
    commit(root)
  end

  test "each change goes its way, and the slowest decides" do
    routes = {
      "README.md" => :none, "config/native.yml" => :deploy, "app/views/about/show.html.erb" => :deploy, "app/models/invoice.rb" => :deploy, "app/jobs/mail_job.rb" => :deploy,
      "app/views/todos/index.html.erb" => :release, "app/assets/a.css" => :release,
      "app/models/todo.rb" => :build, "app/screens/todo_screen.rb" => :build, "config/routes.rb" => :build, "lib/odd.rb" => :build, "native/ios/Shop/LibraryEngine.swift" => :build,
      "db/schema.rb" => :build, "something/new.xyz" => :build, "Gemfile.lock" => :build
    }
    in_app do |root|
      shipped(root)
      routes.each do |path, route|
        put(root, path => "changed", "README.md" => "more")
        decision = ship(root).decide
        assert_equal route, decision.route, "#{path}\n#{decision}"
        assert_includes decision.to_s, "  #{path}: "
        assert_includes decision.to_s, "Decision: #{Ship::NAMES[route].downcase}."
        git(root, "checkout", "-q", "--", ".")
        git(root, "clean", "-fdq")
      end
    end
  end

  test "with nothing shipped before it is a build, and with nothing changed it is nothing" do
    in_app do |root|
      assert_equal :build, ship(root).decide.route
      shipped(root)
      assert_equal :none, ship(root).decide.route
    end
  end

  test "a release does not make a screen's change forgotten, nor a deploy a page's" do
    in_app do |root|
      shipped(root)
      put(root, "app/screens/todo_screen.rb" => "new", "app/views/todos/index.html.erb" => "new")
      commit(root)
      ship(root).marker.record(:release, commit: ship(root).head, at: 2, number: 2)
      commit(root)
      decision = ship(root).decide
      assert_equal :build, decision.route
      assert_equal %w[app/screens/todo_screen.rb], decision.places.map(&:path) - %w[config/instant_record_shipped.json]
      put(root, "app/views/todos/index.html.erb" => "newer")
      commit(root)
      ship(root).marker.record(:deploy, commit: ship(root).head, at: 3)
      assert_includes ship(root).decide.places.map(&:path), "app/views/todos/index.html.erb"
      # A build carries both.
      ship(root).marker.record(:build, commit: ship(root).head, at: 4, number: 4)
      assert_equal :none, ship(root).decide.route
    end
  end

  test "a file that is gone, or was moved, is not taken for a server page's" do
    in_app do |root|
      shipped(root)
      git(root, "mv", "app/models/invoice.rb", "app/models/bill.rb")
      assert_equal :build, ship(root).decide.route
    end
  end

  test "what is outside the app in its repository is not known, unless the app says" do
    in_app(FILES, sub: "web") do |root, top|
      shipped(root)
      put(top, "gems/thing.rb" => "x")
      decision = ship(root).decide
      assert_equal [:build, "../gems/thing.rb"], [decision.route, decision.places.find { |place| place.route == :build }.path]
      assert_equal :none, ship(root, rules: { "../gems/**" => :none }).decide.route
      assert_raises(ArgumentError) { ship(root, rules: { "x" => :fast }) }
    end
  end

  test "an app that takes no releases gets a build, and one with nothing compiled a deploy" do
    in_app(FILES.merge("native/ios/Shop/ShopApp.swift" => "let releases: Releases? = nil")) do |root|
      shipped(root)
      put(root, "app/views/todos/index.html.erb" => "changed")
      assert_equal :build, ship(root).decide.route
      FileUtils.rm(File.join(root, "native/ios/Shop/LibraryEngine.swift"))
      commit(root)
      shipped(root, at: 2)
      put(root, "app/views/todos/index.html.erb" => "changed again", "app/models/todo.rb" => "changed")
      assert_equal :deploy, Ship.new(root: root, screens: false).decide.route
    end
  end

  test "an app compiled whole has no server pages" do
    in_app do |root|
      shipped(root)
      put(root, "app/models/invoice.rb" => "changed")
      assert_equal :build, Ship.new(root: root, staged: nil).decide.route
      assert_equal :release, Ship.new(root: root, staged: nil, screens: false).decide.route
    end
  end

  test "built is kept and filled, in code and not in comments, and is no change of the app's" do
    in_app do |root|
      shipped(root)
      file = File.join(root, "native/ios/Shop/ShopApp.swift")
      assert_equal 20_260_101_000_000, ship(root).built
      undo = ship(root).fill_built(20_261_128_120_000)
      assert_equal APP.sub("20_260_101_000_000", "20261128120000"), File.read(file)
      assert_equal :none, ship(root).decide.route
      assert_raises(Ship::Refused) { ship(root).fill_built(20_261_128_120_000) }
      undo.call
      assert_equal APP, File.read(file)
      File.write(file, "#{APP}let b = on ? Releases(source: URL(string: env(\"X\", of: a(b)))!, key: k, built: 7) : nil\nlet c: Releases? = .init(source: s, key: k, built: 8)\nhost(releases: Releases(source: s, built: 9))")
      undo = ship(root).fill_built(20_261_128_120_000)
      assert_equal 4, File.read(file).scan("built: 20261128120000").size
      undo.call
      File.write(file, "#{APP}let other = Releases(source: s, key: k, built: number)")
      assert_raises(Ship::Refused, "each has its own") { ship(root).fill_built(20_261_128_120_000) }
      File.write(file, APP.sub("20_260_101_000_000", "number"))
      assert_match(/built: 0/, assert_raises(Ship::Refused) { ship(root).fill_built(20_261_128_120_000) }.message)
      assert_equal :build, ship(root).decide.route
    end
  end

  test "built ignores Releases in nested block comments, multiline strings, raw strings, and interpolations while preserving offsets" do
    swift_source = <<~SWIFT
      /* outer /* inner */ let ignored1 = Releases(source: s, built: 11) */
      /* "unclosed quote in comment */
      let multiline = """
      let ignored2 = Releases(source: s, built: 12)
      \\"""
      let ignored3 = Releases(source: s, built: 13)
      """
      let raw1 = #"Releases(source: s, built: 14) \\"#
      let raw2 = #"say \\#"Releases(source: s, built: 15)\\#" end"#
      let raw3 = ##"contains "# and Releases(source: s, built: 16)"##
      let rawMultiline = #"""
      """
      Releases(source: s, built: 17)
      """#
      let interpolated = "prefix \\(fmt(#"a"b"#)) Releases(source: s, built: 18)"
      // café — UTF-8 comment before real call
      let active = Releases(source: s, built: 42)
    SWIFT

    in_app(FILES.merge("native/ios/Shop/ShopApp.swift" => swift_source)) do |root|
      file = File.join(root, "native/ios/Shop/ShopApp.swift")
      assert_equal 42, ship(root).built

      undo = ship(root).fill_built(20_261_128_120_000)
      expected = swift_source.sub("let active = Releases(source: s, built: 42)", "let active = Releases(source: s, built: 20261128120000)")
      assert_equal expected, File.read(file)
      undo.call
      assert_equal swift_source, File.read(file)
    end

    only_ignored = <<~SWIFT
      /* outer /* inner */ Releases(source: s, built: 1) */
      let a = """
      Releases(source: s, built: 2)
      """
      let b = #"Releases(source: s, built: 3)"#
      let c = #"""
      """
      Releases(source: s, built: 4)
      """#
    SWIFT

    in_app(FILES.merge("native/ios/Shop/ShopApp.swift" => only_ignored)) do |root|
      assert_empty ship(root).swift
      assert_nil ship(root).built
    end

    [
      %(let single = #""""#\nlet active = Releases(source: s, built: 42)\n),
      %(let single = #"""a"#\nlet active = Releases(source: s, built: 42)\n),
      %(let single = ##"""a"##\nlet active = Releases(source: s, built: 42)\n),
      "let crlf = #\"\"\"\r\nReleases(source: s, built: 19)\r\n\"\"\"#\r\nlet active = Releases(source: s, built: 42)\r\n"
    ].each do |snippet|
      in_app(FILES.merge("native/ios/Shop/ShopApp.swift" => snippet)) do |root|
        file = File.join(root, "native/ios/Shop/ShopApp.swift")
        assert_equal 42, ship(root).built, "expected built: 42 for #{snippet.inspect}"
        ship(root).fill_built(99)
        expected = snippet.sub("built: 42", "built: 99")
        assert_equal expected, File.read(file)
      end
    end
  end

  test "built only matches top-level argument labels inside Releases calls" do
    in_app do |root|
      file = File.join(root, "native/ios/Shop/ShopApp.swift")

      nested_then_outer = "let r = Releases(store: Foo(built: 1), built: 2)\n"
      File.write(file, nested_then_outer)
      assert_equal 2, ship(root).built
      ship(root).fill_built(10)
      assert_equal "let r = Releases(store: Foo(built: 1), built: 10)\n", File.read(file)

      nested_only = "let r = Releases(store: Foo(built: 1))\n"
      File.write(file, nested_only)
      assert_nil ship(root).built
      assert_match(/built: 0/, assert_raises(Ship::Refused) { ship(root).fill_built(10) }.message)

      brackets_and_braces = "let r = Releases(items: [Item(built: 1)], hook: { _ = Bar(built: 2) }, built: 3)\n"
      File.write(file, brackets_and_braces)
      assert_equal 3, ship(root).built
      ship(root).fill_built(10)
      assert_equal "let r = Releases(items: [Item(built: 1)], hook: { _ = Bar(built: 2) }, built: 10)\n", File.read(file)

      outer_first = "let r = Releases(built: 4, store: Foo(built: 9))\n"
      File.write(file, outer_first)
      assert_equal 4, ship(root).built
      ship(root).fill_built(10)
      assert_equal "let r = Releases(built: 10, store: Foo(built: 9))\n", File.read(file)

      nested_releases = "let r = Releases(fallback: Releases(source: a, built: 5), built: 6)\n"
      File.write(file, nested_releases)
      assert_equal 6, ship(root).built
      ship(root).fill_built(10)
      assert_equal "let r = Releases(fallback: Releases(source: a, built: 10), built: 10)\n", File.read(file)

      expr_built = "let r = Releases(source: s, built: 1 + Foo(2))\n"
      File.write(file, expr_built)
      assert_nil ship(root).built
      assert_match(/built: 0/, assert_raises(Ship::Refused) { ship(root).fill_built(10) }.message)

      interpolated_label = %(let r = Releases(key: "\\(x, built: 1)", built: 42)\n)
      File.write(file, interpolated_label)
      assert_equal 42, ship(root).built
      ship(root).fill_built(99)
      assert_equal %(let r = Releases(key: "\\(x, built: 1)", built: 99)\n), File.read(file)

      raw_interpolated_label = %(let r = Releases(key: #"\\#(x, built: 1)"#, built: 42)\n)
      File.write(file, raw_interpolated_label)
      assert_equal 42, ship(root).built
      ship(root).fill_built(99)
      assert_equal %(let r = Releases(key: #"\\#(x, built: 1)"#, built: 99)\n), File.read(file)

      interpolated_built_string = %(let r = Releases(built: "\\(1)")\n)
      File.write(file, interpolated_built_string)
      assert_nil ship(root).built
      assert_match(/built: 0/, assert_raises(Ship::Refused) { ship(root).fill_built(10) }.message)
    end
  end

  test "fill_built updates only the file constructing Releases when another Swift file only references it" do
    constructor = "let releases = Releases(source: s, built: 1)\n"
    helper = "func configure(releases: Releases) -> Releases { releases }\n"
    files = FILES.merge(
      "native/ios/Shop/ShopApp.swift" => constructor,
      "native/ios/Shop/ReleaseHelper.swift" => helper
    )

    in_app(files) do |root|
      app_file = File.join(root, "native/ios/Shop/ShopApp.swift")
      helper_file = File.join(root, "native/ios/Shop/ReleaseHelper.swift")

      assert_equal [helper_file, app_file], ship(root).swift
      assert_equal 1, ship(root).built

      undo = ship(root).fill_built(2)
      assert_equal "let releases = Releases(source: s, built: 2)\n", File.read(app_file)
      assert_equal helper, File.read(helper_file)

      undo.call
      assert_equal constructor, File.read(app_file)
      assert_equal helper, File.read(helper_file)
    end
  end

  test "fill_built refuses when Swift files reference Releases without constructing one" do
    reference = "let r: Releases = makeReleases()\n"
    helper = "func configure(releases: Releases) -> Releases { releases }\n"
    files = FILES.merge("native/ios/Shop/ShopApp.swift" => reference)

    in_app(files) do |root|
      app_file = File.join(root, "native/ios/Shop/ShopApp.swift")

      assert_equal [app_file], ship(root).swift
      assert_nil ship(root).built

      error = assert_raises(Ship::Refused) { ship(root).fill_built(2) }
      assert_includes error.message, "native/ios/Shop/ShopApp.swift"
      assert_match(/built: 0/, error.message)
      assert_equal reference, File.read(app_file)

      put(root, "native/ios/Shop/ReleaseHelper.swift" => helper)
      error = assert_raises(Ship::Refused) { ship(root).fill_built(2) }
      assert_includes error.message, "native/ios/Shop/ReleaseHelper.swift"
      assert_includes error.message, "native/ios/Shop/ShopApp.swift"
      assert_match(/built: 0/, error.message)
    end
  end

  test "fill_built refuses only the constructing file when it lacks a literal built and another file only references Releases" do
    helper = "func configure(releases: Releases) -> Releases { releases }\n"

    [
      "let releases = Releases(source: s)\n",
      "let releases = Releases(source: s, built: number)\n"
    ].each do |constructor|
      files = FILES.merge(
        "native/ios/Shop/ShopApp.swift" => constructor,
        "native/ios/Shop/ReleaseHelper.swift" => helper
      )

      in_app(files) do |root|
        app_file = File.join(root, "native/ios/Shop/ShopApp.swift")
        helper_file = File.join(root, "native/ios/Shop/ReleaseHelper.swift")

        error = assert_raises(Ship::Refused) { ship(root).fill_built(2) }
        assert_includes error.message, "native/ios/Shop/ShopApp.swift"
        refute_includes error.message, "native/ios/Shop/ReleaseHelper.swift"
        assert_match(/built: 0/, error.message)
        assert_equal constructor, File.read(app_file)
        assert_equal helper, File.read(helper_file)
      end
    end
  end

  test "fill_built refuses only the file missing a literal built when another constructs with literal built and a third only references Releases" do
    literal = "let primary = Releases(source: s, built: 1)\n"
    missing = "let secondary = Releases(source: s)\n"
    helper = "func configure(releases: Releases) -> Releases { releases }\n"
    files = FILES.merge(
      "native/ios/Shop/LiteralApp.swift" => literal,
      "native/ios/Shop/ShopApp.swift" => missing,
      "native/ios/Shop/ReleaseHelper.swift" => helper
    )

    in_app(files) do |root|
      literal_file = File.join(root, "native/ios/Shop/LiteralApp.swift")

      error = assert_raises(Ship::Refused) { ship(root).fill_built(2) }
      assert_includes error.message, "native/ios/Shop/ShopApp.swift"
      refute_includes error.message, "native/ios/Shop/LiteralApp.swift"
      refute_includes error.message, "native/ios/Shop/ReleaseHelper.swift"
      assert_match(/built: 0/, error.message)
      assert_equal literal, File.read(literal_file)
    end
  end

  test "swift and projects return deterministic deduplicated sorted paths" do
    extra = {
      "ios/Alpha/AlphaApp.swift" => "let a = Releases(source: s, built: 1)\n",
      "native/Middle/MidApp.swift" => "let m = Releases(source: s, built: 2)\n",
      "native/ios/Zebra/ZebraApp.swift" => "let z = Releases(source: s, built: 3)\n",
      "native/ios/Zebra.xcodeproj/project.pbxproj" => "x",
      "native/ios/Alpha/Alpha.xcodeproj/project.pbxproj" => "x",
      "ios/Beta.xcodeproj/project.pbxproj" => "x"
    }
    in_app(FILES.merge(extra)) do |root|
      s = ship(root)
      expected_swift = [
        File.join(root, "ios/Alpha/AlphaApp.swift"),
        File.join(root, "native/Middle/MidApp.swift"),
        File.join(root, "native/ios/Shop/ShopApp.swift"),
        File.join(root, "native/ios/Zebra/ZebraApp.swift")
      ]
      assert_equal expected_swift, s.swift

      expected_projects = [
        File.join(root, "ios/Beta.xcodeproj"),
        File.join(root, "native/ios/Alpha/Alpha.xcodeproj"),
        File.join(root, "native/ios/Shop.xcodeproj"),
        File.join(root, "native/ios/Zebra.xcodeproj")
      ]
      assert_equal expected_projects, s.projects
    end
  end

  test "what is recorded by its commit is committed" do
    in_app do |root|
      ship(root).require_clean
      put(root, "config/instant_record_shipped.json" => "{}", "public/native_release/release.json" => "{}")
      ship(root).require_clean
      put(root, "app/models/new.rb" => "x")
      assert_match(%r{app/models/new.rb}, assert_raises(Ship::Refused) { ship(root).require_clean }.message)
    end
  end

  test "require_clean keeps full rename and copy paths and only exempts renames inside public/native_release" do
    in_app do |root|
      put(root, "public/native_release/old.json" => "{\"v\":1}\n")
      commit(root)

      # Staged rename preserves both destination and full source path (no 3-char truncation)
      git(root, "mv", "app/models/todo.rb", "app/models/task.rb")
      error = assert_raises(Ship::Refused) { ship(root).require_clean }.message
      assert_includes error, "  app/models/task.rb"
      assert_includes error, "  app/models/todo.rb"
      refute_includes error, "  /models/todo.rb"
      git(root, "reset", "--hard", "-q")

      # Staged rename + worktree edit (RM) preserves both full paths
      git(root, "mv", "app/models/todo.rb", "app/models/task.rb")
      put(root, "app/models/task.rb" => "class Task; end")
      error = assert_raises(Ship::Refused) { ship(root).require_clean }.message
      assert_includes error, "  app/models/task.rb"
      assert_includes error, "  app/models/todo.rb"
      git(root, "reset", "--hard", "-q")

      # Staged rename strictly inside public/native_release/ is exempted
      git(root, "mv", "public/native_release/old.json", "public/native_release/new.json")
      assert_nil ship(root).require_clean
      git(root, "reset", "--hard", "-q")

      # Staged rename from public/native_release/ to outside is refused
      git(root, "mv", "public/native_release/old.json", "app/models/moved.json")
      error = assert_raises(Ship::Refused) { ship(root).require_clean }.message
      assert_includes error, "  app/models/moved.json"
      refute_includes error, "public/native_release/old.json"
      git(root, "reset", "--hard", "-q")

      # Staged rename from outside into public/native_release/ is refused with full source path
      git(root, "mv", "app/models/todo.rb", "public/native_release/todo.rb")
      error = assert_raises(Ship::Refused) { ship(root).require_clean }.message
      assert_includes error, "  app/models/todo.rb"
      refute_includes error, "  /models/todo.rb"
      refute_includes error, "public/native_release/todo.rb"
      git(root, "reset", "--hard", "-q")

      # Staged copy (C) preserves full source and destination paths and exempts copies inside public/native_release/
      git(root, "config", "status.renames", "copies")
      put(root, "public/native_release/old.json" => "{\"v\":1,\"extra\":\"line1\\nline2\\nline3\"}\n")
      commit(root)
      put(root, "public/native_release/copy.json" => "{\"v\":1,\"extra\":\"line1\\nline2\\nline3\"}\n")
      put(root, "public/native_release/old.json" => "{\"v\":2,\"extra\":\"line1\\nline2\\nline3\"}\n")
      git(root, "add", "public/native_release/old.json", "public/native_release/copy.json")
      assert_includes git(root, "status", "--porcelain", "-z"), "C  public/native_release/copy.json\0public/native_release/old.json\0"
      assert_nil ship(root).require_clean
      git(root, "reset", "--hard", "-q")

      todo_body = "class Todo\n  def title\n    :hello\n  end\nend\n"
      put(root, "app/models/todo.rb" => todo_body)
      commit(root)
      put(root, "app/models/todo_copy.rb" => todo_body, "app/models/todo.rb" => "#{todo_body}# edited\n")
      git(root, "add", "app/models/todo.rb", "app/models/todo_copy.rb")
      assert_includes git(root, "status", "--porcelain", "-z"), "C  app/models/todo_copy.rb\0app/models/todo.rb\0"
      error = assert_raises(Ship::Refused) { ship(root).require_clean }.message
      assert_includes error, "  app/models/todo_copy.rb"
      assert_includes error, "  app/models/todo.rb"
      refute_includes error, "  /models/todo.rb"
    end
  end

  test "the marker waits for a person's word, and one that cannot be read is not guessed at" do
    in_app do |root|
      ship(root).marker.pend(:build, commit: ship(root).head, at: 1, schema: 7, number: 3)
      marker = ship(root).marker
      assert_nil marker[:build]
      assert_equal [{ "schema" => 7 }], marker.schemas, "it may have been uploaded"
      assert_raises(ArgumentError) { marker.pend(:deploy, commit: "x") }
      assert_equal "build", marker.confirm
      assert_equal 3, ship(root).marker[:build]["number"]
      assert_raises(ArgumentError) { ship(root).marker.drop }
      put(root, "config/instant_record_shipped.json" => "{")
      assert_raises(ArgumentError) { ship(root) }
      put(root, "config/instant_record_shipped.json" => JSON.generate(build: { commit: "0" * 40, at: 1 }))
      assert_match(/not here/, assert_raises(Ship::Refused) { ship(root).decide }.message)
      put(root, "config/instant_record_shipped.json" => JSON.generate(build: { commit: "--output=x", at: 1 }))
      assert_raises(Ship::Refused) { ship(root).decide }
    end
  end

  test "a Releases in any form, or a screen, is compiled Ruby and not a deploy" do
    ["let r: Releases? = .init(source: s, key: k, built: 5)", "host(releases: Releases(source: s, built: 5))", "let r = on ? Releases(source: s, built: 5) : nil", "let r = makeReleases() as Releases"].each do |swift|
      in_app(FILES.merge("native/ios/Shop/ShopApp.swift" => swift).except("native/ios/Shop/LibraryEngine.swift", "app/screens/todo_screen.rb")) do |root|
        shipped(root)
        put(root, "app/views/todos/index.html.erb" => "new")
        assert_equal :release, ship(root).decide.route, swift
      end
    end
    in_app(FILES.except("native/ios/Shop/LibraryEngine.swift").merge("native/ios/Shop/ShopApp.swift" => "x")) do |root|
      shipped(root)
      put(root, "app/models/todo.rb" => "new")
      assert_equal :build, ship(root).decide.route
    end
  end

  test "what is compiled is so wherever it lies, and git's settings hide nothing" do
    in_app(FILES, sub: "web") do |root, top|
      put(top, "g/a.rb" => "x")
      commit(top)
      shipped(root)
      git(top, "config", "diff.relative", "true")
      put(top, "g/a.rb" => "y")
      assert_equal :build, ship(root).decide.route
      git(top, "checkout", "-q", "--", ".")
      put(root, "app/jobs/mail_job.rb" => "y")
      assert_equal :deploy, ship(root).decide.route
      assert_equal :build, Ship.new(root: root, staged: ["./app/jobs/mail_job.rb"]).decide.route
      put(root, "native/ios/Admin.xcodeproj/project.pbxproj" => "x")
      assert_raises(Ship::Refused) { ship(root).require_one_app }
    end
  end

  test "a recall puts the record back, and keeps the schema" do
    in_app do |root|
      shipped(root)
      marker = ship(root).marker
      marker.record(:release, commit: "a" * 40, at: 2, number: 2, schema: 2)
      marker.record(:release, commit: "b" * 40, at: 3, number: 3, schema: 3)
      marker.recalled(3)
      assert_equal 2, ship(root).marker[:release]["number"]
      marker.recalled(2)
      assert_nil ship(root).marker[:release]
      assert_equal [1, 2, 3], ship(root).marker.schemas.map { |entry| entry["schema"] }
      60.times { |at| marker.record(:build, commit: "c" * 40, at: 10 + at, schema: 100 + at) }
      assert_includes ship(root).marker.schemas.map { |entry| entry["schema"] }, 1
    end
  end

  test "marker pend validates kind before persisting" do
    in_app do |root|
      marker = ship(root).marker
      [:invalid, "other", 123, nil, ""].each do |bad_kind|
        error = assert_raises(ArgumentError) { marker.pend(bad_kind, commit: "a" * 40, at: 1) }
        assert_match(/Choose of deploy, release, build/, error.message)
      end
      assert_nil marker.pending
      refute File.exist?(File.join(root, Ship::Marker::FILE))
    end
  end

  test "marker since ignores entries without a commit and compares malformed timestamps safely" do
    in_app do |root|
      put(root, Ship::Marker::FILE => JSON.generate(
        build: { at: 10 },
        release: { at: 20, schema: 2 },
        deploy: { commit: "", at: 30 }
      ))
      marker = ship(root).marker
      assert_nil marker.since(:build)
      assert_nil marker.since(:release)
      assert_nil marker.since(:deploy)

      put(root, Ship::Marker::FILE => JSON.generate(
        build: { commit: "a" * 40, at: 10 },
        release: { at: 20, schema: 2 },
        deploy: { commit: nil, at: 30 }
      ))
      marker = ship(root).marker
      assert_equal "a" * 40, marker.since(:build)
      assert_equal "a" * 40, marker.since(:release)
      assert_equal "a" * 40, marker.since(:deploy)

      put(root, Ship::Marker::FILE => JSON.generate(
        build: { commit: "a" * 40, at: 10 },
        release: { commit: "b" * 40, at: { "bad" => true } },
        deploy: { commit: "c" * 40, at: "25" }
      ))
      marker = ship(root).marker
      assert_equal "a" * 40, marker.since(:release)
      assert_equal "c" * 40, marker.since(:deploy)
    end
  end

  test "marker write uses a unique sibling temp file and cleans up on rename error" do
    in_app do |root|
      fixed_tmp = File.join(root, "#{Ship::Marker::FILE}.tmp")
      File.write(fixed_tmp, "keep-me")
      marker = ship(root).marker
      marker.pend(:deploy, commit: "a" * 40, at: 1)
      assert_equal "keep-me", File.read(fixed_tmp)
      FileUtils.rm(fixed_tmp)

      marker_path = File.join(root, Ship::Marker::FILE)
      FileUtils.rm(marker_path)
      FileUtils.mkdir_p(marker_path)
      failing = Ship::Marker.new(root)
      assert_raises(Errno::EISDIR) { failing.pend(:deploy, commit: "a" * 40, at: 2) }
      stray_tmps = Dir.entries(File.join(root, "config")).select { |name| name.end_with?(".tmp") }
      assert_empty stray_tmps
    end
  end

  test "marker recalled does not mutate aliased release hashes in place" do
    in_app do |root|
      marker = ship(root).marker
      marker.record(:release, commit: "a" * 40, at: 1, number: 1, schema: 1)
      first_release = marker[:release]
      refute_same first_release, marker.data["releases"].last

      marker.record(:release, commit: "b" * 40, at: 2, number: 2, schema: 2)
      second_release = marker[:release]
      # Even if release and releases alias the same Hash object, recall must not mutate it in place.
      shared = { "commit" => "c" * 40, "at" => 3, "number" => 3, "schema" => 3 }
      marker.data["release"] = shared
      marker.data["releases"] << shared

      marker.recalled(3)
      refute shared.key?("recalled")
      assert_equal 2, marker[:release]["number"]
      refute_same marker[:release], marker.data["releases"].find { |entry| entry["number"] == 2 }
      assert marker.data["releases"].find { |entry| entry["number"] == 3 }["recalled"]

      marker.recalled(2)
      refute second_release.key?("recalled")
      assert_equal 1, marker[:release]["number"]
      refute first_release.key?("recalled")
    end
  end

  # ---- Schemas

  def in_schema
    Dir.mktmpdir do |root|
      migration(root, 1, "CreateNotes", 'create_table(:notes, id: :string) { |t| t.string :title, null: false; t.string :body; t.integer :rank }')
      yield root
    end
  end

  def migration(root, version, name, body)
    number = 20_260_101_000_000 + version
    FileUtils.mkdir_p(File.join(root, "db/migrate"))
    File.write(File.join(root, "db/migrate/#{number}_#{name.underscore}.rb"), "class #{name} < ActiveRecord::Migration[8.0]\n  def change\n    #{body}\n  end\nend\n")
    File.write(File.join(root, "db/schema.rb"), "ActiveRecord::Schema[8.0].define(version: #{Dir.children(File.join(root, "db/migrate")).map(&:to_i).max}) do\nend\n")
    InstantRecord::Compiler.lock_schema(root: root)
    number
  end

  def sql(root, version, name, text)
    FileUtils.mkdir_p(File.join(root, "db/browser_migrate"))
    File.write(File.join(root, "db/browser_migrate/#{20_260_101_000_000 + version}_#{name.underscore}.sql"), text)
  end

  def problems(root, *phones, models: []) = Ship::SchemaSafety.new(root: root, phones: phones, models: models).problems

  FIRST = 20_260_101_000_001

  test "a schema that only grows is safe for older builds" do
    in_schema do |root|
      assert_empty problems(root, FIRST)
      migration(root, 2, "AddColor", "add_column :notes, :color, :string")
      migration(root, 3, "AddDone", "add_column :notes, :done, :boolean, null: false, default: false")
      assert_empty problems(root, FIRST)
      assert_empty problems(root)
    end
  end

  test "a required column with no default is refused, for what is queued lacks it" do
    in_schema do |root|
      sql(root, 2, "AddOwner", "CREATE TABLE n2 (id varchar PRIMARY KEY, title varchar NOT NULL, body varchar, rank integer, owner varchar NOT NULL); INSERT INTO n2 SELECT id, title, body, rank, '' FROM notes; DROP TABLE notes; ALTER TABLE n2 RENAME TO notes;")
      migration(root, 2, "AddOwner", "execute 'x'")
      assert_match(/notes.owner is new and required/, problems(root, FIRST).join)
      assert_empty problems(root, 20_260_101_000_002)
    end
  end

  class UpcastedNote
    def self.table_name = "notes"
    def self.instant_record_outbox_upcasters = [{ from: nil, to: nil, operation: nil, transform: ->(changes) { changes.except("body", "title") } }]
  end

  test "a column that is gone needs an upcaster, and one an old build must be given is refused with one" do
    in_schema do |root|
      sql(root, 2, "DropBody", "ALTER TABLE notes DROP COLUMN body;")
      migration(root, 2, "DropBody", "execute 'x'")
      assert_match(/upcast_outbox/, problems(root, FIRST).join)
      assert_empty problems(root, FIRST, models: [UpcastedNote.name])
      sql(root, 3, "DropTitle", "ALTER TABLE notes DROP COLUMN title;")
      migration(root, 3, "DropTitle", "execute 'x'")
      assert_match(/notes.title is gone, and a build/, problems(root, FIRST, models: [UpcastedNote.name]).join)
      assert_empty problems(root, 20_260_101_000_003, models: [UpcastedNote.name])
    end
  end

  test "another type, an older schema and a lock that is missing are refused" do
    in_schema do |root|
      assert_match(/this one is older/, problems(root, FIRST + 50).join)
      assert_match(/older than any/, problems(root, 5).join)
      sql(root, 2, "Retype", "CREATE TABLE n2 (id varchar PRIMARY KEY, title varchar NOT NULL, body varchar, rank varchar); INSERT INTO n2 SELECT * FROM notes; DROP TABLE notes; ALTER TABLE n2 RENAME TO notes;")
      migration(root, 2, "Retype", "execute 'x'")
      assert_match(/notes.rank was integer/, problems(root, FIRST).join)
      FileUtils.rm(InstantRecord::Compiler::SchemaLock.path(root))
      assert_match(/schema:lock/, problems(root, FIRST).join)
      assert_empty problems(root, 20_260_101_000_002)
    end
  end

  test "a migration merged late, under the number phones have, is refused" do
    in_schema do |root|
      last = migration(root, 3, "AddColor", "add_column :notes, :color, :string")
      had = { "schema" => last, "versions" => Ship::SchemaSafety.versions(root) }
      assert_empty problems(root, had)
      number = migration(root, 2, "AddLate", "add_column :notes, :late, :string")
      assert_match(/Migration #{number} was not in a build/, problems(root, had).join)
    end
  end

  test "a new rule for rows, and one that is gone, are refused" do
    in_schema do |root|
      migration(root, 2, "Unique", "add_index :notes, :body, unique: true")
      assert_match(/one row for each body/, problems(root, FIRST).join)
      sql(root, 3, "Check", "CREATE TABLE n2 (id varchar PRIMARY KEY, title varchar, body varchar, rank integer CHECK (rank > 0)); INSERT INTO n2 SELECT * FROM notes; DROP TABLE notes; ALTER TABLE n2 RENAME TO notes;")
      migration(root, 3, "Check", "execute 'x'")
      found = problems(root, FIRST).join("\n")
      assert_match(/CHECK \(rank > 0\)/, found)
      assert_match(/notes.title may now be empty/, found)
    end
  end

  test "what differs is said in order: what is gone or changed, what is new, and the rules" do
    in_schema do |root|
      sql(root, 2, "Rules", <<~SQL)
        CREATE TABLE tags (id varchar PRIMARY KEY);
        CREATE TABLE n2 (id varchar NOT NULL PRIMARY KEY, title varchar, body varchar NOT NULL, rank text, owner varchar NOT NULL, color varchar, tag_id varchar REFERENCES tags(id));
        INSERT INTO n2 SELECT id, title, '', rank, '', NULL, NULL FROM notes;
        DROP TABLE notes;
        ALTER TABLE n2 RENAME TO notes;
        CREATE UNIQUE INDEX by_title ON notes (title) WHERE rank IS NOT NULL;
        CREATE UNIQUE INDEX by_lower ON notes (lower(body), id);
      SQL
      second = migration(root, 2, "Rules", "execute 'x'")
      rule = ->(text) { "notes now asks for #{text}, which rows and queued writes of schema #{FIRST} may not keep" }
      found = problems(root, FIRST)
      assert_equal [
        "notes.title may now be empty, and a build with schema #{FIRST} cannot store such a row",
        "notes.body is now required: a write a build with schema #{FIRST} has queued may have none",
        "notes.rank was integer in schema #{FIRST} and is text",
        "notes.owner is new and required, with no default: a write a build with schema #{FIRST} has queued lacks it"
      ], found.first(4)
      assert_equal ["a tags for tag_id", "one row for each an expression, id", "one row for each title of some"].map(&rule), found.drop(4).sort

      sql(root, 3, "NoRules", "DROP INDEX by_title; DROP INDEX by_lower;")
      migration(root, 3, "NoRules", "execute 'x'")
      assert_equal ["one row for each an expression, id", "one row for each title of some"].map { |text| "notes no longer asks for #{text}, which a build with schema #{second} still does of what it is sent" }, problems(root, second).sort
    end
  end

  class GoneNote < UpcastedNote
    def self.instant_record_outbox_upcasters = [{ from: nil, to: nil, operation: nil, transform: ->(_) { {} } }]
  end

  test "a table that is gone is refused, with an upcaster too" do
    in_schema do |root|
      sql(root, 2, "Tags", "CREATE TABLE tags (id varchar PRIMARY KEY);")
      second = migration(root, 2, "Tags", "execute 'x'")
      sql(root, 3, "NoNotes", "DROP TABLE notes;")
      migration(root, 3, "NoNotes", "execute 'x'")
      assert_equal ["Schema #{second} has the table notes, which is gone"], problems(root, second, models: [GoneNote.name])
    end
  end

  test "schema version ignores commented-out define lines" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "db"))
      File.write(File.join(root, "db/schema.rb"), <<~RUBY)
        # ActiveRecord::Schema[8.0].define(version: 2025_01_01_000001) do
          # ActiveRecord::Schema[8.0].define(version: 2025_01_01_000002) do
        # note: foo # ActiveRecord::Schema.define(version: 2025_01_01_000003)
        ActiveRecord::Schema[8.0].define(
          # version: 2025_01_01_000004
          version: 2026_05_01_000009 # old .define(version: 1)
        ) do
        end
      RUBY
      assert_equal 20_260_501_000_009, Ship::SchemaSafety.version(root)
      assert_equal 20_260_501_000_009, InstantRecord::Compiler::BrowserMigrations.plan(root: root)["version"]

      File.write(File.join(root, "db/schema.rb"), "# ActiveRecord::Schema[8.0].define(version: 2025_01_01_000001) do\n")
      assert_nil Ship::SchemaSafety.version(root)
    end
  end

  test "ship decide refuses a build marker without a valid commit instead of skipping build changes" do
    in_app do |root|
      sha = ship(root).head
      put(root, Ship::Marker::FILE => JSON.pretty_generate(
        "build" => { "at" => 10 },
        "release" => { "commit" => sha, "at" => 20 }
      ))
      put(root, "native/ios/Shop/ShopApp.swift" => "// changed\n")

      error = assert_raises(Ship::Refused) { ship(root).decide }
      assert_match(/build entry without a commit/, error.message)
    end
  end

  test "schema versions handles corrupt or malformed lockfile with ArgumentError" do
    Dir.mktmpdir do |root|
      assert_nil Ship::SchemaSafety.versions(root)

      lock = InstantRecord::Compiler::SchemaLock.path(root)
      FileUtils.mkdir_p(File.dirname(lock))
      ["{", "[]", '"str"', JSON.generate(versions: "bad"), JSON.generate({}), JSON.generate(versions: [1]), JSON.generate(versions: [{}]), JSON.generate(versions: [{ version: [] }])].each do |body|
        File.write(lock, body)
        assert_raises(ArgumentError, "expected ArgumentError for #{body.inspect}") { Ship::SchemaSafety.versions(root) }
      end
    end
  end

  test "schema safety coerces stringified phone versions when checking late migrations" do
    in_schema do |root|
      last = migration(root, 3, "AddColor", "add_column :notes, :color, :string")
      had = { "schema" => last, "versions" => Ship::SchemaSafety.versions(root).map(&:to_s) }
      assert_empty problems(root, had)
      number = migration(root, 2, "AddLate", "add_column :notes, :late, :string")
      assert_match(/Migration #{number} was not in a build/, problems(root, had).join)

      ["1", {}, 123, ["abc"], [nil], [[]]].each do |bad_versions|
        malformed = { "schema" => last, "versions" => bad_versions }
        assert_raises(ArgumentError, "expected ArgumentError for versions=#{bad_versions.inspect}") do
          problems(root, malformed)
        end
      end
    end
  end

  test "schema safety extracts deeply nested and quoted-paren CHECK constraints without truncation" do
    in_schema do |root|
      nested_check = "CHECK (length(trim(coalesce(lower(title), ''))) > 0)"
      quoted_check = %q{CHECK (body != ')' AND body != 'it''s (ok)' AND "col)""name" != 'a)b')}
      commented_check = "CHECK /* non-negative */ (rank >= 0 /* ) */ -- )\n)"
      bracket_backtick_check = "CHECK ([br)col] != '' AND `bt)``col` != '')"
      sql(root, 2, "ComplexChecks", <<~SQL)
        CREATE TABLE n2 (
          -- CHECK (fake_line_comment)
          /* CHECK (fake_block_comment) */
          id varchar PRIMARY KEY,
          title varchar NOT NULL #{nested_check},
          body varchar DEFAULT 'CHECK (not_a_constraint)' #{quoted_check},
          rank integer #{commented_check},
          "col)""name" varchar,
          [br)col] varchar,
          `bt)``col` varchar #{bracket_backtick_check}
        );
        INSERT INTO n2 SELECT id, title, body, rank, NULL, NULL, NULL FROM notes;
        DROP TABLE notes;
        ALTER TABLE n2 RENAME TO notes;
      SQL
      second = migration(root, 2, "ComplexChecks", "execute 'x'")
      added = problems(root, FIRST)
      assert_includes added, "notes now asks for #{nested_check}, which rows and queued writes of schema #{FIRST} may not keep"
      assert_includes added, "notes now asks for #{quoted_check}, which rows and queued writes of schema #{FIRST} may not keep"
      assert_includes added, "notes now asks for #{commented_check}, which rows and queued writes of schema #{FIRST} may not keep"
      assert_includes added, "notes now asks for #{bracket_backtick_check}, which rows and queued writes of schema #{FIRST} may not keep"
      refute added.any? { |msg| msg.include?("not_a_constraint") || msg.include?("fake_line_comment") || msg.include?("fake_block_comment") }

      sql(root, 3, "DropChecks", <<~SQL)
        CREATE TABLE n2 (
          id varchar PRIMARY KEY,
          title varchar NOT NULL,
          body varchar DEFAULT 'CHECK (not_a_constraint)',
          rank integer,
          "col)""name" varchar,
          [br)col] varchar,
          `bt)``col` varchar
        );
        INSERT INTO n2 SELECT id, title, body, rank, "col)""name", [br)col], `bt)``col` FROM notes;
        DROP TABLE notes;
        ALTER TABLE n2 RENAME TO notes;
      SQL
      migration(root, 3, "DropChecks", "execute 'x'")
      removed = problems(root, second)
      assert_includes removed, "notes no longer asks for #{nested_check}, which a build with schema #{second} still does of what it is sent"
      assert_includes removed, "notes no longer asks for #{quoted_check}, which a build with schema #{second} still does of what it is sent"
      assert_includes removed, "notes no longer asks for #{commented_check}, which a build with schema #{second} still does of what it is sent"
      assert_includes removed, "notes no longer asks for #{bracket_backtick_check}, which a build with schema #{second} still does of what it is sent"
    end
  end

  # ---- The tasks

  def run_task(root, task, env = {}, stub: "")
    script = <<~RUBY
      $LOAD_PATH.unshift(#{File.expand_path("../lib", __dir__).inspect})
      require "rake"
      require "pathname"
      require "active_support/all"
      require "active_support/ordered_options"
      require "instant_record"
      module Rails
        def self.root = Pathname(#{root.inspect})
        def self.application
          @application ||= begin
            cfg = Struct.new(:instant_record, :paths).new(ActiveSupport::OrderedOptions.new, { "db/migrate" => Struct.new(:existent).new([File.join(#{root.inspect}, "db/migrate")]) })
            Struct.new(:config) { def eager_load! = nil }.new(cfg)
          end
        end
      end
      def InstantRecord.syncable_models = []
      Rake::Task.define_task(:environment)
      Rake::Task.define_task("instant_record:compile") { puts "COMPILED" }
      Rake::Task.define_task("instant_record:native", [:target]) { |_, given| puts "NATIVE \#{given[:target]}" }
      load #{File.expand_path("../lib/tasks/instant_record_ship.rake", __dir__).inspect}
      def system(*command) = (puts("RAN " + command.join(" ")); $archived)
      $archived = true
      #{stub}
      Rake::Task[#{task.inspect}].invoke
    RUBY
    out, status = Open3.capture2e({ "INSTANT_RECORD_RELEASE_KEY" => nil, "RAKEOPT" => nil }.merge(env), RbConfig.ruby, "-e", script)
    [out, status.success?]
  end

  def in_shop
    in_app(FILES.merge(".gitignore" => "config/native_release.key\npublic/native_release\ntmp\n", "app/views/todos/index.html.erb" => "x")) do |root|
      InstantRecord::Native::Release.write_key(File.join(root, "config/native_release.key"))
      migration(root, 1, "CreateNotes", "create_table(:notes, id: :string) { |t| t.string :title }")
      put(root, "tmp/instant_record/compiled/web/dist/index.html" => "<h1>x</h1>")
      commit(root)
      yield root
    end
  end

  def state(root) = git(root, "status", "--porcelain", "--ignored") + Dir[File.join(root, "{config,public}/**/*")].sort.join

  test "ship is a dry run unless told, then archives, with built filled, and waits to be told it was uploaded" do
    in_shop do |root|
      before = state(root)
      out, ok = run_task(root, "instant_record:ship")
      assert ok, out
      assert_match(/Decision: an app store build.*dry run/m, out)
      assert_equal before, state(root), "a dry run changes nothing"

      out, ok = run_task(root, "instant_record:ship", { "ACT" => "1" }, stub: "$archived = false")
      refute ok, out
      assert_equal before, state(root), "an archive that fails leaves nothing"

      out, ok = run_task(root, "instant_record:ship", { "ACT" => "1" })
      assert ok, out
      assert_match(/NATIVE iphoneos.*RAN xcodebuild -project .*Shop.xcodeproj.* archive$/m, out)
      refute_match(/RAN .*(exportArchive|altool|deploy)/, out)
      assert_match(/Deploy first:.*-exportArchive/m, out)
      number = out[/Shop-(\d{14})\.xcarchive/, 1]
      assert_includes File.read(File.join(root, "native/ios/Shop/ShopApp.swift")), "built: #{number}, channel"

      out, ok = run_task(root, "instant_record:ship")
      refute ok, "one thing at a time: #{out}"
      commit(root)
      assert run_task(root, "instant_record:shipped").last
      assert_match(/Nothing|nothing to ship/, run_task(root, "instant_record:ship").first)
    end
  end

  test "ship signs a release for some, which can then be offered to all and recalled" do
    in_shop do |root|
      run_task(root, "instant_record:shipped", { "KIND" => "build" })
      put(root, "app/views/todos/index.html.erb" => "new")
      commit(root)
      whole = "InstantRecord::Compiler.define_singleton_method(:manifest) { |**| raise 'no routes' }"
      out, ok = run_task(root, "instant_record:ship", {}, stub: "require 'instant_record/compiler'\n#{whole}")
      assert ok, out
      assert_match(/could not be read.*Would compile, and sign release \d+ for 10% of stable/m, out)
      refute File.exist?(File.join(root, "public/native_release"))

      out, ok = run_task(root, "instant_record:ship", { "ACT" => "1", "PERCENT" => "25" }, stub: "require 'instant_record/compiler'\n#{whole}")
      assert ok, out
      assert_match(/COMPILED.*for 25% of stable/m, out)
      number = out[/Release (\d+)/, 1].to_i
      stages = InstantRecord::Native::ReleaseStages.new(out: File.join(root, "public/native_release"), key: File.read(File.join(root, "config/native_release.key")))
      assert_equal [{ "number" => number, "percent" => 25, "requires" => 1 }], stages.list("stable")["releases"]
      refute File.exist?(File.join(root, "public/native_release/release.json")), "that has no shares"

      assert run_task(root, "instant_record:release:offer", { "NUMBER" => number.to_s }).last
      assert File.exist?(File.join(root, "public/native_release/release.json"))
      assert run_task(root, "instant_record:release:renew").last
      out, ok = run_task(root, "instant_record:release:recall", { "NUMBER" => number.to_s })
      assert ok, out
      assert_equal [number], stages.recalled
      refute run_task(root, "instant_record:shipped").last, "nothing is pending any more"
      out, ok = run_task(root, "instant_record:ship", { "ACT" => "1" }, stub: "require 'instant_record/compiler'\n#{whole}")
      assert ok, out
      second = out[/Release (\d+)/, 1].to_i
      out, ok = run_task(root, "instant_record:shipped", { "DROP" => "1" })
      assert ok, out
      assert_equal [number, second], stages.recalled
      refute run_task(root, "instant_record:release:offer", { "NUMBER" => number.to_s }).last
      refute run_task(root, "instant_record:release:recall").last
      out, ok = run_task(root, "instant_record:ship", { "PERCENT" => "0" })
      refute ok, out
    end
  end

  test "what development alone reads reaches no phone" do
    classifier = InstantRecord::Native::Ship::Classifier.new(staged: nil, compiles: true, screens: true, releases: true, rules: nil)
    assert_equal :none, classifier.place("config/native_samples.yml").route
  end

  test "classifier normalizes leading dot-slash, validates rule route types, and handles dot-dot segments safely" do
    classifier = Ship::Classifier.new(staged: ["././app/views/todos/index.html.erb", "app/models/todo.rb"], rules: { "app/**" => :none })
    # Leading ./ and ././ are normalized for routing while preserving Place#path
    plain_classifier = Ship::Classifier.new(staged: ["././app/views/todos/index.html.erb", "app/models/todo.rb"])
    readme = plain_classifier.place("./README.md")
    assert_equal [:none, "./README.md"], [readme.route, readme.path]
    nested_dot = plain_classifier.place("././app/views/todos/index.html.erb")
    assert_equal [:release, "././app/views/todos/index.html.erb"], [nested_dot.route, nested_dot.path]

    # Invalid rule route types raise ArgumentError (not NoMethodError)
    [123, [:none], { a: 1 }, nil, true].each do |bad_route|
      assert_raises(ArgumentError, "expected ArgumentError for #{bad_route.inspect}") do
        Ship::Classifier.new(staged: nil, rules: { "x" => bad_route })
      end
    end

    # Embedded .. escaping the app root routes to :build as outside the app (even with an app/** rule)
    ["app/../../outside.rb", "a/b/../../../outside.rb", "..", "./../outside.rb"].each do |escaping|
      placed = classifier.place(escaping)
      assert_equal :build, placed.route, escaping
      assert_equal "outside the app, so what uses it is not known", placed.why, escaping
      assert_equal escaping, placed.path
    end

    # Explicit outside rule matches normalized escaping paths
    outside_rule_classifier = Ship::Classifier.new(staged: nil, rules: { "../gems/**" => :none })
    assert_equal :none, outside_rule_classifier.place("app/../../gems/thing.rb").route

    # Embedded .. staying inside the app cannot bypass :build or :release
    screen = plain_classifier.place("app/models/../screens/x.rb")
    assert_equal :build, screen.route
    bridge_header = plain_classifier.place("docs/../native/ios/Shop/Bridge.h")
    assert_equal :build, bridge_header.route
    gemfile = plain_classifier.place("docs/../Gemfile")
    assert_equal :build, gemfile.route
    view = plain_classifier.place("app/models/../views/todos/index.html.erb")
    assert_equal :release, view.route
  end

  test "a key that is in git, or is about to be, signs nothing" do
    in_shop do |root|
      shipping = InstantRecord::Native::Ship.new(root: root)
      key = File.join(root, "config/native_release.key")
      assert_nil shipping.require_secret(key)
      assert_nil shipping.require_secret("/nowhere/else.key")
      put(root, ".gitignore" => "tmp\n")
      assert_match(/Add config\/native_release.key to .gitignore/, assert_raises(InstantRecord::Native::Ship::Refused) { shipping.require_secret(key) }.message)
      commit(root)
      assert_match(/is in git/, assert_raises(InstantRecord::Native::Ship::Refused) { shipping.require_secret(key) }.message)
      out, ok = run_task(root, "instant_record:ship", { "ACT" => "1" })
      refute ok, out
      assert_match(/is in git/, out)
    end
  end

  test "require_secret catches keys reached through symlinks and relative paths" do
    Dir.mktmpdir do |outside_dir|
      outside_dir = File.realpath(outside_dir)

      # 1. Symlinked parent directory (e.g. symlink to repo root)
      in_shop do |root|
        shipping = Ship.new(root: root)
        repo_link = File.join(outside_dir, "repo_link")
        File.symlink(root, repo_link)
        via_link = File.join(repo_link, "config/native_release.key")

        assert_nil shipping.require_secret(via_link)
        put(root, ".gitignore" => "tmp\n")
        assert_match(%r{Add config/native_release\.key to \.gitignore}, assert_raises(Ship::Refused) { shipping.require_secret(via_link) }.message)
        commit(root)
        assert_match(/is in git/, assert_raises(Ship::Refused) { shipping.require_secret(via_link) }.message)
      end

      # 2. Outside symlink pointing to a tracked or unignored key inside the repo
      in_shop do |root|
        shipping = Ship.new(root: root)
        outside_link = File.join(outside_dir, "outside_link.key")
        File.symlink(File.join(root, "config/native_release.key"), outside_link)

        assert_nil shipping.require_secret(outside_link)
        put(root, ".gitignore" => "tmp\n")
        assert_match(%r{Add config/native_release\.key to \.gitignore}, assert_raises(Ship::Refused) { shipping.require_secret(outside_link) }.message)
        commit(root)
        assert_match(/is in git/, assert_raises(Ship::Refused) { shipping.require_secret(outside_link) }.message)
      end

      # 3. Inside symlink pointing to an outside key file (refused when unignored/tracked, allowed when ignored)
      in_shop do |root|
        shipping = Ship.new(root: root)
        outside_key = File.join(outside_dir, "real_outside.key")
        InstantRecord::Native::Release.write_key(outside_key)
        inside_link = File.join(root, "config/linked_release.key")
        File.symlink(outside_key, inside_link)

        assert_match(%r{Add config/linked_release\.key to \.gitignore}, assert_raises(Ship::Refused) { shipping.require_secret(inside_link) }.message)
        put(root, ".gitignore" => "config/native_release.key\nconfig/linked_release.key\npublic/native_release\ntmp\n")
        assert_nil shipping.require_secret(inside_link)

        git(root, "add", "-f", "config/linked_release.key")
        assert_match(/is in git/, assert_raises(Ship::Refused) { shipping.require_secret(inside_link) }.message)

        # Inside symlink pointing to an inside file requires both link and target to be ignored
        inner_target = File.join(root, "config/inner_target.key")
        InstantRecord::Native::Release.write_key(inner_target)
        inner_link = File.join(root, "config/inner_link.key")
        File.symlink(inner_target, inner_link)
        put(root, ".gitignore" => "config/native_release.key\nconfig/linked_release.key\nconfig/inner_link.key\npublic/native_release\ntmp\n")
        assert_match(%r{Add config/inner_target\.key to \.gitignore}, assert_raises(Ship::Refused) { shipping.require_secret(inner_link) }.message)
        put(root, ".gitignore" => "config/native_release.key\nconfig/linked_release.key\nconfig/inner_link.key\nconfig/inner_target.key\npublic/native_release\ntmp\n")
        assert_nil shipping.require_secret(inner_link)

        # Broken symlink and symlink loop do not raise Errno::ENOENT / Errno::ELOOP
        broken = File.join(outside_dir, "broken.key")
        File.symlink(File.join(outside_dir, "missing.key"), broken)
        assert_nil shipping.require_secret(broken)

        loop_a = File.join(outside_dir, "loop_a.key")
        loop_b = File.join(outside_dir, "loop_b.key")
        File.symlink(loop_b, loop_a)
        File.symlink(loop_a, loop_b)
        assert_nil shipping.require_secret(loop_a)
      end

      # 4. Relative paths resolved against @root (even when Dir.pwd != @root) and Dir.pwd
      in_shop do |root|
        shipping = Ship.new(root: root)
        assert_nil shipping.require_secret("config/native_release.key")
        put(root, ".gitignore" => "tmp\n")
        assert_match(%r{Add config/native_release\.key to \.gitignore}, assert_raises(Ship::Refused) { shipping.require_secret("config/native_release.key") }.message)
        commit(root)
        assert_match(/is in git/, assert_raises(Ship::Refused) { shipping.require_secret("config/native_release.key") }.message)
      end

      in_app(FILES.merge(".gitignore" => "config/native_release.key\ntmp\n"), sub: "web") do |root, top|
        InstantRecord::Native::Release.write_key(File.join(root, "config/native_release.key"))
        shipping = Ship.new(root: root)
        Dir.chdir(top) do
          assert_nil shipping.require_secret("web/config/native_release.key")
          put(root, ".gitignore" => "tmp\n")
          assert_match(%r{Add web/config/native_release\.key to \.gitignore}, assert_raises(Ship::Refused) { shipping.require_secret("web/config/native_release.key") }.message)
          commit(top)
          assert_match(/is in git/, assert_raises(Ship::Refused) { shipping.require_secret("web/config/native_release.key") }.message)
        end
      end

      # Literal '~' and '~/...' relative paths inside the repo are still checked
      # even when File.expand_path succeeds, because File.read opens them literally.
      in_app(FILES) do |root|
        InstantRecord::Native::Release.write_key(File.join(root, "~/native_release.key"))
        shipping = Ship.new(root: root)
        Dir.chdir(root) do
          assert_match(%r{Add ~/native_release\.key to \.gitignore}, assert_raises(Ship::Refused) { shipping.require_secret("~/native_release.key") }.message)
          commit(root)
          assert_match(/is in git/, assert_raises(Ship::Refused) { shipping.require_secret("~/native_release.key") }.message)
        end
      end

      # Multi-hop symlink chains inside the repo check every intermediate symlink.
      in_app(FILES.merge(".gitignore" => "config/link1.key\ntmp\n")) do |root|
        outside = File.join(outside_dir, "multi-hop-outside.key")
        InstantRecord::Native::Release.write_key(outside)
        FileUtils.mkdir_p(File.join(root, "config"))
        link2 = File.join(root, "config/link2.key")
        link1 = File.join(root, "config/link1.key")
        File.symlink(outside, link2)
        File.symlink("link2.key", link1)

        shipping = Ship.new(root: root)
        assert_match(%r{Add config/link2\.key to \.gitignore}, assert_raises(Ship::Refused) { shipping.require_secret(link1) }.message)
        commit(root)
        assert_match(/is in git/, assert_raises(Ship::Refused) { shipping.require_secret(link1) }.message)
      end
    end
  end

  test "a new key is ignored from the start" do
    in_app(FILES) do |root|
      put(root, ".dockerignore" => "tmp\n")
      stub = "load #{File.expand_path("../lib/tasks/instant_record.rake", __dir__).inspect}"
      out, ok = run_task(root, "instant_record:release_key", {}, stub: stub)
      assert ok, out
      [".gitignore", ".dockerignore"].each { |name| assert_includes File.readlines(File.join(root, name), chomp: true), "/config/native_release.key" }
      assert_nil InstantRecord::Native::Ship.new(root: root).require_secret(File.join(root, "config/native_release.key"))
    end
  end

  test "ship refuses a release whose schema is not safe, dry run or not" do
    in_shop do |root|
      FileUtils.rm_rf(File.join(root, "app/screens"))
      commit(root)
      run_task(root, "instant_record:shipped", { "KIND" => "build" })
      commit(root)
      sql(root, 2, "DropTitle", "ALTER TABLE notes DROP COLUMN title;")
      migration(root, 2, "DropTitle", "execute 'x'")
      commit(root)
      [{}, { "ACT" => "1" }].each do |env|
        out, ok = run_task(root, "instant_record:ship", env)
        refute ok, out
        assert_match(/Schema:.*upcast_outbox/, out)
        assert_match(/Refused: a release/, out)
        refute_includes out, "COMPILED"
      end
    end
  end

  test "SwiftScanner exposes scanning helpers and preserves Ship constants" do
    assert_same Ship::SwiftScanner::RELEASES, Ship::RELEASES
    assert_same Ship::SwiftScanner::BUILT, Ship::BUILT
    assert_same Ship::SwiftScanner::NAMED, Ship::NAMED

    source = <<~SWIFT
      // Releases(built: 1)
      let label = "Releases(built: 2)"
      let active = Releases(source: s, built: 42)
      let missing = Releases(source: s, built: current)
    SWIFT

    assert Ship::SwiftScanner.named?(source)
    refute Ship::SwiftScanner.named?("let r: Releases? = nil\n// Releases(built: 1)\n")
    blank = Ship::SwiftScanner.uncommented(source)
    assert_equal source.length, blank.length
    refute_includes blank, "built: 1"
    refute_includes blank, "built: 2"
    assert_includes blank, "built: 42"

    ranges = Ship::SwiftScanner.numbers(source)
    assert_equal 2, ranges.length
    assert_equal "42", source[ranges[0]]
    assert_nil ranges[1]
    assert_equal source.sub("built: 42", "built: 99"), Ship::SwiftScanner.fill(source, 99)
  end
end
