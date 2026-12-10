class PasswordsMailer < ApplicationMailer
  def reset(request_id)
    request = CredentialLinkRequest.for_delivery(request_id, :password_reset_v2)
    return unless request

    @reset_url = reset_password_url(anchor: request.generate_token_for(:password_reset_v2))
    mail subject: "Reset your password", to: request.user.email_address
  end
end
