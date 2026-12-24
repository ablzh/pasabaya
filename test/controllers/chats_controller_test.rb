require "test_helper"
require_relative "../test_helpers/request_profile"

class ChatsControllerTest < ActionDispatch::IntegrationTest
  include RequestProfile

  setup do
    @ride = ride_posts(:one)
    @driver = @ride.user
    @passenger = users(:two)
    bookings(:one).update_columns(status: Booking.statuses[:accepted])
  end

  test "chat candidates retain the last cancellation day and respect exact and Manila cutoffs" do
    travel_to Time.zone.local(2026, 12, 1, 8) do
      cutoff = 31.days.ago
      @ride.update_columns(departure_time: cutoff, departure_date: cutoff.to_date)
      assert_not_includes @driver.authorized_chat_rides, @ride
      @ride.update_columns(departure_time: cutoff + 1.second)
      assert_includes @driver.authorized_chat_rides, @ride

      @ride.update_columns(departure_choice: :morning, departure_time: nil)
      assert_includes @driver.authorized_chat_rides, @ride
      @ride.update_columns(departure_date: cutoff.to_date.yesterday)
      assert_not_includes @driver.authorized_chat_rides, @ride

      @ride.update_columns(status: :canceled, canceled_at: cutoff + 1.hour)
      assert_includes @driver.authorized_chat_rides, @ride
      @ride.update_columns(departure_choice: :exact_time, departure_time: cutoff - 2.hours)
      assert_includes @driver.authorized_chat_rides, @ride
      @ride.update_columns(canceled_at: cutoff)
      assert_not_includes @driver.authorized_chat_rides, @ride
      @ride.update_columns(canceled_at: cutoff + 22.hours)
      assert_not_includes @driver.authorized_chat_rides, @ride
      @ride.update_columns(departure_time: 1.day.ago, chat_review: :restricted)
      assert_empty @driver.authorized_chat_rides
    end
  end

  test "expired rides and their bookings never load into an empty inbox" do
    bookings(:one).update_columns(status: Booking.statuses[:pending])
    sign_in_as(@passenger)
    get chats_url
    samples = [ 20, 1980 ].map do |amount|
      insert_chat_rides(amount, 32.days.ago)
      profile_request(chats_url, "expired chats +#{amount}")
    end
    samples.each do |counts|
      assert_equal 0, counts["RidePost"]
      assert_equal 0, counts["Booking"]
    end
    assert_operator samples.last[:queries], :<=, samples.first[:queries] + 1
    assert_select "[data-conversation-unread]", count: 0
  end

  test "loading eligible conversations has a bounded query count" do
    sign_in_as(@passenger)
    get chats_url
    samples = [ 4, 45 ].map do |amount|
      insert_chat_rides(amount, 1.day.ago)
      profile_request(chats_url, "open chats +#{amount}")
    end
    assert_select "[data-conversation-unread]", count: 50
    assert_operator samples.last[:queries], :<=, samples.first[:queries] + 1
  end

  def insert_chat_rides(amount, departure)
    attributes = @ride.attributes.except("id").merge("departure_time" => departure,
      "departure_date" => departure.to_date, "status" => :completed)
    ids = RidePost.insert_all!(Array.new(amount) { attributes.dup }, returning: %w[id]).rows.flatten
    Booking.insert_all!(ids.map { |id| { ride_post_id: id, passenger_id: @passenger.id, status: :accepted, accepted_at: departure - 1.hour } })
  end

  test "incomplete drafts are excluded from the owner's conversations" do
    draft = @driver.ride_posts.create!(status: :draft)
    sign_in_as(@driver)

    get chats_url

    assert_response :success
    assert_select "a[href=?]", ride_post_path(draft, tab: "chat"), count: 0
    assert_select "a[href=?]", ride_post_path(@ride, tab: "chat"), count: 1
  end

  test "unbooked driver departures without confirmed passengers or messages are excluded from inbox" do
    unbooked_ride = @driver.ride_posts.create!(
      origin: locations(:one),
      destination: locations(:two),
      departure_date: 3.days.from_now.to_date,
      departure_choice: :flexible,
      seats: 3,
      remaining_seats: 3,
      status: :active
    )
    sign_in_as(@driver)

    get chats_url

    assert_response :success
    assert_select "a[href=?]", ride_post_path(unbooked_ride, tab: "chat"), count: 0
  end

  test "regular ride conversation displays departure details and regular badge" do
    schedule = @driver.ride_schedules.create!(
      origin: locations(:one),
      destination: locations(:two),
      weekdays_mask: 3,
      departure_choice: :flexible,
      seats: 3,
      status: :active
    )
    RidePost.where(id: @ride.id).update_all(ride_schedule_id: schedule.id, schedule_date: @ride.departure_date)
    @ride.reload
    sign_in_as(@driver)

    get chats_url

    assert_response :success
    assert_select "a[href=?]", ride_post_path(@ride, tab: "chat") do
      assert_select "span", text: "Regular"
      assert_includes response.body, @ride.departure_display
    end
  end

  test "participant sees route latest preview and discussion link" do
    @ride.chat_messages.create!(user: @driver, body: "Meet beside the library")
    sign_in_as(@passenger)

    get "/chats"

    assert_response :success
    assert_select "a[href=?]", ride_post_path(@ride, tab: "chat") do
      assert_select "p", text: "Meet beside the library"
      assert_select "time[datetime]"
      assert_select "h2", text: /#{@ride.origin.name}.*#{@ride.destination.name}/
    end
  end
  test "retained conversation is labeled read-only after the sending window" do
    @ride.chat_messages.create!(user: @driver, body: "Pickup confirmed")
    @ride.update_columns(departure_time: 2.days.ago, status: RidePost.statuses[:completed])
    sign_in_as(@passenger)

    get chats_url

    assert_select "a[href=?]", ride_post_path(@ride, tab: "chat") do
      assert_select "span", text: "Read-only"
      assert_select "p", text: "Pickup confirmed"
    end
  end

  test "nonparticipant has helpful empty state and guest must sign in" do
    bookings(:one).update_columns(status: Booking.statuses[:pending])
    ride_posts(:two).destroy!
    sign_in_as(@passenger)

    get chats_url
    assert_response :success
    assert_select "[data-conversation-unread]", count: 0
    assert_select "a[href=?]", ride_posts_path

    delete session_url
    get chats_url
    assert_redirected_to new_session_url
  end

  test "signed-in navigation links to chats" do
    sign_in_as(@passenger)
    get root_url
    assert_select "a[href=?]", chats_path
  end

  test "signed-in navigation shows unread conversation count" do
    @ride.chat_messages.create!(user: @driver, body: "Attention needed")
    sign_in_as(@passenger)
    get root_url

    assert_select "a[href=?]", chats_path do
      assert_select "span[data-chat-unread-count]", text: /1/
    end
  end

  test "inbox identifies unread conversations and clears indicator when read" do
    msg = @ride.chat_messages.create!(user: @driver, body: "Important pickup change")
    sign_in_as(@passenger)

    get chats_url
    assert_select "a[href=?][data-conversation-unread='true']", ride_post_path(@ride, tab: "chat")

    ChatReadState.mark_read!(user: @passenger, ride_post: @ride, message_id: msg.id)

    get chats_url
    assert_select "a[href=?][data-conversation-unread='false']", ride_post_path(@ride, tab: "chat")
  end

  test "sending a reply preserves unseen incoming messages until the latest message is read" do
    @ride.chat_messages.create!(user: @driver, body: "Unseen pickup change")
    sign_in_as(@passenger)

    post ride_post_chat_messages_url(@ride), params: { chat_message: { body: "Reply from older history" } }

    assert_equal 1, @passenger.unread_chats_count
    get chats_url
    assert_select "a[href=?][data-conversation-unread='true']", ride_post_path(@ride, tab: "chat") do
      assert_select "p", text: "Reply from older history"
    end

    ChatReadState.mark_read!(user: @passenger, ride_post: @ride, message_id: @ride.chat_messages.last.id)
    assert_equal 0, @passenger.unread_chats_count
  end

  test "inbox and direct navigation hide previews when participation or audience access is lost" do
    @ride.chat_messages.create!(user: @driver, body: "Private rendezvous")
    sign_in_as(@passenger)

    [ :pending, :declined, :canceled ].each do |status|
      bookings(:one).update_columns(status: Booking.statuses[status])
      get chats_url
      assert_not_includes response.body, "Private rendezvous"
      get ride_post_url(@ride, tab: "chat")
      assert_not_includes response.body, "Private rendezvous"
    end

    bookings(:one).update_columns(status: Booking.statuses[:accepted])
    @ride.update_columns(visibility: RidePost.visibilities[:hub_only], community_id: communities(:two).id)
    community_memberships(:two).update_columns(revoked_at: Time.current)
    get chats_url
    assert_not_includes response.body, "Private rendezvous"
    get ride_post_url(@ride, tab: "chat")
    assert_redirected_to ride_posts_url

    @ride.update_columns(visibility: RidePost.visibilities[:public_ride])
    @passenger.update_columns(banned_at: Time.current)
    get chats_url
    assert_not_includes response.body, "Private rendezvous"
    get ride_post_url(@ride, tab: "chat")
    assert_not_includes response.body, "Private rendezvous"
  end

  test "latest message refreshes preview and moves conversation to top" do
    ride_posts(:two).destroy!
    other = @ride.dup
    other.save!
    Booking.create!(ride_post: other, passenger: @passenger, status: :accepted)
    travel_to 2.minutes.ago do
      @ride.chat_messages.create!(user: @driver, body: "Older pickup")
    end
    travel_to 1.minute.ago do
      other.chat_messages.create!(user: @driver, body: "Recent pickup")
    end
    sign_in_as(@passenger)
    get chats_url
    assert_select "a[href*='tab=chat']" do |entries|
      assert_equal ride_post_path(other, tab: "chat"), entries.first["href"]
    end

    post ride_post_chat_messages_url(@ride), params: { chat_message: { body: "Updated pickup" } }
    get chats_url
    assert_select "a[href*='tab=chat']" do |entries|
      assert_equal ride_post_path(@ride, tab: "chat"), entries.first["href"]
      assert_includes entries.first.text, "Updated pickup"
    end
    assert_not_includes response.body, "Older pickup"
  end

  test "inbox query count stays constant as accessible public and hub conversations grow" do
    @ride.chat_messages.create!(user: @driver, body: "First pickup")
    sign_in_as(@passenger)
    get chats_url
    baseline = inbox_query_count

    Prosopite.pause do
      4.times do |index|
        ride = @ride.dup
        ride.save!
        Booking.create!(ride_post: ride, passenger: @passenger, status: :accepted)
        ride.chat_messages.create!(user: @driver, body: "Pickup #{index}")
        ride.update_columns(visibility: RidePost.visibilities[:hub_only], community_id: communities(:two).id) if index.even?
      end
    end

    assert_equal baseline, inbox_query_count
    assert_select "a[href*='tab=chat']", count: 5
  end

  test "inbox excludes expired conversations" do
    @ride.chat_messages.create!(user: @driver, body: "Old chat before expiry")
    @ride.update_columns(departure_time: 35.days.ago)
    sign_in_as(@passenger)

    get chats_url

    assert_response :success
    assert_select "a[href=?]", ride_post_path(@ride, tab: "chat"), 0
    assert_not_includes response.body, "Old chat before expiry"
  end

  test "inbox displays canceled trip with revised deadlines and preserves coordination access" do
    @ride.chat_messages.create!(user: @driver, body: "Trip update")
    RidePosts::CancelService.call(@ride, actor: @driver)
    @ride.reload
    sign_in_as(@passenger)

    get chats_url

    assert_response :success
    deadline = @ride.chat_messaging_closes_at.in_time_zone("Asia/Manila").strftime("%b %d, %Y at %I:%M %p")
    assert_select "a[href=?]", ride_post_path(@ride, tab: "chat") do |links|
      assert_select "span", text: "Canceled"
      assert_includes links.first.text, deadline
    end
  end

  private

  def inbox_query_count
    count = 0
    subscriber = ->(_name, _start, _finish, _id, payload) do
      count += 1 if payload[:sql].match?(/\ASELECT/i) && payload[:name] != "SCHEMA"
    end
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { get chats_url }
    count
  end
end
