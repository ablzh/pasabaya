class ChatsController < ApplicationController
  def index
    user = Current.user
    @rides = user.authorized_chat_rides(includes: [ :origin, :destination, :bookings, :ride_schedule ])
    @latest_messages = ChatMessage.latest_for_rides(@rides.map(&:id))
                                 .index_by(&:ride_post_id)
    @unread_ride_ids = user.unread_chat_ride_ids(rides: @rides).to_set
    @current_unread_chats_count = @unread_ride_ids.size
    @rides.sort_by! { |ride| [ @latest_messages[ride.id]&.created_at || ride.created_at, ride.id ] }.reverse!
  end
end
