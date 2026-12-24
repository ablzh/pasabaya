class UserMailer < ApplicationMailer
  COMMUNITY_SURVEY_URL = "https://docs.google.com/forms/d/e/1FAIpQLScCxjDpIGTzJe6KZ3cFCMwgkqDwWIghUgNAwt1dSiia-7dpGQ/viewform".freeze
  FACEBOOK_PAGE_URL = "https://www.facebook.com/people/Pasabayaapp-Carpooling-for-the-Community/61589209230043/".freeze

  def welcome(user)
    mail(to: user.email_address, subject: "Welcome to Pasabaya.app! Let's beat the traffic together") do |format|
      format.text
      format.html { render layout: "branded_mailer" }
    end
  end

  def registration_link(request_id)
    registration = RegistrationRequest.pending.find_by(id: request_id)
    return unless registration
    return if User.exists?(email_address: registration.email_address)

    @registration_url = complete_registration_url(anchor: registration.generate_token_for(:registration))
    mail(to: registration.email_address, subject: "Confirm your email to sign up for Pasabaya") do |format|
      format.text
      format.html { render layout: "branded_mailer" }
    end
  end

  def email_confirmation(request_id = nil)
    request = CredentialLinkRequest.for_delivery(request_id, :email_confirmation_v2)
    return unless request

    @user = request.user
    @confirmation_url = email_confirmation_url(anchor: request.generate_token_for(:email_confirmation_v2))

    mail(
      to: @user.unconfirmed_email,
      subject: "Confirm your new email address"
    )
  end

  def community_survey
    @user = params[:user_id] ? User.find_by(id: params[:user_id]) : params[:user]
    return if @user.nil? || @user.access_blocked? || @user.banned_at.present?

    @survey_url = params[:survey_url] || COMMUNITY_SURVEY_URL
    @facebook_url = FACEBOOK_PAGE_URL

    mail(to: @user.email_address, subject: "Help shape what we build next for Pasabaya (10-min survey)")
  end
end
