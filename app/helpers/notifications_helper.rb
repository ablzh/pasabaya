module NotificationsHelper
  def notification_route_label(ride)
    "#{ride.origin&.name} to #{ride.destination&.name}"
  end
end
