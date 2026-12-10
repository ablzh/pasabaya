class Settings::PasswordsController < Settings::BaseController
  def update
    attributes = password_params
    saved = with_current_password(attributes.delete(:password_challenge)) do
      @user.replace_password(attributes, keep_session: Current.session)
    end
    if saved
      redirect_to settings_profile_path, notice: "Password changed successfully.", status: :see_other
    else
      render "settings/profiles/show", formats: [ :html ], status: :unprocessable_content
    end
  end

  private

  def password_params
    params.expect(user: [ :password_challenge, :password, :password_confirmation ])
  end
end
