# frozen_string_literal: true

require "test_helper"
require_relative "../../test_helpers/rate_limit_test_helper"

class Settings::ProfilesControllerTest < ActionDispatch::IntegrationTest
  include RateLimitTestHelper

  setup do
    @user = users(:one)
    sign_in_as(@user)
  end

  test "invalid avatar renders field errors and retains the saved avatar and entered name" do
    @user.avatar.attach(io: StringIO.new(Vips::Image.black(2, 2).pngsave_buffer), filename: "avatar.png", content_type: "image/png")
    original_blob_id = @user.avatar.blob.id
    file = Tempfile.new([ "invalid-avatar", ".txt" ])
    file.write("Not an image")
    file.rewind

    patch settings_profile_url, params: { user: { first_name: "Entered name", avatar: Rack::Test::UploadedFile.new(file.path, "text/plain") } }

    assert_response :unprocessable_content
    assert_select "input[name='user[first_name]'][value='Entered name']"
    assert_select "#user_avatar_error", text: /\S/
    assert_select "img[data-avatar-preview-target='preview']"
    assert_equal original_blob_id, @user.reload.avatar.blob.id
  ensure
    file&.close!
  end

  test "a valid new avatar and invalid profile fields render the saved photo without storing the replacement" do
    existing = Vips::Image.black(2, 2).pngsave_buffer
    @user.avatar.attach(io: StringIO.new(existing), filename: "current.png", content_type: "image/png")
    original_id = @user.avatar.blob.id

    assert_no_difference "ActiveStorage::Blob.count" do
      patch settings_profile_url, params: { user: { first_name: "", avatar: uploaded_avatar(existing) } },
        headers: { "Accept" => "#{Mime[:turbo_stream]}, text/html" }
      assert_response :unprocessable_content
      assert_equal "text/html", response.media_type
    end
    assert_select "img[data-avatar-preview-target='preview']"
    assert_equal original_id, @user.reload.avatar.blob.id
  end

  test "corrupt image is rejected without replacing the saved avatar" do
    file = Tempfile.new([ "corrupt-avatar", ".png" ])
    file.binmode
    file.write("\x89PNG\r\n\x1A\n".b + "broken image data")
    file.rewind

    patch settings_profile_url, params: { user: { avatar: Rack::Test::UploadedFile.new(file.path, "image/png") } }

    assert_response :unprocessable_content
    assert_select "#user_avatar_error", text: /\S/
    assert_not @user.reload.avatar.attached?
  ensure
    file&.close!
  end

  test "failed storage write preserves the saved profile and schedules cleanup of the partial upload" do
    original = Vips::Image.black(2, 2).pngsave_buffer
    @user.avatar.attach(io: StringIO.new(original), filename: "current.png", content_type: "image/png")
    original_id = @user.avatar.blob.id
    original_name = @user.first_name
    service = ActiveStorage::Blob.service
    write = service.method(:upload)
    partial_write = ->(key, *) { write.call(key, StringIO.new("partial")); raise Errno::ENOSPC }

    assert_difference("PendingBlobPurge.count", 1) do
      with_stubbed_method(service, :upload, partial_write) do
        patch settings_profile_url, params: { user: { first_name: "Changed", avatar: uploaded_avatar(original) } }
      end
    end
    assert_response :unprocessable_content
    assert_select "#user_avatar_error", text: /\S/
    assert_select "#user_first_name[value='Changed']"
    assert_equal original_name, @user.reload.first_name
    assert_equal original_id, @user.avatar.blob.id
    assert_equal original, @user.avatar.download

    pending = PendingBlobPurge.sole
    assert service.exist?(pending.key)
    perform_enqueued_jobs(only: PurgeAbandonedBlobJob) { PurgeAbandonedBlobJob.sweep }
    assert_not service.exist?(pending.key)
  end

  test "omitting the avatar keeps it and an explicitly empty avatar removes it" do
    @user.avatar.attach(io: StringIO.new(Vips::Image.black(2, 2).pngsave_buffer), filename: "current.png", content_type: "image/png")
    original_id = @user.avatar.blob.id
    patch settings_profile_path, params: { user: { first_name: "Changed" } }
    assert_redirected_to settings_profile_path
    assert_equal original_id, @user.reload.avatar.blob.id

    patch settings_profile_path, params: { user: { avatar: "" } }
    assert_redirected_to settings_profile_path
    assert_not @user.reload.avatar.attached?
  end

  test "multipart avatars accept each supported image type and keep proxy reads accessible" do
    image = Vips::Image.black(8, 8)
    %w[jpeg png webp].each do |format|
      upload = uploaded_avatar(image.write_to_buffer(".#{format}"), format)
      patch settings_profile_url, params: { user: { avatar: upload } }
      assert_redirected_to settings_profile_url
      assert_equal "image/#{format}", @user.reload.avatar.content_type
    end

    sign_out
    get url_for(@user.avatar.variant(:thumb))
    assert_response :success
    assert_equal "image/webp", response.media_type
    get rails_storage_redirect_path(@user.avatar.blob)
    assert_response :redirect
    follow_redirect!
    assert_response :success
  end

  test "profile accepts file uploads only and keeps the old avatar on rejection" do
    original = Vips::Image.black(12, 12).pngsave_buffer
    @user.avatar.attach(io: StringIO.new(original), filename: "original.png", content_type: "image/png")
    original_blob_id = @user.avatar.blob.id
    other = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(original), filename: "other.png", content_type: "image/png")
    animated = Vips::Image.black(4, 4).join(Vips::Image.black(4, 4) + 100, :vertical).webpsave_buffer(page_height: 4)
    invalid = [ other.signed_id, uploaded_avatar("x" * (User::AVATAR_MAX_BYTES + 1)),
      uploaded_avatar(Vips::Image.black(User::AVATAR_MAX_EDGE + 1, 1).pngsave_buffer), uploaded_avatar(animated, "webp"),
      fixture_file_upload("two-frame-avatar.png", "image/png") ]
    invalid.each do |upload|
      assert_no_difference "ActiveStorage::Blob.count" do
        patch settings_profile_url, params: { user: { avatar: upload } }
        assert_response :unprocessable_content
      end
      assert_equal original_blob_id, @user.reload.avatar.blob.id
    end
  end

  test "a multipart JPEG at the file size limit is accepted" do
    jpeg = Vips::Image.black(4, 4).jpegsave_buffer.ljust(User::AVATAR_MAX_BYTES, "\0")
    patch settings_profile_path, params: { user: { avatar: uploaded_avatar(jpeg, "jpeg") } }
    assert_redirected_to settings_profile_path
    assert_equal User::AVATAR_MAX_BYTES, @user.reload.avatar.blob.byte_size
  end

  test "legacy storage write URLs and unauthenticated profile uploads create no stored data" do
    sign_out
    service = ActiveStorage::Blob.service
    key = ActiveStorage::Blob.generate_unique_secure_token
    data = Vips::Image.black(2, 2).pngsave_buffer
    checksum = ActiveStorage.checksum_implementation.base64digest(data)
    token = ActiveStorage.verifier.generate({ key: key, content_type: "image/png", content_length: data.bytesize,
      checksum: checksum, service_name: service.name }, purpose: :blob_token, expires_in: 5.minutes)

    assert_no_difference "ActiveStorage::Blob.count" do
      post "/rails/active_storage/direct_uploads", params: { blob: { filename: "image.png", content_type: "image/png", byte_size: data.bytesize, checksum: checksum } }
      assert_response :not_found
      put "/rails/active_storage/disk/#{token}", params: data, headers: { "Content-Type" => "image/png" }
      assert_response :not_found
      patch settings_profile_url, params: { user: { avatar: uploaded_avatar(data) } }
      assert_redirected_to new_session_path
    end
    assert_not service.exist?(key)
  end

  test "upload limit counts attempted replacements per account and allows other profile edits" do
    with_rate_limit_cache do
      5.times do
        patch settings_profile_path, params: { user: { avatar: uploaded_avatar("invalid") } }
        assert_response :unprocessable_content
      end
      assert_no_difference "ActiveStorage::Blob.count" do
        patch settings_profile_path, params: { user: { avatar: uploaded_avatar(Vips::Image.black(2, 2).pngsave_buffer) } }
        assert_response :too_many_requests
      end
      patch settings_profile_path, params: { user: { first_name: "Updated" } }
      assert_redirected_to settings_profile_path
      assert_equal "Updated", @user.reload.first_name
    end
  end

  test "removes facebook_profile_url and hides profile action" do
    assert @user.safe_facebook_profile_url?
    assert_nil @user.registration_accepted_at

    patch settings_profile_url, params: {
      user: {
        facebook_profile_url: ""
      }
    }

    assert_redirected_to settings_profile_url
    assert_predicate flash[:notice], :present?

    @user.reload
    assert_nil @user.facebook_profile_url
    assert_nil @user.registration_accepted_at
    assert_nil @user.registration_policy_version
    assert_not @user.safe_facebook_profile_url?

    get user_url(@user)
    assert_response :success
    assert_select "main a[href*='facebook.com']", count: 0
  end

  test "rejects updating to an unsafe facebook_profile_url" do
    patch settings_profile_url, params: {
      user: {
        facebook_profile_url: "javascript:alert(1)"
      }
    }

    assert_response :unprocessable_content
    assert_select "#user_facebook_profile_url[aria-invalid='true'][aria-describedby~='user_facebook_profile_url_error']"
    assert_select "#user_facebook_profile_url_error", text: /\S/
  end

  test "allows updating profile with unchanged legacy invalid facebook_profile_url" do
    @user.update_columns(facebook_profile_url: "http://legacy.facebook.com/outdated:8080")

    patch settings_profile_url, params: {
      user: {
        first_name: "Newname",
        facebook_profile_url: "http://legacy.facebook.com/outdated:8080"
      }
    }

    assert_redirected_to settings_profile_url
    assert_predicate flash[:notice], :present?
    @user.reload
    assert_equal "Newname", @user.first_name
    assert_equal "http://legacy.facebook.com/outdated:8080", @user.facebook_profile_url
  end

  test "validates changed names while allowing edits to a profile with a legacy name" do
    legacy_name = "legacy.example.test"
    @user.update_columns(first_name: legacy_name)

    assert_no_changes -> { @user.reload.last_name } do
      patch settings_profile_path, params: { user: { first_name: legacy_name, last_name: "promo.example.test" } }
    end
    assert_response :unprocessable_content
    assert_select "#user_last_name[aria-invalid='true']"
    assert_select "#user_first_name[aria-invalid='true']", count: 0

    patch settings_profile_path, params: { user: { first_name: legacy_name, last_name: "O’Connor Jr." } }

    assert_redirected_to settings_profile_path
    @user.reload
    assert_equal legacy_name, @user.first_name
    assert_equal "O’Connor Jr.", @user.last_name
  end

  private

  def uploaded_avatar(bytes, format = "png")
    Rack::Test::UploadedFile.new(StringIO.new(bytes), "image/#{format}", original_filename: "avatar.#{format}")
  end
end
