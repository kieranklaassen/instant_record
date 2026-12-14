module InstantRecord
  module Native
    module Vocabulary
      module_function

      # Told of each mistake once. Set by the engine in development and test.
      def watch(&teller)
        @teller = teller
        @told = {}
        @looked = {}
        Node.prepend(Watched) unless Node < Watched
      end

      def unwatch = @teller = nil

      def tell(name, value)
        return unless @teller

        # A value may be another for every row: no more than so many are told,
        # and what was looked at once is not looked at again on each draw.
        key = "#{name} #{value}"
        return if @told.size >= 500 || @looked.key?(key)

        @looked.clear if @looked.size >= 5000
        @looked[key] = true
        said = problem(name.to_s, value.to_s)
        return if said.nil? || @told.key?(said)

        @told[said] = true
        @teller.call(said, caller_locations(2, 1)&.first)
      end

      # What development puts over Node. The compiled Node has none of it.
      module Watched
        def styled(name, value = "")
          Vocabulary.tell(name, value)
          super
        end
      end
    end
  end
end
