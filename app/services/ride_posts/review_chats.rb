# frozen_string_literal: true

module RidePosts
  class ReviewChats
    def self.call(output: $stdout)
      checked = restricted = 0
      RidePost.where(chat_review: [ :unclassified, :restricted ]).find_in_batches do |rides|
        ids = rides.map(&:id)
        first_messages = ChatMessage.where(ride_post_id: ids).group(:ride_post_id).minimum(:created_at)
        history = Booking.where(ride_post_id: ids).order(:accepted_at)
          .pluck(:ride_post_id, :accepted_at, :canceled_at, :status).group_by(&:first)
        rides.each do |ride|
          checked += 1
          reason = restriction(ride, first_messages[ride.id], history.fetch(ride.id, []))
          # Only classify records marked by the migration. A later pass cannot
          # clear a hold or reverse a human decision.
          if ride.chat_review_unclassified?
            RidePost.where(id: ride.id, chat_review: :unclassified).update_all(chat_review: reason ? :restricted : :cleared)
          end
          next unless reason || ride.chat_review_restricted?

          restricted += 1
          output.puts "ride_post_id=#{ride.id} reason=#{reason || :manual_review}"
        end
      end
      output.puts "Chat inventory checked=#{checked} restricted=#{restricted}"
    end

    def self.restriction(ride, first_message, history)
      return :missing_deadline if !ride.chat_history_unavailable_at || (ride.canceled? && !ride.canceled_at)
      return :missing_acceptance if history.any? { |_, start, _, status| status == "accepted" && !start }

      periods = history.select { |_, start| start }
      return :missing_acceptance if periods.empty? || !first_message || periods.first[1] > first_message

      # An uninterrupted union of overlapping acceptances protects one journey.
      covered_until = nil
      periods.each do |_, start, finish, status|
        return :participation_gap if covered_until && start > covered_until
        return :missing_acceptance if status != "accepted" && (!finish || finish < start)
        return if status == "accepted"

        covered_until = [ covered_until, finish ].compact.max
      end
      return if ride.canceled? && covered_until >= ride.canceled_at

      :participation_gap
    end
    private_class_method :restriction
  end
end
