class RegistrationRequest < ApplicationRecord
  LINK_LIFETIME = 30.minutes

  normalizes :email_address, with: ->(email) { User.normalize_value_for(:email_address, email) }
  attr_readonly :email_address

  validates :email_address, presence: true
  validates :email_address, length: { maximum: 254 }, format: { with: URI::MailTo::EMAIL_REGEXP }, allow_blank: true
  validate do
    errors.add(:email_address, :reserved_email) if User.reserved_email_address?(email_address)
  end

  generates_token_for :registration, expires_in: LINK_LIFETIME

  scope :pending, -> { where("created_at > ?", LINK_LIFETIME.ago) }
  scope :awaiting_email_delivery, -> { pending.where(email_delivery_pending: true) }

  def self.purge_expired!
    where(created_at: ..LINK_LIFETIME.ago).delete_all
  end

  def enqueue_email_delivery
    RegistrationLinkDeliveryJob.perform_later(id)
  rescue SolidQueue::Job::EnqueueError => error
    # The recurring sweep can enqueue this request while the link is still valid.
    Rails.logger.error("Registration link enqueue failed id=#{id} error=#{error.class.name}")
  end
end
