class Settings::BaseController < ApplicationController
  private

  def with_current_password(attributes)
    @user = Current.user
    challenge = attributes.delete(:password_challenge)
    unless challenge.is_a?(String) && !challenge.empty? && @user.authenticate(challenge)
      @user.errors.add(:password_challenge, :invalid)
      return false
    end

    # Verify the challenge and hash any new password before taking SQLite's writer lock.
    credentials = @user.slice(:password_digest, :email_address, :unconfirmed_email)
    @user.assign_attributes(attributes)
    User.transaction do
      account = User.lock.find(@user.id)
      if account.access_blocked? || account.slice(*credentials.keys) != credentials || !account.sessions.exists?(Current.session.id)
        @user = account
        @user.errors.add(:base, "Your account changed. Reload Settings and try again.")
        next false
      end
      yield
    end
  end
end
