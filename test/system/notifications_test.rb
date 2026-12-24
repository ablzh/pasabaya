require "application_system_test_case"

class NotificationsSystemTest < ApplicationSystemTestCase
  test "an open inbox keeps a canceled confirmation as neutral dated history" do
    passenger = users(:two)
    booking = bookings(:one)
    Bookings::AcceptService.call(booking, actor: users(:one))
    confirmation = booking.notifications.find_by!(event_name: "booking.accepted")
    confirmation.deliver!
    sign_in(passenger)
    visit notifications_path
    assert_selector "turbo-cable-stream-source[connected]", visible: :all
    assert_selector "#notification_#{confirmation.id}", text: /confirmed/i
    Bookings::CancelService.call(booking, actor: passenger)
    assert_selector "#notification_#{confirmation.id}", text: /later canceled/i
    assert_not confirmation.reload.read?
  end

  test "notification row and keyboard link open the target and mark it read" do
    page.current_window.resize_to(320, 844)
    sign_in(users(:one))
    notification = notifications(:one)
    target_path = ride_post_path(notification.notifiable.ride_post)
    %i[row keyboard].each do |interaction|
      notification.update_columns(read_at: nil)
      visit notifications_path
      assert_selector "#notification_#{notification.id}[data-unread-notification='true']"
      if interaction == :row
        find("#notification_#{notification.id}").click(x: 12, y: 12)
      else
        find("#notification_#{notification.id} a").execute_script("this.focus()")
        page.driver.browser.keyboard.type(:Enter)
      end
      assert_current_path target_path
      Prosopite.pause { assert notification.reload.read? }
    end
  end

  test "mark all read updates an open notification list and every count" do
    user = users(:one)
    sign_in(user)
    visit notifications_path
    assert_selector "turbo-cable-stream-source[connected]", visible: :all
    assert_selector "[data-unread-notification='true']"
    user.mark_all_notifications_as_read!
    assert_no_selector "[data-unread-notification='true']"
    assert_no_selector "[data-notification-count] span", visible: :all
  end

  test "first streamed notification replaces the empty state and updates unread badges" do
    user = users(:one)
    user.received_notifications.destroy_all
    sign_in(user)
    visit notifications_path
    assert_selector "#notifications_empty"
    assert_selector "turbo-cable-stream-source[connected]", visible: :all

    booking = Booking.create!(ride_post: ride_posts(:two), passenger: user, status: :accepted)
    notification = Notification.create!(recipient: user, actor: users(:two), notifiable: booking,
                                        event_name: "booking.accepted", delivery_key: "first_streamed_notification")
    notification.deliver!
    assert_selector "#notifications_list #notification_#{notification.id}"
    assert_no_selector "#notifications_empty"
    assert_selector "button[aria-label='Account menu'] [data-notification-count] span[aria-label='1 unread notification']", text: "1"
    assert_selector "#profile-content [data-notification-count] span[aria-label='1 unread notification']", text: "1", visible: :all

    notification.mark_as_read!
    assert_no_selector "[data-notification-count] span", visible: :all
  end
end
