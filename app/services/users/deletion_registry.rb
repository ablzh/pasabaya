# frozen_string_literal: true

module Users
  class DeletionRegistry
    def self.path
      ENV.fetch("ACCOUNT_DELETION_REGISTRY_PATH") do
        raise IOError, "ACCOUNT_DELETION_REGISTRY_PATH is required" if Rails.env.production?

        Rails.root.join("storage", "deletion_registry", "accounts.jsonl").to_s
      end
    end

    def self.initialize!
      FileUtils.mkdir_p(File.dirname(path))
      File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600, &:fsync)
    end

    INDEX_LOCK = Mutex.new

    def self.current
      INDEX_LOCK.synchronize do
        @current = new(path) unless @current&.path == path
        @current
      end
    end

    def self.record!(user, deleted_at:)
      current.record!(user, deleted_at: deleted_at)
    end

    attr_reader :path

    def initialize(path)
      @path = path
      @mutex = Mutex.new
      @entries = {}
      @offset = 0
    end

    def recorded?(user)
      synchronize { @entries.key?(key(user)) }
    end

    def entries
      synchronize { @entries.values.dup }
    end

    def record!(user, deleted_at:)
      synchronize(write: true) do |file|
        pair = key(user)
        unless @entries.key?(pair)
          line = JSON.generate(user_id: pair.first, user_created_at: pair.last, deleted_at: deleted_at.iso8601(6))
          file.write(line << "\n")
          file.flush
          refresh(file)
        end
        file.fsync
        @entries.fetch(pair).last
      end
    end

    private

    def key(user)
      [ user.id, user.created_at.iso8601(6) ]
    end

    # The file is shared by all web and worker processes. Never yield to a
    # database operation while holding this lock, including during replay.
    def synchronize(write: false)
      @mutex.synchronize do
        raise IOError, "Deletion journal needs reconciliation" if @invalid

        mode = write ? File::RDWR | File::APPEND : File::RDONLY
        File.open(path, mode) do |file|
          raise IOError, "Cannot lock deletion journal" unless file.flock(write ? File::LOCK_EX : File::LOCK_SH)

          refresh(file)
          yield file
        end
      rescue SystemCallError, IOError, JSON::ParserError, KeyError, ArgumentError, TypeError
        @invalid = true
        raise
      end
    end

    def refresh(file)
      stat = file.stat
      identity = [ stat.dev, stat.ino ]
      if (@identity && @identity != identity) || stat.size < @offset ||
          (stat.size == @offset && @changed && @changed != stat.ctime)
        raise IOError, "Deletion journal changed unexpectedly"
      end

      file.seek(@offset)
      file.each_line do |line|
        entry = JSON.parse(line)
        raise IOError, "Invalid deletion journal entry" unless entry.is_a?(Hash)

        id, created, deleted = entry.fetch_values("user_id", "user_created_at", "deleted_at")
        unless line.end_with?("\n") && id.is_a?(Integer) && id.positive? &&
            [ created, deleted ].all? { |value| value.is_a?(String) && Time.iso8601(value).iso8601(6) == value }
          raise IOError, "Invalid deletion journal entry"
        end
        @entries[[ id, created ]] ||= [ id, created, deleted ].freeze
      end
      @identity = identity
      @offset = file.pos
      @changed = stat.ctime
    end
  end
end
