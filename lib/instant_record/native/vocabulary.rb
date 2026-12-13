require_relative "vocabulary_generated"

module InstantRecord
  module Native
    # Every name `styled` takes and what its value may be. The tests, the
    # table in docs/ios/elements.md and `rake native:audit` read it, and in
    # development it says when a name or a value is not one of these.
    #
    # The phone never holds this file. An app that does not know a name
    # ignores it, so that newer Ruby is drawn by an older app.
    module Vocabulary
      # `words` are those Swift looks for, and `usual` the one that stands for
      # its default. `optional` is true where the value may be left out.
      # `values` are those of a style that takes more than one, each a Style.
      Style = Struct.new(:name, :group, :kind, :words, :usual, :optional, :says, :values, keyword_init: true)

      GROUPS = ["Text", "Room", "Look", "Behaviour", "Motion", "Lists", "Spoken", "Typing", "Other", "SwiftUI"].freeze

      COLORS = %w[tint ink primary muted secondary accent surface page fill red orange yellow green mint teal cyan blue indigo purple pink brown gray white black clear].freeze
      PLACES = %w[leading trailing top bottom topLeading topTrailing bottomLeading bottomTrailing].freeze
      CURVES = %w[spring bouncy snappy smooth ease-in ease-out ease-in-out linear].freeze
      EFFECTS = %w[fade scale blur top bottom leading trailing].freeze
      FRAMES = %w[scale opacity rotate x y blur].freeze
      GESTURES = %w[drag swipe hold pinch turn taps pull].freeze
      MASK_SHAPES = %w[capsule circle rounded].freeze
      CONTAINER_SHAPES = %w[capsule circle rectangle rounded].freeze
      LINE_HEIGHT_PRESETS = %w[normal tight loose variable].freeze
      DETENTS = %w[medium large].freeze
      KEY_PRESS_KEYS = %w[return escape space tab delete delete-forward up down left right home end page-up page-down].freeze
      ALIGNMENT_GUIDES = %w[leading center trailing top center-y bottom first-text-baseline last-text-baseline].freeze
      FILE_IMPORT_TYPES = %w[plain-text utf8-text json csv tsv html xml pdf image png jpeg audio movie zip folder data item].freeze
      FILE_EXPORT_TYPES = %w[plain-text utf8-text json csv tsv html xml data].freeze
      FILE_DIALOG_ROOTS = %w[documents caches temporary].freeze
      # What a style is while `when` does not hold. One that is not here
      # needs an `else`.
      RESTS = {
        "opacity" => "1", "zoom" => "1", "offset-x" => "0", "offset-y" => "0", "rotate" => "0", "rotate-3d" => "0", "blur" => "0",
        "saturation" => "1", "contrast" => "1", "brightness" => "0", "grayscale" => "0", "hue" => "0", "padding" => "0", "corner" => "0"
      }.freeze
      # What else `when` may swap, given an `else`.
      SWAPPED = %w[color background tint font weight width height border].freeze

      KINDS = {
        none: "no value",
        flag: "nothing, `true` or `false`",
        number: "a number",
        whole: "a whole number",
        text: "words",
        action: "an action's name",
        color: "a colour",
        colors: "colours with spaces between",
        corners: "a number, or four non-negative numbers (`topLeading topTrailing bottomTrailing bottomLeading`)",
        mask: "`capsule`, `circle`, or `rounded` with an optional corner radius",
        container_shape: "`capsule`, `circle`, `rectangle`, or `rounded` with an optional corner radius",
        border: "a colour with an optional width, or `rectangle` with an optional colour and width",
        line_height: "`normal`, `tight`, `loose`, `variable`, `multiple` with a positive factor, `exact` with positive points, or `leading` with a non-negative increase",
        detents: "one or more of `medium`, `large`, a fraction up to `1`, or a height in points",
        input_labels: "one or more labels with commas between",
        custom_content: "a label and value with `:` between (such as `Author: Ada`)",
        user_activity: "a reverse-DNS activity type (such as `com.example.view`), with an optional title after a space",
        continue_user_activity: "a reverse-DNS activity type (such as `com.example.view`) and an action's name",
        external_events: "comma-separated event patterns for `preferring`, optionally followed by `;` and comma-separated patterns for `allowing` (defaults to `preferring`)",
        transform: "six numbers (`a b c d tx ty`) for an affine transform",
        projection: "six numbers (`a b c d tx ty`) for an affine transform or sixteen numbers (`m11` through `m44`) for a 3D projection matrix",
        alignment_guide: "a guide (`#{ALIGNMENT_GUIDES.join("`, `")}`) and a finite offset",
        accessibility_id: "a non-empty identifier",
        accessibility_rotor: "a rotor label, `;`, and one or more comma-separated entries (`id` or `id: Label`)",
        interactive_resize: "an action's name, two with `;` between for start and end, or `$` and a local's name",
        on_drag: "a non-empty plain-text payload",
        on_drop: "an action's name, or `$` and a local's name followed by `;` and an action's name",
        dismissal_confirmation: "a title, `$` and a boolean local's name, a confirm button label, and an action's name, separated by `;`",
        file_importer: "`$` and a boolean local's name, one or more comma-separated content types (`#{FILE_IMPORT_TYPES.join("`, `")}`), optional `single` or `multiple`, and an action's name, separated by `;`",
        file_exporter: "`$` and a boolean local's name, `$` and a content local's name, a content type (`#{FILE_EXPORT_TYPES.join("`, `")}`), optional default filename, and an action's name, separated by `;`",
        file_mover: "`$` and a boolean local's name, a sandbox path (`#{FILE_DIALOG_ROOTS.join("`, `")}` followed by `/<path>`) or `$` and a path local's name, and an action's name, separated by `;`",
        file_dialog_url_enabled: "one or more `;`-separated clauses: `directories`, `ext: <extensions>`, `prefix: <prefixes>`, or `contains: <substrings>`",
        cuttable: "text to cut, optionally followed by `;` and an action's name",
        search_scopes: "a local's name, `;`, and one or more comma-separated scopes (`Label` or `value=Label`)",
        search_selection: "a local's name",
        web_url: "an `http` or `https` URL",
        curve: "`default`, `#{CURVES.join("`, `")}`, then seconds, bounce and `delay` with seconds",
        effects: "one or more of `#{EFFECTS.join("`, `")}`, or `none`",
        stagger: "its place, counted from 0, then the seconds between two",
        matched: "a name, and `follow` on all but one of those that share it",
        phases: "phases with `;` between, each a list of `#{FRAMES.join("`, `")}` with a number",
        frames: "frames with `;` between, each its seconds and a list as for `phases`",
        shown: "a local's name, then the value it must have, or `!` and one it must not",
        when: "a local's name, its value, a style and its value, and `else` with another",
        glass_union: "a union identifier",
        key: "one character, pressed with Command, or `return` or `escape`",
        hover: "an action's name, two with `;` between for enter and leave, or `$` and a local's name",
        key_press: "a key (one character or `#{KEY_PRESS_KEYS.join("`, `")}`) and an action's name",
        task: "an action's name, or an id and an action with `;` between",
        on_change: "a local's name and an action's name, with a space or `;` between",
        scroll_visibility: "an action's name, or a visibility threshold from `0` to `1` and an action's name",
        scroll_phase: "an action's name, or `$` and a local's name",
        local: "a local's name",
        coordinate_space: "a coordinate space name",
        focus: "a local's name, or a local's name and value with `=` between",
        default_focus: "`true`, `false`, a local's name, or a local's name and value with `=` between",
        gesture: "written by the `on_` methods",
        given: "values in order, with `-` for Swift's own",
        words: "one of"
      }.freeze

      module_function

      def all = STYLES.values
      def names = STYLES.keys

      # What is wrong with a style, as a sentence, or nil.
      def problem(name, value = "")
        style = STYLES[name]
        return unknown(name) unless style
        return nil if value.empty? && style.optional
        if style.kind == :when
          said = when_trouble(value)
          return said && "styled(\"when\") was given #{value.inspect}: #{said}."
        end
        return nil if fits?(style, value)

        given = value.empty? ? "was given nothing" : "was given #{value.inspect}"
        "styled(#{name.inspect}) #{given}. It takes #{takes(style)}."
      end

      # As docs/ios/elements.md says it.
      def takes(style)
        return "#{KINDS.fetch(:given)}: #{style.values.map { |one| takes(one) }.join("; then ")}" if style.kind == :given

        said = style.kind == :words ? (style.words + [style.usual].compact).map { |word| "`#{word}`" }.join(", ") : KINDS.fetch(style.kind)
        style.optional && !%i[none flag].include?(style.kind) ? "#{said}, or nothing" : said
      end

      def unknown(name)
        near = DidYouMean::SpellChecker.new(dictionary: names).correct(name).first if defined?(DidYouMean::SpellChecker)
        "styled(#{name.inspect}) is no style this version knows.#{near ? " Did you mean #{near.inspect}?" : ""}"
      end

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

      REVERSE_DNS = /\A[A-Za-z0-9][A-Za-z0-9_-]*(?:\.[A-Za-z0-9][A-Za-z0-9_-]*)+\z/
      UNICODE_NEWLINE = /[\r\n\v\f\u0085\u2028\u2029]/
      UNICODE_EDGE_SPACE = /\A\p{Space}|\p{Space}\z/

      def strip_unicode(text)
        text.sub(/\A\p{Space}+/, "").sub(/\p{Space}+\z/, "")
      end

      def input_labels?(value)
        parts = value.split(",", -1)
        parts.any? && parts.all? { |one| !one.strip.empty? }
      end

      def custom_content?(value)
        label, detail = value.split(":", 2)
        !detail.nil? && !label.strip.empty? && !detail.strip.empty?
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

      def transform?(value)
        parts = value.split
        parts.size == 6 && parts.all? { |one| finite_number?(one) }
      end

      def projection?(value)
        return false if value.empty? || value.match?(UNICODE_NEWLINE) || value.match?(UNICODE_EDGE_SPACE)

        parts = value.split(/[ \t]+/)
        (parts.size == 6 || parts.size == 16) && parts.all? { |one| finite_number?(one) }
      end

      def cuttable?(value)
        return false if value.empty? || value.match?(UNICODE_NEWLINE) || value.match?(UNICODE_EDGE_SPACE)

        segments = value.split(";", -1)
        return false if segments.size > 2
        return true if segments.size == 1

        text = strip_unicode(segments[0])
        action = strip_unicode(segments[1])
        !text.empty? && !action.empty?
      end

      def search_scopes?(value)
        return false if value.empty? || value.match?(UNICODE_NEWLINE) || value.match?(UNICODE_EDGE_SPACE)

        segments = value.split(";", -1)
        return false unless segments.size == 2

        local = strip_unicode(segments[0])
        return false if local.empty? || local.match?(/\p{Space}/)

        items = segments[1].split(",", -1)
        return false if items.empty?

        seen = {}
        items.all? do |item|
          trimmed = strip_unicode(item)
          next false if trimmed.empty?

          if trimmed.include?("=")
            scope_value, label = trimmed.split("=", 2)
            scope_value = strip_unicode(scope_value)
            label = strip_unicode(label)
            next false if scope_value.empty? || label.empty?
          else
            scope_value = trimmed
          end
          next false if seen.key?(scope_value)

          seen[scope_value] = true
        end
      end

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

        KEY_PRESS_KEYS.include?(key) || (key.length == 1 && !key.match?(/\A[\s\x00-\x1f\x7f]\z/))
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

      def local_name?(value)
        return false if value.empty? || value.strip != value

        !value.match?(/\s/)
      end

      def coordinate_space?(value)
        !value.empty? && value.strip == value
      end

      def namespace_id?(value)
        !value.empty? && !value.match?(UNICODE_NEWLINE) && !value.match?(UNICODE_EDGE_SPACE)
      end

      def glass_union?(value)
        namespace_id?(value)
      end

      def accessibility_rotor?(value)
        return false if value.empty? || value.match?(UNICODE_NEWLINE) || value.match?(UNICODE_EDGE_SPACE)

        segments = value.split(";", -1)
        return false unless segments.size == 2

        label = strip_unicode(segments[0])
        return false if label.empty?

        items = segments[1].split(",", -1)
        return false if items.empty?

        seen = {}
        items.all? do |item|
          trimmed = strip_unicode(item)
          next false if trimmed.empty?

          if trimmed.include?(":")
            entry_id, entry_label = trimmed.split(":", 2)
            entry_id = strip_unicode(entry_id)
            entry_label = strip_unicode(entry_label)
            next false if entry_id.empty? || entry_label.empty?
          else
            entry_id = trimmed
          end
          next false if seen.key?(entry_id)

          seen[entry_id] = true
        end
      end

      def alignment_guide?(value)
        return false if value.empty? || value.match?(UNICODE_NEWLINE) || value.match?(UNICODE_EDGE_SPACE)

        parts = value.split(/ /, -1)
        parts.size == 2 && ALIGNMENT_GUIDES.include?(parts[0]) && finite_number?(parts[1])
      end

      def interactive_resize?(value)
        return false if value.empty? || value.match?(UNICODE_NEWLINE) || value.match?(UNICODE_EDGE_SPACE)
        return value.match?(/\A\$[^\p{Space};]+\z/) if value.start_with?("$")

        parts = value.split(";", -1)
        parts.size <= 2 && parts.all? { |one| !strip_unicode(one).empty? }
      end

      def on_drag?(value)
        !value.empty? && !value.match?(UNICODE_NEWLINE) && !strip_unicode(value).empty?
      end

      def on_drop?(value)
        return false if value.empty? || value.match?(UNICODE_NEWLINE) || value.match?(UNICODE_EDGE_SPACE)

        if value.start_with?("$")
          segments = value.split(";", -1)
          return false unless segments.size == 2

          local = strip_unicode(segments[0]).delete_prefix("$")
          action = strip_unicode(segments[1])
          !local.empty? && !local.match?(/\p{Space}/) && !action.empty?
        else
          !value.include?(";")
        end
      end

      def dismissal_confirmation?(value)
        return false if value.empty? || value.match?(UNICODE_NEWLINE) || value.match?(UNICODE_EDGE_SPACE)

        segments = value.split(";", -1)
        return false unless segments.size == 4

        title = strip_unicode(segments[0])
        presented_raw = strip_unicode(segments[1])
        confirm_label = strip_unicode(segments[2])
        action = strip_unicode(segments[3])
        return false if title.empty? || !presented_raw.start_with?("$") || confirm_label.empty? || action.empty?

        presented = presented_raw.delete_prefix("$")
        !presented.empty? && !presented.match?(/\p{Space}/)
      end

      FILE_EXTENSION_TOKEN = /\A[A-Za-z0-9][A-Za-z0-9_+-]*\z/
      UNSAFE_PATH_CHAR = %r{[\x00-\x1f\x7f/\\:]}

      def dollar_local?(token)
        return false unless token.start_with?("$")

        local = token.delete_prefix("$")
        !local.empty? && !local.match?(/\p{Space}/)
      end

      def safe_path_component?(name)
        !name.empty? && name != "." && name != ".." && !name.match?(UNSAFE_PATH_CHAR) && !name.match?(UNICODE_NEWLINE)
      end

      def sandbox_file_path?(value)
        return false if value.empty? || value.match?(UNICODE_NEWLINE) || value.match?(UNICODE_EDGE_SPACE)

        segments = value.split("/", -1)
        return false if segments.size < 2
        return false unless FILE_DIALOG_ROOTS.include?(segments[0])

        segments.drop(1).all? { |component| safe_path_component?(component) }
      end

      def file_importer?(value)
        return false if value.empty? || value.match?(UNICODE_NEWLINE) || value.match?(UNICODE_EDGE_SPACE)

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
        return false if value.empty? || value.match?(UNICODE_NEWLINE) || value.match?(UNICODE_EDGE_SPACE)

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
        return false if value.empty? || value.match?(UNICODE_NEWLINE) || value.match?(UNICODE_EDGE_SPACE)

        segments = value.split(";", -1)
        return false unless segments.size == 3
        return false unless dollar_local?(strip_unicode(segments[0]))

        source = strip_unicode(segments[1])
        valid_source = source.start_with?("$") ? dollar_local?(source) : sandbox_file_path?(source)
        return false unless valid_source

        !strip_unicode(segments[2]).empty?
      end

      def file_dialog_url_enabled?(value)
        return false if value.empty? || value.match?(UNICODE_NEWLINE) || value.match?(UNICODE_EDGE_SPACE)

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

      def search_selection?(value)
        !value.empty? && !value.start_with?("$") && !value.match?(UNICODE_NEWLINE) && !value.match?(/\p{Space}/)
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

      def web_url?(value)
        require "uri"
        return false if value.empty? || value.strip != value

        uri = URI.parse(value)
        %w[http https].include?(uri.scheme&.downcase) && !uri.host.to_s.empty?
      rescue URI::InvalidURIError
        false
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

      # The table in docs/ios/elements.md.
      def table
        out = +""
        GROUPS.each do |group|
          out << "### #{group}\n\n| Name | Value |\n|---|---|\n"
          all.select { |style| style.group == group }.each { |style| out << "| `#{style.name}` | #{style.says ? "#{style.says}: " : ""}#{takes(style)} |\n" }
          out << "\n"
        end
        out.chomp
      end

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

      STYLES = begin
        found = {}
        add = lambda do |group, kind, list, words: nil, usual: nil, optional: false, says: nil|
          list.split.each do |name|
            found[name] = Style.new(name: name, group: group, kind: kind, words: words.to_s.split, usual: usual, optional: optional || %i[none flag].include?(kind), says: says).freeze
          end
        end

        add.call "Text", :words, "font", words: "largeTitle title title2 title3 headline subheadline body callout footnote caption caption2"
        add.call "Text", :words, "weight", words: "ultraLight thin light regular medium semibold bold heavy black"
        add.call "Text", :words, "design", words: "serif rounded monospaced", usual: "default"
        add.call "Text", :flag, "bold italic underline strike"
        add.call "Text", :whole, "lines", says: "at most so many"
        add.call "Text", :words, "align", words: "leading trailing", usual: "center"
        add.call "Text", :number, "tracking line-spacing"
        add.call "Text", :line_height, "line-height", says: "from iOS 26 (macOS 26)"
        add.call "Text", :words, "case", words: "upper lower"
        add.call "Text", :none, "monospaced selectable"
        add.call "Text", :flag, "monospaced-text"
        add.call "Text", :number, "scale", says: "the smallest it may shrink to"
        add.call "Text", :words, "truncate", words: "head middle", usual: "tail"
        add.call "Text", :words, "font-width", words: "compressed condensed expanded", usual: "standard"
        add.call "Text", :words, "face", words: "title ui reading", says: "which of the theme's named faces, whatever the style"
        add.call "Text", :words, "type-size", words: "small medium large xLarge xxLarge xxxLarge accessibility1 accessibility2 accessibility3", says: "the largest the text may grow"

        add.call "Room", :number, "padding padding-x padding-y padding-top padding-bottom", optional: true
        add.call "Room", :number, "width height max-width"
        add.call "Room", :words, "fill fill-width fill-height", words: PLACES.join(" "), usual: "center", optional: true
        add.call "Room", :none, "fixed"
        add.call "Room", :number, "ratio offset-x offset-y priority z"
        add.call "Room", :coordinate_space, "coordinate-space"
        add.call "Room", :alignment_guide, "alignment-guide"

        add.call "Look", :color, "color background"
        add.call "Look", :color, "tint", optional: true
        add.call "Look", :border, "border", optional: true
        add.call "Look", :corners, "corner", optional: true
        add.call "Look", :number, "shadow blur", optional: true
        add.call "Look", :number, "opacity"
        add.call "Look", :none, "glass", says: "from iOS 26 (macOS 26; ultra-thin material capsule before)"
        add.call "Look", :none, "material"
        add.call "Look", :words, "clip", words: "capsule circle", optional: true
        add.call "Look", :mask, "mask"
        add.call "Look", :container_shape, "container-shape"
        add.call "Look", :number, "saturation contrast brightness"
        add.call "Look", :number, "grayscale", optional: true
        add.call "Look", :number, "hue"
        add.call "Look", :none, "invert"
        add.call "Look", :words, "blend", words: "multiply screen overlay", usual: "normal"
        add.call "Look", :colors, "gradient"
        add.call "Look", :number, "rotate rotate-3d zoom"
        add.call "Look", :transform, "transform"
        add.call "Look", :projection, "projection"
        add.call "Look", :words, "rendering", words: "hierarchical palette multicolor", usual: "monochrome"

        add.call "Behaviour", :action, "tap long-press on-appear on-disappear on-rename"
        add.call "Behaviour", :task, "on-task"
        add.call "Behaviour", :on_change, "on-change"
        add.call "Behaviour", :scroll_visibility, "on-scroll-visibility", says: "from iOS 18 (macOS 15)"
        add.call "Behaviour", :scroll_visibility, "on-scroll-target-visibility", says: "reports visible target ids (`ids` JSON array, `count`), from iOS 18 (macOS 15)"
        add.call "Behaviour", :scroll_phase, "on-scroll-phase", says: "from iOS 18 (macOS 15)"
        add.call "Behaviour", :action, "on-scroll-geometry", says: "reports quantized scroll geometry (`x`, `y`, `width`, `height`, `content_width`, `content_height`), from iOS 18 (macOS 15)"
        add.call "Behaviour", :action, "on-geometry", says: "reports quantized view size (`width`, `height`, and previous `old_width`, `old_height` on resize)"
        add.call "Behaviour", :interactive_resize, "on-interactive-resize", says: "runs when interactive resizing starts or stops (passes `resizing` = `true`/`false` for a single action), from iOS 26 (macOS 26)"
        add.call "Behaviour", :action, "on-pencil-double-tap", says: "runs when Apple Pencil is double-tapped (passes `x`, `y` when hovering), from iOS 17.5 (macOS 14.5)"
        add.call "Behaviour", :action, "on-pencil-squeeze", says: "runs when Apple Pencil is squeezed (`phase` = `active`, `ended`, or `failed`, plus `x`, `y` when hovering), from iOS 17.5 (macOS 14.5)"
        add.call "Behaviour", :hover, "on-hover"
        add.call "Behaviour", :action, "on-continuous-hover", says: "tracks pointer movement and exit over the view"
        add.call "Behaviour", :key_press, "on-key-press"
        add.call "Behaviour", :focus, "focused"
        add.call "Behaviour", :default_focus, "default-focus", optional: true
        add.call "Behaviour", :focus, "search-focused", says: "syncs search bar focus, from iOS 18 (macOS 15)"
        add.call "Behaviour", :search_scopes, "search-scopes", says: "shows scope buttons in the search bar"
        add.call "Behaviour", :search_selection, "search-selection", says: "syncs search bar text selection (`start..end`), from iOS 26 (macOS 26)"
        add.call "Behaviour", :local, "find-navigator", says: "presents the find navigator when true, from iOS 16 (macOS 26)"
        add.call "Behaviour", :words, "button", words: "prominent bordered plain glass glass-prominent", usual: "borderless", says: "`glass` and `glass-prominent` from iOS 26 (fall back to `bordered` and `prominent` before)"
        add.call "Behaviour", :words, "size", words: "mini small large extraLarge", usual: "regular"
        add.call "Behaviour", :flag, "disabled hidden"
        add.call "Behaviour", :words, "keyboard", words: "email number decimal phone url", usual: "default"
        add.call "Behaviour", :text, "help"
        add.call "Behaviour", :flag, "touches", says: "whether a finger reaches it"
        add.call "Behaviour", :gesture, "gesture"

        add.call "Motion", :curve, "animate", optional: true
        add.call "Motion", :effects, "enter leave", says: "as it is put in or taken out"
        add.call "Motion", :effects, "appear", says: "the first time it is on show"
        add.call "Motion", :stagger, "stagger"
        add.call "Motion", :words, "content", words: "fade number number-down interpolate", usual: "none", says: "how what it says changes"
        add.call "Motion", :none, "number"
        add.call "Motion", :matched, "matched"
        add.call "Motion", :words, "opens", words: "zoom", says: "on a row, from iOS 18"
        add.call "Motion", :effects, "scroll-effect"
        add.call "Motion", :number, "parallax", says: "points it lags as it scrolls by"
        add.call "Motion", :phases, "phases"
        add.call "Motion", :frames, "keyframes", says: "each time `trigger` changes"
        add.call "Motion", :frames, "keyframes-loop"
        add.call "Motion", :words, "symbol", words: "pulse variable bounce wiggle rotate breathe", says: "without end (`bounce`, `wiggle`, `rotate`, `breathe` from iOS 18)"
        add.call "Motion", :words, "symbol-change", words: "pulse variable bounce wiggle rotate breathe", says: "each time `trigger` changes (`wiggle`, `rotate`, `breathe` from iOS 18; `bounce` before)"
        add.call "Motion", :words, "haptic", words: "success warning error selection impact light heavy increase decrease alignment", says: "each time `trigger` changes"
        add.call "Motion", :text, "trigger", optional: true, says: "or `$` and a local's name"
        add.call "Motion", :shown, "shown"
        add.call "Motion", :when, "when"
        add.call "Motion", :text, "glass-id", says: "in a `glass_group`, from iOS 26"
        add.call "Motion", :glass_union, "glass-union", says: "joins glass views into one shape in a `glass_group`, from iOS 26"

        add.call "Lists", :words, "separator", words: "hidden", usual: "visible"
        add.call "Lists", :color, "row-background"
        add.call "Lists", :number, "insets"
        add.call "Lists", :words, "list", words: "plain sidebar grouped inset"
        add.call "Lists", :words, "indicators", words: "hidden", usual: "automatic"
        add.call "Lists", :none, "snap"
        add.call "Lists", :words, "labels", words: "hidden", usual: "visible"
        add.call "Lists", :text, "badge", optional: true

        add.call "Spoken", :text, "label hint value id", optional: true
        add.call "Spoken", :input_labels, "input-labels", says: "for Voice Control"
        add.call "Spoken", :custom_content, "custom-content", says: "extra detail VoiceOver reads on demand"
        add.call "Spoken", :action, "accessibility-scroll-action", says: "runs on assistive scroll gestures (passes `edge` = `top`, `bottom`, `leading`, or `trailing`)"
        add.call "Spoken", :accessibility_id, "accessibility-linked-group", says: "links related accessibility elements into one group"
        add.call "Spoken", :accessibility_id, "accessibility-rotor-entry", says: "marks a target for an accessibility rotor"
        add.call "Spoken", :accessibility_rotor, "accessibility-rotor", says: "adds a custom accessibility rotor targeting `accessibility-rotor-entry` views"
        add.call "Spoken", :focus, "accessibility-focused", says: "syncs assistive focus with local state"
        add.call "Spoken", :default_focus, "accessibility-default-focus", optional: true, says: "sets default assistive focus, from iOS 26 (macOS 26)"
        add.call "Spoken", :none, "heading decorative"

        add.call "Typing", :words, "content-type", words: "name username password new-password code email phone url organization address city postcode country"
        add.call "Typing", :flag, "autocorrect"
        add.call "Typing", :words, "submit", words: "done go send join route search next continue", usual: "return"
        add.call "Typing", :words, "dismiss-keyboard", words: "immediately never", usual: "interactively", optional: true
        add.call "Typing", :key, "shortcut"

        add.call "Other", :words, "anchor", words: "top bottom leading trailing", usual: "center"
        add.call "Other", :text, "copyable", says: "from iOS 27 (macOS 13)"
        add.call "Other", :cuttable, "cuttable", says: "from iOS 27 (macOS 13)"
        add.call "Other", :action, "paste-destination", says: "accepts pasted text (passes `text`, JSON `items`, and `count`), from iOS 27 (macOS 13)"
        add.call "Other", :text, "dialog-icon", optional: true, says: "on `alert` or `confirm`, an icon name or SF Symbol"
        add.call "Other", :dismissal_confirmation, "dismissal-confirmation", says: "confirms before dismissing when its local is `true`, from iOS 27 (macOS 15)"
        add.call "Other", :words, "file-dialog-directory", words: "documents caches temporary", says: "default directory for file dialogs"
        add.call "Other", :file_dialog_url_enabled, "file-dialog-url-enabled", says: "filters selectable URLs in file dialogs"
        add.call "Other", :file_importer, "file-importer", says: "presents a file importer when its local is `true` (passes `status`, `count`, `files` JSON, and first file metadata/text)"
        add.call "Other", :file_exporter, "file-exporter", says: "exports a UTF-8 local string via a file exporter when its local is `true` (passes `status`, `filename` or `error`)"
        add.call "Other", :file_mover, "file-mover", says: "moves a sandbox-confined file when its local is `true` (passes `status`, `filename` or `error`)"
        add.call "Other", :text, "draggable"
        add.call "Other", :on_drag, "on-drag", says: "starts a drag carrying plain text"
        add.call "Other", :on_drop, "on-drop", says: "accepts dropped plain text via `NSItemProvider` (passes `text`, JSON `items`, and `count`, pairs with `on-drag`)"
        add.call "Other", :action, "drop-destination", says: "accepts dropped text (pairs with `draggable`)"
        add.call "Other", :web_url, "navigation-document", says: "on `navigation`, the document URL for sharing and drag-and-drop"
        add.call "Other", :user_activity, "user-activity", says: "advertises an `NSUserActivity` for Handoff while on show"
        add.call "Other", :continue_user_activity, "on-continue-user-activity", says: "handles an incoming Handoff or Spotlight `NSUserActivity`"
        add.call "Other", :external_events, "external-events", says: "routes incoming URLs or Handoff activities to this view's scene"
        add.call "Other", :text, "subtitle", says: "on `navigation`, from iOS 26 (macOS 11)"
        add.call "Other", :words, "scheme", words: "dark", usual: "light"
        add.call "Other", :none, "safe redacted private"
        add.call "Other", :detents, "detents", says: "on a sheet"

        GENERATED.each do |name, params|
          values = params.map { |kind, words, optional| Style.new(name: name, kind: kind, words: words.split, optional: optional).freeze }
          found[name] =
            case values.size
            when 0 then Style.new(name: name, group: "SwiftUI", kind: :none, words: [], optional: true).freeze
            when 1 then Style.new(**values.first.to_h, group: "SwiftUI").freeze
            else Style.new(name: name, group: "SwiftUI", kind: :given, words: [], optional: values.all?(&:optional), values: values).freeze
            end
        end
        found.freeze
      end
    end
  end
end
