module RequestProfile
  def profile_request(url, label)
    counts = Hash.new(0)
    observer = ->(name, _start, _finish, _id, payload) do
      if name == "instantiation.active_record"
        counts[payload[:class_name]] += payload[:record_count]
      elsif payload[:name] != "SCHEMA" && !payload[:cached]
        counts[:queries] += 1
      end
    end
    ActiveSupport::Notifications.subscribed(observer, /\A(sql|instantiation)\.active_record\z/) do
      ActiveRecord::Base.uncached { get url }
    end
    assert_response :success
    puts "#{label} #{counts.inspect}" if ENV["PROFILE_REQUESTS"]
    counts
  end
end
