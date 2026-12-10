require "test_helper"

class Email::ConfirmationsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    @user.update!(unconfirmed_email: "new-confirmed@example.test")
    @request = CredentialLinkRequest.issue!(@user, :email_confirmation_v2)
    @token = @request.generate_token_for(:email_confirmation_v2)
  end

  test "only an explicit confirmation with the proof in the body changes the address" do
    original = @user.email_address
    get email_confirmation_path, params: { token: @token }
    assert_response :success
    assert_includes response.headers.fetch("Cache-Control"), "no-store"
    assert_equal "no-referrer", response.headers.fetch("Referrer-Policy")
    assert_not_includes response.body, @token
    assert_equal original, @user.reload.email_address
    post email_confirmation_path(token: @token)
    assert_redirected_to settings_profile_path
    assert_equal original, @user.reload.email_address

    post email_confirmation_path, params: { token: @token }
    assert_redirected_to new_session_path
    assert_equal "new-confirmed@example.test", @user.reload.email_address
    assert_nil @user.unconfirmed_email
    post email_confirmation_path, params: { token: @token }
    assert_redirected_to settings_profile_path
  end

  test "settings hides expired pending addresses independently of the cleanup schedule" do
    sign_in_as(@user)
    get settings_profile_path
    assert_response :success
    assert_includes css_select("#email_change_form").sole.text, @user.unconfirmed_email
    assert_select "#email_change_user_unconfirmed_email[value=?]", @user.unconfirmed_email
    travel 8.days do
      get settings_profile_path
      assert_response :success
      assert_not_includes css_select("#email_change_form").sole.text, @user.unconfirmed_email
      assert_empty css_select("#email_change_user_unconfirmed_email").sole["value"].to_s
    end
  end

  test "confirmation is rejected after account deletion" do
    assert Users::AnonymizeService.call(@user)
    assert_empty @user.credential_link_requests
    post email_confirmation_path, params: { token: @token }
    assert_redirected_to settings_profile_path
    assert_match(/@deleted\.pasabaya\.app\z/, @user.reload.email_address)
  end

  test "recovery and a later request for the same address do not revive an old confirmation" do
    recovery = CredentialLinkRequest.issue!(@user, :password_reset_v2).generate_token_for(:password_reset_v2)
    post reset_password_path, params: { token: recovery, password: "new-password", password_confirmation: "new-password" }
    assert_nil @user.reload.unconfirmed_email
    @user.update!(unconfirmed_email: "new-confirmed@example.test")
    latest = CredentialLinkRequest.issue!(@user, :email_confirmation_v2)
    post email_confirmation_path, params: { token: @token }
    assert_redirected_to settings_profile_path
    post email_confirmation_path, params: { token: latest.generate_token_for(:email_confirmation_v2) }
    assert_redirected_to new_session_path
  end
end
