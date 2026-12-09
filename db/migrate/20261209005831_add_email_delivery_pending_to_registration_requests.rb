class AddEmailDeliveryPendingToRegistrationRequests < ActiveRecord::Migration[8.1]
  def change
    add_column :registration_requests, :email_delivery_pending, :boolean, default: false, null: false
  end
end
