require "application_system_test_case"
require_relative "../test_helpers/rate_limit_test_helper"
require_relative "../test_helpers/turnstile_test_helper"

class AbuseProtectionSystemTest < ApplicationSystemTestCase
  include ActionMailer::TestHelper
  include RateLimitTestHelper
  include TurnstileTestHelper

  test "signup retries a rejected security check then completes through the email link" do
    email = "browser-signup@example.test"
    responses = [ { "success" => false }, PASSING_RESPONSE ]

    with_turnstile_widget do
      with_turnstile_response(->(token, _) { responses.shift if token == TURNSTILE_TOKEN }) do
        visit new_session_path
        within("main") { click_link "Sign up" }
        assert_selector "input[name='user[contact_reference]']", visible: :hidden
        fill_in "Email Address", with: email
        click_button "Send sign-up link"
        assert_selector "#registration_turnstile_error"
        assert_field "Email Address", with: email
        assert_not RegistrationRequest.exists?(email_address: email)

        emails = capture_emails do
          click_button "Send sign-up link"
          assert_text "Check your inbox and spam folder."
        end
        assert_not User.exists?(email_address: email)

        link = Nokogiri::HTML(emails.sole.html_part.body.decoded).at_css("a")["href"]
        visit URI.parse(link).request_uri

        fill_in "First Name", with: "Browser"
        fill_in "Last Name", with: "Passenger"
        fill_in "user_password", with: "password123"
        fill_in "Confirm Password", with: "password123"
        check "user_registration_acceptance"
        click_button "Create Account & Log In"

        assert_signed_in
        assert User.exists?(email_address: email)
      end
    end
  end

  test "chat throttling shows a persistent warning and preserves the unsent draft" do
    ride = ride_posts(:one)
    passenger = users(:two)
    bookings(:one).update_columns(status: Booking.statuses[:accepted], accepted_at: Time.current)

    with_rate_limit_cache do
      sign_in(passenger)
      visit ride_post_path(ride, tab: "chat")

      30.times do |index|
        text = "Coordination message #{index}"
        fill_in "Coordination message", with: text
        click_button "Send"
        assert_selector ".chat-message", text: text
      end

      fill_in "Coordination message", with: "Keep this draft"
      click_button "Send"
      assert_text "Too many messages. Please wait before trying again."
      assert_field "Coordination message", with: "Keep this draft"
      assert_no_selector ".chat-message", text: "Keep this draft"
      assert_not ChatMessage.exists?(user: passenger, body: "Keep this draft")
    end
  end

  private

  def with_turnstile_widget
    api = <<~JS
      let widget;
      window.turnstile = {
        render(container, options) {
          if (options.action !== "signup") throw new Error("Expected the signup action");
          widget = options;
          this.reset();
          return "test-widget";
        },
        reset() {
          const options = widget;
          requestAnimationFrame(() => options?.callback("#{TURNSTILE_TOKEN}"));
        },
        remove() { widget = null; }
      };
    JS
    browser = page.driver.browser
    browser.network.intercept
    browser.on(:request) do |request|
      if URI.parse(request.url).host == "challenges.cloudflare.com"
        request.respond(body: api, responseHeaders: { "Content-Type" => "application/javascript" })
      else
        request.continue
      end
    end
    yield
  ensure
    page.driver.reset!
  end
end
