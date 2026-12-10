class CreateRegistrationRequests < ActiveRecord::Migration[8.1]
  def change
    create_table :registration_requests do |t|
      t.string :email_address, null: false

      t.timestamps
      t.index :created_at
      t.index :email_address
    end
  end
end
