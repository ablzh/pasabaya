# frozen_string_literal: true

require "application_system_test_case"

class AuthenticationSystemTest < ApplicationSystemTestCase
  include ActionMailer::TestHelper

  test "emailed credential links require an explicit change and keep proof out of the page URL" do
    user = users(:one)
    original = user.email_address
    new_address = "confirmed@example.test"
    sign_in(user)
    visit settings_profile_path
    confirmation = capture_credential_email do
      within "#email_change_form" do
        fill_in "New email address", with: new_address
        fill_in "Current password", with: "password"
        click_button "Update Email Address"
      end
      assert_text "Confirmation link sent"
    end
    assert_equal [ new_address ], confirmation.to
    Capybara.reset_sessions!
    open_account_mail(confirmation, email_confirmation_url(**UserMailer.default_url_options))
    assert_equal original, user.reload.email_address
    click_button "Confirm email address"
    assert_current_path new_session_path
    assert_equal new_address, user.reload.email_address

    visit new_password_path
    reset = capture_credential_email do
      fill_in "Email Address", with: new_address
      click_button "Email reset instructions"
      assert_current_path new_session_path
    end
    assert_equal [ new_address ], reset.to
    open_account_mail(reset, reset_password_url(**PasswordsMailer.default_url_options))
    assert user.reload.authenticate("password")
    fill_in "New Password", with: "new-credential"
    fill_in "Confirm Password", with: "new-credential"
    click_button "Save"
    assert_current_path new_session_path
    assert user.reload.authenticate("new-credential")
    assert_empty user.sessions
  end

  test "user signs in, accesses authenticated areas, and signs out" do
    user = users(:one)

    visit root_url

    click_on "Login"
    assert_current_path new_session_path

    fill_in "Email Address", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Sign in"

    assert_signed_in
    assert_no_link "Login"
    assert_no_link "Signup"

    # Navigate to post a ride while authenticated
    click_on "Add a ride"
    assert_current_path new_ride_post_path
    assert_selector "#ride_post_origin_id-ts-control"

    # Profile dropdown menu toggles via Stimulus and allows sign out via Turbo
    find("button[data-navbar-target='trigger'][data-content-id='profile-content']").click
    click_on "Sign out"

    assert_current_path new_session_path
    assert_link "Sign up"
  end

  private

  def capture_credential_email(&block)
    capture_emails { perform_enqueued_jobs(only: CredentialLinkDeliveryJob, &block) }.sole
  end

  def open_account_mail(mail, expected_url)
    anchor = Nokogiri::HTML(mail.html_part.body.decoded).at_css("a[href^='#{expected_url}#']")
    assert anchor, "Expected an account link in the message"
    link = URI(anchor["href"])
    visit "#{link.request_uri}##{link.fragment}"
    assert_field "token", type: "hidden", with: link.fragment, visible: :all
    assert_nil URI(page.current_url).fragment
  end
end
