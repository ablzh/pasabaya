require "test_helper"

class CredentialLinkDeliveryJobTest < ActiveJob::TestCase
  include ActionMailer::TestHelper

  test "a controller and maintenance enqueue deliver once and an explicit resend still delivers" do
    user = users(:one)
    request = CredentialLinkRequest.issue!(user, :password_reset_v2)
    assert_enqueued_jobs(2, only: CredentialLinkDeliveryJob) do
      request.enqueue_email
      CredentialLinkRequest.maintain!
    end

    assert_emails(1) { CredentialLinkDeliveryJob.perform_now(request.id) }
    assert_no_emails { CredentialLinkDeliveryJob.perform_now(request.id) }
    assert_not request.reload.email_enqueue_pending?

    resend = CredentialLinkRequest.issue!(user, :password_reset_v2)
    assert_equal request, resend
    assert_emails(1) { perform_enqueued_jobs(only: CredentialLinkDeliveryJob) { resend.enqueue_email } }
  end

  test "failed confirmation delivery stays pending until the next successful attempt" do
    user = users(:one)
    user.update!(unconfirmed_email: "pending@example.test")
    request = CredentialLinkRequest.issue!(user, :email_confirmation_v2)
    with_stubbed_method(UserMailer, :email_confirmation, ->(*) { raise Net::ReadTimeout }) do
      assert_no_emails { CredentialLinkDeliveryJob.perform_now(request.id) }
    end
    assert request.reload.email_enqueue_pending?

    assert_emails(1) { perform_enqueued_jobs(only: CredentialLinkDeliveryJob) { CredentialLinkRequest.maintain! } }
    assert_equal [ user.unconfirmed_email ], ActionMailer::Base.deliveries.last.to
    assert_not request.reload.email_enqueue_pending?
  end
end
