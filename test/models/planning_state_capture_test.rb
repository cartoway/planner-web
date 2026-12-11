# frozen_string_literal: true

require 'test_helper'
require 'routers/router_wrapper'

class PlanningStateCaptureTest < ActiveSupport::TestCase
  setup do
    @planning = Planning.where(id: plannings(:planning_one).id).preload_route_details.first!
    @planning.planning_states.delete_all
  end

  def around
    Routers::RouterWrapper.stub_any_instance(:compute_batch, lambda { |_url, _mode, _dimension, segments, _options|
      segments.collect { |_i| [1, 1, '_ibE_seK_seK_seK'] }
    }) do
      Routers::RouterWrapper.stub_any_instance(:matrix, lambda { |_url, _mode, _dimensions, row, column, _options|
        [Array.new(row.size) { Array.new(column.size, 0) }]
      }) do
        yield
      end
    end
  end

  test 'capture_state stores structure and statistics' do
    assert_difference('PlanningState.count', 1) do
      @planning.capture_state!(trigger: 'move')
    end

    state = @planning.planning_states.first
    assert_equal 'move', state.trigger
    assert_equal 'individual', state.category
    assert state.payload['routes'].present?
    assert state.statistics.key?('distance_total')
    assert state.statistics.key?('duration_total')
    assert state.statistics.key?('stops_size')
    assert state.statistics.key?('size_store_reloads')
    assert state.statistics.key?('routes_visits_duration')
  end

  test 'capture_state includes unassigned stops in stop counters' do
    snapshot = Planning.where(id: @planning.id)
                       .preload(routes: Planning::ROUTE_DATA_PRELOAD + [:vehicle_usage])
                       .first!
    expected_stops_size = snapshot.routes.sum { |route| route.stops_size.to_i }
    expected_stops_size_active = snapshot.routes.select(&:vehicle_usage).sum { |route| route.size_active.to_i }
    expected_store_reloads = snapshot.routes.sum { |route| route.size_store_reloads.to_i }
    out_of_route = snapshot.routes.find { |route| route.vehicle_usage_id.nil? }
    assert_operator out_of_route.stops_size.to_i, :>, 0

    @planning.capture_state!(trigger: 'move')
    statistics = @planning.planning_states.last.statistics

    assert_equal expected_stops_size, statistics['stops_size']
    assert_equal expected_stops_size_active, statistics['stops_size_active']
    assert_equal expected_store_reloads, statistics['size_store_reloads']
  end

  test 'capture_state does not load stops on planning association' do
    planning = Planning.where(id: plannings(:planning_one).id).preload_routes_without_stops.first!

    planning.capture_state!(trigger: 'move')

    assert planning.association(:routes).loaded?
    assert planning.routes.all? { |route| !route.association(:stops).loaded? }
  end

  test 'capture_state does not load visits or destinations graph' do
    planning = Planning.where(id: plannings(:planning_one).id).preload_routes_without_stops.first!
    graph_queries = count_queries(/FROM "(visits|destinations)"/) do
      planning.capture_state!(trigger: 'move')
    end

    assert_equal 0, graph_queries, 'state capture must not preload visits/destinations'
    assert planning.planning_states.last.payload['routes'].present?
  end

  test 'capture_state statistics match route_data helpers without loading stops' do
    snapshot = Planning.where(id: @planning.id)
                       .preload(routes: Planning::ROUTE_DATA_PRELOAD + [{ vehicle_usage: :vehicle_usage_set }])
                       .first!
    expected = {
      'stops_size' => snapshot.routes.sum { |route| route.stops_size.to_i },
      'stops_size_active' => snapshot.routes.select(&:vehicle_usage).sum { |route| route.size_active.to_i },
      'size_store_reloads' => snapshot.routes.sum { |route| route.size_store_reloads.to_i },
      'distance_total' => snapshot.routes.sum { |route| route.distance.to_f }
    }

    @planning.capture_state!(trigger: 'move')
    statistics = @planning.planning_states.last.statistics

    assert_equal expected['stops_size'], statistics['stops_size']
    assert_equal expected['stops_size_active'], statistics['stops_size_active']
    assert_equal expected['size_store_reloads'], statistics['size_store_reloads']
    assert_in_delta expected['distance_total'], statistics['distance_total'], 0.001
    assert snapshot.routes.none? { |route| route.association(:stops).loaded? }
  end

  test 'capture_state statistics do not N+1 on vehicle_usage_set' do
    planning = Planning.find(@planning.id)
    set_queries = count_queries(/FROM "vehicle_usage_sets"/) do
      planning.capture_state!(trigger: 'move')
    end

    assert_operator set_queries, :<=, 1, 'vehicle_usage_set must be preloaded for duration stats'
    assert planning.planning_states.last.statistics.key?('duration_total')
  end

  test 'capture_state does not run compute_saved' do
    @planning.stubs(:compute_saved!).raises('compute_saved! must not be called by capture_state!')
    assert_difference('PlanningState.count', 1) do
      @planning.capture_state!(trigger: 'move')
    end
  end

  test 'capture_state stores stop rests in snapshot' do
    route = routes(:route_one_one)
    rest = stops(:stop_one_four)

    @planning.capture_state!(trigger: 'move')
    route_snapshot = @planning.planning_states.last.payload['routes'].find { |snapshot| snapshot['route_id'] == route.id }
    rest_snapshot = route_snapshot['stops'].find { |stop| stop['type'] == 'rest' }

    assert rest_snapshot
    assert_equal rest.active, rest_snapshot['active']
    assert_equal rest.index, rest_snapshot['index']
  end

  test 'capture_state stores route ref in snapshot' do
    route = routes(:route_one_one)

    @planning.capture_state!(trigger: 'move')
    route_snapshot = @planning.planning_states.last.payload['routes'].find { |snapshot| snapshot['route_id'] == route.id }

    assert_equal route.ref, route_snapshot['ref']
  end

  test 'reapply_state restores stop rests from snapshot' do
    route = routes(:route_one_one)
    rest = stops(:stop_one_four)
    vehicle_usage_id = route.vehicle_usage_id

    @planning.capture_state!(trigger: 'move')
    state = @planning.planning_states.last

    Stop.where(route_id: route.id, type: StopRest.name).delete_all
    route.reload
    assert_empty route.stops.grep(StopRest)

    assert @planning.reapply_state!(state)
    @planning.reload

    restored_route = @planning.routes.find { |snapshot| snapshot.vehicle_usage_id == vehicle_usage_id }
    restored_rest = restored_route.stops.grep(StopRest).first
    assert restored_rest
    assert_equal rest.index, restored_rest.index
    assert_equal rest.active, restored_rest.active
  end

  test 'reapply_state restores structure from snapshot' do
    @planning.capture_state!(trigger: 'move')
    state = @planning.planning_states.first

    @planning.routes.select(&:vehicle_usage?).each { |route| route.set_visits([], false) }

    assert @planning.reapply_state!(state)
    @planning.reload

    snapshot_visit_ids =
      state.payload['routes'].flat_map { |route| route['stops'] }
           .select { |stop| stop['type'] == 'visit' }
           .map { |stop| stop['visit_id'] }
    current_visit_ids = @planning.routes.flat_map(&:stops).grep(StopVisit).map(&:visit_id)

    assert_equal snapshot_visit_ids.sort, current_visit_ids.sort
  end

  test 'reapply_state does not persist technical route key as route ref when snapshot route has no ref' do
    route = @planning.routes.find(&:vehicle_usage?)
    route.update_columns(ref: nil)

    @planning.capture_state!(trigger: 'move')
    state = @planning.planning_states.first

    route.update_columns(ref: 'temporary-ref')

    assert @planning.reapply_state!(state)
    assert_nil @planning.reload.routes.find { |r| r.vehicle_usage_id == route.vehicle_usage_id }.ref
  end

  test 'reapply_state restores vehicle_usage_set_id from snapshot' do
    original_vus_id = @planning.vehicle_usage_set_id
    @planning.capture_state!(trigger: 'vehicle_usage_set')
    state = @planning.planning_states.first
    assert_equal original_vus_id, state.payload['vehicle_usage_set_id']

    other_vus = vehicle_usage_sets(:vehicle_usage_set_two)
    assert_not_equal original_vus_id, other_vus.id
    @planning.update_columns(vehicle_usage_set_id: other_vus.id)

    assert @planning.reapply_state!(state)
    assert_equal original_vus_id, @planning.reload.vehicle_usage_set_id
  end

  test 'reapply_state restores visits when snapshot includes out of route route' do
    out_of_route = @planning.routes.find { |route| !route.vehicle_usage? }
    visit = visits(:visit_one)
    out_of_route.set_visits([visit], false)

    @planning.capture_state!(trigger: 'move')
    state = @planning.planning_states.first
    assert state.payload['routes'].any? { |route| route['vehicle_usage_id'].nil? }

    @planning.routes.each { |route| route.set_visits([], false) }
    assert_empty @planning.routes.flat_map(&:stops).grep(StopVisit)

    assert @planning.reapply_state!(state)
    @planning.reload

    snapshot_visit_ids =
      state.payload['routes'].flat_map { |route| route['stops'] }
           .select { |stop| stop['type'] == 'visit' }
           .map { |stop| stop['visit_id'] }
    current_visit_ids = @planning.routes.flat_map(&:stops).grep(StopVisit).map(&:visit_id)

    assert_equal snapshot_visit_ids.sort, current_visit_ids.sort
  end

  test 'reapply_state moves visits missing from snapshot to out of route' do
    source_route = @planning.routes.find { |route| route.vehicle_usage? }
    out_of_route = @planning.routes.find { |route| !route.vehicle_usage? }

    @planning.capture_state!(trigger: 'move')
    state = @planning.planning_states.first

    added_destination = Destination.create!(
      name: 'added_after_snapshot',
      lat: 1.7,
      lng: 1.7,
      customer: @planning.customer
    )
    added_visit = Visit.create!(destination: added_destination, duration: 60, tags: [tags(:tag_one)])
    source_route.add(added_visit, 1, { active: true })
    @planning.save!

    assert @planning.routes.flat_map(&:stops).grep(StopVisit).any? { |stop| stop.visit_id == added_visit.id }
    refute state.visit_ids_from_payload.include?(added_visit.id)

    assert @planning.reapply_state!(state)
    @planning.reload

    restored_out_of_route = @planning.routes.find { |route| !route.vehicle_usage? }
    restored_stop = restored_out_of_route.stops.grep(StopVisit).find { |stop| stop.visit_id == added_visit.id }

    assert restored_stop
    assert_equal restored_out_of_route.id, restored_stop.route_id
    assert_not restored_stop.active?
  end

  test 'reapply_state does not capture a new state' do
    @planning.capture_state!(trigger: 'move')
    state = @planning.planning_states.first

    assert_no_difference('PlanningState.count') do
      @planning.reapply_state!(state)
    end
  end

  test 'optimizer job captures planning state after optimization' do
    route = routes(:route_one_one)

    OptimizerWrapper.stub_any_instance(:optimize, lambda { |*args|
      routes = args[1]
      returned_stops = routes.flat_map { |r| r.stops.select { |stop| stop.is_a?(StopVisit) } }
      first_route = routes.find { |r| r.vehicle_usage? }
      first_route_rests = first_route.stops.select { |stop| stop.is_a?(StopRest) }.compact
      (
        routes.select { |r| !r.vehicle_usage? }.map { |r| [r.id, []] } +
        routes.select { |r| r.vehicle_usage? }.map.with_index { |r, i|
          [r.id, ((i.zero? ? returned_stops.reverse : []) + first_route_rests).map { |s| { id: s.id, type: s.optim_type } }]
        }
      ).to_h
    }) do
      assert_difference -> { @planning.planning_states.where(trigger: 'optimize_route').count }, 1 do
        OptimizerJob.new(@planning.customer_id, @planning.id, route.id, **{ global: false }).perform
      end
    end

    state = @planning.planning_states.where(trigger: 'optimize_route').order(:id).last
    assert_equal 'optimize_route', state.trigger
    assert_equal 'group', state.category
  end

  test 'optimizer job captures planning state when executed as delayed job' do
    route = routes(:route_one_one)
    optimizer_job = OptimizerJob.new(@planning.customer_id, @planning.id, route.id, **{ global: false })
    delayed_job = delayed_jobs(:job_optimizer)

    OptimizerWrapper.stub_any_instance(:optimize, lambda { |*args|
      routes = args[1]
      returned_stops = routes.flat_map { |r| r.stops.select { |stop| stop.is_a?(StopVisit) } }
      first_route = routes.find { |r| r.vehicle_usage? }
      first_route_rests = first_route.stops.select { |stop| stop.is_a?(StopRest) }.compact
      (
        routes.select { |r| !r.vehicle_usage? }.map { |r| [r.id, []] } +
        routes.select { |r| r.vehicle_usage? }.map.with_index { |r, i|
          [r.id, ((i.zero? ? returned_stops.reverse : []) + first_route_rests).map { |s| { id: s.id, type: s.optim_type } }]
        }
      ).to_h
    }) do
      optimizer_job.before(delayed_job)
      assert_difference -> { @planning.planning_states.where(trigger: 'optimize_route').count }, 1 do
        optimizer_job.perform
      end
    end

    state = @planning.planning_states.where(trigger: 'optimize_route').order(:id).last
    assert_equal 'optimize_route', state.trigger
  end

  test 'capture_state_later builds snapshot now and inserts via job when delayed_job_use' do
    original = Planner::Application.config.delayed_job_use
    Planner::Application.config.delayed_job_use = true
    frozen_payload = {
      'vehicle_usage_set_id' => @planning.vehicle_usage_set_id,
      'routes' => [{ 'route_id' => -1 }]
    }

    Planning.stub_any_instance(:build_state_payload, lambda { |*_args| frozen_payload }) do
      assert_no_difference('PlanningState.count') do
        assert_difference('Delayed::Job.count', 1) do
          # after_commit waits for the outermost TX; use_transactional_tests never
          # commits it. Run as if outside a TX so enqueue happens in this assertion.
          ActiveRecord::Base.connection.stub(:transaction_open?, false) do
            @planning.capture_state_later!(trigger: 'move')
          end
        end
      end
    end

    job = Delayed::Job.order(:id).last.payload_object
    assert_instance_of PlanningStateCaptureJob, job
    assert_equal @planning.id, job.planning_id
    assert_equal 'move', job.trigger
    assert_kind_of String, job.payload
    assert_equal frozen_payload, PlanningStateCaptureJob.decompress_payload(job.payload)
    assert_operator Delayed::Job.order(:id).last.handler.bytesize, :<, 2_000

    # Planning changed after enqueue must not alter the frozen snapshot.
    @planning.update_column(:name, "#{@planning.name}-changed")

    assert_difference('PlanningState.count', 1) do
      job.perform
    end
    state = @planning.planning_states.order(:id).last
    assert_equal frozen_payload, state.payload
  ensure
    Planner::Application.config.delayed_job_use = original
  end

  test 'capture_state_later stays synchronous when delayed_job_use is off' do
    original = Planner::Application.config.delayed_job_use
    Planner::Application.config.delayed_job_use = false

    assert_no_difference('Delayed::Job.count') do
      assert_difference('PlanningState.count', 1) do
        @planning.capture_state_later!(trigger: 'move')
      end
    end
  ensure
    Planner::Application.config.delayed_job_use = original
  end

end
