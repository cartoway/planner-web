# frozen_string_literal: true

module Operations
  # Bulk-copies preloaded operations (and nested rows) onto a duplicated customer.
  class DuplicateForCustomer
    def self.call(**)
      new(**).call
    end

    def initialize(old_operations:, customer_id:, id_maps:)
      @old_operations = old_operations
      @customer_id = customer_id
      @id_maps = id_maps
    end

    def call
      return {} if @old_operations.empty?

      @old_routes = @old_operations.flat_map { |operation| operation.operation_routes.to_a }
      @old_stops = @old_routes.flat_map { |operation_route| operation_route.operation_stops.to_a }

      operation_ids_map = import_operations
      operation_route_ids_map = import_routes(operation_ids_map)
      operation_stop_ids_map = import_stops(operation_route_ids_map)
      import_status_events(operation_stop_ids_map)
      import_vehicle_positions(operation_ids_map, operation_route_ids_map)
      import_delivery_trackings(operation_ids_map)
      Operation.restore_closed_after_event_import(@old_operations, operation_ids_map)
      operation_ids_map
    end

    private

    def import_operations
      attributes = @old_operations.map { |operation|
        attrs = operation.import_attributes.except('id', 'demo_job_id')
        attrs['customer_id'] = @customer_id
        attrs['planning_id'] = @id_maps[:planning][attrs['planning_id']]
        Operation.attrs_open_for_event_import(attrs)
      }
      ids = Operation.import_in_batches(attributes, validate: false)
      Hash[@old_operations.map(&:id).zip(ids)]
    end

    def import_routes(operation_ids_map)
      attributes = @old_routes.map { |operation_route|
        attrs = operation_route.import_attributes.except('id')
        attrs['operation_id'] = operation_ids_map[attrs['operation_id']]
        attrs['route_id'] = @id_maps[:route][attrs['route_id']]
        attrs['vehicle_usage_id'] = @id_maps[:vehicle_usage][attrs['vehicle_usage_id']]
        attrs['vehicle_id'] = @id_maps[:vehicle][attrs['vehicle_id']]
        attrs
      }
      ids = OperationRoute.import_in_batches(attributes, validate: false)
      Hash[@old_routes.map(&:id).zip(ids)]
    end

    def import_stops(operation_route_ids_map)
      attributes = @old_stops.map { |operation_stop|
        attrs = operation_stop.import_attributes.except('id')
        attrs['operation_route_id'] = operation_route_ids_map[attrs['operation_route_id']]
        attrs['stop_id'] = @id_maps[:stop][attrs['stop_id']]
        attrs['visit_id'] = @id_maps[:visit][attrs['visit_id']]
        attrs['destination_id'] = @id_maps[:destination][attrs['destination_id']]
        attrs['store_id'] = @id_maps[:store][attrs['store_id']]
        attrs['store_reload_id'] = @id_maps[:store_reload][attrs['store_reload_id']]
        attrs
      }
      ids = OperationStop.import_in_batches(attributes, validate: false)
      Hash[@old_stops.map(&:id).zip(ids)]
    end

    def import_status_events(operation_stop_ids_map)
      attributes = @old_stops.flat_map { |operation_stop|
        operation_stop.operation_stop_status_events.map { |event|
          attrs = event.import_attributes.except('id')
          attrs['operation_stop_id'] = operation_stop_ids_map[operation_stop.id]
          attrs
        }
      }
      OperationStopStatusEvent.import_in_batches(attributes, validate: false) if attributes.any?
    end

    def import_vehicle_positions(operation_ids_map, operation_route_ids_map)
      attributes = @old_routes.flat_map { |operation_route|
        operation_route.vehicle_positions.map { |position|
          attrs = position.import_attributes.except('id')
          attrs['customer_id'] = @customer_id
          attrs['vehicle_id'] = @id_maps[:vehicle][attrs['vehicle_id']]
          attrs['operation_id'] = operation_ids_map[attrs['operation_id']]
          attrs['operation_route_id'] = operation_route_ids_map[attrs['operation_route_id']]
          attrs
        }
      }
      VehiclePosition.import_in_batches(attributes, validate: false) if attributes.any?
    end

    def import_delivery_trackings(operation_ids_map)
      attributes = @old_operations.flat_map { |operation|
        operation.operation_delivery_trackings.map { |tracking|
          attrs = tracking.import_attributes.except('id')
          attrs['operation_id'] = operation_ids_map[operation.id]
          attrs['destination_id'] = @id_maps[:destination][attrs['destination_id']] || attrs['destination_id']
          attrs['token'] = SecureRandom.urlsafe_base64(24)
          attrs
        }
      }
      OperationDeliveryTracking.import_in_batches(attributes, validate: false) if attributes.any?
    end
  end
end
