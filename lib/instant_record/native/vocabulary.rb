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
    end
  end
end

require_relative "vocabulary/styles"
require_relative "vocabulary/validators"
require_relative "vocabulary/visual_validators"
require_relative "vocabulary/interaction_validators"
require_relative "vocabulary/file_dialog_validators"
require_relative "vocabulary/watcher"
