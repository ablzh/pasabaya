module ApplicationCable
  class Channel < ActionCable::Channel::Base
    private

    def senders_available?(fragment)
      senders = fragment.css("[data-sender-id]").map { |node| node["data-sender-id"] }.uniq
      senders.empty? || User.where(id: senders).count { |sender| !sender.access_blocked? } == senders.size
    end

    def active_session?
      current_session.present? && current_user && !current_user.access_blocked? && Session.joins(:user).exists?(id: current_session.id, user_id: current_user&.id, users: { deleted_at: nil, banned_at: nil })
    end
  end
end
