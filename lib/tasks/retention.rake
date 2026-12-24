# frozen_string_literal: true

namespace :retention do
  desc "Report abandoned upload candidates and recorded bytes without removing files"
  task abandoned_uploads: :environment do
    puts PurgeAbandonedBlobJob.report
  end

  desc "Initialize an empty deletion registry on a new installation only (never after restoring a backup)"
  task initialize_registry: :environment do
    Users::DeletionRegistry.initialize!
    User.where.not(deleted_at: nil).find_each do |user|
      Users::DeletionRegistry.record!(user, deleted_at: user.deleted_at)
    end
  end

  desc "Classify pre-upgrade conversations using participation metadata only"
  task review_chats: :environment do
    RidePosts::ReviewChats.call
  end

  desc "Retry journaled cancellations and anonymization without a queue"
  task retry_deletions: :environment do
    puts "Deletions completed=#{Users::AnonymizeService.replay!}"
  end

  desc "Scrub expired chat, memberships, and signup requests and re-apply account deletions after database snapshot restoration"
  task scrub: :environment do
    RidePosts::ReviewChats.call
    count = ChatMessage.purge_expired!.count
    puts "Retention scrub complete. Purged #{count} chat messages from expired conversations."

    CommunityMembership.revoke_expired!
    puts "Revoked expired community memberships."

    puts "Purged #{RegistrationRequest.purge_expired!} expired signup requests."

    reapplied_count = Users::AnonymizeService.replay!
    puts "Re-applied anonymization for #{reapplied_count} restored user account(s)."
    AccountDeletionTombstone.where.not(avatar_blob_id: nil).find_each(&:enqueue_avatar_purge)
  end
end

namespace :db do
  namespace :restore do
    desc "Post-restoration workflow: run migrations and automated retention scrubbing before serving traffic"
    task finish: :environment do
      Rake::Task["db:migrate"].invoke if Rake::Task.task_defined?("db:migrate")
      Rake::Task["retention:scrub"].invoke
    end
  end
end
