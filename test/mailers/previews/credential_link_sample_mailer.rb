class CredentialLinkSampleMailer < ApplicationMailer
  def reset
    @reset_url = reset_password_url(anchor: "preview")
    mail(to: "member@example.test", subject: "Reset your password", template_path: "passwords_mailer")
  end

  def email_confirmation
    @user = User.new(first_name: "Member")
    @confirmation_url = email_confirmation_url(anchor: "preview")
    mail(to: "member@example.test", subject: "Confirm your new email address", template_path: "user_mailer")
  end
end
