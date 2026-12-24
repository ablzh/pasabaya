# frozen_string_literal: true

require "test_helper"

class NotificationTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper
  setup do
    ActionMailer::Base.deliveries.clear
    @user = users(:one)
    @ride = ride_posts(:one)
  end

  test "cancel before delivery retires both queued booking events without sending email" do
    booking = bookings(:one)
    Bookings::AcceptService.call(booking, actor: @user)
    confirmation = booking.notifications.find_by!(event_name: "booking.accepted")
    RidePosts::CancelService.call(@ride, actor: @user)
    assert_no_emails do
      NotificationDeliveryJob.perform_now(confirmation.id)
      NotificationDeliveryJob.perform_now(notifications(:one).id)
    end
    assert confirmation.reload.retired?
    assert notifications(:one).reload.retired?
  end

  test "a delivered last seat stays dated history after cancellation and rebooking" do
    booking = bookings(:one)
    @ride.update!(seats: 1)
    Bookings::AcceptService.call(booking, actor: @user)
    confirmation = booking.notifications.find_by!(event_name: "booking.accepted")
    assert_emails(1) { confirmation.deliver! }
    confirmation.mark_as_read!
    read_at = confirmation.read_at
    Bookings::CancelService.call(booking, actor: booking.passenger)
    replacement = Bookings::CreateService.call(ride_post: @ride.reload, passenger: booking.passenger)
    Bookings::AcceptService.call(replacement, actor: @user)
    assert confirmation.reload.canceled_confirmation?
    assert_equal read_at, confirmation.read_at
    assert_equal "info", confirmation.toast_type
    assert_includes confirmation.summary, "canceled"
    assert_not replacement.notifications.find_by!(event_name: "booking.accepted").canceled_confirmation?
    assert_no_emails { confirmation.deliver! }
  end

  { "raised" => ->(*) { raise IOError, "Queue unavailable" }, "aborted" => false }.each do |failure, result|
    test "#{failure} enqueue retains a pending notification for recovery" do
      notification = nil
      with_stubbed_method(NotificationDeliveryJob, :perform_later, result) do
        notification = Notification.create!(recipient: @user, notifiable: @ride,
          event_name: "ride.canceled", delivery_key: "enqueue_failure_#{failure}")
      end

      assert notification.persisted?
      assert notification.reload.pending?
      assert_enqueued_with(job: NotificationDeliveryJob, args: [ notification.id ]) { NotificationRecoveryJob.perform_now }
      assert_emails(1) { NotificationDeliveryJob.perform_now(notification.id) }
      assert notification.reload.delivered?
    end
  end

  test "deliver! sends email and updates status to delivered" do
    notification = Notification.create!(
      recipient: @user,
      notifiable: @ride,
      event_name: "ride.canceled",
      delivery_key: "single_deliver_test",
      delivery_status: :pending
    )

    assert_emails 1 do
      notification.deliver!
    end

    assert notification.reload.delivered?
    assert notification.delivered_at.present?
  end

  test "deliver! does not send duplicate emails when called on two independently loaded instances" do
    notification = Notification.create!(
      recipient: @user,
      notifiable: @ride,
      event_name: "ride.canceled",
      delivery_key: "concurrent_deliver_test",
      delivery_status: :pending
    )

    inst1 = Notification.find(notification.id)
    inst2 = Notification.find(notification.id)

    # Deliver using first instance
    assert_emails 1 do
      inst1.deliver!
    end

    assert inst1.reload.delivered?

    # Deliver using second instance (which was loaded when status was pending)
    assert_emails 0 do
      inst2.deliver!
    end

    assert inst2.reload.delivered?
  end

  test "deliver! broadcasts toast partial to recipient notifications stream" do
    @user = users(:two)
    booking = bookings(:one)
    booking.update!(status: :accepted)
    notification = Notification.create!(
      recipient: @user,
      actor: @ride.user,
      notifiable: booking,
      event_name: "booking.accepted",
      delivery_key: "broadcast_deliver_test",
      delivery_status: :pending
    )

    broadcasts = []
    original_broadcast = Turbo::StreamsChannel.method(:broadcast_append_to)
    Turbo::StreamsChannel.define_singleton_method(:broadcast_append_to) do |stream, *args, **kwargs|
      broadcasts << { stream: stream, kwargs: kwargs }
      original_broadcast.call(stream, *args, **kwargs)
    end

    begin
      notification.deliver!
      toast_broadcast = broadcasts.find { |b| b[:stream] == [ @user, :notifications ] && b[:kwargs][:target] == "toast-container" }
      assert_not_nil toast_broadcast
      assert_equal "notifications/toast", toast_broadcast[:kwargs][:partial]
      assert_equal "success", notification.toast_type
      assert_equal notification, toast_broadcast[:kwargs][:locals][:notification]
    ensure
      Turbo::StreamsChannel.define_singleton_method(:broadcast_append_to, original_broadcast)
    end
  end

  test "incident decision summaries distinguish both outcomes and restrictions" do
    incident = NoShowIncident.create!(ride_post: @ride, user: @user, occurred_at: 1.day.ago)
    freeze_until = 2.days.from_now

    { upheld: "warning", dismissed: "info" }.each do |status, toast_type|
      decision = incident.decisions.create!(
        reviewer: users(:two), previous_status: :pending, status: status,
        reason: "Private reason", booking_freeze_until: status == :upheld ? freeze_until : nil
      )
      notification = Notification.new(notifiable: decision, event_name: "incident.resolved")

      assert_match /\b#{status}\b/, notification.summary
      assert_equal toast_type, notification.toast_type
      if status == :upheld
        assert_includes notification.incident_booking_restriction_summary, freeze_until.to_fs(:long)
      else
        assert_match /\bno\b.*\bbooking restriction\b/i, notification.incident_booking_restriction_summary
      end
      assert_not_includes notification.summary, decision.reason
    end
  end

  test "legacy incident notifications retain a generic summary" do
    notification = Notification.new(notifiable: @ride, event_name: "incident.resolved")

    assert_nil notification.incident_decision
    assert_nil notification.incident_booking_restriction_summary
    assert_predicate notification.summary, :present?
    assert_no_match /\b(upheld|dismissed)\b/, notification.summary
    assert_equal "info", notification.toast_type
  end
end
