class NotesController < ApplicationController
  def index
    @notes = Note.order(:body)
  end
end
