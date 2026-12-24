class Session < ApplicationRecord
  belongs_to :user

  before_create :verify_current_credentials

  after_destroy_commit :disconnect_live_connections

  private

  def verify_current_credentials
    account = User.lock.find(user_id)
    if account.access_blocked? || account.password_digest != user.password_digest || account.email_address != user.email_address
      errors.add(:base, "Sign in again with the current credentials.")
      throw :abort
    end
  end

  def disconnect_live_connections
    ActionCable.server.remote_connections.where(current_user: user, current_session: self).disconnect(reconnect: false)
  rescue StandardError => error
    # Revocation has committed. Each channel rechecks this session before transmitting.
    Rails.logger.warn("Session disconnect broadcast failed error=#{error.class.name}")
  end
end
