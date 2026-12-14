module InstantRecord
  module Native
    module Vocabulary
      module_function

      def hover?(value)
        return false if value.empty? || value.strip != value
        return value.match?(/\A\$[^\s;]+\z/) if value.start_with?("$")

        parts = value.split(";", -1)
        parts.size <= 2 && parts.all? { |one| !one.strip.empty? }
      end

      def key_press?(value)
        return false if value.empty? || value.strip != value

        key, action = value.split(" ", 2)
        return false if key.nil? || action.nil? || action.strip.empty?

        KEY_PRESS_KEYS.include?(key) || (key.length == 1 && !key.match?(/\A[\x00-\x20\x7f]\z/))
      end

      def task?(value)
        return false if value.empty? || value.strip != value

        parts = value.split(";", -1)
        parts.size <= 2 && parts.all? { |one| !one.strip.empty? }
      end

      def on_change?(value)
        return false if value.empty? || value.strip != value

        if value.include?(";")
          parts = value.split(";", -1)
          return false unless parts.size == 2

          local = parts[0].strip
          action = parts[1].strip
        else
          local, action = value.split(" ", 2)
          return false if local.nil? || action.nil?

          action = action.strip
        end
        !local.empty? && !local.match?(/\s/) && !action.empty?
      end

      def scroll_visibility?(value)
        return false if value.empty? || value.strip != value

        first, rest = value.split(" ", 2)
        numeric_like = first.match?(/\A[+-]?[0-9.]/) || first.match?(/\A[+-]?(?:s?nan(?:\([^)]*\))?|inf(?:inity)?)\z/i)
        if numeric_like
          return false unless finite_number?(first)

          threshold = first.to_f
          threshold >= 0.0 && threshold <= 1.0 && !rest.nil? && !rest.strip.empty?
        else
          true
        end
      end

      def scroll_phase?(value)
        return false if value.empty? || value.strip != value
        return value.match?(/\A\$[^\s;]+\z/) if value.start_with?("$")

        true
      end

      def interactive_resize?(value)
        return false unless trimmed_line?(value)
        return value.match?(/\A\$[^\p{Space};]+\z/) if value.start_with?("$")

        parts = value.split(";", -1)
        parts.size <= 2 && parts.all? { |one| !strip_unicode(one).empty? }
      end

      def focus?(value)
        return false if value.empty? || value.strip != value

        if value.include?("=")
          local, match_value = value.split("=", 2)
          local = local.strip
          match_value = match_value.strip
          !local.empty? && !local.match?(/\s/) && !match_value.empty?
        else
          !value.match?(/\s/)
        end
      end

      def default_focus?(value)
        return false if value.empty? || value.strip != value

        %w[true false].include?(value) || focus?(value)
      end

      def search_scopes?(value)
        return false unless trimmed_line?(value)

        segments = value.split(";", -1)
        return false unless segments.size == 2

        local = strip_unicode(segments[0])
        return false if local.empty? || local.match?(/\p{Space}/)

        unique_keyed_items?(segments[1], "=")
      end

      def search_selection?(value)
        !value.empty? && !value.start_with?("$") && !value.match?(UNICODE_NEWLINE) && !value.match?(/\p{Space}/)
      end

      def input_labels?(value)
        parts = value.split(",", -1)
        parts.any? && parts.all? { |one| !one.strip.empty? }
      end

      def custom_content?(value)
        label, detail = value.split(":", 2)
        !detail.nil? && !label.strip.empty? && !detail.strip.empty?
      end

      def accessibility_rotor?(value)
        return false unless trimmed_line?(value)

        segments = value.split(";", -1)
        return false unless segments.size == 2

        label = strip_unicode(segments[0])
        return false if label.empty?

        unique_keyed_items?(segments[1], ":")
      end

      def user_activity?(value)
        return false if value.empty? || value.strip != value

        type, title = value.split(" ", 2)
        REVERSE_DNS.match?(type.to_s) && (title.nil? || !title.strip.empty?)
      end

      def continue_user_activity?(value)
        return false if value.empty? || value.strip != value

        type, action = value.split(" ", 2)
        REVERSE_DNS.match?(type.to_s) && !action.nil? && !action.strip.empty?
      end

      def external_events?(value)
        return false if value.empty? || value.strip != value

        segments = value.split(";", -1)
        return false if segments.size > 2

        segments.all? do |segment|
          patterns = segment.split(",", -1)
          patterns.any? && patterns.all? { |one| !one.strip.empty? }
        end
      end

      def cuttable?(value)
        return false unless trimmed_line?(value)

        segments = value.split(";", -1)
        return false if segments.size > 2
        return true if segments.size == 1

        text = strip_unicode(segments[0])
        action = strip_unicode(segments[1])
        !text.empty? && !action.empty?
      end

      def on_drag?(value)
        !value.empty? && !value.match?(UNICODE_NEWLINE) && !strip_unicode(value).empty?
      end

      def on_drop?(value)
        return false unless trimmed_line?(value)

        if value.start_with?("$")
          segments = value.split(";", -1)
          return false unless segments.size == 2

          dollar_local?(strip_unicode(segments[0])) && !strip_unicode(segments[1]).empty?
        else
          !value.include?(";")
        end
      end

      def dismissal_confirmation?(value)
        return false unless trimmed_line?(value)

        segments = value.split(";", -1)
        return false unless segments.size == 4

        title, presented_raw, confirm_label, action = segments.map { |segment| strip_unicode(segment) }
        !title.empty? && dollar_local?(presented_raw) && !confirm_label.empty? && !action.empty?
      end
    end
  end
end
