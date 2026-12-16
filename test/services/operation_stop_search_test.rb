# frozen_string_literal: true

require 'test_helper'

class OperationStopSearchTest < ActiveSupport::TestCase
  setup do
    @planning = plannings(:planning_one)
    @customer = @planning.customer
    @operation = publish_operation!(planning: @planning)
  end

  teardown do
    Operation.where(customer_id: @customer.id).delete_all
  end

  test 'finds a stop from the snapshot after the destination is gone' do
    destination = destinations(:destination_one)
    destination.delete
    stops = OperationStop.search_by_destination_info(
      query: 'Bordeau',
      from: @operation.date,
      to: @operation.date,
      customer_id: @customer.id
    )
    assert stops.any?
    assert stops.all? { |stop| stop.destination_snapshot['city'] == 'Bordeau' }
    assert stops.all? { |stop| stop.destination_id.nil? }
  end

  test 'search returns stops from in_progress operations' do
    assert_equal 'in_progress', @operation.status
    stops = OperationStop.search_by_destination_info(
      from: @operation.date,
      to: @operation.date,
      customer_id: @customer.id
    )
    assert stops.joins(:operation_route).where(operation_routes: { operation_id: @operation.id }).exists?
  end

  test 'search matches destination and visit ref' do
    stop = @operation.operation_stops.find { |s| s.kind == 'visit' && s.destination_snapshot['ref'].present? }
    skip 'need a visit stop with destination ref' unless stop
    visit_ref = stop.visit_snapshot['ref'].presence || 'VISIT-REF-Q'
    stop.update_columns(visit_snapshot: stop.visit_snapshot.merge('ref' => visit_ref))

    by_dest = OperationStop.search_by_destination_info(
      query: stop.destination_snapshot['ref'],
      from: @operation.date,
      to: @operation.date,
      customer_id: @customer.id
    )
    assert_includes by_dest.map(&:id), stop.id

    by_visit = OperationStop.search_by_destination_info(
      query: visit_ref,
      from: @operation.date,
      to: @operation.date,
      customer_id: @customer.id
    )
    assert_includes by_visit.map(&:id), stop.id
  end

  test 'for_destination and for_visit include historized and current operations' do
    destination = destinations(:destination_one)
    visit = visits(:visit_one)
    OperationStop.where(destination_id: destination.id, operation_route_id: @operation.operation_route_ids)
                 .update_all(visit_id: nil)
    @operation.update_columns(date: Date.yesterday, status: 'historized')
    assert OperationStop.for_destination(destination).where(operation_route_id: @operation.operation_route_ids).any?

    orphan = OperationStop.for_destination(destination).find { |stop| @operation.operation_route_ids.include?(stop.operation_route_id) }
    orphan.update_columns(visit_id: visit.id)
    assert OperationStop.for_visit(visit).where(id: orphan.id).exists?
    assert orphan.reload.historized_operation?

    @operation.update_columns(date: Date.current, status: 'in_progress')
    assert_not orphan.reload.historized_operation?
    assert OperationStop.for_visit(visit).where(id: orphan.id).exists?
  end

  test 'for_destination only lists stops no longer linked to a visit' do
    destination = destinations(:destination_one)
    stops = OperationStop.where(destination_id: destination.id, operation_route_id: @operation.operation_route_ids)
    assert stops.any?
    assert stops.all? { |stop| stop.visit_id.present? }
    assert_empty OperationStop.for_destination(destination)

    orphan = stops.first
    orphan.update_columns(visit_id: nil)
    listed = OperationStop.for_destination(destination)
    assert_equal [orphan.id], listed.map(&:id)
  end

  test 'for_visits loads stops for many visits in one relation' do
    visit = visits(:visit_one)
    other = visits(:visit_two)
    stops = OperationStop.for_visits([visit.id, other.id]).to_a
    assert stops.any?
    assert stops.all? { |stop| [visit.id, other.id].include?(stop.visit_id) }
  end
end
