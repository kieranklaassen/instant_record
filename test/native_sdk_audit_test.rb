require "test_helper"
require "instant_record/native/sdk_audit"
require "stringio"
require "tmpdir"

# The audit's reading and judging, with no Xcode.
class NativeSdkAuditTest < ActiveSupport::TestCase
  Audit = InstantRecord::Native::SdkAudit
  ROOT = File.expand_path("..", __dir__)
  GRAPH = JSON.parse(File.read(File.expand_path("fixtures/native_sdk/SwiftUI.symbols.json", __dir__)))

  test "views are the public types that conform to View, by their whole name" do
    assert_equal %w[Button ButtonStyleConfiguration.Label], Audit::Graph.views([GRAPH])
  end

  test "a modifier is named once and stays while one form of it is not deprecated" do
    assert_equal %w[glassEffect padding], Audit::Graph.modifiers([GRAPH])
  end

  test "several graphs are read as one" do
    types, relations = { "symbols" => GRAPH["symbols"] }, { "relationships" => GRAPH["relationships"] }
    assert_equal Audit::Graph.views([GRAPH]), Audit::Graph.views([types, relations])
  end

  test "a symbol with no place is missing and one the SDK lost is stale" do
    coverage = coverage("views" => { "view" => %w[Button Old] }, "modifiers" => { "internal" => ["padding"] })
    assert_equal({ "views" => ["New"], "modifiers" => [], "frameworks" => ["MapKit"] }, coverage.missing(symbols(views: %w[Button New])))
    assert_equal ["Old"], coverage.stale(symbols(views: %w[Button New]))["views"]
  end

  test "a claim must name what the sources hold" do
    good = coverage("views" => { "covered" => { "Button" => "button" } },
                    "modifiers" => { "covered" => { "glassEffect" => "styled glass", "toolbarTitleMenu" => "page native_bar" } },
                    "frameworks" => { "covered" => { "Network" => "capability network.status" } })
    assert_empty good.problems(ROOT)

    ["hologram", "styled hologram", "capability hologram.show", "page hologram", "odd glass", "control"].each do |claim|
      found = coverage("views" => { "covered" => { "Button" => claim } }).problems(ROOT)
      assert_equal ["views: Button is covered by #{claim}, which is not in the sources"], found
    end
  end

  test "a value another switch reads is no styled name" do
    styled = Audit::Sources.new(ROOT).names("styled")
    assert_includes styled, "glass"
    assert_includes styled, "truncate"
    refute_includes styled, "prominent"
    refute_includes styled, "largeTitle"
  end

  test "a gesture is claimed by its method" do
    assert_empty coverage("modifiers" => { "covered" => { "gesture" => "gesture on_drag" } }).problems(ROOT)
    assert_equal ["modifiers: gesture is covered by gesture styled, which is not in the sources"],
                 coverage("modifiers" => { "covered" => { "gesture" => "gesture styled" } }).problems(ROOT)
  end

  test "the table of styles is the one it writes, and check says when it is not" do
    assert_includes File.read(File.join(ROOT, Audit::STYLES_PAGE)), Audit.styles_table, "run rake native:audit"
    in_a_copy do |root|
      FileUtils.mkdir_p(File.join(root, "docs/ios"))
      Audit::PARTS.values_at("styled", "motion", "generated").each do |path|
        FileUtils.mkdir_p(File.join(root, File.dirname(path)))
        FileUtils.cp(File.join(ROOT, path), File.join(root, path))
      end
      page = File.join(root, Audit::STYLES_PAGE)
      File.write(page, "Before\n#{Audit::STYLES_FROM}\nold\n#{Audit::STYLES_TO}\nAfter\n")
      assert_equal ["docs/ios/elements.md is out of date: run rake native:audit"], Audit.styles(root, true)
      assert_empty Audit.styles(root, false)
      assert_equal "Before\n#{Audit.styles_table}\nAfter\n", File.read(page)
      File.write(page, "no marks")
      assert_equal ["docs/ios/elements.md has lost the marks its table stands between"], Audit.styles(root, false)
    end
  end

  test "what is called covered must be used by the renderer" do
    found = coverage("modifiers" => { "covered" => { "colorEffect" => "search_field" } }).problems(ROOT)
    assert_equal ["modifiers: colorEffect is called covered, and no Swift source of the renderer uses it"], found
  end

  test "a name in two places, an unknown status and a missing reason are told" do
    found = coverage("views" => { "view" => ["Button"], "internal" => ["Button"], "maybe" => ["Text"], "wont" => ["Table"], "covered" => ["List"] }).problems(ROOT)
    assert_equal ["views: Button is classified twice", "views: Text has the unknown status maybe", "views: Table needs a reason", "views: List does not say what covers it"], found
  end

  test "the checked in file is true, and the page is the one it writes" do
    coverage = Audit::Coverage.load(File.join(ROOT, Audit::COVERAGE))
    assert_empty coverage.problems(ROOT)
    assert_equal Audit::Page.write(coverage), File.read(File.join(ROOT, Audit::PAGE)), "run rake native:audit"
  end

  # What stands for no modifier of its own.
  UNMATCHED = %w[appear stagger trigger shown when gesture].freeze

  test "every styled name is in the checked in file" do
    text = File.read(File.join(ROOT, Audit::COVERAGE))
    missing = (Audit::Sources.new(ROOT).names("styled").uniq - UNMATCHED).reject { |name| text.match?(/styled #{Regexp.escape(name)}(?![\w-])/) }
    assert_empty missing
  end

  test "check fails on an unclassified symbol and writes nothing" do
    in_a_copy do |root|
      out = StringIO.new
      refute Audit.run(root: root, check: true, symbols: symbols(views: ["Hologram"]), out: out)
      assert_includes out.string, "views: Hologram is not classified"
      refute File.exist?(File.join(root, Audit::PAGE))
    end
  end

  test "a run writes the page, after which check passes" do
    in_a_copy do |root|
      known = symbols(views: ["Button"])
      assert Audit.run(root: root, symbols: known, out: StringIO.new)
      assert_includes File.read(File.join(root, Audit::PAGE)), "| view | 1 | 0 | 1 |"
      assert Audit.run(root: root, check: true, symbols: known, out: StringIO.new)
    end
  end

  test "check fails on a page that is out of date" do
    in_a_copy do |root|
      FileUtils.mkdir_p(File.join(root, "docs/ios"))
      File.write(File.join(root, Audit::PAGE), "old")
      out = StringIO.new
      refute Audit.run(root: root, check: true, symbols: nil, out: out)
      assert_includes out.string, "out of date"
    end
  end

  test "without Xcode the file alone is checked, and that is said" do
    in_a_copy do |root|
      out = StringIO.new
      assert Audit.run(root: root, symbols: nil, out: out)
      assert_includes out.string, "the SDK was not read"
    end
  end

  test "no Xcode is no error" do
    path = ENV["PATH"]
    ENV["PATH"] = ""
    assert_nil Audit::Extraction.call
  ensure
    ENV["PATH"] = path
  end

  private

  def coverage(data) = Audit::Coverage.new(data)

  def symbols(views: []) = Audit::Symbols.new(views: views, modifiers: ["padding"], frameworks: ["MapKit"], version: "99.0")

  def in_a_copy
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "native/ios"))
      File.write(File.join(root, Audit::COVERAGE), <<~YAML)
        sdk: "99.0"
        views: { view: [Button] }
        modifiers: { internal: [padding] }
        frameworks: { view: [MapKit] }
      YAML
      yield root
    end
  end
end
