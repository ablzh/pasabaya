class User < ApplicationRecord
  REGISTRATION_POLICY_VERSION = "2026-12-09".freeze

  # Periods end an abbreviation or separate initials, which excludes bare domains.
  NAME_WORD = /(?:\p{L}\p{M}*\.)+|\p{L}[\p{L}\p{M}\p{Pd}'’]*\.?/
  NAME_FORMAT = /\A\p{Zs}*#{NAME_WORD}(?:\p{Zs}+#{NAME_WORD})*\p{Zs}*\z/

  attr_accessor :registration_acceptance

  validate :registration_attestation, on: :registration

  has_secure_password reset_token: false
  has_many :credential_link_requests, dependent: :delete_all
  after_update -> { credential_link_requests.password_reset_v2.delete_all }, if: :saved_change_to_email_address?
  validates :password, :password_confirmation, presence: true, on: %i[password_change password_reset]
  validates :unconfirmed_email, presence: true, on: :email_change
  has_many :sessions, dependent: :destroy
  has_many :ride_posts, dependent: :destroy
  has_many :ride_schedules, dependent: :restrict_with_error
  has_many :bookings, foreign_key: :passenger_id, dependent: :destroy, inverse_of: :passenger
  has_many :canceled_bookings, class_name: "Booking", foreign_key: :canceled_by_id, dependent: :nullify, inverse_of: :canceled_by
  has_many :received_notifications, class_name: "Notification", foreign_key: :recipient_id, dependent: :destroy, inverse_of: :recipient
  has_many :acted_notifications, class_name: "Notification", foreign_key: :actor_id, dependent: :nullify, inverse_of: :actor
  has_many :chat_messages, dependent: :destroy
  has_many :chat_read_states, dependent: :destroy
  has_many :route_subscriptions, dependent: :destroy

  def unread_chats_count
    unread_chat_ride_ids.size
  end

  def unread_chat_ride_ids(rides: nil)
    candidate_ids = rides ? rides.map(&:id) : chat_ride_candidates.select(:id)
    unread_messages = ChatMessage.visible.where(ride_post_id: candidate_ids).where.not(user_id: id)
                                 .where("chat_messages.id > COALESCE((SELECT last_read_message_id FROM chat_read_states WHERE chat_read_states.ride_post_id = chat_messages.ride_post_id AND chat_read_states.user_id = ?), 0)", id)
    if rides
      unread_messages.distinct.pluck(:ride_post_id)
    else
      authorized_chat_rides(includes: [ :bookings ], ride_ids: unread_messages.select(:ride_post_id)).map(&:id)
    end
  end

  def authorized_chat_rides(includes: [ :origin, :destination, :bookings ], ride_ids: nil)
    verified_ids = verified_community_ids
    candidates = chat_ride_candidates.includes(includes)
    candidates = candidates.where(id: ride_ids) if ride_ids
    candidates.select { |ride| ride.user_authorized_for_chat?(self, verified_community_ids: verified_ids) }
  end

  def inbox_notifications
    entries = Notification.inbox_for(self).includes(:actor, :notifiable).recent.limit(50).to_a
    rides = entries.filter_map { |entry| entry.notifiable if entry.event_name == "route.alert" }
    ActiveRecord::Associations::Preloader.new(records: rides, associations: [ :origin, :destination ]).call if rides.any?
    entries
  end

  def broadcast_notification_list
    Turbo::StreamsChannel.broadcast_update_to(
      [ self, :notifications ], target: "notifications_list",
      partial: "notifications/list", locals: { notifications: inbox_notifications }
    )
  end

  def mark_all_notifications_as_read!
    snapshot_id = received_notifications.maximum(:id)
    return unless snapshot_id

    Notification.inbox_for(self).unread.where("notifications.id <= ?", snapshot_id).update_all(read_at: Time.current, updated_at: Time.current)
    broadcast_notification_list
    Turbo::StreamsChannel.broadcast_update_to(
      [ self, :notifications ], targets: "[data-notification-count]",
      partial: "notifications/count", locals: { count: Notification.inbox_for(self).unread.count }
    )
  end
  has_many :community_memberships, dependent: :destroy
  has_many :communities, through: :community_memberships
  has_many :reported_trip_reviews, class_name: "TripReview", foreign_key: :reporter_id, dependent: :restrict_with_error, inverse_of: :reporter
  has_many :received_trip_reviews, class_name: "TripReview", foreign_key: :reported_user_id, dependent: :restrict_with_error, inverse_of: :reported_user
  has_many :no_show_incidents, dependent: :restrict_with_error
  has_many :adjudicated_incidents, class_name: "NoShowIncident", foreign_key: :reviewer_id, dependent: :nullify, inverse_of: :reviewer
  has_many :incident_decisions, class_name: "NoShowIncidentDecision", foreign_key: :reviewer_id, dependent: :nullify, inverse_of: :reviewer

  before_destroy :cancel_active_commitments, prepend: true
  before_update :reject_updates_after_deletion
  after_update_commit :withdraw_ineligible_participation, if: :saved_change_to_gender?
  after_update_commit :pause_ineligible_schedules, if: -> { saved_change_to_banned_at? || saved_change_to_booking_freeze_until? }

  enum :gender, { unspecified: 0, female: 1, male: 2, non_binary: 3 }, default: :unspecified

  has_one_attached :avatar do |attachable|
    attachable.variant :thumb,
                       resize_to_limit: [ 160, 160 ],
                       format: :webp,
                       saver: { strip: true },
                       convert: "webp"
  end

  AVATAR_MAX_BYTES = 5.megabytes
  AVATAR_MAX_EDGE = 8192
  AVATAR_MAX_PIXELS = 16_000_000
  AVATAR_LOADERS = { "image/jpeg" => :jpegload_buffer, "image/png" => :pngload_buffer, "image/webp" => :webpload_buffer }.freeze

  validate :acceptable_avatar

  normalizes :email_address, with: ->(e) { e.strip.downcase }

  # Ensure email is present, unique, and validly formatted
  validates :email_address, presence: true, uniqueness: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validate :reject_reserved_internal_domains, on: :create

  def self.reserved_email_address?(email_address)
    email_address.to_s.downcase.end_with?("@deleted.pasabaya.app")
  end

  # Ensure names are always provided and not blank
  validates :first_name, presence: true
  validates :last_name, presence: true
  with_options on: %i[registration profile_update], length: { maximum: 80 }, format: { with: NAME_FORMAT }, allow_blank: true do |name|
    name.validates :first_name, if: :will_save_change_to_first_name?
    name.validates :last_name, if: :will_save_change_to_last_name?
  end

  normalizes :facebook_profile_url, with: ->(url) { url.to_s.strip.presence }

  validate :acceptable_facebook_profile_url, if: -> { new_record? || will_save_change_to_facebook_profile_url? }

  attr_readonly :admin

  validates :gender, presence: true

  def deleted?
    deleted_at.present?
  end

  def access_blocked?
    deleted? || (persisted? && Users::DeletionRegistry.current.recorded?(self))
  rescue IOError, SystemCallError, JSON::ParserError, KeyError, ArgumentError, TypeError => error
    Rails.logger.error("Deletion journal unavailable error=#{error.class.name}")
    true
  end

  # Exclude only the account incarnation named in the journal. Deleted rows
  # already have a durable database marker.
  def self.pending_deletion_ids
    entries = Users::DeletionRegistry.current.entries
    return [] if entries.empty?

    keys = entries.map { |id, created, _| [ id, created ] }.to_set
    User.where(id: keys.map(&:first), deleted_at: nil).pluck(:id, :created_at).filter_map do |id, created|
      id if keys.include?([ id, created.iso8601(6) ])
    end
  end

  def display_name
    access_blocked? ? "Deleted User" : [ first_name, last_name ].compact.join(" ")
  end

  def display_first_name
    access_blocked? ? "Deleted" : first_name
  end

  def active_admin?
    admin? && !access_blocked? && banned_at.blank?
  end

  def initials
    "#{first_name&.first}#{last_name&.first}".upcase
  end

  def safe_facebook_profile_url?
    return false if facebook_profile_url.blank?

    uri = URI.parse(facebook_profile_url.to_s)
    uri.is_a?(URI::HTTPS) && %w[facebook.com www.facebook.com m.facebook.com].include?(uri.host&.downcase) &&
      uri.userinfo.nil? && uri.port == 443 && uri.path.present? && uri.path != "/"
  rescue URI::InvalidURIError
    false
  end

  def booking_frozen?
    booking_freeze_until.present? && booking_freeze_until > Time.current
  end

  def eligible_for_booking?
    banned_at.blank? && !booking_frozen? && !access_blocked?
  end

  def eligible_for_offering?
    banned_at.blank? && !booking_frozen? && !access_blocked?
  end

  scope :eligible_for_offering, -> {
    where(banned_at: nil, deleted_at: nil).where.not(id: User.pending_deletion_ids)
      .where("users.booking_freeze_until IS NULL OR users.booking_freeze_until <= ?", Time.current)
  }

  def verified_community_memberships
    community_memberships.active_verified
  end

  def verified_communities
    communities.merge(CommunityMembership.active_verified)
  end

  def verified_community_ids
    verified_community_memberships.pluck(:community_id)
  end

  def verified_member_of?(community_or_id)
    comm_id = community_or_id.is_a?(Community) ? community_or_id.id : community_or_id
    verified_community_memberships.where(community_id: comm_id).exists?
  end

  def recent_upheld_incidents_count
    no_show_incidents.upheld.where("occurred_at >= ?", 60.days.ago).count
  end

  def reliability_warning?
    recent_upheld_incidents_count >= 2
  end

  def active_trips_count
    driver_count = ride_posts.where(status: [ :active, :fulfilled ]).upcoming.one_per_schedule.count
    passenger_count = bookings.accepted.joins(:ride_post).where(ride_posts: { status: [ :active, :fulfilled ] }).merge(RidePost.upcoming).count
    driver_count + passenger_count
  end


  # Call with the current credentials locked, after verifying the challenge or recovery proof.
  def save_password_change(keep_session: nil)
    self.unconfirmed_email = nil
    return false unless save(context: keep_session ? :password_change : :password_reset)

    credential_link_requests.email_confirmation_v2.delete_all
    revoked_sessions = keep_session ? sessions.where.not(id: keep_session.id) : sessions
    revoked_sessions.find_each(&:destroy!)
    true
  end

  # UPDATE EMAIL

  # 1. Validations for new email (optional/format check)
  validates :unconfirmed_email, format: { with: URI::MailTo::EMAIL_REGEXP }, allow_blank: true, if: :will_save_change_to_unconfirmed_email?
  validate :unconfirmed_email_uniqueness, if: -> { validation_context == :email_change || will_save_change_to_unconfirmed_email? }

  def pending_email_address
    return if unconfirmed_email_in_database.blank?

    cutoff = CredentialLinkRequest::LIFETIMES.fetch(:email_confirmation_v2).ago
    unconfirmed_email_in_database if credential_link_requests.email_confirmation_v2.where("created_at > ?", cutoff).exists?
  end

  # 4. Confirmation method
  def confirm_email
    return false if access_blocked? || unconfirmed_email.blank?

    update(email_address: unconfirmed_email, unconfirmed_email: nil)
  end


  private

  def chat_ride_candidates
    candidate_bookings = bookings.where("status = ? OR (status = ? AND accepted_at IS NOT NULL)", Booking.statuses[:accepted], Booking.statuses[:canceled])
    active_driver_rides = RidePost.where(user: self).where(
      "EXISTS (SELECT 1 FROM bookings WHERE bookings.ride_post_id = ride_posts.id AND (bookings.status = ? OR bookings.accepted_at IS NOT NULL)) OR EXISTS (SELECT 1 FROM chat_messages WHERE chat_messages.ride_post_id = ride_posts.id)",
      Booking.statuses[:accepted]
    )
    active_driver_rides.or(RidePost.where(id: candidate_bookings.select(:ride_post_id))).within_chat_history
  end

  def registration_attestation
    unless registration_acceptance == "1"
      errors.add(:base, :registration_acceptance, message: "You must be at least 18 years old and agree to the Terms of Service and Privacy Policy to register.")
    end
  end

  def reject_updates_after_deletion
    if User.lock.find(id).access_blocked?
      errors.add(:base, :deleted_account, message: "This account has been deleted.")
      throw :abort
    end
  end

  def reject_reserved_internal_domains
    if self.class.reserved_email_address?(email_address)
      errors.add(:email_address, :reserved_email, message: "is reserved and cannot be registered")
    end
  end

  def acceptable_facebook_profile_url
    if facebook_profile_url.present? && !safe_facebook_profile_url?
      errors.add(:facebook_profile_url, :facebook_url, message: "must be an HTTPS Facebook profile URL")
    end
  end

  def acceptable_avatar
    return unless attachment_changes["avatar"] && avatar.attached?
    if avatar.blob.byte_size > AVATAR_MAX_BYTES
      return errors.add(:avatar, :file_too_large, message: "must be at most 5 MiB")
    end
    loader = AVATAR_LOADERS[avatar.content_type]
    return errors.add(:avatar, :unsupported_image, message: "must be a JPEG, PNG, or WebP image") unless loader

    source = attachment_changes.fetch("avatar").attachable
    source = source[:io] if source.is_a?(Hash)
    source = source.tempfile if source.respond_to?(:tempfile)
    if source.respond_to?(:read)
      source.rewind
      validate_avatar_image(source.read(AVATAR_MAX_BYTES + 1), loader)
      source.rewind
    else
      avatar.blob.open { |file| validate_avatar_image(file.read(AVATAR_MAX_BYTES + 1), loader) }
    end
  rescue Vips::Error, ActiveStorage::IntegrityError
    errors.add(:avatar, :unreadable_image, message: "must be a readable JPEG, PNG, or WEBP image")
  end

  def validate_avatar_image(bytes, loader)
    return errors.add(:avatar, :unreadable_image, message: "could not be read") if bytes.nil? || bytes.empty?
    return errors.add(:avatar, :file_too_large, message: "must be at most 5 MiB") if bytes.bytesize > AVATAR_MAX_BYTES

    image = Vips::Image.public_send(loader, bytes, access: :sequential, fail_on: :warning)
    if image.width > AVATAR_MAX_EDGE || image.height > AVATAR_MAX_EDGE || image.width * image.height > AVATAR_MAX_PIXELS
      errors.add(:avatar, :image_dimensions, message: "must fit within 8192 pixels per side and 16 megapixels")
    elsif (image.get_typeof("n-pages") != 0 && image.get("n-pages") > 1) || (loader == :pngload_buffer && animated_png?(bytes))
      errors.add(:avatar, :animated_image, message: "must be a single-frame image")
    else
      # Pixel evaluation detects corrupt data only after the header passes these limits.
      image.avg
    end
  end

  # libpng can expose just the first frame. APNG declares its animation before
  # the first IDAT; advance by chunk lengths so pixel bytes never match a tag.
  def animated_png?(bytes)
    offset = 8
    while offset + 12 <= bytes.bytesize
      length, type = bytes.unpack("Na4", offset: offset)
      return true if type == "acTL"
      return false if type == "IDAT"
      offset += length + 12
    end
    false
  end

  def unconfirmed_email_uniqueness
    if unconfirmed_email.present? && User.exists?(email_address: unconfirmed_email)
      errors.add(:unconfirmed_email, :email_taken, message: "is already taken")
    end
  end

  def cancel_active_commitments
    ride_schedules.active.find_each { |schedule| RideSchedules::TransitionService.call(schedule: schedule, actor: self, action: :pause) }
    bookings.cancelable.find_each do |b|
      Bookings::CancelService.call(b, actor: self)
    end

    RidePosts::CancelService.call_many(ride_posts.where(status: [ :active, :fulfilled ]), actor: self)
  end

  def pause_ineligible_schedules
    return if eligible_for_offering?

    ride_schedules.active.find_each do |schedule|
      RideSchedules::TransitionService.call(schedule: schedule, actor: self, action: :pause)
    end
  end

  def withdraw_ineligible_participation
    return if female?

    ride_schedules.active.where(ladies_only: true).find_each do |schedule|
      RideSchedules::TransitionService.call(schedule: schedule, actor: self, action: :pause)
    end

    # Cancel passenger bookings on ladies-only rides
    bookings.cancelable
            .where(ride_posts: { ladies_only: true })
            .merge(RidePost.upcoming)
            .find_each do |booking|
      Bookings::CancelService.call(booking, actor: self)
    end

    # Cancel driver offers for ladies-only rides
    RidePosts::CancelService.call_many(ride_posts.where(ladies_only: true)
      .upcoming.where(status: [ :active, :fulfilled ]), actor: self)
  end
end
