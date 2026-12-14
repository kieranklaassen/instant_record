class ChatUser < ApplicationRecord
  include InstantRecord::Syncable

  VISITOR_ID = "you".freeze

  validates :name, :handle, presence: true

  scope :bots, -> { where(bot: true) }

  # Everyone's name by their id.
  def self.names_by_id
    names = {}
    all.each { |user| names[user.id.to_s] = user.name }
    names
  end

  def visitor? = id == VISITOR_ID
end
