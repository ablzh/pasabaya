# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_24_051232) do
  create_table "account_deletion_tombstones", force: :cascade do |t|
    t.string "anonymized_email", null: false
    t.bigint "avatar_blob_id"
    t.string "avatar_key"
    t.string "avatar_service_name"
    t.datetime "created_at", null: false
    t.datetime "deleted_at", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["user_id"], name: "index_account_deletion_tombstones_on_user_id", unique: true
  end

  create_table "active_storage_attachments", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.bigint "record_id", null: false
    t.string "record_type", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.string "content_type"
    t.datetime "created_at", null: false
    t.string "filename", null: false
    t.string "key", null: false
    t.text "metadata"
    t.string "service_name", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "bookings", force: :cascade do |t|
    t.datetime "accepted_at"
    t.datetime "canceled_at"
    t.integer "canceled_by_id"
    t.datetime "created_at", null: false
    t.datetime "decided_at"
    t.integer "passenger_id", null: false
    t.text "pickup_notes"
    t.integer "ride_post_id", null: false
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index ["canceled_by_id"], name: "index_bookings_on_canceled_by_id"
    t.index ["passenger_id", "status"], name: "index_bookings_on_passenger_id_and_status"
    t.index ["ride_post_id", "passenger_id"], name: "index_bookings_on_ride_and_passenger_active", unique: true, where: "status IN (0, 1)"
    t.index ["ride_post_id", "status"], name: "index_bookings_on_ride_post_id_and_status"
  end

  create_table "chat_messages", force: :cascade do |t|
    t.text "body", null: false
    t.datetime "created_at", null: false
    t.integer "ride_post_id", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["ride_post_id", "created_at"], name: "index_chat_messages_on_ride_post_id_and_created_at"
    t.index ["user_id"], name: "index_chat_messages_on_user_id"
  end

  create_table "chat_read_states", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "last_read_message_id", default: 0, null: false
    t.integer "ride_post_id", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["ride_post_id"], name: "index_chat_read_states_on_ride_post_id"
    t.index ["user_id", "ride_post_id"], name: "index_chat_read_states_on_user_id_and_ride_post_id", unique: true
    t.check_constraint "last_read_message_id >= 0", name: "check_chat_read_states_last_read_message_id_non_negative"
  end

  create_table "communities", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "domain", null: false
    t.integer "hub_type", default: 0, null: false
    t.string "name", null: false
    t.string "slug", null: false
    t.datetime "updated_at", null: false
    t.index ["domain"], name: "index_communities_on_domain", unique: true
    t.index ["slug"], name: "index_communities_on_slug", unique: true
  end

  create_table "community_memberships", force: :cascade do |t|
    t.integer "community_id", null: false
    t.datetime "created_at", null: false
    t.datetime "expires_at"
    t.string "institutional_email", null: false
    t.datetime "revoked_at"
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.datetime "verified_at"
    t.index ["community_id"], name: "index_community_memberships_on_community_id"
    t.index ["institutional_email"], name: "index_community_memberships_on_institutional_email_active", unique: true, where: "verified_at IS NOT NULL AND revoked_at IS NULL"
    t.index ["user_id", "community_id"], name: "index_community_memberships_on_user_id_and_community_id", unique: true
  end

  create_table "credential_link_requests", force: :cascade do |t|
    t.integer "user_id", null: false
    t.integer "kind", null: false
    t.string "credential_fingerprint", null: false
    t.boolean "email_enqueue_pending", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["id"], name: "index_credential_links_awaiting_enqueue", where: "email_enqueue_pending = 1"
    t.index ["kind", "created_at"], name: "index_credential_link_requests_on_kind_and_created_at"
    t.index ["user_id", "kind"], name: "index_credential_link_requests_on_user_id_and_kind", unique: true
  end

  create_table "locations", force: :cascade do |t|
    t.string "country_code"
    t.datetime "created_at", null: false
    t.integer "location_type"
    t.string "name"
    t.integer "parent_id"
    t.string "slug"
    t.datetime "updated_at", null: false
    t.index ["parent_id"], name: "index_locations_on_parent_id"
    t.index ["slug"], name: "index_locations_on_slug", unique: true
  end

  create_table "no_show_incident_decisions", force: :cascade do |t|
    t.datetime "booking_freeze_until"
    t.datetime "created_at", null: false
    t.boolean "legacy", default: false, null: false
    t.integer "no_show_incident_id", null: false
    t.integer "previous_status"
    t.text "reason"
    t.integer "reviewer_id"
    t.integer "status", null: false
    t.datetime "updated_at", null: false
    t.index ["no_show_incident_id"], name: "index_no_show_incident_decisions_on_no_show_incident_id"
    t.index ["reviewer_id"], name: "index_no_show_incident_decisions_on_reviewer_id"
  end

  create_table "no_show_incidents", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "decision_reason"
    t.integer "lock_version", default: 0, null: false
    t.datetime "occurred_at", null: false
    t.datetime "resolved_at"
    t.integer "reviewer_id"
    t.integer "ride_post_id", null: false
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["reviewer_id"], name: "index_no_show_incidents_on_reviewer_id"
    t.index ["ride_post_id", "user_id"], name: "index_no_show_incidents_unique_per_trip_user", unique: true
    t.index ["user_id"], name: "index_no_show_incidents_on_user_id"
  end

  create_table "notifications", force: :cascade do |t|
    t.integer "actor_id"
    t.datetime "created_at", null: false
    t.datetime "delivered_at"
    t.string "delivery_key", null: false
    t.integer "delivery_status", default: 0, null: false
    t.datetime "email_delivered_at"
    t.string "event_name", null: false
    t.integer "notifiable_id", null: false
    t.string "notifiable_type", null: false
    t.datetime "read_at"
    t.integer "recipient_id", null: false
    t.integer "route_subscription_id"
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_notifications_on_actor_id"
    t.index ["delivery_key"], name: "index_notifications_on_delivery_key", unique: true
    t.index ["notifiable_type", "notifiable_id"], name: "index_notifications_on_notifiable"
    t.index ["recipient_id", "created_at"], name: "index_notifications_on_recipient_id_and_created_at"
    t.index ["recipient_id", "read_at"], name: "index_notifications_on_recipient_id_and_read_at"
    t.index ["route_subscription_id"], name: "index_notifications_on_route_subscription_id"
  end

  create_table "pending_blob_purges", force: :cascade do |t|
    t.integer "blob_id", null: false
    t.string "key", null: false
    t.string "service_name", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_pending_blob_purges_on_key", unique: true
  end

  create_table "registration_requests", force: :cascade do |t|
    t.string "email_address", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "email_delivery_pending", default: false, null: false
    t.index ["created_at"], name: "index_registration_requests_on_created_at"
    t.index ["email_address"], name: "index_registration_requests_on_email_address"
  end

  create_table "ride_post_dispatches", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "failed_at"
    t.integer "failure_count", default: 0, null: false
    t.string "last_error"
    t.string "operation", null: false
    t.json "recipient_ids", default: [], null: false
    t.integer "ride_post_id", null: false
    t.datetime "updated_at", null: false
    t.index ["ride_post_id"], name: "index_ride_post_dispatches_on_ride_post_id"
  end

  create_table "ride_posts", force: :cascade do |t|
    t.datetime "canceled_at"
    t.integer "community_id"
    t.datetime "created_at", null: false
    t.integer "departure_choice"
    t.date "departure_date"
    t.datetime "departure_time"
    t.integer "destination_id"
    t.boolean "ladies_only", default: false, null: false
    t.text "notes"
    t.integer "origin_id"
    t.integer "remaining_seats"
    t.datetime "requests_closed_at"
    t.integer "ride_schedule_id"
    t.date "schedule_date"
    t.integer "seats"
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.integer "visibility", default: 0, null: false
    t.integer "chat_review", default: 0, null: false
    t.boolean "schedule_exception", default: false, null: false
    t.index ["community_id"], name: "index_ride_posts_on_community_id"
    t.index ["departure_date", "departure_choice"], name: "index_ride_posts_on_departure_date_and_departure_choice"
    t.index ["destination_id"], name: "index_ride_posts_on_destination_id"
    t.index ["origin_id"], name: "index_ride_posts_on_origin_id"
    t.index ["ride_schedule_id", "schedule_date"], name: "index_ride_posts_on_ride_schedule_id_and_schedule_date", unique: true
    t.index ["user_id"], name: "index_ride_posts_on_user_id"
    t.check_constraint "(ride_schedule_id IS NULL AND schedule_date IS NULL) OR (ride_schedule_id IS NOT NULL AND schedule_date IS NOT NULL AND schedule_date = departure_date)", name: "check_ride_posts_schedule_date"
    t.check_constraint "remaining_seats IS NULL OR (remaining_seats >= 0 AND remaining_seats <= seats)", name: "check_ride_posts_offering_inventory"
    t.check_constraint "ride_schedule_id IS NULL OR departure_date IS NOT NULL", name: "check_scheduled_departures_have_date"
    t.check_constraint "seats > 0", name: "check_ride_posts_seats_positive"
    t.check_constraint "status = 4 OR seats IS NOT NULL", name: "check_ride_posts_seats_presence"
    t.check_constraint "status IN (2, 3, 4) OR (departure_date IS NOT NULL AND departure_choice IS NOT NULL)", name: "check_ride_posts_departure_presence"
    t.check_constraint "visibility != 1 OR community_id IS NOT NULL", name: "check_ride_posts_hub_only_requires_community"
  end

  create_table "ride_schedules", force: :cascade do |t|
    t.integer "community_id"
    t.datetime "created_at", null: false
    t.integer "departure_choice"
    t.string "departure_clock"
    t.integer "destination_id"
    t.date "end_date"
    t.boolean "ladies_only", default: false, null: false
    t.text "notes"
    t.integer "origin_id"
    t.integer "seats"
    t.integer "source_ride_post_id"
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.integer "visibility", default: 0, null: false
    t.integer "weekdays_mask", default: 0, null: false
    t.index ["community_id"], name: "index_ride_schedules_on_community_id"
    t.index ["destination_id"], name: "index_ride_schedules_on_destination_id"
    t.index ["origin_id"], name: "index_ride_schedules_on_origin_id"
    t.index ["source_ride_post_id"], name: "index_ride_schedules_on_source_ride_post_id", unique: true
    t.index ["status", "end_date"], name: "index_ride_schedules_on_status_and_end_date"
    t.index ["user_id"], name: "index_ride_schedules_on_user_id"
    t.check_constraint "seats IS NULL OR seats > 0", name: "check_ride_schedules_seats"
    t.check_constraint "status IN (0, 1, 2, 3)", name: "check_ride_schedules_status"
    t.check_constraint "visibility != 1 OR community_id IS NOT NULL", name: "check_ride_schedules_hub_requires_community"
    t.check_constraint "weekdays_mask BETWEEN 0 AND 127", name: "check_ride_schedules_weekdays"
  end

  create_table "route_subscriptions", force: :cascade do |t|
    t.integer "community_id"
    t.datetime "consumed_at"
    t.datetime "created_at", null: false
    t.date "departure_date"
    t.integer "destination_id", null: false
    t.boolean "ladies_only", default: false, null: false
    t.integer "origin_id", null: false
    t.integer "ride_post_id"
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index "user_id, origin_id, destination_id, COALESCE(departure_date, ''), COALESCE(community_id, 0), ladies_only", name: "index_route_subscriptions_active_uniqueness", unique: true, where: "status = 0"
    t.index ["community_id"], name: "index_route_subscriptions_on_community_id"
    t.index ["destination_id"], name: "index_route_subscriptions_on_destination_id"
    t.index ["origin_id", "destination_id", "status"], name: "idx_on_origin_id_destination_id_status_f127ae68fc"
    t.index ["ride_post_id"], name: "index_route_subscriptions_on_ride_post_id"
  end

  create_table "sessions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "ip_address"
    t.datetime "updated_at", null: false
    t.string "user_agent"
    t.integer "user_id", null: false
    t.index ["user_id"], name: "index_sessions_on_user_id"
  end

  create_table "subscribers", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "email"
    t.string "name"
    t.datetime "unsubscribed_at"
    t.datetime "updated_at", null: false
  end

  create_table "trip_reviews", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "notes"
    t.integer "outcome", default: 0, null: false
    t.integer "reported_user_id", null: false
    t.integer "reporter_id", null: false
    t.integer "ride_post_id", null: false
    t.datetime "updated_at", null: false
    t.index ["reported_user_id"], name: "index_trip_reviews_on_reported_user_id"
    t.index ["reporter_id"], name: "index_trip_reviews_on_reporter_id"
    t.index ["ride_post_id", "reporter_id", "reported_user_id"], name: "index_trip_reviews_unique_per_participant", unique: true
  end

  create_table "users", force: :cascade do |t|
    t.boolean "admin", default: false, null: false
    t.datetime "banned_at"
    t.datetime "booking_freeze_until"
    t.datetime "created_at", null: false
    t.datetime "deleted_at"
    t.string "email_address", null: false
    t.string "facebook_profile_url"
    t.string "first_name"
    t.integer "gender", default: 0, null: false
    t.string "last_name"
    t.string "password_digest", null: false
    t.datetime "registration_accepted_at"
    t.string "registration_policy_version"
    t.string "unconfirmed_email"
    t.datetime "updated_at", null: false
    t.index ["deleted_at"], name: "index_users_on_deleted_at"
    t.index ["email_address"], name: "index_users_on_email_address", unique: true
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "bookings", "ride_posts"
  add_foreign_key "bookings", "users", column: "canceled_by_id", on_delete: :nullify
  add_foreign_key "bookings", "users", column: "passenger_id"
  add_foreign_key "chat_messages", "ride_posts"
  add_foreign_key "chat_messages", "users"
  add_foreign_key "chat_read_states", "ride_posts", on_delete: :cascade
  add_foreign_key "chat_read_states", "users", on_delete: :cascade
  add_foreign_key "community_memberships", "communities"
  add_foreign_key "community_memberships", "users"
  add_foreign_key "credential_link_requests", "users", on_delete: :cascade
  add_foreign_key "locations", "locations", column: "parent_id"
  add_foreign_key "no_show_incident_decisions", "no_show_incidents"
  add_foreign_key "no_show_incident_decisions", "users", column: "reviewer_id", on_delete: :nullify
  add_foreign_key "no_show_incidents", "ride_posts"
  add_foreign_key "no_show_incidents", "users"
  add_foreign_key "no_show_incidents", "users", column: "reviewer_id", on_delete: :nullify
  add_foreign_key "notifications", "route_subscriptions", on_delete: :nullify
  add_foreign_key "notifications", "users", column: "actor_id", on_delete: :nullify
  add_foreign_key "notifications", "users", column: "recipient_id"
  add_foreign_key "ride_post_dispatches", "ride_posts", on_delete: :cascade
  add_foreign_key "ride_posts", "communities", on_delete: :nullify
  add_foreign_key "ride_posts", "locations", column: "destination_id"
  add_foreign_key "ride_posts", "locations", column: "origin_id"
  add_foreign_key "ride_posts", "ride_schedules"
  add_foreign_key "ride_posts", "users"
  add_foreign_key "ride_schedules", "communities"
  add_foreign_key "ride_schedules", "locations", column: "destination_id"
  add_foreign_key "ride_schedules", "locations", column: "origin_id"
  add_foreign_key "ride_schedules", "ride_posts", column: "source_ride_post_id"
  add_foreign_key "ride_schedules", "users"
  add_foreign_key "route_subscriptions", "communities", on_delete: :nullify
  add_foreign_key "route_subscriptions", "locations", column: "destination_id"
  add_foreign_key "route_subscriptions", "locations", column: "origin_id"
  add_foreign_key "route_subscriptions", "ride_posts", on_delete: :nullify
  add_foreign_key "route_subscriptions", "users"
  add_foreign_key "sessions", "users"
  add_foreign_key "trip_reviews", "ride_posts"
  add_foreign_key "trip_reviews", "users", column: "reported_user_id"
  add_foreign_key "trip_reviews", "users", column: "reporter_id"
end
