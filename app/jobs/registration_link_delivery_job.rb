class RegistrationLinkDeliveryJob < ApplicationJob
  queue_as :default
  limits_concurrency to: 1, key: ->(request_id) { request_id }, on_conflict: :discard

  def perform(request_id)
    registration = RegistrationRequest.awaiting_email_delivery.find_by(id: request_id)
    return unless registration

    UserMailer.registration_link(request_id).deliver_now
    registration.update!(email_delivery_pending: false)
  end
end
