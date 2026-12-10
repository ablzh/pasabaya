module CredentialLinkLanding
  extend ActiveSupport::Concern

  private

  def protect_credential_link
    no_store
    response.headers["Referrer-Policy"] = "no-referrer"
    set_meta_tags og: { url: request.base_url + request.path } unless action_name == "obsolete"
  end

  def submitted_token
    request.request_parameters["token"]
  end
end
