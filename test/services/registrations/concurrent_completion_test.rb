require "test_helper"
require "timeout"

module Registrations
  class ConcurrentCompletionTest < ActiveSupport::TestCase
    self.use_transactional_tests = false

    test "simultaneous submissions of one link create one account and session" do
      email = "concurrent-signup@example.test"
      request = RegistrationRequest.create!(email_address: email)
      token = request.generate_token_for(:registration)
      ready = Queue.new
      start = Queue.new
      workers = 2.times.map do
        Thread.new do
          guest = ActionDispatch::Integration::Session.new(Rails.application)
          ready << true
          start.pop
          guest.post "/sign_up/complete", params: { token: token, user: {
            first_name: "Liza", last_name: "Soberano", password: "password123", password_confirmation: "password123",
            registration_acceptance: "1"
          } }
          [ guest.response.status, URI.parse(guest.response.location).path ]
        end
      end

      outcomes = Timeout.timeout(10) do
        2.times { ready.pop }
        2.times { start << true }
        workers.map(&:value)
      end

      assert_equal [ [ 303, "/" ], [ 303, "/sign_up" ] ], outcomes.sort
      assert_equal 1, User.where(email_address: email).sole.sessions.count
      assert_not RegistrationRequest.exists?(request.id)
    ensure
      2.times { start << true } if start
      workers&.each { |worker| worker.join(10) }
      User.find_by(email_address: email)&.destroy!
      RegistrationRequest.where(email_address: email).delete_all
    end
  end
end
