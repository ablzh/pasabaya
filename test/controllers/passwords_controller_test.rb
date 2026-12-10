require "test_helper"

class PasswordsControllerTest < ActionDispatch::IntegrationTest
  setup { @user = User.take }

  test "new" do
    get new_password_path
    assert_response :success
  end

  test "create" do
    post passwords_path, params: { email_address: @user.email_address }
    assert_response :see_other
    assert_enqueued_email_with PasswordsMailer, :reset, args: [ @user ]
    assert_redirected_to new_session_path

    follow_redirect!
    assert_notice "If an account uses this email address"
  end

  test "create for an unknown user redirects but sends no mail" do
    post passwords_path, params: { email_address: "missing-user@example.com" }
    assert_enqueued_emails 0
    assert_redirected_to new_session_path

    follow_redirect!
    assert_notice "If an account uses this email address"
  end

  test "edit" do
    get edit_password_path(@user.password_reset_token)
    assert_response :success
  end

  test "edit with invalid password reset token" do
    get edit_password_path("invalid token")
    assert_redirected_to new_password_path

    follow_redirect!
    assert_notice "reset link is invalid"
  end

  test "update" do
    assert_changes -> { @user.reload.password_digest } do
      put password_path(@user.password_reset_token), params: { password: "new", password_confirmation: "new" }
      assert_response :see_other
      assert_redirected_to new_session_path
    end

    follow_redirect!
    assert_notice "Password has been reset"
  end

  test "only successful recovery cancels a pending email and every session" do
    @user.update!(unconfirmed_email: "pending@example.test")
    session = @user.sessions.create!
    token = @user.password_reset_token
    put password_path(token), params: { password: "new-password", password_confirmation: "incorrect" }
    assert_response :unprocessable_content
    assert_equal "pending@example.test", @user.reload.unconfirmed_email
    assert @user.sessions.exists?(session.id)

    with_stubbed_method(ActionCable.server, :broadcast, ->(*) { raise ActiveRecord::ConnectionNotEstablished }) do
      put password_path(token), params: { password: "new-password", password_confirmation: "new-password" }
    end
    assert_redirected_to new_session_path
    assert @user.reload.authenticate("new-password")
    assert_nil @user.unconfirmed_email
    assert_empty @user.sessions
  end

  test "update succeeds with unchanged legacy invalid facebook_profile_url" do
    @user.update_columns(facebook_profile_url: "http://legacy.facebook.com/outdated:8080")
    token = @user.password_reset_token

    assert_changes -> { @user.reload.password_digest } do
      put password_path(token), params: { password: "new_password_123", password_confirmation: "new_password_123" }
      assert_response :see_other
      assert_redirected_to new_session_path
    end

    follow_redirect!
    assert_notice "Password has been reset"
  end

  test "update with non matching passwords" do
    token = @user.password_reset_token
    assert_no_changes -> { @user.reload.password_digest } do
      put password_path(token), params: { password: "no", password_confirmation: "match" }
      assert_response :unprocessable_content
      assert_select "form[action='#{password_path(token)}']"
    end

    assert_select "#password_confirmation_error", text: /\S/
  end

  private
    def assert_notice(text)
      assert_select "div", /#{text}/
    end
end
