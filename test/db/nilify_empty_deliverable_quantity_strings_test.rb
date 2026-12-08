# frozen_string_literal: true

require 'test_helper'
require Rails.root.join('db/migrate/20261208140000_nilify_empty_deliverable_quantity_strings.rb')

class NilifyEmptyDeliverableQuantityStringsTest < ActiveSupport::TestCase
  test 'migration strips empty string quantities and keeps zero' do
    visit = visits(:visit_one)
    vehicle = vehicles(:vehicle_one)
    empty_id = deliverable_units(:deliverable_unit_one_one).id.to_s
    zero_id = deliverable_units(:deliverable_unit_one_two).id.to_s

    # Bypass QuantityAttr so "" can exist in DB as before the app fix.
    Visit.connection.execute(<<~SQL.squish)
      UPDATE visits
      SET pickups = '{"#{empty_id}":"","#{zero_id}":0}'::jsonb,
          deliveries = '{"#{empty_id}":""}'::jsonb
      WHERE id = #{visit.id}
    SQL
    Vehicle.connection.execute(<<~SQL.squish)
      UPDATE vehicles
      SET capacities = '{"#{empty_id}":"","#{zero_id}":0}'::jsonb
      WHERE id = #{vehicle.id}
    SQL

    NilifyEmptyDeliverableQuantityStrings.new.up

    pickups = json_column(Visit, visit.id, 'pickups')
    deliveries = json_column(Visit, visit.id, 'deliveries')
    capacities = json_column(Vehicle, vehicle.id, 'capacities')

    refute pickups.key?(empty_id), pickups.inspect
    assert_equal 0, pickups[zero_id]
    refute deliveries.key?(empty_id)
    refute capacities.key?(empty_id)
    assert_equal 0, capacities[zero_id]
  end

  private

  def json_column(model, id, column)
    raw = model.connection.select_value("SELECT #{column} FROM #{model.table_name} WHERE id = #{id}")
    raw.is_a?(String) ? JSON.parse(raw) : raw
  end
end
