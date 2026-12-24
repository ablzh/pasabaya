class NotificationsChannel < ApplicationCable::Channel
  extend Turbo::Streams::Broadcasts, Turbo::Streams::StreamName
  include Turbo::Streams::StreamName::ClassMethods

  def subscribed
    stream_name = verified_stream_name_from_params
    allowed_streams = [
      self.class.send(:stream_name_from, [ current_user, :notifications ]),
      self.class.send(:stream_name_from, [ current_user, :chats ])
    ]
    if active_session? && allowed_streams.include?(stream_name)
      stream_from stream_name, coder: ActiveSupport::JSON do |data|
        deliver_or_reject(data)
      end
    else
      reject
    end
  end

  def deliver_or_reject(data)
    if active_session? && User.where(id: current_user.id, banned_at: nil).exists?
      current_user.reload
      fragment = Nokogiri::HTML.fragment(data.to_s)
      return unless booking_events_available?(fragment) && route_alerts_available?(fragment) && chat_previews_available?(fragment)

      transmit refresh_badge(fragment, data)
    else
      stop_all_streams
      reject
    end
  end

  private

  def refresh_badge(fragment, data)
    template = fragment.at_css('turbo-stream[targets="[data-notification-count]"] template')
    return data unless template

    count = Notification.inbox_for(current_user).unread.count
    return data if template.text.to_i == count

    template.inner_html = ApplicationController.render(partial: "notifications/count", locals: { count: count })
    fragment.to_html
  end

  def chat_previews_available?(fragment)
    return false unless senders_available?(fragment)

    ids = fragment.css("[data-ride-id]").filter_map { |node| node["data-ride-id"].presence }
    return true if ids.empty?

    rides = RidePost.where(id: ids)
    rides.size == ids.uniq.size && rides.all? { |ride| ride.user_authorized_for_chat?(current_user) }
  end

  def booking_events_available?(fragment)
    ids = fragment.css("[data-booking-event-id]").filter_map { |node| node["data-booking-event-id"].presence }.uniq
    return true if ids.empty?

    events = Notification.inbox_for(current_user).where(id: ids, event_name: Notification::BOOKING_EVENTS)
      .where.not(notifiable_id: Booking.canceled.select(:id))
    return false unless events.count == ids.size

    !fragment.at_css("[data-controller='flash-toasts']") || events.all?(&:current_booking_event?)
  end

  def route_alerts_available?(fragment)
    ids = fragment.css("[data-route-alert-id]").filter_map { |node| node["data-route-alert-id"].presence }
    return true if ids.empty?

    Notification.inbox_for(current_user).where(id: ids, event_name: "route.alert").count == ids.uniq.size
  end
end
