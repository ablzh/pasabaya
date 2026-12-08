require "application_system_test_case"
require_relative "../test_helpers/rate_limit_test_helper"

class AbuseProtectionSystemTest < ApplicationSystemTestCase
  include ActionMailer::TestHelper
  include RateLimitTestHelper

  test "signup completes through a link from email after an immediate Turbo submission" do
    email = "browser-signup@example.test"
    visit sign_up_path
    assert_selector "input[name='user[contact_reference]']", visible: :hidden
    fill_in "Email Address", with: email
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
end
