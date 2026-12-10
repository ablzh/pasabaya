require "test_helper"
require "timeout"

class ConcurrentCredentialChangesTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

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
