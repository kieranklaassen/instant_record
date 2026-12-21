require "test_helper"
require "instant_record/compiler"
require "tmpdir"

class NativeContractTest < ActiveSupport::TestCase
  class TypedCardScreen < InstantRecord::Native::Screen
    contract "OrderCard" do |c|
      c.string :title
      c.int :item_count
      c.float :total
      c.bool :paid
      c.date :placed_at
      c.string :note, optional: true
      c.one :customer do |customer|
        customer.string :name
        customer.bool :vip
      end
      c.many :lines do |line|
        line.string :sku
        line.int :qty
      end
      c.many :tags, of: :string
      c.action :refund do |a|
        a.arg :order_id, :string
        a.value :reason, :string, optional: true
      end
    end

    def body
      component "OrderCard" do
        prop "title", "Order #42"
        number "item_count", 2
        decimal "total", 19.5
        flag "paid", true
        time "placed_at", "2026-11-21T10:00:00.000000Z"
        prop "note", param("note").empty? ? nil : param("note")
        record "customer" do
          prop "name", "Rae"
          flag "vip", true
        end
        props "lines" do
          record do
            prop "sku", "A1"
            number "qty", 2
          end
        end
        props "tags" do
          prop "", "priority"
          prop "", "express"
        end
      end
    end
  end

  class MissingPropScreen < InstantRecord::Native::Screen
    contract "Summary" do |c|
      c.string :title
      c.int :count
    end

    def body
      swift "Summary" do
        prop "title", "Hello"
      end
    end
  end

  class WrongTypeScreen < InstantRecord::Native::Screen
    contract "Summary" do |c|
      c.int :count
    end

    def body
      swift "Summary" do
        prop "count", "3"
      end
    end
  end

  class UndeclaredPropScreen < InstantRecord::Native::Screen
    contract "Summary" do |c|
      c.string :title
    end

    def body
      swift "Summary" do
        prop "title", "Hi"
        prop "extra", "oops"
      end
    end
  end

  class NestedMismatchScreen < InstantRecord::Native::Screen
    contract "Thread" do |c|
      c.many :messages do |m|
        m.string :author
        m.bool :mine
      end
    end

    def body
      swift "Thread" do
        props "messages" do
          record do
            prop "author", "Rae"
            prop "mine", "true"
          end
        end
      end
    end
  end

  class FallbackScreen < InstantRecord::Native::Screen
    contract "Detail" do |c|
      c.string :title
    end

    def body
      if param("missing") == "1"
        text "Not found"
      else
        swift("Detail") { prop "title", "Found" }
      end
    end
  end

  test "a screen with a full typed contract renders monomorphic nodes and passes validation" do
    root = TypedCardScreen.new.render
    card = root.children.sole

    assert_equal ["swift", "OrderCard"], [card.kind, card.text]
    props_by_name = card.children.select { |n| n.kind == "prop" }.to_h { |n| [n.props["name"], [n.props["type"], n.text]] }
    assert_equal({
      "title" => ["string", "Order #42"],
      "item_count" => ["int", "2"],
      "total" => ["float", "19.5"],
      "paid" => ["bool", "true"],
      "placed_at" => ["date", "2026-11-21T10:00:00.000000Z"]
    }, props_by_name)

    customer = card.children.find { |n| n.kind == "record" }
    assert_equal "customer", customer.props["name"]
    assert_equal %w[name vip], customer.children.map { |n| n.props["name"] }

    tags = card.children.find { |n| n.kind == "props" && n.props["name"] == "tags" }
    assert_equal %w[priority express], tags.children.map(&:text)
    assert_equal %w[string string], tags.children.map { |n| n.props["type"] }

    with_note = TypedCardScreen.new("note" => "Leave at door").render.children.sole
    assert_equal "Leave at door", with_note.children.find { |n| n.props["name"] == "note" }.text
  end

  test "nil values on prop helpers omit the node rather than emitting nil text" do
    screen = Class.new(InstantRecord::Native::Screen) do
      def body
        swift "Nullables" do
          prop "a", nil
          flag "b", nil
          number "c", nil
          decimal "d", nil
          time "e", nil
          prop "kept", ""
          flag "off", false
        end
      end
    end

    view = screen.new.render.children.sole
    assert_equal [%w[kept], %w[off]], view.children.map { |n| [n.props["name"]] }
    assert_equal ["", "false"], view.children.map(&:text)
  end

  test "contract validation catches missing props, wrong types, undeclared props, and nested errors" do
    err = assert_raises(InstantRecord::Native::ContractError) { MissingPropScreen.new.render }
    assert_match(/Summary.*missing required prop "count"/, err.message)

    err = assert_raises(InstantRecord::Native::ContractError) { WrongTypeScreen.new.render }
    assert_match(/Summary\.count.*expected type "int", got "string"/, err.message)

    err = assert_raises(InstantRecord::Native::ContractError) { UndeclaredPropScreen.new.render }
    assert_match(/Summary.*undeclared prop "extra"/, err.message)

    err = assert_raises(InstantRecord::Native::ContractError) { NestedMismatchScreen.new.render }
    assert_match(/Thread\.messages\[0\]\.mine.*expected type "bool", got "string"/, err.message)
  end

  test "a prop must be declared, scalar and of the declared type, checked in that order" do
    contract = contract_of(scalar("title"), one("author"), many("lines"), many_scalar("tags"))

    assert_contract_error 'View: undeclared prop "extra"', contract, prop("extra", "nope")
    assert_contract_error "View.author: expected one but emitted scalar prop", contract, prop("author", "nope")
    assert_contract_error "View.lines: expected many but emitted scalar prop", contract, prop("lines")
    assert_contract_error "View.tags: expected many_scalar but emitted scalar prop", contract, prop("tags")
    assert_contract_error 'View.title: expected type "string", got "int"', contract, prop("title", "int")
  end

  test "a nested record must be declared and a one field, and its own fields are checked" do
    contract = contract_of(one("author", scalar("name")), scalar("title"), many("lines"), many_scalar("tags"))

    assert_contract_error 'View: undeclared nested record "extra"', contract, record("extra", prop("bad"))
    assert_contract_error "View.title: expected scalar but emitted nested record", contract, record("title", prop("bad"))
    assert_contract_error "View.lines: expected many but emitted nested record", contract, record("lines")
    assert_contract_error "View.tags: expected many_scalar but emitted nested record", contract, record("tags")
    assert_contract_error 'View.author: undeclared prop "bad"', contract, record("author", prop("bad"))
    assert_contract_error 'View.author: missing required prop "name" (string)', contract, record("author")
  end

  test "a list must be declared and a many field, and each item is checked with its index" do
    contract = contract_of(many("lines", scalar("sku")), many_scalar("tags"), scalar("title"), one("author"))
    line = record("", prop("sku"))

    assert_contract_error 'View: undeclared list prop "extra"', contract, list("extra", prop("bad"))
    assert_contract_error "View.title: expected scalar but emitted list", contract, list("title", prop("bad"))
    assert_contract_error "View.author: expected one but emitted list", contract, list("author")
    assert_contract_error 'View.lines[1]: expected record item, got "prop"', contract, list("lines", line, prop("sku"))
    assert_contract_error 'View.lines[1].sku: expected type "string", got "int"', contract,
      list("lines", line, record("", prop("sku", "int")))
    assert_contract_error 'View.lines[1]: missing required prop "sku" (string)', contract, list("lines", line, record(""))
    assert_contract_error 'View.tags[1]: expected scalar prop item, got "record"', contract, list("tags", prop(""), line)
    assert_contract_error 'View.tags[1]: expected type "string", got "bool"', contract, list("tags", prop(""), prop("", "bool"))
  end

  test "a child of any other kind is an error, at the top and nested" do
    contract = contract_of(one("author"), many("lines"), many_scalar("tags"))

    assert_contract_error 'View: unexpected child node kind "text"', contract, node("text")
    assert_contract_error "View: unexpected child node kind :prop", contract, node(:prop)
    assert_contract_error "View: unexpected child node kind nil", contract, node(nil)
    assert_contract_error 'View.author: unexpected child node kind "swift"', contract, record("author", node("swift"))
    assert_contract_error "View.lines[0]: expected record item, got :record", contract, list("lines", node(:record))
    assert_contract_error "View.tags[0]: expected scalar prop item, got nil", contract, list("tags", node(nil))
    assert_contract_error "View.tags[0]: expected scalar prop item, got :prop", contract, list("tags", node(:prop))
  end

  test "the first missing required field is named with its type or kind, optional ones may be absent" do
    assert_contract_error 'View: missing required prop "count" (int)',
      contract_of(scalar("note", optional: true), scalar("count", type: "int"), one("author"))
    assert_contract_error 'View: missing required prop "author" (one)', contract_of(one("author"))
    assert_contract_error 'View: missing required prop "lines" (many)', contract_of(many("lines"))
    assert_contract_error 'View: missing required prop "tags" (many_scalar)', contract_of(many_scalar("tags"))

    optional = contract_of(scalar("note", optional: true), one("author", scalar("name"), optional: true),
      many("lines", optional: true), many_scalar("tags", optional: true))
    assert_valid optional
    assert_contract_error 'View.author: missing required prop "name" (string)', optional, record("author")
  end

  test "the first wrong child wins over later ones and over missing fields" do
    contract = contract_of(scalar("title"), one("author", scalar("name")), many_scalar("tags"))

    assert_contract_error 'View.title: expected type "string", got "int"', contract, prop("title", "int"), node("text")
    assert_contract_error 'View: unexpected child node kind "text"', contract, node("text"), prop("title", "int")
    assert_contract_error 'View.author: missing required prop "name" (string)', contract, record("author"), prop("extra")
    assert_contract_error 'View.tags[0]: expected type "string", got "int"', contract,
      list("tags", prop("", "int"), node("text")), prop("extra")
  end

  test "node names and types are compared as strings, and missing ones as empty strings" do
    contract = contract_of(scalar("title"), one("author"), many("lines"), many_scalar("tags"))

    assert_valid contract, prop(:title, :string), record(:author), list(:lines), list(:tags, prop(nil, :string))
    assert_contract_error 'View: undeclared prop ""', contract, prop(nil)
    assert_contract_error 'View: undeclared nested record ""', contract, record(nil)
    assert_contract_error 'View: undeclared list prop ""', contract, list(nil)
    assert_contract_error 'View.title: expected type "string", got ""', contract, prop("title", nil)
    assert_contract_error 'View.tags[0]: expected type "string", got ""', contract, list("tags", prop("", nil))
  end

  test "several children may share a name and every one is checked" do
    contract = contract_of(scalar("title"), many_scalar("tags"))

    assert_valid contract, prop("title"), prop("title"), list("tags"), list("tags", prop(""))
    assert_contract_error 'View.title: expected type "string", got "int"', contract,
      prop("title"), list("tags"), prop("title", "int")
  end

  test "of two fields with one name the last is used, and one child satisfies both" do
    contract = contract_of(scalar("title"), scalar("title", type: "int"))

    assert_valid contract, prop("title", "int")
    assert_contract_error 'View.title: expected type "int", got "string"', contract, prop("title")
    assert_contract_error 'View: missing required prop "title" (string)', contract
  end

  test "errors deep in the tree carry the whole path" do
    contract = contract_of(one("page", many("rows", one("cell", many_scalar("tags", type: "int")))))
    tree = ->(*tags) { record("page", list("rows", record("", record("cell", list("tags", *tags))))) }

    assert_valid contract, tree.call(prop("", "int"))
    assert_contract_error 'View.page.rows[0].cell.tags[1]: expected type "int", got "string"', contract,
      tree.call(prop("", "int"), prop(""))
  end

  test "definitions are checked with their own messages, the name first" do
    ["Title", "", "1a", "_a", "a-b", "a b", "a\n", "é"].each do |bad|
      assert_argument_error("Invalid contract field name #{bad.inspect}: use lowerCamelCase or snake_case starting with a letter") { field(bad, :nope, type: "nope") }
      assert_argument_error("Invalid action parameter name #{bad.inspect}") { InstantRecord::Native::ActionParam.new(name: bad, type: "nope", slot: :nope) }
      assert_argument_error("Invalid contract action name #{bad.inspect}") { InstantRecord::Native::ContractAction.new(name: bad) }
    end
    %w[a itemCount item_count a1].each do |good|
      assert_equal good, scalar(good.to_sym).name
      assert_equal good, InstantRecord::Native::ActionParam.new(name: good.to_sym).name
      assert_equal good, InstantRecord::Native::ContractAction.new(name: good.to_sym).name
    end

    ["card", "", "1A", "A_b", "A-b", "A\n"].each do |bad|
      assert_argument_error("Invalid nested type name #{bad.inspect} for field \"lines\": use PascalCase") { many("lines", type_name: bad) }
      assert_argument_error("Invalid native component name #{bad.inspect}: use PascalCase (e.g. ConversationView)") { InstantRecord::Native::Contract.new(component: bad) }
    end
    %w[A LineItem V2].each do |good|
      assert_equal good, many("lines", type_name: good.to_sym).type_name
      assert_equal good, InstantRecord::Native::Contract.new(component: good.to_sym).component
    end

    assert_argument_error("Unknown contract field kind :nope") { field("a", :nope, type_name: "bad") }
    %i[scalar many_scalar].each do |kind|
      assert_argument_error('Unknown contract type "text" for field "a" (expected one of string, int, float, bool, date)') { field("a", kind, type: :text, type_name: "bad") }
      assert_argument_error('Unknown contract type nil for field "a" (expected one of string, int, float, bool, date)') { field("a", kind) }
    end
    assert_equal "text", field("a", :one, type: :text).type
    assert_equal "text", field("a", :many, type: :text).type
    assert_argument_error('Unknown action parameter type "text" for "a"') { InstantRecord::Native::ActionParam.new(name: "a", type: :text, slot: :nope) }
    assert_argument_error("Unknown action parameter slot :nope") { InstantRecord::Native::ActionParam.new(name: "a", slot: :nope) }
  end

  test "the builder's one and many describe nested fields, and many may list scalars" do
    received = []
    built = InstantRecord::Native::ContractBuilder.new("View", screen: "ViewScreen").tap { |c|
      c.one(:author, as: :Person, optional: true) { |nested| received << nested; nested.string(:name) }
      c.many(:lines, as: "Line") do |nested|
        received << nested
        nested.one(:cell) { |cell| cell.int(:title) }
      end
      c.many(:tags, of: :string, as: :Ignored, optional: true)
      c.many(:empty) { }
    }.build

    assert_equal [
      one("author", scalar("name"), type_name: "Person", optional: true),
      many("lines", one("cell", scalar("title", type: "int")), type_name: "Line"),
      many_scalar("tags", optional: true),
      many("empty")
    ], built.fields
    assert built.fields.all? { |field| field.fields.frozen? }
    received.each do |nested|
      assert_equal ["View", "ViewScreen"], [nested.build.component, nested.build.screen]
      assert_argument_error("Actions may only be declared at the top level of a contract") { nested.action(:go) }
    end
  end

  test "the builder refuses a missing or an extra block, and a name given twice on one level" do
    c = InstantRecord::Native::ContractBuilder.new("View")
    block = ->(*) { flunk "not to be called" }

    assert_argument_error("one :author requires a block describing its fields") { c.one(:author) }
    assert_argument_error("many :lines requires either of: or a block") { c.many(:lines) }
    assert_argument_error("many :lines with of: cannot also take a block") { c.many(:lines, of: :string, &block) }
    assert_empty c.fields

    c.string(:title)
    c.one(:author) { |nested| nested.string(:title) }
    ran = []
    assert_argument_error('Duplicate contract field "title" in View') { c.int("title") }
    assert_argument_error('Duplicate contract field "author" in View') { c.one(:author) { ran << :one } }
    assert_argument_error('Duplicate contract field "author" in View') { c.many(:author) { ran << :many } }
    assert_argument_error('Duplicate contract field "author" in View') { c.many(:author, of: :int) }
    assert_argument_error('Duplicate contract field "a" in View') { c.many(:rows) { |nested| 2.times { nested.int(:a) } } }
    assert_equal %i[one many], ran
    assert_equal %w[title author], c.fields.map(&:name)

    c.action(:go) { |a| a.arg(:id) }
    assert_argument_error('Duplicate contract action "go" in View') { c.action("go", &block) }
    assert_argument_error('Duplicate action parameter "id" in action save') do
      c.action(:save) do |a|
        a.arg(:id)
        a.value("id")
      end
    end
  end

  test "a screen that renders a fallback instead of its declared component passes validation" do
    assert_equal "text", FallbackScreen.new("missing" => "1").render.children.sole.kind
    assert_equal "swift", FallbackScreen.new.render.children.sole.kind
  end

  test "GemVendor strips contract blocks from staged app/screens while preserving line numbers" do
    Dir.mktmpdir do |dir|
      app = File.join(dir, "app")
      FileUtils.mkdir_p(File.join(app, "app/screens"))
      source = <<~RUBY
        class DemoScreen < InstantRecord::Native::Screen
          contract "DemoView" do |c|
            c.string :title
            c.action :tap do |a|
              a.arg :id, :string
            end
          end

          def body
            swift("DemoView") { prop "title", "Hi" }
          end
        end
      RUBY
      File.write(File.join(app, "app/screens/demo_screen.rb"), source)

      InstantRecord::Compiler::GemVendor.vendor(gem_src: File.expand_path("..", __dir__), app_dir: app, demo: false)

      staged = File.read(File.join(app, "app/screens/demo_screen.rb"))
      refute_includes staged, "contract"
      assert_equal source.lines.count, staged.lines.count, "line numbers must stay aligned for Spinel #line diagnostics"
      assert_equal source.lines.index("  def body\n"), staged.lines.index("  def body\n")
    end
  end

  test "NativeContracts::Extractor handles single-statement, multi-statement, and empty blocks" do
    source = <<~RUBY
      class SingleScreen < InstantRecord::Native::Screen
        contract "SingleCard" do |c|
          c.prop :title
        end
      end

      class MultiScreen < InstantRecord::Native::Screen
        contract "MultiCard" do |c|
          c.prop :title, :string
          c.prop :count, :int, optional: true
          c.action :ping do |a|
            a.arg :id
          end
          c.action :save do |a|
            a.arg :id, :int
            a.value :note, optional: true
          end
          c.action :empty do |a|
          end
        end
      end

      class EmptyScreen < InstantRecord::Native::Screen
        contract "EmptyCard" do |c|
        end
      end
    RUBY

    contracts = InstantRecord::Compiler::NativeContracts.extract_source(source, path: "app/screens/blocks.rb")
    assert_equal %w[SingleCard MultiCard EmptyCard], contracts.map(&:component)

    single, multi, empty = contracts
    assert_equal [["title", "string", false]], single.fields.map { |f| [f.name, f.type, f.optional?] }
    assert_equal [["title", "string", false], ["count", "int", true]], multi.fields.map { |f| [f.name, f.type, f.optional?] }
    assert_equal [["id", "string", :arg, false]], multi.actions[0].params.map { |p| [p.name, p.type, p.slot, p.optional?] }
    assert_equal [["id", "int", :arg, false], ["note", "string", :value, true]],
      multi.actions[1].params.map { |p| [p.name, p.type, p.slot, p.optional?] }
    assert_empty multi.actions[2].params
    assert_empty empty.fields
  end

  test "NativeContracts::Extractor resolves nested module and class namespaces" do
    source = <<~RUBY
      module Admin
        module Billing
          class InvoiceScreen < InstantRecord::Native::Screen
            contract "InvoiceCard" do |c|
              c.string :number
            end

            class LineDetailScreen < InstantRecord::Native::Screen
              contract "LineDetail" do |c|
                c.int :amount
              end
            end
          end
        end

        class Reports::SummaryScreen < InstantRecord::Native::Screen
          contract "ReportSummary" do |c|
            c.bool :ready
          end
        end
      end
    RUBY

    contracts = InstantRecord::Compiler::NativeContracts.extract_source(source, path: "app/screens/nested.rb")
    assert_equal(
      [
        ["InvoiceCard", "Admin::Billing::InvoiceScreen"],
        ["LineDetail", "Admin::Billing::InvoiceScreen::LineDetailScreen"],
        ["ReportSummary", "Admin::Reports::SummaryScreen"]
      ],
      contracts.map { |c| [c.component, c.screen] }
    )
  end

  test "NativeContracts::Extractor rejects invalid arg/value declarations, unknown kwargs, and non-literal types with line numbers" do
    cases = [
      [
        "unknown action declaration",
        "class S < Screen\n  contract \"V\" do |c|\n    c.action :go do |a|\n      a.string :id\n    end\n  end\nend\n",
        %r{app/screens/edge\.rb:4: Unknown action parameter declaration :string \(expected arg or value\)}
      ],
      [
        "arg missing name",
        "class S < Screen\n  contract \"V\" do |c|\n    c.action :go do |a|\n      a.arg\n    end\n  end\nend\n",
        %r{app/screens/edge\.rb:4: arg expects \(name, type = :string, optional: false\)}
      ],
      [
        "value too many positional args",
        "class S < Screen\n  contract \"V\" do |c|\n    c.action :go do |a|\n      a.value :note, :string, :extra\n    end\n  end\nend\n",
        %r{app/screens/edge\.rb:4: value expects \(name, type = :string, optional: false\)}
      ],
      [
        "arg with block",
        "class S < Screen\n  contract \"V\" do |c|\n    c.action :go do |a|\n      a.arg :id do\n      end\n    end\n  end\nend\n",
        %r{app/screens/edge\.rb:4: arg does not take a block}
      ],
      [
        "prop with block",
        "class S < Screen\n  contract \"V\" do |c|\n    c.prop :title do\n    end\n  end\nend\n",
        %r{app/screens/edge\.rb:3: prop does not take a block}
      ],
      [
        "action block passed as proc",
        "class S < Screen\n  contract \"V\" do |c|\n    c.action :go, &helper\n  end\nend\n",
        %r{app/screens/edge\.rb:3: action expects a `do \|a\| \.\.\. end` block}
      ],
      [
        "unknown kwarg on prop",
        "class S < Screen\n  contract \"V\" do |c|\n    c.prop :title, :string, default: \"hi\"\n  end\nend\n",
        %r{app/screens/edge\.rb:3: Unknown keyword argument\(s\) :default on prop}
      ],
      [
        "unknown kwarg on arg",
        "class S < Screen\n  contract \"V\" do |c|\n    c.action :go do |a|\n      a.arg :id, :string, required: true\n    end\n  end\nend\n",
        %r{app/screens/edge\.rb:4: Unknown keyword argument\(s\) :required on arg}
      ],
      [
        "unknown kwarg on value",
        "class S < Screen\n  contract \"V\" do |c|\n    c.action :go do |a|\n      a.value :note, :string, required: false\n    end\n  end\nend\n",
        %r{app/screens/edge\.rb:4: Unknown keyword argument\(s\) :required on value}
      ],
      [
        "non-literal type on prop",
        "class S < Screen\n  contract \"V\" do |c|\n    c.prop :title, dynamic_type\n  end\nend\n",
        %r{app/screens/edge\.rb:3: field type must be a string or symbol literal}
      ],
      [
        "non-literal type on arg",
        "class S < Screen\n  contract \"V\" do |c|\n    c.action :go do |a|\n      a.arg :id, dynamic_type\n    end\n  end\nend\n",
        %r{app/screens/edge\.rb:4: parameter type must be a string or symbol literal}
      ],
      [
        "non-literal type on value",
        "class S < Screen\n  contract \"V\" do |c|\n    c.action :go do |a|\n      a.value :note, TYPE_CONST\n    end\n  end\nend\n",
        %r{app/screens/edge\.rb:4: parameter type must be a string or symbol literal}
      ],
      [
        "non-literal name on arg",
        "class S < Screen\n  contract \"V\" do |c|\n    c.action :go do |a|\n      a.arg dynamic_name, :string\n    end\n  end\nend\n",
        %r{app/screens/edge\.rb:4: parameter name must be a string or symbol literal}
      ]
    ]

    cases.each do |label, source, pattern|
      err = assert_raises(InstantRecord::Compiler::BuildError, "expected BuildError for #{label}") do
        InstantRecord::Compiler::NativeContracts.extract_source(source, path: "app/screens/edge.rb")
      end
      assert_match(pattern, err.message, "unexpected error message for #{label}")
    end
  end

  test "NativeContracts::Extractor rejects extra or unsupported block parameters with line numbers" do
    cases = [
      ["contract rest param", "class S < Screen\n  contract \"V\" do |c, *rest|\n    c.string :title\n  end\nend\n", 2],
      ["contract only rest param", "class S < Screen\n  contract \"V\" do |*rest|\n  end\nend\n", 2],
      ["contract optional param", "class S < Screen\n  contract \"V\" do |c = nil|\n  end\nend\n", 2],
      ["contract extra optional param", "class S < Screen\n  contract \"V\" do |c, opt = 1|\n    c.string :title\n  end\nend\n", 2],
      ["contract post param", "class S < Screen\n  contract \"V\" do |*rest, c|\n  end\nend\n", 2],
      ["contract keyword param", "class S < Screen\n  contract \"V\" do |c:|\n  end\nend\n", 2],
      ["contract extra keyword param", "class S < Screen\n  contract \"V\" do |c, opt:|\n    c.string :title\n  end\nend\n", 2],
      ["contract keyword rest param", "class S < Screen\n  contract \"V\" do |c, **kw|\n    c.string :title\n  end\nend\n", 2],
      ["contract only keyword rest param", "class S < Screen\n  contract \"V\" do |**kw|\n  end\nend\n", 2],
      ["contract block param", "class S < Screen\n  contract \"V\" do |c, &blk|\n    c.string :title\n  end\nend\n", 2],
      ["contract only block param", "class S < Screen\n  contract \"V\" do |&blk|\n  end\nend\n", 2],
      ["contract numbered param", "class S < Screen\n  contract \"V\" do\n    _1.string :title\n  end\nend\n", 2],
      ["action rest param", "class S < Screen\n  contract \"V\" do |c|\n    c.action :go do |a, *rest|\n      a.arg :id\n    end\n  end\nend\n", 3],
      ["action optional param", "class S < Screen\n  contract \"V\" do |c|\n    c.action :go do |a = nil|\n    end\n  end\nend\n", 3],
      ["action keyword param", "class S < Screen\n  contract \"V\" do |c|\n    c.action :go do |a:|\n    end\n  end\nend\n", 3],
      ["action block param", "class S < Screen\n  contract \"V\" do |c|\n    c.action :go do |a, &blk|\n      a.arg :id\n    end\n  end\nend\n", 3],
      ["nested one extra param", "class S < Screen\n  contract \"V\" do |c|\n    c.one :user do |u, *rest|\n      u.string :name\n    end\n  end\nend\n", 3]
    ]

    cases.each do |label, source, line|
      err = assert_raises(InstantRecord::Compiler::BuildError, "expected BuildError for #{label}") do
        InstantRecord::Compiler::NativeContracts.extract_source(source, path: "app/screens/params.rb")
      end
      assert_match(%r{app/screens/params\.rb:#{line}: Contract blocks expect a single builder parameter}, err.message, "unexpected error for #{label}")
    end
  end

  private

  def contract_of(*fields)
    InstantRecord::Native::Contract.new(component: "View", fields: fields)
  end

  def field(name, kind, **options)
    InstantRecord::Native::ContractField.new(name: name, kind: kind, **options)
  end

  def scalar(name, type: "string", **options) = field(name, :scalar, type: type, **options)
  def one(name, *fields, **options) = field(name, :one, fields: fields, **options)
  def many(name, *fields, **options) = field(name, :many, fields: fields, **options)
  def many_scalar(name, type: "string", **options) = field(name, :many_scalar, type: type, **options)

  def node(kind, props = {}, children = [])
    InstantRecord::Native::Node.new(kind).tap do |node|
      node.props.merge!(props)
      node.children.concat(children)
    end
  end

  def prop(name, type = "string") = node("prop", { "name" => name, "type" => type })
  def record(name, *children) = node("record", { "name" => name }, children)
  def list(name, *children) = node("props", { "name" => name }, children)

  def assert_argument_error(message, &block)
    assert_equal message, assert_raises(ArgumentError, &block).message
  end

  def assert_valid(contract, *children)
    assert_nil validation_error(contract, children)
  end

  def assert_contract_error(message, contract, *children)
    error = validation_error(contract, children)
    assert_instance_of InstantRecord::Native::ContractError, error
    assert_equal message, error.message
  end

  def validation_error(contract, children)
    contract.validate!(node("swift", {}, children))
    nil
  rescue InstantRecord::Native::ContractError => error
    error
  end
end
