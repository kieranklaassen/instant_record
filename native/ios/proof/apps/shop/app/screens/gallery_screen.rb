# Every control a person can use, with what came of it in the first row.
class GalleryScreen < InstantRecord::Native::Screen
  def heard
    last = Word.order(:id).last
    last ? last.body : "nothing"
  end

  def body
    navigation title: "Gallery" do
      list do
        text "Heard #{heard}"
        section "Switches" do
          toggle "flag", label: "A toggle", action: "flag"
          stepper "count", label: "A stepper", value: "1", action: "count"
          slider "volume", label: "A slider", value: "0.5", action: "volume"
        end
        section "Choices" do
          picker "sort", label: "A picker", value: "new", style: "segmented", action: "sort" do
            option "Newest", "new"
            option "Oldest", "old"
          end
          date_picker "day", label: "A day", value: "2026-11-28"
          color_picker "colour", label: "A colour", value: "#2F6CA3"
          star_rating "stars", label: "Stars", value: "2", action: "stars"
          chip "A chip", action: "chip"
        end
        section "Words" do
          field "words", label: "Words"
          secure_field "secret", label: "Secret"
          search_field "find", label: "Find"
          button "Send words", action: "words"
        end
        section "Shown" do
          progress "Loading", value: "0.4"
          gauge "Fuel", value: "0.7"
          labeled "A label", image: "star"
          labeled_value "Weight", "2 kg"
          chart style: "bar", height: "120" do
            point "Mon", "3"
            point "Tue", "5"
          end
          disclosure "More of it" do
            text "Disclosed words"
          end
          notice_banner "A banner"
          qr_code "https://example.com"
          copy_button "Copy me", "copied"
        end
        section "Asked" do
          confirm "Ask me", title: "Are you sure?", yes: "Yes, do", action: "sure"
        end
      end
    end
  end

  def perform(action, args, values)
    said = action == "words" ? "words #{values["words"]}" : action
    Word.create!(body: said)
  end
end
