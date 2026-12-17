# frozen_string_literal: true

require 'test_helper'

class RecordStatusTest < ActiveSupport::TestCase
  include ActionCable::TestHelper
  setup do
    @planning = plannings(:planning_one)
    @operation = publish_operation!(planning: @planning)
    @stop = @operation.operation_stops.find_by!(visit_id: visits(:visit_one).id)
  end

  teardown do
    Operation.where(customer_id: @planning.customer_id).delete_all
  end

  test 'keeps the full timeline and does not regress the cursor' do
    t1 = Time.zone.parse('2026-09-25 10:00')
    t2 = Time.zone.parse('2026-09-25 11:00')
    t0 = Time.zone.parse('2026-09-25 09:00')
    OperationStops::RecordStatus.call(operation_stop: @stop, status: 'started', recorded_at: t1, source: 'mobile')
    OperationStops::RecordStatus.call(operation_stop: @stop, status: 'delivered', recorded_at: t2, source: 'mobile')
    OperationStops::RecordStatus.call(operation_stop: @stop, status: 'planned', recorded_at: t0, source: 'mobile')

    @stop.reload
    assert_equal %w[planned started delivered], @stop.operation_stop_status_events.order(:recorded_at).pluck(:status)
    assert_equal 'delivered', @stop.status
    assert_equal t2, @stop.status_updated_at
    refute_includes Stop.column_names, 'status'
  end

  test 'records status reset in the timeline and clears the cursor' do
    t1 = Time.zone.parse('2026-09-25 10:00')
    t2 = Time.zone.parse('2026-09-25 11:00')
    OperationStops::RecordStatus.call(operation_stop: @stop, status: 'delivered', recorded_at: t1, source: 'mobile')
    OperationStops::RecordStatus.call(operation_stop: @stop, status: nil, recorded_at: t2, source: 'mobile')

    @stop.reload
    assert_equal ['delivered', nil], @stop.operation_stop_status_events.order(:recorded_at).pluck(:status)
    assert_nil @stop.status
    assert_equal t2, @stop.status_updated_at
  end

  test 'omitted eta keeps the existing cursor eta' do
    t1 = Time.zone.parse('2026-09-25 10:00')
    t2 = Time.zone.parse('2026-09-25 11:00')
    eta = Time.zone.parse('2026-09-25 10:30')
    OperationStops::RecordStatus.call(operation_stop: @stop, status: 'intransit', eta: eta, recorded_at: t1, source: 'device')
    OperationStops::RecordStatus.call(operation_stop: @stop, status: 'delivered', recorded_at: t2, source: 'mobile')

    @stop.reload
    assert_equal 'delivered', @stop.status
    assert_equal eta, @stop.eta
  end

  test 'eta-only update keeps the existing status' do
    t1 = Time.zone.parse('2026-09-25 10:00')
    t2 = Time.zone.parse('2026-09-25 11:00')
    eta = Time.zone.parse('2026-09-25 11:15')
    OperationStops::RecordStatus.call(operation_stop: @stop, status: 'intransit', recorded_at: t1, source: 'mobile')
    OperationStops::RecordStatus.call(operation_stop: @stop, eta: eta, recorded_at: t2, source: 'device')

    @stop.reload
    assert_equal 'intransit', @stop.status
    assert_equal eta, @stop.eta
  end

  test 'update_cursor false keeps timeline only' do
    t1 = Time.zone.parse('2026-09-25 10:00')
    t2 = Time.zone.parse('2026-09-25 11:00')
    OperationStops::RecordStatus.call(operation_stop: @stop, status: 'intransit', recorded_at: t1, source: 'mobile')
    OperationStops::RecordStatus.call(
      operation_stop: @stop,
      status: 'email_sent',
      recorded_at: t2,
      source: 'backoffice',
      update_cursor: false
    )

    @stop.reload
    assert_includes @stop.operation_stop_status_events.pluck(:status), 'email_sent'
    assert_equal 'intransit', @stop.status
    assert_equal t1, @stop.status_updated_at
  end

  test 'does not allow resetting a transferred status' do
    target = @operation.operation_routes.planned.where.not(id: @stop.operation_route_id).detect { |route| route.route_id.present? }
    skip 'Need a second vehicle route' unless target
    OperationStops::Transfer.call(
      operation_stop: @stop,
      target_operation_route: target,
      recorded_at: Time.zone.parse('2026-09-25 12:00'),
      source: 'mobile'
    )

    assert_raises(ArgumentError) do
      OperationStops::RecordStatus.call(
        operation_stop: @stop.reload,
        status: nil,
        recorded_at: Time.zone.parse('2026-09-25 13:00'),
        source: 'mobile'
      )
    end
    assert_equal 'transferred', @stop.reload.status
  end

  test 'broadcasts a stop patch instead of a full page refresh' do
    operation = @stop.operation_route.operation
    Turbo::StreamsChannel.stubs(:broadcast_refresh_to)
    Turbo::StreamsChannel.expects(:broadcast_stream_to).at_least_once.with { |stream, kwargs|
      html = kwargs[:content].to_s
      stream == operation && html.include?('refresh_stop') && html.include?(@stop.id.to_s)
    }

    OperationStops::RecordStatus.call(operation_stop: @stop, status: 'delivered', recorded_at: Time.zone.parse('2026-09-25 11:00'), source: 'mobile')
  end

  test 'stop patch carries aside kinds without translated labels' do
    content = nil
    Turbo::StreamsChannel.stubs(:broadcast_refresh_to)
    Turbo::StreamsChannel.stubs(:broadcast_stream_to).with { |_stream, kwargs|
      content = kwargs[:content].to_s
      true
    }
    I18n.with_locale(:en) do
      OperationStops::RecordStatus.call(operation_stop: @stop, status: 'delivered', recorded_at: Time.zone.parse('2026-09-25 11:00'), source: 'mobile')
    end
    json = CGI.unescapeHTML(content[%r{<template>(.*)</template>}m, 1].to_s)
    payload = JSON.parse(json)
    assert_equal 'delivered', payload['status']
    assert_equal true, payload['delivery_note_exportable']
    assert_kind_of Array, payload['asides']
    assert payload['asides'].first&.dig('kind')
    assert payload['asides'].first&.key?('css')
    # Page fills labels from data-live-i18n — worker must not ship locale-bound text.
    refute payload['asides'].any? { |aside| aside.key?('label') }
    refute payload.key?('status_label')
    refute payload.key?('stops_label')
    refute payload['asides'].any? { |aside| aside.key?('text') }
    refute_includes json, I18n.t('plannings.edit.stop_status.delivered', locale: :en)
    refute_includes json, I18n.t('operations.show.stops', locale: :en)
  end

  test 'stop patch includes served quantities on the route board' do
    content = nil
    Turbo::StreamsChannel.stubs(:broadcast_refresh_to)
    Turbo::StreamsChannel.stubs(:broadcast_stream_to).with { |_stream, kwargs|
      content = kwargs[:content].to_s
      true
    }
    OperationStops::RecordStatus.call(operation_stop: @stop, status: 'delivered', recorded_at: Time.zone.parse('2026-09-25 11:00'), source: 'mobile')
    json = CGI.unescapeHTML(content[%r{<template>(.*)</template>}m, 1].to_s)
    payload = JSON.parse(json)
    units = payload.dig('route', 'units')
    assert units.is_a?(Array)
    assert units.any? { |unit| unit['delivered'].to_f.positive? || unit['delivery'].to_f.positive? }
    board_unit = @stop.operation_route.board[:units].find { |unit| unit[:delivery].to_f.positive? }
    assert board_unit
    patch_unit = units.find { |unit| unit['id'].to_s == board_unit[:id].to_s }
    assert_in_delta board_unit[:delivered], patch_unit['delivered'].to_f, 0.001
    assert_in_delta board_unit[:delivery], patch_unit['delivery'].to_f, 0.001
  end

  test 'stop patch clocks use customer timezone even when Time.zone is UTC' do
    @operation.customer.users.order(:id).first.update_columns(time_zone: 'Paris')
    @stop.operation_route.operation.update_columns(date: Date.new(2026, 9, 25))
    # 10:00 UTC = 12:00 Paris (CEST in September)
    recorded = Time.utc(2026, 9, 25, 10, 0, 0)
    content = nil
    Turbo::StreamsChannel.stubs(:broadcast_refresh_to)
    Turbo::StreamsChannel.stubs(:broadcast_stream_to).with { |_stream, kwargs|
      content = kwargs[:content].to_s
      true
    }

    Time.use_zone('UTC') do
      OperationStops::RecordStatus.call(operation_stop: @stop, status: 'delivered', recorded_at: recorded, source: 'mobile')
    end

    json = CGI.unescapeHTML(content[%r{<template>(.*)</template>}m, 1].to_s)
    payload = JSON.parse(json)
    assert_equal '12:00', payload['actual_departure_clock']
  end

  test 'board sums late minutes and ignores early arrivals' do
    route = @operation.operation_routes.includes(:operation_stops).detect { |candidate|
      candidate.operation_stops.count { |stop| stop.kind == 'visit' && stop.stop_snapshot['time'].present? } >= 2
    }
    assert route
    late, early = route.operation_stops.select { |stop| stop.kind == 'visit' && stop.stop_snapshot['time'].present? }.first(2)
    # Delay is vs planned departure (arrival + service), not arrival alone.
    late.update_columns(status: 'delivered', status_updated_at: late.planned_departure_at + 10.minutes)
    early.update_columns(status: 'delivered', status_updated_at: early.planned_departure_at - 8.minutes)

    assert_equal 10, route.board[:delay]
  end
end
