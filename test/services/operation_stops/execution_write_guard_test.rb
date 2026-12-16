# frozen_string_literal: true

require 'test_helper'

class ExecutionWriteGuardTest < ActiveSupport::TestCase
  setup do
    @planning = plannings(:planning_one)
    @operation = publish_operation!(planning: @planning)
    @stop = @operation.operation_stops.find_by!(visit_id: visits(:visit_one).id)
    @route = @stop.operation_route
  end

  teardown do
    Operation.where(customer_id: @planning.customer_id).delete_all
  end

  test 'allows status writes while the operation is open' do
    OperationStops::RecordStatus.call(
      operation_stop: @stop,
      status: 'delivered',
      recorded_at: 1.hour.ago,
      source: 'mobile'
    )
    assert_equal 'delivered', @stop.reload.status
  end

  test 'rejects status writes as soon as the operation is historized' do
    @operation.update!(status: 'historized', closed_at: Time.current)

    assert_raises(ActiveRecord::StatementInvalid) do
      OperationStops::RecordStatus.call(
        operation_stop: @stop,
        status: 'delivered',
        recorded_at: 5.minutes.ago,
        source: 'mobile'
      )
    end
    assert_nil @stop.reload.status
  end

  test 'rejects quantities-only writes on a historized operation' do
    @stop.update_columns(status: 'delivered', status_updated_at: 1.hour.ago)
    @operation.update!(status: 'historized', closed_at: Time.current)

    assert_raises(ActiveRecord::StatementInvalid) do
      @stop.update!(actual_quantities: { 'deliveries' => { '1' => 2.0 } })
    end
  end

  test 'allows snapshot-only updates on a historized operation' do
    @operation.update!(status: 'historized', closed_at: Time.current)
    snap = @stop.visit_snapshot.merge('comment' => 'sync refresh')

    assert_nothing_raised do
      @stop.update!(visit_snapshot: snap)
    end
    assert_equal 'sync refresh', @stop.reload.visit_snapshot['comment']
  end

  test 'rejects depot status writes on a historized operation' do
    @operation.update!(status: 'historized', closed_at: Time.current)

    assert_raises(ActiveRecord::StatementInvalid) do
      @route.update!(
        departure_status: 'atstore',
        departure_status_updated_at: Time.current
      )
    end
    assert_nil @route.reload.departure_status
  end

  test 'allows delivery_note_sent after historization' do
    @operation.update!(status: 'historized', closed_at: Time.current)

    assert_difference -> { @stop.operation_stop_status_events.where(status: OperationStopStatusEvent::DELIVERY_NOTE_SENT).count }, 1 do
      OperationStops::RecordStatus.call(
        operation_stop: @stop,
        status: OperationStopStatusEvent::DELIVERY_NOTE_SENT,
        recorded_at: Time.current,
        source: 'backoffice',
        update_cursor: false,
        payload: { 'channel' => 'email', 'to' => 'a@b.c' }
      )
    end
    assert_nil @stop.reload.status
  end
end
