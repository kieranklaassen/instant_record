module InstantRecord
  module Native
    # Plain-Ruby builder yielded to `contract "Name" do |c| ... end`.
    class ContractBuilder
      def initialize(component, screen: nil, nested: false)
        @component = component
        @screen = screen
        @nested = nested
        @fields = []
        @field_names = {}
        @actions = []
        @action_names = {}
      end

      def prop(name, type = :string, optional: false)
        add_field(ContractField.new(name: name, kind: :scalar, type: type, optional: optional))
      end

      def string(name, optional: false) = prop(name, :string, optional: optional)
      def int(name, optional: false) = prop(name, :int, optional: optional)
      def float(name, optional: false) = prop(name, :float, optional: optional)
      def bool(name, optional: false) = prop(name, :bool, optional: optional)
      def date(name, optional: false) = prop(name, :date, optional: optional)

      def one(name, as: nil, optional: false)
        raise ArgumentError, "one #{name.inspect} requires a block describing its fields" unless block_given?

        nested = ContractBuilder.new(@component, screen: @screen, nested: true)
        yield nested
        add_field(ContractField.new(name: name, kind: :one, optional: optional, type_name: as, fields: nested.fields))
      end

      def many(name, of: nil, as: nil, optional: false)
        if of
          raise ArgumentError, "many #{name.inspect} with of: cannot also take a block" if block_given?

          add_field(ContractField.new(name: name, kind: :many_scalar, type: of, optional: optional))
        else
          raise ArgumentError, "many #{name.inspect} requires either of: or a block" unless block_given?

          nested = ContractBuilder.new(@component, screen: @screen, nested: true)
          yield nested
          add_field(ContractField.new(name: name, kind: :many, optional: optional, type_name: as, fields: nested.fields))
        end
      end

      def action(name)
        raise ArgumentError, "Actions may only be declared at the top level of a contract" if @nested

        key = name.to_s
        raise ArgumentError, "Duplicate contract action #{key.inspect} in #{@component}" if @action_names[key]

        builder = ActionBuilder.new(key)
        yield builder if block_given?
        @action_names[key] = true
        @actions << builder.build
      end

      def fields = @fields

      def build
        Contract.new(component: @component, fields: @fields, actions: @actions, screen: @screen)
      end

      private

      def add_field(field)
        if @field_names[field.name]
          raise ArgumentError, "Duplicate contract field #{field.name.inspect} in #{@component}"
        end
        @field_names[field.name] = true
        @fields << field
      end
    end

    # Plain-Ruby builder yielded to `c.action :reply do |a| ... end`.
    class ActionBuilder
      def initialize(name)
        @name = name
        @params = []
        @param_names = {}
      end

      def arg(name, type = :string, optional: false)
        add_param(ActionParam.new(name: name, type: type, slot: :arg, optional: optional))
      end

      def value(name, type = :string, optional: false)
        add_param(ActionParam.new(name: name, type: type, slot: :value, optional: optional))
      end

      def build
        ContractAction.new(name: @name, params: @params)
      end

      private

      def add_param(param)
        if @param_names[param.name]
          raise ArgumentError, "Duplicate action parameter #{param.name.inspect} in action #{@name}"
        end
        @param_names[param.name] = true
        @params << param
      end
    end

    # Mixin loaded only in CRuby (not vendored into Spinel builds) that adds
    # class-level `contract` declarations and render-time contract validation
    # onto InstantRecord::Native::Screen.
    module ScreenContracts
      module ClassMethods
        def contracts
          @contracts ||= {}
        end

        def contract(name)
          builder = ContractBuilder.new(name.to_s, screen: self.name)
          yield builder if block_given?
          built = builder.build
          if contracts.key?(built.component)
            raise ArgumentError, "Duplicate contract #{built.component.inspect} on #{self.name || 'Screen'}"
          end
          contracts[built.component] = built
        end
      end

      def render
        root = super
        validate_contracts!(root)
        root
      end

      private

      def validate_contracts!(root)
        declared = self.class.contracts
        return if declared.empty?

        validate_tree_contracts!(root, declared)
      end

      def validate_tree_contracts!(node, declared)
        if node.kind == "swift"
          contract = declared[node.text]
          contract.validate!(node) if contract
        else
          node.children.each { |child| validate_tree_contracts!(child, declared) }
        end
      end
    end
  end
end
