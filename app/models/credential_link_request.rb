class CredentialLinkRequest < ApplicationRecord
  LIFETIMES = { password_reset_v2: 15.minutes, email_confirmation_v2: 7.days }.freeze

  belongs_to :user
  enum :kind, { password_reset_v2: 0, email_confirmation_v2: 1 }
  validates :kind, presence: true, uniqueness: { scope: :user_id }
  validates :credential_fingerprint, presence: true

  LIFETIMES.each do |purpose, lifetime|
    generates_token_for(purpose, expires_in: lifetime) { [ credential_fingerprint, created_at.iso8601(6) ] }
  end

  def self.issue!(user, kind)
    user.with_lock do
      previous = user.credential_link_requests.find_by(kind: kind)
      if previous&.password_reset_v2? && previous.current?
        previous.update!(email_enqueue_pending: true)
        next previous
      end

      previous&.destroy!

      request = user.credential_link_requests.build(kind: kind)
      request.credential_fingerprint = request.current_fingerprint
      request.save!
      request
    end
  end

  def self.maintain!
    transaction do
      expired_emails = email_confirmation_v2.where(created_at: ..LIFETIMES.fetch(:email_confirmation_v2).ago)
      # A replacement deletes its predecessor in the same database transaction.
      User.where(id: expired_emails.select(:user_id)).update_all(unconfirmed_email: nil)
      expired_emails.delete_all
      password_reset_v2.where(created_at: ..LIFETIMES.fetch(:password_reset_v2).ago).delete_all
    end
    where(email_enqueue_pending: true).includes(:user).find_each(&:enqueue_email)
  end

  def self.for_delivery(id, purpose)
    return unless id.is_a?(Integer)

    request = includes(:user).find_by(id: id, kind: purpose)
    request if request&.current?
  end

  def self.redeem(token, purpose)
    return unless token.is_a?(String)

    transaction do
      request = lock.find_by_token_for(purpose, token)
      next unless request && request.kind == purpose.to_s

      request.user = User.lock.find(request.user_id)
      next unless request.current?

      if yield(request.user)
        request.destroy!
        true
      else
        false
      end
    end
  end

  def enqueue_email
    return false unless current?

    delivery = email_confirmation_v2? ? UserMailer.email_confirmation(id) : PasswordsMailer.reset(id)
    raise ActiveJob::EnqueueError unless delivery.deliver_later

    self.class.where(id: id).update_all(email_enqueue_pending: false)
    true
  rescue ActiveJob::EnqueueError, SolidQueue::Job::EnqueueError => error
    Rails.logger.error("Credential email enqueue failed request_id=#{id} error=#{error.class.name}")
    false
  end

  def current?
    !user.deleted? && created_at > LIFETIMES.fetch(kind.to_sym).ago &&
      (!email_confirmation_v2? || user.unconfirmed_email.present?) &&
      credential_fingerprint == current_fingerprint
  end

  def current_fingerprint
    Digest::SHA256.hexdigest([ user.password_digest, user.email_address, (user.unconfirmed_email if email_confirmation_v2?) ].to_json)
  end
end
