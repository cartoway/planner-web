require 'test_helper'

class VehicleTest < ActiveSupport::TestCase

  def around
    Routers::RouterWrapper.stub_any_instance(:compute_batch, lambda { |_url, _mode, _dimension, segments, _options| segments.collect{ |_i| [1, 1, '_ibE_seK_seK_seK'] } } ) do
      yield
    end
  end

  test 'should not save' do
    vehicle = customers(:customer_one).vehicles.build
    assert_not vehicle.save, 'Saved without required fields'
  end

  test 'should not save invalid speed_multiplier' do
    vehicle = customers(:customer_one).vehicles.build(name: 'plop', speed_multiplier: 2)
    assert_not vehicle.save
  end

  test 'should save' do
    vehicle = customers(:customer_one).vehicles.build(name: '1', max_distance: 200)
    vehicle.save!

    vehicle.vehicle_usages.each do |vehicle_usage|
      indices = vehicle_usage.vehicle_usage_set.vehicle_usages.pluck(:index)
      assert_equal indices.uniq.size, indices.size
    end
  end

  test 'should set hash router options' do
    vehicle = customers(:customer_one).vehicles.build(name: '2')
    vehicle.router_options = {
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

    vehicle.save!

    assert_equal vehicle.time, true
    assert_equal vehicle.time?, true

    assert_equal vehicle.distance, true
    assert_equal vehicle.distance?, true

    assert_equal vehicle.isochrone, true
    assert_equal vehicle.isochrone?, true

    assert_equal vehicle.isodistance, true
    assert_equal vehicle.isodistance?, true

    assert_equal vehicle.avoid_zones, true
    assert_equal vehicle.avoid_zones?, true

    assert_equal vehicle.track, true
    assert_equal vehicle.track?, true

    assert_equal vehicle.motorway, true
    assert_equal vehicle.motorway?, true

    assert_equal vehicle.toll, true
    assert_equal vehicle.toll?, true

    assert_equal vehicle.low_emission_zone, true
    assert_equal vehicle.low_emission_zone?, true

    assert_equal vehicle.trailers, 2
    assert_equal vehicle.weight, 10
    assert_equal vehicle.weight_per_axle, 5
    assert_equal vehicle.height, 5
    assert_equal vehicle.width, 6
    assert_equal vehicle.length, 30
    assert_equal vehicle.hazardous_goods, 'gas'
    assert_equal vehicle.max_walk_distance, 200
    assert_equal vehicle.approach, 'curb'
    assert_equal vehicle.snap, 50
    assert_equal vehicle.strict_restriction, false
  end

  test 'should use default router options' do
    customer = customers(:customer_two)
    customer.router_options = {
        motorway: true,
        trailers: 2,
        weight: 10,
        max_walk_distance: 200
    }

    vehicle = customer.vehicles.build(name: '3')
    vehicle.router_options = {
        motorway: false,
        weight_per_axle: 3,
        length: 30,
        hazardous_goods: 'gas'
    }
    vehicle.save!

    assert_equal false, vehicle.default_router_options['motorway']
    assert_equal 2, vehicle.default_router_options['trailers']
    assert_equal 10, vehicle.default_router_options['weight']
    assert_equal 3, vehicle.default_router_options['weight_per_axle']
    assert_equal 30, vehicle.default_router_options['length']
    assert_equal 'gas', vehicle.default_router_options['hazardous_goods']
    assert_equal 200, vehicle.default_router_options['max_walk_distance']
  end

  test 'default_router_options should reflect customer router option updates' do
    vehicle = vehicles(:vehicle_three)
    vehicle.update!(router_options: {})

    vehicle.customer.update!(router_options: vehicle.customer.router_options.merge('weight' => 99))
    vehicle.association(:customer).reload

    assert_equal 99, vehicle.default_router_options['weight']
  end

  test 'should return error if capacity is invalid' do
    vehicle = vehicles(:vehicle_one)

    vehicle.capacities = {customers(:customer_one).deliverable_units[0].id => '12,3'}
    assert vehicle.save

    vehicle.capacities = {customers(:customer_one).deliverable_units[0].id => 'not a float'}
    assert_not vehicle.save
    assert_equal vehicle.errors.first.message, I18n.t('activerecord.errors.models.vehicle.attributes.capacities.not_float')
  end

  test 'should update outdated for capacity' do
    vehicle = vehicles(:vehicle_one)
    assert_not vehicle.vehicle_usages[0].routes[-1].outdated
    vehicle.capacities = {customers(:customer_one).deliverable_units[0].id => '12,3'}
    vehicle.save!
    vehicle.reload
    assert vehicle.vehicle_usages[0].routes[-1].outdated
    assert_equal 12.3, Vehicle.where(name: :vehicle_one).first.capacities[customers(:customer_one).deliverable_units[0].id]
  end

  test 'should update outdated for max_distance' do
    vehicle = vehicles(:vehicle_one)
    assert_not vehicle.vehicle_usages[0].routes[-1].outdated
    vehicle.max_distance = 3000
    vehicle.save!
    vehicle.reload
    assert vehicle.vehicle_usages[0].routes[-1].outdated
  end

  test 'should update outdated for max ride distance' do
    vehicle = vehicles(:vehicle_one)
    assert_not vehicle.vehicle_usages[0].routes[-1].outdated
    vehicle.max_ride_distance = 3000
    vehicle.save!
    vehicle.reload
    assert vehicle.vehicle_usages[0].routes[-1].outdated
  end

  test 'should update outdated for max ride time' do
    vehicle = vehicles(:vehicle_one)
    assert_not vehicle.vehicle_usages[0].routes[-1].outdated
    vehicle.max_ride_duration = 3000
    vehicle.save!
    vehicle.reload
    assert vehicle.vehicle_usages[0].routes[-1].outdated
  end

  test 'should update outdated for empty capacity' do
    vehicle = vehicles(:vehicle_one)
    assert_not vehicle.vehicle_usages[0].routes[-1].outdated
    vehicle.capacities = {}
    vehicle.save!
    vehicle.reload
    assert vehicle.vehicle_usages[0].routes[-1].outdated
    assert_nil Vehicle.where(name: :vehicle_one).first.capacities[customers(:customer_one).deliverable_units[0].id]
  end

  test 'blank capacity string becomes nil and zero is kept' do
    vehicle = vehicles(:vehicle_one)
    du = customers(:customer_one).deliverable_units[0]
    vehicle.capacities = { du.id => '' }
    assert vehicle.save
    vehicle.reload
    assert_nil vehicle.capacities[du.id]

    vehicle.capacities = { du.id => 0 }
    assert vehicle.save
    vehicle.reload
    assert_equal 0.0, vehicle.capacities[du.id]
    assert_equal 0.0, vehicle.default_capacities[du.id]
  end

  test 'should not accept negative value for capacity' do
    vehicle = vehicles(:vehicle_one)
    assert_not vehicle.vehicle_usages[0].routes[-1].outdated
    vehicle.capacities = {customers(:customer_one).deliverable_units[0].id => '-12,3'}
    assert !vehicle.save
  end

  test 'should update geojson if color changed' do
    vehicle = vehicles(:vehicle_one)
    vehicle.color = '#123123' # Some visits are tagged with #FF0000
    vehicle.save!
    vehicle.reload
    o = routes(:route_one_one)
    features = JSON.parse('[' + ((o.geojson_tracks || []) + (o.geojson_points || [])).join(',') + ']')
    assert_equal ['#123123', '#FF0000'], features.map{ |f| f['properties']['color'] }.uniq.compact
  end

  test 'should validate email' do
    vehicle = vehicles(:vehicle_one)
    assert vehicle.valid?
    assert vehicle.update! contact_email: ''
    assert vehicle.contact_email.nil?
    assert vehicle.valid?
    assert vehicle.update!(contact_email: 'a@b.com, c@d.fr')
    assert vehicle.update!(contact_email: 'a+d@b.com; c@d.fr')
    assert_not vehicle.update(contact_email: 'not-an-email')
    assert vehicle.errors[:contact_email].present?
    assert_not vehicle.update(contact_email: "a@b.com\nBcc:evil@x.co")
    assert vehicle.errors[:contact_email].present?
  end

  test 'should have tags' do
    vehicle_usage = vehicle_usages(:vehicle_usage_one_one)
    assert vehicle_usage.update(tags: [tags(:tag_one), tags(:tag_two)])
    assert_equal vehicle_usage.reload.tags.size, 2
  end

  test 'should not have tags from other customer' do
    vehicle_usage = vehicle_usages(:vehicle_usage_one_one)
    assert_not vehicle_usage.update(tags: [tags(:tag_three)])
    assert_equal vehicle_usage.reload.tags.size, 0
  end

  test 'should not have twice tags with same label' do
    vehicle_usage = vehicle_usages(:vehicle_usage_one_one)
    new_tag = Tag.new({label: tags(:tag_one).label, customer_id: customers(:customer_one).id})

    assert_raises 'ActiveRecord::RecordInvalid' do
      vehicle_usage.update(tags: [tags(:tag_one), new_tag])
    end
  end

  test 'should type custom_attributes' do
    vehicle = vehicles(:vehicle_one)
    assert vehicle.valid?
    assert_equal({ "custom_attribute_three" => "there", "custom_attribute_one" => 2, "vehicle_info_hidden" => "hidden vehicle info", "custom_attribute_two" => true },
                 vehicle.custom_attributes_typed_hash)
  end

  test 'test rotate color on create' do
    customer = customers(:customer_one)
    vehicle_size = customer.vehicles.size
    assert_difference 'Vehicle.count', 2 do
      customer.vehicles.create(name: 'Vh1')
      customer.vehicles.create(name: 'Vh2')
    end
    assert_equal customer.vehicles[vehicle_size].color, COLORS_TABLE[vehicle_size]
    assert_equal customer.vehicles[vehicle_size + 1].color, COLORS_TABLE[vehicle_size + 1]
  end

  test 'should validate capacities format' do
    vehicle = vehicles(:vehicle_one)

    vehicle.capacities = { "1" => "3" }
    assert vehicle.valid?

    vehicle.capacities = { 1 => 3.0 }
    assert vehicle.valid?

    vehicle.capacities = { "abc" => 3.0 }
    refute vehicle.valid?
    assert_includes vehicle.errors[:capacities], I18n.t('activerecord.errors.models.vehicle.attributes.capacities.not_integer', key: "abc")
  end

  test 'should generate unique driver_token for each vehicle' do
    customer = customers(:customer_one)

    vehicle_one = customer.vehicles.create!(name: 'Token uniqueness 1')
    vehicle_two = customer.vehicles.create!(name: 'Token uniqueness 2')

    assert vehicle_one.driver_token.present?
    assert vehicle_two.driver_token.present?
    refute_equal vehicle_one.driver_token, vehicle_two.driver_token
  end

  test 'reading devices with string keys does not dirty the vehicle' do
    vehicle = vehicles(:vehicle_one)
    vehicle.update_column(:devices, { 'tomtom_id' => 'abc' })
    vehicle.reload

    assert_equal 'abc', vehicle.devices[:tomtom_id]
    assert_not vehicle.changed?, 'devices read must not mark the record dirty'
  end
end
