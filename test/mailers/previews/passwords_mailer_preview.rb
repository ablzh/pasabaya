class PasswordsMailerPreview < ActionMailer::Preview
  def reset
    CredentialLinkSampleMailer.reset
  end
end
