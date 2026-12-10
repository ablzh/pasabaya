require "application_system_test_case"

class HotwireNativeSystemTest < ApplicationSystemTestCase
  test "native presentation keeps login errors, trips and logout usable at phone width" do
    page.current_window.resize_to(390, 844)
    previous_headers = page.driver.browser.headers.get
    page.driver.browser.headers.set({ "User-Agent" => "Mozilla/5.0 Hotwire Native Android" })

    visit trips_path
    assert_title "Sign in"
    assert_selector "#native_navigation"
    assert_no_selector ".web-navigation"
    assert_no_selector ".web-footer"
    fill_in "Email Address", with: users(:one).email_address
    fill_in "Password", with: "wrong"
    click_button "Sign in"
    assert_text "Try another email address or password."
    assert_field "Email Address", with: users(:one).email_address

    fill_in "Password", with: "password"
    click_button "Sign in"
    assert_selector "#native_navigation a[href='/notifications']"
    assert_signed_in(expected_path: trips_path)
    assert_title "My Trips"
    within "#native_navigation" do
      assert_link "Post a Ride"
      assert_link "Notifications"
      click_button "Sign out"
    end
    assert_current_path new_session_path
    assert_title "Sign in"
    assert_no_selector "#native_navigation button", text: "Sign out"
  ensure
    page.driver.browser.headers.set(previous_headers) if previous_headers
  end

  test "native profile keeps full name visible even when user has no active posts" do
    page.current_window.resize_to(390, 844)
    previous_headers = page.driver.browser.headers.get
    page.driver.browser.headers.set({ "User-Agent" => "Mozilla/5.0 Hotwire Native iOS" })

    user = users(:two)
    user.ride_posts.destroy_all

    sign_in(users(:one))

    visit user_path(user)
    assert_title "Profile"
    assert_selector "h1[data-profile-name]", text: "#{user.first_name} #{user.last_name}", visible: true
  ensure
    page.driver.browser.headers.set(previous_headers) if previous_headers
  end
end
