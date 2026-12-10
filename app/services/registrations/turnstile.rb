# frozen_string_literal: true

require "net/http"

module Registrations
  class Turnstile
    ACTION = "signup"
    HOSTNAME = "pasabaya.app"
    SITEVERIFY_URL = URI("https://challenges.cloudflare.com/turnstile/v0/siteverify").freeze
    TEST_SITE_KEY = "1x00000000000000000000AA"
    TEST_SECRET_KEY = "1x0000000000000000000000000000000AA"

    class << self
      def site_key
        return TEST_SITE_KEY if test_keys?

        credential(:site_key).presence if secret_key.present?
      end

      def verify(token)
        return :unavailable unless site_key.present?
        return :rejected unless token.is_a?(String) && token.present? && token.length <= 2048

        result = siteverify(token, secret_key)
        return :unavailable unless result.is_a?(Hash)
        return :unavailable if (Array(result["error-codes"]) & %w[invalid-input-secret missing-input-secret internal-error]).any?
        return :rejected unless result["success"] == true && expected_context?(result)

        test_keys? ? :verified : consume(token)
      rescue SocketError, IOError, SystemCallError, Timeout::Error, Net::ProtocolError, OpenSSL::SSL::SSLError, JSON::ParserError
        :unavailable
      end

      private

      def test_keys?
        Rails.env.local?
      end

      def secret_key
        test_keys? ? TEST_SECRET_KEY : credential(:secret_key)
      end

      def credential(name)
        Rails.application.credentials.dig(:turnstile, name)
      end

      def expected_context?(result)
        # Cloudflare's public test secret returns example.com and omits the action.
        return result["hostname"] == "example.com" && result["action"].nil? if test_keys?

        result["hostname"] == HOSTNAME && result["action"] == ACTION
      end

      def consume(token)
        # Siteverify's replay detection can lag across Cloudflare data centers.
        cache = Rails.cache
        key = "turnstile/signup/#{Digest::SHA256.hexdigest(token)}"
        marker = SecureRandom.uuid
        written = cache.write(key, marker, expires_in: 5.minutes, unless_exist: true)
        return :unavailable if written.nil?
        return :rejected unless written

        # Solid Cache can report a failed conditional write as successful.
        # Confirm the marker with a fresh local cache so it reads from the shared store.
        stored_marker = if cache.respond_to?(:with_local_cache)
          cache.with_local_cache { cache.read(key) }
        else
          cache.read(key)
        end
        stored_marker == marker ? :verified : :unavailable
      end

      def siteverify(token, secret)
        request = Net::HTTP::Post.new(SITEVERIFY_URL)
        request.set_form_data(secret: secret, response: token)
        response = Net::HTTP.start(SITEVERIFY_URL.host, SITEVERIFY_URL.port, use_ssl: true,
          open_timeout: 2, write_timeout: 2, read_timeout: 3) { |http| http.request(request) }
        JSON.parse(response.body) if response.is_a?(Net::HTTPSuccess)
      end
    end
  end
end
