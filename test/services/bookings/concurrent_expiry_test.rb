require "test_helper"
require "open3"

module Bookings
  class ConcurrentExpiryTest < ActiveSupport::TestCase
    test "concurrent acceptance and duplicate expiry never confirm an elapsed departure" do
      Dir.mktmpdir("pasabaya-booking-race-") do |directory|
        script = File.join(directory, "race.rb")
        File.write(script, <<~RUBY)
          require "active_support/testing/time_helpers"
          require "timeout"
          extend ActiveSupport::Testing::TimeHelpers
          ActiveRecord::Schema.verbose = false
          load Rails.root.join("db/schema.rb")
          driver = User.create!(email_address: "driver@example.com", password: "password", first_name: "Driver", last_name: "One")
          passenger = User.create!(email_address: "passenger@example.com", password: "password", first_name: "Passenger", last_name: "Two")
          origin = Location.create!(name: "Origin", slug: "origin", location_type: :city)
          destination = Location.create!(name: "Destination", slug: "destination", location_type: :city)
          db = ActiveRecord::Base.connection_db_config
          ActiveRecord::Base.establish_connection(db.configuration_hash.merge(timeout: 200))
          blocker = SQLite3::Database.new(db.database)
          [:exact_time, :morning].each do |choice|
            departure = 1.hour.from_now
            ride = RidePost.create!(user: driver, origin: origin, destination: destination, seats: 3, status: :active,
              departure_date: departure.to_date, departure_choice: choice, departure_time: (departure if choice == :exact_time))
            booking = Booking.create!(ride_post: ride, passenger: passenger)
            travel_to ride.booking_cutoff_at + 1.second do
              if choice == :exact_time
                blocker.execute("BEGIN IMMEDIATE")
                attempts = 0
                observer = ->(*args) { attempts += 1 if args.last[:sql].match?(/BEGIN immediate/i) }
                started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
                begin
                  ActiveSupport::Notifications.subscribed(observer, "sql.active_record") do
                    Bookings::ExpireService.call(booking)
                  end
                  raise "An exhausted lock must surface"
                rescue ActiveRecord::StatementInvalid => error
                  raise unless error.cause.is_a?(SQLite3::BusyException)
                ensure
                  blocker.rollback
                  blocker.close
                end
                raise "Wrong attempt count" unless attempts == 2
                raise "Unbounded wait" if Process.clock_gettime(Process::CLOCK_MONOTONIC) - started > 1
                raise "Failed write left changes" unless booking.reload.pending? && booking.notifications.empty?
              end
              ready = Queue.new
              start = Queue.new
              actions = [:accept, :expire, :expire]
              threads = actions.map do |action|
                Thread.new do
                  Rails.application.executor.wrap do
                    ActiveRecord::Base.connection_pool.with_connection do
                      ready << true
                      start.pop
                      target = Booking.find(booking.id)
                      if action == :accept
                        begin
                          Bookings::AcceptService.call(target, actor: User.find(driver.id))
                          :accepted
                        rescue Bookings::AcceptService::InvalidStateError
                          :rejected
                        end
                      else
                        Bookings::ExpireService.call(target)
                        :expired
                      end
                    end
                  end
                end
              end
              Timeout.timeout(15) do
                actions.size.times { ready.pop }
                actions.size.times { start << true }
                results = threads.map(&:value)
                raise "Elapsed ride accepted" unless results == [:rejected, :expired, :expired]
              end
              raise "Request not expired" unless booking.reload.expired?
              raise "Seat inventory changed" unless ride.reload.remaining_seats == 3
              raise "Duplicate expiration notice" unless Notification.where(notifiable: booking, event_name: "booking.expired").count == 1
              raise "Acceptance notice emitted" if Notification.where(notifiable: booking, event_name: "booking.accepted").exists?
            end
          end
        RUBY
        output, status = Open3.capture2e(
          { "DATABASE_URL" => "sqlite3:#{directory}/race.sqlite3", "RAILS_ENV" => "test", "RAILS_MAX_THREADS" => "5" },
          RbConfig.ruby, Rails.root.join("bin/rails").to_s, "runner", script
        )
        assert status.success?, output
      end
    end
  end
end
