# frozen_string_literal: true

module OperationContactsHelper
  # Count rows with a filled contact for the selected send channel (email|sms|none).
  def contact_rows_filled_count(rows, channel)
    channel = channel.to_s
    return 0 if channel == 'none'

    key = channel == 'sms' ? :phone : :email
    Array(rows).count { |row| row[key].to_s.strip.present? }
  end

  # Green if complete, yellow if >75%, red otherwise.
  def contact_rows_count_badge_class(filled, total)
    return 'text-bg-success' if total.to_i.zero? || filled.to_i >= total.to_i
    return 'text-bg-warning' if filled.to_f / total > 0.75

    'text-bg-danger'
  end

  # Prefer a channel that has a contact when several are enabled.
  def default_contact_channel(email, phone, channels)
    channels = Array(channels).map(&:to_sym)
    return 'none' if channels.empty?
    return 'email' if channels.include?(:email) && email.present?
    return 'sms' if channels.include?(:sms) && phone.present?
    return 'email' if channels.include?(:email)
    return 'sms' if channels.include?(:sms)

    'none'
  end

  def contact_last_sent_label(at)
    t('operations.show.last_sent', at: at ? l(at, format: :short) : '—')
  end

  # already_sent from delivery_note_sent events (not last_sent_* — tracking cursor).
  def operation_delivery_note_contact_groups(stops)
    stops = Array(stops)
    sent_at_by_id = OperationStopStatusEvent.last_recorded_at_by_stop(
      stops.map(&:id),
      status: OperationStopStatusEvent::DELIVERY_NOTE_SENT
    )

    group_contact_rows_by_route(stops) do |stop|
      sent_at = sent_at_by_id[stop.id]
      address = [stop.street, stop.city].compact_blank.join(', ').presence
      sublabel = [address, (contact_last_sent_label(sent_at) if sent_at)].compact.join(' — ').presence
      [
        stop.operation_route,
        {
          id: stop.id,
          label: stop.name,
          sublabel: sublabel,
          email: stop.destination_email,
          already_sent: sent_at.present?
        }
      ]
    end
  end

  # Yield [route, row_hash] per item; returns [{ label:, rows: }, ...].
  def group_contact_rows_by_route(items)
    buckets = Hash.new { |hash, key| hash[key] = { route: nil, rows: [] } }
    Array(items).each do |item|
      route, row = yield(item)
      key = route&.id || :unassigned
      buckets[key][:route] ||= route
      buckets[key][:rows] << row
    end
    buckets.values.sort_by { |group| group[:route]&.index.to_i }.map do |group|
      route = group[:route]
      label = if route
                route.ref.presence || route.vehicle_name || t('operations.show.unassigned')
              else
                t('operations.show.unassigned')
              end
      { label: label, rows: group[:rows] }
    end
  end

  def can_send_operation_delivery_note?(operation_stop)
    return false unless operation_stop.delivery_note_exportable?
    return false unless can?(:send_delivery_note, operation_stop)

    operation_stop.operation_route.operation.customer.enable_email_destination
  end

  # Button state after send: notice-only => success; any alert => error.
  def delivery_note_send_flash_status
    return 'success' if flash[:notice].present? && flash[:alert].blank?
    return 'error' if flash[:alert].present?

    nil
  end

  def delivery_note_send_button_appearance(status, default_css:)
    case status.to_s
    when 'success' then { css: 'btn btn-success', icon: 'fa-check' }
    when 'error' then { css: 'btn btn-danger', icon: 'fa-times' }
    else { css: default_css, icon: 'fa-envelope' }
    end
  end
end
