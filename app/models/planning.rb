# Copyright © Mapotempo, 2013-2017
#
# This file is part of Mapotempo.
#
# Mapotempo is free software. You can redistribute it and/or
# modify since you respect the terms of the GNU Affero General
# Public License as published by the Free Software Foundation,
# either version 3 of the License, or (at your option) any later version.
#
# Mapotempo is distributed in the hope that it will be useful, but WITHOUT
# ANY WARRANTY; without even the implied warranty of MERCHANTABILITY
# or FITNESS FOR A PARTICULAR PURPOSE.  See the Licenses for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with Mapotempo. If not, see:
# <http://www.gnu.org/licenses/agpl.html>
#
class Planning < ApplicationRecord
  RELATION_KEYS = { pickup_delivery: :shipment, ordered: :order, sequence: :sequence, same_vehicle: :same_vehicle }

  default_scope { includes(:tags).order(:id) }

  belongs_to :customer, counter_cache: true
  has_and_belongs_to_many :zonings, autosave: true, after_add: :update_zonings_track, after_remove: :update_zonings_track
  before_destroy :delete_all_routes
  has_many :routes, -> { ordered_for_planning }, inverse_of: :planning, autosave: true
  has_many :operations

  def current_operation
    operations.open_status.order(published_at: :desc).first
  end

  def open_operations
    operations.open_status.order(date: :desc, published_at: :desc)
  end

  # Open operations first, then historized; newest date first within each group.
  def operations_for_sidebar
    operations.order(
      Arel.sql("CASE WHEN status IN ('#{Operation::OPEN_STATUSES.join("','")}') THEN 0 ELSE 1 END"),
      date: :desc,
      published_at: :desc
    )
  end

  def open_operations_by_route_id
    OperationRoute.joins(:operation)
                  .merge(operations.open_status)
                  .includes(:operation)
                  .each_with_object({}) do |operation_route, hash|
      next if operation_route.route_id.blank?

      list = (hash[operation_route.route_id] ||= [])
      list << operation_route.operation unless list.include?(operation_route.operation)
    end
  end

  # { "YYYY-MM-DD" => { route_id => operation_name } } for open operations of this planning.
  def open_taken_routes_by_date
    OperationRoute.joins(:operation)
                  .merge(operations.open_status)
                  .where.not(route_id: nil)
                  .pluck('operations.date', :route_id, 'operations.name')
                  .each_with_object({}) do |(date, route_id, name), hash|
      key = date.iso8601
      day = (hash[key] ||= {})
      day[route_id] ||= name
    end
  end

  def taken_route_ids(date:, except_operation_id: nil)
    return [] if date.blank?

    scope = OperationRoute.joins(:operation)
                          .merge(operations.unscope(:order).open_status.where(date: date))
                          .where.not(route_id: nil)
    scope = scope.where.not(operations: { id: except_operation_id }) if except_operation_id
    scope.distinct.pluck(:route_id)
  end

  # Open operation covering this route on Date.current, if any.
  def open_operation_for_route_today(route_id)
    return if route_id.blank?

    OperationRoute.joins(:operation)
                  .merge(operations.open_status.where(date: Date.current))
                  .where(route_id: route_id)
                  .includes(:operation)
                  .first
                  &.operation
  end

  has_many :tag_plannings, dependent: :destroy
  has_many :tags, through: :tag_plannings, autosave: true, after_add: :update_tags_track, after_remove: :update_tags_track

  belongs_to :order_array, optional: true
  belongs_to :vehicle_usage_set, inverse_of: :plannings, validate: true

  nilify_blanks
  auto_strip_attributes :name

  enum tag_operation: [:_and, :_or]

  validates :customer, presence: true
  validates :name, presence: true
  validates :ref, uniqueness: { scope: :customer_id, case_sensitive: false }, allow_nil: true, allow_blank: true
  validates :vehicle_usage_set, presence: true
  validates :begin_date, presence: true, if: :end_date
  validates :end_date, presence: true, if: :begin_date
  validate :begin_after_end_date

  include Consistency
  validate_consistency [:vehicle_usage_set, :order_array, :zonings, :tags], skip_contexts: [:import]

  before_create :update_zonings, :check_max_planning
  before_destroy :unlink_job_optimizer
  before_save :update_vehicle_usage_set

  after_save :invalidate_planning_cache
  after_destroy :invalidate_planning_cache

  thread_mattr_accessor :optimizer_context

  include RefSanitizer
  include PlanningStateCapture

  ROUTE_VEHICLE_USAGE_PRELOAD = [
    :store_start, :store_stop, :store_rest, :store_reloads, :tags,
    { vehicle_usage_set: [:store_start, :store_stop, :store_rest, :store_reloads] },
    { vehicle: [:router, :tags, { customer: :router }] }
  ].freeze

  ROUTE_STOPS_PRELOAD = [
    :route_data, :store,
    {
      visit: [
        :relation_currents, :relation_successors, :tags,
        { destination: [:tags, { customer: :deliverable_units }] }
      ],
      store_reload: [:store]
    }
  ].freeze

  ROUTE_DATA_PRELOAD = [:route_data, :start_route_data, :stop_route_data].freeze

  ROUTE_WITHOUT_STOPS_PRELOAD = (
    ROUTE_DATA_PRELOAD + [{ vehicle_usage: ROUTE_VEHICLE_USAGE_PRELOAD }]
  ).freeze

  ROUTE_DETAILS_ROUTE_PRELOAD = (
    ROUTE_DATA_PRELOAD + [
      { stops: ROUTE_STOPS_PRELOAD },
      { vehicle_usage: ROUTE_VEHICLE_USAGE_PRELOAD }
    ]
  ).freeze

  VEHICLE_USAGE_SET_ASSOCIATIONS = {
    vehicle_usages: [
      :tags, :store_start, :store_stop, :store_rest, :store_reloads,
      { vehicle: [:router, :tags, { customer: :router }] }
    ]
  }.freeze

  VEHICLE_USAGE_SET_PRELOAD = [
    :store_start, :store_stop, :store_rest, :store_reloads,
    VEHICLE_USAGE_SET_ASSOCIATIONS
  ].freeze

  scope :preload_routes_without_stops, -> {
    preload(
      { customer: :custom_attributes },
      routes: ROUTE_WITHOUT_STOPS_PRELOAD,
      vehicle_usage_set: VEHICLE_USAGE_SET_PRELOAD
    )
  }

  # Light load for planning_summary + picking target routes (full vehicle_usage on targets only).
  scope :preload_routes_for_summary, -> {
    preload(
      { customer: :custom_attributes },
      { routes: ROUTE_DATA_PRELOAD + [{ vehicle_usage: :vehicle }] }
    )
  }

  scope :preload_route_details, -> {
    preload(
      routes: ROUTE_DETAILS_ROUTE_PRELOAD,
      vehicle_usage_set: VEHICLE_USAGE_SET_PRELOAD
    )
  }

  def duplicate
    planning_id = self.custom_duplicate
    Customer.reset_counters(customer_id, :plannings)
    Planning.find(planning_id)
  end

  def self.duplicate_timestamp_suffix
    " (#{I18n.l(Time.zone.now, format: :long)})"
  end

  def custom_duplicate
    Planning.transaction do
      attributes = self.import_attributes.except('id')
      suffix = self.class.duplicate_timestamp_suffix
      attributes['name'] += suffix
      attributes['ref'] += suffix if attributes['ref']
      result = Planning.import([attributes], validate: false)
      new_planning_id = result.ids.first

      route_data_map = self.routes.flat_map{ |route|
      route.stops.map{ |stop| stop.route_data }.compact +
        [route.route_data, route.start_route_data, route.stop_route_data]
     }
      new_route_data_attributes = self.routes.flat_map{ |route|
      route.stops.map{ |stop| stop.route_data }.compact +
        [route.route_data, route.start_route_data, route.stop_route_data]
     }.map{ |route_data| route_data.import_attributes.except('id') }
      result = RouteData.import(new_route_data_attributes, validate: false)
      route_data_ids_map = Hash[route_data_map.map(&:id).zip(result.ids)]

      new_route_attributes = self.routes.map{ |route| route.import_attributes.except('id') }
      new_route_attributes.each { |route|
        route['planning_id'] = new_planning_id
        route['route_data_id'] = route_data_ids_map[route['route_data_id']]
        route['start_route_data_id'] = route_data_ids_map[route['start_route_data_id']]
        route['stop_route_data_id'] = route_data_ids_map[route['stop_route_data_id']]
      }
      route_ids = Route.import_in_batches(new_route_attributes, validate: false)
      route_ids_map = Hash[self.routes.map(&:id).zip(route_ids)]

      old_stops = self.routes.flat_map{ |route| route.stops }
      new_stop_attributes = old_stops.map{ |stop| stop.import_attributes.except('id') }
      new_stop_attributes.each { |stop|
        stop['route_data_id'] = route_data_ids_map[stop['route_data_id']]
        stop['route_id'] = route_ids_map[stop['route_id']]
      }
      stop_ids = Stop.import_in_batches(new_stop_attributes, validate: false)
      stop_ids_map = Hash[old_stops.map(&:id).zip(stop_ids)]

      new_route_geojson_attributes = self.routes.map{ |route|
        attrs = route.route_geojson.import_attributes.except('id')
        new_route_id = route_ids_map[route.id]
        attrs['route_id'] = new_route_id

        if attrs['tracks'].is_a?(Array)
          attrs['tracks'] = attrs['tracks'].map{ |track|
            track_hash = JSON.parse(track)
            track_hash['properties'] ||= {}
            track_hash['properties']['route_id'] = new_route_id
            track_hash.to_json
          }
        end

        if attrs['points'].is_a?(Array)
          attrs['points'] = attrs['points'].map{ |point|
            point_hash = JSON.parse(point)
            point_hash['properties'] ||= {}
            point_hash['properties']['route_id'] = new_route_id
            point_hash['properties']['stop_id'] = stop_ids_map[point_hash['properties']['stop_id']]
            point_hash.to_json
          }
        end

        attrs
      }
      RouteGeojson.import_in_batches(new_route_geojson_attributes, validate: false)

      new_tag_planning_attributes = self.tags.map{ |tag| { tag_id: tag.id, planning_id: new_planning_id } }
      TagPlanning.import(new_tag_planning_attributes, validate: false)

      new_plannings_zoning_attributes = self.zonings.map{ |zoning|
       { zoning_id: zoning.id, planning_id: new_planning_id }
      }
      PlanningsZoning.import(new_plannings_zoning_attributes, validate: false)
      new_planning_id
    end
  end

  def invalidate_planning_cache
    Rails.application.config.planner_cache.delete("#{self.cache_key_with_version}/active_stops_sum")
    true
  end

  def cached_active_stops_sum
    Rails.application.config.planner_cache.fetch("#{cache_key_with_version}/active_stops_sum") do
      routes.to_a.sum(0) { |route| route.vehicle_usage_id ? route.size_active : 0 }
    end
  end

  def changed?
    routes_changed? || super
  end

  def in_optimization_context?
    self.class.optimizer_context
  end

  # One-for-all write lock while a blocking job runs for this customer/planning.
  # OptimizerJob / ImporterDestinationsJob set optimizer_context so they can still persist.
  def reject_writes_during_optimization!
    return if in_optimization_context?
    raise Exceptions::JobInProgressError if customer.blocking_job(planning_id: id)
  end

  def set_routes(routes_visits, recompute = true, ignore_errors = false)
    default_empty_routes(ignore_errors)
    routes_visits = routes_visits.select{ |ref, _d| ref } # Remove out_of_route
    if routes_visits.size <= routes.size - 1
      visits = routes_visits.values.flat_map{ |s| s[:visits] }.collect{ |visit_active| visit_active[0] }
      # Set all excluded visits out of route
      routes.find{ |r| !r.vehicle_usage? }.set_visits((customer.visits - visits).select{ |visit|
        tags_compatible?(visit.tags.to_a | visit.destination.tags.to_a)
      })

      index_routes = (1...routes.size).to_a
      routes_visits.each{ |route_ref, r|
        index = route_index_for_import(route_ref, r)
        index_routes.delete(index) if index
      }
      # Collect ref updates for batch processing
      ref_updates = []
      routes_visits.each{ |ref, r|
        i = route_index_for_import(ref, r) || index_routes.shift
        routes[i].ref = ref&.to_s
        ref_updates << { id: routes[i].id, ref: ref&.to_s }
        routes[i].add_objects(r[:visits], recompute, ignore_errors)
      }
      ref_updates << { id: routes.find{ |r| !r.vehicle_usage? }.id, ref: nil }

      if ref_updates.any?
        fragments = ref_updates.map { 'WHEN ? THEN ?' }.join(' ')
        binds = ref_updates.flat_map { |u| [u[:id], u[:ref]] }
        Route.where(id: ref_updates.map { |u| u[:id] })
             .update_all(["ref = CASE id #{fragments} END, outdated = true", *binds])
      end
      routes.each(&:sync_route_data_stop_counters!)
      true
    else
      false
    end
  end

  def update_routes(routes_visits, recompute = true)
    if routes_visits.size <= routes.size - 1
      visit_ids_from_routes = routes.flat_map{ |route| route.stops.only_stop_visits.pluck(:visit_id) }.compact.uniq
      reloaded_visits = visit_ids_from_routes.any? ? Visit.includes_destinations_and_stores.where(id: visit_ids_from_routes).index_by(&:id) : {}
      stop_visit_ids = reloaded_visits.values.each_with_object({}) { |visit, hash| hash[visit.id] = true }

      import_visits = routes_visits.flat_map{ |_ref, r| r[:visits] }

      modified_routes = []
      import_visit_objects = import_visits.select{ |v| v[0].is_a?(Visit) }.map{ |v| v[0] }
      if import_visit_objects.any?
        existing_visit_ids = routes.select{ |route|
          routes_visits.any?{ |route_ref, routes_visit| route_matches_import?(route, route_ref, routes_visit) }
        }.flat_map{ |route| route.stops.only_stop_visits.pluck(:visit_id) }.compact.uniq
        existing_visits = existing_visit_ids.map{ |id| reloaded_visits[id] }.compact
        compatible_existing_visits = (existing_visits - import_visit_objects).select{ |visit|
          tags_compatible?(visit.tags.to_a | visit.destination.tags.to_a)
        }

        out_of_route = routes.find{ |route| !route.vehicle_usage? }
        compatible_existing_visits.each do |visit|
          move_visit(out_of_route, visit, nil)
        end
        modified_routes << out_of_route if compatible_existing_visits.any?
      end

      index_routes = (1...routes.size).to_a
      routes_visits.each{ |route_ref, r|
        index = route_index_for_import(route_ref, r)
        index_routes.delete(index) if index
      }

      ref_updates = []
      routes_visits.each{ |ref, r|
        next if r[:visits].empty?

        i =
          if ref
            route_index_for_import(ref, r) || index_routes.shift
          else
            routes.index{ |route| !route.vehicle_usage? }
          end
        if ref.present?
          new_ref = ref.to_s
          if routes[i].ref != new_ref
            routes[i].ref = new_ref
            ref_updates << { id: routes[i].id, ref: new_ref } if routes[i].id
          end
        end
        routes[i].remove_store_reloads
        routes[i].remove_rests if r[:visits].any? { |(obj, _stop_attributes)| obj == :rest }
        r[:visits].each.with_index{ |(obj, stop_attributes), index|
          stop_index = (stop_attributes[:index] || stop_attributes['index'] || (index + 1)).to_i
          case obj
          when Visit
            if obj.id && stop_visit_ids[obj.id]
              move_visit(routes[i], obj, stop_index)
            elsif tags_compatible?(obj.tags.to_a | obj.destination.tags.to_a)
              routes[i].add(obj, stop_index, stop_attributes)
            end
          when StoreReload
            routes[i].add_store_reload(obj, stop_index, stop_attributes)
          when :rest
            routes[i].add_rest(stop_index, stop_attributes)
          end
        }
        modified_routes << routes[i]
      }
      new_stops = routes.flat_map(&:stops).select(&:new_record?)
      Stop.import(new_stops, validate: false) if new_stops.any?

      modified_route_ids = modified_routes.map(&:id).compact.uniq
      modified_routes.uniq.each do |route|
        route.persist_stop_indices!(route.stops.select(&:persisted?))
        route.outdated = true
      end
      routes.each(&:sync_route_data_stop_counters!)
      if ref_updates.any?
        fragments = ref_updates.map { 'WHEN ? THEN ?' }.join(' ')
        binds = ref_updates.flat_map { |u| [u[:id], u[:ref]] }
        Route.where(id: ref_updates.map { |u| u[:id] })
             .update_all(["ref = CASE id #{fragments} END, outdated = true", *binds])
      end
      if modified_route_ids.any?
        Route.where(id: modified_route_ids).update_all(outdated: true)
        modified_routes.uniq.each(&:reload)
      end

      true
    else
      false
    end
  end

  def vehicle_usage_add(vehicle_usage, ignore_errors = false, ref: nil)
    route = routes.build(vehicle_usage: vehicle_usage, outdated: false, ref: ref)
    persist_built_route!(route) if persisted? && vehicle_usage.persisted?
    vehicle_usage.routes << route unless vehicle_usage.id
    route.init_stops(true, ignore_errors)
  end

  def persist_built_route!(route)
    route.ensure_route_data
    [route.route_data, route.start_route_data, route.stop_route_data].each do |route_data|
      next unless route_data&.new_record?

      route_data.save!
    end
    route.save! if route.new_record?
    route.ensure_route_geojson
  end

  def vehicle_usage_remove(vehicle_usage)
    route = routes.find{ |route| route.vehicle_usage == vehicle_usage }
    # route no longer exists if vehicle is disabled
    if route
      out_of_route = routes.find{ |r| !r.vehicle_usage? }
      route.stops.select{ |stop| stop.is_a?(StopVisit) }.map{ |stop|
        out_of_route.stops.build(type: StopVisit.name, visit: stop.visit, index: out_of_route.stops.length + 1)
      }
      routes.destroy(route)
    end
  end

  # Load routes for mutation. When the association is unloaded, keeps ONLY those routes
  # (touched-only / autosave-safe via target= — never planning.routes=).
  def replace_routes_with_loaded(route_ids, routes = nil)
    return if route_ids.empty? && routes.nil?

    clear_all_skills_cache!

    loaded_routes = if routes
      routes.to_a
    else
      # Query by planning_id — avoid self.routes.where which can load the full association.
      Route.where(planning_id: id, id: route_ids)
           .includes_destinations_and_stores
           .includes_vehicle_usages
           .ordered_for_planning
           .to_a
    end

    return if loaded_routes.empty?

    # Unloaded: keep only touched routes (same as web move). Loaded: swap in place.
    unless association(:routes).loaded?
      association(:routes).target = loaded_routes
      return
    end

    loaded_routes_hash = loaded_routes.index_by(&:id)
    self.routes.each do |existing_route|
      if loaded_routes_hash.key?(existing_route.id)
        # Replace the planning route with the freshly loaded one
        index = association(:routes).target.index(existing_route)
        association(:routes).target[index] = loaded_routes_hash[existing_route.id] if index
      end
    end
  end

  # Swap in routes preloaded without stops (lighter association for controller responses).
  def refresh_routes_without_stops!
    Planning.where(id: id).preload_routes_without_stops.first!.tap do |loaded|
      self.routes = loaded.routes
      association(:vehicle_usage_set).reset
      self.vehicle_usage_set = loaded.vehicle_usage_set
    end
    self
  end

  def visits_include?(visit)
    if self.id
      # Don't load all visits if it is not necessary
      !(visit.stop_visits.map(&:route_id) & routes.map(&:id)).empty?
    else
      visits.include?(visit)
    end
  end

  def visit_add(visit)
    update_routes_changed
    routes.find{ |r| !r.vehicle_usage? }.add(visit)
  end

  def visit_filling
    route_ids = routes.loaded? ? routes.map(&:id) : routes.pluck(:id)
    on_route_visit_ids =
      Stop.only_stop_visits
          .unscope(:order)
          .where(route_id: route_ids)
          .where.not(visit_id: nil)
          .distinct
          .pluck(:visit_id)

    candidates =
      Visit.unscope(:order)
           .joins(:destination)
           .where(destinations: { customer_id: customer.id })
    candidates = candidates.where.not(id: on_route_visit_ids) if on_route_visit_ids.any?
    candidates = apply_visit_filling_tag_scope(candidates)

    candidates.find_each do |visit|
      visit_add(visit)
    end
    save!
  end

  def visit_remove(visit)
    update_routes_changed
    routes.each{ |route|
      (visit.stop_visits.loaded? ? visit.stop_visits.map(&:route_id).include?(route.id) : true) && route.remove_visit(visit)
    }
  end

  # Consolidated tag sync for import: apply add/remove logic for affected visits
  # route_ids_collector: array to append modified route_ids (reuses importer's @route_ids_to_outdate)
  def sync_tags_for_visits(visit_ids, route_ids_collector: nil)
    return if visit_ids.blank?

    plan_tags = tags.to_a
    routes_with_stops = routes.includes(:stops)
    modified = false

    Visit.where(id: visit_ids).includes(:tags, :stop_visits, destination: :tags).find_each do |visit|
      combined_tags = (visit.tags.to_a | visit.destination.tags.to_a)
      in_planning = visits_include?(visit)

      if in_planning
        should_remove = if tag_operation == '_or'
          (plan_tags & combined_tags).empty?
        else
          (plan_tags & combined_tags) != plan_tags
        end
        if should_remove
          route_ids_collector&.concat(visit.stop_visits.map(&:route_id) & routes_with_stops.map(&:id))
          visit_remove(visit)
          modified = true
        end
      elsif tags_compatible?(combined_tags)
        route = routes_with_stops.find{ |r| !r.vehicle_usage? }
        if route
          route_ids_collector&.<<(route.id)
          visit_add(visit)
          modified = true
        end
      end
    end

    save! if modified
  end

  def default_empty_routes(ignore_errors = false)
    delete_all_routes
    # default_routes may have already loaded routes (e.g. routes.length). Reset so
    # Route.new(planning: self) does not push into the collection; otherwise
    # autosave on the later self.routes= fires after_create :complete_geojson
    # and conflicts with the batch RouteGeojson.import below.
    association(:routes).reset
    new_routes = [
      Route.new(planning: self, outdated: false, vehicle_usage_id: nil)
    ]
    new_routes +=
      # load only necessary fields to avoid loading all vehicle_usages and dependancies
      vehicle_usage_set.vehicle_usages.includes(:vehicle).where(active: true).pluck(:id).map { |vehicle_usage_id|
        Route.new(planning: self, vehicle_usage_id: vehicle_usage_id, outdated: false)
      }

    route_data_to_import = []
    new_routes.each do |route|
      route.ensure_route_data
      route_data_to_import << route.route_data
      route_data_to_import << route.start_route_data
      route_data_to_import << route.stop_route_data
    end

    import_result = RouteData.import(
      route_data_to_import.map(&:import_attributes),
      validate_with_context: :update, raise_error: true, on_duplicate_key_update: {conflict_target: [:id], columns: :all}
    )
    # Map returned IDs to RouteData objects and routes
    import_result.ids.each_with_index do |route_data_id, index|
      route_data_to_import[index].id = route_data_id if route_data_to_import[index].id.nil?
    end

    # Assign IDs to routes and update route_data objects in memory
    new_routes.each_with_index do |route, index|
      route_data_index = index * 3
      route.route_data = route_data_to_import[route_data_index]
      route.route_data_id = route.route_data.id

      route.start_route_data = route_data_to_import[route_data_index + 1]
      route.start_route_data_id = route.start_route_data.id

      route.stop_route_data = route_data_to_import[route_data_index + 2]
      route.stop_route_data_id = route.stop_route_data.id
    end

    route_import = Route.import(new_routes, validate: false)
    # Batch geojson before assigning association so autosave cannot race complete_geojson
    RouteGeojson.import(route_import.ids.map { |route_id| { route_id: route_id, tracks: [], points: [] } }, validate: false)

    self.routes = Route.where(planning_id: id).includes_vehicle_usages.ordered_for_planning.to_a
    self.routes.each { |route| route.bind_planning!(self) }

    # Fresh routes have no stops yet: avoid N× EXISTS in init_stops and N× COUNT in sync
    self.routes.each { |route| route.mark_stops_loaded!([]) }
    self.routes.each { |r| r.init_stops(false, ignore_errors) }
    self.routes.select { |r| r.stops.any? }.each(&:sync_route_data_stop_counters!)
    self
  end

  def default_routes
    if vehicle_usage_set && routes.length != vehicle_usage_set.vehicle_usages.select(&:active).length + 1
      default_empty_routes

      if !split_by_zones(visits_compatibles)
        self.routes.find{ |r| !r.vehicle_usage? }.default_stops
      end
    end
  end

  def compute(options = {})
    routes.each{ |r|
      # Load necessary scopes just in time for outdated routes
      r.preload_compute_scopes if r.outdated && !options[:skip_preload]
      r.compute(options)
    }
  end

  def compute_saved(options = {})
    compute_saved!(options.merge(bang: false))
  end

  def compute_saved!(options = {})
    reject_writes_during_optimization!
    routes_to_enqueue = []

    result =
      if ActiveRecord::Base.connection.transaction_open?
        compute_within_existing_transaction(options, routes_to_enqueue)
      else
        Planning.transaction do
          compute_within_existing_transaction(options, routes_to_enqueue)
        end
      end
    !!result
  end

  def precompute_traces(all_segments, options = {})
    return if all_segments.empty?

    in_optimizer_context = optimizer_context
    # Threads + with_connection deadlock under use_transactional_tests (test holds the connection).
    run_sync = Rails.env.test?

    all_segments.each_slice(5) do |batch|
      threads = []
      batch.each do |route_data|
        work = lambda do
          Planning.optimizer_context = in_optimizer_context
          route = route_data[:route]
          begin
            ActiveRecord::Base.connection_pool.with_connection do
              segments = route_data[:segments]
              router = route.vehicle_usage.vehicle.default_router
              router_options = route.vehicle_usage.vehicle.default_router_options.symbolize_keys
              router_options[:geometry] = false if options[:no_geojson]
              router_options[:speed_multiplier] = route.vehicle_usage.vehicle.default_speed_multiplier
              router_options[:speed_multiplier_areas] = Zoning.speed_multiplier_areas(self.zonings)
              router_options[:departure] = Time.zone.parse((self.date || Date.today).to_s) + route.start if route.start
              ts = router.trace_batch(segments.reject(&:nil?), route.vehicle_usage.vehicle.default_router_dimension, router_options)
              traces = segments.map{ |segment|
                next [nil, nil, nil] if segment.nil?

                (ts && !ts.empty? && ts.shift) || [nil, nil, nil]
              }
              route.store_precomputed_traces(traces, options)
            end
          rescue ActiveRecord::ConnectionTimeoutError
            Rails.logger.warn("Traces precompute failed for route #{route.id} because of connection timeout")
            # Do nothing, the compute will be performed by the route compute
          rescue RouterError
            raise unless options[:ignore_errors]
          end
        end

        if run_sync
          work.call
        else
          threads << Thread.new(&work)
        end
      end
      threads.each(&:join)
    end
  end

  def switch(route, vehicle_usage)
    previous_route = routes.find{ |route| route.vehicle_usage == vehicle_usage }
    if previous_route
      previous_vehicle_usage = route.vehicle_usage
      route.vehicle_usage = vehicle_usage
      previous_route.vehicle_usage = previous_vehicle_usage

      # Rest sticky with vehicle_usage
      previous_rests = previous_route.stops.select{ |stop| stop.is_a?(StopRest) }
      rests = route.stops.select{ |stop| stop.is_a?(StopRest) }
      previous_rests.each{ |rest|
        move_stop(route, rest, -1, true)
      }
      rests.each{ |rest|
        move_stop(previous_route, rest, -1, true)
      }

      true
    else
      false
    end
  end

  def move_visit(route, visit, index)
    stop = nil
    routes.find do |route|
      stop = route.stops.find{ |s| s.visit_id == visit.id && s.type == 'StopVisit' }
    end

    if stop
      stop.route.outdated = true if stop.route != route
      move_stop(route, stop, index)
    end
  end

  def move_store(route, store, index)
    stop = nil
    routes.find do |route|
      stop = route.stops.find{ |s| s.store_id == store.id && s.type == 'StopStore' }
    end

    if stop
      stop.route.outdated = true if stop.route != route
      move_stop(route, stop, index)
    end
  end

  def move_stop(route, stop, index, force = false)
    reject_writes_during_optimization!
    # Do not fast-move inactive stops here. In a mixed batch (active + inactive),
    # fast_move_inactive_stops_to_out_of_route! calls mark_computed_without_recompute!
    # which skips compute_saved — active stops destroyed+rebuilt in memory are then lost.
    # Bulk-only inactive moves go through fast_move_inactive_stops_to_out_of_route! in the controller.

    route, index = prefered_route_and_index([route], stop) unless index || !route.vehicle_usage? || !stop.position?

    if stop.route == route
      route.move_stop(stop, index || 1)
    elsif stop.is_a?(StopVisit)
        visit, active = stop.visit, stop.active
        stop_id = stop.id
        source_route = routes.find{ |r| r.id == stop.route_id }
        was_active = stop.active?
        removed_had_position = stop.position?
        source_route.move_stop_out(stop)
        source_route.fast_remove_out_route!(
          visit: visit,
          removed_stop_id: stop_id,
          was_active: was_active,
          removed_had_position: removed_had_position,
          planning: self
        )
        route.add(visit, index || 1, { active: active || source_route.vehicle_usage.nil? }, stop_id)
    elsif stop.is_a?(StopRest)
        active = stop.active
        stop_id = stop.id
        routes.find{ |r| r.id == stop.route_id }.move_stop_out(stop, true)
        route.add_rest(index, { active: active }, stop_id)
    end

    false
  end

  # Bulk-move inactive StopVisits to out-of-route with activerecord-import,
  # then reindex each impacted source route once.
  def fast_move_inactive_stops_to_out_of_route!(out_of_route, stops, index = -1)
    reject_writes_during_optimization!
    stops = Array(stops).compact
    return if stops.empty?
    raise ArgumentError, 'target must be out-of-route' if out_of_route.vehicle_usage?

    stops_by_source = stops.group_by(&:route_id)
    next_index =
      if index.nil? || index.to_i < 0
        (Stop.where(route_id: out_of_route.id).maximum(:index) || 0) + 1
      else
        index.to_i
      end

    stops.each do |stop|
      stop.assign_attributes(route_id: out_of_route.id, index: next_index, locked: false)
      next_index += 1
    end
    StopVisit.import(
      stops.map(&:import_attributes),
      validate: false,
      on_duplicate_key_update: { conflict_target: [:id], columns: [:route_id, :index, :locked] }
    )

    stops_by_source.each do |source_route_id, source_stops|
      routes.find { |r| r.id == source_route_id }.after_inactive_stops_extracted!(source_stops.map(&:id))
    end
    out_of_route.after_inactive_stops_received!(stops)
  end

  # Available options:
  # out_of_zone (true by default)
  # active_only (true by default, only for prefered_route_and_index)
  # max_time
  # max_distance
  def automatic_insert(stop, options = { exclusion: :locked })
    options[:out_of_zone] = true if options[:out_of_zone] == nil

    available_routes = []

    # If already in route, stay in route
    if stop.route.vehicle_usage?
      available_routes = [stop.route]
    end

    # If zoning, get appropriate route
    if available_routes.empty?
      zone_route = get_associated_route_from_zones(stop.visit.destination, options)
      available_routes = [zone_route] if zone_route
    end

    # If still no route get all routes matching skills
    if available_routes.empty?
      tags = stop.is_a?(StopVisit) ? (stop.visit.destination.tags | stop.visit.tags) : nil
      skills_routes = get_routes_from_skills(tags, options)
      available_routes = skills_routes if skills_routes
    end

    # So, no target route, nothing to do
    if available_routes.empty?
      return
    end

    # Take the closest routes visit and eval insert
    route, index = prefered_route_and_index(available_routes, stop, options)
    if route
      stop.active = true
      move_stop(route, stop, index || 1)

      # FIXME: Moving rest inside its route might generate invalid stop index
      route.force_reindex if stop.is_a?(StopRest)
      return route
    end
  end

  def candidate_insert(destination, options = { exclusion: :locked })
    options[:out_of_zone] = true if options[:out_of_zone] == nil

    available_routes = []

    # If zoning, get appropriate route
    if available_routes.empty?
      zone_route = get_associated_route_from_zones(destination, options)
      available_routes = [zone_route] if zone_route
    end

    # If still no route get all routes matching skills
    if available_routes.empty?
      skills_routes = get_routes_from_skills(destination.tags, options)
      available_routes = skills_routes if skills_routes
    end

    # So, no target route, nothing to do
    if available_routes.empty?
      return
    end

    # Take the closest routes visit and eval insert
    prefered_route_data(available_routes, destination, options)
  end

  def get_associated_route_from_zones(destination, options = {})
    # If zoning, get appropriate route
    if zonings.any?
      # Directly assigning zones to a new zoning update their zoning_id
      collect_zones = zonings.collect{ |zoning| zoning.zones.map{ |z| z.dup }}.flatten
      zone = Zoning.new(zones: collect_zones).inside(destination)
      if zone && zone.vehicle
        route = get_routes_without_exclusion(options[:exclusion]).find{ |route|
          route.vehicle_usage? && route.vehicle_usage.vehicle == zone.vehicle
        }
        route
      end
    end
  end

  def get_routes_from_skills(r_tags, options = {})
    if options[:out_of_zone]
      skill_tags = all_skills & r_tags
      get_routes_without_exclusion(options[:exclusion]).select{ |route|
        next unless route.vehicle_usage?

        next true if skill_tags.empty?

        common_tags = [route.vehicle_usage.tags, route.vehicle_usage.vehicle.tags].flatten & r_tags
        !common_tags.empty?
      }
    end
  end

  def get_routes_without_exclusion(exclusion)
    case exclusion
    when :hidden
      routes.select{ |r| !r.hidden }
    when :locked
      routes.select{ |r| !r.locked }
    when :unavailable
      routes.select{ |r| !r.locked && !r.hidden}
    else
      routes
    end
  end

  def outdated
    routes.inject(false){ |acc, route|
      acc || route.outdated
    }
  end

  def tags_compatible?(tags_)
    tags_compatible_given_plan_tags?(tags_.to_a, tags.to_a)
  end

  def stores
    routes.flat_map{ |route|
      route.stops.only_stop_stores.map(&:store)
    }
  end

  def visits_compatibles
    plan_tags = tags.to_a
    return customer.visits if plan_tags.empty?

    if self.tag_operation == '_or'
      customer.visits.select { |visit|
        (plan_tags & (visit.tags.to_a | visit.destination.tags.to_a)).present?
      }
    else
      customer.visits.select { |visit|
        plan_tags & (visit.tags.to_a | visit.destination.tags.to_a) == plan_tags
      }
    end
  end

  def visits
    routes.flat_map{ |route|
      route.stops.only_stop_visits.includes_destinations_and_stores.map(&:visit)
    }
  end

  def visits_to_stop_hash
    routes.flat_map{ |route|
      route.stops.only_stop_visits.includes_destinations_and_stores.map{ |stop| [stop.visit.id, stop] }
    }.to_h
  end

  def relations
    plan_visits = visits.map(&:id)
    customer.stops_relations.select{ |r_f|
      plan_visits.include?(r_f.current_id) || plan_visits.include?(r_f.successor_id)
    }
  end

  def stops_relations
    return [] if customer.stops_relations.empty?

    stop_hash = visits_to_stop_hash
    relations.map{ |relation|
      {
        type: RELATION_KEYS[relation.relation_type.to_sym],
        linked_ids: [
          stop_hash[relation.current_id]&.id,
          stop_hash[relation.successor_id]&.id
        ].compact
      }
    }
  end

  def apply_orders(order_array, shift)
    orders = order_array.orders.select{ |order|
      order.shift == shift && !order.products.empty?
    }.collect{ |order|
      [order.visit_id, order.products]
    }
    orders = Hash[orders]

    routes.each{ |route|
      if route.vehicle_usage?
        route.stops.each{ |stop|
          stop.active = orders.key?(stop.visit_id) && !orders[stop.visit_id].empty?
        }
      end
      route.outdated = true
    }

    self.order_array = order_array
    self.date = order_array.base_date + shift
  end

  def split_by_zones(visits_free)
    self.zoning_outdated = false
    @zoning_ids_changed = false
    if !zonings.empty? && !routes.empty?
      # Make sure there is at least one Zone with Vehicle, else, don't apply Zones
      return unless zonings.any?{ |zoning| zoning.zones.any?{ |zone| !zone.avoid_zone && !zone.vehicle_id.blank? } }

      vehicles_map = Hash[routes.group_by(&:vehicle_usage).map { |vehicle_usage, routes|
        next if vehicle_usage && !vehicle_usage.active?
        [vehicle_usage && vehicle_usage.vehicle, routes[0]]
      }]

      # Get free visits if not the first initial split on planning building
      if !visits_free
        visits_free = routes.reject(&:locked).flat_map { |route|
          route.stops_ordered_by_index
        }.select { |stop| stop.is_a?(StopVisit) }.map(&:visit)

        routes.each{ |route|
          route.locked || route.set_visits([])
        }
      end
        # Directly assigning zones to a new zoning updates their zoning_id
        collect_zones = zonings.collect{ |zoning| zoning.zones.map{ |z| z.dup }}.flatten
        Zoning.new(zones: collect_zones).apply(visits_free).each{ |zone, visits|
        if zone && zone.vehicle && vehicles_map[zone.vehicle] && !vehicles_map[zone.vehicle].locked
          vehicles_map[zone.vehicle].add_visits(visits.collect{ |d| [d, true] })
        else
          # Add to unplanned route even if the route is locked
          routes.find{ |r| !r.vehicle_usage? }.add_visits(visits.collect{ |d| [d, true] }, false)
        end
      }

      true
    end
  end

  def optimize(routes, **options, &optimizer)
    options = { global: false, active_only: true, ignore_overload_multipliers: [] }.merge(options)
    routes_with_vehicle = routes.select(&:vehicle_usage?)

    solution = optimizer.call(self, routes, options)

    routes_with_vehicle.each_with_index{ |r, i|
      r.optimized_at = Time.now.utc
    }
    solution
  end

  def outdate_drained_routes(route_ids)
    self.routes.where(id: route_ids).each{ |route|
      route.optimized_at = nil
      route.outdated = true
      route.save!
    }
  end

  def set_stops(optimum, **options)
    raise "Optimum and planning have no route in common #{self.routes.map(&:id)} & #{optimum.keys}" if (self.routes.map(&:id) & optimum.keys.compact).empty?

    Route.no_touching do
      Route.transaction do
        updated_route_ids = []
        # Count and collect stops except store reloads
        stops_count = self.routes.collect{ |r| r.stops.reject{ |s| s.is_a?(StopStore) }.size }.reduce(&:+)
        existing_stops_hash = self.routes.flat_map{ |r| r.stops.reject{ |s| s.is_a?(StopStore) }.map{ |stop| [stop.id, stop] } }.to_h
        flat_stop_ids = optimum.values.flatten.reject{ |activity| %w[reload_depot regulatory_rest].include?(activity[:type]) }.map{ |activity| activity[:id] }.flatten.compact
        regulatory_rest_pools = Hash.new{ |h, k| h[k] = [] }
        regulatory_rest_delta = 0
        self.routes.each{ |route|
          next unless route.vehicle_usage&.regulatory_rest?

          pool = route.stops.select{ |s| s.is_a?(StopRest) }
          pool.each{ |stop| existing_stops_hash.delete(stop.id) }
          regulatory_rest_pools[route.id] = pool
        }

        store_reloads_by_routes = Hash[self.routes.map{ |route| [route.id, Hash.new{ |k, v| k[v] = []}]}]
        self.routes.each{ |route|
          route.stops.select{ |s| s.is_a?(StopStore) }.each{ |stop|
            store_reloads_by_routes[route.id][stop.store_reload_id] << stop
          }
        }

        store_reloads = self.customer.store_reloads
        store_reloads_hash = Hash[store_reloads.map{ |sr| [sr.id, sr] }]
        out_stop_ids =
          (optimum[nil] || optimum[self.routes.find{ |route| !route.vehicle_usage? }&.id] || [])
          .select{ |service| service[:type] == 'service' }
          .map{ |service| service[:id] }
        self.routes.each{ |route|
          next unless optimum.key?(route.id)

          stops_ = route.stops_segregate(**options) # Split stops according to stop active statement

          # Collect the stops assigned to the route
          optimum_route = optimum[route.id]
          new_route_stops =
            optimum_route.map{ |activity|
              case activity[:type]
              when 'service', 'rest'
                existing_stops_hash[activity[:id]]
              when 'regulatory_rest'
                existing_rest = regulatory_rest_pools[route.id].shift
                if existing_rest
                  existing_rest
                else
                  regulatory_rest_delta += 1
                  StopRest.new(active: true, route_id: route.id)
                end
              when 'reload_depot'
                store_reloads_by_routes[route.id][activity[:id]].pop || StopStore.new(store_reload: store_reloads_hash[activity[:id]])
              end
            }
          leftover_regulatory_rests = regulatory_rest_pools[route.id]
          leftover_ids = leftover_regulatory_rests.map(&:id)
          if leftover_ids.any?
            regulatory_rest_delta -= leftover_regulatory_rests.size
            leftover_regulatory_rests.each(&:destroy)
            leftover_regulatory_rests.clear
          end
          store_reloads_by_routes[route.id].each_value.each{ |stops|
            stops.each{ |stop|
              route.remove_store_reload(stop) if stop.is_a?(StopStore)
            }
          }

          # Retrieve inactive stops provided by optimization
          deactivated_stops =
            if !options[:global] && route.vehicle_usage?
              route.stops.select{ |s| out_stop_ids.include? s.id }
            end || []
          # Retrieve inactive stops unused in optimization
          inactive_stops = stops_[false]&.reject{ |stop| flat_stop_ids.include?(stop.id) || leftover_ids.include?(stop.id) }&.sort_by(&:index) || []

          # Set route, active, index and reset route data
          i = 0
          queued = []
          new_route_stops.compact.each{ |stop|
            if stop.is_a?(StopRest) && !route.vehicle_usage?
              flat_stop_ids.delete stop.id
            elsif !options[:global] && !route.vehicle_usage? && route.id != stop.route_id
              stop.active = false
              stop.index = i += 1
              stop.save!
            else
              stop.active = true if route.vehicle_usage? && route.id != stop.route_id
              queued << stop
            end
          }
          deactivated_stops.each{ |stop| stop.active = false if route.vehicle_usage?; queued << stop }
          inactive_stops.each{ |stop| stop.active = false if route.vehicle_usage?; queued << stop }
          seen = queued.to_h{ |s| [s.id, true] }
          # Omitted stops (e.g. unassigned rests) keep their old index and would collide.
          queued.concat(route.stops.select{ |s| s.id && s.route_id == route.id && !seen[s.id] && !leftover_ids.include?(s.id) }.sort_by{ |s| [s.index.to_i, s.id] })

          queued.each{ |stop|
            stop.index = i += 1
            stop.time = stop.distance = stop.drive_time = stop.out_of_window = stop.out_of_capacity = stop.out_of_drive_time = stop.out_of_work_time = stop.out_of_max_distance = stop.out_of_max_ride_distance = stop.out_of_max_ride_duration = nil
            if stop.route_id != route.id
              updated_route_ids << stop.route_id
              if (previous_route = routes.find{ |r| r.id == stop.route_id })
                previous_route.association(:stops).target&.reject!{ |s| s.id == stop.id }
              end
              stop.route_id = route.id
            end
            stop.save!
          }
        }

        # Save route to update now stop.route_id
        self.routes.each{ |route|
          next unless optimum.key?(route.id)

          route.outdated = true
          route.association(:stops).reset # avoid autosaving stops moved to another route
          (route.no_stop_index_validation = true) && route.save!
          route.stops.reload # Refresh route.stops collection if stops have been moved
        }
        updated_route_ids.uniq!
        outdate_drained_routes(updated_route_ids - self.routes.map(&:id)) if updated_route_ids.any?
        self.reload # Refresh route.stops collection if stops have been moved
        raise 'Invalid stops count' unless self.routes.collect{ |r| r.stops.reject{ |s| s.is_a?(StopStore) }.size }.reduce(&:+) == stops_count + regulatory_rest_delta
        self.routes.each { |route| route.ensure_unique_stop_indices! }
      end
    end
  end

  def to_s
    "#{name}=>" + routes.collect(&:to_s).join(' ')
  end

  def large?
    routes.map{ |r| r.stops_size }.reduce(&:+) >= 1000
  end

  def to_geojson(include_stores = true, respect_hidden = true, include_linestrings = :polyline, with_quantities = false, large = large?)
    Route.routes_to_geojson(routes.includes_route_geojson.includes_vehicle_usages, include_stores: include_stores, respect_hidden: respect_hidden, include_linestrings: include_linestrings, with_quantities: with_quantities, large: large)
  end

  def save_import
    if valid? && !customer.too_many_plannings? && Planning.import([self], recursive: true, validate: false)
      Customer.reset_counters(customer.id, :plannings)
      # Import does not save has_and_belongs_to_many
      # So save it manually
      # https://github.com/zdennis/activerecord-import/pull/380
      t, z = self.tags, self.zonings
      self.reload
      self.tags, self.zonings = t, z
      # ActiveRecordImport doesn't call callbacks
      self.routes.each(&:complete_geojson)
      save
    end
  end

  def save_import!
    validate!
    raise(Exceptions::OverMaxLimitError.new(I18n.t('activerecord.errors.models.customer.attributes.plannings.over_max_limit'))) if customer.too_many_plannings?
    Planning.import([self], recursive: true, validate: false)
    Customer.reset_counters(customer.id, :plannings)

    # Import does not save has_and_belongs_to_many
    # So save it manually
    # https://github.com/zdennis/activerecord-import/pull/380
    t, z = self.tags, self.zonings
    self.reload
    self.tags, self.zonings = t, z
    # ActiveRecordImport doesn't call callbacks
    self.routes.each(&:complete_geojson)
    save!
  end

  def averages(metric, routes: nil)
    routes_distance = 0
    converter = metric == 'km' ? 3.6 : 2.237
    result = {
      routes_cost: nil,
      routes_revenue: nil,
      routes_emission: nil,
      routes_visits_duration: 0,
      routes_rests_duration: 0,
      routes_speed_average: 0,
      routes_drive_time: 0,
      routes_wait_time: 0,
      vehicles_used: 0,
      vehicles: 0
    }

    route_collection = routes || self.routes

    route_collection.each do |route|
      if route.vehicle_usage && route.size_active_destinations.positive?
        result[:routes_drive_time] += route.drive_time if route.drive_time.present?
        composed_cost = [route.cost_distance, route.cost_fixed, route.cost_time].compact.reduce(&:+)
        result[:routes_cost] =
          if result[:routes_cost].nil? || composed_cost.nil?
            composed_cost || result[:routes_cost]
          else
            result[:routes_cost] + composed_cost
          end
        result[:routes_revenue] = result[:routes_revenue].nil? ? route.revenue : result[:routes_revenue] + (route.revenue || 0)
        if route.emission
          result[:routes_emission] = 0 unless result[:routes_emission]
          result[:routes_emission] += route.emission
        end

        result[:routes_visits_duration] += route.visits_duration if route.visits_duration
        result[:routes_rests_duration] += route.rests_duration if route.rests_duration
        result[:routes_wait_time] += route.wait_time if route.wait_time

        routes_distance += route.distance if route.distance.present?
      end
      result[:vehicles] += 1 if route.vehicle_usage
      result[:vehicles_used] += 1 if route.vehicle_usage && route.size_active_destinations.positive?
    end

    if result[:routes_drive_time] != 0
      result[:routes_speed_average] = ((routes_distance / result[:routes_drive_time]) * converter).round
    elsif result[:vehicles_used] == 0
      result = nil
    end

    result
  end

  def all_skills
    return @all_skills if defined?(@all_skills)

    # From vehicle_usage_set — not routes.to_a (may be a touched-only subset after move).
    usages = vehicle_usage_set.vehicle_usages.to_a
    Preloaders::BatchAssociationPreload.preload!(usages, [:tags, { vehicle: :tags }])
    @all_skills = usages.flat_map { |usage|
      usage.tags.to_a + usage.vehicle.tags.to_a
    }
  end

  def vehicle_usage_set_id=(value)
    clear_all_skills_cache!
    super
  end

  def reload(*)
    clear_all_skills_cache!
    super
  end

  def clear_all_skills_cache!
    remove_instance_variable(:@all_skills) if defined?(@all_skills)
  end

  def quantities(routes: nil)
    Route.includes_deliverable_units.scoping do
      quantity_hash = {}
      units = self.customer.deliverable_units
      route_collection = routes || self.routes
      route_collection.each{ |route|
        # Out-of-route (no vehicle_usage): quantities stay at 0 — only assigned tours count
        next unless route.vehicle_usage?

        vehicle = route.vehicle_usage.vehicle

        units.each{ |unit|
          pickup = route.pickups[unit.id].to_f
          delivery = route.deliveries[unit.id].to_f
          next if pickup == 0 && delivery == 0

          capacity = vehicle && vehicle.default_capacities[unit.id]
          capacity_multiplier = 1 + (route.vehicle_usage&.default_max_reload || 0)
          capacity &&= capacity * capacity_multiplier
          if quantity_hash.key?(unit.id)
            quantity_hash[unit.id][:pickup] += pickup
            quantity_hash[unit.id][:delivery] += delivery
            quantity_hash[unit.id][:capacity] += capacity if capacity
          else
            quantity_hash[unit.id] = {
              id: unit.id,
              label: unit.label,
              unit_icon: unit.default_icon,
              pickup: pickup,
              delivery: delivery,
              capacity: capacity || 0,
              out_of_capacity:
                capacity && (pickup > capacity || delivery > capacity),
              has_pickup: pickup > 0,
              has_delivery: delivery > 0
            }
          end

          quantity_hash[unit.id][:out_of_capacity] = capacity && (pickup > capacity || delivery > capacity)
        }
      }

      quantity_hash.values.map { |quantity|
        quantity[:pickup_raw] = quantity[:pickup].round(2)
        quantity[:delivery_raw] = quantity[:delivery].round(2)
        quantity[:capacity_raw] = quantity[:capacity] > 0 ? quantity[:capacity].round(2) : nil
        quantity[:pickup] = LocalizedValues.localize_numeric_value(quantity[:pickup_raw])
        quantity[:delivery] = LocalizedValues.localize_numeric_value(quantity[:delivery_raw])
        # Nil if no capacity
        quantity[:capacity] = quantity[:capacity_raw] ? LocalizedValues.localize_numeric_value(quantity[:capacity_raw]) : nil
        quantity
      }
    end
  end

  def route_index_for_routes_visit(routes_visit)
    if routes_visit.key?(:vehicle_usage_id)
      routes.index { |route| route.vehicle_usage_id == routes_visit[:vehicle_usage_id] }
    elsif routes_visit[:ref_vehicle]
      routes.index { |route| route.vehicle_usage? && ParseIdsRefs.match_ref?(routes_visit[:ref_vehicle], route.vehicle_usage.vehicle) }
    end
  end

  def route_index_for_import(route_ref, routes_visit)
    routes.index { |route| route_matches_import?(route, route_ref, routes_visit) }
  end

  def route_matches_import?(route, route_ref, routes_visit)
    return false unless route.vehicle_usage?

    if route_ref.present? && route.ref.present? && ParseIdsRefs.match_ref?(route_ref, route)
      true
    elsif routes_visit[:ref_vehicle].present?
      ParseIdsRefs.match_ref?(routes_visit[:ref_vehicle], route.vehicle_usage.vehicle)
    else
      false
    end
  end

  def delete_all_routes
    route_ids = routes.pluck(:id)

    RouteGeojson.where(route_id: route_ids).delete_all if route_ids.any?
    Stop.where(route_id: route_ids).delete_all if route_ids.any?
    Route.where(planning_id: id).delete_all
  end

  # Loaded once per planning compute batch and passed to Route#compute! via options.
  def deliverable_units_for_compute
    @deliverable_units_for_compute ||= customer.deliverable_units.to_a
  end

  private

  def tags_compatible_given_plan_tags?(combined_tags, plan_tags)
    if tag_operation == '_or'
      (combined_tags & plan_tags).present?
    else
      (combined_tags & plan_tags).size == plan_tags.size
    end
  end

  def apply_visit_filling_tag_scope(relation)
    plan_tag_ids = tag_plannings.pluck(:tag_id).uniq
    if tag_operation == '_or'
      return relation.none if plan_tag_ids.empty?

      relation.where(visit_filling_plan_tag_or_condition(plan_tag_ids))
    elsif plan_tag_ids.empty?
      relation
    else
      relation.where(visit_filling_plan_tag_and_condition(plan_tag_ids))
    end
  end

  def visit_filling_plan_tag_count_subquery(visits_table)
    <<~SQL.squish
      SELECT COUNT(DISTINCT x.tag_id)
      FROM (
        SELECT tag_visits.tag_id FROM tag_visits
        WHERE tag_visits.visit_id = #{visits_table}.id
          AND tag_visits.tag_id IN (?)
        UNION
        SELECT tag_destinations.tag_id FROM tag_destinations
        WHERE tag_destinations.destination_id = #{visits_table}.destination_id
          AND tag_destinations.tag_id IN (?)
      ) x
    SQL
  end

  def visit_filling_plan_tag_and_condition(plan_tag_ids)
    visits_table = Visit.quoted_table_name
    n = plan_tag_ids.size
    sql = "(#{visit_filling_plan_tag_count_subquery(visits_table)}) = ?"
    [sql, plan_tag_ids, plan_tag_ids, n]
  end

  def visit_filling_plan_tag_or_condition(plan_tag_ids)
    visits_table = Visit.quoted_table_name
    sql = "(#{visit_filling_plan_tag_count_subquery(visits_table)}) > 0"
    [sql, plan_tag_ids, plan_tag_ids]
  end

  def preload_routes_for_compute!(routes_to_compute)
    # Reload when stops are missing, or loaded without visit/destination includes
    # (e.g. update_vehicle_usage touched stops before compute).
    routes_needing_preload = Array(routes_to_compute).select { |route|
      next true unless route.association(:stops).loaded?

      sample = route.stops.detect { |stop| stop.is_a?(StopVisit) }
      sample && !sample.association(:visit).loaded?
    }
    return if routes_needing_preload.empty?

    routes_by_id = routes_needing_preload.index_by(&:id)
    Route.where(id: routes_by_id.keys)
         .includes_vehicle_usages
         .includes_destinations_and_stores
         .find_each do |reloaded_route|
      routes_by_id[reloaded_route.id]&.reload_like_attributes(reloaded_route)
    end
  end

  def compute_within_existing_transaction(options = {}, routes_to_enqueue = [])
    geojson_data = []
    stop_rests = []
    stop_visits = []
    stop_stores = []
    stop_route_data = []

    # Collect all segments from all routes that need routing
    all_segments = []
    computed_routes = routes.select { |route| route.persisted? && (options[:bang] != false || route.outdated) }
    preload_routes_for_compute!(computed_routes)

    computed_routes.each do |route|
      segments = route.collect_segments_for_routing(route.stops.sort_by(&:index))
      all_segments << { route: route, segments: segments } if segments.any?
    end

    compute_options = options.merge(skip_preload: true)
    if computed_routes.any?
      compute_options = compute_options.merge(
        planning_skills: all_skills.map(&:id),
        deliverable_units: deliverable_units_for_compute
      )
    end

    # Batch process all segments in parallel
    precompute_traces(all_segments, options)

    computed_routes.each{ |r|
      if options[:bang] == false
        r.compute(compute_options)
      else
        r.compute!(compute_options)
      end
      stops_by_type = r.stops.group_by(&:type)
      stop_visits += stops_by_type['StopVisit'].to_a.map(&:import_attributes)
      stop_rests += stops_by_type['StopRest'].to_a.map(&:import_attributes)
      stop_stores += stops_by_type['StopStore'].to_a.map(&:import_attributes)
      stop_route_data += r.stops.map(&:route_data).compact

      geojson_data << {
        route_id: r.id,
        tracks: r.geojson_tracks_store || [],
        points: r.geojson_points_store || []
      }
    }
    stop_route_data_attributes = stop_route_data.map(&:import_attributes)
    RouteData.import(computed_routes.map { |route| route.route_data.import_attributes }, validate_with_context: :update, raise_error: true, on_duplicate_key_update: {conflict_target: [:id], columns: :all})
    RouteData.import(computed_routes.map { |route| route.start_route_data.import_attributes }, validate_with_context: :update, raise_error: true, on_duplicate_key_update: {conflict_target: [:id], columns: :all})
    RouteData.import(computed_routes.map { |route| route.stop_route_data.import_attributes }, validate_with_context: :update, raise_error: true, on_duplicate_key_update: {conflict_target: [:id], columns: :all})
    RouteData.import(stop_route_data_attributes, validate_with_context: :update, raise_error: true, on_duplicate_key_update: {conflict_target: [:id], columns: :all})
    Route.import(computed_routes.map(&:import_attributes), validate_with_context: :update, raise_error: true, on_duplicate_key_update: {conflict_target: [:id], columns: :all})
    RouteGeojson.import(geojson_data, validate_with_context: :update, raise_error: true, on_duplicate_key_update: {conflict_target: [:route_id], columns: :all})
    StopVisit.import(stop_visits, validate_with_context: :update, raise_error: true, on_duplicate_key_update: {conflict_target: [:id], columns: :all})
    StopRest.import(stop_rests, validate_with_context: :update, raise_error: true, on_duplicate_key_update: {conflict_target: [:id], columns: :all})
    StopStore.import(stop_stores, validate_with_context: :update, raise_error: true, on_duplicate_key_update: {conflict_target: [:id], columns: :all}, validate: false)

    computed_routes.each{ |r| r.invalidate_route_cache }

    if computed_routes.any?
      route_ids = computed_routes.map(&:id)
      # Attrs + route_data only: stops are reset just below, so destinations preload is wasted.
      reloaded_routes_hash = Route.where(id: route_ids).includes_vehicle_usages.index_by(&:id)

      computed_routes.each do |r|
        reloaded_route = reloaded_routes_hash[r.id]
        r.reload_like_attributes(reloaded_route) if reloaded_route

        next unless Planner::Application.config.delayed_job_use
        routes_to_enqueue << r
      end
    end

    # Stops/routes are already persisted via import. Drop in-memory stop objects so later
    # code does not see stale lock_versions or unsaved ghosts from move (destroy+build).
    # Do not planning.save! here: autosave would re-INSERT new_record StopVisits (null index)
    # or raise StaleObjectError on dirty stops.
    routes.each do |route|
      next unless route.association(:stops).loaded?

      route.association(:stops).reset
      route.clear_changes_information
    end

    unless options[:skip_planning_save]
      self.update_columns(updated_at: Time.current)
      invalidate_planning_cache
    end

    true
  end

  def select_insertion_data(insertion_data)
    insertion_by_route = insertion_data.group_by { |data| data[0] }
    selected_insertions = []

    # Select at least one insertion from each route
    insertion_by_route.each{ |route, insertions|
      best_insertion = insertions.min_by { |data| data[4] } # Sort by distance (data[2])
      selected_insertions << insertion_data.delete(best_insertion)
    }

    # Add the 20 first insertion_data
    selected_insertions += insertion_data.sort_by{ |data| data[4] }.first(20) if insertion_data.any?

    selected_insertions
  end

  def collect_insertion_data(route, stop, options = {})
    options[:active_only] = true if options[:active_only].nil?
    return [] if !stop.position?

    previous_position = route.vehicle_usage.default_store_start&.position || route.stops.find{ |s| s.position? }&.position
    insertion_data = []
    return [] if previous_position.nil?

    route.stops.map{ |s|
      next if s.id == stop.id || !s.active && !options[:active_only] || !s.position?

      insertion_data <<
        [
          route,
          s.index - (stop.route == route && s.index > stop.index ? 1 : 0),
          segment = [
            [previous_position.lat, previous_position.lng, stop.position.lat, stop.position.lng],
            [stop.position.lat, stop.position.lng, s.position.lat, s.position.lng],
            [previous_position.lat, previous_position.lng, s.position.lat, s.position.lng]
          ],
          nil,
          previous_position.distance(stop.position) + stop.position.distance(s.position) - previous_position.distance(s.position)
        ]
      previous_position = s.position
    }

    next_position = route.vehicle_usage.default_store_stop&.position || previous_position

    insertion_data <<
      [
        route,
        route.stops.size + (stop.route == route ? 0 : 1),
        segment = [
          [previous_position.lat, previous_position.lng, stop.position.lat, stop.position.lng],
          [stop.position.lat, stop.position.lng, next_position.lat, next_position.lng],
          [previous_position.lat, previous_position.lng, next_position.lat, next_position.lng]
        ],
        nil,
        previous_position.distance(stop.position) + stop.position.distance(next_position) - previous_position.distance(next_position)
      ]

    insertion_data
  end

  def compute_detours(route, insertion_data)
    segments = insertion_data.flat_map{ |a|
      a[2]
    }
    vehicle = route.vehicle_usage.vehicle

    router_options = vehicle.default_router_options.symbolize_keys
    router_options[:geometry] = false
    router_options[:speed_multiplier] = vehicle.default_speed_multiplier

    traces =
      vehicle.default_router.trace_batch(segments, vehicle.default_router_dimension, router_options)

    # Replace empty traces with a large value to signify an impossible route
    traces.map! do |trace|
      if trace.nil? || trace.compact.empty?
        [2147483647, 2147483647, nil]
      else
        trace
      end
    end

    # update the segments with the detour distance provided by the router
    insertion_data.each_index{ |index|
      insertion_data[index][2] = traces[3 * index][0] + traces[3 * index + 1][0] - traces[3 * index + 2][0]
      insertion_data[index][3] = traces[3 * index][1] + traces[3 * index + 1][1] - traces[3 * index + 2][1]
    }

    insertion_data
  end

  def prefered_route_and_index(available_routes, stop, options = {})
    return [available_routes.first, nil] if available_routes.size == 1 && available_routes.first.stops.empty?

    min_detour = available_routes.flat_map { |route|
      route.compute # Update the eventual outdated route
      insertion_data = collect_insertion_data(route, stop, options)
      insertion_data = select_insertion_data(insertion_data)
      compute_detours(route, insertion_data)
    }.compact.select{ |a|
      insertion_available = true
      insertion_available = a[2] < options[:max_distance] if insertion_available && options[:max_distance]
      insertion_available = a[3] < options[:max_time] if insertion_available && options[:max_time]
      insertion_available
    }.min_by{ |a|
      a[3] #route time
    }
    return unless min_detour

    [min_detour[0], min_detour[1]]
  end

  def prefered_route_from_destination(available_routes, destination, options = {})
    options[:active_only] = true if options[:active_only].nil?

    # Create a temporary visit for the destination
    tmp_visit = Visit.new(destination_id: destination.id)
    tmp_stop = StopVisit.new(visit: tmp_visit)

    # Collect insertion data for all routes
    min_detour = available_routes.flat_map { |route|
      route.compute # Update the eventual outdated route
      insertion_data = collect_insertion_data(route, tmp_stop, options)
      compute_detours(route, insertion_data)
    }.compact.select{ |a|
      insertion_available = true
      insertion_available = a[2] < options[:max_distance] if insertion_available && options[:max_distance]
      insertion_available = a[3] < options[:max_time] if insertion_available && options[:max_time]
      insertion_available
    }.min_by{ |a|
      a[2]
    }
    return unless min_detour

    min_detour
  end

  def prefered_route_data(available_routes, destination, options = {})
    data = prefered_route_from_destination(available_routes, destination, options = {})

    {
      route: data[0],
      index: data[1],
      time: data[2]&.abs,
      distance: data[3]&.abs
    }
  end

  def update_routes_changed
    @routes_changed = true
  end

  def routes_changed?
    @routes_changed
  end

  def update_zonings_track(_zoning)
    @zoning_ids_changed = true
  end

  def zoning_ids_changed?
    @zoning_ids_changed
  end

  def update_tags_track(_tag)
    @tag_ids_changed = true
  end

  def tag_ids_changed?
    @tag_ids_changed
  end

  def update_zonings
    self.zoning_outdated = true if @zoning_ids_changed
  end

  def check_max_planning
    !self.customer.too_many_plannings? || raise(Exceptions::OverMaxLimitError.new(I18n.t('activerecord.errors.models.customer.attributes.plannings.over_max_limit')))
  end

  def unlink_job_optimizer
    customer.job_optimizer.destroy if Job.on_planning(customer.job_optimizer, id, ignore_failed: false)
  end

  def update_vehicle_usage_set
    return if skip_vehicle_usage_set_callback
    return unless vehicle_usage_set_id_changed? && !vehicle_usage_set_id_was.nil? && !id.nil?

    Route.no_touching do
      Preloaders::BatchAssociationPreload.preload!([vehicle_usage_set], VEHICLE_USAGE_SET_ASSOCIATIONS)

      routes_by_vehicle_id = {}
      refs_by_vehicle_id = {}
      routes.select(&:vehicle_usage).each do |route|
        vehicle_id = route.vehicle_usage.vehicle_id
        routes_by_vehicle_id[vehicle_id] = route
        refs_by_vehicle_id[vehicle_id] = route.ref
      end

      vehicle_usage_set.vehicle_usages.each{ |vehicle_usage|
        vehicle_id = vehicle_usage.vehicle_id
        existing_route = routes_by_vehicle_id[vehicle_id]
        if existing_route && vehicle_usage.active
          existing_route.vehicle_usage = vehicle_usage
          existing_route.send(:update_vehicle_usage)
        elsif vehicle_usage.active
          vehicle_usage_add vehicle_usage, false, ref: refs_by_vehicle_id[vehicle_id]
        elsif existing_route
          vehicle_usage_remove existing_route.vehicle_usage
        end
      }
      persist_destroyed_stops!
      sync_routes_association_order!
      routes.each { |route| route.bind_planning!(self) }

      if skip_compute_on_vehicle_usage_set_change
        routes.select(&:persisted?).each { |route| route.outdated = true unless route.outdated }
      else
        compute_saved!(bang: true, skip_planning_save: true)
      end

      sync_routes_association_order!
    end
  end

  def sync_routes_association_order!
    sorted = routes.target.reject(&:destroyed?).sort_by { |route|
      if route.vehicle_usage_id || route.vehicle_usage
        [1, route.vehicle_usage&.index || Float::INFINITY, route.id || 0]
      else
        [0, 0, route.id || 0]
      end
    }
    association(:routes).target = sorted
  end

  def begin_after_end_date
    if self.begin_date.present? && self.end_date.present? && self.end_date < self.begin_date
      errors.add(:end_date, I18n.t('activerecord.errors.models.planning.attributes.end_date.after'))
    end
  end

  # For rest destruction
  def persist_destroyed_stops!
    routes.each{ |route|
      route.stops.select(&:marked_for_destruction?).each(&:delete)
    }
  end
end
