class Settings::BaseController < ApplicationController
  private

  def with_current_password(challenge)
    @user = Current.user
    @user.with_lock do
      if !@user.deleted? && @user.sessions.exists?(Current.session.id) &&
          challenge.is_a?(String) && challenge.present? && @user.authenticate(challenge)
        yield
      else
        @user.errors.add(:password_challenge, :invalid)
        false
      end
    end
  end
end
