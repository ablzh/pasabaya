class PasswordsController < ApplicationController
  include CredentialLinkLanding

  allow_unauthenticated_access
  before_action :protect_credential_link, only: %i[edit update obsolete]
  rate_limit to: 10, within: 3.minutes, name: "ip", only: :create, with: -> { redirect_to new_password_path, alert: "Too many password reset requests. Please try again in a few minutes.", status: :see_other }
  rate_limit to: 1, within: 1.minute, name: "recipient-minute", only: :create,
    by: -> { email_rate_limit_key(params[:email_address]) }, with: :reset_instructions_sent
  rate_limit to: 5, within: 1.hour, name: "recipient-hour", only: :create,
    by: -> { email_rate_limit_key(params[:email_address]) }, with: :reset_instructions_sent

  def new
  end

  def create
    link = User.transaction do
      user = User.where(deleted_at: nil).lock.find_by(email_address: params[:email_address])
      CredentialLinkRequest.issue!(user, :password_reset_v2) if user
    end
    link&.enqueue_email

    reset_instructions_sent
  end

  def edit
    @user = User.new
  end

  def obsolete
    invalid_reset_link
  end

  def update
    @token = submitted_token
    saved = CredentialLinkRequest.redeem(@token, :password_reset_v2) do |user|
      @user = user
      user.assign_attributes(params.permit(:password, :password_confirmation))
      user.save_password_change
    end
    return invalid_reset_link if saved.nil?

    if saved
      redirect_to new_session_path, notice: "Password has been reset.", status: :see_other
    else
      render :edit, status: :unprocessable_content
    end
  end

  private
    def reset_instructions_sent
      redirect_to new_session_path, notice: "If an account uses this email address, we’ll send password reset instructions. Check your inbox and spam folder.", status: :see_other
    end

    def invalid_reset_link
      redirect_to new_password_path, alert: "Password reset link is invalid or has expired. Request a new reset link below.", status: :see_other
    end
end
