# frozen_string_literal: true

class SqliteWrite
  def self.transaction(&work)
    ActiveRecord::Base.connection_pool.with_connection do |connection|
      return connection.transaction(&work) if connection.transaction_open?

      # Split the adapter's existing wait across at most two attempts. Rails
      # acquires the SQLite writer lock with BEGIN IMMEDIATE before any work.
      timeout = connection.pool.db_config.configuration_hash.fetch(:timeout).to_i
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC, :millisecond) + timeout
      lazy = connection.transaction_manager.lazy_transactions_enabled?
      sqlite = connection.raw_connection
      # raw_connection disables lazy transactions. Materialize inside Rails'
      # rollback boundary so a failed BEGIN leaves the connection usable.
      connection.enable_lazy_transactions!
      acquired = retried = false
      wait = timeout / 2
      begin
        sqlite.busy_handler_timeout = wait
        connection.transaction do |transaction|
          connection.materialize_transactions
          acquired = true
          sqlite.busy_handler_timeout = timeout
          work.call(transaction)
        end
      rescue ActiveRecord::StatementInvalid => error
        raise if acquired || retried || !error.cause.is_a?(SQLite3::BusyException)
        wait = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC, :millisecond)
        raise unless wait.positive?

        retried = true
        retry
      ensure
        sqlite.busy_handler_timeout = timeout unless acquired || sqlite.closed?
        connection.disable_lazy_transactions! unless lazy
      end
    end
  end
end
