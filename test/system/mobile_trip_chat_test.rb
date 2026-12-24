require "application_system_test_case"

class MobileTripChatTest < ApplicationSystemTestCase
  setup do
    @ride = ride_posts(:one)
    bookings(:one).update_columns(status: Booking.statuses[:accepted], accepted_at: 1.hour.ago)
    page.current_window.resize_to(390, 844)
    sign_in(users(:two))
  end

  test "a passenger can load the earliest retained message without losing a draft" do
    @ride.chat_messages.insert_all!(101.times.map do |i|
      { user_id: @ride.user_id, body: "History item #{i}", created_at: 2.hours.ago }
    end)
    visit ride_post_path(@ride, tab: "chat")
    assert_selector ".chat-message", count: 100
    fill_in "Coordination message", with: "My reply"
    click_button "Load earlier messages"
    assert_selector ".chat-message", count: 101
    assert_selector ".chat-message", text: "History item 0", count: 1
    assert_field "Coordination message", with: "My reply"
    assert_no_button "Load earlier messages"
  end

  test "mobile discussion fills viewport and restores trip and desktop navigation" do
    previous_forgery_protection = ApplicationController.allow_forgery_protection
    ApplicationController.allow_forgery_protection = true
    page.current_window.resize_to(375, 812)
    visit ride_post_path(@ride, tab: "chat")
    assert_selector "#chat_message_form input[name='authenticity_token']", visible: :hidden
    assert_selector "#chat_message_form input"
    assert_no_selector "#chat_message_form input:focus"
    assert_no_selector ".web-navigation"
    assert_no_selector ".web-footer"
    assert_no_selector "#trip-details-tab"
    assert_chat_fits(812)
    within ".trip-chat" do
      assert_text "Manila"
      assert_text "Makati"
      assert_text "#{@ride.user.first_name} #{@ride.user.last_name}"
      find("button[aria-label='Back to trip']").click
    end
    assert_selector "#trip-details-pane:not(.hidden)"
    assert_selector ".web-navigation"
    click_button "Open Trip Chat"
    assert_selector "#chat_message_form input:focus"
    assert_chat_fits(812)
    find("button[aria-label='Back to trip']").click
    click_button "Live Chat"
    assert_selector "#chat_message_form input:focus"
    assert_chat_fits(812)
    page.current_window.resize_to(1440, 900)
    assert_selector ".web-navigation"
    assert_selector ".web-footer"
    assert_selector "#chat_message_form input"
    assert_no_selector "#trip-details-pane"
    assert_operator page.evaluate_script("document.querySelector('.trip-chat').getBoundingClientRect().height"), :<, 900

    click_button "Trip Details"
    assert_selector "#trip-details-pane"
    assert_no_selector "#trip-chat-pane"
    find("#trip-details-tab").send_keys(:right)
    assert_no_selector "#trip-details-pane"
    assert_selector "#trip-chat-pane"
    assert_selector "#trip-chat-tab:focus"
    assert_no_selector "#chat_message_form input:focus"

    visit ride_post_path(@ride, tab: "chat")
    assert_selector "#trip-chat-pane"
    assert_no_selector "#trip-details-pane"
    assert_no_selector "#chat_message_form input:focus"
  ensure
    ApplicationController.allow_forgery_protection = previous_forgery_protection
  end

  test "composer follows a reduced visual viewport and landscape height" do
    @ride.chat_messages.create!(user: @ride.user, body: "Coordination history")
    visit ride_post_path(@ride, tab: "chat")
    assert_selector "#chat_message_form input"
    page.execute_script("Object.defineProperties(window.visualViewport, {height: {value: 420, configurable: true}, offsetTop: {value: 30, configurable: true}}); window.visualViewport.dispatchEvent(new Event('resize'))")
    assert_chat_fits(420, top: 30)
    fill_in "Coordination message", with: "Composer stays reachable"
    page.execute_script("delete window.visualViewport.height; delete window.visualViewport.offsetTop")
    page.current_window.resize_to(740, 390)
    page.execute_script("window.visualViewport.dispatchEvent(new Event('resize'))")
    assert_chat_fits(390)
    find(".chat-deadlines summary").click
    assert_selector ".chat-deadlines time[datetime='#{@ride.chat_messaging_closes_at.iso8601}']"
    assert_selector ".chat-deadlines time[datetime='#{@ride.chat_history_unavailable_at.iso8601}']"
    assert_readable_message_area
  end

  test "chat follows incoming messages at bottom and preserves older history through resize" do
    Prosopite.pause do
      20.times { |index| @ride.chat_messages.create!(user: @ride.user, body: "Earlier message #{index}. " * 4) }
    end
    visit ride_post_path(@ride, tab: "chat")
    assert_selector "turbo-cable-stream-source[connected]", visible: :all, count: 2
    assert_at_bottom
    @ride.chat_messages.create!(user: @ride.user, body: "Long incoming message. " * 35)
    assert_selector ".chat-message", text: "Long incoming message."
    assert_at_bottom
    page.execute_script("const list = document.querySelector('#chat_messages_list'); list.scrollTop = 0; list.dispatchEvent(new Event('scroll'))")
    @ride.chat_messages.create!(user: @ride.user, body: "New message while reading history")
    assert_selector ".chat-message", text: "New message while reading history", visible: :all
    assert_in_delta 0, page.evaluate_script("document.querySelector('#chat_messages_list').scrollTop"), 1
    page.current_window.resize_to(740, 390)
    page.execute_script("window.visualViewport.dispatchEvent(new Event('resize'))")
    assert_chat_fits(390)
    assert_in_delta 0, page.evaluate_script("document.querySelector('#chat_messages_list').scrollTop"), 1
    page.execute_script("const list = document.querySelector('#chat_messages_list'); list.scrollTop = list.scrollHeight; list.dispatchEvent(new Event('scroll'))")
    assert_at_bottom
    visit chats_path
    assert_selector "a[data-conversation-unread='false'][href='#{ride_post_path(@ride, tab: 'chat')}']"
  end

  test "read only deadlines stay available and expired history has no active composer" do
    @ride.update_columns(departure_date: 3.days.ago.to_date, departure_time: 3.days.ago)
    visit ride_post_path(@ride, tab: "chat")
    assert_no_selector "#chat_message_form input"
    find("button[aria-label='Back to trip']").click
    click_button "Live Chat"
    assert_no_selector "#chat_message_form input"
    find(".chat-deadlines summary").click
    assert_selector ".chat-deadlines time", count: 2
    assert_chat_fits(844)
    @ride.update_columns(departure_date: 33.days.ago.to_date, departure_time: 33.days.ago)
    visit ride_post_path(@ride, tab: "chat")
    assert_no_selector "#trip-chat-pane"
    assert_no_selector "#chat_message_form input"
    assert_selector ".web-navigation"
  end

  test "deadline disclosure preserves latest and older messages on phone and desktop" do
    Prosopite.pause do
      20.times { |index| @ride.chat_messages.create!(user: @ride.user, body: "History #{index}. " * 10) }
    end
    [ [ 320, 844 ], [ 390, 420 ], [ 1440, 900 ] ].each do |width, height|
      page.current_window.resize_to(width, height)
      visit ride_post_path(@ride, tab: "chat")
      assert_selector "#chat_message_form input"
      assert_no_selector ".chat-deadline-policy[open]"
      collapsed = page.evaluate_script("document.querySelector('.chat-deadlines').getBoundingClientRect().height")
      assert_at_bottom
      summary = find(".chat-deadlines summary")
      summary.execute_script("this.focus()")
      page.driver.browser.keyboard.type(:Space)
      assert_selector ".chat-deadline-policy[open]"
      assert_selector ".chat-deadlines time[datetime='#{@ride.chat_history_unavailable_at.iso8601}']"
      assert_operator page.evaluate_script("document.querySelector('.chat-deadlines').getBoundingClientRect().height"), :>, collapsed
      assert_readable_message_area
      assert_at_bottom
      page.execute_script("const list = document.querySelector('#chat_messages_list'); list.scrollTop = 0; list.dispatchEvent(new Event('scroll'))")
      summary.execute_script("this.focus()")
      page.driver.browser.keyboard.type(:Space)
      assert_no_selector ".chat-deadline-policy[open]"
      assert_in_delta 0, page.evaluate_script("document.querySelector('#chat_messages_list').scrollTop"), 1
      summary.click
      assert_selector ".chat-deadline-policy[open]"
      assert_in_delta 0, page.evaluate_script("document.querySelector('#chat_messages_list').scrollTop"), 1
    end
  end

  test "reading older messages between disclosure toggles overrides pending scroll restoration" do
    Prosopite.pause do
      20.times { |index| @ride.chat_messages.create!(user: @ride.user, body: "History #{index}. " * 10) }
    end
    page.current_window.resize_to(390, 420)
    visit ride_post_path(@ride, tab: "chat")
    assert_at_bottom

    # Read older history and close the disclosure before the opening toggle's
    # next animation frame. Neither toggle may later restore the old bottom.
    page.evaluate_async_script <<~JS
      const done = arguments[0];
      const details = document.querySelector('.chat-deadline-policy');
      const summary = details.querySelector('summary');
      const messages = document.querySelector('#chat_messages_list');
      details.addEventListener('toggle', () => {
        messages.scrollTop = 0;
        messages.dispatchEvent(new Event('scroll'));
        details.addEventListener('toggle', () => {
          requestAnimationFrame(() => requestAnimationFrame(done));
        }, {once: true});
        summary.click();
      }, {once: true});
      summary.click();
    JS

    assert_no_selector ".chat-deadline-policy[open]"
    assert_in_delta 0, page.evaluate_script("document.querySelector('#chat_messages_list').scrollTop"), 1
  end

  private

  def assert_readable_message_area
    line_height = find(".chat-message-body", match: :first).evaluate_script("parseFloat(getComputedStyle(this).lineHeight)")
    assert_operator find("#chat_messages_list").evaluate_script("this.clientHeight"), :>=, line_height
  end

  def assert_at_bottom
    assert_selector "#chat_messages_list" do |list|
      list.evaluate_script("this.scrollHeight - this.scrollTop - this.clientHeight <= 1")
    end
  end

  def assert_chat_fits(height, top: 0)
    page.document.synchronize(errors: [ Minitest::Assertion ]) do
      bounds = page.evaluate_script("(() => { const r = document.querySelector('.trip-chat').getBoundingClientRect(); return {top: r.top, height: r.height, bottom: document.querySelector('#chat_message_form').getBoundingClientRect().bottom}; })()")
      assert_in_delta top, bounds["top"], 1
      assert_in_delta height, bounds["height"], 1
      assert_operator bounds["bottom"], :<=, top + height + 1
    end
  end
end
