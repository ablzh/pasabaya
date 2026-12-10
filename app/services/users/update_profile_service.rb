module Users
  class UpdateProfileService
    def initialize(user, attributes)
      @user = user
      @attributes = attributes
    end

    def call
      @user.assign_attributes(@attributes.except(:avatar))
      return @user.save(context: :profile_update) unless @attributes.key?(:avatar)

      case upload = @attributes[:avatar]
      when nil, ""
        @user.avatar = nil
        @user.save(context: :profile_update)
      when ActionDispatch::Http::UploadedFile
        replace_avatar(upload)
      else
        @user.errors.add(:avatar, :unsupported_image, message: "must be an uploaded image")
        false
      end
    ensure
      @user.attachment_changes.delete("avatar") if @user.errors.any?
    end

    private

    def replace_avatar(upload)
      if upload.size > User::AVATAR_MAX_BYTES
        @user.errors.add(:avatar, :file_too_large, message: "must be at most 5 MiB")
        return false
      end

      @user.avatar = upload
      return false unless @user.valid?(:profile_update)

      blob = @user.avatar.blob
      blob.save!
      begin
        @user.attachment_changes.fetch("avatar").upload
      rescue IOError, SystemCallError, ActiveStorage::IntegrityError => error
        Rails.logger.warn("Avatar upload failed blob_id=#{blob.id} error=#{error.class.name}")
        @user.errors.add(:avatar, :storage_unavailable, message: "could not be saved. Try again.")
        return false
      end

      # Reload the current attachment under lock. The uploaded bytes have already
      # passed avatar validation, so only the current profile fields need rechecking.
      saved = User.transaction do
        @user.reload(lock: true)
        @user.assign_attributes(@attributes.except(:avatar))
        next false unless @user.valid?(:profile_update)

        @user.avatar = blob
        @user.save(validate: false)
      end
    ensure
      if blob&.persisted? && !saved
        ActiveStorage::Blob.transaction do
          unless blob.attachments.exists?
            PendingBlobPurge.record!(blob)
            blob.destroy!
          end
        end
      end
    end
  end
end
