class Settings::ProfilesController < Settings::BaseController
  AVATAR_UPLOADS_PER_10_MINUTES = Integer(ENV.fetch("AVATAR_UPLOADS_PER_10_MINUTES", "5"), 10)
  raise ArgumentError, "AVATAR_UPLOADS_PER_10_MINUTES must be positive" unless AVATAR_UPLOADS_PER_10_MINUTES.positive?

  rate_limit to: AVATAR_UPLOADS_PER_10_MINUTES, within: 10.minutes, name: "avatar", only: :update,
    if: -> { profile_params[:avatar].present? }, by: -> { Current.user.id }, with: :reject_rate_limited_request

  def show
    @user = Current.user
  end

  def update
    @user = Current.user
    if Users::UpdateProfileService.new(@user, profile_params).call
      redirect_to settings_profile_path, notice: "Profile updated successfully.", status: :see_other
    else
      render :show, formats: [ :html ], status: :unprocessable_content
    end
  end

  private

  def profile_params
    params.expect(user: [ :first_name, :last_name, :facebook_profile_url, :avatar, :gender ])
  end
end
