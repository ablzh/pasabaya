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
    assert_enqueued_with job: CredentialLinkDeliveryJob, args: [ @user.credential_link_requests.sole.id ]
    assert_redirected_to new_session_path

    follow_redirect!
    assert_notice "If an account uses this email address"
  end

  test "create for an unknown user redirects but sends no mail" do
    post passwords_path, params: { email_address: "missing-user@example.com" }
    assert_no_enqueued_jobs only: CredentialLinkDeliveryJob
    assert_redirected_to new_session_path

    follow_redirect!
    assert_notice "If an account uses this email address"
  end

  test "edit" do
    get reset_password_path
    assert_includes response.headers.fetch("Cache-Control"), "no-store"
    assert_response :success
  end

  test "edit with invalid password reset token" do
    get "/passwords/obsolete/edit"
    assert_redirected_to new_password_path

    follow_redirect!
    assert_notice "reset link is invalid"
  end

  test "update" do
    assert_changes -> { @user.reload.password_digest } do
      post reset_password_path, params: { token: reset_token, password: "new", password_confirmation: "new" }
      assert_response :see_other
      assert_redirected_to new_session_path
    end

    follow_redirect!
    assert_notice "Password has been reset"
  end

  test "only successful recovery cancels a pending email and every session" do
    @user.update!(unconfirmed_email: "pending@example.test")
    session = @user.sessions.create!
    token = reset_token
    post reset_password_path, params: { token: token, password: "new-password", password_confirmation: "incorrect" }
    assert_response :unprocessable_content
    assert_equal "pending@example.test", @user.reload.unconfirmed_email
    assert @user.sessions.exists?(session.id)

    with_stubbed_method(ActionCable.server, :broadcast, ->(*) { raise ActiveRecord::ConnectionNotEstablished }) do
      post reset_password_path, params: { token: token, password: "new-password", password_confirmation: "new-password" }
    end
    assert_redirected_to new_session_path
    assert @user.reload.authenticate("new-password")
    assert_nil @user.unconfirmed_email
    assert_empty @user.sessions
  end

  test "legacy proofs cannot change credentials on either old routes or new handlers" do
    @user.update!(unconfirmed_email: "pending@example.test")
    credential_state = [ @user.email_address, @user.unconfirmed_email, @user.password_digest ]
    # Rails 8.1 used these User-scoped purposes and payloads before cutover.
    verifier = User.generated_token_verifier
    reset = verifier.generate([ @user.id, @user.password_salt.last(10) ], purpose: [ "User", "password_reset", 15.minutes ].join("\n"), expires_in: 15.minutes)
    confirmation = verifier.generate([ @user.id, @user.unconfirmed_email ], purpose: [ "User", "email_confirmation", 7.days ].join("\n"), expires_in: 7.days)
    replacement = { password: "replacement", password_confirmation: "replacement" }
    get "/passwords/#{reset}/edit"
    assert_redirected_to new_password_path
    put "/passwords/#{reset}", params: replacement
    assert_redirected_to new_password_path
    post reset_password_path, params: replacement.merge(token: reset)
    assert_redirected_to new_password_path
    get "/email/confirmations/#{confirmation}"
    assert_redirected_to settings_profile_path
    post email_confirmation_path, params: { token: confirmation }
    assert_redirected_to settings_profile_path
    assert_equal credential_state, [ @user.reload.email_address, @user.unconfirmed_email, @user.password_digest ]
  end

  test "update succeeds with unchanged legacy invalid facebook_profile_url" do
    @user.update_columns(facebook_profile_url: "http://legacy.facebook.com/outdated:8080")
    token = reset_token

    assert_changes -> { @user.reload.password_digest } do
      post reset_password_path, params: { token: token, password: "new_password_123", password_confirmation: "new_password_123" }
      assert_response :see_other
      assert_redirected_to new_session_path
    end

    follow_redirect!
    assert_notice "Password has been reset"
  end

  test "update with non matching passwords" do
    token = reset_token
    assert_no_changes -> { @user.reload.password_digest } do
      post reset_password_path, params: { token: token, password: "no", password_confirmation: "match" }
      assert_response :unprocessable_content
      assert_select "form[action='#{reset_password_path}']"
    end

    assert_select "#password_confirmation_error", text: /\S/
  end

  private
    def reset_token
      CredentialLinkRequest.issue!(@user, :password_reset_v2).generate_token_for(:password_reset_v2)
    end

    def assert_notice(text)
      assert_select "div", /#{text}/
    end
end
