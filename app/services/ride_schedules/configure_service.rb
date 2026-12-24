module RideSchedules
  class ConfigureService
    class Error < StandardError; end

    def self.call(schedule:, actor:, attributes:)
      RideSchedule.transaction do
        schedule.lock! if schedule.persisted?
        raise Error, "Only the driver can edit this schedule" unless schedule.user_id == actor.id
        raise Error, "An ended schedule cannot be changed" if schedule.archived?

        owner = User.lock.find(actor.id)
        raise Error, "This account cannot change schedules" if owner.access_blocked?

        previous = schedule.dup if schedule.persisted? && !schedule.draft?
        schedule.assign_attributes(attributes)
        schedule.user = owner if schedule.user_id == owner.id
        raise Error, "The schedule must belong to its driver" unless schedule.user_id == actor.id
        if schedule.source_ride_post_id.present?
          source = owner.ride_posts.lock.find(schedule.source_ride_post_id)
          raise Error, "Only a private draft without bookings can be converted" unless source.draft? && source.bookings.empty?
        end
        schedule.save!
        MaterializeService.reconcile(schedule, previous) if previous
        MaterializeService.call(schedule)
        schedule
      end
    end
  end
end
