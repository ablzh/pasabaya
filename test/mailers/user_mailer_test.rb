require "test_helper"

class UserMailerTest < ActionMailer::TestCase
  include Rails.application.routes.url_helpers

  setup do
    @driver = users(:one)
  end

  test "welcome guides new members without including their submitted name" do
    untrusted_text = "Claim a prize"
    untrusted_url = "https://promo.example.test"
    @driver.first_name = "#{untrusted_text} #{untrusted_url}"
    mail = UserMailer.welcome(@driver)

    assert_equal [ @driver.email_address ], mail.to
    bodies = [ mail.html_part.body.decoded, mail.text_part.body.decoded ]
    [ mail.subject, *bodies ].each do |content|
      assert_not_includes content, untrusted_text
      assert_not_includes content, untrusted_url
    end
    bodies.each do |body|
      assert_includes body, ride_posts_url(**UserMailer.default_url_options)
      assert_includes body, new_ride_post_url(**UserMailer.default_url_options)
      assert_includes body, settings_profile_url(**UserMailer.default_url_options)
    end
  end

  test "community survey includes survey url, facebook link, upou context and personal signoff in both formats" do
    mail = UserMailer.with(user_id: @driver.id).community_survey

    assert_equal [ @driver.email_address ], mail.to
    assert_equal "Help shape what we build next for Pasabaya (10-min survey)", mail.subject
    [ mail.html_part, mail.text_part ].each do |part|
      body = part.body.decoded
      assert_includes body, @driver.first_name
      assert_includes body, UserMailer::COMMUNITY_SURVEY_URL
      assert_includes body, UserMailer::FACEBOOK_PAGE_URL
      assert_includes body, "University of the Philippines Open University (UPOU)"
      assert_includes body, "Founder of Pasabaya.app &"
      assert_includes body, "UPOU Student"
    end
  end

  test "queued community survey is not sent to a deleted or banned account" do
    UserMailer.with(user_id: @driver.id).community_survey.deliver_later
    @driver.update_column(:deleted_at, Time.current)

    assert_no_emails do
      perform_enqueued_jobs
    end

    @driver.update_columns(deleted_at: nil, banned_at: Time.current)
    UserMailer.with(user_id: @driver.id).community_survey.deliver_later

    assert_no_emails do
      perform_enqueued_jobs
    end
  end

  test "community survey is not sent when recipient does not exist" do
    assert_no_emails do
      UserMailer.with(user_id: -1).community_survey.deliver_now
    end
  end

  test "credential mail contains only fragment links" do
    @driver.update!(unconfirmed_email: "member-change@example.test")
    reset = CredentialLinkRequest.issue!(@driver, :password_reset_v2)
    confirmation = CredentialLinkRequest.issue!(@driver, :email_confirmation_v2)
    [ [ PasswordsMailer.reset(reset.id), reset_password_path, @driver.email_address ],
      [ UserMailer.email_confirmation(confirmation.id), email_confirmation_path, @driver.unconfirmed_email ] ].each do |mail, path, email|
      assert_equal [ email ], mail.to
      url = URI(Nokogiri::HTML.fragment(mail.html_part.body.decoded).css("a[href]").find { |a| URI(a["href"]).path == path }["href"])
      assert_nil url.query
      assert_predicate url.fragment, :present?
      assert_includes mail.text_part.body.decoded, url.to_s
    end
  end

  CredentialLinkRequest::LIFETIMES.each_key do |kind|
    test "queued #{kind} deliveries skip replaced credentials, including pre-release jobs" do
      @driver.update!(unconfirmed_email: "member-change@example.test")
      if kind == :password_reset_v2
        PasswordsMailer.reset(@driver).deliver_later
      else
        UserMailer.with(user: @driver).email_confirmation.deliver_later
      end
      CredentialLinkRequest.issue!(@driver, kind).enqueue_email
      @driver.update!(password: "rotated-credential")
      CredentialLinkRequest.issue!(@driver, kind)
      assert_no_emails { perform_enqueued_jobs }
    end
  end

  test "expired signup requests are neither mailed nor retained by the cleanup" do
    request = RegistrationRequest.create!(email_address: "expired@example.test")
    UserMailer.registration_link(request.id).deliver_later

    travel RegistrationRequest::LINK_LIFETIME + 1.second do
      assert_no_emails do
        perform_enqueued_jobs
      end

      fresh_request = RegistrationRequest.create!(email_address: "fresh@example.test")
      RegistrationRequest.purge_expired!
      assert_not RegistrationRequest.exists?(request.id)
      assert RegistrationRequest.exists?(fresh_request.id)
    end
  end
end
