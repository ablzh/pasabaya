# frozen_string_literal: true

require "test_helper"

class ChatMessagesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @ride = ride_posts(:one)
    @driver = @ride.user
    @passenger = users(:two)
    @booking = bookings(:one)
  end

  test "a new passenger can page through all retained messages with tied timestamps" do
    time = 20.minutes.ago
    @ride.chat_messages.insert_all!(101.times.map { |i| { user_id: @driver.id, body: "Earlier #{i}", created_at: time } })
    Bookings::AcceptService.call(@booking, actor: @driver)
    sign_in_as(@passenger)
    ids = @ride.chat_messages.order(:id).ids
    get ride_post_chat_messages_url(@ride), params: { before: ids.second }, as: :json
    assert_response :success
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal [ ids.first ], Nokogiri::HTML.fragment(response.parsed_body.fetch("html")).css("[data-message-id]").map { |node| node["data-message-id"].to_i }
    get ride_post_chat_messages_url(@ride), params: { after: 0 }, as: :json
    assert_equal ids[99], response.parsed_body.fetch("cursor")
    assert response.parsed_body.fetch("more")
    get ride_post_chat_messages_url(@ride), params: { after: ids[99] }, as: :json
    assert_includes response.parsed_body.fetch("html"), "Earlier 100"
    assert_not response.parsed_body.fetch("more")
    get ride_post_chat_messages_url(ride_posts(:two)), params: { before: ids.second }, as: :json
    assert_not_includes response.body, "Earlier 0"
    Bookings::CancelService.call(@booking, actor: @passenger)
    get ride_post_chat_messages_url(@ride), params: { before: ids.second }, as: :json
    assert_response :forbidden
    assert_not_includes response.body, "Earlier 0"
  end

  test "history rechecks the hub and expiry on every batch" do
    @booking.update_columns(status: :accepted, accepted_at: 1.hour.ago)
    @ride.update_columns(visibility: :hub_only, community_id: communities(:two).id)
    sign_in_as(@passenger)
    get ride_post_chat_messages_url(@ride), params: { after: 0 }, as: :json
    assert_response :success
    community_memberships(:two).update_columns(revoked_at: Time.current)
    get ride_post_chat_messages_url(@ride), params: { after: 0 }, as: :json
    assert_response :forbidden
    @ride.update_columns(visibility: :public_ride, departure_time: 32.days.ago)
    get ride_post_chat_messages_url(@ride), params: { after: 0 }, as: :json
    assert_response :forbidden
  end

  test "a cable outage still returns the saved message directly" do
    @booking.update_columns(status: :accepted)
    sign_in_as(@passenger)
    with_stubbed_method(Turbo::StreamsChannel, :broadcast_append_to, ->(*) { raise IOError }) do
      with_stubbed_method(Turbo::StreamsChannel, :broadcast_refresh_to, ->(*) { raise IOError }) do
        assert_difference "ChatMessage.count" do
          post ride_post_chat_messages_url(@ride), params: { chat_message: { body: "Gate 3" } }, as: :turbo_stream
        end
        assert_response :success
        assert_includes response.body, "Gate 3"
        assert ChatReadState.mark_read!(user: @driver, ride_post: @ride, message_id: @ride.chat_messages.last.id)
      end
    end
  end

  test "confirmed passenger can post chat message" do
    @booking.update_columns(status: Booking.statuses[:accepted])
    sign_in_as(@passenger)

    assert_difference -> { @ride.chat_messages.count } => 1 do
      post ride_post_chat_messages_url(@ride), params: {
        chat_message: { body: "I am at the meeting point" }
      }
    end

    assert_response :see_other
    assert_redirected_to ride_post_url(@ride, tab: "chat")
    assert_equal "I am at the meeting point", @ride.chat_messages.last.body
  end

  test "sending a message renders it in the response without waiting for a cable subscription" do
    @booking.update_columns(status: Booking.statuses[:accepted])
    sign_in_as(@passenger)

    post ride_post_chat_messages_url(@ride), params: {
      chat_message: { body: "My message must appear even before the live connection is ready" }
    }, as: :turbo_stream

    assert_response :success
    assert_select 'turbo-stream[action="append"][target="chat_messages_list"]', 1 do
      assert_select ".chat-message", text: /My message must appear even before the live connection is ready/, count: 1
    end
    assert_select 'turbo-stream[action="replace"][target="chat_message_form"]', 1
  end

  test "unconfirmed user cannot post chat message" do
    # Booking is pending
    sign_in_as(@passenger)

    assert_no_difference "ChatMessage.count" do
      post ride_post_chat_messages_url(@ride), params: {
        chat_message: { body: "Unauthorized message" }
      }
    end

    assert_redirected_to ride_post_url(@ride)
  end

  test "unauthenticated user cannot post chat message" do
    post ride_post_chat_messages_url(@ride), params: {
      chat_message: { body: "Unauthenticated message" }
    }

    assert_redirected_to new_session_url
  end

  test "cannot post message after messaging deadline and form reflects expiry" do
    @booking.update_columns(status: Booking.statuses[:accepted])
    @ride.update_columns(departure_time: 25.hours.ago)
    sign_in_as(@passenger)

    assert_no_difference "ChatMessage.count" do
      post ride_post_chat_messages_url(@ride), params: {
        chat_message: { body: "Late message" }
      }, as: :turbo_stream
    end

    assert_response :unprocessable_content
    assert_select "#chat_message_form form", count: 0
    assert_select "#chat_message_form time[datetime='#{@ride.chat_history_unavailable_at.iso8601}']"
  end

  test "cannot post message when chat is expired and redirects with alert" do
    @booking.update_columns(status: Booking.statuses[:accepted])
    @ride.update_columns(departure_time: 35.days.ago)
    sign_in_as(@passenger)

    assert_no_difference "ChatMessage.count" do
      post ride_post_chat_messages_url(@ride), params: {
        chat_message: { body: "Expired message" }
      }
    end

    assert_redirected_to ride_post_url(@ride)
    assert_predicate flash[:alert], :present?
  end

  test "confirmed passenger can post message on canceled trip during coordination window" do
    @booking.update_columns(status: Booking.statuses[:accepted])
    RidePosts::CancelService.call(@ride, actor: @driver)
    sign_in_as(@passenger)

    assert_difference -> { @ride.chat_messages.count } => 1 do
      post ride_post_chat_messages_url(@ride), params: {
        chat_message: { body: "Can we still share a taxi?" }
      }
    end

    assert_redirected_to ride_post_url(@ride, tab: "chat")
    assert_equal "Can we still share a taxi?", @ride.chat_messages.last.body
  end

  test "cannot post message 24 hours after cancellation" do
    @booking.update_columns(status: Booking.statuses[:accepted])
    RidePosts::CancelService.call(@ride, actor: @driver)
    @ride.update_columns(canceled_at: 25.hours.ago)
    @ride.reload
    sign_in_as(@passenger)

    assert_no_difference "ChatMessage.count" do
      post ride_post_chat_messages_url(@ride), params: {
        chat_message: { body: "Too late" }
      }, as: :turbo_stream
    end

    assert_response :unprocessable_content
    assert_select "#chat_message_form form", count: 0
    assert_select "#chat_message_form time[datetime='#{@ride.chat_history_unavailable_at.iso8601}']"
  end
end
