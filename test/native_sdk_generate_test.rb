require "test_helper"
require "instant_record/native/node"
require "instant_record/native/sdk_generate"
require "stringio"
require "tmpdir"

# The generator, on symbols shaped as the SDK's, with no Xcode.
class NativeSdkGenerateTest < ActiveSupport::TestCase
  Generate = InstantRecord::Native::SdkGenerate
  Vocabulary = InstantRecord::Native::Vocabulary
  ROOT = File.expand_path("..", __dir__)

  def symbol(kind, path, declaration, since: nil, constraints: nil)
    {
      "kind" => { "identifier" => "swift.#{kind}" }, "pathComponents" => path, "accessLevel" => "public",
      "declarationFragments" => [{ "spelling" => declaration }],
      "availability" => since ? [{ "domain" => "iOS", "introduced" => { "major" => since.to_i, "minor" => (since % 1 * 10).round } }] : [],
      "swiftExtension" => constraints ? { "constraints" => constraints } : {}
    }
  end

  def modifier_symbol(declaration, since: nil)
    name, labels = declaration[/func (\w+)/, 1], "(_:)"
    symbol("method", ["View", "#{name}#{labels}"], "nonisolated func #{declaration.delete_prefix('func ')}", since: since)
  end

  def reader
    Generate::Reader.new([{ "symbols" => [
      symbol("type.property", %w[Edge.Set top], "static let top: Edge.Set"),
      symbol("type.property", %w[Edge.Set all], "static let all: Edge.Set"),
      symbol("type.property", %w[Edge.Set rawValue], "let rawValue: Int8"),
      symbol("enum.case", %w[Visibility hidden], "case hidden"),
      symbol("type.property", %w[Visibility later], "static var later: Visibility", since: 27),
      symbol("type.property", %w[ToggleStyle switch], "static var `switch`: SwitchToggleStyle { get }", constraints: [{ "kind" => "sameType", "lhs" => "Self" }]),
      modifier_symbol("func edgeStyle(_ style: Visibility?, for edges: Edge.Set = .all) -> some View", since: 26),
      modifier_symbol("func toggleStyle<S>(_ style: S) -> some View where S : ToggleStyle"),
      modifier_symbol("func onThing(_ action: @escaping () -> Void) -> some View"),
      modifier_symbol("func named(_ title: Text) -> some View"),
      modifier_symbol("func named<S>(_ title: S, when flag: Bool = true) -> some View where S : StringProtocol")
    ] }])
  end

  def written(name) = Generate.modifier(reader, name, reader.forms.fetch(name))

  test "a modifier is named in Ruby as it is in Swift" do
    assert_equal "scroll-edge-effect-style", Generate.style("scrollEdgeEffectStyle")
    assert_equal "rotation3d-effect", Generate.style("rotation3dEffect")
  end

  test "enum cases, static members and protocol styles become words" do
    edge = written("edgeStyle")
    assert_equal [%w[hidden later], %w[top all]], edge.params.map { |one| one.members.keys }
    assert_equal [true, false], edge.params.map(&:required?)
    assert_equal ["switch"], written("toggleStyle").params.first.members.keys
  end

  test "what takes a closure is left to be designed" do
    assert_nil written("onThing")
  end

  test "the Swift asks for the iOS each name arrived in, and keeps Swift's defaults" do
    swift = Generate::Swift.write([written("edgeStyle"), written("toggleStyle"), written("named")], "27.2")
    assert_includes swift, "guard #available(iOS 26.0, *) else { return view }"
    assert_includes swift, 'case "later": if #available(iOS 27.0, *) { a0 = .later } else { return view }'
    assert_includes swift, "case nil: a1 = .all"
    assert_includes swift, "return AnyView(view.edgeStyle(a0, for: a1))"
    assert_includes swift, 'case "switch": return AnyView(view.toggleStyle(.`switch`))'
    # Words take the rest of a value, so what Swift defaults after them stays Swift's.
    assert_includes swift, "return AnyView(view.named(a0))"
    assert_includes swift, 'static let names: Set<String> = ['
  end

  test "Ruby is told what each value may be" do
    ruby = Generate::Ruby.write([written("edgeStyle"), written("named")], "27.2")
    assert_includes ruby, '"edge-style" => [[:words, "hidden later", false], [:words, "top all", true]]'
    assert_includes ruby, '"named" => [[:text, "", false]]'
  end

  test "coverage moves what was written, and takes back what no longer is" do
    text = "sdk: \"27.2\"\n\nmodifiers:\n  covered:\n    badge: styled badge\n    gone: styled gone\n  view:\n    alert: \"confirm asks\"\n    edgeStyle:\n  wont:\n    other: no\n\nframeworks:\n  view:\n"
    moved = Generate::Ledger.write(text, [written("edgeStyle")], ["gone"])
    assert_equal "sdk: \"27.2\"\n\nmodifiers:\n  covered:\n    badge: styled badge\n    edgeStyle: styled edge-style\n  view:\n    alert: \"confirm asks\"\n    gone:\n  wont:\n    other: no\n\nframeworks:\n  view:\n", moved
  end

  test "the checked in Swift and Ruby name the same styles" do
    assert_equal Generate.generated(ROOT).sort, Vocabulary::GENERATED.keys.sort
    assert_not_empty Vocabulary::GENERATED
  end

  test "a generated style is checked as one written by hand is" do
    assert_nil Vocabulary.problem("scroll-edge-effect-style", "soft top")
    assert_nil Vocabulary.problem("tab-bar-minimize-behavior", "onScrollDown")
    assert_nil Vocabulary.problem("inspector-column-width", "- 280")
    assert_match "values in order", Vocabulary.problem("scroll-edge-effect-style", "soft")
    assert Vocabulary.problem("tab-bar-minimize-behavior", "sideways")
  end

  test "a run writes the three files, and the same ones again" do
    Dir.mktmpdir do |root|
      paths = [Generate::SWIFT, Generate::RUBY, InstantRecord::Native::SdkAudit::COVERAGE]
      paths.each { |path| FileUtils.mkdir_p(File.join(root, File.dirname(path))) }
      File.write(File.join(root, paths.last), "modifiers:\n  view:\n    edgeStyle:\n    onThing:\n  covered:\n    x: styled x\n")
      graphs = [{ "symbols" => reader.forms.values.flatten }, { "symbols" => [symbol("enum.case", %w[Visibility hidden], "case hidden")] }]
      out = StringIO.new
      Generate.run(root: root, graphs: graphs, sdk: "27.2", out: out)
      first = paths.map { |path| File.read(File.join(root, path)) }
      assert_includes out.string, "1 modifiers written, 1 need a Ruby shape designed."
      assert_includes first.last, "    edgeStyle: styled edge-style\n"
      Generate.run(root: root, graphs: graphs, sdk: "27.2", out: StringIO.new)
      assert_equal first, paths.map { |path| File.read(File.join(root, path)) }
    end
  end
end
