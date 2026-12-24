# frozen_string_literal: true

module Users
  class AnonymizeService
    class Error < StandardError; end

    def self.call(user, &authorize)
      new(user).call(&authorize)
    end

    def self.replay!
      pending = 0
      finished = 0
      User.where(id: User.pending_deletion_ids).find_each do |account|
        if call(account) == :completed
          finished += 1
        else
          pending += 1
        end
      end
      Rails.logger.info("Account deletion replay completed=#{finished} pending=#{pending}")
      raise Error, "Outstanding account deletions: #{pending}" if pending.positive?

      finished
    end

    def initialize(user)
      @user = user
      @created_at = user.created_at
    end

    def call
      # Settings supplies the password/session check and calls accept inside
      # its transaction. A failed commit cannot roll back the separate journal.
      accepted = block_given? ? yield(method(:accept!)) : User.transaction { accept! }
      return :rejected unless accepted

      User.transaction do
        lock_account!
        unless user.deleted?
          original_email = user.email_address
          original_unconfirmed = user.unconfirmed_email
          avatar_blob = user.avatar.blob if user.avatar.attached?
          scrub_user_profile!(@deleted_at)
          deidentify_retained_history!
          destroy_ephemeral_associations!(original_email, original_unconfirmed)
          record_tombstone!(avatar_blob)
        end
      end
      AccountDeletionTombstone.find_by(user_id: user.id)&.enqueue_avatar_purge
      :completed
    rescue StandardError => error
      Rails.logger.error("Account deletion user_id=#{user.id} error=#{error.class.name}")
      reconcile
    end

    private

    attr_reader :user

    def lock_account!
      user.lock!
      raise Error, "Account has changed" unless user.created_at == @created_at
    end

    def accept!
      lock_account!
      return true if user.deleted?

      @attempted = true
      @deleted_at = Time.iso8601(DeletionRegistry.record!(user, deleted_at: Time.current))
      user.sessions.destroy_all
      user.credential_link_requests.delete_all
      cancel_active_commitments!
      Notification.where(actor_id: user.id).update_all(actor_id: nil)
      true
    end

    def reconcile
      return :completed if User.where(id: user.id, created_at: @created_at).where.not(deleted_at: nil).exists?
      return :pending if @deleted_at || DeletionRegistry.current.recorded?(user)

      :rejected
    rescue StandardError
      @deleted_at ? :pending : (@attempted ? :unknown : :rejected)
    end

    def cancel_active_commitments!
      user.ride_schedules.active.find_each do |schedule|
        RideSchedules::TransitionService.call(schedule: schedule, actor: user, action: :pause)
      end
      # Cancel pending and accepted passenger bookings
      user.bookings.cancelable.find_each do |b|
        Bookings::CancelService.call(b, actor: user)
      end

      # Cancel active and fulfilled driver rides
      RidePosts::CancelService.call_many(user.ride_posts.where(status: %i[active fulfilled]), actor: user)
    end

    def scrub_user_profile!(deleted_at)
      # Collision-resistant unique email using cryptographic randomness
      collision_safe_email = "deleted-#{user.id}-#{SecureRandom.hex(12)}@deleted.pasabaya.app"

      user.update_columns(
        first_name: "Deleted",
        last_name: "User",
        email_address: collision_safe_email,
        unconfirmed_email: nil,
        password_digest: BCrypt::Password.create(SecureRandom.hex(32)),
        facebook_profile_url: nil,
        gender: User.genders[:unspecified],
        banned_at: nil,
        booking_freeze_until: nil,
        deleted_at: deleted_at,
        updated_at: Time.current
      )

      # Detach avatar attachment in database (physical file deleted post-commit)
      user.avatar.detach if user.avatar.attached?
    end

    def deidentify_retained_history!
      user.ride_schedules.update_all(notes: nil)
      # Scrub free-form notes from all departed ride offers created by this user
      user.ride_posts.where.not(notes: nil).update_all(notes: nil)

      # Scrub passenger pickup notes from all bookings made by this user
      user.bookings.where.not(pickup_notes: nil).find_each do |booking|
        booking.update_columns(pickup_notes: nil)
      end

      reviews = TripReview.where(reporter_id: user.id).or(TripReview.where(reported_user_id: user.id))

      # Link reporters through the review's trip and subject, never through their names.
      reported_incident_ids = NoShowIncident.joins("INNER JOIN trip_reviews ON trip_reviews.ride_post_id = no_show_incidents.ride_post_id AND trip_reviews.reported_user_id = no_show_incidents.user_id")
                                            .where(trip_reviews: { reporter_id: user.id }).pluck(:id)
      driver_incident_ids = NoShowIncident.joins(:ride_post).where(ride_posts: { user_id: user.id }).pluck(:id)
      historic_reviewed_incident_ids = user.incident_decisions.pluck(:no_show_incident_id)
      all_incident_ids = reported_incident_ids + driver_incident_ids + user.no_show_incidents.ids + user.adjudicated_incidents.ids + historic_reviewed_incident_ids

      NoShowIncident.where(id: all_incident_ids).find_each do |incident|
        incident.update_columns(decision_reason: "Reported by former user (account deleted); outcome preserved for safety records.")
      end
      NoShowIncidentDecision.where(no_show_incident_id: all_incident_ids).update_all(reason: nil)

      reviews.update_all(notes: nil)
    end

    def destroy_ephemeral_associations!(orig_email, orig_unconfirmed)
      # Purge user chat messages
      user.chat_messages.destroy_all
      user.chat_read_states.delete_all

      # Purge received and acted notifications
      user.received_notifications.destroy_all
      Notification.where(actor_id: user.id).update_all(actor_id: nil)

      # Remove institutional community memberships
      user.community_memberships.destroy_all

      # Remove route alert subscriptions
      user.route_subscriptions.destroy_all

      # Remove newsletter / waitlist subscriptions
      Subscriber.where(email: [ orig_email, orig_unconfirmed ].compact).destroy_all
    end

    def record_tombstone!(avatar_blob)
      AccountDeletionTombstone.find_or_create_by!(user_id: user.id) do |tombstone|
        tombstone.anonymized_email = user.email_address
        tombstone.deleted_at = user.deleted_at
        tombstone.avatar_blob_id = avatar_blob&.id
        tombstone.avatar_key = avatar_blob&.key
        tombstone.avatar_service_name = avatar_blob&.service_name
      end
    end
  end
end
