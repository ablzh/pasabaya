class RegistrationsController < ApplicationController
  TURNSTILE_UNAVAILABLE = "The security check is temporarily unavailable. Please try again later.".freeze

  allow_unauthenticated_access only: %i[ new create edit complete ]
  before_action :redirect_if_authenticated, only: %i[ new create edit complete ]
  before_action :build_registration_request, only: :create
  invisible_captcha only: :create, honeypot: :contact_reference, scope: :user
  before_action :set_turnstile_site_key, only: %i[ new create ]
  before_action :verify_turnstile, only: :create
  rate_limit to: 1, within: 1.minute, name: "recipient-minute", only: :create,
    by: :registration_recipient_key, with: :registration_instructions_sent
  rate_limit to: 5, within: 1.hour, name: "recipient-hour", only: :create,
    by: :registration_recipient_key, with: :registration_instructions_sent
  before_action :read_registration_token, only: %i[ edit complete ]

  def new
    @registration_request = RegistrationRequest.new
  end

  def create
    unless User.exists?(email_address: @registration_request.email_address)
      return render :new, status: :unprocessable_content unless @registration_request.save

      @registration_request.enqueue_email_delivery
    end

    registration_instructions_sent
  end

  def edit
    return render :edit unless @registration_token

    registration = RegistrationRequest.pending.find_by_token_for(:registration, @registration_token)
    return invalid_registration_link unless registration

    @user = User.new(email_address: registration.email_address)
    respond_to do |format|
      format.html
      format.turbo_stream do
        render turbo_stream: turbo_stream.update("registration_completion", partial: "registrations/account_form",
          locals: { user: @user, registration_token: @registration_token })
      end
    end
  end

  def complete
    @user = Registrations::CompleteService.call(token: @registration_token, attributes: registration_params)
    return invalid_registration_link unless @user
    return render :edit, status: :unprocessable_content unless @user.persisted?

    unless start_new_session_for(@user)
      return redirect_to new_session_path, alert: "This account has been deleted.", status: :see_other
    end

    enqueue_welcome_email(@user)
    redirect_to root_path, notice: "Welcome to Pasabaya! Your account was successfully created.", status: :see_other
  end

  private

  def enqueue_welcome_email(user)
    raise ActiveJob::EnqueueError unless UserMailer.welcome(user).deliver_later
  rescue ActiveJob::EnqueueError, SolidQueue::Job::EnqueueError => error
    Rails.logger.error("Welcome email enqueue failed user_id=#{user.id} error=#{error.class.name}")
  end

  def redirect_if_authenticated
    if authenticated?
      redirect_to root_path, alert: "You are already signed in.", status: :see_other
    end
  end

  def registration_params
    params.expect(user: [ :first_name, :last_name, :facebook_profile_url, :password, :password_confirmation, :registration_acceptance ])
  end

  def build_registration_request
    @registration_request = RegistrationRequest.new(params.expect(user: [ :email_address ]).merge(email_delivery_pending: true))
  end

  def registration_recipient_key
    email_rate_limit_key(@registration_request.email_address)
  end

  def registration_instructions_sent
    redirect_to sign_up_path, notice: "If this address is available, we'll email you a link to finish signing up. Check your inbox and spam folder.", status: :see_other
  end

  def set_turnstile_site_key
    @turnstile_site_key = Registrations::Turnstile.site_key
    @turnstile_error = TURNSTILE_UNAVAILABLE unless @turnstile_site_key
  end

  def verify_turnstile
    result = Registrations::Turnstile.verify(params[:"cf-turnstile-response"])
    return if result == :verified

    if result == :unavailable
      @turnstile_error = TURNSTILE_UNAVAILABLE
      render :new, status: :service_unavailable
    else
      @turnstile_error = "Complete the security check and try again."
      render :new, status: :unprocessable_content
    end
  end

  def read_registration_token
    no_store
    response.headers["Referrer-Policy"] = "no-referrer"
    set_meta_tags og: { url: complete_registration_url }
    @registration_token = params[:token]
    return if @registration_token.nil? && (request.get? || request.head?)

    invalid_registration_link unless @registration_token.is_a?(String)
  end

  def invalid_registration_link
    redirect_to sign_up_path, alert: "This sign-up link is invalid, expired, or already used. Request a new link or sign in.", status: :see_other
  end
end
