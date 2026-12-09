class RegistrationLinkDeliveryJob < ApplicationJob
  queue_as :default
  limits_concurrency to: 1, key: ->(request_id) { request_id }, on_conflict: :discard

  def perform(request_id)
    registration = RegistrationRequest.awaiting_email_delivery.find_by(id: request_id)
    return unless registration
    return unless deliver_link(request_id)

    registration.update!(email_delivery_pending: false)
  end

  private

  def deliver_link(request_id)
    UserMailer.registration_link(request_id).deliver_now
    true
  rescue Net::SMTPError, Net::ProtocolError, SocketError, IOError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError => error
    # The recurring sweep retries requests that still have delivery pending.
    Rails.logger.error("Registration link delivery failed id=#{request_id} error=#{error.class.name}")
    false
  end
end
