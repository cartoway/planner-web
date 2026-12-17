# frozen_string_literal: true

module OperationStops
  class RecordStatus
    # Pass status:/eta: only when present in the request. Omitted keys keep the cursor;
    # explicit nil clears that cursor field.
    def self.call(operation_stop:, recorded_at:, source: 'mobile', source_ref: nil, actor_ref: nil, payload: {}, update_cursor: true, **fields)
      new(operation_stop, recorded_at, source, source_ref, actor_ref, payload, update_cursor, fields).call
    end

    def initialize(operation_stop, recorded_at, source, source_ref, actor_ref, payload, update_cursor, fields)
      @operation_stop = operation_stop
      @status_set = fields.key?(:status)
      @eta_set = fields.key?(:eta)
      @status = @status_set ? fields[:status].presence : nil
      @recorded_at = recorded_at.is_a?(String) ? Time.zone.parse(recorded_at) : recorded_at.in_time_zone
      @eta = @eta_set ? fields[:eta] : nil
      @source = source.presence || 'mobile'
      @source_ref = source_ref
      @actor_ref = actor_ref
      @payload = payload || {}
      @update_cursor = update_cursor
    end

    def call
      raise ArgumentError, 'status or eta required' unless @status_set || @eta_set
      raise ArgumentError, 'transferred status cannot be reset' if clearing_transferred?

      event = @operation_stop.operation_stop_status_events.create!(
        status: @status_set ? @status : nil,
        eta: @eta_set ? @eta : nil,
        recorded_at: @recorded_at,
        source: @source,
        source_ref: @source_ref,
        actor_ref: @actor_ref,
        payload: @payload
      )
      cursor_updated = @update_cursor && project_cursor
      @operation_stop.reload
      broadcast_stop_patch if cursor_updated
      { event: event, cursor_updated: cursor_updated, operation_stop: @operation_stop }
    end

    private

    def clearing_transferred?
      @status_set && @operation_stop.status.to_s.downcase == 'transferred' && @status.blank?
    end

    def broadcast_stop_patch
      route = @operation_stop.operation_route
      operation = route&.operation
      return unless operation

      # Mobile/device/jobs have no user around_action — format clocks in the customer TZ
      # so the live list matches the sidepanel (user Time.zone), not UTC (+1h/+2h drift).
      # Aside *labels* are translated on the page from data-live-i18n (viewer locale), not here.
      patch = Time.use_zone(zone_for(operation)) { stop_patch_payload(route) }
      Turbo::StreamsChannel.broadcast_stream_to(
        operation,
        content: %(<turbo-stream action="refresh_stop" target="map"><template>#{ERB::Util.html_escape(patch.to_json)}</template></turbo-stream>)
      )
      unless @source == 'demo'
        OperationDeliveryTracking.where(operation_id: operation.id).find_each do |tracking|
          Turbo::StreamsChannel.broadcast_refresh_to(tracking.turbo_stream_name)
        end
      end
    rescue StandardError => e
      Rails.logger.warn("operation turbo refresh failed: #{e.class}: #{e.message}")
    end

    def zone_for(operation)
      user = operation.customer.users.order(:id).first
      zone = user&.time_zone.presence
      zone = I18n.t('default_time_zone', locale: user&.locale.presence || I18n.default_locale) if zone.blank? || zone == 'UTC'
      zone
    end

    def stop_patch_payload(route)
      board = route.board
      stop = @operation_stop
      {
        stop_id: stop.id,
        route_id: route.id,
        phase: stop.phase,
        status: stop.status,
        kind: stop.kind,
        index: stop.index,
        planned_arrival_clock: stop.planned_arrival_clock,
        actual_arrival_clock: stop.actual_arrival_clock,
        planned_departure_clock: stop.planned_departure_clock,
        actual_departure_clock: stop.actual_departure_clock,
        delay: stop.delay_minutes,
        # kind/tone/count/css only — label is filled by the page from data-live-i18n.
        asides: OperationStops::Asides.call(stop, labels: false),
        started: route.started?,
        delivery_note_exportable: stop.delivery_note_exportable?,
        route: {
          delivered: board[:delivered],
          failed: board[:failed],
          exception: board[:exception],
          late: board[:late],
          upcoming: board[:upcoming],
          current: board[:current],
          total: board[:total],
          delay: board[:delay],
          window_delay: board[:window_delay],
          units: board[:units]
        }
      }
    end

    # rubocop:disable Naming/PredicateMethod
    def project_cursor
      current = @operation_stop.status_updated_at
      return false if current && @recorded_at < current

      attrs = {
        status_updated_at: @recorded_at,
        updated_at: Time.current
      }
      attrs[:status] = @status if @status_set
      attrs[:eta] = @eta if @eta_set
      @operation_stop.update_columns(attrs)
      true
    end
    # rubocop:enable Naming/PredicateMethod

  end
end
