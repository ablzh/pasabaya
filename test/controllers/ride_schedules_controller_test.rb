require "test_helper"

class RideSchedulesControllerTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.zone.local(2026, 10, 8, 10)
    @driver = users(:one)
    sign_in_as @driver
    @origin = locations(:one)
    @destination = locations(:two)
    @params = { origin_id: @origin.id, destination_id: @destination.id, weekday_ids: [ "1", "2" ], departure_choice: "exact_time", exact_departure_time: "08:00", seats: 3 }
  end

  teardown { travel_back }

  test "the driver sees active passenger avatars and request counts and a passenger sees only their status" do
    post ride_posts_url, params: { ride_type: "regular", ride_post: @params, intent: "publish" }
    schedule = @driver.ride_schedules.last
    ride = schedule.ride_posts.first
    passenger = users(:two)
    passenger.avatar.attach(io: StringIO.new(Vips::Image.black(2, 2).pngsave_buffer), filename: "passenger.png", content_type: "image/png")
    Booking.create!(ride_post: ride, passenger: passenger, status: :accepted)
    other = User.create!(email_address: "waiting@example.test", password: "password", first_name: "Waiting", last_name: "Passenger")
    Booking.create!(ride_post: ride, passenger: other)
    get ride_schedule_url(schedule)
    assert_response :success
    assert_includes response.body, "1 passenger"
    assert_includes response.body, "1 request pending"
    assert_select "img[src*='passenger.png']"

    sign_in_as(other)
    get ride_schedule_url(schedule)
    assert_includes response.body, "Booking request pending"
    assert_not_includes response.body, "1 request pending"
    assert_select "img[src*='passenger.png']", count: 0
  end

  test "conversion prevents both publication paths while the series remains editable" do
    source = @driver.ride_posts.create!(status: :draft, origin: @origin, destination: @destination, seats: 3, departure_time: 1.day.from_now)
    post ride_posts_url, params: { ride_type: "regular", ride_post: @params.merge(source_ride_post_id: source.id), intent: "publish" }
    schedule = @driver.ride_schedules.find_by!(source_ride_post_id: source.id)
    patch publish_ride_post_url(source)
    assert source.reload.draft?
    patch ride_post_url(source), params: { ride_post: { notes: "New details" }, intent: "publish" }
    assert source.reload.draft?
    patch ride_schedule_url(schedule), params: { ride_schedule: { notes: "New schedule notes" } }
    assert_equal "New schedule notes", schedule.reload.notes
  end

  test "a hub-only draft requires a hub and remains private when corrected" do
    attributes = { visibility: "hub_only", notes: "Private" }
    post ride_posts_url, params: { ride_type: "regular", ride_post: attributes, intent: "draft" }
    assert_response :unprocessable_content
    assert_select "[aria-invalid=true], [role=alert]", minimum: 1
    post ride_posts_url, params: { ride_type: "regular", ride_post: attributes.merge(community_id: communities(:one).id), intent: "draft" }
    assert @driver.ride_schedules.last.draft?
  end

  test "publishing creates independent dates and search groups the schedule after filtering" do
    ride_posts(:one).update_columns(departure_date: Date.new(2026, 10, 30), departure_time: Time.zone.local(2026, 10, 30, 8))
    post ride_posts_url, params: { ride_type: "regular", ride_post: @params, intent: "publish" }
    schedule = @driver.ride_schedules.last
    assert_redirected_to schedule
    assert_equal 4, schedule.ride_posts.count
    get ride_posts_url(origin_id: locations(:one).id)
    assert_response :success
    assert_select "#ride_posts [id^='ride_post_']", count: 2
    assert_select "a[href='#{ride_schedule_path(schedule)}']", count: 1
    date = Date.new(2026, 10, 19)
    get ride_posts_url(origin_id: locations(:one).id, departure_date: date.to_s)
    assert_response :success
    assert_select "#ride_posts [id^='ride_post_']", count: 1
    assert_select "a[href='#{ride_post_path(schedule.ride_posts.find_by!(departure_date: date))}']", count: 1
    assert_equal 2, RidePost.popular_routes.find { |route| route[:origin].id == locations(:one).id }[:count]
  end

  test "schedule show page groups upcoming departures and displays agenda details" do
    post ride_posts_url, params: { ride_type: "regular", ride_post: @params, intent: "publish" }
    schedule = @driver.ride_schedules.last

    get ride_schedule_url(schedule)

    assert_response :success
    assert_select "h2", text: "Upcoming departures"
    schedule.ride_posts.each do |departure|
      assert_select "#ride_post_#{departure.id}" do
        assert_select "a[href='#{ride_post_path(departure)}']"
      end
    end
  end

  test "old undated draft conversion preserves the original and requires confirmation" do
    source = @driver.ride_posts.create!(status: :draft, origin: @origin, destination: @destination, seats: 3, notes: "Legacy flexible offer")
    get new_ride_post_url(ride_type: "regular", source_ride_post_id: source.id)
    assert_response :success
    assert_select "textarea", text: "Legacy flexible offer"
    post ride_posts_url, params: { ride_type: "regular", ride_post: @params.merge(source_ride_post_id: source.id), intent: "publish" }
    assert_response :see_other
    assert source.reload.draft?
    assert_nil source.departure_date
    assert_equal 1, RideSchedule.where(source_ride_post_id: source.id).count
    post ride_posts_url, params: { ride_type: "regular", ride_post: @params.merge(source_ride_post_id: source.id), intent: "publish" }
    assert_response :unprocessable_content
    assert_equal 1, RideSchedule.where(source_ride_post_id: source.id).count
  end

  test "a dated private draft converts without changing its history and the schedule stays editable" do
    source = @driver.ride_posts.create!(status: :draft, origin: @origin, destination: @destination, seats: 3, notes: "Legacy dated offer")
    source.update_columns(departure_date: Date.new(2026, 7, 2), departure_time: Time.zone.local(2026, 7, 2, 8))
    original = source.reload.attributes

    get new_ride_post_url(ride_type: "regular", source_ride_post_id: source.id)
    assert_response :success
    assert_select "textarea", text: source.notes

    post ride_posts_url, params: { ride_type: "regular", ride_post: @params.merge(source_ride_post_id: source.id, notes: source.notes), intent: "publish" }
    schedule = @driver.ride_schedules.find_by!(source_ride_post_id: source.id)
    assert_redirected_to schedule
    assert_equal original, source.reload.attributes

    patch ride_schedule_url(schedule), params: { ride_schedule: { notes: "Updated pickup details", departure_clock: "09:00" } }
    assert_redirected_to schedule
    assert_equal "Updated pickup details", schedule.reload.notes
    assert_equal "09:00", schedule.departure_clock
    assert_equal [ "Updated pickup details" ], schedule.ride_posts.pluck(:notes).uniq
    assert_equal [ 9 ], schedule.ride_posts.map { |ride| ride.departure_time.hour }.uniq
    assert_equal original, source.reload.attributes
  end

  test "invalid publication reports errors without creating partial departures" do
    assert_no_difference [ "RideSchedule.count", "RidePost.count" ] do
      post ride_posts_url, params: { ride_type: "regular", ride_post: @params.merge(weekday_ids: []), intent: "publish" }
    end
    assert_response :unprocessable_content
    assert_select "#ride_post_weekday_ids_error", text: /\S/
  end

  test "other users cannot change the schedule or convert another driver draft" do
    post ride_posts_url, params: { ride_type: "regular", ride_post: @params, intent: "publish" }
    schedule = @driver.ride_schedules.last
    sign_in_as users(:two)
    patch pause_ride_schedule_url(schedule)
    assert_response :not_found
    assert schedule.reload.active?
    get new_ride_post_url(ride_type: "regular", source_ride_post_id: ride_posts(:one).id)
    assert_response :not_found
  end

  test "restricted schedule and its departures do not leak through search or direct links" do
    sign_in_as users(:two)
    post ride_posts_url, params: { ride_type: "regular", ride_post: @params.merge(ladies_only: true), intent: "publish" }
    schedule = users(:two).ride_schedules.last
    sign_out
    get ride_schedule_url(schedule)
    assert_response :forbidden
    get ride_posts_url(origin_id: locations(:one).id)
    assert_response :success
    assert_select "a[href='#{ride_schedule_path(schedule)}']", count: 0
    get ride_post_url(schedule.ride_posts.first)
    assert_redirected_to ride_posts_url
    sign_in_as @driver
    post ride_post_bookings_url(schedule.ride_posts.first), params: { booking: {} }
    assert_not Booking.exists?(ride_post: schedule.ride_posts.first, passenger: @driver)
  end

  test "the nearest open departure is listed when an earlier date is manually closed" do
    post ride_posts_url, params: { ride_type: "regular", ride_post: @params, intent: "publish" }
    schedule = @driver.ride_schedules.last
    first = schedule.ride_posts.order(:departure_date).first
    RidePosts::CloseRequestsService.call(first, actor: @driver)
    get ride_posts_url(origin_id: @origin.id)
    assert_response :success
    assert_select "#ride_post_#{first.id}", count: 0
    assert_select "a[href='#{ride_schedule_path(schedule)}']", count: 1
  end

  test "popular routes count schedule exceptions on both routes without counting every date" do
    post ride_posts_url, params: { ride_type: "regular", ride_post: @params, intent: "publish" }
    schedule = @driver.ride_schedules.last
    first = schedule.ride_posts.order(:departure_date).first
    Bookings::CreateService.call(ride_post: first, passenger: users(:two))
    RideSchedules::ConfigureService.call(schedule: schedule, actor: @driver, attributes: { origin: @destination, destination: @origin })
    counts = RidePost.popular_routes.to_h { |route| [ [ route[:origin].id, route[:destination].id ], route[:count] ] }
    assert_equal 2, counts[[ @origin.id, @destination.id ]]
    assert_equal 2, counts[[ @destination.id, @origin.id ]]
  end
end
