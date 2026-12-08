# frozen_string_literal: true

module Registrations
  class CompleteService
    def self.call(token:, attributes:)
      RegistrationRequest.transaction do
        registration = RegistrationRequest.pending.lock.find_by_token_for(:registration, token)
        next unless registration
        next if User.exists?(email_address: registration.email_address)

        user = User.new(attributes)
        user.email_address = registration.email_address
        user.registration_accepted_at = Time.current
        user.registration_policy_version = User::REGISTRATION_POLICY_VERSION

        if user.save(context: :registration)
          RegistrationRequest.where(email_address: registration.email_address).delete_all
        end

        user
      end
    end
  end
end
