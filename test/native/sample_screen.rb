# Every element a screen can hold, built from plain objects with no database.
# test/native_spinel_test.rb compiles this file with Spinel and runs it under
# CRuby, and the two must print the same bytes.
require "json"
require_relative "../../lib/instant_record/native/node"
require_relative "../../lib/instant_record/native/screen"

class Letter
  attr_reader :id, :from, :subject, :note

  # `note` may be nil, as a column of a record may be.
  def initialize(id, from, subject, note = nil)
    @id = id
    @from = from
    @subject = subject
    @note = note
  end
end

class LetterBox
  def initialize
    @letters = [
      Letter.new("a1", "Rae", "Night \"shift\"\n\tback\\slash café ☕"),
      Letter.new("b2", "Sam", "October invoice", "paid"),
      Letter.new("c3", "Jo", "")
    ]
  end

  def letters = @letters

  def archive(id)
    @letters = @letters.reject { |letter| letter.id == id }
  end
end

class LettersScreen < InstantRecord::Native::Screen
  def initialize(box, params)
    super(params)
    @box = box
  end

  def body
    navigation title: "Letters" do
      list refreshable: true do
        section "Open" do
          @box.letters.each do |letter|
            message = { "id" => letter.id, "note" => letter.note.to_s }
            row id: letter.id, link: "letter", params: place_of(letter.id) do
              stack "horizontal" do
                image "unread", tone: "accent"
                text letter.from, style: "headline", lines: 1
                spacer
                date "2026-11-19T06:00:00.000000Z", style: "caption", tone: "secondary"
              end
              text letter.subject, lines: 2
              swipe "Archive", action: "archive", args: message, role: "destructive", edge: "trailing", image: "archive"
            end
          end
        end
        section do
          section_actions { button "Mark Read", action: "mark_read" }
          text "#{@box.letters.size} letters", tone: "secondary"
        end
        more "older:letters", query: "type=Letter&before_id=" + @box.letters.last.id unless @box.letters.empty?
        web "/letters/summary"
        text("Styled").styled("font", "title2").styled("padding", "12").styled("glass")
        secure_field "pass", label: "Password"
        text_editor "notes", height: "90"
        search_field "q", action: "find"
        context_menu do
          held_content { text "Hold me" }
          held_menu do
            button "Copy", action: "copy"
            rename_button
          end
        end.styled("on-rename", "rename")
        confirm "Delete", title: "Sure?", yes: "Delete", action: "gone", role: "destructive", suppress: "skip_delete", suppress_label: "Don't ask again"
        alert("Erase", title: "Erase all?", yes: "Erase", action: "erase", note: "Cannot be undone", role: "destructive", cancel: "Keep", suppress: "skip_erase").styled("dialog-icon", "trash")
        popover("More", image: "info") { text "Inside" }
        full_screen("Preview", image: "photo") { text "Full screen" }
        full_screen("Compose", link: "letters", params: place, image: "square.and.pencil")
        inspector(presented: "open") do
          text "Main"
          inspector_content { text "Inspector" }.styled("inspector-column-width", "240 280 360")
        end
        empty_state("None", image: "inbox") { button "Add", action: "add" }
        group_box("Box") { labeled_value "Size", "3" }
        web_link "Site", url: "https://example.com"
        layers { shape_view "circle", color: "red", width: "40", height: "40" }
        shape_view "concentric", color: "tint", width: "40", height: "40"
        gradient "red blue", height: "20"
        gradient "red blue", style: "elliptical", height: "20"
        mesh_gradient "red orange yellow blue", columns: "2", rows: "2", height: "40"
        canvas(width: "120", height: "60") do
          canvas_rect x: "4", y: "4", width: "40", height: "24", fill: "tint", corner: "6"
          canvas_oval x: "52", y: "6", width: "24", height: "24", stroke: "blue", line_width: "2"
          canvas_line from_x: "4", from_y: "44", to_x: "112", to_y: "44", color: "muted", line_width: "1.5"
          canvas_path "M 84 8 L 108 8 L 96 30 Z", fill: "#112233", stroke: "red", line_width: "1"
        end
        path_shape "M 0 0 L 40 0 Q 50 20 40 40 Z", fill: "tint", stroke: "ink", line_width: "2", width: "60", height: "40"
        glass_group { text("Glass").styled("glass").styled("glass-union", "toolbar-glass") }
        clock_text
        countdown "2026-12-01T00:00:00Z"
        data_table { table_line { text "A" } }
        data_table(selection: "selected_letter", sort: "letter_sort", sort_order: "from:asc", height: "180") do
          table_column "From", key: "from", sortable: true
          table_column "Count", key: "count", sortable: true, sort_type: "number", width: "80"
          @box.letters.each do |letter|
            table_line id: letter.id, sort_values: { "from" => letter.from, "count" => letter.subject.length.to_s } do
              text letter.from
              text letter.subject.length.to_s
            end
          end
        end
        days_picker "days"
        paste_button "pasted"
        reorderable(action: "sort") { row(id: "r1") { text "Row" } }
        two_panes do
          first_pane { text "Left" }
          second_pane { text "Right" }
        end
        split_navigation(visibility: "all") do
          split_sidebar { text "Sidebar" }
          split_content { text "Middle" }
          split_detail { text "Detail" }
        end
        tab_view "tab", customization: "letters-tabs" do
          tab_sidebar_header { text "Mailboxes" }
          tab_sidebar_footer { text "Synced" }
          tab_sidebar_bottom_bar { button "Settings", action: "settings" }
          tab_bottom_accessory { text "Now Playing" }
          tab_bar(room: 64) { button "Sent", action: local_set("tab", "sent") }
          tab("Inbox", value: "inbox", image: "inbox") { text "Inbox" }
        end
        phase_animator phases: "idle; pulse", trigger: "open", duration: "0.4", animation: "spring" do
          image "heart"
        end
        keyframe_animator keyframes: "0.15 spring scale=1.2; 0.25 linear scale=1", repeating: true do
          text "Keyframed"
        end
        accessibility_children do
          canvas(width: "80", height: "30") do
            canvas_rect x: "2", y: "2", width: "30", height: "24", fill: "tint"
          end
          accessibility_content do
            button "First bar", action: "select_first"
          end
        end
        accessibility_representation do
          shape_view "capsule", color: "tint", width: "80", height: "16"
          accessibility_content do
            progress "Letters", value: "0.5"
          end
        end
        first_that_fits { text "Wide" }
        first_that_fits(axis: "horizontal") { text "Across" }
        control_group { button "One", action: "one" }
        photo_picker "photo"
        qr_code "https://example.com"
        audio_player "Song", url: "/a.mp3"
        star_rating "stars", value: "3"
        avatar_image "Ada Lovelace"
        chip "New", selected: true
        notice_banner "Heads up"
        write_standing({ "state" => "returned", "type" => "Letter", "id" => "a1", "reason" => "Too \"long\"", "wrote:subject" => "Night" }, amend: "subject")
        skeleton
        signature_pad "sign"
        settings_form { secure_field "pin" }
        copy_button "Copy", "text"
        text("Set").styled("line-spacing", "4").styled("font-width", "condensed").styled("type-size", "xxLarge").styled("draggable", "Set").styled("on-drag", "Set").styled("on-drop", "$drop_over; dropped_text").styled("drop-destination", "dropped").styled("file-dialog-directory", "documents").styled("file-dialog-url-enabled", "ext: txt, json; directories").styled("file-importer", "$importing; plain-text, json; multiple; imported_files").styled("file-exporter", "$exporting; $export_body; plain-text; letters.txt; exported_file").styled("file-mover", "$moving; documents/letters.txt; moved_file").styled("dismissal-confirmation", "Discard draft?; $dirty; Discard; discard_draft").styled("cuttable", "Set; cut_set").styled("paste-destination", "pasted_set").styled("input-labels", "Set, Configure").styled("custom-content", "Status: Ready").styled("accessibility-linked-group", "set-group").styled("accessibility-rotor-entry", "set-entry").styled("transform", "1 0 0 1 4 0").styled("projection", "1 0 0 1 4 0").styled("alignment-guide", "leading 8").styled("on-appear", "appeared").styled("on-disappear", "disappeared").styled("on-task", "load_once").styled("on-task", "v1; refresh_item").styled("on-change", "open open_changed").styled("on-change", "page; page_changed").styled("on-geometry", "measured").styled("on-interactive-resize", "resize_changed").styled("on-pencil-double-tap", "pencil_tapped").styled("on-pencil-squeeze", "pencil_squeezed").styled("on-hover", "hover_in; hover_out").styled("on-continuous-hover", "pointer_moved").styled("on-key-press", "return activate")
        field("mail").styled("content-type", "email").styled("autocorrect", "false").styled("submit", "send").styled("dismiss-keyboard", "interactively").styled("focused", "focus_field=mail").styled("default-focus", "focus_field=mail").styled("accessibility-focused", "a11y_field=mail").styled("accessibility-default-focus", "a11y_field=mail")
        button("Save", action: "save").styled("shortcut", "s")
        scroll("vertical", to: "last") { text("Last").keyed("last").styled("on-scroll-visibility", "0.5 mark_seen") }.styled("anchor", "bottom").styled("subtitle", "3 letters").styled("coordinate-space", "letters-scroll").styled("on-scroll-phase", "scroll_phase_changed").styled("on-scroll-target-visibility", "0.5 targets_seen").styled("on-scroll-geometry", "scroll_moved").styled("accessibility-scroll-action", "scroll_page").styled("accessibility-rotor", "Items; set-entry: Set")
        local_value "open", "false"
        local_value "page", "0"
        button "More", action: local_toggle("open")
        button "Next", action: local_step("page", "1", "0", "2")
        button "First", action: local_set("page", "0")
        text("Hidden").styled("shown", "open true").styled("enter", "fade top").styled("leave", "fade")
        local_text "body", shows: "left", limit: "280", after: " left", tone: "secondary"
        disclosure("Details", name: "open") { text "Inside" }
        carousel("page", height: "180", peek: "24") do
          @box.letters.each { |letter| card { text letter.from }.keyed("page-" + letter.id) }
        end
        carousel_dots "page", @box.letters.size.to_s
        drag_order(action: "order", args: { "box" => param("box") }) do
          @box.letters.each { |letter| card { text letter.subject }.keyed(letter.id) }
        end
        stack do
          @box.letters.each { |letter| text(letter.from).keyed(letter.id).styled("enter", "fade scale").styled("appear", "bottom fade").styled("stagger", "1 0.05") }
        end.styled("animate", "spring 0.4 0.2 delay 0.1")
        card { text "Card" }.on_swipe_away("skip", edge: "leading", args: { "id" => "a\"1" }, label: "Skip").on_swipe_away("keep", edge: "trailing")
        card { text "Drag" }.on_drag("moved", axis: "horizontal", threshold: "80", args: place)
        picture("/b.png").on_pinch("sized", most: "3").on_turn("turned").on_taps("liked", count: "2", priority: "high").on_hold("held", seconds: "1", args: message_args)
        scroll { text "Pull" }.on_pull("pulled", args: message_args)
        text("Heart").styled("trigger", "$open").styled("haptic", "success").styled("keyframes", "0.1 scale 1.3; 0.2 scale 1").styled("when", "open true zoom 1.2")
        image("heart").styled("symbol-change", "bounce").styled("phases", "scale 1; scale 1.1 opacity 0.8").styled("scroll-effect", "fade").styled("matched", "hero follow")
        row(id: "z1", link: "letter", params: place) { text "Zooms" }.styled("opens", "zoom")
        toggle "seen", label: "Seen", on: true, action: "seen"
        slider "size", value: "0.5"
        stepper "count", label: "Count", value: "2", max: "9"
        picker "sort", value: "new", style: "segmented" do
          option "Newest", "new"
          option "Oldest", "old"
        end
        date_picker "due", label: "Due", time: true
        color_picker "ink", value: "#112233"
        progress "Sending", value: "0.4"
        gauge "Full", value: "0.2"
        divider
        labeled "Letters", image: "inbox"
        picture "/a.png", label: "A", height: "80"
        share_link "Share", url: "/letters"
        video "/a.mp4"
        model_3d "/a.usdz", label: "Box"
        chart style: "line", title: "Weekly letters", summary: "One sample point", x_label: "Day", y_label: "Letters" do
          point "Mon", "3", series: "a"
        end
        map_view do
          pin "Here", latitude: "52.3", longitude: "4.9"
        end
        grid do
          card { text "One" }
        end
        disclosure("More") { text "Two" }
        outline do
          outline_branch "Boxes", id: "boxes", image: "inbox" do
            outline_branch "Inbox", id: "inbox"
            outline_branch "Archive", id: "archive", image: "archive"
          end
        end
        pages { scroll("horizontal") { text "Three" } }
        swift "LetterCount" do
          number "count", @box.letters.size
          flag "empty", @box.letters.empty?
          time "checked", "2026-11-19T06:00:00.000000Z"
          props "senders" do
            @box.letters.each do |letter|
              record do
                prop "name", letter.from
                prop "subject", letter.subject
              end
            end
          end
        end
        component("LetterMeter") { decimal "full", 0.5 }
        component "LetterFooter"
      end
      search_bar "q", label: "Search letters", action: "find"
      bottom do
        field "body", label: "Reply", value: param("box"), multiline: true
        field "subject"
        button "Send", action: "rename", image: "send"
      end
      safe_area_bar(edge: "bottom", alignment: "center", spacing: "8") do
        text "Ready"
      end
      content_toolbar do
        button "Filter", action: "filter", image: "filter"
      end
      toolbar_overflow_menu do
        button "Export", action: "export"
      end
      toolbar do
        button "New", action: "compose", image: "square.and.pencil"
        edit_button position: "leading"
        rename_button position: "trailing"
        button "Boxes", image: "person.crop.circle", position: "leading" do
          item "Here", link: "letters", params: place
          item "Inbox", replace: "letters", params: { "box" => "inbox" }, image: "inbox", selected: param("box") == "inbox"
          item "Sent \"mail\"", replace: "letters", params: { "box" => "sent" }, selected: param("box") == "sent"
          item "Empty", action: "empty", args: { "box" => param("box") }, role: "destructive"
          item "About", sheet: "letters", params: place
        end
      end
    end.styled("navigation-document", "https://example.com/letters").styled("user-activity", "com.example.letters.view Letters").styled("on-continue-user-activity", "com.example.letters.view open_handoff").styled("external-events", "letters; letters, *").styled("search-focused", "search_active").styled("search-scopes", "scope; all=All, unread=Unread").styled("search-selection", "search_selection").styled("find-navigator", "finding")
  end

  # Where this screen is, built from its own params as a real screen does.
  def place = { "box" => box, "odd" => param("odd") }
  def place_of(id) = { "box" => box, "odd" => param("odd"), "id" => id }

  def message_args = { "box" => box }

  # A param behind a method of its own, as a real screen reads one.
  def box = param("box")

  def perform(action, args, values)
    case action
    when "archive" then @box.archive(args.fetch("id", ""))
    when "rename" then @box.archive(values.fetch("id", ""))
    end
  end
end

# What a host sends: one JSON object, whose params may hold any characters.
input = JSON.parse("{\"screen\":\"letters\",\"params\":{\"box\":\"inbox\",\"odd\":\"a\\nb/c \\\"q\\\"\"},\"action\":\"archive\",\"args\":{\"id\":\"a1\"}}")
params = InstantRecord::Native::Screen.strings(input["params"])
args = InstantRecord::Native::Screen.strings(input["args"])
values = InstantRecord::Native::Screen.strings(input["values"])

box = LetterBox.new
puts LettersScreen.new(box, params).json
LettersScreen.new(box, params).perform(input["action"].to_s, args, values)
LettersScreen.new(box, params).perform("shred", { "id" => "b2" }, values)
puts LettersScreen.new(box, params).json
puts LettersScreen.new(LetterBox.new, params).param("box")
puts LettersScreen.new(LetterBox.new, params).param("odd").length
puts LettersScreen.new(LetterBox.new, params).param("missing").length
