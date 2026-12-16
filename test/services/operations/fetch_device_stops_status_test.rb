# frozen_string_literal: true

require 'test_helper'

class Operations::FetchDeviceStopsStatusTest < ActiveSupport::TestCase
  setup do
    @planning = plannings(:planning_one)
    @customer = @planning.customer
    Operation.where(customer_id: @customer.id).delete_all
    @customer.update!(enable_proofs: true, devices: { tomtom: { enable: true, account: 'a', user: 'u', password: 'p' } })
    @operation = publish_operation!(planning: @planning, route_ids: [routes(:route_one_one).id])
    @stop = @operation.operation_stops.find_by!(visit_id: visits(:visit_one).id)
  end

  teardown do
    Operation.where(customer_id: @customer.id).delete_all
  end

  test 'writes device status and quantities onto operation stops' do
    unit = deliverable_units(:deliverable_unit_one_two)
    Planner::Application.config.devices.tomtom.stubs(:fetch_stops).returns([
      { order_id: "v#{visits(:visit_one).id}", status: 'Finished', eta: Time.zone.parse('2026-10-05 11:00') },
      {
        order_id: "v#{visits(:visit_one).id}",
        update_quantities: true,
        deliveries: [{ label: unit.label, delivery: '12.5' }]
      }
    ])

    Operations::FetchDeviceStopsStatus.call(operation: @operation)

    @stop.reload
    assert_equal 'Finished', @stop.status
    assert @stop.status_updated_at
    assert_equal 1, @stop.operation_stop_status_events.where(source: 'device').count
    assert_in_delta 12.5, @stop.actual_quantities.dig('deliveries', unit.id.to_s)
  end

  test 'does not clear a terminal mobile status with an eta-only device row' do
    eta = Time.zone.parse('2026-10-05 10:30')
    OperationStops::RecordStatus.call(
      operation_stop: @stop,
      status: 'delivered',
      eta: eta,
      recorded_at: Time.zone.parse('2026-10-05 10:00'),
      source: 'mobile'
    )
    Planner::Application.config.devices.tomtom.stubs(:fetch_stops).returns([
      { order_id: "v#{visits(:visit_one).id}", status: nil, eta: Time.zone.parse('2026-10-05 11:00') }
    ])

    Operations::FetchDeviceStopsStatus.call(operation: @operation)

    @stop.reload
    assert_equal 'delivered', @stop.status
    assert_equal eta, @stop.eta
  end
end
