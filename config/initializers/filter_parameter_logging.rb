# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc, :contact_reference,
  :body, :notes, :reason, :"cf-turnstile-response"
]

# Rails also publishes query values in the controller's structured parameters.
module RequestParameterLogPrivacy
  def filtered_parameters
    super.tap { |filtered| filtered.except!(*query_parameters.keys) unless query_string.empty? }
  end

  private

  # Rails' default debug message includes the entire unparseable body.
  def log_parse_error_once
    return if @parse_error_logged

    @parse_error_logged = true
    logger&.debug("Error occurred while parsing request parameters")
  end
end

ActiveSupport.on_load(:action_dispatch_request) do
  prepend RequestParameterLogPrivacy

  # The JSON parser includes input bytes in its exception. Keep the standard
  # 400 response while giving Rails' exception logger a safe cause chain.
  parse_json = parameter_parsers.fetch(:json)
  safe_json_parser = lambda do |body|
    parse_json.call(body)
  rescue ActiveSupport::JSON.parse_error, EncodingError
    raise ActionDispatch::Http::Parameters::ParseError, "Invalid JSON request body", cause: nil
  end
  self.parameter_parsers = parameter_parsers.merge(json: safe_json_parser)
end
