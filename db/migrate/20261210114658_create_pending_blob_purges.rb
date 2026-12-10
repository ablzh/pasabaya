class CreatePendingBlobPurges < ActiveRecord::Migration[8.1]
  def change
    create_table :pending_blob_purges do |t|
      t.integer :blob_id, null: false
      t.string :key, null: false
      t.string :service_name, null: false

      t.timestamps
    end
    add_index :pending_blob_purges, :key, unique: true
  end
end
