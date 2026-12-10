class CreateCredentialLinkRequests < ActiveRecord::Migration[8.1]
  def change
    create_table :credential_link_requests do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.integer :kind, null: false
      t.string :credential_fingerprint, null: false
      t.boolean :email_enqueue_pending, null: false, default: true
      t.timestamps
      t.index [ :user_id, :kind ], unique: true
      t.index [ :kind, :created_at ]
      t.index :id, where: "email_enqueue_pending = 1", name: "index_credential_links_awaiting_enqueue"
    end

    # The previous and replacement mail flows cannot complete one another's pending changes.
    reversible do |direction|
      direction.up { clear_pending_emails }
      direction.down { clear_pending_emails }
    end
  end

  private

  def clear_pending_emails
    execute "UPDATE users SET unconfirmed_email = NULL WHERE unconfirmed_email IS NOT NULL"
  end
end
