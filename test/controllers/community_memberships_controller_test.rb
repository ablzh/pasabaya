# frozen_string_literal: true

require "test_helper"

class CommunityMembershipsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @community = communities(:one) # accenture.com
    @user = User.create!(
      email_address: "test_candidate@example.com",
      password: "password",
      first_name: "Candidate",
      last_name: "User",
      facebook_profile_url: "https://facebook.com/candidate"
    )
  end

  test "renewal preserves the full verification window across the hourly sweep" do
    member = community_memberships(:one)
    member.update_columns(expires_at: 1.hour.ago)
    sign_in_as(member.user)
    post community_memberships_url(@community), params: { institutional_email: member.institutional_email }
    assert_nil member.reload.expires_at
    token = member.generate_token_for(:verification)
    travel 23.hours do
      CommunityMembership.revoke_expired!
      get verify_community_membership_url(token: token)
      assert member.reload.verified?
    end
  end

  test "create requires authentication" do
    post community_memberships_url(@community), params: { institutional_email: "cand@accenture.com" }
    assert_response :see_other
    assert_redirected_to new_session_url
  end

  test "create enqueues verification email and redirects with notice" do
    sign_in_as(@user)
    assert_enqueued_emails 1 do
      post community_memberships_url(@community), params: { institutional_email: "cand@accenture.com" }
    end
    assert_response :see_other
    assert_redirected_to community_url(@community)
    assert_predicate flash[:notice], :present?

    membership = @user.community_memberships.find_by(community: @community)
    assert_not_nil membership
    assert_not membership.verified?
  end

  test "verification and resend forms disclose email use and profile badge visibility" do
    sign_in_as(@user)
    get community_url(@community)

    assert_response :success
    assert_select "#community_verification_form[aria-describedby='community_verification_privacy_notice']"
    assert_select "#community_verification_privacy_notice", text: /institutional email.*badge.*logged-in members/
    assert_select "#community_verification_privacy_notice a[href=?]", privacy_path

    @user.community_memberships.create!(community: @community, institutional_email: "cand@accenture.com")
    get community_url(@community)

    assert_response :success
    assert_select "#community_verification_resend_form[aria-describedby='community_verification_privacy_notice']"
    assert_select "#community_verification_privacy_notice a[href=?]", privacy_path
  end

  test "create rejects mismatched email domain" do
    sign_in_as(@user)
    assert_no_emails do
      post community_memberships_url(@community), params: { institutional_email: "cand@otherdomain.com" }
    end
    assert_response :unprocessable_content
    assert_select "#institutional_email_error", text: /#{Regexp.escape(@community.domain)}/
    assert_select "input#institutional_email[value='cand@otherdomain.com']"
  end

  test "verify confirms membership with valid token" do
    membership = CommunityMembership.create!(
      user: @user,
      community: @community,
      institutional_email: "cand@accenture.com"
    )
    token = membership.generate_token_for(:verification)

    sign_in_as(@user)
    get verify_community_membership_url(token: token)

    assert_redirected_to community_url(@community)
    assert_predicate flash[:notice], :present?
    assert membership.reload.verified?
  end

  test "a stale verification cannot confirm the replacement mailbox" do
    membership = @user.community_memberships.create!(community: @community, institutional_email: "first@accenture.com")
    token = membership.generate_token_for(:verification)
    stale = CommunityMembership.find(membership.id)
    membership.update!(institutional_email: "second@accenture.com")
    assert_raises(ActiveRecord::RecordInvalid) { stale.verify! }
    get verify_community_membership_url(token: token)
    assert_redirected_to root_url
    assert_not membership.reload.verified?
    get verify_community_membership_url(token: membership.generate_token_for(:verification))
    assert membership.reload.verified?
  end

  test "verify rejects invalid token" do
    get verify_community_membership_url(token: "invalid-token-123")
    assert_redirected_to root_url
    assert_predicate flash[:alert], :present?
  end

  test "destroy revokes membership" do
    membership = CommunityMembership.create!(
      user: @user,
      community: @community,
      institutional_email: "cand@accenture.com",
      verified_at: Time.current
    )
    sign_in_as(@user)

    delete community_membership_url(@community, membership)
    assert_response :see_other
    assert_redirected_to community_url(@community)
    assert_predicate flash[:notice], :present?

    assert membership.reload.revoked_at.present?
    assert_not membership.verified?
  end
end
