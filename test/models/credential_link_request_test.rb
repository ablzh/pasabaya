require "test_helper"

class CredentialLinkRequestTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper

  setup do
    @user = users(:one)
    @user.update!(unconfirmed_email: "pending@example.test")
  end

  CredentialLinkRequest::LIFETIMES.each do |kind, lifetime|
    test "#{kind} is single-use and expires from the request time even with late delivery" do
      request = CredentialLinkRequest.issue!(@user, kind)
      travel(lifetime - 1.minute) do
        @token = request.generate_token_for(kind)
        assert_equal request, CredentialLinkRequest.for_delivery(request.id, kind)
      end
      travel(lifetime + 1.second) do
        assert_nil CredentialLinkRequest.for_delivery(request.id, kind)
        assert_nil CredentialLinkRequest.redeem(@token, kind) { flunk }
      end

      assert CredentialLinkRequest.redeem(@token, kind) { true }
      assert_nil CredentialLinkRequest.redeem(@token, kind) { flunk }
    end
  end

  test "anonymous resends keep the original recovery proof and expiry" do
    request = CredentialLinkRequest.issue!(@user, :password_reset_v2)
    token = request.generate_token_for(:password_reset_v2)
    travel 10.minutes do
      assert_equal request, CredentialLinkRequest.issue!(@user, :password_reset_v2)
      assert_equal request, CredentialLinkRequest.find_by_token_for(:password_reset_v2, token)
    end
    travel 16.minutes do
      assert_nil CredentialLinkRequest.for_delivery(request.id, :password_reset_v2)
      assert_not_equal request, CredentialLinkRequest.issue!(@user, :password_reset_v2)
    end
  end

  test "failed email enqueue is retried by maintenance" do
    request = CredentialLinkRequest.issue!(@user, :password_reset_v2)
    with_stubbed_method(CredentialLinkDeliveryJob, :perform_later, ->(*) { raise ActiveJob::EnqueueError }) do
      assert_not request.enqueue_email
    end
    assert request.reload.email_enqueue_pending?
    assert_enqueued_with job: CredentialLinkDeliveryJob, args: [ request.id ] do
      CredentialLinkRequest.maintain!
    end
    assert request.reload.email_enqueue_pending?
    perform_enqueued_jobs(only: CredentialLinkDeliveryJob)
    assert_not request.reload.email_enqueue_pending?
  end

  test "expired pending requests and their email addresses are cleared, preserving replacements" do
    stale = CredentialLinkRequest.issue!(@user, :email_confirmation_v2)
    reset = CredentialLinkRequest.issue!(@user, :password_reset_v2)
    travel 8.days do
      CredentialLinkRequest.maintain!
      assert_nil @user.reload.unconfirmed_email
      assert_not CredentialLinkRequest.exists?(stale.id)
      assert_not CredentialLinkRequest.exists?(reset.id)
    end
    @user.update!(unconfirmed_email: "another@example.test")
    first = CredentialLinkRequest.issue!(@user, :email_confirmation_v2)
    travel 6.days do
      @user.update!(unconfirmed_email: "latest@example.test")
      @latest = CredentialLinkRequest.issue!(@user, :email_confirmation_v2)
    end
    travel 8.days do
      CredentialLinkRequest.maintain!
      assert_not CredentialLinkRequest.exists?(first.id)
      assert CredentialLinkRequest.exists?(@latest.id)
      assert_equal "latest@example.test", @user.reload.unconfirmed_email
    end
  end

  test "credentials, recipients and newer requests invalidate pending mail and proofs" do
    original = CredentialLinkRequest.issue!(@user, :email_confirmation_v2)
    token = original.generate_token_for(:email_confirmation_v2)
    newer = CredentialLinkRequest.issue!(@user, :email_confirmation_v2)
    assert_nil CredentialLinkRequest.for_delivery(original.id, :email_confirmation_v2)
    assert_nil CredentialLinkRequest.redeem(token, :email_confirmation_v2) { flunk }

    reset = CredentialLinkRequest.issue!(@user, :password_reset_v2)
    @user.update!(password: "rotated-password")
    assert_nil CredentialLinkRequest.for_delivery(reset.id, :password_reset_v2)
    assert_nil CredentialLinkRequest.for_delivery(newer.id, :email_confirmation_v2)

    reset = CredentialLinkRequest.issue!(@user, :password_reset_v2)
    token = reset.generate_token_for(:password_reset_v2)
    original_email = @user.email_address
    @user.update!(email_address: "changed@example.test")
    assert_nil CredentialLinkRequest.for_delivery(reset.id, :password_reset_v2)
    @user.update!(email_address: original_email)
    assert_nil CredentialLinkRequest.for_delivery(reset.id, :password_reset_v2)
    assert_nil CredentialLinkRequest.redeem(token, :password_reset_v2) { flunk }
  end
end
