class Settings::EmailsController < Settings::BaseController
  rate_limit to: 5, within: 10.minutes, name: "account", only: :update,
    by: -> { Current.user.id }, with: :reject_rate_limited_request
  rate_limit to: 1, within: 1.minute, name: "recipient-minute", only: :update,
    by: -> { email_rate_limit_key(email_params[:unconfirmed_email]) }, with: :reject_rate_limited_request
  rate_limit to: 5, within: 1.hour, name: "recipient-hour", only: :update,
    by: -> { email_rate_limit_key(email_params[:unconfirmed_email]) }, with: :reject_rate_limited_request

  def update
    attributes = email_params
    link = with_current_password(attributes.delete(:password_challenge)) do
      @user.assign_attributes(attributes)
      CredentialLinkRequest.issue!(@user, :email_confirmation_v2) if @user.save(context: :email_change)
    end
    if link
      if link.enqueue_email
        redirect_to settings_profile_path, notice: "Confirmation link sent to #{@user.unconfirmed_email}.", status: :see_other
      else
        redirect_to settings_profile_path, alert: "Email delivery is delayed. We’ll retry while your confirmation link is valid.", status: :see_other
      end
    else
      render "settings/profiles/show", formats: [ :html ], status: :unprocessable_content
    end
  end

  private

  def email_params
    params.expect(user: [ :password_challenge, :unconfirmed_email ])
  end
end
