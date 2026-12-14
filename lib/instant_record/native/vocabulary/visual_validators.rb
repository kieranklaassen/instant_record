module InstantRecord
  module Native
    module Vocabulary
      module_function

      def corners?(value)
        parts = value.split
        return finite_number?(value) if parts.size == 1

        parts.size == 4 && parts.all? { |one| finite_number?(one) && one.to_f >= 0 }
      end

      def shape?(value, shapes)
        parts = value.split
        return shapes.include?(parts.first) if parts.size == 1

        parts.size == 2 && parts.first == "rounded" && finite_number?(parts[1]) && parts[1].to_f >= 0
      end

      def border?(value)
        parts = value.split
        return false if parts.empty?

        if parts.first == "rectangle"
          parts = parts.drop(1)
          return true if parts.empty?
        end

        case parts.size
        when 1 then color?(parts[0])
        when 2 then color?(parts[0]) && finite_number?(parts[1]) && parts[1].to_f >= 0
        else false
        end
      end

      def line_height?(value)
        parts = value.split
        return LINE_HEIGHT_PRESETS.include?(parts.first) if parts.size == 1
        return false unless parts.size == 2 && finite_number?(parts[1])

        amount = parts[1].to_f
        case parts.first
        when "multiple", "exact" then amount > 0
        when "leading" then amount >= 0
        else false
        end
      end

      def detents?(value)
        parts = value.split
        parts.any? && parts.all? { |one| DETENTS.include?(one) || (finite_number?(one) && one.to_f > 0) }
      end

      def transform?(value)
        parts = value.split
        parts.size == 6 && parts.all? { |one| finite_number?(one) }
      end

      def projection?(value)
        return false unless trimmed_line?(value)

        parts = value.split(/[ \t]+/)
        (parts.size == 6 || parts.size == 16) && parts.all? { |one| finite_number?(one) }
      end

      def alignment_guide?(value)
        return false unless trimmed_line?(value)

        parts = value.split(/ /, -1)
        parts.size == 2 && ALIGNMENT_GUIDES.include?(parts[0]) && finite_number?(parts[1])
      end

      def curve?(value)
        words, delay = value.split(/ ?\bdelay /, 2)
        return false if value.match?(/\bdelay\z/) || (delay && !seconds?(delay))

        name, *amounts = words.to_s.split
        (name.nil? || (CURVES + ["default"]).include?(name)) && amounts.size <= 2 && amounts.all? { |one| number?(one) }
      end

      def frame?(words)
        words.any? && words.size.even? && words.each_slice(2).all? { |name, amount| FRAMES.include?(name) && number?(amount) }
      end

      def gesture?(value)
        require "json"
        gesture = JSON.parse(value)
        GESTURES.include?(gesture["kind"]) && ways?(gesture["kind"], gesture["props"] || {})
      rescue JSON::ParserError, TypeError
        false
      end

      def ways?(kind, given)
        priority = given.fetch("priority", "")
        return false unless priority == "" || (priority == "high" && kind != "pull")
        return %w[horizontal vertical any].include?(given.fetch("axis", "any")) if kind == "drag"

        kind != "swipe" || %w[leading trailing top bottom].include?(given["edge"])
      end
    end
  end
end
