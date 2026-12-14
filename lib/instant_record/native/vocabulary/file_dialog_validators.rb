module InstantRecord
  module Native
    module Vocabulary
      FILE_EXTENSION_TOKEN = /\A[A-Za-z0-9][A-Za-z0-9_+-]*\z/
      UNSAFE_PATH_CHAR = %r{[\x00-\x1f\x7f/\\:]}

      module_function

      def safe_path_component?(name)
        !name.empty? && name != "." && name != ".." && !name.match?(UNSAFE_PATH_CHAR) && !name.match?(UNICODE_NEWLINE)
      end

      def sandbox_file_path?(value)
        return false unless trimmed_line?(value)

        segments = value.split("/", -1)
        return false if segments.size < 2
        return false unless FILE_DIALOG_ROOTS.include?(segments[0])

        segments.drop(1).all? { |component| safe_path_component?(component) }
      end

      def file_importer?(value)
        return false unless trimmed_line?(value)

        segments = value.split(";", -1)
        return false unless segments.size == 3 || segments.size == 4
        return false unless dollar_local?(strip_unicode(segments[0]))

        types = segments[1].split(",", -1)
        return false if types.empty?

        seen = {}
        valid_types = types.all? do |item|
          token = strip_unicode(item)
          next false unless FILE_IMPORT_TYPES.include?(token) && !seen.key?(token)

          seen[token] = true
        end
        return false unless valid_types

        if segments.size == 4
          mode = strip_unicode(segments[2])
          return false unless %w[single multiple].include?(mode)

          action = strip_unicode(segments[3])
        else
          action = strip_unicode(segments[2])
        end
        !action.empty?
      end

      def file_exporter?(value)
        return false unless trimmed_line?(value)

        segments = value.split(";", -1)
        return false unless segments.size == 4 || segments.size == 5
        return false unless dollar_local?(strip_unicode(segments[0]))
        return false unless dollar_local?(strip_unicode(segments[1]))
        return false unless FILE_EXPORT_TYPES.include?(strip_unicode(segments[2]))

        if segments.size == 5
          filename = strip_unicode(segments[3])
          return false unless safe_path_component?(filename)

          action = strip_unicode(segments[4])
        else
          action = strip_unicode(segments[3])
        end
        !action.empty?
      end

      def file_mover?(value)
        return false unless trimmed_line?(value)

        segments = value.split(";", -1)
        return false unless segments.size == 3
        return false unless dollar_local?(strip_unicode(segments[0]))

        source = strip_unicode(segments[1])
        valid_source = source.start_with?("$") ? dollar_local?(source) : sandbox_file_path?(source)
        return false unless valid_source

        !strip_unicode(segments[2]).empty?
      end

      def file_dialog_url_enabled?(value)
        return false unless trimmed_line?(value)

        clauses = value.split(";", -1)
        return false if clauses.empty?

        seen_clauses = {}
        clauses.all? do |clause|
          trimmed = strip_unicode(clause)
          next false if trimmed.empty?

          if trimmed == "directories"
            next false if seen_clauses.key?("directories")

            next seen_clauses["directories"] = true
          end

          key, body = trimmed.split(":", 2)
          next false if body.nil?

          key = strip_unicode(key)
          body = strip_unicode(body)
          next false if body.empty? || seen_clauses.key?(key)

          items = body.split(",", -1)
          next false if items.empty?

          seen_items = {}
          valid = case key
          when "ext"
            items.all? do |item|
              token = strip_unicode(item)
              lowered = token.downcase
              next false unless FILE_EXTENSION_TOKEN.match?(token) && !seen_items.key?(lowered)

              seen_items[lowered] = true
            end
          when "prefix", "contains"
            items.all? do |item|
              token = strip_unicode(item)
              next false if token.empty? || token.match?(UNSAFE_PATH_CHAR) || seen_items.key?(token)

              seen_items[token] = true
            end
          else
            false
          end
          next false unless valid

          seen_clauses[key] = true
        end
      end
    end
  end
end
