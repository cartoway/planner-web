# frozen_string_literal: true

require 'coerce'
require 'history'

class V01::Operations < Grape::API
  helpers SharedParams
  helpers OperationPresentation
  helpers do
    def find_operation!
      current_customer.operations.find(params[:id])
    end

    def find_operation_route!(operation)
      operation.operation_routes.find(params[:route_id])
    end

    def find_operation_stop!(operation)
      operation.operation_stops.find(params[:stop_id])
    end

    def merge_custom_attributes!(record, incoming)
      return if incoming.blank?

      hash = incoming.respond_to?(:to_unsafe_h) ? incoming.to_unsafe_h : incoming.to_h
      record.update!(custom_attributes: (record.custom_attributes || {}).merge(hash.stringify_keys))
    end

    def save_actual_quantities!(operation_stop, incoming)
      return if incoming.blank?

      stored = (operation_stop.actual_quantities || {}).deep_dup
      hash = incoming.respond_to?(:to_unsafe_h) ? incoming.to_unsafe_h : incoming.to_h
      hash.each do |kind, units|
        kind = kind.to_s
        next unless %w[deliveries pickups].include?(kind)
        next unless units.respond_to?(:each)

        stored[kind] ||= {}
        units.each do |unit_id, value|
          stored[kind][unit_id.to_s] = value.to_s.strip == '' ? nil : value.to_f
        end
      end
      operation_stop.update!(actual_quantities: stored)
    end

    def stash_departure_loading_at!(operation_route, leg, status)
      return unless %w[departure arrival].include?(leg)
      return unless status.to_s.downcase == 'finished'
      return unless operation_route.public_send("#{leg}_status").to_s.downcase == 'atstore'
      updated_at = operation_route.public_send("#{leg}_status_updated_at")
      return if updated_at.blank?

      attrs = (operation_route.custom_attributes || {}).merge(
        "_#{leg}_loading_at" => updated_at.iso8601
      )
      operation_route.custom_attributes = attrs
    end

    def present_operation_error(exception)
      error!({ message: exception.message, status: 422 }, 422)
    end

    def require_operation_open!(operation)
      return if operation.open?

      error!({ message: I18n.t('operations.errors.historized'), status: 422 }, 422)
    end

    def present_stop_search(stops)
      rows = Array(stops)
      OperationStop.preload_active_delivery_trackings!(rows)
      present rows, with: V01::Entities::OperationStopSearch, reseller: current_customer.reseller
    end

    def require_proofs_enabled!
      return if current_customer.enable_proofs?

      error!({ message: I18n.t('stops.mobile.proofs_disabled'), status: 403 }, 403)
    end
  end

  resource :operations do # rubocop:disable Metrics/BlockLength
    desc 'List operations.',
      detail: 'Lists operations for the customer. Filter with status, date, q. Default limit 100. List items omit operation_routes; use GET /operations/:id for the full snapshot.',
      nickname: 'getOperations',
      is_array: true,
      success: V01::Status.success(:code_200, V01::Entities::Operation),
      failure: V01::Status.failures(is_array: true)
    params do
      optional :status, type: String, values: Operation::STATUSES, desc: 'Filter by operation status.'
      optional :date, type: Date, desc: 'Filter by operation date.'
      optional :q, type: String, desc: 'Search in name or ref (ILIKE).'
      optional :limit, type: Integer, default: 100, values: 1..500, desc: 'Max rows (default 100).'
    end
    get do
      authorize!(:read, Operation)
      operations = current_customer.operations.order(date: :desc, id: :desc)
      operations = operations.where(status: params[:status]) if params[:status].present?
      operations = operations.where(date: params[:date]) if params[:date].present?
      if params[:q].present?
        q = "%#{Operation.sanitize_sql_like(params[:q].to_s.strip)}%"
        operations = operations.where('operations.ref ILIKE :q OR operations.name ILIKE :q', q: q)
      end
      present operations.limit(params[:limit]), with: V01::Entities::Operation
    end

    desc 'Search operation stops across operations.',
      detail: 'Cross-operation stop search on snapshot fields. q is a case-insensitive partial match (ILIKE) on destination ref/name/street/city and visit ref. Pass the destination or visit ref as q (e.g. q=CLIENT-12 or q=V1). Defaults: from=90 days ago, to=today. Max 50 rows.',
      nickname: 'searchOperationsStops',
      is_array: true,
      success: V01::Status.success(:code_200, V01::Entities::OperationStopSearch),
      failure: V01::Status.failures(is_array: true)
    params do
      optional :q, type: String, desc: 'ILIKE search on destination_snapshot ref/name/street/city and visit_snapshot ref. Use the destination ref or visit ref as-is (partial match).'
      optional :from, type: Date, desc: 'Operation date lower bound (default: 90 days ago).'
      optional :to, type: Date, desc: 'Operation date upper bound (default: today).'
      optional :destination_id, type: Integer, desc: 'Restrict to stops linked to this destination id.'
    end
    get 'stops' do
      authorize!(:read, Operation)
      from = params[:from].presence || 90.days.ago.to_date
      to = params[:to].presence || Date.current
      stops = OperationStop.search_by_destination_info(
        query: params[:q],
        from: from,
        to: to,
        destination_id: params[:destination_id],
        customer_id: current_customer.id
      ).includes(operation_route: :operation).order('operations.date DESC', :index).limit(50)
      present_stop_search(stops)
    end

    desc 'Fetch one operation with routes and stops from snapshots.',
      nickname: 'getOperation',
      success: V01::Status.success(:code_200, V01::Entities::Operation),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
    end
    get ':id' do
      operation = find_operation!
      authorize!(:read, operation)
      present_operation_full(operation)
    end

    desc 'Update operation name, ref or date.',
      nickname: 'updateOperation',
      success: V01::Status.success(:code_200, V01::Entities::Operation),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
      optional :name, type: String
      optional :ref, type: String
      optional :date, type: Date
    end
    patch ':id' do
      operation = find_operation!
      authorize!(:update, operation)
      attrs = {}
      attrs[:name] = params[:name] if params.key?(:name)
      attrs[:ref] = params[:ref] if params.key?(:ref)
      attrs[:date] = params[:date] if params.key?(:date)
      unless operation.update(attrs)
        error!({ message: operation.errors.full_messages.to_sentence, status: 422 }, 422)
      end
      present operation, with: V01::Entities::Operation
    rescue ActiveRecord::RecordNotUnique
      error!({ message: I18n.t('operations.show.date_taken'), status: 422 }, 422)
    end

    desc 'Delete an operation.',
      nickname: 'deleteOperation',
      success: V01::Status.success(:code_204),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
    end
    delete ':id' do
      operation = find_operation!
      authorize!(:destroy, operation)
      operation.destroy!
      status 204
    end

    desc 'Pull telematics stop status into this operation.',
      detail: 'Calls configured devices (TomTom, Praxedo, …) and writes status/ETA/actual quantities on OperationStops.',
      nickname: 'fetchOperationDeviceStatus',
      success: V01::Status.success(:code_200, V01::Entities::Operation),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
    end
    post ':id/fetch_device_status' do
      operation = find_operation!
      authorize!(:update, operation)
      require_operation_open!(operation)
      DeviceService.new(customer: current_customer).fetch_stops_status(operation)
      status 200
      present_operation_full(operation.reload)
    end

    desc 'Transmit operation routes to drivers (email and/or SMS).',
      detail: 'Emails/SMS drivers for open operations (respects enable_email_driver / enable_sms_driver). Sets operation_routes last_sent_to/at. Same effect as POST /devices/deliver/send_multiple with operation_id. Does not push GPS devices (TomTom, …). Body may be empty.',
      nickname: 'transmitOperation',
      success: V01::Status.success(:code_200),
      failure: V01::Status.failures(add: [:code_422])
    params do
      requires :id, type: Integer
      optional :channel, type: String, values: %w[email sms], documentation: { desc: 'Limit to one channel. Omit to send both when enabled on the customer.' }
      optional :route_ids, type: Array[Integer], coerce_with: CoerceArrayInteger, documentation: { desc: 'OperationRoute ids to transmit. Omit for all planned routes with a vehicle.' }
    end
    post ':id/transmit' do
      operation = find_operation!
      authorize!(:transmit, operation)
      require_operation_open!(operation)

      routes = operation.operation_routes.planned.where.not(vehicle_id: nil)
      routes = routes.where(id: params[:route_ids]) if params[:route_ids].present?
      result = Operations::TransmitRoutes.call(operation: operation, routes: routes.to_a, channel: params[:channel])
      status 200
      {
        emailed: result[:emailed],
        sms: result[:sms],
        operation: represent_operation_full(operation.reload)
      }
    rescue ArgumentError => e
      present_operation_error(e)
    end

    desc 'Resync operation snapshots from its planning.',
      detail: 'Refreshes operation_routes/operation_stops snapshots from the linked planning. With no route_ids/stop_ids, syncs the selection stored on the operation (respecting visible_routes_only from publish). With route_ids, adds/updates those planning routes in the snapshot (does not notify drivers). Body may be empty. Returns the full Operation (type=full).',
      nickname: 'syncOperation',
      success: V01::Status.success(:code_200, V01::Entities::Operation),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
      optional :route_ids, type: Array[Integer], coerce_with: CoerceArrayInteger, documentation: { desc: 'Planning route ids to add/update in the operation snapshot. Omit to sync the existing selection.' }
      optional :stop_ids, type: Array[Integer], coerce_with: CoerceArrayInteger, documentation: { desc: 'Optional planning stop ids to scope the sync.' }
    end
    post ':id/sync' do
      operation = find_operation!
      authorize!(:update, operation)
      error!({ message: 'Operation is not open.', status: 422 }, 422) unless operation.open?
      planning = operation.planning || raise(ActiveRecord::RecordNotFound)
      Operations::SyncFromPlanning.call(
        planning: planning,
        operation: operation,
        route_ids: params[:route_ids],
        stop_ids: params[:stop_ids]
      )
      status 200
      present_operation_full(operation.reload)
    rescue Operations::EmptyRoutes, Operations::OperationClosed => e
      present_operation_error(e)
    end

    desc 'Close (historize) an operation.',
      nickname: 'closeOperation',
      success: V01::Status.success(:code_200, V01::Entities::Operation),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
    end
    post ':id/close' do
      operation = find_operation!
      authorize!(:update, operation)
      DeliverDemo::Control.stop!(operation)
      History.close_operation!(operation)
      status 200
      present operation.reload, with: V01::Entities::Operation
    end

    desc 'Cancel (historize) an operation.',
      nickname: 'cancelOperation',
      success: V01::Status.success(:code_200, V01::Entities::Operation),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
    end
    post ':id/cancel' do
      operation = find_operation!
      authorize!(:update, operation)
      DeliverDemo::Control.stop!(operation)
      History.close_operation!(operation, cancelled: true)
      status 200
      present operation.reload, with: V01::Entities::Operation
    end

    desc 'Start Cartoway Deliver demo simulation for an operation.',
      nickname: 'startOperationDemo',
      success: V01::Status.success(:code_200, V01::Entities::Operation),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
    end
    post ':id/demo' do
      operation = find_operation!
      authorize!(:update, operation)
      DeliverDemo::Control.start!(operation)
      status 200
      present operation.reload, with: V01::Entities::Operation
    rescue DeliverDemo::Control::NotEnabled
      error!({ message: 'Deliver demo is not enabled', status: 403 }, 403)
    rescue DeliverDemo::Control::NotOpen, DeliverDemo::Control::AlreadyRunning => e
      present_operation_error(e)
    end

    desc 'Stop Cartoway Deliver demo simulation for an operation.',
      nickname: 'stopOperationDemo',
      success: V01::Status.success(:code_204),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
    end
    delete ':id/demo' do
      operation = find_operation!
      authorize!(:update, operation)
      DeliverDemo::Control.stop!(operation)
      status 204
    end

    desc 'Reset Cartoway Deliver demo execution state for an operation.',
      nickname: 'resetOperationDemo',
      success: V01::Status.success(:code_200, V01::Entities::Operation),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
    end
    post ':id/demo/reset' do
      operation = find_operation!
      authorize!(:update, operation)
      DeliverDemo::Control.reset!(operation)
      status 200
      present operation.reload, with: V01::Entities::Operation
    rescue DeliverDemo::Control::NotEnabled
      error!({ message: 'Deliver demo is not enabled', status: 403 }, 403)
    rescue DeliverDemo::Control::NotOpen => e
      present_operation_error(e)
    end

    desc 'GeoJSON map payload for an operation.',
      nickname: 'getOperationMap',
      success: V01::Status.success(:code_200),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
    end
    get ':id/map' do
      operation = find_operation!
      authorize!(:read, operation)
      routes = operation.operation_routes.active_sync.includes(:operation_stops, :vehicle_positions, route: :route_geojson).to_a
      Operations::MapGeojson.call(operation: operation, routes: routes)
    end

    desc 'Search stops within one operation.',
      detail: 'q is a case-insensitive partial match (ILIKE) on destination ref/name/street/city, visit ref, and store name. Pass the destination or visit ref as q (e.g. q=CLIENT-12 or q=V1). Max 50 rows.',
      nickname: 'searchOperationStops',
      is_array: true,
      success: V01::Status.success(:code_200, V01::Entities::OperationStopSearch),
      failure: V01::Status.failures(is_array: true)
    params do
      requires :id, type: Integer
      optional :q, type: String, desc: 'ILIKE search on destination_snapshot ref/name/street/city, visit_snapshot ref, and store_snapshot name. Use the destination ref or visit ref as-is (partial match).'
    end
    get ':id/search_stops' do
      operation = find_operation!
      authorize!(:read, operation)
      stops = operation.operation_stops.executable.matching_q(params[:q], with_store: true).order(:index).limit(50)
      present_stop_search(stops)
    end

    desc 'Fetch one operation stop.',
      nickname: 'getOperationStop',
      success: V01::Status.success(:code_200, V01::Entities::OperationStop),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
      requires :stop_id, type: Integer
      optional :with_events, type: Boolean, default: false
      optional :with_media, type: Boolean, default: false
    end
    get ':id/stops/:stop_id' do
      operation = find_operation!
      authorize!(:read, operation)
      stop = find_operation_stop!(operation)
      stop = operation.operation_stops.includes(:operation_stop_status_events).with_attached_photos.with_attached_signature.find(stop.id)
      present stop, with: V01::Entities::OperationStop,
                    with_events: params[:with_events],
                    with_media: params[:with_media],
                    reseller: operation.customer.reseller
    end

    desc 'Update operation stop quantities or custom attributes.',
      nickname: 'updateOperationStop',
      success: V01::Status.success(:code_200, V01::Entities::OperationStop),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
      requires :stop_id, type: Integer
      optional :actual_quantities, type: Hash
      optional :custom_attributes, type: Hash
      optional :status, type: String, desc: 'Optional status reset/update (creates an event).'
      optional :recorded_at, type: DateTime
      optional :eta, type: DateTime
    end
    patch ':id/stops/:stop_id' do
      operation = find_operation!
      authorize!(:update, operation)
      require_operation_open!(operation)
      stop = find_operation_stop!(operation)
      save_actual_quantities!(stop, params[:actual_quantities])
      merge_custom_attributes!(stop, params[:custom_attributes])
      if params.key?(:status)
        attrs = {
          operation_stop: stop,
          status: params[:status],
          recorded_at: params[:recorded_at].presence || Time.current,
          source: 'api'
        }
        attrs[:eta] = params[:eta] if params.key?(:eta)
        OperationStops::RecordStatus.call(**attrs)
      end
      present stop.reload, with: V01::Entities::OperationStop
    end

    desc 'Append a stop status event. Does not move the cursor when recorded_at is older.',
      nickname: 'postOperationStopStatus',
      success: V01::Status.success(:code_201, V01::Entities::OperationStop),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
      requires :stop_id, type: Integer
      requires :status, type: String
      requires :recorded_at, type: DateTime
      optional :eta, type: DateTime
    end
    post ':id/stops/:stop_id/status' do
      operation = find_operation!
      authorize!(:update, operation)
      require_operation_open!(operation)
      operation_stop = find_operation_stop!(operation)
      attrs = {
        operation_stop: operation_stop,
        status: params[:status],
        recorded_at: params[:recorded_at],
        source: 'api'
      }
      attrs[:eta] = params[:eta] if params.key?(:eta)
      result = OperationStops::RecordStatus.call(**attrs)
      status 201
      present result[:operation_stop], with: V01::Entities::OperationStop, cursor_updated: result[:cursor_updated]
    end

    desc 'Attach photos to an operation stop.',
      nickname: 'createOperationStopPhotos',
      success: V01::Status.success(:code_201, V01::Entities::OperationStop),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
      requires :stop_id, type: Integer
      requires :photos, type: Array[File], desc: 'Image files.'
    end
    post ':id/stops/:stop_id/photos' do
      operation = find_operation!
      authorize!(:update, operation)
      require_proofs_enabled!
      stop = find_operation_stop!(operation)
      unless stop.attach_photos(params[:photos])
        error!({ message: stop.errors.full_messages.to_sentence.presence || 'photo upload failed', status: 422 }, 422)
      end
      status 201
      present stop.reload, with: V01::Entities::OperationStop, with_media: true
    end

    desc 'Delete a photo from an operation stop.',
      nickname: 'deleteOperationStopPhoto',
      success: V01::Status.success(:code_200, V01::Entities::OperationStop),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
      requires :stop_id, type: Integer
      requires :photo_id, type: Integer
    end
    delete ':id/stops/:stop_id/photos/:photo_id' do
      operation = find_operation!
      authorize!(:update, operation)
      stop = find_operation_stop!(operation)
      attachment = stop.photos_attachments.find_by(id: params[:photo_id]) ||
                   stop.photos_attachments.find_by!(blob_id: params[:photo_id])
      unless stop.destroy_photo(attachment)
        error!({ message: I18n.t('stops.mobile.photos_delete_expired'), status: 403 }, 403)
      end
      present stop.reload, with: V01::Entities::OperationStop, with_media: true
    end

    desc 'Attach a signature to an operation stop.',
      nickname: 'createOperationStopSignature',
      success: V01::Status.success(:code_201, V01::Entities::OperationStop),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
      requires :stop_id, type: Integer
      requires :signature, type: File
    end
    post ':id/stops/:stop_id/signature' do
      operation = find_operation!
      authorize!(:update, operation)
      require_proofs_enabled!
      stop = find_operation_stop!(operation)
      unless stop.attach_signature(params[:signature])
        error!({ message: stop.errors.full_messages.to_sentence.presence || 'signature upload failed', status: 422 }, 422)
      end
      status 201
      present stop.reload, with: V01::Entities::OperationStop, with_media: true
    end

    desc 'Update departure or arrival status on an operation route.',
      nickname: 'updateOperationRouteStatus',
      success: V01::Status.success(:code_200, V01::Entities::OperationRoute),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
      requires :route_id, type: Integer
      requires :leg, type: String, values: %w[departure arrival]
      optional :status, type: String
      optional :status_updated_at, type: DateTime
      optional :custom_attributes, type: Hash
    end
    patch ':id/routes/:route_id/status' do
      operation = find_operation!
      authorize!(:update, operation)
      require_operation_open!(operation)
      route = find_operation_route!(operation)
      if params.key?(:status)
        leg = params[:leg]
        status_value = params[:status].presence
        recorded_at = params[:status_updated_at].presence || Time.current
        stash_departure_loading_at!(route, leg, status_value)
        route.update!(
          "#{leg}_status" => status_value,
          "#{leg}_status_updated_at" => recorded_at
        )
      end
      merge_custom_attributes!(route, params[:custom_attributes])
      present route.reload, with: V01::Entities::OperationRoute
    end

    desc 'Record a vehicle position for an operation route.',
      nickname: 'updateOperationRoutePosition',
      success: V01::Status.success(:code_204),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
      requires :route_id, type: Integer
      requires :lat, type: Float
      requires :lng, type: Float
      requires :positioned_at, type: DateTime
      optional :heading, type: Float
      optional :speed, type: Float
      optional :accuracy, type: Float
      optional :altitude, type: Float
    end
    patch ':id/routes/:route_id/position' do
      operation = find_operation!
      authorize!(:update, operation)
      route = find_operation_route!(operation)
      VehiclePositions::Record.call(
        operation_route: route,
        lat: params[:lat],
        lng: params[:lng],
        positioned_at: params[:positioned_at],
        source: 'api',
        heading: params[:heading],
        speed: params[:speed],
        accuracy: params[:accuracy],
        altitude: params[:altitude],
        payload: {}
      )
      status 204
    rescue VehiclePositions::Record::MissingPositionedAt, VehiclePositions::Record::OperationNotOpen => e
      present_operation_error(e)
    end

    desc 'Transfer an operation stop to another route of the same operation.',
      nickname: 'transferOperationStop',
      success: V01::Status.success(:code_204),
      failure: V01::Status.failures
    params do
      requires :id, type: Integer
      requires :route_id, type: Integer
      requires :stop_id, type: Integer
      requires :target_operation_route_id, type: Integer
      optional :recorded_at, type: DateTime
    end
    patch ':id/routes/:route_id/transfer_stop' do
      operation = find_operation!
      authorize!(:update, operation)
      route = find_operation_route!(operation)
      operation_stop = route.operation_stops.find(params[:stop_id])
      target = operation.operation_routes.planned.find(params[:target_operation_route_id])
      OperationStops::Transfer.call(
        operation_stop: operation_stop,
        target_operation_route: target,
        recorded_at: params[:recorded_at].presence || Time.current,
        source: 'api'
      )
      status 204
    rescue OperationStops::Transfer::Error => e
      present_operation_error(e)
    end

    desc 'List proof media (photos/signatures) for an operation route.',
      nickname: 'getOperationRouteMedia',
      is_array: true,
      success: V01::Status.success(:code_200, V01::Entities::OperationMediaGroup),
      failure: V01::Status.failures(is_array: true)
    params do
      requires :id, type: Integer
      requires :route_id, type: Integer
    end
    get ':id/routes/:route_id/media' do
      operation = find_operation!
      authorize!(:read, operation)
      route = find_operation_route!(operation)
      stops = route.operation_stops.executable
                   .with_attached_photos
                   .with_attached_signature
                   .order(:index)
      groups = stops.filter_map { |stop|
        documents = stop.document_items
        next if documents.empty?

        { stop: stop, documents: documents }
      }
      present groups, with: V01::Entities::OperationMediaGroup
    end
  end
end
