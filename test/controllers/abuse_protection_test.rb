require "test_helper"
require_relative "../test_helpers/rate_limit_test_helper"
require_relative "../test_helpers/turnstile_test_helper"

class AbuseProtectionTest < ActionDispatch::IntegrationTest
  include RateLimitTestHelper
  include TurnstileTestHelper

  test "registration honeypot blocks a signup link and email" do
    get sign_up_path
    assert_select "input[name='user[contact_reference]'][autocomplete='off'][tabindex='-1']"

    assert_no_difference [ "User.count", "RegistrationRequest.count" ] do
      assert_no_enqueued_jobs(only: RegistrationLinkDeliveryJob) do
        with_turnstile_response(->(*) { flunk "The honeypot must run before Siteverify" }) do
          post sign_up_path, params: signup_params(registration_attributes.merge(contact_reference: "Bot-filled field"))
        end
      end
    end
    assert_response :success
    assert_empty response.body
  end

  test "malformed registration parameters are rejected before the honeypot reads them" do
    assert_no_difference "RegistrationRequest.count" do
      post sign_up_path, params: { user: "invalid" }
    end
    assert_response :bad_request
  end

  test "signup hourly limit blocks a slow bot that stays below the burst limit" do
    with_rate_limit_cache do
      travel_to Time.zone.local(2026, 10, 5, 12) do
        20.times do
          post sign_up_path, params: { user: registration_attributes.merge(contact_reference: "Bot") }
          assert_response :success
          travel 61.seconds
        end

        assert_no_difference "RegistrationRequest.count" do
          assert_no_enqueued_jobs(only: RegistrationLinkDeliveryJob) do
            post sign_up_path, params: { user: registration_attributes }
          end
        end
        assert_response :too_many_requests
      end
    end
  end

  test "signup minute limit shares a client IP across request formats behind a proxy" do
    proxy_env = { "REMOTE_ADDR" => "10.0.0.1", "HTTP_X_FORWARDED_FOR" => "198.51.100.1" }

    with_rate_limit_cache do
      travel_to Time.zone.local(2026, 10, 5, 12) do
        5.times do
          post sign_up_path, params: { user: registration_attributes.merge(contact_reference: "Bot") }, env: proxy_env
          assert_response :success
        end

        assert_no_enqueued_jobs(only: RegistrationLinkDeliveryJob) do
          post sign_up_path(format: :html), params: { user: registration_attributes }, env: proxy_env
        end
        assert_response :too_many_requests

        with_turnstile_response do
          assert_enqueued_jobs 1, only: RegistrationLinkDeliveryJob do
            post sign_up_path, params: signup_params(registration_attributes), env: proxy_env.merge("HTTP_X_FORWARDED_FOR" => "198.51.100.2")
          end
          assert_redirected_to sign_up_path

          travel 61.seconds
          assert_enqueued_jobs 1, only: RegistrationLinkDeliveryJob do
            post sign_up_path, params: signup_params(registration_attributes), env: proxy_env
          end
          assert_redirected_to sign_up_path
        end
      end
    end
  end

  test "signup limits delivery to the normalized recipient and keeps the response neutral" do
    with_rate_limit_cache do
      with_turnstile_response do
        travel_to Time.zone.local(2026, 12, 9, 12) do
          email = "recipient@example.test"
          assert_enqueued_jobs 1, only: RegistrationLinkDeliveryJob do
            post sign_up_path, params: signup_params(email_address: email)
          end
          notice = flash[:notice]

          assert_no_difference "RegistrationRequest.count" do
            assert_no_enqueued_jobs(only: RegistrationLinkDeliveryJob) do
              post sign_up_path, params: signup_params(email_address: " #{email.upcase} "), env: { "REMOTE_ADDR" => "198.51.100.2" }
            end
          end
          assert_redirected_to sign_up_path
          assert_equal notice, flash[:notice]

          4.times do
            travel 61.seconds
            assert_enqueued_jobs 1, only: RegistrationLinkDeliveryJob do
              post sign_up_path, params: signup_params(email_address: email)
            end
          end

          travel 61.seconds
          assert_no_difference "RegistrationRequest.count" do
            assert_no_enqueued_jobs(only: RegistrationLinkDeliveryJob) do
              post sign_up_path, params: signup_params(email_address: email)
            end
          end
          assert_redirected_to sign_up_path
          assert_equal notice, flash[:notice]

          travel 1.hour
          assert_enqueued_jobs 1, only: RegistrationLinkDeliveryJob do
            post sign_up_path, params: signup_params(email_address: email)
          end
        end
      end
    end
  end

  test "reset cooldown follows normalized recipient across different IPs without revealing accounts" do
    with_rate_limit_cache do |store|
      user = users(:one)
      assert_enqueued_jobs 1, only: CredentialLinkDeliveryJob do
        post passwords_path, params: { email_address: user.email_address }, env: { "REMOTE_ADDR" => "198.51.100.1" }
      end
      message = flash[:notice]

      assert_no_enqueued_jobs only: CredentialLinkDeliveryJob do
        post passwords_path, params: { email_address: " #{user.email_address.upcase} " }, env: { "REMOTE_ADDR" => "198.51.100.2" }
      end
      assert_redirected_to new_session_path
      assert_equal message, flash[:notice]
      assert store.instance_variable_get(:@data).keys.none? { |key| key.include?(user.email_address) }

      assert_no_enqueued_jobs only: CredentialLinkDeliveryJob do
        post passwords_path, params: { email_address: "missing@example.test" }
        post passwords_path, params: { email_address: "missing@example.test" }
      end
      assert_equal message, flash[:notice]

      travel 61.seconds do
        assert_enqueued_jobs 1, only: CredentialLinkDeliveryJob do
          post passwords_path, params: { email_address: user.email_address }
        end
      end
    end
  end

  test "reset hourly quota survives successive cooldowns and expires" do
    with_rate_limit_cache do
      travel_to Time.zone.local(2026, 10, 5, 12) do
        user = users(:one)
        5.times do
          assert_enqueued_jobs 1, only: CredentialLinkDeliveryJob do
            post passwords_path, params: { email_address: user.email_address }
          end
          travel 61.seconds
        end
        assert_no_enqueued_jobs only: CredentialLinkDeliveryJob do
          post passwords_path, params: { email_address: user.email_address }
        end
        assert_redirected_to new_session_path

        travel 1.hour
        assert_enqueued_jobs 1, only: CredentialLinkDeliveryJob do
          post passwords_path, params: { email_address: user.email_address }
        end
      end
    end
  end

  test "membership resend cooldown does not clear an existing verification" do
    with_rate_limit_cache do
      user = users(:one)
      community = communities(:one)
      sign_in_as(user)
      assert_enqueued_emails 1 do
        post community_memberships_path(community), params: { institutional_email: "member@#{community.domain}" }
      end
      membership = user.community_memberships.find_by!(community: community)
      membership.update!(verified_at: Time.current)

      assert_no_changes -> { membership.reload.verified_at } do
        assert_no_enqueued_emails do
          post community_memberships_path(community), params: { institutional_email: " MEMBER@#{community.domain.upcase} " }
        end
      end
      assert_response :too_many_requests
    end
  end

  test "email change account quota preserves the pending address when a sender rotates recipients" do
    with_rate_limit_cache do
      user = users(:one)
      sign_in_as(user)
      5.times do |index|
        assert_enqueued_jobs 1, only: CredentialLinkDeliveryJob do
          patch settings_email_path, params: { user: { password_challenge: "password", unconfirmed_email: "change#{index}@example.test" } }
        end
      end

      assert_no_changes -> { user.reload.unconfirmed_email } do
        assert_no_enqueued_jobs only: CredentialLinkDeliveryJob do
          patch settings_email_path, params: { user: { password_challenge: "password", unconfirmed_email: "blocked@example.test" } }
        end
      end
      assert_response :too_many_requests
    end
  end

  test "email change recipient cooldown also applies to a different sender" do
    with_rate_limit_cache do
      first = users(:one)
      second = users(:two)
      sign_in_as(first)
      assert_enqueued_jobs 1, only: CredentialLinkDeliveryJob do
        patch settings_email_path, params: { user: { password_challenge: "password", unconfirmed_email: "recipient@example.test" } }
      end

      sign_in_as(second)
      assert_no_changes -> { second.reload.unconfirmed_email } do
        assert_no_enqueued_jobs only: CredentialLinkDeliveryJob do
          patch settings_email_path, params: { user: { password_challenge: "password", unconfirmed_email: " RECIPIENT@example.test " } }
        end
      end
      assert_response :too_many_requests
    end
  end

  test "membership recipient cooldown also applies to a different sender" do
    with_rate_limit_cache do
      community = communities(:one)
      sign_in_as(users(:one))
      assert_enqueued_emails 1 do
        post community_memberships_path(community), params: { institutional_email: "recipient@#{community.domain}" }
      end

      sign_in_as(users(:two))
      assert_no_enqueued_emails do
        post community_memberships_path(community), params: { institutional_email: " RECIPIENT@#{community.domain.upcase} " }
      end
      assert_response :too_many_requests
    end
  end

  {
    "ride offers" => 10,
    "seat requests" => 20,
    "route alerts" => 20,
    "trip reviews" => 10,
    "chat messages" => 30
  }.each do |kind, quota|
    test "#{kind} are limited per account" do
      user = users(:two)
      ride = ride_posts(:one)
      origin = locations(:one)
      destination = locations(:two)
      if kind == "seat requests"
        bookings(:one).destroy!
      elsif kind == "chat messages" || kind == "trip reviews"
        bookings(:one).update_columns(status: Booking.statuses[:accepted], accepted_at: 2.hours.ago)
      end
      ride.update_columns(departure_time: 1.hour.ago, departure_date: Date.current) if kind == "trip reviews"
      sign_in_as(user)

      path, attributes, count = case kind
      when "ride offers"
        [ ride_posts_path, { ride_post: { origin_id: origin.id, destination_id: destination.id, seats: 2 } }, "RidePost.count" ]
      when "seat requests"
        [ ride_post_bookings_path(ride), { booking: { pickup_notes: "Station" } }, "Booking.count" ]
      when "route alerts"
        [ route_subscriptions_path, { route_subscription: { origin_id: origin.id, destination_id: destination.id } }, "RouteSubscription.count" ]
      when "trip reviews"
        [ ride_post_reviews_path(ride), { trip_review: { reported_user_id: ride.user_id, outcome: :completed } }, "TripReview.count" ]
      when "chat messages"
        [ ride_post_chat_messages_path(ride), { chat_message: { body: "Coordination" } }, "ChatMessage.count" ]
      end

      with_rate_limit_cache do
        quota.times { post path, params: attributes }
        assert_no_difference count do
          post path, params: attributes, env: { "REMOTE_ADDR" => "198.51.100.3" }
        end
        assert_response :too_many_requests
      end
    end
  end

  test "ride offer quota returns Turbo feedback without creating another ride" do
    sign_in_as(users(:two))
    attributes = { ride_post: { notes: "Draft" }, intent: "draft" }

    with_rate_limit_cache do
      10.times { post ride_posts_path, params: attributes }
      assert_no_difference "RidePost.count" do
        post ride_posts_path, params: attributes,
          headers: { "Accept" => "text/vnd.turbo-stream.html, text/html, application/xhtml+xml" }
      end
      assert_response :too_many_requests
      assert_equal "text/vnd.turbo-stream.html", response.media_type
      assert_select "turbo-stream[action='update'][target='request_feedback']", text: /\S/
    end
  end

  private

  def registration_attributes
    { email_address: "new-person@example.test" }
  end
end
