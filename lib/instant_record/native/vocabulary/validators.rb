module InstantRecord
  module Native
    module Vocabulary
      REVERSE_DNS = /\A[A-Za-z0-9][A-Za-z0-9_-]*(?:\.[A-Za-z0-9][A-Za-z0-9_-]*)+\z/
      UNICODE_NEWLINE = /[\r\n\v\f\u0085\u2028\u2029]/
      UNICODE_EDGE_SPACE = /\A\p{Space}|\p{Space}\z/

      module_function

      def fits?(style, value)
        case style.kind
        when :none then value.empty?
        when :flag then %w[true false].include?(value)
        when :number then number?(value)
        when :whole then value.match?(/\A\d+\z/)
        when :text then !value.empty?
        when :action then value.match?(/\A\S.*\z/)
        when :color then color?(value)
        when :colors then value.split.any? && value.split.all? { |one| color?(one) }
        when :corners then corners?(value)
        when :mask then shape?(value, MASK_SHAPES)
        when :container_shape then shape?(value, CONTAINER_SHAPES)
        when :border then border?(value)
        when :line_height then line_height?(value)
        when :detents then detents?(value)
        when :input_labels then input_labels?(value)
        when :custom_content then custom_content?(value)
        when :user_activity then user_activity?(value)
        when :continue_user_activity then continue_user_activity?(value)
        when :external_events then external_events?(value)
        when :transform then transform?(value)
        when :projection then projection?(value)
        when :alignment_guide then alignment_guide?(value)
        when :accessibility_id then namespace_id?(value)
        when :accessibility_rotor then accessibility_rotor?(value)
        when :interactive_resize then interactive_resize?(value)
        when :on_drag then on_drag?(value)
        when :on_drop then on_drop?(value)
        when :dismissal_confirmation then dismissal_confirmation?(value)
        when :file_importer then file_importer?(value)
        when :file_exporter then file_exporter?(value)
        when :file_mover then file_mover?(value)
        when :file_dialog_url_enabled then file_dialog_url_enabled?(value)
        when :cuttable then cuttable?(value)
        when :search_scopes then search_scopes?(value)
        when :search_selection then search_selection?(value)
        when :web_url then web_url?(value)
        when :words then (style.words + [style.usual].compact).include?(value)
        when :curve then curve?(value)
        when :effects then value == "none" || (value.split.any? && (value.split - EFFECTS).empty?)
        when :stagger then value.split.size.between?(1, 2) && value.split.all? { |one| number?(one) && one.to_f >= 0 }
        when :matched then value.match?(/\A\S+( follow)?\z/)
        when :phases then value.split(";").size > 1 && value.split(";").all? { |one| frame?(one.split) }
        when :frames then value.split(";").any? && value.split(";").all? { |one| seconds?(one.split.first) && frame?(one.split.drop(1)) }
        when :shown then value.match?(/\A\S+( \S.*)?\z/)
        when :gesture then gesture?(value)
        when :key then value.length == 1 || %w[return escape].include?(value)
        when :hover then hover?(value)
        when :key_press then key_press?(value)
        when :task then task?(value)
        when :on_change then on_change?(value)
        when :scroll_visibility then scroll_visibility?(value)
        when :scroll_phase then scroll_phase?(value)
        when :local then local_name?(value)
        when :coordinate_space then coordinate_space?(value)
        when :glass_union then glass_union?(value)
        when :focus then focus?(value)
        when :default_focus then default_focus?(value)
        when :given then given?(style.values, value)
        end
      end

      # "soft top", each word as its place takes it. Words come last and may
      # hold spaces.
      def given?(values, value)
        words = value.split(" ", values.size)
        values.each_with_index.all? do |one, at|
          next one.optional if words[at].nil? || words[at] == "-"

          fits?(one, words[at])
        end
      end

      # "liked true zoom 1.3 else 1"
      def when_trouble(value)
        local, held, name, rest = value.split(" ", 4)
        return "it takes #{KINDS.fetch(:when)}" unless local && held && name

        on, off = rest.to_s.split(" else ", 2)
        return "#{name} is not a style that can be swapped" unless RESTS.key?(name) || SWAPPED.include?(name)
        return "#{name} needs an else" if off.nil? && !RESTS.key?(name)

        [on, off].compact.each { |one| said = problem(name, one.to_s) and return said.delete_suffix(".") }
        nil
      end

      # Ruby's Float takes "1_000" and " 1", which Swift's Double does not.
      def number?(text) = text.match?(/\A-?(\d+(\.\d*)?|\.\d+)(e[-+]?\d+)?\z/)

      # Checks IEEE-754 double finiteness without invoking String#to_f on
      # out-of-range exponents, which warns under -w.
      def finite_number?(text)
        return false unless number?(text)

        mantissa, exponent = text.delete_prefix("-").split("e", 2)
        whole, fraction = mantissa.split(".", 2)
        digits = "#{whole}#{fraction}"
        first = digits.index(/[1-9]/)
        return true unless first

        scale = whole.length - first - 1 + exponent.to_i
        return scale < 308 unless scale == 308

        tail = digits[(first + 1)..]
        "#{digits[first]}#{".#{tail}" unless tail.empty?}e308".to_r.to_f.finite?
      end

      def seconds?(text) = number?(text.to_s) && text.to_f >= 0
      def color?(text) = COLORS.include?(text) || text.match?(/\A#\h{6}\z/)

      def strip_unicode(text)
        text.sub(/\A\p{Space}+/, "").sub(/\p{Space}+\z/, "")
      end

      def trimmed_line?(value)
        !value.empty? && !value.match?(UNICODE_NEWLINE) && !value.match?(UNICODE_EDGE_SPACE)
      end
      private_class_method :trimmed_line?

      def dollar_local?(token)
        return false unless token.start_with?("$")

        local = token.delete_prefix("$")
        !local.empty? && !local.match?(/\p{Space}/)
      end

      def unique_keyed_items?(text, separator)
        items = text.split(",", -1)
        return false if items.empty?

        seen = {}
        items.all? do |item|
          trimmed = strip_unicode(item)
          next false if trimmed.empty?

          if trimmed.include?(separator)
            key, label = trimmed.split(separator, 2)
            key = strip_unicode(key)
            label = strip_unicode(label)
            next false if key.empty? || label.empty?
          else
            key = trimmed
          end
          next false if seen.key?(key)

          seen[key] = true
        end
      end
      private_class_method :unique_keyed_items?

      def local_name?(value)
        return false if value.empty? || value.strip != value

        !value.match?(/\s/)
      end

      def coordinate_space?(value)
        !value.empty? && value.strip == value
      end

      def namespace_id?(value)
        trimmed_line?(value)
      end

      def glass_union?(value)
        namespace_id?(value)
      end

      def web_url?(value)
        require "uri"
        return false if value.empty? || value.strip != value

        uri = URI.parse(value)
        %w[http https].include?(uri.scheme&.downcase) && !uri.host.to_s.empty?
      rescue URI::InvalidURIError
        false
      end
    end
  end
end
