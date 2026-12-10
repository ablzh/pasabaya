require "test_helper"
require "stringio"

class RequestLogPrivacyTest < ActionDispatch::IntegrationTest
  setup do
    @output = StringIO.new
    @sink = ActiveSupport::Logger.new(@output, level: :info)
    @sink.formatter = RequestLogFormatter.new
    Rails.logger.broadcast_to(@sink)
  end

  teardown { Rails.logger.stop_broadcasting_to(@sink) }

  test "ordinary successful and rejected requests filter private fields and preserve diagnostics" do
    get new_password_path, params: { token: "private-query-marker" }
    assert_response :success

    post ride_post_chat_messages_path(ride_posts(:one)), params: {
      chat_message: { body: "private-chat-marker" }, booking: { pickup_notes: "private-pickup-marker" },
      trip_review: { notes: "private-review-marker" }, no_show_incident: { decision_reason: "private-decision-marker" }
    }
    assert_redirected_to new_session_path

    ride = ride_posts(:one)
    sign_in_as(ride.user)
    post ride_post_chat_messages_path(ride), params: { chat_message: { body: "private-success-marker" } }
    assert_redirected_to ride_post_path(ride, tab: "chat")
    post ride_post_chat_messages_path(ride), params: { chat_message: { body: "private-validation-marker" * 50 } }, as: :turbo_stream
    assert_response :unprocessable_content
    assert_includes @output.string, "ChatMessagesController#create"
    assert_includes @output.string, "Parameters:"
    assert_includes @output.string, "[FILTERED]"
    assert_includes @output.string, "Completed 200"
    assert_includes @output.string, "Completed 422"
    refute_match(/private-\w+-marker/, @output.string)
  end

  test "retired or expired URLs are filtered on request start, redirects and routing errors" do
    get "/passwords/private-reset-marker/edit"
    assert_response :redirect
    get "/email/confirmations/private-confirmation-marker"
    assert_response :redirect
    get "/community_memberships/verify/private-membership-marker/missing"
    assert_response :not_found

    assert_includes @output.string, "Started GET"
    assert_includes @output.string, "/passwords/[FILTERED]/edit"
    assert_includes @output.string, "/email/confirmations/[FILTERED]"
    assert_includes @output.string, "/community_memberships/verify/[FILTERED]/missing"
    refute_match(/private-\w+-marker/, @output.string)
  end

  test "unfiltered URL strings in redirects and error messages are safe at the production sink" do
    @sink.info("Redirected to https://example.test/passwords/private-reset-marker/edit?token=private-query-marker")
    @sink.error("Mail link https://example.test/email/confirmation#private-fragment-marker")
    assert_includes @output.string, "/passwords/[FILTERED]/edit?[FILTERED]"
    assert_includes @output.string, "/email/confirmation#[FILTERED]"
    refute_match(/private-\w+-marker/, @output.string)
  end
end
