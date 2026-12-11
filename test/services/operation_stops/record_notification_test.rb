# frozen_string_literal: true

require 'test_helper'

class OperationStops::RecordNotificationTest < ActiveSupport::TestCase
  setup do
    @planning = plannings(:planning_one)
    @operation = publish_operation!(planning: @planning, date: Date.current)
    @stop = @operation.operation_stops.where(kind: 'visit').order(:index).first
    OperationStops::RecordStatus.call(
      operation_stop: @stop,
      status: 'delivered',
      recorded_at: 1.hour.ago,
      source: 'mobile'
    )
  end

  teardown do
    Operation.where(customer_id: @planning.customer_id).delete_all
  end

  test 'records timeline without mark_sent when mark_sent is false' do
    assert_difference -> { @stop.operation_stop_status_events.where(status: OperationStopStatusEvent::DELIVERY_NOTE_SENT).count }, 1 do
      OperationStops::RecordNotification.call(
        operation_stop: @stop,
        status: OperationStopStatusEvent::DELIVERY_NOTE_SENT,
        channel: 'email',
        to: 'a@b.c',
        mark_sent: false
      )
    end
    @stop.reload
    assert_equal 'delivered', @stop.status
    assert_nil @stop.last_sent_at
  end

  test 'records timeline and mark_sent when requested' do
    OperationStops::RecordNotification.call(
      operation_stop: @stop,
      status: OperationStopStatusEvent::EMAIL_SENT,
      channel: 'email',
      to: 'a@b.c',
      mark_sent: true
    )
    @stop.reload
    assert_equal 'delivered', @stop.status
    assert @stop.last_sent_at
    assert_equal 'email', @stop.last_sent_to
  end
end
