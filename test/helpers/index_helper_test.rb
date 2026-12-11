# frozen_string_literal: true

# Copyright © Cartoway
require 'test_helper'

class IndexHelperTest < ActionView::TestCase
  test 'customer_summary includes latest operations' do
    @customer = customers(:customer_one)
    planning = plannings(:planning_one)
    operation = publish_operation!(planning: planning)
    operation.update_columns(name: 'Summary Op')

    summary = customer_summary

    assert_equal 1, summary[:operations][:count]
    assert_equal ['Summary Op'], summary[:operations][:latest].map(&:name)
  ensure
    Operation.where(customer_id: @customer.id).delete_all
  end

  test 'customer_summary preloads routes on latest plannings' do
    @customer = customers(:customer_one)
    summary = customer_summary
    planning = summary[:plannings][:latest].first
    assert planning
    assert planning.association(:routes).loaded?
    assert_equal @customer.plannings_count, summary[:plannings][:count]
  end
end
