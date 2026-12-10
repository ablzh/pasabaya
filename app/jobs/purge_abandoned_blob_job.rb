class PurgeAbandonedBlobJob < ApplicationJob
  queue_as :default
  self.log_arguments = false

  GRACE_PERIOD = Integer(ENV.fetch("ABANDONED_UPLOAD_GRACE_HOURS", "48"), 10).hours
  raise ArgumentError, "ABANDONED_UPLOAD_GRACE_HOURS must be positive" unless GRACE_PERIOD.positive?
  MAX_PER_SWEEP = 250

  # The daily sweep also recovers interrupted executions from the primary database.
  retry_on StandardError, wait: 1.hour, attempts: 2

  def self.candidates
    ActiveStorage::Blob.unattached.where(created_at: ...GRACE_PERIOD.ago)
      .where.not(id: AccountDeletionTombstone.where.not(avatar_blob_id: nil).select(:avatar_blob_id))
  end

  def self.report
    count = bytes = 0
    candidates.in_batches do |batch|
      # Legacy uploaders supplied these sizes. SQLite SUM can overflow on them.
      sizes = batch.pluck(:byte_size)
      count += sizes.size
      bytes += sizes.sum
    end
    "Abandoned upload candidates older than #{GRACE_PERIOD.in_hours.to_i} hours: blobs=#{count} recorded_bytes=#{bytes}"
  end

  def self.sweep
    PendingBlobPurge.find_each(&:enqueue)
    Rails.logger.info(report)
    return unless ENV["PURGE_ABANDONED_UPLOADS"] == "1"

    candidates.order(:created_at, :id).limit(MAX_PER_SWEEP).pluck(:id, :key, :service_name).each do |id, key, service_name|
      perform_later(id, key, service_name)
    end
  end

  def perform(blob_id, key, service_name)
    ActiveStorage::Blob.transaction do
      return if AccountDeletionTombstone.exists?(avatar_key: key)
      if (blob = ActiveStorage::Blob.lock.find_by(key: key))
        return unless ENV["PURGE_ABANDONED_UPLOADS"] == "1"
        return unless blob.id == blob_id && blob.service_name == service_name
        return unless self.class.candidates.exists?(id: blob_id)

        # Leave derived blobs for the same retryable sweep, bypassing the
        # attachment callback which would hand them to the default purge job.
        ActiveStorage::Attachment.where(record_type: "ActiveStorage::VariantRecord", record_id: blob.variant_records.select(:id)).delete_all
        ActiveStorage::Attachment.where(record: blob).delete_all
        PendingBlobPurge.record!(blob)
        blob.destroy!
      else
        # Jobs queued before the recovery table existed can arrive after the blob was retired.
        PendingBlobPurge.find_or_create_by!(blob_id: blob_id, key: key, service_name: service_name)
      end
    end

    service = ActiveStorage::Blob.services.fetch(service_name)
    service.delete(key)
    prefix = "variants/#{key}/"
    if service.is_a?(ActiveStorage::Service::DiskService)
      # DiskService#delete_prefixed ignores removal errors. Surface them for retry.
      remove_variant_directory(service.path_for(prefix))
    else
      service.delete_prefixed(prefix)
    end
    PendingBlobPurge.where(blob_id: blob_id, key: key, service_name: service_name).delete_all
  end

  private

  def remove_variant_directory(path)
    FileUtils.remove_entry_secure(path)
  rescue Errno::ENOENT
    raise if File.exist?(path)
  end
end
