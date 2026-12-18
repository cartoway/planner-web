require 'test_helper'

class CustomerTest < ActiveSupport::TestCase
  def around
    Routers::RouterWrapper.stub_any_instance(:compute_batch, lambda { |_url, _mode, _dimension, segments, _options| segments.collect { |_i| [1, 1, '_ibE_seK_seK_seK'] } } ) do
      yield
    end
  end

  setup do
    @customer = customers(:customer_one)
    # Leftover open operations from other tests break duplicate (UniqueViolation / transaction_without_selects).
    Operation.where(customer_id: @customer.id).delete_all
  end

  test 'should not save' do
    customer = Customer.new
    assert_not customer.save, 'Saved without required fields'
  end

  test 'defaults enable_strict_within_timewindows to true for new customers' do
    assert_equal true, Customer.new.enable_strict_within_timewindows
  end

  test 'default_destination_icon_size falls back to application config' do
    @customer.update_column(:destination_icon_size, nil)
    assert_equal Planner::Application.config.destination_icon_size_default, @customer.default_destination_icon_size
  end

  test 'default_destination_icon_size uses customer value when set' do
    @customer.update!(destination_icon_size: 'large')
    assert_equal 'large', @customer.default_destination_icon_size
  end

  test 'default_store_icon_size falls back to application config' do
    @customer.update_column(:store_icon_size, nil)
    assert_equal Planner::Application.config.store_icon_size_default, @customer.default_store_icon_size
  end

  test 'default_rest_icon falls back to application config' do
    @customer.update_column(:rest_icon, nil)
    assert_equal Planner::Application.config.rest_icon_default, @customer.default_rest_icon
  end

  test 'should reject invalid destination_icon_size' do
    @customer.destination_icon_size = 'huge'
    assert_not @customer.valid?
  end

  test 'should reject invalid destination_icon' do
    @customer.destination_icon = 'fa-not-an-icon'
    assert_not @customer.valid?
  end

  test 'operation_date_offset_default uses application config when customer offset is nil' do
    @customer.update_column(:operation_date_offset, nil)
    assert_equal Planner::Application.config.operation_date_offset_default, @customer.operation_date_offset_default
  end

  test 'operation_date_offset_default returns customer offset when set' do
    @customer.update!(operation_date_offset: 3)
    assert_equal 3, @customer.operation_date_offset_default
  end

  test 'should save' do
    reseller = resellers(:reseller_one)
    customer = reseller.customers.build(name: 'test', max_vehicles: 5, with_state: true,
      optimization_time: 10, optimization_minimal_time: 3, default_country: 'France',
      router: routers(:router_one), profile: profiles(:profile_one))
    assert_difference('Customer.count', 1) do
      assert_difference('Vehicle.count', 5) do
        assert_difference('Vehicle.count', 5) do
          assert_difference('VehicleUsageSet.count', 1) do
            assert_difference('DeliverableUnit.count', 0) do
              assert_difference('Store.count', 1) do
                reseller.save!
                assert_equal customer.test, false
              end
            end
          end
        end
      end
    end
  end

  test 'should validate optimization_minimal_time' do
    customer = customers(:customer_one)
    assert_raise(ActiveRecord::RecordInvalid) do
      customer.update!(optimization_minimal_time: 10, optimization_time: 2)
    end
  end

  test 'should validate router mode according to profil' do
    profile = profiles(:profile_one)
    profile.routers = Router.first(2)

    customer = Customer.new({name: 'Zorglub', max_vehicles: 2, profile: profile, router: Router.last})

    refute customer.valid?
    assert_not_empty customer.errors.messages
  end

  test 'should stop job optimizer' do
    assert_difference('Delayed::Backend::ActiveRecord::Job.count', -1) do
      @customer.job_optimizer.destroy
    end
  end

  test 'optimizer_running? ignores a failed job kept in last_async_jobs' do
    job = delayed_jobs(:job_optimizer)
    job.update!(failed_at: Time.now.utc)
    planning = plannings(:planning_one)
    @customer.update!(
      job_optimizer: job,
      last_async_jobs: {
        'optimizer' => { 'id' => job.id, 'type' => 'optimizer', 'status' => 'failed', 'planning_id' => planning.id }
      }
    )

    refute @customer.optimizer_running?
    assert_nil @customer.blocking_job
    assert @customer.last_failed_optimizer_job(planning.id)
    assert_nil @customer.last_failed_optimizer_job(plannings(:planning_two).id)
  end

  test 'last_failed_destination_import_job reads remembered failure' do
    @customer.update!(
      job_destination_import: nil,
      last_async_jobs: {
        'destination_import' => { 'id' => 7, 'type' => 'importer_destinations', 'status' => 'failed', 'error' => 'boom' }
      }
    )

    failed = @customer.last_failed_destination_import_job
    assert_equal 7, failed['id']
    assert_equal 'boom', failed['error']

    Customer.dismiss_last_async_job!(@customer.id, 7)
    assert_nil @customer.reload.last_failed_destination_import_job
  end

  test 'blocking_job returns destination import over optimizer' do
    import_job = Delayed::Job.enqueue(ImporterDestinationsJob.new(@customer.id, 'tomtom', nil, {}))
    @customer.update!(job_destination_import: import_job, job_optimizer: delayed_jobs(:job_optimizer))

    assert_equal import_job, @customer.blocking_job
    assert_equal import_job, @customer.blocking_job(planning_id: plannings(:planning_one).id)
  end

  test 'blocking_job scopes optimizer to planning' do
    planning = plannings(:planning_one)
    job = delayed_jobs(:job_optimizer)
    job.update!(handler: "planning_id: #{planning.id}")
    @customer.update!(job_destination_import: nil, job_optimizer: job)

    assert_equal job, @customer.blocking_job
    assert_equal job, @customer.blocking_job(planning_id: planning.id)
    assert_nil @customer.blocking_job(planning_id: plannings(:planning_two).id)
  end

  test 'dismissed last failed optimizer is not returned for the planning modal' do
    planning = plannings(:planning_one)
    @customer.update!(
      last_async_jobs: {
        'optimizer' => { 'id' => 42, 'type' => 'optimizer', 'status' => 'failed', 'planning_id' => planning.id }
      }
    )

    Customer.dismiss_last_async_job!(@customer.id, 42)

    assert @customer.reload.last_async_jobs['optimizer']['dismissed']
    assert_nil @customer.last_failed_optimizer_job(planning.id)
  end

  test 'should destination add' do
    customer = customers(:customer_one)
    assert_difference('Destination.count') do
      destination = customer.destinations.build(name: 'new', city: 'Parlà')
      destination.visits.build(tags: [tags(:tag_one)])
      customer.save!
    end
  end

  test 'should update_outdated' do
    customer = customers(:customer_one)
    customer.visit_duration = '00::10:00'
    customer.plannings.each { |p|
      p.routes.select { |r| r.vehicle_usage }.each { |r|
        assert_not r.outdated
      } }
    customer.save!
    customer.plannings.each { |p|
      p.routes.select { |r| r.vehicle_usage }.each { |r|
        assert r.outdated
      } }
  end

  test 'should update_outdated for router options' do
    customer = customers(:customer_one)
    customer.weight = 20
    customer.plannings.each { |p|
      p.routes.select { |r| r.vehicle_usage }.each { |r|
        assert_not r.outdated
      } }
    customer.save!
    customer.plannings.each { |p|
      p.routes.select { |r| r.vehicle_usage }.each { |r|
        assert r.outdated
      } }
  end

  test 'should update_outdated when enable_strict_within_timewindows changes' do
    customer = customers(:customer_one)
    customer.plannings.each { |p|
      p.routes.select { |r| r.vehicle_usage }.each { |r|
        assert_not r.outdated
      } }
    customer.enable_strict_within_timewindows = !customer.enable_strict_within_timewindows
    customer.save!
    customer.plannings.each { |p|
      p.routes.select { |r| r.vehicle_usage }.each { |r|
        assert r.outdated
      } }
  end

  test 'should update_outdated when map marker defaults change' do
    customer = customers(:customer_one)
    customer.plannings.each { |p|
      p.routes.select { |r| r.vehicle_usage }.each { |r|
        assert_not r.outdated
      } }
    customer.store_icon_size = 'small'
    customer.save!
    customer.plannings.each { |p|
      p.routes.select { |r| r.vehicle_usage }.each { |r|
        assert r.outdated
      } }
  end

  test 'should update max vehicles up' do
    assert !Planner::Application.config.manage_vehicles_only_admin
    customer = customers(:customer_one)
    assert_difference('Vehicle.count', 1) do
      assert_difference('VehicleUsage.count', customer.vehicle_usage_sets.length) do
        assert_difference('Route.count', customer.plannings.length) do
          customer.max_vehicles += 1
          customer.save!
        end
      end
    end
  end

  test 'should rotate color while updating max vehicles' do
    customer = customers(:customer_one)
    vehicle_size = customer.vehicles.size
    assert_difference 'Vehicle.count', 2 do
      customer.max_vehicles += 2
      customer.save!
    end
    assert_equal customer.vehicles[vehicle_size].color, COLORS_TABLE[vehicle_size]
    assert_equal customer.vehicles[vehicle_size + 1].color, COLORS_TABLE[vehicle_size + 1]
  end

  test 'should update max vehicles down' do
    assert !Planner::Application.config.manage_vehicles_only_admin
    customer = customers(:customer_one)
    assert_difference('Vehicle.count', -1) do
      assert_difference('VehicleUsage.count', -customer.vehicle_usage_sets.length) do
        assert_difference('Route.count', -customer.plannings.length) do
          customer.max_vehicles -= 1
          customer.save!
        end
      end
    end
  end

  test 'should create and destroy' do
    customer = @customer
    resellers(:reseller_one).save!
    assert customer.stores.size > 0
    assert customer.vehicles.size > 0
    assert customer.vehicle_usage_sets.size > 0
    assert customer.users.size > 0
    assert_difference('Customer.count', -1) do
      assert_difference('User.count', -customer.users.size) do
        customer.destroy
      end
    end
  end

  require Rails.root.join("test/lib/devices/tomtom_base")
  include TomtomBase

  test '[tomtom] change device credentials should update vehicles' do
    @customer = add_tomtom_credentials @customer
    @customer.vehicles.update_all devices: {tomtom_id: "tomtom_id"}
    @customer.update! devices: {tomtom: {account: @customer.devices[:tomtom][:account] + "_edit"} }
    assert @customer.vehicles.all? { |vehicle| !vehicle.devices[:tomtom_id] }
  end

  test '[tomtom] disable service should update vehicles' do
    @customer = add_tomtom_credentials @customer
    @customer.vehicles.update_all devices: {tomtom_id: "tomtom_id"}
    @customer.update! devices: {tomtom: {enable: false} }
    assert @customer.vehicles.all? { |vehicle| !vehicle.devices[:tomtom_id] }
  end

  require Rails.root.join("test/lib/devices/teksat_base")
  include TeksatBase

  test '[teksat] change device credentials should update vehicles' do
    @customer = add_teksat_credentials @customer
    @customer.vehicles.update_all devices: {teksat_id: "teksat_id"}
    @customer.update! devices: {teksat: {customer_id: Time.now.to_i} }
    assert @customer.vehicles.all? { |vehicle| !vehicle.devices[:teksat_id]  }
  end

  test '[teksat] disable service should update vehicles' do
    @customer = add_teksat_credentials @customer
    @customer.vehicles.update_all devices: {teksat_id: "teksat_id"}
    @customer.update! devices: {teksat: {enable: false} }
    assert @customer.vehicles.all? { |vehicle| !vehicle.devices[:teksat_id]  }
  end

  require Rails.root.join("test/lib/devices/orange_base")
  include OrangeBase

  test '[orange] change device credentials should update vehicles' do
    @customer = add_orange_credentials @customer
    @customer.vehicles.update_all devices: {orange_id: "orange_id"}
    @customer.update! devices: {orange: {username: @customer.devices[:orange][:username] + "_edit"} }
    assert @customer.vehicles.all? { |vehicle| !vehicle.devices[:orange_id]  }
  end

  test '[orange] disable service should update vehicles' do
    @customer = add_orange_credentials @customer
    @customer.vehicles.update_all devices: {orange_id: "orange_id"}
    @customer.update! devices: {orange: {enable: false} }
    assert @customer.vehicles.all? { |vehicle| !vehicle.devices[:orange_id]  }
  end

  test 'should get router dimension' do
    assert_equal 'time', @customer.router_dimension
  end

  test 'should set hash options' do
    customer = customers(:customer_two)
    customer.router_options = {
        time: true,
        distance: true,
        isochrone: true,
        isodistance: true,
        avoid_zones: true,
        track: true,
        motorway: true,
        toll: true,
        low_emission_zone: true,
        trailers: 2,
        weight: 10,
        weight_per_axle: 5,
        height: 5,
        width: 6,
        length: 30,
        hazardous_goods: 'gas',
        max_walk_distance: 200,
        approach: 'curb',
        snap: 50,
        strict_restriction: false
    }

    customer.save!

    assert_equal customer.time, true
    assert_equal customer.time?, true

    assert_equal customer.distance, true
    assert_equal customer.distance?, true

    assert_equal customer.isochrone, true
    assert_equal customer.isochrone?, true

    assert_equal customer.isodistance, true
    assert_equal customer.isodistance?, true

    assert_equal customer.avoid_zones, true
    assert_equal customer.avoid_zones?, true

    assert_equal customer.track, true
    assert_equal customer.track?, true

    assert_equal customer.motorway, true
    assert_equal customer.motorway?, true

    assert_equal customer.toll, true
    assert_equal customer.toll?, true

    assert_equal customer.low_emission_zone, true
    assert_equal customer.low_emission_zone?, true

    assert_equal customer.trailers, 2
    assert_equal customer.weight, 10
    assert_equal customer.weight_per_axle, 5
    assert_equal customer.height, 5
    assert_equal customer.width, 6
    assert_equal customer.length, 30
    assert_equal customer.hazardous_goods, 'gas'
    assert_equal customer.max_walk_distance, 200
    assert_equal customer.approach, 'curb'
    assert_equal customer.snap, 50
    assert_equal customer.strict_restriction, false
  end


  test 'customer with order array' do
    planning = plannings :planning_one
    order_array = order_arrays :order_array_one
    planning.update! order_array: order_array
    products = Product.find ActiveRecord::Base.connection.select_all("SELECT product_id FROM orders_products WHERE order_id IN (%s)" % [order_array.order_ids.join(",")]).rows
    assert products.any?
    assert planning.customer.destroy
  end

  test 'duplicate remaps route_data and stop loads deliverable unit keys' do
    unit = @customer.deliverable_units.first
    assert unit
    route = @customer.plannings.flat_map(&:routes).find { |r| r.route_data && r.stops.any? }
    assert route
    route.route_data.update!(pickups: { unit.id => 4 }, deliveries: { unit.id => 2 })
    stop = route.stops.first
    stop.update_columns(loads: { unit.id.to_s => 3 })

    duplicate = nil
    @customer = Customer.for_duplication.find(@customer.id)
    assert_difference('Customer.count', 1) do
      duplicate = @customer.duplicate
    end

    new_ids = duplicate.deliverable_units.map(&:id)
    remapped_route = duplicate.plannings.flat_map(&:routes).find(&:route_data)
    remapped = remapped_route.route_data
    assert remapped.pickups.present?, 'expected duplicated route_data with remapped quantities'
    new_unit_id = remapped.pickups.keys.first.to_i
    assert_includes new_ids, new_unit_id
    assert_equal({ new_unit_id => 4.0 }, remapped.pickups.transform_keys(&:to_i).transform_values(&:to_f))
    assert_equal({ new_unit_id => 2.0 }, remapped.deliveries.transform_keys(&:to_i).transform_values(&:to_f))

    remapped_stop = remapped_route.stops.find { |s| s.loads.present? }
    assert remapped_stop, 'expected duplicated stop with remapped loads'
    assert_equal({ new_unit_id => 3.0 }, remapped_stop.loads.transform_keys(&:to_i).transform_values(&:to_f))
  end

  test 'should duplicate' do
    duplicate = nil
    @customer = Customer.for_duplication.find(@customer.id)
    unit_ids = @customer.deliverable_units.map(&:id)

    assert_difference('Customer.count', 1) do
      assert_difference('User.count', @customer.users.size) do
        assert_difference('Planning.count', @customer.plannings.size) do
          assert_difference('Destination.count', @customer.destinations.size) do
            assert_difference('Vehicle.count', @customer.vehicles.size) do
              assert_difference('Zoning.count', @customer.zonings.size) do
                assert_difference('Tag.count', @customer.tags.size) do
                  assert_difference('DeliverableUnit.count', @customer.deliverable_units.size) do
                    # assert_difference('OrderArray.count', @customer.order_arrays.size) do
                    duplicate = @customer.duplicate
                    duplicate.save!

                    assert_equal @customer.vehicles.map { |v| v.capacities.delete_if { |k, v| unit_ids.exclude? k }.values }, duplicate.vehicles.map { |v| v.capacities.values }
                    assert_equal [], @customer.vehicles.map { |v| v.capacities.delete_if { |k, v| unit_ids.exclude? k }.keys } & duplicate.vehicles.map { |v| v.capacities.keys }

                    assert_equal @customer.destinations.flat_map { |dest| dest.visits.map { |v| v.deliveries.delete_if { |k, v| unit_ids.exclude? k }.values } }, duplicate.destinations.flat_map { |dest| dest.visits.map { |v| v.deliveries.values } }
                    assert_equal [], @customer.destinations.flat_map { |dest| dest.visits.flat_map { |v| v.deliveries.delete_if { |k, v| unit_ids.exclude? k }.keys } } & duplicate.destinations.flat_map { |dest| dest.visits.flat_map { |v| v.deliveries.keys } }

                    assert duplicate.test, Planner::Application.config.customer_test_default
                    # end
                  end
                end
              end
            end
          end
        end
      end
    end

    duplicate.reload

    assert_difference('Customer.count', -1) do
      assert_difference('User.count', -@customer.users.size) do
        assert_difference('Planning.count', -@customer.plannings.size) do
          assert_difference('Destination.count', -@customer.destinations.size) do
            assert_difference('Vehicle.count', -@customer.vehicles.size) do
              assert_difference('Zoning.count', -@customer.zonings.size) do
                assert_difference('Tag.count', -@customer.tags.size) do
                  assert_difference('DeliverableUnit.count', -@customer.deliverable_units.size) do
                    # assert_difference('OrderArray.count', -@customer.order_arrays.size) do
                    duplicate.destroy!
                    # end
                  end
                end
              end
            end
          end
        end
      end
    end
  end

  test 'duplicate keeps user role when role still exists' do
    return unless Role.column_names.include?('planning_toolbar')

    duplicate = nil
    role = nil
    customer = Customer.for_duplication.find(customers(:customer_one).id)
    reseller = customer.reseller
    role = Role.create!(
      reseller: reseller,
      name: "Duplication role #{SecureRandom.hex(4)}",
      ref: "dup_role_#{SecureRandom.hex(4)}",
      planning_toolbar: Preferences::Catalog.baseline_role_planning_toolbar_json,
      spaces: Preferences::Catalog.baseline_role_spaces_json
    )
    user = customer.users.first
    user.update_column(:role_id, role.id)

    duplicate = customer.duplicate
    duplicated_user = duplicate.users.find { |u| u.ref == user.ref }

    assert_equal role.id, duplicated_user.role_id
  ensure
    duplicate&.destroy
    role&.destroy
  end

  test 'duplicate falls back to reseller default role when user role is missing' do
    return unless Role.column_names.include?('planning_toolbar')

    duplicate = nil
    foreign_role = nil
    previous_default_role_id = nil
    customer = Customer.for_duplication.find(customers(:customer_one).id)
    reseller = customer.reseller
    default_role = Role.create_default_permissions_role_for!(reseller)
    previous_default_role_id = reseller.default_role_id
    reseller.update_column(:default_role_id, default_role.id)
    foreign_role = Role.create!(
      reseller: resellers(:reseller_two),
      name: "Foreign role #{SecureRandom.hex(4)}",
      ref: "dup_foreign_#{SecureRandom.hex(4)}",
      planning_toolbar: Preferences::Catalog.baseline_role_planning_toolbar_json,
      spaces: Preferences::Catalog.baseline_role_spaces_json
    )
    user = customer.users.first
    user.update_column(:role_id, foreign_role.id)

    duplicate = customer.duplicate
    duplicated_user = duplicate.users.find { |u| u.ref == user.ref }

    assert_equal default_role.id, duplicated_user.role_id
  ensure
    duplicate&.destroy
    reseller&.update_column(:default_role_id, previous_default_role_id)
    foreign_role&.destroy
  end

  test 'should duplicate without outdated routes' do
    duplicated_customer = nil
    @customer = Customer.for_duplication.find(@customer.id)

    assert_difference('Customer.count', 1) do
      duplicated_customer = @customer.duplicate
      routes = duplicated_customer.plannings.map(&:routes).flatten

      assert_equal(0, routes.count(&:outdated))
    end

    duplicated_customer.destroy!
  end

  test 'duplicate includes operations with remapped links' do
    operation = publish_operation!(planning: plannings(:planning_one))
    customer = Customer.for_duplication.find(@customer.id)
    route_count = operation.operation_routes.count
    stop_count = operation.operation_stops.count
    tracking_count = operation.operation_delivery_trackings.count

    duplicate = nil
    assert_difference('Operation.count', customer.operations.size) do
      assert_difference('OperationRoute.count', route_count) do
        assert_difference('OperationStop.count', stop_count) do
          duplicate = customer.duplicate
        end
      end
    end

    dup_op = duplicate.operations.find_by!(name: operation.name, date: operation.date)
    assert_equal duplicate.id, dup_op.customer_id
    assert_includes duplicate.planning_ids, dup_op.planning_id
    assert_not_equal operation.planning_id, dup_op.planning_id
    assert_equal route_count, dup_op.operation_routes.count
    assert_equal stop_count, dup_op.operation_stops.count
    assert_equal tracking_count, dup_op.operation_delivery_trackings.count
    assert_empty operation.operation_routes.map(&:route_id).compact & dup_op.operation_routes.map(&:route_id).compact
    assert_empty(
      operation.operation_delivery_trackings.map(&:token) &
        dup_op.operation_delivery_trackings.map(&:token)
    )
  ensure
    duplicate&.destroy!
    Operation.where(customer_id: @customer.id).delete_all
  end

  test 'duplicate copies historized operations with status events' do
    operation = publish_operation!(planning: plannings(:planning_one))
    stop = operation.operation_stops.find_by!(visit_id: visits(:visit_one).id)
    OperationStops::RecordStatus.call(
      operation_stop: stop,
      status: 'delivered',
      recorded_at: Time.zone.parse('2026-09-25 10:00'),
      source: 'mobile'
    )
    closed_at = Time.zone.parse('2026-09-25 18:00')
    operation.update!(status: 'historized', closed_at: closed_at)
    event_count = stop.operation_stop_status_events.count
    assert event_count.positive?

    customer = Customer.for_duplication.find(@customer.id)
    duplicate = customer.duplicate

    dup_op = duplicate.operations.find_by!(name: operation.name, date: operation.date)
    assert_equal 'historized', dup_op.status
    assert_equal closed_at, dup_op.closed_at
    assert_equal event_count, OperationStopStatusEvent.joins(operation_stop: :operation_route)
                                                      .where(operation_routes: { operation_id: dup_op.id }).count
    assert_equal 'delivered', dup_op.operation_stops.where.not(status: nil).pick(:status)
  ensure
    duplicate&.destroy!
    Operation.where(customer_id: @customer.id).delete_all
  end

  test 'duplicate skips operations when the association was not preloaded' do
    # Simulates a Marshal dump from a host whose for_duplication did not include operations.
    publish_operation!(planning: plannings(:planning_one))
    customer = Customer.for_duplication.find(@customer.id)
    customer.association(:operations).reset
    assert_not customer.association(:operations).loaded?

    duplicate = nil
    assert_no_difference('Operation.count') do
      duplicate = customer.duplicate
    end
    assert_empty duplicate.operations
  ensure
    duplicate&.destroy!
    Operation.where(customer_id: @customer.id).delete_all
  end

  test 'should cascade delete destination, visits, stops' do
    without_loading Stop do
      without_loading Visit do
        assert_difference('Stop.count', -6) do
          assert_difference('Visit.count', -4) do
            @customer.destinations.delete_all
          end
        end
      end
    end
  end

  test 'should clear all destinations and outdate routes' do
    routes_with_geojson = plannings(:planning_one).routes.select{ |r| r.route_geojson.points.any? }
    # TODO: activate code when without_loading can be called inside another without_loading with options
    # without_loading Stop, if: -> (stop) { o = !stop.is_a?(StopRest); } do
    without_loading Visit do
      assert_difference('Stop.count', -6) do
        assert_difference('Visit.count', -4) do
          @customer.delete_all_destinations
        end
      end
    end
    # end
    assert routes_with_geojson.each(&:reload).all? { |r| r.outdated }
  end

  test 'should clear all visits and outdate routes' do
    routes_with_geojson = plannings(:planning_one).routes.select{ |r| r.route_geojson.points.any? }

    without_loading Stop, if: -> (stop) { !stop.is_a?(StopRest) } do
      assert_difference('Stop.count', -6) do
        assert_difference('Visit.count', -4) do
          @customer.delete_all_visits
        end
      end
    end
    assert routes_with_geojson.each(&:reload).all? { |r| r.outdated }
  end

  test 'should delete selected visits and outdate routes' do
    visit = visits(:visit_one)
    routes_with_visit = Route.joins(:stops).where(stops: { visit_id: visit.id }).distinct.to_a
    assert routes_with_visit.any?
    expected_visits_count = @customer.visits.count - 1

    without_loading Stop, if: -> (stop) { stop.visit_id == visit.id } do
      assert_difference('Visit.count', -1) do
        @customer.delete_visits([visit.id])
      end
    end

    assert_not Visit.exists?(visit.id)
    assert routes_with_visit.each(&:reload).all?(&:outdated)
    assert_equal expected_visits_count, @customer.reload.visits_count
  end

  test 'should delete selected destinations, reindex remaining stops and outdate routes' do
    destination = destinations(:destination_one)
    visit_ids = destination.visits.pluck(:id)
    routes = Route.joins(:stops).where(stops: { visit_id: visit_ids }).distinct.to_a
    assert routes.any?
    routes.each { |route| route.update_columns(optimized_at: Time.current) if route.vehicle_usage_id }

    without_loading Visit do
      assert_difference('Destination.count', -1) do
        @customer.delete_destinations([destination.id])
      end
    end

    assert_not Destination.exists?(destination.id)
    routes.each do |route|
      route.reload
      assert route.outdated
      assert_nil route.optimized_at if route.vehicle_usage_id
      assert_equal route.stops.count, route.route_data.stops_size
      indexes = route.stops.order(:index).pluck(:index)
      assert_equal (1..indexes.size).to_a, indexes, "route #{route.id} stop indexes should be contiguous"
    end
  end

  test 'should use limitation' do
    @customer.delete_all_destinations
    @customer.delete_all_plannings
    @customer.zonings.delete_all
    sync_customer_counters!(@customer)
    @customer.reload
    @customer.vehicle_usage_sets[1..-1].each{ |c| @customer.vehicle_usage_sets.destroy(c) }

    @customer.max_plannings = 1
    @customer.max_destinations = 1
    @customer.max_zonings = 1
    @customer.max_vehicle_usage_sets = 2
    @customer.save!

    assert_difference('Destination.count', 1) do
      @customer.destinations.build(name: 'plop', city: 'Bordeaux', state: 'Midi-Pyrénées')
      @customer.save!
    end

    assert_difference('Destination.count', 0) do
      @customer.destinations.build(name: 'plop', city: 'Bordeaux', state: 'Midi-Pyrénées')
      begin
        @customer.save!
        fail
      rescue
        # Should not save
      end
    end

    @customer.reload
    assert_difference('Planning.count', 1) do
      @customer.plannings.build(name: 'plop', vehicle_usage_set: @customer.vehicle_usage_sets.first)
      @customer.save!
    end

    assert_difference('Planning.count', 0) do
      @customer.plannings.build(name: 'plop', vehicle_usage_set: @customer.vehicle_usage_sets.first)
      begin
        @customer.save!
        fail
      rescue
        # Should not save
      end
    end

    @customer.reload
    assert_difference('Zoning.count', 1) do
      @customer.zonings.build(name: 'plop')
      @customer.save!
    end

    assert_difference('Zoning.count', 0) do
      @customer.zonings.build(name: 'plop')
      begin
        @customer.save!
        fail
      rescue
        # Should not save
      end
    end

    @customer.reload
    assert_difference('VehicleUsageSet.count', 1) do
      @customer.vehicle_usage_sets.build(name: 'plop')
      @customer.save!
    end

    assert_difference('VehicleUsageSet.count', 0) do
      @customer.vehicle_usage_sets.build(name: 'plop')
      begin
        @customer.save!
        fail
      rescue
        # Should not save
      end
    end
  end

  test "should outdate all customer's routes" do
    @customer.update(optimization_force_start: true)
    assert_equal [[true, true, true], [true, true, true]], @customer.plannings.collect{ |p| p.routes.collect(&:outdated) }
  end

  test 'should not load routes when updating plans' do
    without_loading Route do
      @customer.plannings.each_with_index do |p, i|
        p.zoning_outdated = true if i == 0
      end
      @customer.save!
    end
  end

  test 'should allow and update advanced options with special characters' do
    options = {
      'import' => {
        'destinations' => {
          'spreadsheetColumnsDef' => {
            'ref' => "Test/string&is#testing'~\"{([|^@])} œéèêùà\\!@#S%^*+_-?/<>:';",
            'name' => '<>my _ name0123456789',
            'ref_visit' => 'ref visit  '
          }
        }
      }
    }
    assert @customer.update advanced_options: options
    assert_equal options, @customer.advanced_options
  end

  test 'should handle solver_priority in advanced_options' do
    customer = customers(:customer_one)

    # Test setting solver priority
    customer.solver_priority = ['pyvrp', 'vroom', 'ortools']
    customer.save!

    # Test reading solver priority
    customer.reload
    assert_equal ['pyvrp', 'vroom', 'ortools'], customer.solver_priority

    # Test empty solver priority
    customer.solver_priority = []
    customer.save!
    customer.reload
    assert_equal [], customer.solver_priority

    # Test nil solver priority
    customer.solver_priority = nil
    customer.save!
    customer.reload
    assert_nil customer.solver_priority
  end

  test "should delete route_geojsons when customer plannings are deleted with custom method" do
    route = routes(:route_one_one)
    assert_equal 1, RouteGeojson.where(route_id: route.id).count

    @customer.delete_all_plannings
    assert_equal 0, RouteGeojson.where(route_id: route.id).count
    assert_equal 0, @customer.plannings.count
  end

  test "should delete route_geojsons when planning routes are deleted with custom method" do
    planning2 = Planning.create!(
      customer: @customer,
      name: "Test Planning 2",
      vehicle_usage_set: @customer.vehicle_usage_sets.first
    )

    route2 = Route.create!(
      planning: planning2,
      vehicle_usage: @customer.vehicle_usage_sets.first.vehicle_usages.first
    )
    assert_equal 1, RouteGeojson.where(route_id: route2.id).count

    planning2.delete_all_routes
    assert_equal 0, RouteGeojson.where(route_id: route2.id).count
    assert_equal 0, planning2.routes.count
  end
end
