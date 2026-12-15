module InstantRecord
  module Native
    # Raised in CRuby / tests when a screen's rendered `swift` / `component`
    # node does not match the typed contract declared on that screen.
    class ContractError < StandardError; end

    # One scalar, nested object, or list field in a typed native prop contract.
    class ContractField
      SCALAR_TYPES = %w[string int float bool date].freeze
      KINDS = %i[scalar one many many_scalar].freeze

      attr_reader :name, :kind, :type, :optional, :type_name, :fields

      def initialize(name:, kind:, type: nil, optional: false, type_name: nil, fields: [])
        @name = name.to_s
        @kind = kind
        @type = type&.to_s
        @optional = !!optional
        @type_name = type_name&.to_s
        @fields = fields.freeze
        validate_definition!
      end

      def optional? = @optional
      def scalar? = @kind == :scalar
      def one? = @kind == :one
      def many? = @kind == :many
      def many_scalar? = @kind == :many_scalar

      def ==(other)
        other.is_a?(ContractField) &&
          name == other.name &&
          kind == other.kind &&
          type == other.type &&
          optional == other.optional &&
          type_name == other.type_name &&
          fields == other.fields
      end

      private

      def validate_definition!
        unless @name.match?(/\A[a-z][a-zA-Z0-9_]*\z/)
          raise ArgumentError, "Invalid contract field name #{@name.inspect}: use lowerCamelCase or snake_case starting with a letter"
        end
        unless KINDS.include?(@kind)
          raise ArgumentError, "Unknown contract field kind #{@kind.inspect}"
        end
        if (@kind == :scalar || @kind == :many_scalar) && !SCALAR_TYPES.include?(@type)
          raise ArgumentError, "Unknown contract type #{@type.inspect} for field #{@name.inspect} (expected one of #{SCALAR_TYPES.join(', ')})"
        end
        if @type_name && !@type_name.match?(/\A[A-Z][A-Za-z0-9]*\z/)
          raise ArgumentError, "Invalid nested type name #{@type_name.inspect} for field #{@name.inspect}: use PascalCase"
        end
      end
    end

    # One typed parameter on a native action, carried either in `args` or `values`.
    class ActionParam
      SLOTS = %i[arg value].freeze

      attr_reader :name, :type, :slot, :optional

      def initialize(name:, type: "string", slot: :arg, optional: false)
        @name = name.to_s
        @type = type.to_s
        @slot = slot
        @optional = !!optional

        unless @name.match?(/\A[a-z][a-zA-Z0-9_]*\z/)
          raise ArgumentError, "Invalid action parameter name #{@name.inspect}"
        end
        unless ContractField::SCALAR_TYPES.include?(@type)
          raise ArgumentError, "Unknown action parameter type #{@type.inspect} for #{@name.inspect}"
        end
        unless SLOTS.include?(@slot)
          raise ArgumentError, "Unknown action parameter slot #{@slot.inspect}"
        end
      end

      def optional? = @optional
      def arg? = @slot == :arg
      def value? = @slot == :value

      def ==(other)
        other.is_a?(ActionParam) &&
          name == other.name &&
          type == other.type &&
          slot == other.slot &&
          optional == other.optional
      end
    end

    # One typed action a native view can dispatch back to its Ruby screen.
    class ContractAction
      attr_reader :name, :params

      def initialize(name:, params: [])
        @name = name.to_s
        @params = params.freeze
        unless @name.match?(/\A[a-z][a-zA-Z0-9_]*\z/)
          raise ArgumentError, "Invalid contract action name #{@name.inspect}"
        end
      end

      def args = @params.select(&:arg?)
      def values = @params.select(&:value?)

      def ==(other)
        other.is_a?(ContractAction) && name == other.name && params == other.params
      end
    end
  end
end
