class Settings::ProfilesController < Settings::BaseController
  def show
    @user = Current.user
  end

  def update
    @user = Current.user
    @user.assign_attributes(profile_params)
    if @user.save(context: :profile_update)
      redirect_to settings_profile_path, notice: "Profile updated successfully.", status: :see_other
    else
      # Discard only the rejected upload so rendering and retrying keep the saved avatar.
      @user.attachment_changes.delete("avatar") if @user.errors[:avatar].any?
      render :show, status: :unprocessable_content
    end
  end

  private

  def profile_params
    params.expect(user: [ :first_name, :last_name, :facebook_profile_url, :avatar, :gender ])
  end
end
