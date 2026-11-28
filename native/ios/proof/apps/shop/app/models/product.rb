class Product < ApplicationRecord
  include InstantRecord::Syncable

  # Each account is sent its own products, and those of nobody.
  sync_scope :owner

  validates :name, presence: true
end
