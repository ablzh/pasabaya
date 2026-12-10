require "test_helper"

class PurgeAbandonedBlobJobTest < ActiveJob::TestCase
  setup do
    @previous_setting = ENV["PURGE_ABANDONED_UPLOADS"]
    ENV["PURGE_ABANDONED_UPLOADS"] = "1"
    @service = ActiveStorage::Blob.service
    @keys = []
  end

  teardown do
    ENV["PURGE_ABANDONED_UPLOADS"] = @previous_setting
    @keys.each { |key| @service.delete(key) }
  end

  test "default sweep reports old unattached bytes and schedules no deletion" do
    ENV.delete("PURGE_ABANDONED_UPLOADS")
    candidate = upload
    upload(age: 1.hour)
    reserved = upload
    AccountDeletionTombstone.create!(user_id: users(:one).id, anonymized_email: "deleted@example.test",
      deleted_at: Time.current, avatar_blob_id: reserved.id, avatar_key: reserved.key, avatar_service_name: reserved.service_name)

    assert_match(/blobs=1 recorded_bytes=5/, PurgeAbandonedBlobJob.report)
    assert_no_enqueued_jobs(only: PurgeAbandonedBlobJob) { PurgeAbandonedBlobJob.sweep }
    assert @service.exist?(candidate.key)

    ENV["PURGE_ABANDONED_UPLOADS"] = "1"
    assert_enqueued_jobs(1, only: PurgeAbandonedBlobJob) { PurgeAbandonedBlobJob.sweep }
    assert_enqueued_with(job: PurgeAbandonedBlobJob, args: coordinates(candidate))
  end

  test "preview can total large sizes declared by legacy clients" do
    2.times { upload.update_column(:byte_size, 2**62) }
    assert_includes PurgeAbandonedBlobJob.report, "blobs=2 recorded_bytes=#{2**63}"
  end

  test "a sweep queues only the oldest 250 eligible blobs" do
    start = 3.days.ago
    uploads = 251.times.map do |index|
      { key: SecureRandom.base36(28), filename: "upload.bin", service_name: @service.name,
        byte_size: 1, created_at: start - index.seconds }
    end
    ActiveStorage::Blob.insert_all!(uploads)

    assert_enqueued_jobs(250, only: PurgeAbandonedBlobJob) { PurgeAbandonedBlobJob.sweep }
    queued_keys = enqueued_jobs.select { |job| job[:job] == PurgeAbandonedBlobJob }.map { |job| job[:args][1] }
    assert_equal uploads.drop(1).pluck(:key).sort, queued_keys.sort
  end

  test "cleanup rechecks attachment, age, tombstone and operator setting after scheduling" do
    blob = upload
    args = coordinates(blob)
    attachment = ActiveStorage::Attachment.create!(blob: blob, name: "avatar", record: users(:one))
    PurgeAbandonedBlobJob.perform_now(*args)
    assert @service.exist?(blob.key)
    attachment.delete

    blob.update_column(:created_at, 1.hour.ago)
    PurgeAbandonedBlobJob.perform_now(*args)
    assert @service.exist?(blob.key)
    blob.update_column(:created_at, 4.days.ago)
    ENV.delete("PURGE_ABANDONED_UPLOADS")
    PurgeAbandonedBlobJob.perform_now(*args)
    assert @service.exist?(blob.key)

    ENV["PURGE_ABANDONED_UPLOADS"] = "1"
    AccountDeletionTombstone.create!(user_id: users(:one).id, anonymized_email: "deleted@example.test",
      deleted_at: Time.current, avatar_blob_id: blob.id, avatar_key: blob.key, avatar_service_name: blob.service_name)
    PurgeAbandonedBlobJob.perform_now(*args)
    assert ActiveStorage::Blob.exists?(blob.id)
    assert @service.exist?(blob.key)
  end

  test "a sweep recovers interrupted disk deletion even when the queued retry was lost and cleanup is disabled" do
    blob = upload
    args = coordinates(blob)
    own_variant = "variants/#{blob.key}/thumb"
    sibling_variant = "variants/#{blob.key}extra/thumb"
    [ own_variant, sibling_variant ].each { |key| @service.upload(key, StringIO.new("image")) }

    with_stubbed_method(@service, :delete, ->(*) { raise IOError, "storage temporarily unavailable" }) do
      assert_enqueued_with(job: PurgeAbandonedBlobJob, args: args) { PurgeAbandonedBlobJob.perform_now(*args) }
    end
    assert_not ActiveStorage::Blob.exists?(blob.id)
    assert @service.exist?(blob.key)
    assert PendingBlobPurge.exists?(key: blob.key)

    clear_enqueued_jobs
    ENV.delete("PURGE_ABANDONED_UPLOADS")
    perform_enqueued_jobs(only: PurgeAbandonedBlobJob) { PurgeAbandonedBlobJob.sweep }
    assert_not @service.exist?(blob.key)
    assert_not @service.exist?(own_variant)
    assert @service.exist?(sibling_variant)
    assert_not PendingBlobPurge.exists?(key: blob.key)
    assert_nothing_raised { PurgeAbandonedBlobJob.perform_now(*args) }
  ensure
    @service.delete(sibling_variant) if sibling_variant
  end

  test "tracked variants become eligible for retryable deletion with their own blobs" do
    blob = upload
    derived = upload
    variant = blob.variant_records.create!(variation_digest: "thumbnail")
    ActiveStorage::Attachment.create!(record: variant, name: "image", blob: derived)
    assert_not PurgeAbandonedBlobJob.candidates.exists?(derived.id)
    assert_no_enqueued_jobs(only: ActiveStorage::PurgeJob) { PurgeAbandonedBlobJob.perform_now(*coordinates(blob)) }
    assert PurgeAbandonedBlobJob.candidates.exists?(derived.id)
    perform_enqueued_jobs(only: PurgeAbandonedBlobJob) { PurgeAbandonedBlobJob.sweep }
    assert_not @service.exist?(derived.key)
  end

  private

  def upload(age: 3.days)
    ActiveStorage::Blob.create_and_upload!(io: StringIO.new("image"), filename: "upload.bin").tap do |blob|
      @keys << blob.key
      blob.update_column(:created_at, age.ago)
    end
  end

  def coordinates(blob)
    [ blob.id, blob.key, blob.service_name ]
  end
end
