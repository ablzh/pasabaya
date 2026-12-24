class Notification < ApplicationRecord
  belongs_to :recipient, class_name: "User"
  belongs_to :actor, class_name: "User", optional: true
  belongs_to :notifiable, polymorphic: true
  belongs_to :route_subscription, optional: true

  enum :delivery_status, { pending: 0, delivered: 1, failed: 2, retired: 3 }, default: :pending

  validates :event_name, presence: true
  validates :delivery_key, presence: true, uniqueness: true
  validates :delivery_status, presence: true

  after_create_commit :enqueue_delivery
  after_update_commit :broadcast_unread_count, if: :saved_change_to_read_at?

  scope :unread, -> { where(read_at: nil) }
  scope :read, -> { where.not(read_at: nil) }
  scope :recent, -> { order(created_at: :desc, id: :desc) }

  BOOKING_EVENTS = %w[booking.requested booking.accepted].freeze

  def self.inbox_for(user)
    rows = where(recipient_id: user.id).where.not(delivery_status: :retired)
    requests = Booking.pending.where(ride_post_id: RidePost.where(user_id: user.id, status: [ :active, :fulfilled ],
      requests_closed_at: nil).before_booking_cutoff.select(:id))
    participation = Booking.where(passenger_id: user.id)
    confirmed = participation.accepted.where(ride_post_id: RidePost.where(status: [ :active, :fulfilled, :completed ]).select(:id))
    canceled = participation.canceled.where.not(accepted_at: nil)
    rows.where.not(event_name: BOOKING_EVENTS)
      .or(rows.where(event_name: "booking.requested", notifiable_type: "Booking", notifiable_id: requests.select(:id)))
      .or(rows.where(event_name: "booking.accepted", notifiable_type: "Booking", notifiable_id: confirmed.select(:id)))
      .or(rows.where(event_name: "booking.accepted", notifiable_type: "Booking", notifiable_id: canceled.select(:id))
        .where.not(delivered_at: nil))
  end

  def self.refresh_booking_inboxes(booking_ids)
    return if booking_ids.empty?

    ActiveRecord.after_all_transactions_commit do
      recipients = where(notifiable_type: "Booking", notifiable_id: booking_ids, event_name: BOOKING_EVENTS).select(:recipient_id)
      User.where(id: recipients).find_each do |user|
        Turbo::StreamsChannel.broadcast_refresh_to([ user, :notifications ]) unless user.access_blocked?
      rescue StandardError => error
        Rails.logger.warn("Inbox refresh failed recipient_id=#{user.id} error=#{error.class.name}")
      end
    rescue StandardError => error
      Rails.logger.warn("Inbox refresh failed error=#{error.class.name}")
    end
  end

  def canceled_confirmation?
    event_name == "booking.accepted" && notifiable.is_a?(Booking) && notifiable.canceled?
  end

  def current_booking_event?
    return true unless BOOKING_EVENTS.include?(event_name)

    booking = notifiable
    return false unless booking.is_a?(Booking)

    ride = booking.ride_post
    return false unless ride&.published?

    if event_name == "booking.requested"
      booking.pending? && ride.user_id == recipient_id && actor_id == booking.passenger_id &&
        !ride.booking_requests_closed? && ride.driver_eligible? && ride.schedule_accepts_requests? &&
        ride.authorized_for_booking?(actor)
    else
      booking.accepted? && booking.passenger_id == recipient_id && actor_id == ride.user_id && ride.authorized_viewer?(recipient)
    end
  end

  EMAIL_EVENTS = %w[
    booking.requested
    booking.accepted
    booking.canceled
    ride.canceled
    incident.resolved
    route.alert
  ].freeze

  def mark_as_read!
    update!(read_at: Time.current) unless read_at?
  end

  def read?
    read_at.present?
  end

  def summary
    case event_name
    when "booking.requested"
      "#{actor&.display_first_name || 'A passenger'} requested a seat on your ride."
    when "booking.accepted"
      if canceled_confirmation?
        "Confirmed on #{notifiable.accepted_at.to_fs(:long)}. This booking was later canceled."
      else
        "Your seat request has been confirmed!"
      end
    when "booking.declined"
      "Your seat request was declined by the driver."
    when "booking.expired"
      "Your seat request expired without confirmation"
    when "route.alert"
      "A driver posted a matching ride for your route alert!"
    when "booking.canceled"
      "#{actor&.display_first_name || 'A user'} canceled their seat booking."
    when "ride.canceled"
      "A ride you had booked has been canceled by the driver."
    when "review.requested"
      "Please review your recent trip."
    when "incident.resolved"
      if (decision = incident_decision)
        "A no-show report about your participation was #{decision.status}."
      else
        "An incident report was resolved."
      end
    else
      event_name.humanize
    end
  end

  def toast_type
    return "info" if canceled_confirmation?
    return incident_decision.upheld? ? "warning" : "info" if incident_decision

    case event_name
    when "booking.accepted", "route.alert"
      "success"
    when "booking.canceled", "ride.canceled", "booking.declined", "booking.expired"
      "warning"
    else
      "info"
    end
  end

  def incident_decision
    notifiable if event_name == "incident.resolved" && notifiable.is_a?(NoShowIncidentDecision)
  end

  def incident_booking_restriction_summary
    return unless (decision = incident_decision)

    if decision.booking_freeze_until.present?
      "When this decision was made, new booking requests were paused until #{decision.booking_freeze_until.to_fs(:long)}."
    else
      "No booking restriction was active when this decision was made."
    end
  end

  def route_alert_available?
    return true unless event_name == "route.alert"

    ride = notifiable
    subscription = route_subscription
    ride.is_a?(RidePost) && subscription.present? && subscription.fulfilled? &&
      subscription.user_id == recipient_id && subscription.ride_post_id == ride.id &&
      subscription.matches_ride?(ride.reload)
  end

  def deliver!
    # NotificationDeliveryJob serializes delivery per notification through Solid Queue.
    # Keep transport calls outside SQLite write transactions.
    return unless ready_for_delivery?

    if EMAIL_EVENTS.include?(event_name) && recipient&.email_address.present? && email_delivered_at.nil?
      NotificationMailer.with(notification: self).event_notification.deliver_now
      update!(email_delivered_at: Time.current)
    end

    return if BOOKING_EVENTS.include?(event_name) && !ready_for_delivery?

    Turbo::StreamsChannel.broadcast_prepend_to(
      [ recipient, :notifications ],
      target: "notifications_list",
      partial: "notifications/notification",
      locals: { notification: self }
    )

    if BOOKING_EVENTS.include?(event_name)
      update_column(:delivered_at, Time.current)
      return unless ready_for_delivery?
    end

    Turbo::StreamsChannel.broadcast_append_to(
      [ recipient, :notifications ],
      target: "toast-container",
      partial: "notifications/toast",
      locals: { notification: self }
    )

    broadcast_unread_count
    update!(delivery_status: :delivered, delivered_at: Time.current)

  rescue StandardError => e
    if persisted? && !retired?
      begin
        update_column(:delivery_status, Notification.delivery_statuses[:failed])
      rescue StandardError
        nil
      end
    end
    raise e
  end

  private

  def ready_for_delivery?
    reload
    return false if delivered? || retired?

    ActiveRecord::Associations::Preloader.new(records: [ self ], associations: [ :recipient, :actor ]).call
    unless current_booking_event?
      update_column(:delivery_status, delivered_at? ? :delivered : :retired)
      return false
    end
    return false if recipient.access_blocked? || actor&.access_blocked?

    route_alert_available?
  end

  def broadcast_unread_count
    Turbo::StreamsChannel.broadcast_update_to(
      [ recipient, :notifications ],
      targets: "[data-notification-count]",
      partial: "notifications/count",
      locals: { count: Notification.inbox_for(recipient).unread.count }
    )
  end

  def enqueue_delivery
    job = NotificationDeliveryJob.perform_later(id)
    raise ActiveJob::EnqueueError, "Notification was not enqueued" unless job
  rescue StandardError => error
    # The committed pending row remains available to NotificationRecoveryJob.
    Rails.logger.error("Notification enqueue failed id=#{id} error=#{error.class.name}")
  end
end
