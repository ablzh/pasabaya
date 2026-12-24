# frozen_string_literal: true

class ChatMessagesController < ApplicationController
  before_action :require_authentication
  before_action :set_ride_post
  before_action :authorize_participant
  rate_limit to: 30, within: 1.minute, name: "account", only: :create,
    by: -> { Current.user.id }, with: :reject_rate_limited_request

  def index
    earlier = params.key?(:before)
    cursor = earlier ? params[:before] : params[:after]
    return head :bad_request unless cursor.to_s.match?(/\A\d{1,18}\z/) && !(earlier && params.key?(:after))

    messages = @ride_post.chat_messages.visible
    if cursor.to_i.positive?
      anchor = messages.find_by(id: cursor)
      return head :conflict unless anchor

      messages = if earlier
        messages.where("(created_at, id) < (?, ?)", anchor.created_at, anchor.id)
      else
        messages.where("(created_at, id) > (?, ?)", anchor.created_at, anchor.id)
      end
    end

    direction = earlier ? :desc : :asc
    rows = messages.includes(user: { avatar_attachment: :blob })
      .order(created_at: direction, id: direction).limit(ChatMessage::PAGE_SIZE + 1).to_a
    more = rows.size > ChatMessage::PAGE_SIZE
    rows.pop if more
    edge = rows.last&.id || cursor.to_i
    rows.reverse! if earlier
    html = rows.empty? ? "" : render_to_string(partial: "chat_messages/chat_message", collection: rows, formats: [ :html ])
    return head :forbidden unless history_available?

    render json: { html: html, cursor: edge, more: more }
  end

  # POST /rides/:ride_post_id/chat_messages
  def create
    @chat_message = @ride_post.chat_messages.build(chat_message_params.merge(user: Current.user))

    respond_to do |format|
      if @chat_message.save
        format.turbo_stream
        format.html { redirect_to ride_post_path(@ride_post, tab: "chat"), notice: "Message sent.", status: :see_other }
      else
        format.turbo_stream do
          render turbo_stream: turbo_stream.replace(
            "chat_message_form",
            partial: "chat_messages/form",
            locals: { ride_post: @ride_post, chat_message: @chat_message }
          ), status: :unprocessable_content
        end
        format.html { redirect_to ride_post_path(@ride_post, tab: "chat"), alert: model_error_feedback(@chat_message, title: "Your message wasn’t sent. Check the message and try again."), status: :see_other }
      end
    end
  end

  private

  def set_ride_post
    @ride_post = RidePost.find(params[:ride_post_id])
  end

  def history_available?
    ActiveRecord::Base.uncached do
      Session.exists?(id: Current.session.id, user_id: Current.user.id) &&
        @ride_post.reload.user_authorized_for_chat?(Current.user.reload) && @ride_post.chat_unlocked?
    end
  rescue ActiveRecord::RecordNotFound
    false
  end

  def authorize_participant
    if action_name == "index"
      response.headers["Cache-Control"] = "private, no-store"
      head :forbidden unless @ride_post.user_authorized_for_chat?(Current.user) && @ride_post.chat_unlocked?
      return
    end
    unless @ride_post.user_authorized_for_chat?(Current.user)
      alert_text = @ride_post.chat_expired? ? "Chat history for this trip is no longer available." : "Only the driver and confirmed passengers can access trip chat."
      redirect_to @ride_post, alert: alert_text
    end
  end

  def chat_message_params
    params.expect(chat_message: [ :body ])
  end
end
