class AddScheduleExceptionToRidePosts < ActiveRecord::Migration[8.1]
  def change
    add_column :ride_posts, :schedule_exception, :boolean, null: false, default: false
  end
end
