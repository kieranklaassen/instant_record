class NotesScreen < InstantRecord::Native::Screen
  def body
    navigation title: "Notes" do
      list do
        Note.order(:body).each do |note|
          row id: "note-#{note.body}" do
            text note.body, style: "headline"
          end
        end
      end
      toolbar do
        button "Add one", action: "add"
      end
      bottom do
        field "body", label: "Note"
        button "Keep", action: "keep"
      end
    end
  end

  def perform(action, args, values)
    case action
    when "add" then Note.create!(body: "Note #{Note.count + 1}")
    when "keep" then Note.create!(body: values["body"].to_s)
    end
  end
end
