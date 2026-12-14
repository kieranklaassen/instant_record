module InstantRecord
  module Native
    module Vocabulary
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
