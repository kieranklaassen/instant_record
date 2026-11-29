class Product < ApplicationRecord
  include InstantRecord::Syncable

  # Each account is sent its own products, and those of nobody. An app that
  # names none is Anna's (config/initializers/instant_record.rb).
  sync_scope :owner

  validates :name, presence: true
end
