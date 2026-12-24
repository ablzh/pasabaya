require "test_helper"
require "timeout"

class ConcurrentCredentialChangesTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  test "a reset during the deletion challenge invalidates the request before recording intent" do
    user = User.create!(email_address: "delete-race@example.test", password: "original", first_name: "A", last_name: "Member")
    sign_in_as(user)
    replacement = User.new(password: "replacement").password_digest.to_s
    hash_secret = BCrypt::Engine.method(:hash_secret)
    reset = ->(*args) {
      assert_not User.connection_pool.with_connection(&:transaction_open?)
      hash_secret.call(*args).tap do
        user.update_columns(password_digest: replacement)
        user.sessions.destroy_all
      end
    }
    with_stubbed_method(BCrypt::Engine, :hash_secret, reset) do
      delete settings_user_path, params: { password_challenge: "original" }
    end
    assert_response :unprocessable_content
    assert_not user.reload.deleted?
    assert_empty File.read(Users::DeletionRegistry.path)
  ensure
    user&.destroy!
  end

  test "checking a challenge and hashing its replacement run outside the write transaction" do
    user = User.create!(email_address: "settings-lock@example.test", password: "original", first_name: "A", last_name: "Member")
    sign_in_as(user)
    hash_secret = BCrypt::Engine.method(:hash_secret)
    checked = []
    observe = ->(secret, *args) {
      assert_not User.connection_pool.with_connection(&:transaction_open?)
      checked << secret
      hash_secret.call(secret, *args)
    }
    with_stubbed_method(BCrypt::Engine, :hash_secret, observe) do
      patch settings_password_path, params: { user: { password_challenge: "incorrect", password: "replacement", password_confirmation: "replacement" } }
      assert_response :unprocessable_content
      patch settings_password_path, params: { user: { password_challenge: "original", password: "replacement", password_confirmation: "replacement" } }
      assert_redirected_to settings_profile_path
    end
    assert_equal %w[incorrect original replacement], checked
    assert user.reload.authenticate("replacement")
  ensure
    user&.destroy!
  end

  test "revocation after a successful challenge prevents the settings write" do
    user = User.create!(email_address: "settings-revoke@example.test", password: "original", first_name: "A", last_name: "Member")
    sign_in_as(user)
    hash_secret = BCrypt::Engine.method(:hash_secret)
    revoke = ->(*args) {
      hash_secret.call(*args).tap { user.sessions.destroy_all }
    }
    with_stubbed_method(BCrypt::Engine, :hash_secret, revoke) do
      patch settings_email_path, params: { user: { password_challenge: "original", unconfirmed_email: "pending@example.test" } }
    end
    assert_response :unprocessable_content
    assert_nil user.reload.unconfirmed_email
    assert_empty user.credential_link_requests
  ensure
    user&.destroy!
  end

  test "a credential change during password hashing invalidates the earlier challenge" do
    user = User.create!(email_address: "settings-race@example.test", password: "original", first_name: "A", last_name: "Member")
    sign_in_as(user)
    hash_secret = BCrypt::Engine.method(:hash_secret)
    change_email = ->(secret, *args) {
      user.update!(email_address: "confirmed-elsewhere@example.test") if secret == "replacement"
      hash_secret.call(secret, *args)
    }
    with_stubbed_method(BCrypt::Engine, :hash_secret, change_email) do
      patch settings_password_path, params: { user: { password_challenge: "original", password: "replacement", password_confirmation: "replacement" } }
    end
    assert_response :unprocessable_content
    assert_equal "confirmed-elsewhere@example.test", user.reload.email_address
    assert user.authenticate("original")
  ensure
    user&.destroy!
  end

  test "a concurrent recovery and email confirmation commit only one credential change" do
    original = "simultaneous-recovery@example.test"
    pending = "simultaneous-change@example.test"
    user = User.create!(email_address: original, unconfirmed_email: pending, password: "old-credential", first_name: "A", last_name: "Member")
    session = user.sessions.create!
    reset = CredentialLinkRequest.issue!(user, :password_reset_v2).generate_token_for(:password_reset_v2)
    confirmation = CredentialLinkRequest.issue!(user, :email_confirmation_v2).generate_token_for(:email_confirmation_v2)
    ready = Queue.new
    start = Queue.new
    workers = [
      [ reset_password_path, { token: reset, password: "new-credential", password_confirmation: "new-credential" } ],
      [ email_confirmation_path, { token: confirmation } ]
    ].map do |path, attributes|
      Thread.new do
        client = ActionDispatch::Integration::Session.new(Rails.application)
        ready << true
        start.pop
        client.post(path, params: attributes)
        URI(client.response.location).path
      end
    end

    destinations = Timeout.timeout(10) do
      workers.each { ready.pop }
      workers.each { start << true }
      workers.map(&:value)
    end
    user.reload
    assert_nil user.unconfirmed_email
    if user.authenticate("new-credential")
      assert_equal [ new_session_path, settings_profile_path ], destinations
      assert_equal original, user.email_address
      assert_not user.sessions.exists?(session.id)
    else
      assert_equal [ new_password_path, new_session_path ], destinations
      assert user.authenticate("old-credential")
      assert_equal pending, user.email_address
      assert user.sessions.exists?(session.id)
    end
  ensure
    workers&.each { start << true }
    workers&.each { |worker| worker.join(10) }
    user&.destroy!
  end
end
