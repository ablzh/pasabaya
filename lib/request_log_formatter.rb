# frozen_string_literal: true

class RequestLogFormatter < ActiveSupport::Logger::SimpleFormatter
  # Rails filters parameter hashes, but request starts, redirects and routing errors also print URLs.
  LEGACY_LINK = %r{(/(?:passwords|email/confirmations|community_memberships/verify|subscribers)/)[^/?#\s"'<>]+}
  LINK_FRAGMENT = %r{(/(?:passwords/reset|email/confirmation|sign_up/complete))\#[^\s"'<>]+}
  URL_QUERY = %r{(/[^\s"'<>?#]*)\?[^\s"'<>]+}

  def call(...)
    super.gsub(URL_QUERY, '\1?[FILTERED]')
      .gsub(LINK_FRAGMENT, '\1#[FILTERED]')
      .gsub(LEGACY_LINK) do |path|
        case path
        when "/passwords/new", "/passwords/reset" then path
        else "#{Regexp.last_match(1)}[FILTERED]"
        end
      end
  end
end
