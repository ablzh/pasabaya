class Settings::UsersController < Settings::BaseController
  def destroy
    result = Users::AnonymizeService.call(Current.user) do |accept|
      with_current_password(password_challenge: params[:password_challenge]) { accept.call }
    end

    if result == :rejected
      @user.errors.add(:base, "Unable to record deletion. Please try again.") if @user.errors.empty?
      return render "settings/profiles/show", status: :unprocessable_content
    end

    cookies.delete(:session_id)
    Current.session = nil
    case result
    when :completed
      redirect_to root_path, notice: "Your account has been deleted.", status: :see_other
    when :pending
      redirect_to root_path, notice: "Deletion requested. You’re signed out. We’ll finish deleting your account automatically.", status: :see_other
    else
      redirect_to root_path, alert: "We couldn’t confirm the request. You’re signed out. Contact privacy@pasabaya.app.", status: :see_other
    end
  end
end
