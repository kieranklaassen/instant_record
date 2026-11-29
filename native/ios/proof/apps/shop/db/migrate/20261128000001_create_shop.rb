class CreateShop < ActiveRecord::Migration[8.1]
  def change
    create_table :products, id: :string do |t|
      t.string :name, null: false
      t.string :owner
      t.integer :server_version, null: false, default: 0
      t.string :sync_state, null: false, default: "synced"
      t.timestamps
    end

    create_table :words do |t|
      t.string :body, null: false
      t.timestamps
    end

    create_table :orders do |t|
      t.string :name, null: false
      t.string :state, null: false, default: "open"
      t.timestamps
    end
  end
end
