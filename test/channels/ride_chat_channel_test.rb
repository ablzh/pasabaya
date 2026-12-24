# frozen_string_literal: true

require "test_helper"

class RideChatChannelTest < ActionCable::Channel::TestCase
  setup do
    @ride = ride_posts(:one)
    @driver = @ride.user
    @passenger = users(:two)
    @booking = bookings(:one)
  end

  test "the deletion journal blocks open sessions without waiting for a disconnect" do
    session = @driver.sessions.create!
    stub_connection current_user: @driver, current_session: session
    signed = Turbo::StreamsChannel.signed_stream_name([ @ride, :chat ])
    subscribe signed_stream_name: signed
    assert subscription.confirmed?
    Users::DeletionRegistry.record!(@driver, deleted_at: Time.current)
    assert Session.exists?(session.id)
    subscription.deliver_or_reject(@ride, signed, "private")
    assert_empty transmissions
    assert subscription.rejected?
  end

  test "a review stops an already connected stream" do
    stub_connection current_user: @driver, current_session: @driver.sessions.create!
    signed = Turbo::StreamsChannel.signed_stream_name([ @ride, :chat ])
    subscribe signed_stream_name: signed
    assert subscription.confirmed?
    @ride.update_columns(chat_review: :restricted)
    subscription.deliver_or_reject(@ride, signed, "private")
    assert_empty transmissions
    assert subscription.rejected?
  end

  test "subscribes when user is driver and stream is verified" do
    stub_connection current_user: @driver, current_session: @driver.sessions.create!
    signed = Turbo::StreamsChannel.signed_stream_name([ @ride, :chat ])

    subscribe signed_stream_name: signed
    assert subscription.confirmed?
  end

  test "subscribes when user is confirmed passenger" do
    @booking.update_columns(status: Booking.statuses[:accepted])
    stub_connection current_user: @passenger, current_session: @passenger.sessions.create!
    signed = Turbo::StreamsChannel.signed_stream_name([ @ride, :chat ])

    subscribe signed_stream_name: signed
    assert subscription.confirmed?
  end

  test "rejects subscription when user is not confirmed passenger or driver" do
    stub_connection current_user: @passenger, current_session: @passenger.sessions.create!
    signed = Turbo::StreamsChannel.signed_stream_name([ @ride, :chat ])

    subscribe signed_stream_name: signed
    assert subscription.rejected?
  end

  test "rejects subscription when signed stream name is invalid" do
    stub_connection current_user: @driver, current_session: @driver.sessions.create!

    subscribe signed_stream_name: "tampered_stream_name"
    assert subscription.rejected?
  end

  test "stops transmission and rejects subscription when passenger booking is canceled" do
    @booking.update_columns(status: Booking.statuses[:accepted])
    stub_connection current_user: @passenger, current_session: @passenger.sessions.create!
    signed = Turbo::StreamsChannel.signed_stream_name([ @ride, :chat ])

    subscribe signed_stream_name: signed
    assert subscription.confirmed?

    # Cancel the booking
    @booking.update_columns(status: Booking.statuses[:canceled])

    # Attempt delivery
    subscription.deliver_or_reject(@ride, signed, "<div>hello</div>")

    # The subscription should not transmit the message to the canceled user
    assert_empty transmissions
    assert subscription.rejected?
  end

  test "subscribes with ActiveSupport::JSON coder so broadcasts deliver unescaped HTML" do
    called_with_coder = nil
    active_handler = nil

    interceptor = Module.new do
      define_method(:stream_from) do |stream, *args, coder: nil, &blk|
        called_with_coder = coder
        active_handler = coder ? ->(msg) { blk.call(coder.decode(msg)) } : blk
        super(stream, *args)
      end
    end

    ActionCable::Channel::ChannelStub.prepend(interceptor)

    stub_connection current_user: @driver, current_session: @driver.sessions.create!
    signed = Turbo::StreamsChannel.signed_stream_name([ @ride, :chat ])
    subscribe signed_stream_name: signed
    assert_equal ActiveSupport::JSON, called_with_coder

    html_content = %(<turbo-stream action="append" target="chat_messages_list"><template><div>Hello</div></template></turbo-stream>)
    raw_payload = ActiveSupport::JSON.encode(html_content)
    active_handler.call(raw_payload)

    assert_equal 1, transmissions.size
    assert_equal html_content, transmissions.last
  end

  test "stops transmission and rejects subscription when user is banned after connecting" do
    @booking.update_columns(status: Booking.statuses[:accepted])
    stub_connection current_user: @passenger, current_session: @passenger.sessions.create!
    signed = Turbo::StreamsChannel.signed_stream_name([ @ride, :chat ])

    subscribe signed_stream_name: signed
    assert subscription.confirmed?

    # Ban the user in another request
    @passenger.update_columns(banned_at: Time.current)

    # Attempt delivery
    subscription.deliver_or_reject(@ride, signed, "<div>hello</div>")

    assert_empty transmissions
    assert subscription.rejected?
  end

  test "stops transmission when the connecting session is revoked" do
    session = @driver.sessions.create!
    stub_connection current_user: @driver, current_session: session
    signed = Turbo::StreamsChannel.signed_stream_name([ @ride, :chat ])
    subscribe signed_stream_name: signed
    assert subscription.confirmed?

    session.destroy!
    subscription.deliver_or_reject(@ride, signed, "private message")
    assert_empty transmissions
    assert subscription.rejected?
  end
end
