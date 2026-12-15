# frozen_string_literal: true

# Full Operation entity walks every stop's tracking_url — preload once.
module OperationPresentation
  extend Grape::API::Helpers

  def represent_operation_full(operation)
    ActiveRecord::Associations::Preloader.new.preload(operation, { operation_routes: :operation_stops })
    stops = operation.operation_routes.flat_map { |route| route.operation_stops.to_a }
    OperationStop.preload_active_delivery_trackings!(stops)
    V01::Entities::Operation.represent(operation, type: :full, reseller: operation.customer.reseller)
  end

  def present_operation_full(operation)
    present represent_operation_full(operation)
  end
end
