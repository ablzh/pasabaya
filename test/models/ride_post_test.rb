require "test_helper"

class RidePostTest < ActiveSupport::TestCase
  %i[departure_time departure_choice route audience].each do |field|
    test "first acceptance fixes #{field} after withdrawal even without chat" do
      ride = ride_posts(:one)
      booking = bookings(:one)
      Bookings::AcceptService.call(booking, actor: ride.user)
      Bookings::CancelService.call(booking, actor: booking.passenger)
      assert_equal ride.seats, ride.reload.remaining_seats
      original_time = ride.departure_time
      changes = {
        departure_time: { departure_time: 4.days.from_now },
        departure_choice: { departure_choice: :morning },
        route: { origin_id: ride.destination_id, destination_id: ride.origin_id },
        audience: { visibility: :hub_only, community: communities(:one) }
      }
      assert_not ride.update(changes.fetch(field))
      assert ride.errors.of_kind?(:base, :historical_trip_locked)
      assert ride.reload.update(notes: "Meet at the kiosk")
      assert_equal original_time, ride.departure_time
    end
  end

  [
    [ "open", {}, true ],
    [ "closed", { requests_closed_at: Time.utc(2026, 10, 21, 2) }, false ],
    [ "no seats", { remaining_seats: 0 }, false ],
    [ "fulfilled", { status: :fulfilled }, false ],
    [ "at departure", { departure_time: Time.utc(2026, 10, 21, 2) }, false ],
    [ "departed", { departure_time: Time.utc(2026, 10, 21, 1) }, false ],
    [ "draft", { status: :draft }, false ]
  ].each do |name, changes, expected|
    test "discovery and booking admission agree for an offer that is #{name}" do
      travel_to Time.zone.local(2026, 10, 21, 10) do
        ride = ride_posts(:one)
        baseline = { status: :active, remaining_seats: 3, requests_closed_at: nil,
          departure_choice: :exact_time, departure_date: Date.current, departure_time: 2.hours.from_now }
        ride.update_columns(baseline.merge(changes))
        assert_equal expected, ride.reload.bookable?, name
        assert_equal expected, RidePost.accepting_requests.exists?(ride.id), name
      end
    end
  end

  test "discovery and booking admission agree at approximate departure cutoff" do
    ride = ride_posts(:one)
    ride.update_columns(departure_choice: :morning, departure_date: Date.current, departure_time: nil)
    cutoff = ride.booking_cutoff_at

    travel_to cutoff - 1.second do
      assert ride.reload.bookable?
      assert RidePost.accepting_requests.exists?(ride.id)
    end
    travel_to cutoff, with_usec: true do
      assert_not ride.reload.bookable?
      assert_not RidePost.accepting_requests.exists?(ride.id)
    end
    travel_to cutoff + 1.second do
      assert_not ride.reload.bookable?
      assert_not RidePost.accepting_requests.exists?(ride.id)
    end
  end

  test "driver audience eligibility agrees between discovery and booking before cleanup" do
    ride = ride_posts(:one)
    driver = ride.user
    membership = community_memberships(:one)
    ride.update!(visibility: :hub_only, community_id: membership.community_id)
    assert ride.reload.bookable?
    assert RidePost.accepting_requests.exists?(ride.id)

    membership.update_columns(expires_at: Time.current)
    assert_not ride.reload.bookable?
    assert_not RidePost.accepting_requests.exists?(ride.id)

    ride.update_columns(visibility: :public_ride, ladies_only: true)
    driver.update_columns(gender: :female)
    assert ride.reload.bookable?
    assert RidePost.accepting_requests.exists?(ride.id)

    driver.update_columns(gender: :male)
    assert_not ride.reload.bookable?
    assert_not RidePost.accepting_requests.exists?(ride.id)
  end

  test "unchanged historical long notes survive cancellation and automatic completion" do
    original = "Historical trip details " * 30
    canceled = ride_posts(:one)
    canceled.update_columns(notes: original)
    RidePosts::CancelService.call(canceled, actor: canceled.user)
    assert canceled.reload.canceled?
    assert_equal original, canceled.notes

    completed = ride_posts(:two)
    completed.update_columns(notes: original, departure_time: 25.hours.ago)
    TripAuditJob.perform_now(completed.id)
    assert completed.reload.completed?
    assert_equal original, completed.notes
  end

  test "new and changed notes preserve the full description" do
    ride = ride_posts(:one).dup
    original = "Detailed pickup and luggage information. " * 30
    ride.update!(notes: original)
    assert_equal original, ride.reload.notes

    updated = original + "Additional passenger preferences. " * 30
    ride.update!(notes: updated)
    assert_equal updated, ride.reload.notes
  end

  test "sold out offers preserve positive capacity" do
    ride = ride_posts(:one)
    ride.remaining_seats = 0
    assert ride.save
    assert ride.full?
    assert_not ride.bookable?
  end

  [ -1, 4 ].each do |inventory|
    test "remaining inventory #{inventory} is rejected by the model and database" do
      ride = ride_posts(:one)
      ride.remaining_seats = inventory
      assert_not ride.valid?
      assert_raises(ActiveRecord::StatementInvalid) { ride.update_columns(remaining_seats: inventory) }
    end
  end

  test "total offered seats must remain positive and present" do
    ride = ride_posts(:one)
    ride.seats = 0
    assert_not ride.valid?
    assert_raises(ActiveRecord::StatementInvalid) { ride.update_columns(seats: 0) }
    assert_raises(ActiveRecord::StatementInvalid) { ride.update_columns(seats: nil) }
  end

  test "publishing requires distinct route future exact departure and available passenger seats" do
    ride = RidePost.new(user: users(:one), origin_id: ride_posts(:one).origin_id,
                        destination_id: ride_posts(:one).origin_id,
                        status: :active, seats: 3, remaining_seats: 0, departure_time: 1.hour.ago)
    assert_not ride.valid?
    assert ride.errors[:destination].present?
    assert ride.errors[:departure_time].present?
    assert ride.errors[:remaining_seats].present?
    ride.destination_id = ride_posts(:one).destination_id
    ride.departure_time = 1.day.from_now
    ride.remaining_seats = 3
    assert ride.valid?, ride.errors.full_messages.to_sentence
  end

  test "an incomplete private draft can be saved but cannot publish without route departure and seats" do
    ride = RidePost.new(user: users(:one), status: :draft)
    assert ride.save, ride.errors.full_messages.to_sentence
    assert_not ride.bookable?
    ride.status = :active
    assert_not ride.save
    assert ride.errors[:origin].present?
    assert ride.errors[:destination].present?
    assert ride.errors[:departure_time].present?
    assert ride.errors[:seats].present?
  end

  test "invalid if departure time is in the past on creation or schedule change" do
    ride_post = ride_posts(:one)
    ride_post.departure_time = 1.hour.ago

    assert_not ride_post.valid?
    assert ride_post.errors.of_kind?(:departure_time, :past_time)
  end

  test "historical ride remains updateable if departure time is not changed" do
    ride = ride_posts(:one)
    ride.update_columns(departure_time: 2.days.ago)

    ride.reload
    ride.notes = "Updated historical coordination notes"
    assert ride.valid?
    assert ride.save
  end

  test "locks attributes when accepted bookings exist" do
    ride = ride_posts(:one)
    booking = bookings(:one)
    booking.update_columns(status: Booking.statuses[:accepted])

    # Notes can still be updated
    ride.notes = "Pickup point updated"
    assert ride.valid?

    # Schedule cannot be updated
    ride.departure_time = 3.days.from_now
    assert_not ride.valid?
    assert ride.errors.of_kind?(:base, :accepted_bookings_locked)
  end

  test "cannot manually modify remaining_seats while accepted bookings exist" do
    ride = ride_posts(:one)
    booking = bookings(:one)
    booking.update_columns(status: Booking.statuses[:accepted])
    ride.update_columns(remaining_seats: ride.seats - 1)

    # Driver attempts to reset remaining_seats back to full capacity
    ride.remaining_seats = ride.seats
    assert_not ride.valid?
    assert ride.errors.of_kind?(:remaining_seats, :exceeds_capacity)
    assert_includes ride.errors.details[:remaining_seats], { error: :exceeds_capacity, count: 2 }
  end

  test "draft offers require ownership to view" do
    ride = ride_posts(:one)
    ride.update_columns(status: RidePost.statuses[:draft])

    driver = ride.user
    other_user = users(:two)

    assert ride.authorized_viewer?(driver)
    assert_not ride.authorized_viewer?(other_user)
    assert_not ride.authorized_viewer?(nil)
  end

  test "frozen driver can cancel their ride" do
    ride = ride_posts(:one)
    driver = ride.user
    driver.update_columns(booking_freeze_until: 7.days.from_now)

    assert driver.booking_frozen?
    assert_not driver.eligible_for_offering?

    # Canceling the ride should succeed without RecordInvalid
    assert_nothing_raised do
      RidePosts::CancelService.call(ride, actor: driver)
    end
    assert ride.reload.canceled?
  end

  test "passenger can cancel booking and restore seats even if driver is frozen" do
    ride = ride_posts(:one)
    driver = ride.user
    booking = bookings(:one)
    booking.update_columns(status: Booking.statuses[:accepted])
    ride.update_columns(remaining_seats: ride.seats - 1, status: RidePost.statuses[:fulfilled])

    # Driver becomes frozen
    driver.update_columns(booking_freeze_until: 7.days.from_now)

    # Passenger cancels booking
    assert_nothing_raised do
      Bookings::CancelService.call(booking, actor: booking.passenger)
    end

    assert booking.reload.canceled?
    assert_equal ride.seats, ride.reload.remaining_seats
    assert ride.active?
  end

  test "deleting ride with accepted bookings is prohibited and directs to cancellation" do
    ride = ride_posts(:one)
    booking = bookings(:one)
    booking.update_columns(status: Booking.statuses[:accepted])

    assert_no_difference "RidePost.count" do
      assert_not ride.destroy
    end

    assert ride.errors.of_kind?(:base, :accepted_bookings)
  end

  test "deleting ride with trip reviews is restricted" do
    ride = ride_posts(:one)
    booking = bookings(:one)
    booking.update_columns(status: Booking.statuses[:accepted])
    ride.update_columns(departure_time: 2.hours.ago)

    TripReview.create!(
      ride_post: ride,
      reporter: ride.user,
      reported_user: booking.passenger,
      outcome: :completed
    )

    assert_not ride.destroy
    assert ride.errors.of_kind?(:base, :review_history)
  end

  test "departed ride with historical participation cannot be deleted or have route/schedule edited after cancellation" do
    ride = ride_posts(:one)
    booking = bookings(:one)
    booking.update_columns(status: Booking.statuses[:accepted], accepted_at: 3.hours.ago)
    ride.update_columns(departure_time: 2.hours.ago)

    # Cancel whole trip post-departure
    RidePosts::CancelService.call(ride, actor: ride.user)
    assert ride.reload.canceled?
    assert booking.reload.canceled?

    # Verify review eligibility is retained for both driver and passenger
    assert ride.reviewable_by?(ride.user)
    assert ride.reviewable_by?(booking.passenger)

    # Route changes must fail
    other_location = locations(:one)
    ride.destination = other_location
    assert_not ride.save
    assert ride.errors.of_kind?(:base, :historical_trip_locked)

    # Schedule changes to move trip to the future must fail
    ride.reload
    ride.departure_time = 1.day.from_now
    assert_not ride.save
    assert ride.errors.of_kind?(:base, :historical_trip_locked)

    # Hard deletion must fail and preserve records
    ride.reload
    assert_no_difference "RidePost.count" do
      assert_not ride.destroy
    end
    assert ride.errors.of_kind?(:base, :historical_participation)

    # Booking must still exist and be intact
    assert Booking.exists?(booking.id)
    assert booking.reload.historical_reviewable?
  end

  test "unmatched drafts and pre-departure canceled rides retain normal edit and delete behavior" do
    draft = RidePost.create!(
      user: users(:one),
      origin: locations(:one),
      destination: locations(:two),
      seats: 3,
      status: :draft
    )
    assert draft.destroy

    # Pre-departure canceled ride without historical participation
    future_ride = RidePost.create!(
      user: users(:one),
      origin: locations(:one),
      destination: locations(:two),
      seats: 3,
      departure_time: 2.days.from_now,
      remaining_seats: 3,
      status: :active
    )
    RidePosts::CancelService.call(future_ride, actor: users(:one))
    assert future_ride.reload.canceled?
    assert future_ride.destroy
  end

  test "filter_by_departure_date returns rides departing on target day" do
    target_date = 2.days.from_now.to_date
    ride_matching = ride_posts(:one)
    ride_matching.update_columns(departure_date: target_date, departure_time: target_date.to_time + 10.hours)

    ride_other = ride_posts(:two)
    ride_other.update_columns(departure_date: target_date + 3.days, departure_time: (target_date + 3.days).to_time)

    results = RidePost.filter_by_departure_date(target_date.to_s)
    assert_includes results, ride_matching
    assert_not_includes results, ride_other
  end

  test "approximate departure sets booking cutoff to end of day in Asia/Manila and keeps departure_time nil" do
    ride = RidePost.create!(
      user: users(:one),
      origin: locations(:one),
      destination: locations(:two),
      seats: 3,
      departure_date: Date.current + 2.days,
      departure_choice: :morning,
      status: :active
    )

    assert_nil ride.departure_time
    assert_equal (Date.current + 2.days).in_time_zone("Asia/Manila").end_of_day, ride.booking_cutoff_at
    assert_equal ride.booking_cutoff_at + 24.hours, ride.automatic_completion_at
    assert ride.bookable?
  end

  test "approximate ride requests and acceptance remain open on departure date even after named period passed" do
    target_date = Date.current
    ride = RidePost.create!(
      user: users(:one),
      origin: locations(:one),
      destination: locations(:two),
      seats: 3,
      departure_date: target_date,
      departure_choice: :morning,
      status: :active
    )

    # 2:00 PM is after morning (06:00-12:00), but on the departure date
    travel_to target_date.in_time_zone("Asia/Manila").change(hour: 14, min: 0) do
      assert ride.bookable?
      booking = Booking.create!(ride_post: ride, passenger: users(:two), status: :pending)
      assert booking.persisted?
      assert_nothing_raised do
        Bookings::AcceptService.call(booking, actor: users(:one))
      end
      assert booking.reload.accepted?
    end
  end

  test "exact time booking closes at specified departure time" do
    departure = 2.hours.from_now.change(usec: 0)
    ride = RidePost.create!(
      user: users(:one),
      origin: locations(:one),
      destination: locations(:two),
      seats: 3,
      departure_date: departure.to_date,
      departure_choice: :exact_time,
      departure_time: departure,
      status: :active
    )

    assert_equal departure, ride.reload.booking_cutoff_at
    assert ride.bookable?

    travel_to departure - 1.second do
      assert ride.bookable?
    end

    travel_to departure do
      assert_not ride.bookable?
    end
  end

  test "locked schedule attributes cannot be edited when accepted bookings exist" do
    ride = RidePost.create!(
      user: users(:one),
      origin: locations(:one),
      destination: locations(:two),
      seats: 3,
      departure_date: Date.current + 2.days,
      departure_choice: :afternoon,
      status: :active
    )
    Booking.create!(ride_post: ride, passenger: users(:two), status: :accepted)

    ride.departure_choice = :evening
    assert_not ride.valid?
    assert ride.errors.of_kind?(:base, :accepted_bookings_locked)

    ride.reload
    ride.departure_date = Date.current + 3.days
    assert_not ride.valid?
    assert ride.errors.of_kind?(:base, :accepted_bookings_locked)
  end

  test "review eligibility for approximate vs exact departure" do
    target_date = Date.tomorrow
    approx_ride = RidePost.create!(
      user: users(:one),
      origin: locations(:one),
      destination: locations(:two),
      seats: 3,
      departure_date: target_date,
      departure_choice: :morning,
      status: :active
    )

    exact_time = target_date.in_time_zone("Asia/Manila").change(hour: 10, min: 0)
    exact_ride = RidePost.create!(
      user: users(:one),
      origin: locations(:one),
      destination: locations(:two),
      seats: 3,
      departure_date: target_date,
      departure_choice: :exact_time,
      departure_time: exact_time,
      status: :active
    )

    # During the departure date at 14:00:
    travel_to target_date.in_time_zone("Asia/Manila").change(hour: 14, min: 0) do
      # Exact ride departed at 10:00 -> reviewable!
      assert exact_ride.reviewable_trip?
      # Approximate ride is still within the departure date -> NOT reviewable until date ends!
      assert_not approx_ride.reviewable_trip?
    end

    # The next day at 00:01:
    travel_to (target_date + 1.day).in_time_zone("Asia/Manila").change(hour: 0, min: 1) do
      assert approx_ride.reviewable_trip?
    end
  end
end
