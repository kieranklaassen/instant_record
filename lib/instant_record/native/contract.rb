require_relative "contract/types"
require_relative "contract/builders"

module InstantRecord
  module Native
    # A declarative typed prop and action contract for a native view component
    # (SwiftUI / Jetpack Compose), acting as the single source of truth for
    # CRuby runtime validation and Prism codegen into Swift/Kotlin.
    class Contract
      attr_reader :component, :screen, :fields, :actions

      def initialize(component:, fields: [], actions: [], screen: nil)
        @component = component.to_s
        @screen = screen&.to_s
        @fields = fields.freeze
        @actions = actions.freeze
        unless @component.match?(/\A[A-Z][A-Za-z0-9]*\z/)
          raise ArgumentError, "Invalid native component name #{@component.inspect}: use PascalCase (e.g. ConversationView)"
        end
      end

      def ==(other)
        other.is_a?(Contract) &&
          component == other.component &&
          fields == other.fields &&
          actions == other.actions
      end

      # Validate a rendered `swift` Node against this contract's fields.
      def validate!(node)
        validate_fields!(node, @fields, @component)
      end

      private

      def validate_fields!(node, expected_fields, path, by_name = index_fields(expected_fields))
        seen = {}

        node.children.each do |child|
          field =
            case child.kind
            when "prop" then validate_prop!(child, by_name, path)
            when "record" then validate_record!(child, by_name, path)
            when "props" then validate_list!(child, by_name, path)
            else raise ContractError, "#{path}: unexpected child node kind #{child.kind.inspect}"
            end
          seen[field.name] = true
        end

        expected_fields.each do |field|
          next if field.optional? || seen[field.name]

          raise ContractError, "#{path}: missing required prop #{field.name.inspect} (#{field.kind == :scalar ? field.type : field.kind})"
        end
      end

      def validate_prop!(node, by_name, path)
        field = declared_field!(node, by_name, path, "prop".freeze)
        raise ContractError, "#{path}.#{field.name}: expected #{field.kind} but emitted scalar prop" unless field.scalar?

        validate_type!(node, field) { "#{path}.#{field.name}" }
        field
      end

      def validate_record!(node, by_name, path)
        field = declared_field!(node, by_name, path, "nested record".freeze)
        field_path = "#{path}.#{field.name}"
        raise ContractError, "#{field_path}: expected #{field.kind} but emitted nested record" unless field.one?

        validate_fields!(node, field.fields, field_path)
        field
      end

      def validate_list!(node, by_name, path)
        field = declared_field!(node, by_name, path, "list prop".freeze)
        field_path = "#{path}.#{field.name}"
        raise ContractError, "#{field_path}: expected #{field.kind} but emitted list" unless field.many? || field.many_scalar?

        by_item_name = nil
        node.children.each_with_index do |item, index|
          if field.many?
            raise ContractError, "#{field_path}[#{index}]: expected record item, got #{item.kind.inspect}" unless item.kind == "record"

            by_item_name ||= index_fields(field.fields)
            validate_fields!(item, field.fields, "#{field_path}[#{index}]", by_item_name)
          else
            raise ContractError, "#{field_path}[#{index}]: expected scalar prop item, got #{item.kind.inspect}" unless item.kind == "prop"

            validate_type!(item, field) { "#{field_path}[#{index}]" }
          end
        end
        field
      end

      def index_fields(fields)
        fields.each_with_object({}) { |field, map| map[field.name] = field }
      end

      def declared_field!(node, by_name, path, label)
        name = node.props["name"].to_s
        by_name[name] || raise(ContractError, "#{path}: undeclared #{label} #{name.inspect}")
      end

      def validate_type!(node, field)
        actual_type = node.props["type"].to_s
        return if actual_type == field.type

        raise ContractError, "#{yield}: expected type #{field.type.inspect}, got #{actual_type.inspect}"
      end
    end

    Screen.extend(ScreenContracts::ClassMethods)
    Screen.prepend(ScreenContracts)
  end
end
