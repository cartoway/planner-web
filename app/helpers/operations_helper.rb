# frozen_string_literal: true

module OperationsHelper
  def destination_tracking_contact(tracking, channel)
    stop = tracking.visit_stops.first
    snap = stop&.destination_snapshot || {}
    if channel == 'sms'
      snap['phone_number'].presence || tracking.destination&.phone_number
    else
      snap['email'].presence || tracking.destination&.email
    end
  end

  def destination_tracking_email(tracking)
    stop = tracking.visit_stops.first
    stop&.destination_email || tracking.destination&.email
  end

  def destination_tracking_phone(tracking)
    stop = tracking.visit_stops.first
    snap = stop&.destination_snapshot || {}
    snap['phone_number'].presence || tracking.destination&.phone_number
  end

  def operation_driver_contact_rows(routes)
    Array(routes).map do |route|
      email = route.driver_email
      phone = route.driver_phone
      {
        id: route.id,
        label: route.ref.presence || route.vehicle_name,
        sublabel: contact_last_sent_label(route.last_sent_at),
        email: email,
        phone: phone,
        already_sent: route.last_sent_at.present?
      }
    end
  end

  def operation_destination_contact_rows(trackings)
    operation_destination_contact_groups(trackings).flat_map { |group| group[:rows] }
  end

  # Group destination trackings by their primary operation route (first visit stop).
  def operation_destination_contact_groups(trackings)
    trackings = Array(trackings)
    OperationDeliveryTracking.preload_visit_stops!(trackings)
    group_contact_rows_by_route(trackings) do |tracking|
      stop = tracking.visit_stops.first
      [
        stop&.operation_route,
        {
          id: tracking.id,
          label: tracking.destination&.name.presence || tracking.destination_id,
          sublabel: tracking.destination&.street,
          email: destination_tracking_email(tracking),
          phone: destination_tracking_phone(tracking),
          already_sent: stop&.last_sent_at.present?
        }
      ]
    end
  end

  def planning_driver_contact_rows(routes, selected_ids: nil)
    selected = selected_ids&.map(&:to_i)
    Array(routes).filter_map do |route|
      vehicle = route.vehicle_usage&.vehicle
      next unless vehicle

      label = [route.ref, vehicle.name].compact.join(' ').presence || "##{route.id}"
      {
        id: route.id,
        route_id: route.id,
        label: label,
        email: vehicle.contact_email,
        phone: vehicle.phone_number,
        visible: selected ? selected.include?(route.id) : true
      }
    end
  end

  def driver_contact_channels(customer)
    [].tap do |channels|
      channels << :email if customer.enable_email_driver
      channels << :sms if customer.enable_sms_driver
    end
  end

  def destination_contact_channels(customer)
    [].tap do |channels|
      channels << :email if customer.enable_email_destination
      channels << :sms if customer.enable_sms_destination
    end
  end

  def operation_live_i18n
    {
      stops: t('operations.show.stops'),
      en_route: t('operations.show.en_route'),
      late_risk: t('operations.show.late_risk'),
      # Placeholder filled by live-patch JS (numeric count would be baked in by t).
      plan_gap: t('operations.show.plan_gap', count: '__COUNT__'),
      window_late: t('operations.show.window_late', count: '__COUNT__'),
      exception: t('plannings.edit.stop_status.exception'),
      stop_status: I18n.t('plannings.edit.stop_status'),
      stop_rest_status: I18n.t('plannings.edit.stop_rest_status'),
      stop_store_status: I18n.t('plannings.edit.stop_store_status')
    }
  end

  def operation_stop_asides(stop)
    OperationStops::Asides.call(stop)
  end

  def operation_stop_aside_text(_stop, aside)
    aside[:label]
  end

  def operation_stop_fiche_badge_class(_stop, aside)
    OperationStops::Asides.fiche_css(aside[:tone])
  end
end
