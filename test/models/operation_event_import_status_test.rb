# frozen_string_literal: true

require 'test_helper'

class OperationEventImportStatusTest < ActiveSupport::TestCase
  test 'attrs_open_for_event_import forces historized rows open for status-event INSERT' do
    open_attrs = { 'status' => 'in_progress', 'closed_at' => nil }
    assert_equal open_attrs, Operation.attrs_open_for_event_import(open_attrs)

    closed = { 'status' => 'historized', 'closed_at' => Time.zone.parse('2026-09-25 18:00'), 'name' => 'A' }
    opened = Operation.attrs_open_for_event_import(closed)
    assert_equal 'in_progress', opened['status']
    assert_nil opened['closed_at']
    assert_equal 'A', opened['name']
    assert_equal 'historized', closed['status']
  end

  test 'restore_closed_after_event_import groups updates by status and closed_at' do
    planning = plannings(:planning_one)
    first = publish_operation!(planning: planning, name: 'One', date: Date.current)
    second = publish_operation!(planning: planning, clear: false, name: 'Two', date: Date.current + 1)
    closed_at = Time.zone.parse('2026-09-25 18:00')
    first.update!(status: 'historized', closed_at: closed_at)
    second.update!(status: 'historized', closed_at: closed_at)

    # Simulate duplication: ids map to themselves after a fake reopen.
    Operation.where(id: [first.id, second.id]).update_all(status: 'in_progress', closed_at: nil)
    Operation.restore_closed_after_event_import([first, second], first.id => first.id, second.id => second.id)

    assert_equal 'historized', first.reload.status
    assert_equal closed_at, first.closed_at
    assert_equal 'historized', second.reload.status
    assert_equal closed_at, second.closed_at
  ensure
    Operation.where(customer_id: planning.customer_id).delete_all if planning
  end
end
