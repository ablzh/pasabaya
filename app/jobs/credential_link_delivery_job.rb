class CredentialLinkDeliveryJob < ApplicationJob
  queue_as :default
  limits_concurrency to: 1, key: ->(request_id) { request_id }, on_conflict: :discard

  def perform(request_id)
    request = CredentialLinkRequest.find_by(id: request_id, email_enqueue_pending: true)
    return unless request

    mail = request.email_confirmation_v2? ? UserMailer.email_confirmation(request.id) : PasswordsMailer.reset(request.id)
    mail.deliver_now
    CredentialLinkRequest.where(id: request.id).update_all(email_enqueue_pending: false)
  rescue Net::SMTPError, Net::ProtocolError, SocketError, IOError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError => error
    Rails.logger.warn("Credential email delivery pending request_id=#{request_id} error=#{error.class.name}")
  end
end
