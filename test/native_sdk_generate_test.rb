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

  test "iOS versions compare numerically and keep multi-digit minor versions intact" do
    v = ->(major, minor = nil, patch = nil) do
      intro = { "major" => major }
      intro["minor"] = minor unless minor.nil?
      intro["patch"] = patch unless patch.nil?
      {
        "kind" => { "identifier" => "swift.method" },
        "pathComponents" => ["View", "sample(_:)"],
        "accessLevel" => "public",
        "declarationFragments" => [{ "spelling" => "func sample(_ style: SampleStyle) -> some View" }],
        "availability" => [{ "domain" => "iOS", "introduced" => intro }]
      }
    end
    case_sym = ->(name, major, minor = nil, patch = nil) do
      intro = { "major" => major }
      intro["minor"] = minor unless minor.nil?
      intro["patch"] = patch unless patch.nil?
      {
        "kind" => { "identifier" => "swift.enum.case" },
        "pathComponents" => ["SampleStyle", name],
        "accessLevel" => "public",
        "declarationFragments" => [{ "spelling" => "case #{name}" }],
        "availability" => [{ "domain" => "iOS", "introduced" => intro }]
      }
    end

    r = Generate::Reader.new([{ "symbols" => [
      case_sym.call("base", 17, 0),
      case_sym.call("ten", 18, 10),
      case_sym.call("patched", 18, 2, 1),
      v.call(18, 10),
      v.call(18, 2)
    ] }])

    assert_equal Gem::Version.new("18.10"), r.since(v.call(18, 10))
    assert_operator r.since(v.call(18, 10)), :>, r.since(v.call(18, 2))
    assert_equal "26.0", r.since(v.call(26)).to_s
    assert_equal "18.10", r.since(v.call(18, 10)).to_s
    assert_equal "18.2.1", r.since(v.call(18, 2, 1)).to_s
    assert_equal "18.2", r.since(v.call(18, 2, 0)).to_s

    # Older 18.2 overload wins over newer 18.10 overload, and 18.10 / 18.2.1 enum cases keep their guards.
    mod = Generate.modifier(r, "sample", r.forms.fetch("sample"))
    assert_equal Gem::Version.new("18.2"), mod.since
    swift = Generate::Swift.write([mod], "27.2")
    assert_includes swift, "guard #available(iOS 18.2, *) else { return view }"
    assert_includes swift, 'case "ten": if #available(iOS 18.10, *) { a0 = .ten } else { return view }'
    assert_includes swift, 'case "patched": if #available(iOS 18.2.1, *) { a0 = .patched } else { return view }'
    assert_includes swift, 'case "base": a0 = .base'

    # A modifier introduced at FLOOR (17.0) emits no guard, while 18.10 emits 18.10.
    floor_mod = Generate.modifier(r, "sample", [v.call(17, 0)])
    refute_includes Generate::Swift.function(floor_mod), "guard #available"
    ten_mod = Generate.modifier(r, "sample", [v.call(18, 10)])
    assert_includes Generate::Swift.function(ten_mod), "guard #available(iOS 18.10, *) else { return view }"
  end

  test "Signature#split handles leading > and stray closing delimiters without negative depth" do
    sig = Generate::Signature.new(reader, modifier_symbol("func sample(_ a: Int) -> some View"))
    assert_equal [">", "a -"], sig.send(:split, ">, a -")
    assert_equal ["a)", "b", "c"], sig.send(:split, "a), b, c")
    assert_equal ["a > b", "c"], sig.send(:split, "a > b, c")
    assert_equal ["a]", "b"], sig.send(:split, "a], b")
    assert_equal ["_ f: (Int, Int) -> Void", "_ x: Int"], sig.send(:split, "_ f: (Int, Int) -> Void, _ x: Int")
  end

  test "Signature guards malformed declarations missing func, parens, or colon" do
    missing_func = symbol("method", ["View", "broken()"], "var broken: Int")
    missing_paren = symbol("method", ["View", "broken()"], "func broken -> some View")
    return_tuple = symbol("method", ["View", "broken()"], "func broken -> ()")
    unclosed_paren = symbol("method", ["View", "broken(_:)"], "func broken(_ x: Int")
    unclosed_generic = symbol("method", ["View", "broken(_:)"], "func broken<T(_ x: Int) -> some View")
    missing_colon = modifier_symbol("func broken(noType) -> some View")
    empty_type = modifier_symbol("func broken(label:) -> some View")
    zero_arg = symbol("method", ["View", "unredacted()"], "nonisolated func unredacted() -> some View")

    [missing_func, missing_paren, return_tuple, unclosed_paren, unclosed_generic].each do |bad|
      assert_nil Generate::Signature.new(reader, bad).params
      assert_nil Generate.modifier(reader, "broken", [bad])
    end
    assert_nil Generate::Signature.new(reader, missing_paren).send(:between, nil, "(", ")")

    assert_equal [], Generate::Signature.new(reader, zero_arg).params
    assert_equal [], Generate.modifier(reader, "unredacted", [zero_arg]).params

    colon_params = Generate::Signature.new(reader, missing_colon).params
    assert_equal 1, colon_params.size
    assert_equal :designed, colon_params.first.kind
    assert colon_params.first.required?
    assert_nil Generate.modifier(reader, "broken", [missing_colon])

    empty_type_params = Generate::Signature.new(reader, empty_type).params
    assert_equal :designed, empty_type_params.first.kind
    assert_nil Generate.modifier(reader, "broken", [empty_type])
  end

  test "Signature#generics uses bracket-aware splitting for <...> and where clauses" do
    inline_generic = modifier_symbol("func styled<A: Proto<Int, String>, B: ToggleStyle>(_ style: B) -> some View")
    tuple_inline = modifier_symbol("func styled<A: Proto<(Int, String)>, B: ToggleStyle>(_ style: B) -> some View")
    where_generic = modifier_symbol("func styled<A, B>(_ style: B) -> some View where A : Proto<(Int, String)>, B : ToggleStyle")
    where_angle = modifier_symbol("func styled<A, B>(_ style: B) -> some View where A : Proto<Int, String>, B : ToggleStyle")

    [inline_generic, tuple_inline, where_generic, where_angle].each do |sym|
      params = Generate::Signature.new(reader, sym).params
      assert_equal 1, params.size
      assert_equal :choice, params.first.kind
      assert_equal ["switch"], params.first.members.keys
      assert params.first.protocol
    end
  end

  test "Ledger.write raises ArgumentError when modifiers section is missing" do
    err = assert_raises(ArgumentError) do
      Generate::Ledger.write("sdk: \"27.2\"\nviews:\n  view:\n", [], [])
    end
    assert_match(/modifiers:/, err.message)

    minimal = Generate::Ledger.write("modifiers:\n", [written("edgeStyle")], [])
    assert_includes minimal, "    edgeStyle: styled edge-style\n"
  end
end
