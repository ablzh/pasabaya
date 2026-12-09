require "test_helper"

class RegistrationLinkDeliveryJobTest < ActiveJob::TestCase
  include ActionMailer::TestHelper

  test "delivery stays pending on failure and a retry sends the email once" do
    request = RegistrationRequest.create!(email_address: "signup@example.test", email_delivery_pending: true)

    with_stubbed_method(UserMailer, :registration_link, ->(*) { raise Net::ReadTimeout }) do
      assert_raises(Net::ReadTimeout) { RegistrationLinkDeliveryJob.perform_now(request.id) }
    end
    assert_predicate request.reload, :email_delivery_pending?

    assert_emails(1) { RegistrationLinkDeliveryJob.perform_now(request.id) }
    assert_no_emails { RegistrationLinkDeliveryJob.perform_now(request.id) }
    assert_not request.reload.email_delivery_pending?
  end

  test "recovery skips expired requests and requests created before delivery tracking" do
    expired = RegistrationRequest.create!(email_address: "expired@example.test", created_at: 31.minutes.ago, email_delivery_pending: true)
    legacy = RegistrationRequest.create!(email_address: "legacy@example.test")

    assert_no_emails do
      RegistrationLinkDeliveryJob.perform_now(expired.id)
      RegistrationLinkDeliveryJob.perform_now(legacy.id)
    end
  end
end
