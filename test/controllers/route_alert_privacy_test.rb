require "test_helper"
require_relative "../test_helpers/request_profile"

class RouteAlertPrivacyTest < ActionDispatch::IntegrationTest
  include RequestProfile

  include ActionCable::TestHelper

  test "five and fifty eligible alerts take the same number of queries" do
    passenger = users(:two)
    sign_in_as(passenger)
    get notifications_url
    samples = [ 5, 45 ].map do |amount|
      add_alerts(passenger, amount)
      profile_request(notifications_url, "alerts #{passenger.received_notifications.count}")[:queries]
    end
    assert_select "#notifications_list [data-route-alert-id]", count: 50
    assert_operator samples.last, :<=, samples.first + 1
  end

  test "visibility precedes the page limit, unread count and read-all snapshot" do
    passenger = users(:two)
    sign_in_as(passenger)
    available = add_alerts(passenger, 51)
    hidden = add_alerts(passenger, 50)
    RidePost.where(id: hidden).update_all(requests_closed_at: Time.current)
    get notifications_url
    assert_select "#notifications_list .notification", count: 50
    assert_select "#account-notification-count", text: "51"
    blocked = passenger.received_notifications.find_by!(notifiable_id: hidden.last)
    get notification_url(blocked)
    assert_redirected_to ride_posts_url
    patch mark_all_as_read_notifications_url
    assert_not blocked.reload.read?
    assert_equal 0, passenger.received_notifications.where(notifiable_id: available).unread.count
    get notifications_url
    assert_select "#account-notification-count span", count: 0
    RidePost.where(id: hidden).update_all(requests_closed_at: nil)
    get notifications_url
    assert_select "#notification_#{blocked.id}"
    assert_select "#account-notification-count", text: "50"
  end

  def add_alerts(passenger, amount)
    ride = ride_posts(:one)
    ids = RidePost.insert_all!(Array.new(amount) { ride.attributes.except("id") }, returning: %w[id]).rows.flatten
    rows = ids.map do |id|
      { ride_post_id: id, origin_id: ride.origin_id, destination_id: ride.destination_id, user_id: passenger.id, status: :fulfilled }
    end
    subscriptions = RouteSubscription.insert_all!(rows, returning: %w[id ride_post_id]).rows
    events = subscriptions.map do |subscription_id, ride_id|
      { recipient_id: passenger.id, notifiable_type: "RidePost", notifiable_id: ride_id, event_name: "route.alert",
        delivery_status: :delivered, route_subscription_id: subscription_id, delivery_key: "sample:#{subscription_id}" }
    end
    Notification.insert_all!(events)
    ids
  end

  test "revoked hub access hides previously delivered route details" do
    bookings(:one).destroy!
    passenger = users(:two)
    driver = users(:one)
    CommunityMembership.create!(user: driver, community: communities(:two), institutional_email: "driver@up.edu.ph", verified_at: Time.current)
    ride = ride_posts(:one)
    ride.update_columns(visibility: RidePost.visibilities[:hub_only], community_id: communities(:two).id)
    RouteSubscription.create!(user: passenger, origin_id: ride.origin_id, destination_id: ride.destination_id)
    RouteSubscriptions::MatchService.call(ride)
    notification = Notification.find_by!(event_name: "route.alert", recipient: passenger)
    notification.deliver!
    community_memberships(:two).update_columns(revoked_at: Time.current)
    sign_in_as(passenger)

    get notifications_url
    assert_select "#notification_#{notification.id}", count: 0
    assert_not_includes response.body, "matching ride from Manila"
    get notification_url(notification)
    assert_redirected_to ride_posts_url
    assert_no_emails { notification.deliver! }
    assert notification.reload.delivered?
  end
end
