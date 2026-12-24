class AddChatReviewRequiredToRidePosts < ActiveRecord::Migration[8.1]
  def change
    add_column :ride_posts, :chat_review_required, :boolean, default: false

    # NULL is a closed gate until the inventory classifies this legacy chat.
    reversible do |direction|
      direction.up do
        execute <<~SQL
          UPDATE ride_posts SET chat_review_required = NULL
          WHERE id IN (SELECT ride_post_id FROM chat_messages UNION SELECT ride_post_id FROM chat_read_states)
        SQL
      end
    end
  end
end
