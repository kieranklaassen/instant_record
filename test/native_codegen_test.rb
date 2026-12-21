require "test_helper"
require "instant_record/compiler"
require "open3"
require "tmpdir"

class NativeCodegenTest < ActiveSupport::TestCase
  GEM_ROOT = File.expand_path("..", __dir__)

  SAMPLE_SCREEN = <<~RUBY
    class OrderScreen < InstantRecord::Native::Screen
      contract "OrderCard" do |c|
        c.string :title
        c.int :item_count
        c.float :total_amount
        c.bool :paid
        c.date :placed_at
        c.string :class, optional: true
        c.one :customer do |customer|
          customer.string :display_name
          customer.bool :vip
        end
        c.many :line_items, as: "LineItem" do |item|
          item.string :sku
          item.int :qty
        end
        c.many :tags, of: :string
        c.action :mark_paid
        c.action :refund do |a|
          a.arg :order_id, :string
          a.arg :amount, :float
          a.value :reason, :string, optional: true
        end
      end

      def body; end
    end
  RUBY

  test "Prism extracts typed prop and action contracts statically without evaluating Ruby" do
    contracts = InstantRecord::Compiler::NativeContracts.extract_source(SAMPLE_SCREEN, path: "app/screens/order_screen.rb")
    assert_equal 1, contracts.size

    contract = contracts.first
    assert_equal "OrderCard", contract.component
    assert_equal "OrderScreen", contract.screen
    assert_equal %w[title item_count total_amount paid placed_at class customer line_items tags], contract.fields.map(&:name)
    assert_equal %w[mark_paid refund], contract.actions.map(&:name)

    refund = contract.actions.last
    assert_equal [%w[order_id string arg false], %w[amount float arg false], %w[reason string value true]],
      refund.params.map { |p| [p.name, p.type, p.slot.to_s, p.optional?.to_s] }
  end

  test "Prism extractor rejects syntax errors, dynamic names, unknown types, and duplicate contracts with file and line" do
    err = assert_raises(InstantRecord::Compiler::BuildError) do
      InstantRecord::Compiler::NativeContracts.extract_source("class Bad < Screen\n  contract foo do |c|\n  end\nend\n", path: "app/screens/bad_screen.rb")
    end
    assert_match(%r{app/screens/bad_screen\.rb:2:.*component name must be a string or symbol literal}, err.message)

    err = assert_raises(InstantRecord::Compiler::BuildError) do
      InstantRecord::Compiler::NativeContracts.extract_source("class Bad < Screen\n  contract \"Ok\" do |c|\n    c.prop :x, :bogus\n  end\nend\n", path: "app/screens/bad_screen.rb")
    end
    assert_match(%r{app/screens/bad_screen\.rb:3:.*Unknown contract type}, err.message)

    err = assert_raises(InstantRecord::Compiler::BuildError) do
      InstantRecord::Compiler::NativeContracts.extract_source("class Broken < Screen\n  def (\nend\n", path: "app/screens/broken_screen.rb")
    end
    assert_match(%r{app/screens/broken_screen\.rb:}, err.message)

    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "a_screen.rb"), "class AScreen < InstantRecord::Native::Screen\n  contract \"Dup\" do |c|\n    c.string :x\n  end\nend\n")
      File.write(File.join(dir, "b_screen.rb"), "class BScreen < InstantRecord::Native::Screen\n  contract \"Dup\" do |c|\n    c.string :y\n  end\nend\n")
      err = assert_raises(InstantRecord::Compiler::BuildError) { InstantRecord::Compiler::NativeContracts.extract_dir(dir) }
      assert_match(/Duplicate native contract "Dup"/, err.message)
    end
  end

  test "SwiftCodegen emits Codable structs, CodingKeys, NativeAction enums, keyword escaping, and @Observable state" do
    contracts = InstantRecord::Compiler::NativeContracts.extract_source(SAMPLE_SCREEN)
    swift = InstantRecord::Compiler::SwiftCodegen.generate(contracts)

    assert_includes swift, "public struct OrderCardProps: NativeProps, Codable, Equatable, Sendable"
    assert_includes swift, "public typealias Action = OrderCardAction"
    assert_includes swift, 'public static let componentName = "OrderCard"'
    assert_includes swift, "public struct Customer: Codable, Equatable, Sendable"
    assert_includes swift, "public struct LineItem: Codable, Equatable, Sendable"
    assert_includes swift, "public let itemCount: Int"
    assert_includes swift, "public let totalAmount: Double"
    assert_includes swift, "public let placedAt: Date"
    assert_includes swift, "public let `class`: String?"
    assert_includes swift, "public let tags: [String]"
    assert_includes swift, 'case itemCount = "item_count"'
    assert_includes swift, "case `class`"
    assert_includes swift, "public enum OrderCardAction: NativeAction, Equatable, Sendable"
    assert_includes swift, "case markPaid"
    assert_includes swift, "case refund(orderId: String, amount: Double, reason: String?)"
    assert_includes swift, 'case .markPaid: "mark_paid"'
    assert_includes swift, 'NativeWire.encode(amount)'
    assert_includes swift, "@Observable\npublic final class OrderCardState: NativePropsState"
    assert_includes swift, "public func apply(_ props: OrderCardProps)"
    assert_includes swift, "public func send(_ action: OrderCardAction)"
  end

  test "KotlinCodegen emits @Serializable data classes, @SerialName annotations, and sealed action interfaces" do
    contracts = InstantRecord::Compiler::NativeContracts.extract_source(SAMPLE_SCREEN)
    kotlin = InstantRecord::Compiler::KotlinCodegen.generate(contracts, package: "com.acme.app")

    assert_includes kotlin, "package com.acme.app"
    assert_includes kotlin, "import kotlinx.serialization.SerialName"
    assert_includes kotlin, "import kotlinx.serialization.Serializable"
    assert_includes kotlin, "data class OrderCardProps("
    assert_includes kotlin, '@SerialName("item_count") val itemCount: Int,'
    assert_includes kotlin, "val `class`: String? = null,"
    assert_includes kotlin, "val lineItems: List<LineItem>,"
    assert_includes kotlin, "val tags: List<String>,"
    assert_includes kotlin, 'const val COMPONENT_NAME: String = "OrderCard"'
    assert_includes kotlin, "sealed interface OrderCardAction"
    assert_includes kotlin, "data object MarkPaid : OrderCardAction"
    assert_includes kotlin, "data class Refund("
    assert_includes kotlin, 'override val actionName: String = "refund"'
    assert_includes kotlin, 'reason?.let { put("reason", it) }'

    plain = InstantRecord::Compiler::KotlinCodegen.generate(contracts, package: "com.acme.app", serializable: false)
    refute_includes plain, "@Serializable"
    refute_includes plain, "@SerialName"
  end

  test "CodegenNaming and SwiftCodegen share inflection, nested naming, and escaping rules" do
    naming = InstantRecord::Compiler::CodegenNaming
    swift = InstantRecord::Compiler::SwiftCodegen
    kotlin = InstantRecord::Compiler::KotlinCodegen

    {
      "categories" => "category",
      "boxes" => "box",
      "dishes" => "dish",
      "matches" => "match",
      "buzzes" => "buzz",
      "glasses" => "glass",
      "people" => "person",
      "children" => "child",
      "items" => "item",
      "data" => "data_item",
      "glass" => "glass_item",
      "a" => "a_item"
    }.each do |plural, singular|
      assert_equal singular, naming.singularize(plural)
      assert_equal singular, swift.singularize(plural)
    end

    assert_equal "itemCount", swift.camel_case("item_count")
    assert_equal "ItemCount", swift.pascal_case("item_count")

    inferred = InstantRecord::Native::ContractField.new(name: "categories", kind: :many, fields: [])
    overridden = InstantRecord::Native::ContractField.new(name: "line_items", kind: :many, type_name: "LineItem", fields: [])
    single = InstantRecord::Native::ContractField.new(name: "billing_address", kind: :one, fields: [])

    assert_equal "Category", swift.nested_type_name(inferred)
    assert_equal "LineItem", swift.nested_type_name(overridden)
    assert_equal "BillingAddress", swift.nested_type_name(single)

    assert_equal '"a\\"b\\n\\r\\t$100"', swift.swift_string("a\"b\n\r\t$100")
    assert_equal '"a\\"b\\n\\r\\t\\$100 \\${name}"', kotlin.kotlin_string("a\"b\n\r\t$100 ${name}")
  end

  test "CodegenNaming.escape_string, SwiftCodegen, and KotlinCodegen escape backslashes, quotes, control chars, and interpolations" do
    naming = InstantRecord::Compiler::CodegenNaming
    swift = InstantRecord::Compiler::SwiftCodegen
    kotlin = InstantRecord::Compiler::KotlinCodegen

    assert_equal 'a\\\\b', naming.escape_string('a\b')
    assert_equal 'a\\\\', naming.escape_string('a\\')
    assert_equal '\\\\(x)', naming.escape_string('\(x)')
    assert_equal 'a\\\\\\"b\\n\\r\\t', naming.escape_string("a\\\"b\n\r\t")
    assert_equal '\\\\n', naming.escape_string('\n')

    assert_equal '"a\\\\b"', swift.swift_string('a\b')
    assert_equal '"a\\\\"', swift.swift_string('a\\')
    assert_equal '"\\\\(x)"', swift.swift_string('\(x)')
    assert_equal '"a\\"b\\n\\r\\t"', swift.swift_string("a\"b\n\r\t")
    assert_equal '"a\\\\\\"b"', swift.swift_string('a\"b')

    assert_equal '"a\\\\b"', kotlin.kotlin_string('a\b')
    assert_equal '"a\\\\"', kotlin.kotlin_string('a\\')
    assert_equal '"\\\\(x)"', kotlin.kotlin_string('\(x)')
    assert_equal '"a\\"b\\n\\r\\t"', kotlin.kotlin_string("a\"b\n\r\t")
    assert_equal '"\\$100 \\${name}"', kotlin.kotlin_string('$100 ${name}')
    assert_equal '"\\\\\\$100 \\\\\\${name}"', kotlin.kotlin_string('\$100 \${name}')
  end

  test "SwiftCodegen handles snapshot collision, keyword state storage, optional action params, and empty contracts" do
    contracts = [edge_view_contract, empty_view_contract]

    swift = InstantRecord::Compiler::SwiftCodegen.generate(contracts)

    assert_includes swift, "public private(set) var snapshot: String"
    assert_includes swift, "public private(set) var _propsSnapshot: EdgeViewProps"
    refute_includes swift, "public private(set) var _snapshot:"
    assert_includes swift, "guard self._propsSnapshot != props else { return }"
    assert_includes swift, "self._propsSnapshot = props"

    assert_includes swift, "private var _defaultValue: Int"
    assert_includes swift, "public var `default`: Int { _defaultValue }"
    assert_includes swift, "self._defaultValue = props.`default`"
    assert_includes swift, "if self._defaultValue != props.`default` { self._defaultValue = props.`default` }"
    assert_includes swift, "private var _classValue: String?"
    assert_includes swift, "public var `class`: String? { _classValue }"

    assert_includes swift, "case .`default`(let targetId, let retryCount, _):"
    assert_includes swift, 'out["target_id"] = targetId'
    assert_includes swift, 'if let retryCount { out["retry_count"] = NativeWire.encode(retryCount) }'
    assert_includes swift, 'case .`default`(_, _, let active): return ["active": NativeWire.encode(active)]'

    assert_includes swift, "public struct EmptyViewProps: NativeProps, Codable, Equatable, Sendable {\n    public static let componentName = \"EmptyView\"\n\n    public init() {}\n}"
    refute_includes swift, "EmptyViewAction"
    refute_includes swift, "CodingKeys"
  end

  test "SwiftCodegen avoids @Observable backing collisions for actions, snapshot, and keyword storage" do
    swift = InstantRecord::Compiler::SwiftCodegen.generate([state_collision_contract])

    assert_includes swift, "public private(set) var snapshot: String"
    assert_includes swift, "public private(set) var propsSnapshot: String"
    assert_includes swift, "public private(set) var _propsSnapshot2: StateCollisionViewProps"
    assert_includes swift, "guard self._propsSnapshot2 != props else { return }"
    assert_includes swift, "self._propsSnapshot2 = props"

    assert_includes swift, "public private(set) var actions: String"
    assert_includes swift, "public private(set) var typedActions: String"
    assert_includes swift, "@ObservationIgnored private let _typedActions2: TypedActions<StateCollisionViewProps.Action>"
    assert_includes swift, "self._typedActions2 = actions"
    assert_includes swift, "_typedActions2.send(action)"

    assert_includes swift, "private var _defaultValue2: Int"
    assert_includes swift, "public var `default`: Int { _defaultValue2 }"
    assert_includes swift, "public private(set) var defaultValue: Int"
    assert_includes swift, "self._defaultValue2 = props.`default`"
  end

  test "SwiftCodegen avoids self parameter shadowing in Props#init while preserving external self label" do
    swift = InstantRecord::Compiler::SwiftCodegen.generate([self_field_contract])

    assert_includes swift, "public init(other: String, `self` _selfParam: String, nested: Nested) {"
    assert_includes swift, "        self.other = other"
    assert_includes swift, "        self.`self` = _selfParam"
    assert_includes swift, "public init(`self` _selfParam: String? = nil) {"
    assert_includes swift, "            self.`self` = _selfParam"
  end

  test "SwiftCodegen escapes nested Swift type keywords in declarations and qualified references" do
    swift = InstantRecord::Compiler::SwiftCodegen.generate([keyword_nested_contract, keyword_many_contract])

    assert_includes swift, "public struct `Type`: Codable, Equatable, Sendable {"
    assert_includes swift, "public struct `Self`: Codable, Equatable, Sendable {"
    assert_includes swift, "public struct `Protocol`: Codable, Equatable, Sendable {"
    assert_includes swift, "public struct `Any`: Codable, Equatable, Sendable {"
    assert_includes swift, "public let type: `Type`"
    assert_includes swift, "public let `self`: `Self`"
    assert_includes swift, "public let `protocol`: `Protocol`"
    assert_includes swift, "public let `any`: `Any`"
    assert_includes swift, "public let `await`: String"
    assert_includes swift, "public private(set) var type: KeywordNestedViewProps.`Type`"
    assert_includes swift, "private var _selfValue: KeywordNestedViewProps.`Self`"
    assert_includes swift, "private var _protocolValue: KeywordNestedViewProps.`Protocol`"
    assert_includes swift, "private var _anyValue: KeywordNestedViewProps.`Any`"
    assert_includes swift, "private var _awaitValue: String"
    assert_includes swift, "public let types: [`Type`]"
    assert_includes swift, "public private(set) var types: [KeywordManyViewProps.`Type`]"
    assert_includes swift, "public let protocols: [`Protocol`]?"
    assert_includes swift, "public private(set) var protocols: [KeywordManyViewProps.`Protocol`]?"
  end

  test "SwiftCodegen avoids out variable shadowing in optional action dictionary builders" do
    swift = InstantRecord::Compiler::SwiftCodegen.generate([out_param_contract])

    assert_includes swift, "        case .sendArgs(let out, let note):\n            var _out: [String: String] = [:]\n            _out[\"out\"] = out\n            if let note { _out[\"note\"] = note }\n            return _out"
    assert_includes swift, "        case .sendOptionalOut(let out):\n            var _out: [String: String] = [:]\n            if let out { _out[\"out\"] = out }\n            return _out"
    assert_includes swift, "        case .separateSlots(_, let note):\n            var out: [String: String] = [:]\n            if let note { out[\"note\"] = note }\n            return out"
  end

  test "SwiftCodegen rejects colliding nested types, reserved nested types, and duplicate camelCase identifiers" do
    cf = InstantRecord::Native::ContractField
    ca = InstantRecord::Native::ContractAction
    ap = InstantRecord::Native::ActionParam
    ct = InstantRecord::Native::Contract

    cases = [
      [
        "sibling inferred nested type collision",
        ct.new(component: "DupNested", fields: [
          cf.new(name: "item", kind: :one, fields: [cf.new(name: "id", kind: :scalar, type: "string")]),
          cf.new(name: "items", kind: :many, fields: [cf.new(name: "id", kind: :scalar, type: "string")])
        ]),
        /Duplicate Swift nested type "Item".*DupNestedProps.*as:/
      ],
      [
        "sibling explicit as: collision",
        ct.new(component: "DupAs", fields: [
          cf.new(name: "billing", kind: :one, type_name: "Address", fields: [cf.new(name: "city", kind: :scalar, type: "string")]),
          cf.new(name: "shipping", kind: :one, type_name: "Address", fields: [cf.new(name: "city", kind: :scalar, type: "string")])
        ]),
        /Duplicate Swift nested type "Address".*DupAsProps.*as:/
      ],
      [
        "deeply nested sibling type collision",
        ct.new(component: "DeepDup", fields: [
          cf.new(name: "outer", kind: :one, fields: [
            cf.new(name: "row", kind: :one, fields: [cf.new(name: "id", kind: :scalar, type: "string")]),
            cf.new(name: "rows", kind: :many, fields: [cf.new(name: "id", kind: :scalar, type: "string")])
          ])
        ]),
        /Duplicate Swift nested type "Row".*Outer.*as:/
      ],
      [
        "top-level nested Action collision with actions",
        ct.new(component: "ActionCollision", fields: [
          cf.new(name: "action", kind: :one, fields: [cf.new(name: "label", kind: :scalar, type: "string")])
        ], actions: [ca.new(name: "submit")]),
        /Nested type name "Action".*ActionCollisionProps.*as:/
      ],
      [
        "top-level nested Action collision without actions",
        ct.new(component: "NoActionCollision", fields: [
          cf.new(name: "action", kind: :one, fields: [cf.new(name: "label", kind: :scalar, type: "string")])
        ]),
        /Nested type name "Action".*NoActionCollisionProps.*as:/
      ],
      [
        "top-level nested CodingKeys collision with snake_case",
        ct.new(component: "CodingKeysSnake", fields: [
          cf.new(name: "coding_keys", kind: :one, fields: [cf.new(name: "k", kind: :scalar, type: "string")])
        ]),
        /Nested type name "CodingKeys".*CodingKeysSnakeProps.*as:/
      ],
      [
        "nested CodingKeys collision without snake_case",
        ct.new(component: "CodingKeysExplicit", fields: [
          cf.new(name: "box", kind: :one, fields: [
            cf.new(name: "keys", kind: :one, type_name: "CodingKeys", fields: [cf.new(name: "k", kind: :scalar, type: "string")])
          ])
        ]),
        /Nested type name "CodingKeys".*Box.*as:/
      ],
      [
        "duplicate camelCase top-level fields",
        ct.new(component: "DupField", fields: [
          cf.new(name: "foo_bar", kind: :scalar, type: "string"),
          cf.new(name: "fooBar", kind: :scalar, type: "string")
        ]),
        /Duplicate Swift property "fooBar".*DupFieldProps/
      ],
      [
        "duplicate camelCase nested fields",
        ct.new(component: "DupNestedField", fields: [
          cf.new(name: "meta", kind: :one, fields: [
            cf.new(name: "foo_bar", kind: :scalar, type: "string"),
            cf.new(name: "fooBar", kind: :scalar, type: "string")
          ])
        ]),
        /Duplicate Swift property "fooBar".*Meta/
      ],
      [
        "duplicate camelCase actions",
        ct.new(component: "DupAction", actions: [
          ca.new(name: "mark_paid"),
          ca.new(name: "markPaid")
        ]),
        /Duplicate Swift action case "markPaid".*DupActionAction/
      ],
      [
        "duplicate camelCase action params",
        ct.new(component: "DupParam", actions: [
          ca.new(name: "refund", params: [
            ap.new(name: "order_id", type: "string", slot: :arg),
            ap.new(name: "orderId", type: "string", slot: :value)
          ])
        ]),
        /Duplicate Swift action parameter "orderId".*DupParamAction\.refund/
      ]
    ]

    cases.each do |label, contract, pattern|
      err = assert_raises(ArgumentError, "expected ArgumentError for #{label}") do
        InstantRecord::Compiler::SwiftCodegen.generate([contract])
      end
      assert_match(pattern, err.message, "unexpected message for #{label}")
    end
  end

  test "SwiftCodegen rejects nested types that shadow Swift protocols, CodingKey, scalar types, or action types" do
    cf = InstantRecord::Native::ContractField
    ca = InstantRecord::Native::ContractAction
    ct = InstantRecord::Native::Contract
    one = ->(name, *fields, as: nil) { cf.new(name: name, kind: :one, type_name: as, fields: fields) }
    many = ->(name, *fields, as: nil) { cf.new(name: name, kind: :many, type_name: as, fields: fields) }
    scalar = ->(name, type = "string") { cf.new(name: name, kind: :scalar, type: type) }
    many_scalar = ->(name, type = "string") { cf.new(name: name, kind: :many_scalar, type: type) }

    cases = [
      [
        "top-level nested Codable",
        ct.new(component: "TopCodable", fields: [one.call("codable", scalar.call("x"))]),
        /Nested type name "Codable".*TopCodableProps.*protocol Codable.*as:/
      ],
      [
        "deeply nested Codable",
        ct.new(component: "NestedCodable", fields: [one.call("box", one.call("codable", scalar.call("x")))]),
        /Nested type name "Codable".*Box.*protocol Codable.*as:/
      ],
      [
        "top-level nested Equatable",
        ct.new(component: "TopEquatable", fields: [one.call("equatable", scalar.call("x"))]),
        /Nested type name "Equatable".*TopEquatableProps.*protocol Equatable.*as:/
      ],
      [
        "deeply nested Equatable",
        ct.new(component: "NestedEquatable", fields: [one.call("box", one.call("equatable", scalar.call("x")))]),
        /Nested type name "Equatable".*Box.*protocol Equatable.*as:/
      ],
      [
        "top-level nested Sendable",
        ct.new(component: "TopSendable", fields: [one.call("sendable", scalar.call("x"))]),
        /Nested type name "Sendable".*TopSendableProps.*protocol Sendable.*as:/
      ],
      [
        "deeply nested Sendable",
        ct.new(component: "NestedSendable", fields: [one.call("box", one.call("sendable", scalar.call("x")))]),
        /Nested type name "Sendable".*Box.*protocol Sendable.*as:/
      ],
      [
        "top-level nested type matching generated Action enum",
        ct.new(component: "Order", fields: [one.call("order_action", scalar.call("x"))], actions: [ca.new(name: "tap")]),
        /Nested type name "OrderAction".*OrderProps.*OrderAction.*as:/
      ],
      [
        "top-level many nested type matching generated Action enum",
        ct.new(component: "Card", fields: [many.call("card_actions", scalar.call("x"))], actions: [ca.new(name: "tap")]),
        /Nested type name "CardAction".*CardProps.*CardAction.*as:/
      ],
      [
        "top-level CodingKey with snake_case field",
        ct.new(component: "CodingKeyOne", fields: [one.call("coding_key", scalar.call("x"))]),
        /Nested type name "CodingKey".*CodingKeyOneProps.*CodingKeys.*as:/
      ],
      [
        "top-level many coding_keys singularized to CodingKey",
        ct.new(component: "CodingKeyMany", fields: [many.call("coding_keys", scalar.call("x"))]),
        /Nested type name "CodingKey".*CodingKeyManyProps.*CodingKeys.*as:/
      ],
      [
        "nested CodingKey with snake_case in same struct",
        ct.new(component: "NestedCodingKey", fields: [one.call("box", one.call("coding_key", scalar.call("x")))]),
        /Nested type name "CodingKey".*Box.*CodingKeys.*as:/
      ],
      [
        "CodingKey with snake_case inside itself",
        ct.new(component: "CodingKeySelfSnake", fields: [one.call("ck", scalar.call("first_name"), as: "CodingKey")]),
        /Nested type name "CodingKey".*CodingKeySelfSnakeProps.*CodingKeys.*as:/
      ],
      [
        "CodingKey with snake_case in descendant struct",
        ct.new(component: "CodingKeyChildSnake", fields: [
          one.call("ck", scalar.call("x"), as: "CodingKey"),
          one.call("a", one.call("b", scalar.call("first_name")))
        ]),
        /Nested type name "CodingKey".*CodingKeyChildSnakeProps.*CodingKeys.*as:/
      ],
      [
        "Date nested struct shadowing sibling date scalar",
        ct.new(component: "DateSib", fields: [one.call("date", scalar.call("n", "int")), scalar.call("created_at", "date")]),
        /Nested type name "Date".*DateSibProps.*scalar type Date.*as:/
      ],
      [
        "Date nested struct shadowing sibling many_scalar date",
        ct.new(component: "DateManySib", fields: [one.call("date", scalar.call("n", "int")), many_scalar.call("dates", "date")]),
        /Nested type name "Date".*DateManySibProps.*scalar type Date.*as:/
      ],
      [
        "Date nested struct shadowing own date field",
        ct.new(component: "DateOwn", fields: [one.call("date", scalar.call("at", "date"))]),
        /Nested type name "Date".*DateOwnProps.*scalar type Date.*as:/
      ],
      [
        "Date nested struct shadowing date scalar in sibling child struct",
        ct.new(component: "DateChild", fields: [
          one.call("date", scalar.call("n", "int")),
          one.call("meta", scalar.call("at", "date"))
        ]),
        /Nested type name "Date".*DateChildProps.*scalar type Date.*as:/
      ],
      [
        "Int nested struct shadowing sibling int scalar",
        ct.new(component: "IntSib", fields: [one.call("int", scalar.call("s")), scalar.call("count", "int")]),
        /Nested type name "Int".*IntSibProps.*scalar type Int.*as:/
      ],
      [
        "Int nested struct shadowing grandchild many_scalar int",
        ct.new(component: "IntGrand", fields: [
          one.call("int", scalar.call("s")),
          one.call("a", one.call("b", many_scalar.call("nums", "int")))
        ]),
        /Nested type name "Int".*IntGrandProps.*scalar type Int.*as:/
      ],
      [
        "Double nested struct shadowing sibling float scalar",
        ct.new(component: "DoubleSib", fields: [one.call("double", scalar.call("s")), scalar.call("amount", "float")]),
        /Nested type name "Double".*DoubleSibProps.*scalar type Double.*as:/
      ],
      [
        "Bool nested struct shadowing sibling bool scalar",
        ct.new(component: "BoolSib", fields: [one.call("bool", scalar.call("s")), scalar.call("paid", "bool")]),
        /Nested type name "Bool".*BoolSibProps.*scalar type Bool.*as:/
      ],
      [
        "String nested struct shadowing sibling string scalar",
        ct.new(component: "StringSib", fields: [one.call("string", scalar.call("n", "int")), scalar.call("title")]),
        /Nested type name "String".*StringSibProps.*scalar type String.*as:/
      ],
      [
        "String nested struct shadowing many_scalar string in child",
        ct.new(component: "StringChildMany", fields: [
          one.call("string", scalar.call("n", "int")),
          one.call("meta", many_scalar.call("tags", "string"))
        ]),
        /Nested type name "String".*StringChildManyProps.*scalar type String.*as:/
      ],
      [
        "String nested struct shadowing CodingKeys raw type on same struct",
        ct.new(component: "StringSnake", fields: [one.call("string", scalar.call("n", "int")), scalar.call("item_count", "int")]),
        /Nested type name "String".*StringSnakeProps.*CodingKeys.*as:/
      ],
      [
        "String nested struct shadowing CodingKeys raw type inside itself",
        ct.new(component: "StringOwnSnake", fields: [one.call("string", scalar.call("item_count", "int"))]),
        /Nested type name "String".*StringOwnSnakeProps.*CodingKeys.*as:/
      ],
      [
        "String nested struct shadowing CodingKeys raw type in descendant",
        ct.new(component: "StringDescSnake", fields: [
          one.call("string", scalar.call("n", "int")),
          one.call("a", one.call("b", scalar.call("item_count", "int")))
        ]),
        /Nested type name "String".*StringDescSnakeProps.*CodingKeys.*as:/
      ],
      [
        "component Native colliding with InstantRecordNative.NativeProps",
        ct.new(component: "Native", fields: [scalar.call("x")]),
        /Component name "Native".*InstantRecordNative\.NativeProps/
      ],
      [
        "component NativeProps colliding with InstantRecordNative.NativePropsState",
        ct.new(component: "NativeProps", fields: [scalar.call("x")]),
        /Component name "NativeProps".*InstantRecordNative\.NativePropsState/
      ]
    ]

    cases.each do |label, contract, pattern|
      err = assert_raises(ArgumentError, "expected ArgumentError for #{label}") do
        InstantRecord::Compiler::SwiftCodegen.generate([contract])
      end
      assert_match(pattern, err.message, "unexpected message for #{label}")
    end
  end

  test "KotlinCodegen handles keyword collisions, SerialName import scoping, empty classes, and action maps" do
    plain_contract = InstantRecord::Native::Contract.new(
      component: "PlainCard",
      fields: [
        InstantRecord::Native::ContractField.new(name: "object", kind: :scalar, type: "string"),
        InstantRecord::Native::ContractField.new(name: "when", kind: :scalar, type: "int", optional: true)
      ],
      actions: [
        InstantRecord::Native::ContractAction.new(
          name: "submit_form",
          params: [
            InstantRecord::Native::ActionParam.new(name: "object", type: "string", slot: :arg),
            InstantRecord::Native::ActionParam.new(name: "count", type: "int", slot: :arg),
            InstantRecord::Native::ActionParam.new(name: "when", type: "bool", slot: :value, optional: true),
            InstantRecord::Native::ActionParam.new(name: "note", type: "string", slot: :value)
          ]
        )
      ]
    )

    plain_kt = InstantRecord::Compiler::KotlinCodegen.generate([plain_contract])
    refute_includes plain_kt, "import kotlinx.serialization.SerialName"
    assert_includes plain_kt, "import kotlinx.serialization.Serializable"
    assert_includes plain_kt, "val `object`: String,"
    assert_includes plain_kt, "val `when`: Int? = null,"
    assert_includes plain_kt, 'override val actionArgs: Map<String, String> = mapOf("object" to `object`, "count" to count.toString())'
    assert_includes plain_kt, '`when`?.let { put("when", it.toString()) }'
    assert_includes plain_kt, 'put("note", note)'

    nested_and_empty = [
      InstantRecord::Native::Contract.new(
        component: "NestedSnake",
        fields: [
          InstantRecord::Native::ContractField.new(
            name: "meta",
            kind: :one,
            fields: [
              InstantRecord::Native::ContractField.new(name: "updated_at", kind: :scalar, type: "date"),
              InstantRecord::Native::ContractField.new(name: "empty", kind: :one, fields: [])
            ]
          )
        ],
        actions: []
      ),
      InstantRecord::Native::Contract.new(component: "EmptyCard", fields: [], actions: [])
    ]

    nested_kt = InstantRecord::Compiler::KotlinCodegen.generate(nested_and_empty)
    assert_includes nested_kt, "import kotlinx.serialization.SerialName"
    assert_includes nested_kt, '@SerialName("updated_at") val updatedAt: String,'
    assert_includes nested_kt, "        @Serializable\n        class Empty\n"
    assert_includes nested_kt, "class EmptyCardProps {\n    companion object {"
    refute_includes nested_kt, "sealed interface EmptyCardAction"
  end

  test "SwiftCodegen and KotlinCodegen produce deterministic byte-for-byte output" do
    contracts = InstantRecord::Compiler::NativeContracts.extract_dir(File.join(GEM_ROOT, "demo/app/screens"))

    swift_first = InstantRecord::Compiler::SwiftCodegen.generate(contracts)
    swift_second = InstantRecord::Compiler::SwiftCodegen.generate(contracts)
    assert_equal swift_first, swift_second

    kotlin_first = InstantRecord::Compiler::KotlinCodegen.generate(contracts)
    kotlin_second = InstantRecord::Compiler::KotlinCodegen.generate(contracts)
    assert_equal kotlin_first, kotlin_second
  end

  test "KotlinCodegen can be required standalone without loading SwiftCodegen" do
    ruby = RbConfig.ruby
    script = <<~RUBY
      contract = InstantRecord::Native::Contract.new(
        component: "StandaloneCard",
        fields: [InstantRecord::Native::ContractField.new(name: "item_count", kind: :scalar, type: "int")]
      )
      kotlin = InstantRecord::Compiler::KotlinCodegen.generate([contract])
      print [defined?(InstantRecord::Compiler::SwiftCodegen).nil?, kotlin.include?("val itemCount: Int")].join(",")
    RUBY
    out, status = Open3.capture2e(
      ruby, "-I#{File.join(GEM_ROOT, 'lib')}",
      "-rinstant_record/native",
      "-rinstant_record/compiler/kotlin_codegen",
      "-e", script
    )
    assert status.success?, "standalone load failed:\n#{out}"
    assert_equal "true,true", out
  end

  test "the demo Inbox app's InstantRecordContracts.swift matches Prism codegen from demo/app/screens" do
    contracts = InstantRecord::Compiler::NativeContracts.extract_dir(File.join(GEM_ROOT, "demo/app/screens"))
    assert_equal %w[ConversationView InboxSummary], contracts.map(&:component)

    expected = InstantRecord::Compiler::SwiftCodegen.generate(contracts)
    committed = File.read(File.join(GEM_ROOT, "native/ios/Inbox/Inbox/InstantRecordContracts.swift"))
    assert_equal expected, committed, "Regenerate native/ios/Inbox/Inbox/InstantRecordContracts.swift from demo/app/screens"
  end

  test "generated Swift contracts compile cleanly against InstantRecordNative when swift is installed" do
    swift_bin = InstantRecord::Compiler::Toolchain.which("swift")
    skip "swift toolchain not installed" unless swift_bin
    skip "the package is for Apple's platforms" unless RUBY_PLATFORM.include?("darwin")

    package_dir = File.join(GEM_ROOT, "native/ios/InstantRecordNative")
    build_log, status = Open3.capture2e(swift_bin, "build", "--package-path", package_dir)
    assert status.success?, "swift build failed:\n#{build_log}"

    bin_path, status = Open3.capture2(swift_bin, "build", "--package-path", package_dir, "--show-bin-path")
    assert status.success?
    modules_dir = File.join(bin_path.strip, "Modules")
    modules_dir = bin_path.strip unless File.directory?(modules_dir)

    Dir.mktmpdir do |dir|
      sample_swift = File.join(dir, "SampleContracts.swift")
      contracts = InstantRecord::Compiler::NativeContracts.extract_source(SAMPLE_SCREEN)
      File.write(sample_swift, InstantRecord::Compiler::SwiftCodegen.generate(contracts))

      edge_swift = File.join(dir, "EdgeContracts.swift")
      edge_contracts = [
        edge_view_contract,
        empty_view_contract,
        state_collision_contract,
        self_field_contract,
        keyword_nested_contract,
        keyword_many_contract,
        out_param_contract,
        benign_shadow_names_contract,
        benign_actionless_type_contract
      ]
      File.write(edge_swift, InstantRecord::Compiler::SwiftCodegen.generate(edge_contracts))

      callsite_swift = File.join(dir, "EdgeCallSites.swift")
      File.write(callsite_swift, <<~SWIFT)
        import Foundation
        import InstantRecordNative

        func exerciseGeneratedEdgeContracts(actions: Actions) {
            let props = SelfFieldViewProps(other: "a", self: "b", nested: .init(self: "c"))
            let state = SelfFieldViewState(props: props, actions: TypedActions(actions))
            state.apply(props)
            let nested = KeywordNestedViewProps(
                type: .init(name: "t"),
                self: .init(name: "s"),
                protocol: .init(name: "p"),
                any: .init(name: "a"),
                await: "done",
                card: .init(action: .init(label: "go"))
            )
            let nestedState = KeywordNestedViewState(props: nested, actions: TypedActions(actions))
            nestedState.apply(nested)
            let benign = BenignShadowViewProps(
                firstName: "Ada",
                createdAt: Foundation.Date(),
                nativeProps: .init(label: "np"),
                decodable: .init(label: "dec"),
                encodable: .init(label: "enc"),
                item: .init(item: .init(label: "nested")),
                selfProps: .init(label: "self"),
                box: .init(
                    string: .init(),
                    int: .init(),
                    double: .init(),
                    bool: .init(),
                    date: .init(),
                    ck: .init()
                ),
                actionHolder: .init(actionType: .init(label: "inner"))
            )
            let _: Swift.String = benign.firstName
            let _: Foundation.Date = benign.createdAt
            let _: Swift.String = BenignShadowViewProps.componentName
            let benignState = BenignShadowViewState(props: benign, actions: TypedActions(actions))
            benignState.apply(benign)
            benignState.send(.schedule(at: Foundation.Date()))
            let actionless = BenignActionlessViewProps(
                string: .init(),
                date: .init(),
                ck: .init(),
                actionType: .init()
            )
            let _: Swift.String = BenignActionlessViewProps.componentName
            let actionlessState = BenignActionlessViewState(props: actionless, actions: TypedActions(actions))
            actionlessState.apply(actionless)
        }
      SWIFT

      demo_contracts = File.join(GEM_ROOT, "native/ios/Inbox/Inbox/InstantRecordContracts.swift")
      inbox_summary = File.join(GEM_ROOT, "native/ios/Inbox/Inbox/InboxSummary.swift")
      swiftc = InstantRecord::Compiler::Toolchain.which("swiftc")
      out, st = Open3.capture2e(
        swiftc, "-typecheck", "-strict-concurrency=complete",
        "-I", modules_dir, "-I", bin_path.strip,
        sample_swift, edge_swift, callsite_swift, demo_contracts, inbox_summary
      )
      assert st.success?, "swiftc -typecheck failed on generated contracts:\n#{out}"
    end
  end

  private

  def edge_view_contract
    InstantRecord::Native::Contract.new(
      component: "EdgeView",
      fields: [
        InstantRecord::Native::ContractField.new(name: "snapshot", kind: :scalar, type: "string"),
        InstantRecord::Native::ContractField.new(name: "default", kind: :scalar, type: "int"),
        InstantRecord::Native::ContractField.new(name: "class", kind: :scalar, type: "string", optional: true)
      ],
      actions: [
        InstantRecord::Native::ContractAction.new(
          name: "default",
          params: [
            InstantRecord::Native::ActionParam.new(name: "target_id", type: "string", slot: :arg),
            InstantRecord::Native::ActionParam.new(name: "retry_count", type: "int", slot: :arg, optional: true),
            InstantRecord::Native::ActionParam.new(name: "active", type: "bool", slot: :value)
          ]
        )
      ]
    )
  end

  def empty_view_contract
    InstantRecord::Native::Contract.new(component: "EmptyView", fields: [], actions: [])
  end

  def state_collision_contract
    InstantRecord::Native::Contract.new(
      component: "StateCollisionView",
      fields: [
        InstantRecord::Native::ContractField.new(name: "snapshot", kind: :scalar, type: "string"),
        InstantRecord::Native::ContractField.new(name: "props_snapshot", kind: :scalar, type: "string"),
        InstantRecord::Native::ContractField.new(name: "actions", kind: :scalar, type: "string"),
        InstantRecord::Native::ContractField.new(name: "typed_actions", kind: :scalar, type: "string"),
        InstantRecord::Native::ContractField.new(name: "default", kind: :scalar, type: "int"),
        InstantRecord::Native::ContractField.new(name: "default_value", kind: :scalar, type: "int")
      ],
      actions: [
        InstantRecord::Native::ContractAction.new(name: "refresh")
      ]
    )
  end

  def self_field_contract
    InstantRecord::Native::Contract.new(
      component: "SelfFieldView",
      fields: [
        InstantRecord::Native::ContractField.new(name: "other", kind: :scalar, type: "string"),
        InstantRecord::Native::ContractField.new(name: "self", kind: :scalar, type: "string"),
        InstantRecord::Native::ContractField.new(
          name: "nested",
          kind: :one,
          fields: [
            InstantRecord::Native::ContractField.new(name: "self", kind: :scalar, type: "string", optional: true)
          ]
        )
      ]
    )
  end

  def keyword_nested_contract
    InstantRecord::Native::Contract.new(
      component: "KeywordNestedView",
      fields: [
        InstantRecord::Native::ContractField.new(
          name: "type",
          kind: :one,
          fields: [InstantRecord::Native::ContractField.new(name: "name", kind: :scalar, type: "string")]
        ),
        InstantRecord::Native::ContractField.new(
          name: "self",
          kind: :one,
          fields: [InstantRecord::Native::ContractField.new(name: "name", kind: :scalar, type: "string")]
        ),
        InstantRecord::Native::ContractField.new(
          name: "protocol",
          kind: :one,
          fields: [InstantRecord::Native::ContractField.new(name: "name", kind: :scalar, type: "string")]
        ),
        InstantRecord::Native::ContractField.new(
          name: "any",
          kind: :one,
          fields: [InstantRecord::Native::ContractField.new(name: "name", kind: :scalar, type: "string")]
        ),
        InstantRecord::Native::ContractField.new(name: "await", kind: :scalar, type: "string"),
        InstantRecord::Native::ContractField.new(
          name: "card",
          kind: :one,
          fields: [
            InstantRecord::Native::ContractField.new(
              name: "action",
              kind: :one,
              fields: [InstantRecord::Native::ContractField.new(name: "label", kind: :scalar, type: "string")]
            )
          ]
        )
      ]
    )
  end

  def keyword_many_contract
    InstantRecord::Native::Contract.new(
      component: "KeywordManyView",
      fields: [
        InstantRecord::Native::ContractField.new(
          name: "types",
          kind: :many,
          fields: [InstantRecord::Native::ContractField.new(name: "name", kind: :scalar, type: "string")]
        ),
        InstantRecord::Native::ContractField.new(
          name: "protocols",
          kind: :many,
          optional: true,
          fields: [InstantRecord::Native::ContractField.new(name: "name", kind: :scalar, type: "string")]
        )
      ]
    )
  end

  def out_param_contract
    InstantRecord::Native::Contract.new(
      component: "OutParamView",
      fields: [],
      actions: [
        InstantRecord::Native::ContractAction.new(
          name: "send_args",
          params: [
            InstantRecord::Native::ActionParam.new(name: "out", type: "string", slot: :arg),
            InstantRecord::Native::ActionParam.new(name: "note", type: "string", slot: :arg, optional: true)
          ]
        ),
        InstantRecord::Native::ContractAction.new(
          name: "send_optional_out",
          params: [
            InstantRecord::Native::ActionParam.new(name: "out", type: "string", slot: :value, optional: true)
          ]
        ),
        InstantRecord::Native::ContractAction.new(
          name: "separate_slots",
          params: [
            InstantRecord::Native::ActionParam.new(name: "out", type: "string", slot: :arg),
            InstantRecord::Native::ActionParam.new(name: "note", type: "string", slot: :value, optional: true)
          ]
        )
      ]
    )
  end

  def benign_shadow_names_contract
    cf = InstantRecord::Native::ContractField
    InstantRecord::Native::Contract.new(
      component: "BenignShadowView",
      fields: [
        cf.new(name: "first_name", kind: :scalar, type: "string"),
        cf.new(name: "created_at", kind: :scalar, type: "date"),
        cf.new(name: "native_props", kind: :one, fields: [cf.new(name: "label", kind: :scalar, type: "string")]),
        cf.new(name: "decodable", kind: :one, fields: [cf.new(name: "label", kind: :scalar, type: "string")]),
        cf.new(name: "encodable", kind: :one, fields: [cf.new(name: "label", kind: :scalar, type: "string")]),
        cf.new(name: "item", kind: :one, fields: [
          cf.new(name: "item", kind: :one, fields: [cf.new(name: "label", kind: :scalar, type: "string")])
        ]),
        cf.new(name: "self_props", kind: :one, type_name: "BenignShadowViewProps", fields: [
          cf.new(name: "label", kind: :scalar, type: "string")
        ]),
        cf.new(name: "box", kind: :one, fields: [
          cf.new(name: "string", kind: :one, fields: []),
          cf.new(name: "int", kind: :one, fields: []),
          cf.new(name: "double", kind: :one, fields: []),
          cf.new(name: "bool", kind: :one, fields: []),
          cf.new(name: "date", kind: :one, fields: []),
          cf.new(name: "ck", kind: :one, type_name: "CodingKey", fields: [])
        ]),
        cf.new(name: "action_holder", kind: :one, fields: [
          cf.new(name: "actionType", kind: :one, type_name: "BenignShadowViewAction", fields: [
            cf.new(name: "label", kind: :scalar, type: "string")
          ])
        ])
      ],
      actions: [
        InstantRecord::Native::ContractAction.new(
          name: "schedule",
          params: [InstantRecord::Native::ActionParam.new(name: "at", type: "date", slot: :arg)]
        )
      ]
    )
  end

  def benign_actionless_type_contract
    cf = InstantRecord::Native::ContractField
    InstantRecord::Native::Contract.new(
      component: "BenignActionlessView",
      fields: [
        cf.new(name: "string", kind: :one, fields: []),
        cf.new(name: "date", kind: :one, fields: []),
        cf.new(name: "ck", kind: :one, type_name: "CodingKey", fields: []),
        cf.new(name: "actionType", kind: :one, type_name: "BenignActionlessViewAction", fields: [])
      ]
    )
  end
end
