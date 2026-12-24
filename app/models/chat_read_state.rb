# frozen_string_literal: true

class ChatReadState < ApplicationRecord
  belongs_to :user
  belongs_to :ride_post

  validates :user_id, presence: true
  validates :ride_post_id, presence: true, uniqueness: { scope: :user_id }
  validates :last_read_message_id, numericality: { only_integer: true, greater_than_or_equal_to: 0 }

  def self.mark_read!(user:, ride_post:, message_id:)
    return false unless message_id.to_s.match?(/\A[1-9]\d*\z/)

    transaction do
      ride = RidePost.lock.find_by(id: ride_post.id)
      reader = User.lock.find_by(id: user.id)
      next false unless ride&.user_authorized_for_chat?(reader)
      next false unless ride.chat_messages.exists?(id: message_id)

      insert_all([ { user_id: reader.id, ride_post_id: ride.id, last_read_message_id: 0 } ], unique_by: [ :user_id, :ride_post_id ])
      changed = where(user_id: reader.id, ride_post_id: ride.id)
                .where("last_read_message_id < ?", message_id.to_i)
                .update_all(last_read_message_id: message_id, updated_at: Time.current)
      if changed.positive?
        ActiveRecord.after_all_transactions_commit do
          broadcast_unread_count_for(reader)
          Turbo::StreamsChannel.broadcast_refresh_to([ reader, :chats ])
        rescue StandardError => error
          Rails.logger.warn("Chat read broadcast failed ride_post_id=#{ride.id} error=#{error.class.name}")
        end
      end
      changed.positive?
    end
  end

  def self.broadcast_unread_count_for(user)
    count = user.unread_chats_count
    Turbo::StreamsChannel.broadcast_update_to(
      [ user, :notifications ],
      targets: "[data-chat-unread-count]",
      partial: "chats/unread_badge",
      locals: { count: count }
    )
  end
end
