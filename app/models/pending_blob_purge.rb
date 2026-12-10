class PendingBlobPurge < ApplicationRecord
  validates :blob_id, :service_name, presence: true
  validates :key, presence: true, uniqueness: true

  # Call inside the transaction retiring the blob so storage cleanup survives a worker exit.
  def self.record!(blob)
    create!(blob_id: blob.id, key: blob.key, service_name: blob.service_name)
  end

  def enqueue
    PurgeAbandonedBlobJob.perform_later(blob_id, key, service_name)
  end
end
