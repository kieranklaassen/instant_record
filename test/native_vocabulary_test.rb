require "test_helper"
require "instant_record/native/vocabulary"
require "instant_record/native/sdk_audit"
require "open3"
require "rbconfig"

class NativeVocabularyTest < ActiveSupport::TestCase
  Vocabulary = InstantRecord::Native::Vocabulary
  ROOT = File.expand_path("..", __dir__)
  SWIFT = "native/ios/InstantRecordNative/Sources/InstantRecordNative"

  # Other tests draw screens, and this process keeps the watch.
  teardown { Vocabulary.unwatch }

  GOOD = {
    flag: ["", "true", "false"], number: %w[12 -3 0.5 .5 1.0e-05], whole: %w[0 3], text: ["two words"], action: ["archive"], color: ["tint", "#A1b2C3"], colors: ["red #000000"],
    corners: ["12", "-3", "0", "16 16 0 0", "0 8 12.5 4"], mask: ["capsule", "circle", "rounded", "rounded 12", "rounded 0", "rounded 8.5"],
    container_shape: ["capsule", "circle", "rectangle", "rounded", "rounded 12", "rounded 0", "rounded 8.5"],
    border: ["tint", "#A1b2C3", "red 2", "tint 0", "rectangle", "rectangle red", "rectangle #112233 1.5"],
    line_height: ["normal", "tight", "loose", "variable", "multiple 1.4", "exact 24", "leading 4", "leading 0"],
    detents: ["medium", "large", "medium large", "0.4", "1", "240", "0.5 medium 300 large"],
    input_labels: ["Save", "Save, Keep", "Save Changes, Store Draft"],
    custom_content: ["Author: Ada", "Updated: 12:30 PM", "Status:Open"],
    user_activity: ["com.example.view", "com.example.app.view-letter Night shift", "io.instantrecord.note_1 Draft #4"],
    continue_user_activity: ["com.example.view open_handoff", "com.example.app.view-letter local:toggle opened"],
    external_events: ["inbox", "inbox, draft", "inbox; *", "inbox, draft; *, archive"],
    transform: ["1 0 0 1 0 0", "1 0.2 0 1 12 -6.5", "-1 0 0 1 .5 1e2"],
    projection: ["1 0 0 1 0 0", "1 0.2 0 1 12 -6.5", "1 0 0 0.002 0 1 0 0 0 0 1 0 10 20 0 1"],
    alignment_guide: ["leading 8", "center -4", "trailing 0", "top 12.5", "center-y -2.5", "bottom 6", "first-text-baseline 2", "last-text-baseline -1"],
    accessibility_id: ["card-group", "item 1"],
    accessibility_rotor: ["Headings; intro, body", "Unread; a1: First, b2: Second"],
    interactive_resize: ["resize_changed", "resize_started; resize_ended", "$resizing"],
    on_drag: ["Letter #1", "  padded  "],
    on_drop: ["dropped", "$targeted; dropped", "$drop_over ; local:set dropped yes"],
    dismissal_confirmation: ["Discard changes?; $dirty; Discard; discard_draft", "Leave? ; $unsaved ; Leave ; local:set unsaved false"],
    file_importer: ["$importing; plain-text; imported", "$importing; plain-text, json; multiple; imported_files"],
    file_exporter: ["$exporting; $body; plain-text; exported", "$exporting; $csv; csv; report.csv; exported"],
    file_mover: ["$moving; documents/report.txt; moved", "$moving; $source_path; moved"],
    file_dialog_url_enabled: ["directories", "ext: json, csv; directories", "ext: md; prefix: note-; contains: draft"],
    cuttable: ["Snippet", "Two words", "Snippet; remove_item", "Snippet ; local:set cut true"],
    search_scopes: ["scope; All, Unread", "scope; all=All, unread=Unread", "scope ; all = All Mail , eq = a=b"],
    search_selection: ["search_sel", "range-1"],
    web_url: ["https://example.com", "http://example.com/notes/1?a=1"],
    curve: ["spring", "spring 0.4 0.2 delay 0.1", "ease-in 1", "default", "delay 1"], effects: ["fade", "fade bottom", "none"], stagger: ["3", "3 0.08"], matched: ["hero", "hero follow"],
    phases: ["scale 1; scale 1.1 opacity 0.8"], frames: ["0.1 scale 1.3; 0.2 scale 1"], shown: ["open", "tab 2", "tab !2"],
    when: ["liked true zoom 1.3", "liked true zoom 1.3 else 0.9", "tab 1 color tint else muted"], gesture: ['{"kind":"drag"}', '{"kind":"swipe","props":{"edge":"top"}}'], key: %w[s return],
    hover: ["preview", "hover_in; hover_out", "local:set hovered true; local:set hovered false", "$hovered"],
    key_press: ["return send", "escape cancel", "space local:toggle playing", "up move_up", "j next_item", "/ focus_search"],
    task: ["load", "local:set loaded true", "v1; refresh", "item-2; local:toggle ready"],
    on_change: ["filter filter_changed", "filter local:set dirty true", "page; page_changed", "page; local:toggle dirty"],
    scroll_visibility: ["mark_seen", "local:set seen true", "0 mark_seen", "0.5 mark_seen", "1 local:set seen true"],
    scroll_phase: ["scroll_phase_changed", "local:set scrolling true", "$scroll_phase"],
    local: ["finding", "show_find"],
    coordinate_space: ["letters-scroll", "main scroll"],
    glass_union: ["toolbar-glass", "pill group"],
    focus: ["email_focus", "active=email", "active=first name", "active = email"],
    default_focus: ["", "true", "false", "email_focus", "active=email", "active=first name"],
    none: [""]
  }.freeze
  BAD = {
    flag: ["yes"], number: ["", "12pt", "1_000", "nan", "."], whole: ["-1", "1.5"], text: [""], action: [""], color: ["", "reddish", "#12345"], colors: ["", "red reddish"],
    corners: ["", "12pt", "12 12", "12 12 12", "12 12 12 12 12", "-1 0 0 0", "12 nan 0 0"],
    mask: ["", "star", "rectangle", "capsule 12", "circle 12", "rounded -4", "rounded big", "rounded 12 16"],
    container_shape: ["", "star", "capsule 12", "circle 12", "rectangle 12", "rounded -4", "rounded big", "rounded 12 16"],
    border: ["", "reddish", "#12345", "red -1", "red nan", "red 1 2", "rectangle reddish", "rectangle 2", "rectangle red -2", "rectangle red 2 extra"],
    line_height: ["", "wide", "normal 2", "multiple 0", "multiple -1", "exact 0", "leading -2", "multiple nan", "exact 12 14"],
    detents: ["", "0", "-0.5", "small", "medium small", "nan"],
    input_labels: ["", "   ", ",", ", ,", "Save, ", ", Save", "Save,,Keep"],
    custom_content: ["", "   ", "Author", ":", ": Value", "   : Value", "Author:", "Author:   "],
    user_activity: ["", "   ", "view", ".com.example", "com..example", "com.example.", "com.example/bad", " com.example.view", "com.example.view ", "com.-bad.view"],
    continue_user_activity: ["", "   ", "com.example.view", "com.example.view   ", "view open", "com..example open", " com.example.view open", "com.example.view open "],
    external_events: ["", "   ", ",", ", ,", "inbox, ", ", inbox", "inbox,,draft", ";", "; inbox", "inbox;", "inbox;   ", "inbox; *, ", "inbox; , *", "a; b; c", " inbox", "inbox "],
    transform: ["", "1 0 0 1", "1 0 0 1 0 0 0", "1 0 0 1 nan 0", "1 0 0 1 inf 0", "1 0 0 1 1e309 0", "1 0 0 1 a b"],
    projection: ["", "1 0 0 1", "1 0 0 1 0 0 0", "1 0 0 1 1E2 0", "1 0 0 1 +4 0", "1 0 0 1 nan 0", "1 0 0 1 1e309 0", " 1 0 0 1 0 0", "1 0 0 1 0\n0"],
    alignment_guide: ["", "   ", "leading", "leading  8", "leading\t8", " leading 8", "leading 8 ", "unknown 8", "leading nan", "leading +8", "leading 1E2", "leading 1e309"],
    accessibility_id: ["", "   ", " id", "id ", "\u00A0id", "a\nb", "a\u2028b"],
    accessibility_rotor: ["", "   ", "Headings", "Headings;", "; intro", "Headings; intro, ", "Headings; : Intro", "Headings; intro:", "Headings; intro, intro", "Headings;\nintro"],
    interactive_resize: ["", "   ", " act", "act ", "a\nb", "$", "$a b", "$a;b", ";", "; end", "start;", "a; b; c"],
    on_drag: ["", " ", "   ", "\t", "\u00A0", "\n", "a\nb"],
    on_drop: ["", "   ", " dropped", "dropped ", "drop\nped", "$", "$targeted", "$targeted;", "$; dropped", "$a b; dropped", "$a; b; c", "; dropped", "a; b"],
    dismissal_confirmation: ["", "   ", " Discard?; $dirty; Discard; act", "Discard?; $dirty; Discard; act ", "Discard?\n; $dirty; Discard; act", "Discard?; $dirty; Discard", "Discard?; dirty; Discard; act", "Discard?; $; Discard; act", "Discard?; $a b; Discard; act", "Discard?; $dirty; ; act", "Discard?; $dirty; Discard;"],
    file_importer: ["", "   ", "open; plain-text; act", "$open; unknown; act", "$open; json, json; act", "$open; json; multi; act", "$open; json;"],
    file_exporter: ["", "   ", "open; $body; plain-text; act", "$open; body; plain-text; act", "$open; $body; pdf; act", "$open; $body; plain-text; ../secret.txt; act", "$open; $body; plain-text;"],
    file_mover: ["", "   ", "open; documents/a.txt; act", "$open; documents; act", "$open; /etc/passwd; act", "$open; documents/../secret.txt; act", "$open; documents/a.txt;"],
    file_dialog_url_enabled: ["", "   ", "ext:", "ext: .txt", "ext: txt, TXT", "directories; directories", "unknown: foo", "prefix: a/b"],
    cuttable: ["", "   ", " Snippet", "Snippet ", "\u00A0Snippet", "Snippet\n", ";", "; remove", "Snippet;", "Snippet;   ", "a; b; c"],
    search_scopes: ["", "   ", "scope", "scope;", "; All", "two words; All", " scope; All", "scope; All ", "scope; All, ", "scope; =All", "scope; all=", "scope; all=All, all=Everything", "scope; All\n, Unread"],
    search_selection: ["", "   ", " sel", "sel ", "two words", "$sel", "a\nb", "a\u00A0b"],
    web_url: ["", "   ", "/relative", "https://", "http:", "file:///etc/passwd", "javascript:alert(1)", "ftp://example.com/a", " https://example.com ", "not a url"],
    curve: ["wobble", "spring fast", "spring 1 2 3", "spring delay", "spring delay -1"], effects: ["spin", "fade none"], stagger: ["x", "-1", "1 2 3"], matched: ["", "hero leads"],
    phases: ["scale 1", "scale; scale 1", "size 1; size 2"], frames: ["scale 1", "0.1", "-1 scale 2"], shown: [""],
    when: ["", "liked true", "liked true zoom big", "liked true zoom 1 else big", "tab 1 color tint", "liked true font", "liked true shadow 3", "liked true gesture {}"], gesture: ["{}", "not json", "[1]", '{"kind":"swipe","props":{"edge":"left"}}', '{"kind":"drag","props":{"axis":"x"}}'], key: ["", "abc"],
    hover: ["", "   ", "$", "$a b", "$a;b", "; leave", "enter;", "enter;   ", "a; b; c", " preview", "preview "],
    key_press: ["", "   ", "return", "return   ", "enter send", "ab send", " return send", "return send ", "\x01 send"],
    task: ["", "   ", "; load", "v1;", "v1;   ", "a; b; c", " load", "load "],
    on_change: ["", "   ", "filter", "filter   ", "; act", "filter;", "filter;   ", "two words; act", "a; b; c", " filter act", "filter act "],
    scroll_visibility: ["", "   ", "0.5", "0.5   ", "-0.1 mark_seen", "1.5 mark_seen", "nan mark_seen", "inf mark_seen", "1e309 mark_seen", "+0.5 mark_seen", "0.5pt mark_seen", " mark_seen", "mark_seen "],
    scroll_phase: ["", "   ", "$", "$two words", "$a;b", " scroll_phase", "scroll_phase "],
    local: ["", "   ", "two words", " finding", "finding "],
    coordinate_space: ["", "   ", " letters-scroll", "letters-scroll "],
    glass_union: ["", "   ", "   \t\n ", " toolbar-glass", "toolbar-glass ", " toolbar ", "\ttoolbar-glass", "toolbar-glass\t", "\n", "toolbar-glass\n", "\ntoolbar-glass", "toolbar\nglass", "toolbar\rglass", "toolbar\r\nglass"],
    focus: ["", "   ", "two words", "=email", "active=", "active=   ", "two words=email", " email", "email "],
    default_focus: ["   ", "two words", "=email", "active=", "active=   ", "two words=email", " true", "true "],
    none: ["x"]
  }.freeze

  # The good and bad values of one style.
  def values_for(style)
    case style.kind
    when :words then [style.words + [style.usual].compact, ["?", ""]]
    when :given then [[style.values.map { |one| values_for(one).first.find { |value| !value.empty? } }.join(" ")], style.values.first.kind == :text ? [""] : ["?", ""]]
    else [GOOD, BAD].map { |by| by.fetch(style.kind) }
    end
  end

  test "every kind of value has a good one and a bad one, and every style a kind" do
    assert_equal Vocabulary::KINDS.keys.sort, (GOOD.keys + %i[words given]).sort
    Vocabulary.all.each do |style|
      good, bad = values_for(style)
      bad -= [""] if style.optional
      good.each { |value| assert_nil Vocabulary.problem(style.name, value), "#{style.name} #{value}" }
      bad.each { |value| assert Vocabulary.problem(style.name, value), "#{style.name} #{value.inspect}" }
      assert_nil Vocabulary.problem(style.name) if style.optional
      assert_includes Vocabulary::GROUPS, style.group
    end
  end

  test "a mistake is said in a sentence" do
    assert_equal 'styled("opacty") is no style this version knows. Did you mean "opacity"?', Vocabulary.problem("opacty")
    assert_equal 'styled("opacity") was given "half". It takes a number.', Vocabulary.problem("opacity", "half")
    assert_equal 'styled("opacity") was given nothing. It takes a number.', Vocabulary.problem("opacity")
    assert_equal 'styled("when") was given "tab 1 color tint": color needs an else.', Vocabulary.problem("when", "tab 1 color tint")
  end

  test "detents, uneven corners, monospaced-text and mask are checked by the vocabulary" do
    assert_nil Vocabulary.problem("detents", "medium large")
    assert_nil Vocabulary.problem("detents", "0.4 300")
    assert Vocabulary.problem("detents", "")
    assert Vocabulary.problem("detents", "medium 0")

    assert_nil Vocabulary.problem("corner", "")
    assert_nil Vocabulary.problem("corner", "12")
    assert_nil Vocabulary.problem("corner", "16 16 0 0")
    assert Vocabulary.problem("corner", "16 -1 0 0")
    assert Vocabulary.problem("corner", "16 16")

    assert_nil Vocabulary.problem("monospaced", "")
    assert Vocabulary.problem("monospaced", "true")
    assert_nil Vocabulary.problem("monospaced-text", "")
    assert_nil Vocabulary.problem("monospaced-text", "true")
    assert_nil Vocabulary.problem("monospaced-text", "false")
    assert Vocabulary.problem("monospaced-text", "yes")

    assert_nil Vocabulary.problem("mask", "capsule")
    assert_nil Vocabulary.problem("mask", "circle")
    assert_nil Vocabulary.problem("mask", "rounded")
    assert_nil Vocabulary.problem("mask", "rounded 16")
    assert Vocabulary.problem("mask", "")
    assert Vocabulary.problem("mask", "rounded -1")
    assert Vocabulary.problem("mask", "star")
  end

  test "copyable, container-shape, border width/rectangle and line-height are checked by the vocabulary" do
    assert_nil Vocabulary.problem("copyable", "Order #42")
    assert Vocabulary.problem("copyable", "")

    assert_nil Vocabulary.problem("container-shape", "capsule")
    assert_nil Vocabulary.problem("container-shape", "circle")
    assert_nil Vocabulary.problem("container-shape", "rectangle")
    assert_nil Vocabulary.problem("container-shape", "rounded")
    assert_nil Vocabulary.problem("container-shape", "rounded 16")
    assert Vocabulary.problem("container-shape", "")
    assert Vocabulary.problem("container-shape", "rounded -1")
    assert Vocabulary.problem("container-shape", "rectangle 8")

    assert_nil Vocabulary.problem("border", "")
    assert_nil Vocabulary.problem("border", "red")
    assert_nil Vocabulary.problem("border", "red 2")
    assert_nil Vocabulary.problem("border", "rectangle")
    assert_nil Vocabulary.problem("border", "rectangle red")
    assert_nil Vocabulary.problem("border", "rectangle #112233 1.5")
    assert_nil Vocabulary.problem("when", "active true border red 2 else rectangle muted 1")
    assert Vocabulary.problem("border", "red -1")
    assert Vocabulary.problem("border", "rectangle 2")
    assert Vocabulary.problem("border", "rectangle red 2 extra")

    assert_nil Vocabulary.problem("line-height", "normal")
    assert_nil Vocabulary.problem("line-height", "tight")
    assert_nil Vocabulary.problem("line-height", "loose")
    assert_nil Vocabulary.problem("line-height", "variable")
    assert_nil Vocabulary.problem("line-height", "multiple 1.4")
    assert_nil Vocabulary.problem("line-height", "exact 24")
    assert_nil Vocabulary.problem("line-height", "leading 4")
    assert_nil Vocabulary.problem("line-height", "leading 0")
    assert Vocabulary.problem("line-height", "")
    assert Vocabulary.problem("line-height", "multiple 0")
    assert Vocabulary.problem("line-height", "exact -4")
    assert Vocabulary.problem("line-height", "leading -1")
  end

  test "dialog-icon accepts a symbol or nothing and OS availability is documented in the styles table" do
    assert_nil Vocabulary.problem("dialog-icon", "trash")
    assert_nil Vocabulary.problem("dialog-icon", "archive")
    assert_nil Vocabulary.problem("dialog-icon", "")
    assert_nil Vocabulary.problem("dialog-icon")

    table = Vocabulary.table
    assert_includes table, "| `copyable` | from iOS 27 (macOS 13): words |"
    assert_includes table, "| `line-height` | from iOS 26 (macOS 26):"
    assert_includes table, "| `subtitle` | on `navigation`, from iOS 26 (macOS 11): words |"
    assert_includes table, "| `glass` | from iOS 26 (macOS 26; ultra-thin material capsule before): no value |"
    assert_includes table, "| `button` | `glass` and `glass-prominent` from iOS 26"
    assert_includes table, "| `symbol` | without end (`bounce`, `wiggle`, `rotate`, `breathe` from iOS 18):"
    assert_includes table, "| `symbol-change` | each time `trigger` changes (`wiggle`, `rotate`, `breathe` from iOS 18; `bounce` before):"
    assert_includes table, "| `dialog-icon` | on `alert` or `confirm`, an icon name or SF Symbol: words, or nothing |"
  end

  test "lifecycle actions, input-labels and navigation-document are checked by the vocabulary" do
    %w[on-appear on-disappear on-rename].each do |style|
      assert_nil Vocabulary.problem(style, "refresh")
      assert_nil Vocabulary.problem(style, "local:toggle renaming")
      assert Vocabulary.problem(style, "")
      assert Vocabulary.problem(style, "   ")
    end

    assert_nil Vocabulary.problem("input-labels", "Save")
    assert_nil Vocabulary.problem("input-labels", "Save, Keep, Store Draft")
    assert Vocabulary.problem("input-labels", "")
    assert Vocabulary.problem("input-labels", " , ")
    assert Vocabulary.problem("input-labels", "Save, ")

    assert_nil Vocabulary.problem("navigation-document", "https://example.com/notes/1")
    assert_nil Vocabulary.problem("navigation-document", "http://example.com")
    assert Vocabulary.problem("navigation-document", "")
    assert Vocabulary.problem("navigation-document", "/notes/1")
    assert Vocabulary.problem("navigation-document", "https://")
    assert Vocabulary.problem("navigation-document", "file:///etc/passwd")
    assert Vocabulary.problem("navigation-document", "javascript:alert(1)")

    table = Vocabulary.table
    assert_includes table, "| `on-appear` | an action's name |"
    assert_includes table, "| `on-disappear` | an action's name |"
    assert_includes table, "| `on-rename` | an action's name |"
    assert_includes table, "| `input-labels` | for Voice Control: one or more labels with commas between |"
    assert_includes table, "| `navigation-document` | on `navigation`, the document URL for sharing and drag-and-drop: an `http` or `https` URL |"
  end

  test "custom-content, user-activity and transform are checked by the vocabulary" do
    assert_nil Vocabulary.problem("custom-content", "Author: Ada")
    assert_nil Vocabulary.problem("custom-content", "Updated: 12:30 PM")
    assert Vocabulary.problem("custom-content", "")
    assert Vocabulary.problem("custom-content", "NoColon")
    assert Vocabulary.problem("custom-content", ": MissingLabel")
    assert Vocabulary.problem("custom-content", "MissingValue:   ")

    assert_nil Vocabulary.problem("user-activity", "com.example.view")
    assert_nil Vocabulary.problem("user-activity", "com.example.app.view-letter Night shift")
    assert Vocabulary.problem("user-activity", "")
    assert Vocabulary.problem("user-activity", "singleword")
    assert Vocabulary.problem("user-activity", "com..example")
    assert Vocabulary.problem("user-activity", "com.example.view ")

    assert_nil Vocabulary.problem("transform", "1 0 0 1 0 0")
    assert_nil Vocabulary.problem("transform", "1 0.25 0 1 -8 12.5")
    assert_nil Vocabulary.problem("transform", "1 0 0 1 1.7976931348623157e308 0e9999")
    assert Vocabulary.problem("transform", "")
    assert Vocabulary.problem("transform", "1 0 0 1")
    assert Vocabulary.problem("transform", "1 0 0 1 nan 0")
    assert Vocabulary.problem("transform", "1 0 0 1 1e309 0")
    assert Vocabulary.problem("transform", "1 0 0 1 -1e309 0")
    assert Vocabulary.problem("transform", "1 0 0 1 1.7976931348623159e308 0")

    table = Vocabulary.table
    assert_includes table, "| `custom-content` | extra detail VoiceOver reads on demand: a label and value with `:` between (such as `Author: Ada`) |"
    assert_includes table, "| `user-activity` | advertises an `NSUserActivity` for Handoff while on show: a reverse-DNS activity type (such as `com.example.view`), with an optional title after a space |"
    assert_includes table, "| `transform` | six numbers (`a b c d tx ty`) for an affine transform |"
  end

  test "on-hover, on-key-press and on-continue-user-activity are checked by the vocabulary" do
    assert_nil Vocabulary.problem("on-hover", "preview")
    assert_nil Vocabulary.problem("on-hover", "hover_in; hover_out")
    assert_nil Vocabulary.problem("on-hover", "$hovered")
    assert Vocabulary.problem("on-hover", "")
    assert Vocabulary.problem("on-hover", "$")
    assert Vocabulary.problem("on-hover", "$two words")
    assert Vocabulary.problem("on-hover", "enter;")
    assert Vocabulary.problem("on-hover", "; leave")
    assert Vocabulary.problem("on-hover", "a; b; c")

    assert_nil Vocabulary.problem("on-key-press", "return send")
    assert_nil Vocabulary.problem("on-key-press", "escape cancel")
    assert_nil Vocabulary.problem("on-key-press", "space local:toggle playing")
    assert_nil Vocabulary.problem("on-key-press", "down select_next")
    assert_nil Vocabulary.problem("on-key-press", "j next_item")
    assert Vocabulary.problem("on-key-press", "")
    assert Vocabulary.problem("on-key-press", "return")
    assert Vocabulary.problem("on-key-press", "unknown send")
    assert Vocabulary.problem("on-key-press", "ab send")

    assert_nil Vocabulary.problem("on-continue-user-activity", "com.example.view open_handoff")
    assert_nil Vocabulary.problem("on-continue-user-activity", "com.example.app.view-letter local:toggle opened")
    assert Vocabulary.problem("on-continue-user-activity", "")
    assert Vocabulary.problem("on-continue-user-activity", "com.example.view")
    assert Vocabulary.problem("on-continue-user-activity", "com.example.view   ")
    assert Vocabulary.problem("on-continue-user-activity", "singleword open")
    assert Vocabulary.problem("on-continue-user-activity", "com..example open")

    table = Vocabulary.table
    assert_includes table, "| `on-hover` | an action's name, two with `;` between for enter and leave, or `$` and a local's name |"
    assert_includes table, "| `on-key-press` | a key (one character or `return`, `escape`, `space`, `tab`, `delete`, `delete-forward`, `up`, `down`, `left`, `right`, `home`, `end`, `page-up`, `page-down`) and an action's name |"
    assert_includes table, "| `on-continue-user-activity` | handles an incoming Handoff or Spotlight `NSUserActivity`: a reverse-DNS activity type (such as `com.example.view`) and an action's name |"
  end

  test "on-task is checked by the vocabulary" do
    assert_nil Vocabulary.problem("on-task", "load")
    assert_nil Vocabulary.problem("on-task", "local:set loaded true")
    assert_nil Vocabulary.problem("on-task", "v1; refresh")
    assert_nil Vocabulary.problem("on-task", "page-2; local:toggle ready")
    assert Vocabulary.problem("on-task", "")
    assert Vocabulary.problem("on-task", "   ")
    assert Vocabulary.problem("on-task", "; load")
    assert Vocabulary.problem("on-task", "v1;")
    assert Vocabulary.problem("on-task", "v1;   ")
    assert Vocabulary.problem("on-task", "a; b; c")
    assert Vocabulary.problem("on-task", " load")
    assert Vocabulary.problem("on-task", "load ")

    assert_includes Vocabulary.table, "| `on-task` | an action's name, or an id and an action with `;` between |"
  end

  test "on-change, focused, default-focus, drop-destination and on-continuous-hover are checked by the vocabulary" do
    assert_nil Vocabulary.problem("on-change", "query search_changed")
    assert_nil Vocabulary.problem("on-change", "query local:set dirty true")
    assert_nil Vocabulary.problem("on-change", "page; page_changed")
    assert_nil Vocabulary.problem("on-change", "page; local:toggle dirty")
    assert Vocabulary.problem("on-change", "")
    assert Vocabulary.problem("on-change", "query")
    assert Vocabulary.problem("on-change", "; act")
    assert Vocabulary.problem("on-change", "query;")
    assert Vocabulary.problem("on-change", "two words; act")
    assert Vocabulary.problem("on-change", "a; b; c")

    assert_nil Vocabulary.problem("focused", "email_focus")
    assert_nil Vocabulary.problem("focused", "active=email")
    assert_nil Vocabulary.problem("focused", "active=first name")
    assert Vocabulary.problem("focused", "")
    assert Vocabulary.problem("focused", "two words")
    assert Vocabulary.problem("focused", "=email")
    assert Vocabulary.problem("focused", "active=")
    assert Vocabulary.problem("focused", "two words=email")

    assert_nil Vocabulary.problem("default-focus")
    assert_nil Vocabulary.problem("default-focus", "")
    assert_nil Vocabulary.problem("default-focus", "true")
    assert_nil Vocabulary.problem("default-focus", "false")
    assert_nil Vocabulary.problem("default-focus", "email_focus")
    assert_nil Vocabulary.problem("default-focus", "active=email")
    assert Vocabulary.problem("default-focus", "   ")
    assert Vocabulary.problem("default-focus", "two words")
    assert Vocabulary.problem("default-focus", "active=")

    %w[drop-destination on-continuous-hover].each do |style|
      assert_nil Vocabulary.problem(style, "handled")
      assert_nil Vocabulary.problem(style, "local:set active true")
      assert Vocabulary.problem(style, "")
      assert Vocabulary.problem(style, "   ")
    end

    table = Vocabulary.table
    assert_includes table, "| `on-change` | a local's name and an action's name, with a space or `;` between |"
    assert_includes table, "| `focused` | a local's name, or a local's name and value with `=` between |"
    assert_includes table, "| `default-focus` | `true`, `false`, a local's name, or a local's name and value with `=` between, or nothing |"
    assert_includes table, "| `drop-destination` | accepts dropped text (pairs with `draggable`): an action's name |"
    assert_includes table, "| `on-continuous-hover` | tracks pointer movement and exit over the view: an action's name |"
  end

  test "on-scroll-visibility, on-scroll-phase, on-geometry, find-navigator, search-focused and coordinate-space are checked by the vocabulary" do
    assert_nil Vocabulary.problem("on-scroll-visibility", "mark_seen")
    assert_nil Vocabulary.problem("on-scroll-visibility", "local:set seen true")
    assert_nil Vocabulary.problem("on-scroll-visibility", "+")
    assert_nil Vocabulary.problem("on-scroll-visibility", "-")
    assert_nil Vocabulary.problem("on-scroll-visibility", "+mark_seen")
    assert_nil Vocabulary.problem("on-scroll-visibility", "-mark_seen")
    assert_nil Vocabulary.problem("on-scroll-visibility", "+ mark_seen")
    assert_nil Vocabulary.problem("on-scroll-visibility", "- mark_seen")
    assert_nil Vocabulary.problem("on-scroll-visibility", "infinity_scroll")
    assert_nil Vocabulary.problem("on-scroll-visibility", "nanometer")
    assert_nil Vocabulary.problem("on-scroll-visibility", "0 mark_seen")
    assert_nil Vocabulary.problem("on-scroll-visibility", "-0 mark_seen")
    assert_nil Vocabulary.problem("on-scroll-visibility", ".5 mark_seen")
    assert_nil Vocabulary.problem("on-scroll-visibility", "0.5 mark_seen")
    assert_nil Vocabulary.problem("on-scroll-visibility", "5e-1 mark_seen")
    assert_nil Vocabulary.problem("on-scroll-visibility", "1 mark_seen")
    assert_nil Vocabulary.problem("on-scroll-visibility", "1. mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "")
    assert Vocabulary.problem("on-scroll-visibility", "   ")
    assert Vocabulary.problem("on-scroll-visibility", "0.5")
    assert Vocabulary.problem("on-scroll-visibility", "+0.5 mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "0.5pt mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "0x0.8p0 mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "-0.1 mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "1.5 mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "nan")
    assert Vocabulary.problem("on-scroll-visibility", "nan mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "NaN mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "-nan mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "snan")
    assert Vocabulary.problem("on-scroll-visibility", "snan mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "sNaN mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "+snan mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "-sNaN mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "nan(123)")
    assert Vocabulary.problem("on-scroll-visibility", "nan(123) mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "-nan(123) mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "nan() mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "snan(123) mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "sNaN(abc) mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "inf")
    assert Vocabulary.problem("on-scroll-visibility", "inf mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "-inf mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "+inf mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "infinity mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "-infinity mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "+Infinity mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "1e309 mark_seen")
    assert Vocabulary.problem("on-scroll-visibility", "1E-1 mark_seen")

    assert_nil Vocabulary.problem("on-scroll-phase", "scroll_phase_changed")
    assert_nil Vocabulary.problem("on-scroll-phase", "local:set scrolling true")
    assert_nil Vocabulary.problem("on-scroll-phase", "$scroll_phase")
    assert Vocabulary.problem("on-scroll-phase", "")
    assert Vocabulary.problem("on-scroll-phase", "$")
    assert Vocabulary.problem("on-scroll-phase", "$two words")
    assert Vocabulary.problem("on-scroll-phase", "$a;b")

    assert_nil Vocabulary.problem("on-geometry", "measured")
    assert_nil Vocabulary.problem("on-geometry", "local:set measured true")
    assert Vocabulary.problem("on-geometry", "")
    assert Vocabulary.problem("on-geometry", "   ")

    assert_nil Vocabulary.problem("find-navigator", "finding")
    assert Vocabulary.problem("find-navigator", "")
    assert Vocabulary.problem("find-navigator", "two words")
    assert Vocabulary.problem("find-navigator", " finding")

    assert_nil Vocabulary.problem("search-focused", "search_active")
    assert_nil Vocabulary.problem("search-focused", "active=search")
    assert Vocabulary.problem("search-focused", "")
    assert Vocabulary.problem("search-focused", "active=")
    assert Vocabulary.problem("search-focused", "two words")

    assert_nil Vocabulary.problem("coordinate-space", "letters-scroll")
    assert_nil Vocabulary.problem("coordinate-space", "main scroll")
    assert Vocabulary.problem("coordinate-space", "")
    assert Vocabulary.problem("coordinate-space", "   ")
    assert Vocabulary.problem("coordinate-space", " letters-scroll")

    table = Vocabulary.table
    assert_includes table, "| `on-scroll-visibility` | from iOS 18 (macOS 15): an action's name, or a visibility threshold from `0` to `1` and an action's name |"
    assert_includes table, "| `on-scroll-phase` | from iOS 18 (macOS 15): an action's name, or `$` and a local's name |"
    assert_includes table, "| `on-geometry` | reports quantized view size (`width`, `height`, and previous `old_width`, `old_height` on resize): an action's name |"
    assert_includes table, "| `find-navigator` | presents the find navigator when true, from iOS 16 (macOS 26): a local's name |"
    assert_includes table, "| `search-focused` | syncs search bar focus, from iOS 18 (macOS 15): a local's name, or a local's name and value with `=` between |"
    assert_includes table, "| `coordinate-space` | a coordinate space name |"
  end

  test "on-scroll-target-visibility, on-scroll-geometry, on-pencil-double-tap, on-pencil-squeeze, glass-union, external-events and accessibility-scroll-action are checked by the vocabulary" do
    assert_nil Vocabulary.problem("on-scroll-target-visibility", "targets_seen")
    assert_nil Vocabulary.problem("on-scroll-target-visibility", "0.5 targets_seen")
    assert_nil Vocabulary.problem("on-scroll-target-visibility", "1 local:set seen true")
    assert Vocabulary.problem("on-scroll-target-visibility", "")
    assert Vocabulary.problem("on-scroll-target-visibility", "0.5")
    assert Vocabulary.problem("on-scroll-target-visibility", "1.5 targets_seen")
    assert Vocabulary.problem("on-scroll-target-visibility", "nan targets_seen")

    %w[on-scroll-geometry on-pencil-double-tap on-pencil-squeeze accessibility-scroll-action].each do |style|
      assert_nil Vocabulary.problem(style, "handled")
      assert_nil Vocabulary.problem(style, "local:set active true")
      assert Vocabulary.problem(style, "")
      assert Vocabulary.problem(style, "   ")
    end

    assert_nil Vocabulary.problem("glass-union", "toolbar-glass")
    assert_nil Vocabulary.problem("glass-union", "pill group")
    [
      "",
      "   ",
      "   \t\n ",
      " toolbar-glass",
      "toolbar-glass ",
      " toolbar ",
      "\ttoolbar-glass",
      "toolbar-glass\t",
      "\n",
      "toolbar-glass\n",
      "\ntoolbar-glass",
      "toolbar\nglass",
      "toolbar\rglass",
      "toolbar\r\nglass"
    ].each do |invalid|
      assert Vocabulary.problem("glass-union", invalid), "expected glass-union to reject #{invalid.inspect}"
    end

    assert_nil Vocabulary.problem("external-events", "inbox")
    assert_nil Vocabulary.problem("external-events", "inbox, draft")
    assert_nil Vocabulary.problem("external-events", "inbox; *")
    assert_nil Vocabulary.problem("external-events", "inbox, draft; *, archive")
    assert Vocabulary.problem("external-events", "")
    assert Vocabulary.problem("external-events", "   ")
    assert Vocabulary.problem("external-events", "inbox, ")
    assert Vocabulary.problem("external-events", ", inbox")
    assert Vocabulary.problem("external-events", "inbox,,draft")
    assert Vocabulary.problem("external-events", "inbox;")
    assert Vocabulary.problem("external-events", "; *")
    assert Vocabulary.problem("external-events", "inbox; *, ")
    assert Vocabulary.problem("external-events", "a; b; c")
    assert Vocabulary.problem("external-events", " inbox")
    assert Vocabulary.problem("external-events", "inbox ")

    table = Vocabulary.table
    assert_includes table, "| `on-scroll-target-visibility` | reports visible target ids (`ids` JSON array, `count`), from iOS 18 (macOS 15): an action's name, or a visibility threshold from `0` to `1` and an action's name |"
    assert_includes table, "| `on-scroll-geometry` | reports quantized scroll geometry (`x`, `y`, `width`, `height`, `content_width`, `content_height`), from iOS 18 (macOS 15): an action's name |"
    assert_includes table, "| `on-pencil-double-tap` | runs when Apple Pencil is double-tapped (passes `x`, `y` when hovering), from iOS 17.5 (macOS 14.5): an action's name |"
    assert_includes table, "| `on-pencil-squeeze` | runs when Apple Pencil is squeezed (`phase` = `active`, `ended`, or `failed`, plus `x`, `y` when hovering), from iOS 17.5 (macOS 14.5): an action's name |"
    assert_includes table, "| `glass-union` | joins glass views into one shape in a `glass_group`, from iOS 26: a union identifier |"
    assert_includes table, "| `external-events` | routes incoming URLs or Handoff activities to this view's scene: comma-separated event patterns for `preferring`, optionally followed by `;` and comma-separated patterns for `allowing` (defaults to `preferring`) |"
    assert_includes table, "| `accessibility-scroll-action` | runs on assistive scroll gestures (passes `edge` = `top`, `bottom`, `leading`, or `trailing`): an action's name |"
  end

  test "accessibility-focused, accessibility-default-focus, search-scopes, paste-destination, cuttable and projection are checked by the vocabulary" do
    assert_nil Vocabulary.problem("accessibility-focused", "a11y_active")
    assert_nil Vocabulary.problem("accessibility-focused", "a11y_field=mail")
    assert_nil Vocabulary.problem("accessibility-focused", "a11y_field=a=b")
    assert Vocabulary.problem("accessibility-focused", "")
    assert Vocabulary.problem("accessibility-focused", "   ")
    assert Vocabulary.problem("accessibility-focused", "two words")
    assert Vocabulary.problem("accessibility-focused", "=mail")
    assert Vocabulary.problem("accessibility-focused", "a11y_field=")
    assert Vocabulary.problem("accessibility-focused", " a11y_active")

    assert_nil Vocabulary.problem("accessibility-default-focus", "")
    assert_nil Vocabulary.problem("accessibility-default-focus", "true")
    assert_nil Vocabulary.problem("accessibility-default-focus", "false")
    assert_nil Vocabulary.problem("accessibility-default-focus", "a11y_active")
    assert_nil Vocabulary.problem("accessibility-default-focus", "a11y_field=mail")
    assert Vocabulary.problem("accessibility-default-focus", "   ")
    assert Vocabulary.problem("accessibility-default-focus", "two words")
    assert Vocabulary.problem("accessibility-default-focus", "a11y_field=")

    assert_nil Vocabulary.problem("search-scopes", "scope; All, Unread")
    assert_nil Vocabulary.problem("search-scopes", "scope; all=All, unread=Unread")
    assert_nil Vocabulary.problem("search-scopes", "scope ; all = All Mail , Unread , eq = a=b")
    assert_nil Vocabulary.problem("search-scopes", "scope; only")
    [
      "",
      "   ",
      "scope",
      "scope;",
      "scope;   ",
      "; All",
      "   ; All",
      "two words; All",
      "scope\u00A0name; All",
      " scope; All",
      "scope; All ",
      "\u00A0scope; All",
      "scope; All\u00A0",
      "scope; All\u2003",
      "scope; All\n",
      "scope\n; All",
      "scope; All\r, Unread",
      "scope; All\v, Unread",
      "scope; All\f, Unread",
      "scope; All\u0085, Unread",
      "scope; All\u2028, Unread",
      "scope; All\u2029, Unread",
      "scope; All; Extra",
      "scope; , All",
      "scope; All, ",
      "scope; All, , Unread",
      "scope; =All",
      "scope; all=",
      "scope;  = ",
      "scope; \u00A0=All",
      "scope; all=\u00A0",
      "scope; all=All, all=Everything",
      "scope; All, All",
      "scope; All, All=Everything"
    ].each do |invalid|
      assert Vocabulary.problem("search-scopes", invalid), "expected search-scopes to reject #{invalid.inspect}"
    end

    assert_nil Vocabulary.problem("paste-destination", "pasted")
    assert_nil Vocabulary.problem("paste-destination", "local:set pasted true")
    assert Vocabulary.problem("paste-destination", "")
    assert Vocabulary.problem("paste-destination", "   ")

    assert_nil Vocabulary.problem("cuttable", "Snippet")
    assert_nil Vocabulary.problem("cuttable", "Two words")
    assert_nil Vocabulary.problem("cuttable", "Snippet; remove_item")
    assert_nil Vocabulary.problem("cuttable", "Snippet ; local:set cut true")
    [
      "",
      "   ",
      " Snippet",
      "Snippet ",
      "\u00A0Snippet",
      "Snippet\u00A0",
      "Snippet\u2003",
      "Snippet\n",
      "Line1\nLine2",
      "Line1\rLine2",
      "Line1\vLine2",
      "Line1\fLine2",
      "Line1\u0085Line2",
      "Line1\u2028Line2",
      "Line1\u2029Line2",
      ";",
      "; remove_item",
      "   ; remove_item",
      "\u00A0; remove_item",
      "Snippet;",
      "Snippet;   ",
      "Snippet; \u00A0",
      "a; b; c"
    ].each do |invalid|
      assert Vocabulary.problem("cuttable", invalid), "expected cuttable to reject #{invalid.inspect}"
    end

    assert_nil Vocabulary.problem("projection", "1 0 0 1 0 0")
    assert_nil Vocabulary.problem("projection", "1. .5 -0.25 1e0 1.7976931348623157e308 0e9999")
    assert_nil Vocabulary.problem("projection", "1\t0\t0\t1\t8\t-2")
    assert_nil Vocabulary.problem("projection", "1 0 0 0.002 0 1 0 -0.001 0 0 1 0 10 20 0 1")
    [
      "",
      "   ",
      "1 0 0 1",
      "1 0 0 1 0",
      "1 0 0 1 0 0 0",
      "1 0 0 0 0 1 0 0 0 0 1 0 0 0 0",
      "1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1 0",
      " 1 0 0 1 0 0",
      "1 0 0 1 0 0 ",
      "\u00A01 0 0 1 0 0",
      "1 0 0 1 0 0\u00A0",
      "1\u00A00 0 1 0 0",
      "1 0 0 1 0\n0",
      "1 0 0 1 0\r0",
      "1 0 0 1 0\u20280",
      "1 0 0 1 +4 0",
      "1 0 0 1 1E2 0",
      "1 0 0 1 0x1p2 0",
      "1 0 0 1 1_000 0",
      "1 0 0 1 1e 0",
      "1 0 0 1 - 0",
      "1 0 0 1 . 0",
      "1 0 0 1 nan 0",
      "1 0 0 1 inf 0",
      "1 0 0 1 -inf 0",
      "1 0 0 1 1e309 0",
      "1 0 0 1 -1e309 0",
      "1 0 0 1 1.7976931348623159e308 0",
      "1 0 0 0 0 1 0 0 0 0 1 0 0 0 nan 1",
      "1 0 0 0 0 1 0 0 0 0 1 0 0 0 1E2 1"
    ].each do |invalid|
      assert Vocabulary.problem("projection", invalid), "expected projection to reject #{invalid.inspect}"
    end

    table = Vocabulary.table
    assert_includes table, "| `accessibility-focused` | syncs assistive focus with local state: a local's name, or a local's name and value with `=` between |"
    assert_includes table, "| `accessibility-default-focus` | sets default assistive focus, from iOS 26 (macOS 26): `true`, `false`, a local's name, or a local's name and value with `=` between, or nothing |"
    assert_includes table, "| `search-scopes` | shows scope buttons in the search bar: a local's name, `;`, and one or more comma-separated scopes (`Label` or `value=Label`) |"
    assert_includes table, "| `paste-destination` | accepts pasted text (passes `text`, JSON `items`, and `count`), from iOS 27 (macOS 13): an action's name |"
    assert_includes table, "| `cuttable` | from iOS 27 (macOS 13): text to cut, optionally followed by `;` and an action's name |"
    assert_includes table, "| `projection` | six numbers (`a b c d tx ty`) for an affine transform or sixteen numbers (`m11` through `m44`) for a 3D projection matrix |"
  end

  test "accessibility-linked-group, accessibility-rotor-entry, accessibility-rotor, alignment-guide, on-interactive-resize and on-drag validate cleanly" do
    %w[accessibility-linked-group accessibility-rotor-entry].each do |style_name|
      assert_nil Vocabulary.problem(style_name, "header-group")
      assert_nil Vocabulary.problem(style_name, "row item 1")
      assert_nil Vocabulary.problem(style_name, "café-1")
      [
        "",
        "   ",
        "\t",
        "\u00A0",
        " header-group",
        "header-group ",
        "\u00A0header-group",
        "header-group\u00A0",
        "header-group\u2003",
        "header\ngroup",
        "header\rgroup",
        "header\vgroup",
        "header\fgroup",
        "header\u0085group",
        "header\u2028group",
        "header\u2029group"
      ].each do |invalid|
        assert Vocabulary.problem(style_name, invalid), "expected #{style_name} to reject #{invalid.inspect}"
      end
    end

    assert_nil Vocabulary.problem("accessibility-rotor", "Headings; intro")
    assert_nil Vocabulary.problem("accessibility-rotor", "Headings; intro, body")
    assert_nil Vocabulary.problem("accessibility-rotor", "Unread; a1: First, b2: Second")
    assert_nil Vocabulary.problem("accessibility-rotor", "Replies; m1: Re: Hello")
    assert_nil Vocabulary.problem("accessibility-rotor", "Items ; a : Alpha , b : Beta")
    [
      "",
      "   ",
      "Headings",
      "Headings;",
      "Headings;   ",
      "Headings; \u00A0",
      "; intro",
      "   ; intro",
      "\u00A0; intro",
      " Headings; intro",
      "Headings; intro ",
      "\u00A0Headings; intro",
      "Headings; intro\u00A0",
      "Headings; intro\u2003",
      "Headings;\nintro",
      "Headings; intro\r, body",
      "Headings; intro\v, body",
      "Headings; intro\f, body",
      "Headings; intro\u0085, body",
      "Headings; intro\u2028, body",
      "Headings; intro\u2029, body",
      "Headings; intro; extra",
      "Headings; , intro",
      "Headings; intro, ",
      "Headings; intro, , body",
      "Headings; : Intro",
      "Headings; intro:",
      "Headings;  : ",
      "Headings; \u00A0: Intro",
      "Headings; intro:\u00A0",
      "Headings; intro, intro",
      "Headings; intro: A, intro: B",
      "Headings; intro, intro: Intro"
    ].each do |invalid|
      assert Vocabulary.problem("accessibility-rotor", invalid), "expected accessibility-rotor to reject #{invalid.inspect}"
    end

    %w[leading center trailing top center-y bottom first-text-baseline last-text-baseline].each do |guide|
      assert_nil Vocabulary.problem("alignment-guide", "#{guide} 0")
      assert_nil Vocabulary.problem("alignment-guide", "#{guide} 12.5")
      assert_nil Vocabulary.problem("alignment-guide", "#{guide} -8")
    end
    assert_nil Vocabulary.problem("alignment-guide", "leading .5")
    assert_nil Vocabulary.problem("alignment-guide", "leading 1.")
    assert_nil Vocabulary.problem("alignment-guide", "leading 1e2")
    assert_nil Vocabulary.problem("alignment-guide", "leading -2.5e-1")
    assert_nil Vocabulary.problem("alignment-guide", "leading 1.7976931348623157e308")
    assert_nil Vocabulary.problem("alignment-guide", "leading 0e9999")
    [
      "",
      "   ",
      "leading",
      "leading ",
      " leading 8",
      "leading 8 ",
      "\u00A0leading 8",
      "leading 8\u00A0",
      "leading  8",
      "leading\t8",
      "leading\u00A08",
      "leading\n8",
      "leading\r8",
      "leading\u20288",
      "leading 8 4",
      "unknown 8",
      "center-x 8",
      "baseline 8",
      "leading +8",
      "leading 1E2",
      "leading 0x10",
      "leading 0x1p2",
      "leading 1_000",
      "leading 1e",
      "leading -",
      "leading .",
      "leading nan",
      "leading inf",
      "leading -inf",
      "leading 1e309",
      "leading -1e309",
      "leading 1.7976931348623159e308"
    ].each do |invalid|
      assert Vocabulary.problem("alignment-guide", invalid), "expected alignment-guide to reject #{invalid.inspect}"
    end

    assert_nil Vocabulary.problem("on-interactive-resize", "resize_changed")
    assert_nil Vocabulary.problem("on-interactive-resize", "local:set resizing true")
    assert_nil Vocabulary.problem("on-interactive-resize", "resize_started; resize_ended")
    assert_nil Vocabulary.problem("on-interactive-resize", "resize_started ; resize_ended")
    assert_nil Vocabulary.problem("on-interactive-resize", "$resizing")
    [
      "",
      "   ",
      " resize_changed",
      "resize_changed ",
      "\u00A0resize_changed",
      "resize_changed\u00A0",
      "resize_changed\u2003",
      "resize\nchanged",
      "resize\rchanged",
      "resize\vchanged",
      "resize\fchanged",
      "resize\u0085changed",
      "resize\u2028changed",
      "resize\u2029changed",
      "$",
      "$a b",
      "$a\u00A0b",
      "$a;b",
      "$a; $b",
      ";",
      "; resize_ended",
      "   ; resize_ended",
      "\u00A0; resize_ended",
      "resize_started;",
      "resize_started;   ",
      "resize_started; \u00A0",
      "a; b; c"
    ].each do |invalid|
      assert Vocabulary.problem("on-interactive-resize", invalid), "expected on-interactive-resize to reject #{invalid.inspect}"
    end

    assert_nil Vocabulary.problem("on-drag", "Letter #1")
    assert_nil Vocabulary.problem("on-drag", "  padded  ")
    assert_nil Vocabulary.problem("on-drag", "café ☕")
    [
      "",
      " ",
      "   ",
      "\t",
      "\u00A0",
      "\u2003",
      "\n",
      "line1\nline2",
      "line1\rline2",
      "line1\vline2",
      "line1\fline2",
      "line1\u0085line2",
      "line1\u2028line2",
      "line1\u2029line2"
    ].each do |invalid|
      assert Vocabulary.problem("on-drag", invalid), "expected on-drag to reject #{invalid.inspect}"
    end

    table = Vocabulary.table
    assert_includes table, "| `accessibility-linked-group` | links related accessibility elements into one group: a non-empty identifier |"
    assert_includes table, "| `accessibility-rotor-entry` | marks a target for an accessibility rotor: a non-empty identifier |"
    assert_includes table, "| `accessibility-rotor` | adds a custom accessibility rotor targeting `accessibility-rotor-entry` views: a rotor label, `;`, and one or more comma-separated entries (`id` or `id: Label`) |"
    assert_includes table, "| `alignment-guide` | a guide (`leading`, `center`, `trailing`, `top`, `center-y`, `bottom`, `first-text-baseline`, `last-text-baseline`) and a finite offset |"
    assert_includes table, "| `on-interactive-resize` | runs when interactive resizing starts or stops (passes `resizing` = `true`/`false` for a single action), from iOS 26 (macOS 26): an action's name, two with `;` between for start and end, or `$` and a local's name |"
    assert_includes table, "| `on-drag` | starts a drag carrying plain text: a non-empty plain-text payload |"
  end

  test "on-drop, file-dialog-directory, dismissal-confirmation and gesture priority validate cleanly" do
    assert_nil Vocabulary.problem("on-drop", "dropped")
    assert_nil Vocabulary.problem("on-drop", "local:set status dropped")
    assert_nil Vocabulary.problem("on-drop", "$targeted; dropped")
    assert_nil Vocabulary.problem("on-drop", "$drop_over ; local:set dropped yes")
    [
      "",
      "   ",
      "\t",
      "\u00A0",
      " dropped",
      "dropped ",
      "\u00A0dropped",
      "dropped\u00A0",
      "dropped\u2003",
      "drop\nped",
      "drop\rped",
      "drop\vped",
      "drop\fped",
      "drop\u0085ped",
      "drop\u2028ped",
      "drop\u2029ped",
      "$",
      "$targeted",
      "$targeted;",
      "$targeted;   ",
      "$targeted; \u00A0",
      "$; dropped",
      "$ ; dropped",
      "$bad name; dropped",
      "$bad\u00A0name; dropped",
      "$targeted; a; b",
      "; dropped",
      "a; b",
      "dropped;"
    ].each do |invalid|
      assert Vocabulary.problem("on-drop", invalid), "expected on-drop to reject #{invalid.inspect}"
    end

    %w[documents caches temporary].each do |dir|
      assert_nil Vocabulary.problem("file-dialog-directory", dir)
    end
    [
      "",
      "   ",
      "Documents",
      " documents",
      "documents ",
      "\u00A0documents",
      "documents\u00A0",
      "/tmp",
      "../documents",
      "desktop",
      "home"
    ].each do |invalid|
      assert Vocabulary.problem("file-dialog-directory", invalid), "expected file-dialog-directory to reject #{invalid.inspect}"
    end

    assert_nil Vocabulary.problem("dismissal-confirmation", "Discard changes?; $dirty; Discard; discard_draft")
    assert_nil Vocabulary.problem("dismissal-confirmation", "Leave? ; $unsaved ; Leave ; local:set unsaved false")
    [
      "",
      "   ",
      " Discard?; $dirty; Discard; act",
      "Discard?; $dirty; Discard; act ",
      "\u00A0Discard?; $dirty; Discard; act",
      "Discard?; $dirty; Discard; act\u00A0",
      "Discard?; $dirty; Discard; act\u2003",
      "Discard?\nNow; $dirty; Discard; act",
      "Discard?; $dirty\r; Discard; act",
      "Discard?; $dirty\v; Discard; act",
      "Discard?; $dirty\f; Discard; act",
      "Discard?; $dirty\u0085; Discard; act",
      "Discard?; $dirty\u2028; Discard; act",
      "Discard?; $dirty\u2029; Discard; act",
      "Discard?",
      "Discard?; $dirty",
      "Discard?; $dirty; Discard",
      "Discard?; $dirty; Discard; act; extra",
      "; $dirty; Discard; act",
      "   ; $dirty; Discard; act",
      "\u00A0; $dirty; Discard; act",
      "Discard?; dirty; Discard; act",
      "Discard?; $; Discard; act",
      "Discard?; $ ; Discard; act",
      "Discard?; $bad name; Discard; act",
      "Discard?; $bad\u00A0name; Discard; act",
      "Discard?; $dirty; ; act",
      "Discard?; $dirty; \u00A0; act",
      "Discard?; $dirty; Discard;",
      "Discard?; $dirty; Discard;   ",
      "Discard?; $dirty; Discard; \u00A0"
    ].each do |invalid|
      assert Vocabulary.problem("dismissal-confirmation", invalid), "expected dismissal-confirmation to reject #{invalid.inspect}"
    end

    assert_nil Vocabulary.problem("gesture", '{"kind":"taps","props":{"count":"2","priority":"high"}}')
    assert_nil Vocabulary.problem("gesture", '{"kind":"drag","props":{"axis":"horizontal","priority":"high"}}')
    assert_nil Vocabulary.problem("gesture", '{"kind":"swipe","props":{"edge":"leading","priority":"high"}}')
    assert_nil Vocabulary.problem("gesture", '{"kind":"hold","props":{"seconds":"0.5"}}')
    assert_nil Vocabulary.problem("gesture", '{"kind":"pull","props":{}}')
    assert_nil Vocabulary.problem("gesture", '{"kind":"pull","props":{"priority":""}}')
    assert Vocabulary.problem("gesture", '{"kind":"taps","props":{"count":"2","priority":"low"}}')
    assert Vocabulary.problem("gesture", '{"kind":"drag","props":{"axis":"horizontal","priority":"HIGH"}}')
    assert Vocabulary.problem("gesture", '{"kind":"pull","props":{"priority":"high"}}')
    assert Vocabulary.problem("gesture", '{"kind":"taps","props":{"count":"2","priority":null}}')
    assert Vocabulary.problem("gesture", '{"kind":"taps","props":{"count":"2","priority":123}}')
    assert Vocabulary.problem("gesture", '{"kind":"drag","props":{"axis":"horizontal","priority":true}}')

    table = Vocabulary.table
    assert_includes table, "| `on-drop` | accepts dropped plain text via `NSItemProvider` (passes `text`, JSON `items`, and `count`, pairs with `on-drag`): an action's name, or `$` and a local's name followed by `;` and an action's name |"
    assert_includes table, "| `file-dialog-directory` | default directory for file dialogs: `documents`, `caches`, `temporary` |"
    assert_includes table, "| `dismissal-confirmation` | confirms before dismissing when its local is `true`, from iOS 27 (macOS 15): a title, `$` and a boolean local's name, a confirm button label, and an action's name, separated by `;` |"
  end

  test "file-importer, file-exporter, file-mover, file-dialog-url-enabled and search-selection validate cleanly" do
    assert_nil Vocabulary.problem("file-importer", "$importing; plain-text; imported")
    assert_nil Vocabulary.problem("file-importer", "$open ; json, csv, pdf ; multiple ; local:set imported yes")
    assert_nil Vocabulary.problem("file-importer", "$open; data, item, folder; single; picked")
    Vocabulary::FILE_IMPORT_TYPES.each do |content_type|
      assert_nil Vocabulary.problem("file-importer", "$open; #{content_type}; imported"), "expected #{content_type} to be valid"
    end
    [
      "",
      "   ",
      " $open; json; act",
      "$open; json; act ",
      "\u00A0$open; json; act",
      "$open; json; act\u00A0",
      "$open; json; act\u2003",
      "$open\n; json; act",
      "$open; json\r; act",
      "$open; json\v; act",
      "$open; json\f; act",
      "$open; json\u0085; act",
      "$open; json\u2028; act",
      "$open; json\u2029; act",
      "open; json; act",
      "$; json; act",
      "$bad name; json; act",
      "$bad\u00A0name; json; act",
      "$open; json",
      "$open; ; act",
      "$open; json, ; act",
      "$open; , json; act",
      "$open; json, json; act",
      "$open; unknown; act",
      "$open; JSON; act",
      "$open; json; multi; act",
      "$open; json;",
      "$open; json; multiple; act; extra"
    ].each do |invalid|
      assert Vocabulary.problem("file-importer", invalid), "expected file-importer to reject #{invalid.inspect}"
    end

    assert_nil Vocabulary.problem("file-exporter", "$exporting; $body; plain-text; exported")
    assert_nil Vocabulary.problem("file-exporter", "$exporting ; $csv ; csv ; report-2026.csv ; local:set done true")
    Vocabulary::FILE_EXPORT_TYPES.each do |content_type|
      assert_nil Vocabulary.problem("file-exporter", "$e; $c; #{content_type}; act"), "expected #{content_type} to be exportable"
    end
    (Vocabulary::FILE_IMPORT_TYPES - Vocabulary::FILE_EXPORT_TYPES).each do |content_type|
      assert Vocabulary.problem("file-exporter", "$e; $c; #{content_type}; act"), "expected #{content_type} not to be exportable"
    end
    [
      "",
      "   ",
      " $e; $c; json; act",
      "$e; $c; json; act ",
      "$e; $c; json; act\u00A0",
      "$e\n; $c; json; act",
      "$e; $c; json; act\u2028",
      "e; $c; json; act",
      "$e; c; json; act",
      "$e; $a b; json; act",
      "$e; $c; json",
      "$e; $c; json;",
      "$e; $c; json; .; act",
      "$e; $c; json; ..; act",
      "$e; $c; json; ../secret.json; act",
      "$e; $c; json; sub/file.json; act",
      "$e; $c; json; sub\\file.json; act",
      "$e; $c; json; bad:name.json; act",
      "$e; $c; json; bad\x00name.json; act",
      "$e; $c; json; file.json; act; extra"
    ].each do |invalid|
      assert Vocabulary.problem("file-exporter", invalid), "expected file-exporter to reject #{invalid.inspect}"
    end

    assert_nil Vocabulary.problem("file-mover", "$moving; documents/letters.txt; moved")
    assert_nil Vocabulary.problem("file-mover", "$moving ; caches/exports/2026/summary.csv ; moved_nested")
    assert_nil Vocabulary.problem("file-mover", "$moving; temporary/draft.json; moved_tmp")
    assert_nil Vocabulary.problem("file-mover", "$moving; $source_path; moved_dynamic")
    [
      "",
      "   ",
      " $moving; documents/a.txt; moved",
      "$moving; documents/a.txt; moved ",
      "$moving; documents/a.txt; moved\u00A0",
      "$moving\n; documents/a.txt; moved",
      "$moving; documents/a.txt; moved\u2028",
      "moving; documents/a.txt; moved",
      "$moving; $; moved",
      "$moving; $bad path; moved",
      "$moving; documents; moved",
      "$moving; documents/; moved",
      "$moving; /documents/a.txt; moved",
      "$moving; /etc/passwd; moved",
      "$moving; file:///etc/passwd; moved",
      "$moving; ../etc/passwd; moved",
      "$moving; documents/../secret.txt; moved",
      "$moving; documents/a/../../secret.txt; moved",
      "$moving; documents/./a.txt; moved",
      "$moving; documents//a.txt; moved",
      "$moving; documents/a\\b.txt; moved",
      "$moving; documents/a:b.txt; moved",
      "$moving; documents/a\x00b.txt; moved",
      "$moving; desktop/a.txt; moved",
      "$moving; Documents/a.txt; moved",
      "$moving; documents/a.txt;",
      "$moving; documents/a.txt; moved; extra"
    ].each do |invalid|
      assert Vocabulary.problem("file-mover", invalid), "expected file-mover to reject #{invalid.inspect}"
    end

    assert_nil Vocabulary.problem("file-dialog-url-enabled", "directories")
    assert_nil Vocabulary.problem("file-dialog-url-enabled", "ext: txt, JSON, c++; prefix: report-, draft-; contains: 2026; directories")
    [
      "",
      "   ",
      " directories",
      "directories ",
      "\u00A0directories",
      "directories\u00A0",
      "ext: txt\n",
      "ext: txt\u2028",
      "directories; directories",
      "ext: txt; ext: md",
      "prefix: a; prefix: b",
      "contains: a; contains: b",
      "ext:",
      "ext: .txt",
      "ext: txt, ",
      "ext: , txt",
      "ext: txt, TXT",
      "ext: a/b",
      "ext: a b",
      "ext: *",
      "prefix:",
      "prefix: a, a",
      "prefix: a/b",
      "prefix: a\\b",
      "prefix: a:b",
      "contains:",
      "contains: x, x",
      "contains: x/y",
      "unknown: foo",
      "just-a-word",
      "ext: txt;",
      "; ext: txt"
    ].each do |invalid|
      assert Vocabulary.problem("file-dialog-url-enabled", invalid), "expected file-dialog-url-enabled to reject #{invalid.inspect}"
    end

    assert_nil Vocabulary.problem("search-selection", "search_sel")
    assert_nil Vocabulary.problem("search-selection", "range-1")
    [
      "",
      "   ",
      "\t",
      "\u00A0",
      " search_sel",
      "search_sel ",
      "\u00A0search_sel",
      "search_sel\u00A0",
      "two words",
      "two\u00A0words",
      "$search_sel",
      "line1\nline2",
      "line1\rline2",
      "line1\u2028line2"
    ].each do |invalid|
      assert Vocabulary.problem("search-selection", invalid), "expected search-selection to reject #{invalid.inspect}"
    end

    table = Vocabulary.table
    assert_includes table, "| `file-dialog-url-enabled` | filters selectable URLs in file dialogs: one or more `;`-separated clauses: `directories`, `ext: <extensions>`, `prefix: <prefixes>`, or `contains: <substrings>` |"
    assert_includes table, "| `file-importer` | presents a file importer when its local is `true`"
    assert_includes table, "| `file-exporter` | exports a UTF-8 local string via a file exporter when its local is `true`"
    assert_includes table, "| `file-mover` | moves a sandbox-confined file when its local is `true`"
    assert_includes table, "| `search-selection` | syncs search bar text selection (`start..end`), from iOS 26 (macOS 26): a local's name |"
  end

  test "the table and the Swift hold the same names" do
    assert_empty InstantRecord::Native::SdkAudit::Sources.new(ROOT).vocabulary
  end

  test "every word is one the Swift looks for" do
    swift = Dir[File.join(ROOT, SWIFT, "{Modifiers,StyleValueParsers,StyleSteps,GeneratedModifiers,Motion,MovingModifier,Gestures,AccessibilityAndLayoutModifiers,DropAndDialogModifiers,FileDialogModifiers}.swift")].map { |path| File.read(path) }.join
    words = Vocabulary.all.flat_map { |style| [style, *style.values].flat_map { |one| one.words.map { |word| [style.name, word] } } }
    words += {
      "a colour" => Vocabulary::COLORS,
      "a curve" => Vocabulary::CURVES,
      "an effect" => Vocabulary::EFFECTS,
      "a frame" => Vocabulary::FRAMES,
      "a gesture" => Vocabulary::GESTURES,
      "a container shape" => Vocabulary::CONTAINER_SHAPES,
      "a line height" => Vocabulary::LINE_HEIGHT_PRESETS + %w[multiple exact leading],
      "a border" => %w[rectangle],
      "a key press" => Vocabulary::KEY_PRESS_KEYS,
      "an alignment guide" => Vocabulary::ALIGNMENT_GUIDES,
      "a file import type" => Vocabulary::FILE_IMPORT_TYPES,
      "a file export type" => Vocabulary::FILE_EXPORT_TYPES,
      "a file dialog root" => Vocabulary::FILE_DIALOG_ROOTS,
      "when" => Vocabulary::SWAPPED
    }.flat_map { |name, list| list.map { |word| [name, word] } }
    assert_empty words.reject { |_, word| swift.include?("\"#{word}\"") }
    Vocabulary::RESTS.each { |name, rest| assert_includes swift, "\"#{name}\": \"#{rest}\"" }
  end

  test "every style in the gem and its sample is one it knows" do
    widget_kit_paths = [
      "lib/instant_record/native/widget_kit.rb",
      *Dir.glob("lib/instant_record/native/widget_kit/*.rb", base: ROOT).sort
    ]
    found = (widget_kit_paths + ["test/native/sample_screen.rb"]).flat_map do |path|
      File.read(File.join(ROOT, path)).scan(/styled\("([^"]*)"(?:, "([^"]*)")?\)/).map { |name, value| [path, name, value.to_s] }
    end
    assert_operator found.size, :>, 40
    assert_empty found.filter_map { |_, name, value| Vocabulary.problem(name, value) }
  end

  test "a mistake is told once, with its line, and the style is kept" do
    told = []
    Vocabulary.watch { |said, at| told << [said, at.lineno] }
    node = nil
    2.times { node = InstantRecord::Native::Node.new("text").styled("bolt").styled("bold") }
    line = __LINE__ - 1

    assert_equal 1, told.size
    assert_match(/styled\("bolt"\)/, told[0][0])
    assert_equal line, told[0][1]
    assert_equal "bolt\nbold", node.props["with"]
  end

  test "a gesture is told nothing of" do
    told = []
    Vocabulary.watch { |said, _| told << said }
    InstantRecord::Native::Node.new("card").on_drag("a").on_hold("b")
    assert_empty told
  end

  # The compiled Node is the file as it stands, with no check and no table.
  test "what the phone compiles holds no vocabulary" do
    code = 'require "./lib/instant_record/native/node"; InstantRecord::Native::Node.new("text").styled("bolt"); print defined?(InstantRecord::Native::Vocabulary).inspect'
    out, status = Open3.capture2e(RbConfig.ruby, "-e", code, chdir: ROOT)
    assert status.success?, out
    assert_equal "nil", out
  end
end
