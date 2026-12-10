module TurnstileTestHelper
  TURNSTILE_TOKEN = "XXXX.DUMMY.TOKEN.XXXX".freeze
  PASSING_RESPONSE = { "success" => true, "hostname" => "example.com" }.freeze

  def signup_params(user_attributes)
    { user: user_attributes, "cf-turnstile-response" => TURNSTILE_TOKEN }
  end

  def with_turnstile_response(result = PASSING_RESPONSE, &block)
    with_stubbed_method(Registrations::Turnstile, :siteverify, result, &block)
  end

  def with_production_turnstile(secret_key: "synthetic-secret", cache: ActiveSupport::Cache::MemoryStore.new)
    credentials = { site_key: "synthetic-site-key", secret_key: secret_key }
    verifier = Registrations::Turnstile
    with_stubbed_method(verifier, :test_keys?, false) do
      with_stubbed_method(verifier, :credential, ->(name) { credentials.fetch(name) }) do
        with_stubbed_method(Rails, :cache, cache) { yield }
      end
    end
  end
end
