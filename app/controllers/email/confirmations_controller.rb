class Email::ConfirmationsController < ApplicationController
  include CredentialLinkLanding

  allow_unauthenticated_access
  before_action :protect_credential_link

  def show
  end

  def create
    if CredentialLinkRequest.redeem(submitted_token, :email_confirmation_v2, &:confirm_email)
      target_path = authenticated? ? settings_profile_path : new_session_path
      redirect_to target_path, notice: "Email address confirmed!", status: :see_other
    else
      obsolete
    end
  end

  def obsolete
    redirect_to settings_profile_path, alert: "This email confirmation link is invalid or expired. Sign in and request a new one in Account Settings.", status: :see_other
  end
end
