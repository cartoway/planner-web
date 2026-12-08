# frozen_string_literal: true

require 'test_helper'

class RouteSidebarSerializerTest < ActionController::TestCase
  tests PlanningsController

  setup do
    request.host = resellers(:reseller_one).host
    sign_in users(:user_one)
  end

  def route_sidebar_view_helpers
    @controller.view_context
  end

  test 'merge_planning_route_errors_from_sidebar_routes ORs flags across routes' do
    routes_data = [
      { route_error: false, route_out_of_window: false, route_no_path: false },
      { route_error: true, route_out_of_window: true, route_no_path: false }
    ]
    RouteSidebarSerializer::ROUTE_ERROR_HASH_KEYS.each do |key|
      routes_data[0][key] = false unless routes_data[0].key?(key)
      routes_data[1][key] = false unless routes_data[1].key?(key)
    end

    merged = RouteSidebarSerializer.merge_planning_route_errors_from_sidebar_routes(routes_data)
    assert merged[:route_out_of_window]
    assert merged[:route_error]
  end

  test 'merge_planning_route_errors_from_sidebar_routes returns empty when no routes' do
    merged = RouteSidebarSerializer.merge_planning_route_errors_from_sidebar_routes([])
    assert_equal false, merged[:route_error]
    RouteSidebarSerializer::ROUTE_ERROR_HASH_KEYS.each do |key|
      assert_equal false, merged[key], "expected #{key} to be false"
    end
  end

  test 'planning_stops_totals sums route_data from all routes' do
    rd1 = Struct.new(:stops_size, :size_active, :size_store_reloads).new(3, 2, 1)
    rd2 = Struct.new(:stops_size, :size_active, :size_store_reloads).new(5, 1, 2)
    rd_out = Struct.new(:stops_size, :size_active, :size_store_reloads).new(4, 4, 0)
    route_stub = Struct.new(:route_data, :vehicle_usage_id)
    r1 = route_stub.new(rd1, 1)
    r2 = route_stub.new(rd2, 2)
    r_out = route_stub.new(rd_out, nil) # unassigned: counted in size, not in size_active
    r_nil = route_stub.new(nil, 3)
    planning = Struct.new(:routes).new([r1, r2, r_out, r_nil])
    totals = RouteSidebarSerializer.planning_stops_totals(planning)
    assert_equal 12, totals[:size]
    assert_equal 3, totals[:size_active]
    assert_equal 3, totals[:used_reloads]
  end

  test 'planning_stops_totals matches sum over all planning routes' do
    planning = plannings(:planning_one)
    totals = RouteSidebarSerializer.planning_stops_totals(planning)
    expected_size = planning.routes.sum { |r| r.route_data&.stops_size.to_i }
    expected_active = planning.routes.sum { |r| r.vehicle_usage_id ? r.route_data&.size_active.to_i : 0 }
    expected_reloads = planning.routes.sum { |r| r.route_data&.size_store_reloads.to_i }
    assert_equal expected_size, totals[:size]
    assert_equal expected_active, totals[:size_active]
    assert_equal expected_reloads, totals[:used_reloads]
  end

  test 'planning_stops_totals_for_routes sums only given routes' do
    planning = plannings(:planning_one)
    routes = planning.routes.to_a
    skip 'need at least two routes' if routes.size < 2

    subset = routes.first(1)
    partial = RouteSidebarSerializer.planning_stops_totals_for_routes(subset)
    full = RouteSidebarSerializer.planning_stops_totals_for_routes(routes)
    assert_operator partial[:size], :<=, full[:size]
    assert_equal(
      subset.sum { |r| r.route_data&.stops_size.to_i },
      partial[:size]
    )
  end

  test 'router_name uses translated router name' do
    route = routes(:route_one_one)
    planning = route.planning
    router = route.vehicle_usage.vehicle.default_router

    I18n.with_locale(:fr) do
      hash = RouteSidebarSerializer.new(
        route: route,
        planning: planning,
        with_stops: false,
        view_helpers: route_sidebar_view_helpers
      ).as_hash

      assert_equal 'Router fr', hash[:router_name]
      assert_not_equal router.name, hash[:router_name]
    end
  end

  test 'as_hash omits planning stop status filters' do
    route = routes(:route_one_one)

    hash = RouteSidebarSerializer.new(
      route: route,
      planning: route.planning,
      with_stops: true,
      view_helpers: route_sidebar_view_helpers
    ).as_hash

    refute hash.key?(:status_any)
    refute hash.key?(:status_present)
    refute hash.key?(:status_all)
    hash[:stops].to_a.each do |stop|
      refute stop.key?(:status)
      refute stop.key?(:status_code)
    end
    refute hash[:store_start]&.key?(:status)
    refute hash[:store_stop]&.key?(:status)
  end

  test 'as_hashes orders stops by index when stops_by_route_id is given' do
    route = Route.where(id: routes(:route_one_one).id).includes_destinations_and_stores.first!
    expected_ids = route.stops_ordered_by_index.map(&:id)

    hashes = RouteSidebarSerializer.as_hashes(
      [route],
      planning: route.planning,
      with_stops: true,
      view_helpers: route_sidebar_view_helpers,
      stops_by_route_id: { route.id => route.stops_ordered_by_index }
    )

    assert_equal 1, hashes.size
    assert_equal route.id, hashes[0][:route_id]
    assert_equal expected_ids, hashes[0][:stops].map { |s| s[:stop_id] }
  end

  test 'as_hashes without stops_by_route_id keeps out-of-route progressive load' do
    out_route = routes(:route_zero_one)
    vehicle_route = routes(:route_one_one)

    hashes = RouteSidebarSerializer.as_hashes(
      [out_route, vehicle_route],
      planning: out_route.planning,
      with_stops: true,
      view_helpers: route_sidebar_view_helpers
    ).index_by { |h| h[:route_id] }

    assert_equal false, hashes[out_route.id][:with_stops]
    assert_equal true, hashes[vehicle_route.id][:with_stops]
  end

  test 'as_hash with stops omits proofs and delivery note (owned by operation stops)' do
    route = Route.where(id: routes(:route_one_one).id).includes_destinations_and_stores.first!
    queries = []
    callback = lambda { |_name, _start, _finish, _id, payload|
      sql = payload[:sql].to_s
      queries << sql if sql.include?('active_storage_attachments')
    }

    ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') do
      hash = RouteSidebarSerializer.new(
        route: route,
        planning: route.planning,
        with_stops: true,
        view_helpers: route_sidebar_view_helpers
      ).as_hash

      stop = hash[:stops]&.find { |s| s[:stop_id] == stops(:stop_one_one).id } || hash[:stops]&.first
      assert stop, 'expected at least one serialized stop'
      refute stop.key?(:photos)
      refute stop.key?(:photos_present)
      refute stop.key?(:signature)
      refute stop.key?(:signature_present)
      refute stop.key?(:delivery_note)
    end

    assert_empty queries, "unexpected active_storage_attachments queries: #{queries}"
  end

  test 'as_hash includes regulatory_rest when vehicle usage has a regulatory rest' do
    route = routes(:route_one_one)
    planning = route.planning

    hash = RouteSidebarSerializer.new(
      route: route,
      planning: planning,
      with_stops: false,
      view_helpers: route_sidebar_view_helpers
    ).as_hash
    assert_equal false, hash[:regulatory_rest]

    enable_regulatory_rest!(route.vehicle_usage)
    route = Route.find(route.id)

    hash = RouteSidebarSerializer.new(
      route: route,
      planning: planning,
      with_stops: false,
      view_helpers: route_sidebar_view_helpers
    ).as_hash
    assert_equal true, hash[:regulatory_rest]
  end

  test 'merge_planning_route_errors_from_models reads route attribute methods' do
    attrs = RouteSidebarSerializer::ROUTE_ERROR_HASH_KEYS.index_with { false }.merge(route_out_of_window: true)
    fake_route = Object.new
    RouteSidebarSerializer::ROUTE_ERROR_HASH_KEYS.each do |key|
      meth = key.to_s.delete_prefix('route_').to_sym
      value = attrs[key]
      fake_route.define_singleton_method(meth) { value }
    end

    merged = RouteSidebarSerializer.merge_planning_route_errors_from_models([fake_route])
    assert merged[:route_out_of_window]
    assert merged[:route_error]
  end
end
