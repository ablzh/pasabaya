require "test_helper"
require_relative "../test_helpers/turnstile_test_helper"

class RegistrationsControllerTest < ActionDispatch::IntegrationTest
  include TurnstileTestHelper

  test "signup asks for email before collecting account details" do
    get sign_up_path

    assert_response :success
    assert_select "input[type='email'][name='user[email_address]'][required]"
    assert_select "input[name='user[first_name]'], input[type='password']", count: 0
  end

  test "signup requires a security check before saving a request or queuing mail" do
    with_turnstile_response(->(*) { flunk "Missing or malformed tokens must not reach Siteverify" }) do
      [ nil, [ "not-a-scalar" ], "x" * 2049 ].each do |token|
        assert_no_difference "RegistrationRequest.count" do
          assert_no_enqueued_jobs(only: RegistrationLinkDeliveryJob) do
            post sign_up_path, params: { user: { email_address: "unchecked@example.test" }, "cf-turnstile-response" => token }
          end
        end

        assert_response :unprocessable_content
        assert_select "#registration_turnstile_error[role='alert']"
        assert_select "input[name='user[email_address]'][value='unchecked@example.test']"
      end
    end
  end

  test "production signup requires successful verification for the signup action and canonical hostname" do
    responses = [
      { "success" => false, "error-codes" => [ "timeout-or-duplicate" ] },
      { "success" => "true", "hostname" => "pasabaya.app", "action" => "signup" },
      { "success" => true, "hostname" => "example.test", "action" => "signup" },
      { "success" => true, "hostname" => "pasabaya.app", "action" => "other" }
    ]

    with_production_turnstile do
      responses.each do |response|
        with_turnstile_response(response) do
          assert_no_difference "RegistrationRequest.count" do
            assert_no_enqueued_jobs(only: RegistrationLinkDeliveryJob) do
              post sign_up_path, params: signup_params(email_address: "unchecked@example.test")
            end
          end
          assert_response :unprocessable_content
        end
      end
    end
  end

  test "production signup consumes a verified token even if Siteverify still accepts a replay" do
    with_production_turnstile do
      with_turnstile_response({ "success" => true, "hostname" => "pasabaya.app", "action" => "signup" }) do
        assert_difference "RegistrationRequest.count" do
          assert_enqueued_jobs 1, only: RegistrationLinkDeliveryJob do
            post sign_up_path, params: signup_params(email_address: "verified@example.test")
          end
        end
        assert_redirected_to sign_up_path

        assert_no_difference "RegistrationRequest.count" do
          assert_no_enqueued_jobs(only: RegistrationLinkDeliveryJob) do
            post sign_up_path, params: signup_params(email_address: "second@example.test")
          end
        end
        assert_response :unprocessable_content
      end
    end
  end

  test "signup fails closed when Siteverify is unavailable" do
    with_turnstile_response(->(*) { raise Net::ReadTimeout }) do
      assert_no_difference "RegistrationRequest.count" do
        assert_no_enqueued_jobs(only: RegistrationLinkDeliveryJob) do
          post sign_up_path, params: signup_params(email_address: "unchecked@example.test")
        end
      end
    end

    assert_response :service_unavailable
    assert_select "#registration_turnstile_error[role='alert']"
  end

  test "production signup is unavailable when Solid Cache cannot persist the verification marker" do
    cache = SolidCache::Store.new(error_handler: nil)
    failed_write = ->(_key, &prepare_write) do
      prepare_write.call(nil)
      raise ActiveRecord::LockWaitTimeout
    end

    with_production_turnstile(cache: cache) do
      with_turnstile_response({ "success" => true, "hostname" => "pasabaya.app", "action" => "signup" }) do
        with_stubbed_method(SolidCache::Entry, :lock_and_write, failed_write) do
          with_stubbed_method(SolidCache::Entry, :read, nil) do
            cache.with_local_cache do
              assert_no_difference "RegistrationRequest.count" do
                assert_no_enqueued_jobs(only: RegistrationLinkDeliveryJob) do
                  post sign_up_path, params: signup_params(email_address: "cache-outage@example.test")
                end
              end
            end
          end
        end
      end
    end

    assert_response :service_unavailable
  end

  test "production signup fails closed when the secret key is missing" do
    with_production_turnstile(secret_key: nil) do
      with_turnstile_response(->(*) { flunk "Missing credentials must not reach Siteverify" }) do
        assert_no_difference "RegistrationRequest.count" do
          assert_no_enqueued_jobs(only: RegistrationLinkDeliveryJob) do
            post sign_up_path, params: signup_params(email_address: "unchecked@example.test")
          end
        end
      end
    end

    assert_response :service_unavailable
    assert_select "#registration_email_submit[disabled]"
  end

  test "requesting a signup link sends neutral mail without creating an account or session" do
    promo_text = "Claim a prize"
    promo_url = "https://promo.example.test"
    emails = capture_emails do
      perform_enqueued_jobs(only: RegistrationLinkDeliveryJob) do
        with_turnstile_response do
          assert_no_difference [ "User.count", "Session.count" ] do
            post sign_up_path, params: signup_params(registration_attributes.merge(
              email_address: " SIGNUP@EXAMPLE.TEST ", first_name: "#{promo_text} #{promo_url}"
            ))
          end
        end
      end
    end

    assert_redirected_to sign_up_path
    mail = emails.sole
    assert_equal [ "signup@example.test" ], mail.to
    html = mail.html_part.body.decoded
    plain = mail.text_part.body.decoded
    [ mail.subject, html, plain ].each do |content|
      assert_not_includes content, promo_text
      assert_not_includes content, promo_url
    end
    url = Nokogiri::HTML(html).css("a[href]").map { |anchor| URI.parse(anchor["href"]) }
      .find { |link| link.path == complete_registration_path }
    assert url, "Expected a link to signup completion"
    assert_includes plain, url.to_s
    assert_equal UserMailer.default_url_options.fetch(:host), url.host
    assert_nil url.query
    assert_predicate url.fragment, :present?

    get url.request_uri
    assert_response :success
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal "no-referrer", response.headers["Referrer-Policy"]
    assert_select "meta[name='turbo-cache-control'][content='no-cache']"
    assert_select "meta[property='og:url'][content=?]", complete_registration_url
    assert_select "input[name='user[first_name]']", count: 0
    assert_not_includes response.body, "signup@example.test"

    assert_no_difference [ "User.count", "Session.count" ] do
      post open_registration_path, params: { token: URI.decode_uri_component(url.fragment) },
        headers: { "Accept" => "text/vnd.turbo-stream.html" }
    end
    assert_response :success
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal Mime[:turbo_stream].to_s, response.media_type
    assert_select "input[type='checkbox'][name='user[registration_acceptance]'][required]"
    assert_select "label[for='user_registration_acceptance']", text: /18/
    assert_select "label a[href=?]", terms_path
    assert_select "label a[href=?]", privacy_path
    assert_select "input[name='user[email_address]']", count: 0
    assert_includes response.body, "signup@example.test"
  end

  test "signup requests remain eligible for delivery if the queue write fails" do
    with_turnstile_response do
      with_stubbed_method(RegistrationLinkDeliveryJob, :perform_later, ->(*) { raise SolidQueue::Job::EnqueueError }) do
        post sign_up_path, params: signup_params(email_address: "queue-delay@example.test")
      end
    end

    assert_redirected_to sign_up_path
    request = RegistrationRequest.awaiting_email_delivery.find_by!(email_address: "queue-delay@example.test")
    assert_enqueued_with(job: RegistrationLinkDeliveryJob, args: [ request.id ]) do
      request.enqueue_email_delivery
    end
  end

  test "an already-issued signup link still opens the account form" do
    get complete_registration_path(token: registration_token)

    assert_response :success
    assert_select "form[action=?]", complete_registration_path
  end

  test "signup responds the same way for a new and a registered email address" do
    with_turnstile_response do
      post sign_up_path, params: signup_params(email_address: "new@example.test")
      assert_redirected_to sign_up_path
      notice = flash[:notice]

      assert_no_difference "RegistrationRequest.count" do
        assert_no_enqueued_jobs(only: RegistrationLinkDeliveryJob) do
          post sign_up_path, params: signup_params(email_address: " #{users(:one).email_address.upcase} ")
        end
      end

      assert_redirected_to sign_up_path
      assert_equal notice, flash[:notice]
    end
  end

  test "invalid or reserved addresses cannot be sent a signup link" do
    with_turnstile_response do
      [ "invalid-email", "reserved@deleted.pasabaya.app" ].each do |email|
        assert_no_difference "RegistrationRequest.count" do
          assert_no_enqueued_jobs(only: RegistrationLinkDeliveryJob) do
            post sign_up_path, params: signup_params(email_address: email)
          end
        end

        assert_response :unprocessable_content
        assert_select "#user_email_address[aria-invalid='true']"
      end
    end
  end

  test "registration rejects missing or false age and policy acceptance and preserves input" do
    token = registration_token
    [ nil, "0", "false" ].each do |acceptance|
      attributes = registration_attributes.merge(registration_acceptance: acceptance).compact

      assert_no_difference [ "User.count", "Session.count" ] do
        post complete_registration_path, params: { token: token, user: attributes }
      end

      assert_response :unprocessable_content
      assert_select "#user_registration_acceptance_error", text: /\S/
      assert_select "a[href='#user_registration_acceptance']"
      assert_select "input[name='user[first_name]'][value='Liza']"
      assert_select "input[name='token'][value=?]", token
    end

    assert_difference "User.count" do
      post complete_registration_path, params: { token: token, user: registration_attributes }
    end
    assert_redirected_to root_path
  end

  test "completing signup uses the confirmed address, starts a session, and consumes the link" do
    email = "liza@example.test"
    token = registration_token(email)
    other_token = registration_token(email)
    attributes = registration_attributes.merge(email_address: "other@example.test", facebook_profile_url: "https://facebook.com/liza")

    assert_difference [ "User.count", "Session.count" ], 1 do
      assert_enqueued_emails 1 do
        post complete_registration_path, params: { token: token, user: attributes }
      end
    end
    assert_redirected_to root_path
    user = User.find_by!(email_address: email)
    assert_equal "https://facebook.com/liza", user.facebook_profile_url
    assert_not User.exists?(email_address: "other@example.test")
    assert user.sessions.exists?

    open_session do |guest|
      [ token, other_token ].each do |used_token|
        assert_no_difference [ "User.count", "Session.count" ] do
          guest.post complete_registration_path, params: { token: used_token, user: registration_attributes }
        end
        guest.assert_redirected_to sign_up_path
      end
    end
  end

  test "completing signup succeeds when the welcome email cannot be queued" do
    email = "welcome-queue-outage@example.test"
    token = registration_token(email)

    with_stubbed_method(UserMailer.delivery_job.queue_adapter, :enqueue, ->(*) { raise SolidQueue::Job::EnqueueError }) do
      assert_no_enqueued_emails do
        post complete_registration_path, params: { token: token, user: registration_attributes }
      end
    end

    assert_redirected_to root_path
    assert cookies[:session_id]
    assert User.find_by!(email_address: email).sessions.exists?
    assert_not RegistrationRequest.exists?(email_address: email)
  end

  test "incomplete, invalid, or expired proof cannot be used to create an account" do
    token = registration_token
    travel RegistrationRequest::LINK_LIFETIME + 1.second do
      [ nil, "invalid-token", token ].each do |expired_or_invalid_token|
        post open_registration_path, params: { token: expired_or_invalid_token }
        assert_redirected_to sign_up_path

        assert_no_difference [ "User.count", "Session.count" ] do
          assert_no_enqueued_emails do
            post complete_registration_path, params: { token: expired_or_invalid_token, user: registration_attributes }
          end
        end
        assert_redirected_to sign_up_path
      end
    end
  end

  test "should reject signup with unsafe facebook_profile_url" do
    assert_no_difference "User.count" do
      post complete_registration_path, params: { token: registration_token, user: registration_attributes.merge(
        facebook_profile_url: "http://untrusted.example.test/profile"
      ) }
    end

    assert_response :unprocessable_content
    assert_select "#user_facebook_profile_url[aria-invalid='true'][aria-describedby~='user_facebook_profile_url_error']"
    assert_select "#user_facebook_profile_url_error", text: /\S/
  end

  test "signup rejects invalid names and accepts corrected international names with the same link" do
    token = registration_token
    invalid_names = [ "https://promo.example.test", "promo.example.test", "Promo\nLink", "Promo\tLink", "<Promo>", "A" * 81 ]

    invalid_names.each do |name|
      assert_no_difference "User.count" do
        post complete_registration_path, params: { token: token, user: registration_attributes.merge(first_name: name) }
      end
      assert_response :unprocessable_content
      assert_select "#user_first_name[aria-invalid='true']"
    end

    names = { first_name: "Mari\u0301a-José", last_name: "J.R. De la Cruz O’Connor Jr." }
    assert_difference "User.count" do
      post complete_registration_path, params: { token: token, user: registration_attributes.merge(names) }
    end
    assert_redirected_to root_path
    assert_equal names.stringify_keys, User.find_by!(email_address: "liza@example.test").attributes.slice("first_name", "last_name")
  end

  test "successful registration records server time and policy version despite forged values" do
    travel_to Time.zone.local(2026, 12, 9, 12, 0) do
      post complete_registration_path, params: { token: registration_token, user: registration_attributes.merge(
        facebook_profile_url: "", registration_accepted_at: "1990-01-01", registration_policy_version: "forged"
      ) }

      assert_redirected_to root_path
      user = User.find_by!(email_address: "liza@example.test")
      assert_nil user.facebook_profile_url
      assert_equal Time.current, user.registration_accepted_at
      assert_equal "2026-12-09", user.registration_policy_version
    end
  end

  test "should redirect already logged in user trying to signup" do
    sign_in_as(users(:one))

    get sign_up_path
    assert_redirected_to root_path
    assert_predicate flash[:alert], :present?
  end

  private

  def registration_token(email = "liza@example.test")
    RegistrationRequest.create!(email_address: email).generate_token_for(:registration)
  end

  def registration_attributes
    {
      first_name: "Liza", last_name: "Soberano", password: "password123", password_confirmation: "password123",
      registration_acceptance: "1"
    }
  end
end
