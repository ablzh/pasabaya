module RideSchedules
  class MaterializeService
    def self.call(schedule)
      schedule.with_lock do
        return unless schedule.active?
        ActiveRecord::Associations::Preloader.new(records: [ schedule ], associations: [ :user, :origin, :destination, :community ]).call
        unless schedule.driver_eligible?
          TransitionService.call(schedule: schedule, actor: schedule.user, action: :pause)
          return
        end

        preload_memberships(schedule)
        dates = schedule.generation_dates
        occupied = schedule.ride_posts.where(schedule_date: dates).pluck(:schedule_date).to_set
        dates.each do |date|
          next if occupied.include?(date)

          attributes = schedule.ride_attributes(date)
          candidate = schedule.ride_posts.build(attributes.merge(schedule_date: date, user: schedule.user, origin: schedule.origin, destination: schedule.destination, community: schedule.community))
          next if candidate.booking_cutoff_at <= Time.current

          candidate.save!(context: [ :create, :schedule_generation ])
        end
      end
    end

    def self.preload_memberships(schedule)
      return unless schedule.hub_only?

      ActiveRecord::Associations::Preloader.new(records: [ schedule.user ], associations: :community_memberships).call
    end
    private_class_method :preload_memberships

    # Only an explicit series edit can change existing departures. ConfigureService
    # holds the writer lock and supplies the original template, even while paused.
    def self.reconcile(schedule, previous)
      rides = schedule.ride_posts.where(status: [ :active, :fulfilled ], requests_closed_at: nil, schedule_exception: false)
        .before_booking_cutoff.where.not(id: RidePost.with_journey_history.select(:id))
        .where.not(id: Booking.active.select(:ride_post_id)).to_a
      return if rides.empty?

      ActiveRecord::Associations::Preloader.new(records: [ schedule ], associations: [ :user, :origin, :destination, :community ]).call
      preload_memberships(schedule)
      ActiveRecord::Associations::Preloader.new(records: rides, associations: :bookings, scope: Booking.active).call
      cancellations = []
      exceptions = []
      rides.each do |ride|
        date = ride.schedule_date
        original = previous.ride_attributes(date).except(:status, :remaining_seats).stringify_keys
        if !previous.includes_date?(date) || ride.attributes.slice(*original.keys) != original
          exceptions << ride.id
          next
        end
        unless schedule.includes_date?(date)
          cancellations << ride.id
          next
        end

        changes = schedule.ride_attributes(date).except(:status, :remaining_seats)
        ride.assign_attributes(changes.merge(user: schedule.user, origin: schedule.origin,
          destination: schedule.destination, community: schedule.community))
        if ride.booking_cutoff_at <= Time.current
          cancellations << ride.id
        elsif ride.changed?
          ride.save!(context: [ :update, :schedule_generation ])
        end
      end
      RidePost.where(id: exceptions).update_all(schedule_exception: true) if exceptions.any?
      RidePosts::CancelService.call_many(RidePost.where(id: cancellations), actor: schedule.user) if cancellations.any?
    end
  end
end
