# frozen_string_literal: true

require "test_helper"

class NotificationRecoveryJobTest < ActiveJob::TestCase
  setup do
    @recipient = users(:two)
    bookings(:one).update!(status: :accepted)
    @notification = Notification.create!(
      recipient: @recipient,
      actor: users(:one),
      notifiable: bookings(:one),
      event_name: "booking.accepted",
      delivery_key: "recovery_test_#{SecureRandom.hex(6)}",
      delivery_status: :failed
    )
  end

  test "retired booking work keeps the email checkpoint and never returns to recovery" do
    timestamp = Time.current.change(usec: 0)
    @notification.update_columns(email_delivered_at: timestamp)
    Bookings::CancelService.call(bookings(:one), actor: @recipient)
    NotificationDeliveryJob.perform_now(@notification.id)
    assert @notification.reload.retired?
    assert_equal timestamp, @notification.email_delivered_at
    clear_enqueued_jobs
    NotificationRecoveryJob.perform_now
    assert_not enqueued_jobs.any? { |job| job[:args] == [ @notification.id ] }
  end

  test "enqueues delivery for failed or pending notifications" do
    assert_enqueued_with(job: NotificationDeliveryJob, args: [ @notification.id ]) do
      NotificationRecoveryJob.perform_now
    end
  end
end
