# Copyright © Mapotempo, 2013-2016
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
require 'sanitize'
require 'json'
require 'font_awesome'

class Customer < ApplicationRecord
  def self.map_icon_size_attributes
    %i[destination_icon_size store_icon_size rest_icon_size]
  end

  include ValidatesIconSize

  MAP_ICON_ATTRIBUTES = %i[
    destination_icon destination_icon_size
    store_icon store_icon_size
    rest_icon rest_icon_size
  ].freeze

  PRINT_BARCODE = %w(code128).freeze

  default_scope { order(:id) }

  belongs_to :reseller
  belongs_to :profile
  belongs_to :router
  belongs_to :default_driver_role, class_name: 'Role', optional: true
  belongs_to :job_destination_geocoding, class_name: 'Delayed::Backend::ActiveRecord::Job', dependent: :destroy, optional: true
  belongs_to :job_store_geocoding, class_name: 'Delayed::Backend::ActiveRecord::Job', dependent: :destroy, optional: true
  belongs_to :job_optimizer, class_name: 'Delayed::Backend::ActiveRecord::Job', dependent: :destroy, optional: true
  belongs_to :job_destination_import, class_name: 'Delayed::Backend::ActiveRecord::Job', dependent: :destroy, optional: true
  has_many :products, inverse_of: :customer, autosave: true, dependent: :delete_all
  before_destroy :delete_all_plannings # Declare and run before has_many :plannings
  has_many :plannings, inverse_of: :customer, autosave: true
  has_many :operations, dependent: :delete_all
  has_many :order_arrays, inverse_of: :customer, autosave: true, dependent: :delete_all
  has_many :zonings, inverse_of: :customer, dependent: :delete_all
  before_destroy :destroy_disable_vehicle_usage_sets_validation # Declare and run before has_many :vehicle_usage_sets
  has_many :vehicle_usage_sets, inverse_of: :customer, autosave: true, dependent: :destroy
  has_many :vehicles, inverse_of: :customer, autosave: true, dependent: :delete_all
  has_many :stores, inverse_of: :customer, autosave: true, dependent: :delete_all
  has_many :store_reloads, through: :stores
  has_many :destinations, inverse_of: :customer, autosave: true, dependent: :delete_all
  has_many :visits, through: :destinations
  has_many :tags, inverse_of: :customer, autosave: true, dependent: :delete_all
  has_many :users, inverse_of: :customer, dependent: :destroy
  has_many :deliverable_units, inverse_of: :customer, autosave: true, dependent: :delete_all, after_add: :update_deliverable_units_track, after_remove: :update_deliverable_units_track
  has_many :custom_attributes, inverse_of: :customer, autosave: true, dependent: :delete_all
  has_many :stops_relations, inverse_of: :customer, autosave: true, dependent: :delete_all
  has_many :messaging_logs, dependent: :destroy
  enum router_dimension: Router::DIMENSION

  attr_accessor :deliverable_units_updated, :device, :exclude_users, :migration_skip, :import_user_role_id

  include HashBoolAttr
  store_accessor :router_options, :time, :distance, :avoid_zones, :isochrone, :isodistance, :traffic, :track, :motorway, :toll, :low_emission_zone, :trailers, :weight, :weight_per_axle, :height, :width, :length, :hazardous_goods, :max_walk_distance, :approach, :snap, :strict_restriction
  hash_bool_attr :router_options, :time, :distance, :avoid_zones, :isochrone, :isodistance, :traffic, :track, :motorway, :toll, :low_emission_zone, :strict_restriction
  store_accessor :advanced_options, :import, :solver_priority

  include LocalizedAttr # To use to_delocalized_decimal method

  nilify_blanks
  auto_strip_attributes :name, :print_header, :default_country, :print_barcode, :sms_template, :sms_sender_name, :recipient_template,
                        :company_name, :company_street, :company_postalcode, :company_city, :company_detail, :company_phone

  mount_uploader :company_logo, CompanyLogoUploader

  include TimeAttr
  attribute :visit_duration, ScheduleType.new
  attribute :destination_duration, ScheduleType.new
  attribute :store_reload_duration, ScheduleType.new
  attribute :stop_max_upper_bound, ScheduleType.new
  attribute :vehicle_max_upper_bound, ScheduleType.new
  time_attr :visit_duration, :destination_duration, :stop_max_upper_bound, :store_reload_duration, :vehicle_max_upper_bound

  attr_reader :layer_id # used for importation

  validates :profile, presence: true
  validates :router, presence: true
  validates :router_dimension, presence: true
  validates :name, presence: true, length: { maximum: 255 }
  validates :company_name, :company_street, :company_postalcode, :company_city, :company_detail, :company_phone,
            length: { maximum: 255 }, allow_nil: true
  validates :delivery_tracking_eta_gap_before, :delivery_tracking_eta_gap_after,
            numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: 180 }
  validates :default_country, presence: true
  validates :destination_icon, :store_icon, :rest_icon,
            inclusion: { in: FontAwesome::ICONS_TABLE, allow_nil: true,
                         message: ->(*) { I18n.t('activerecord.errors.models.customer.icon_unknown') } }
  # TODO default_max_destinations
  validates :stores, length: { maximum: Planner::Application.config.max_destinations / 10, message: :over_max_limit }
  validate :validate_plannings_count
  validate :validate_zonings_count
  validate :validate_destinations_count
  validate :validate_vehicle_usage_sets_count
  validates :optimization_cluster_size, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  validates :optimization_vehicle_soft_upper_bound, numericality: { greater_than: 0 }, allow_nil: true
  validates :optimization_stop_soft_upper_bound, numericality: { greater_than: 0 }, allow_nil: true

  validates :max_vehicles, numericality: { greater_than: 0 }
  validate do
    errors.add(:max_vehicles, :not_an_integer) if @invalid_max_vehicle
    !@invalid_max_vehicle
  end
  validates :max_plannings, numericality: { greater_than: 0, less_than_or_equal_to: Planner::Application.config.max_plannings }, allow_nil: true
  validates :max_zonings, numericality: { greater_than: 0, less_than_or_equal_to: Planner::Application.config.max_zonings }, allow_nil: true
  validates :max_destinations, numericality: { greater_than: 0, less_than_or_equal_to: Planner::Application.config.max_destinations }, allow_nil: true
  validates :max_vehicle_usage_sets, numericality: { greater_than: 0, less_than_or_equal_to: Planner::Application.config.max_vehicle_usage_sets }, allow_nil: true
  validates :speed_multiplier, numericality: { greater_than_or_equal_to: 0.5, less_than_or_equal_to: 1.5 }, if: :speed_multiplier
  validates :optimization_dicho_minimum_service_size, numericality: true, allow_nil: true
  validate :validate_optimization_dicho_minimum_service_size
  validates :optimization_minimal_time, numericality: true, allow_nil: true
  validates :optimization_time, numericality: true, allow_nil: true
  validate :validate_optimization_times
  validate :router_belong_to_profile, if: :new_record?
  validates_inclusion_of :print_barcode, in: Customer::PRINT_BARCODE, allow_nil: true
  validates :history_cron_hour, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 23 }, allow_nil: true
  validates :vehicle_position_retention_days,
            numericality: {
              only_integer: true,
              greater_than_or_equal_to: 1,
              less_than_or_equal_to: VehiclePosition::MAX_RETENTION_DAYS
            }
  validates :proof_retention_days,
            numericality: {
              only_integer: true,
              greater_than_or_equal_to: OperationProofs::Purge::MIN_RETENTION_DAYS,
              less_than_or_equal_to: OperationProofs::Purge::MAX_RETENTION_DAYS
            }
  validates :stops_preload_limit, numericality: { greater_than: 0, less_than_or_equal_to: Planner::Application.config.max_destinations }
  # SMS alphanumeric sender ID (GSM): 3–11 chars, letters/digits only (no spaces/specials).
  validates :sms_sender_name,
            length: { in: 3..11 },
            format: { with: /\A[A-Za-z0-9]+\z/, message: :invalid_sms_format },
            allow_blank: true
  validate :default_driver_role_belongs_to_reseller

  after_initialize :assign_defaults, :update_max_vehicles, if: :new_record?
  after_initialize :assign_device
  before_validation :check_router_options_format
  before_save :sanitize_print_header, :nilify_router_options_blanks
  before_save :devices_update_vehicles, prepend: true
  after_create :create_default_store, :create_default_vehicle_usage_set

  before_update :update_max_vehicles
  before_update :update_outdated, unless: :migration_skip

  include RefSanitizer

  scope :includes_deps, -> { includes([:profile, :router, :job_optimizer, :job_destination_geocoding, :job_store_geocoding, :job_destination_import, { users: :role }]) }
  scope :includes_stores, -> { includes(:stores) }
  scope :for_reseller_id, ->(reseller_id) { where(reseller_id: reseller_id) }

  def self.search_by_name_or_ref(q)
    q = q.to_s.strip
    return all if q.blank?

    pattern = "%#{sanitize_sql_like(q)}%"
    where('customers.name ILIKE :q OR COALESCE(customers.ref, \'\') ILIKE :q', q: pattern)
  end

  scope :for_duplication, -> {
    preload(
      :custom_attributes,
      :messaging_logs,
      :deliverable_units,
      :tags,
      :users,
      { vehicles: [:vehicle_usages, :tags, :tag_vehicles] },
      {
        vehicle_usage_sets: [
          :store_start, :store_stop, :store_rest, :store_reloads,
          { vehicle_usages: [:store_start, :store_stop, :store_rest, :store_reloads, :tags, :tag_vehicle_usages] }
        ]
      },
      { stores: { store_reloads: [:vehicle_usages, :vehicle_usage_sets] } },
      {
        destinations: [
          :tags,
          { visits: [:tags, :tag_visits] }
        ]
      },
      { zonings: { zones: :vehicle } },
      { stops_relations: [:current, :successor] },
      {
        plannings: [
          :vehicle_usage_set, :zonings, :tags, :tag_plannings,
          {
            routes: [
              :vehicle_usage, :route_data, :route_geojson, :start_route_data, :stop_route_data,
              { stops: [:route_data, :store, :visit, :store_reload] }
            ]
          }
        ]
      },
      {
        operations: [
          :operation_delivery_trackings,
          {
            operation_routes: [
              :vehicle_positions,
              { operation_stops: :operation_stop_status_events }
            ]
          }
        ]
      }
    )
  }

  def operation_date_offset_default
    operation_date_offset || Planner::Application.config.operation_date_offset_default || 0
  end

  def default_destination_icon
    destination_icon || Planner::Application.config.destination_icon_default
  end

  def default_destination_icon_size
    destination_icon_size || Planner::Application.config.destination_icon_size_default
  end

  def default_store_icon
    store_icon || Planner::Application.config.store_icon_default
  end

  def default_store_icon_size
    store_icon_size || Planner::Application.config.store_icon_size_default
  end

  def default_rest_icon
    rest_icon || Planner::Application.config.rest_icon_default
  end

  def default_rest_icon_size
    rest_icon_size || Planner::Application.config.rest_icon_size_default
  end

  LastAsyncJob = Struct.new(:id, :type, :status, :finished_at, keyword_init: true)

  def self.record_last_async_job!(customer_id, id:, type:, kind:, status: 'succeeded', error: nil, planning_id: nil)
    customer = find_by(id: customer_id)
    return unless customer

    jobs = (customer.last_async_jobs || {}).dup
    existing = jobs[kind.to_s]
    if existing.is_a?(Hash) && existing['id'].to_i == id.to_i
      # Same job: cancel vs worker-fail race. Keep failed over a later kill; keep killed over a later fail.
      return if existing['status'] == 'succeeded'
      return if existing['status'] == 'failed' && status == 'killed'
      return if existing['status'] == 'killed' && status == 'failed'
    end
    entry = {
      'id' => id,
      'type' => type,
      'status' => status
    }
    entry['finished_at'] = Time.now.utc.iso8601 unless %w[queued working].include?(status)
    entry['error'] = error if error.present?
    entry['planning_id'] = planning_id if planning_id
    jobs[kind.to_s] = entry
    customer.update_column(:last_async_jobs, jobs)
  end

  def live_async_jobs
    [job_optimizer, job_destination_geocoding, job_store_geocoding, job_destination_import].compact
  end

  def optimizer_running?
    job_optimizer.present? && job_optimizer.failed_at.nil?
  end

  def destination_import_running?
    job_destination_import.present? && job_destination_import.failed_at.nil?
  end

  # Job that must block mutating operations (customer-wide, or scoped to a planning for optimizer).
  def blocking_job(planning_id: nil)
    return job_destination_import if destination_import_running?
    return job_optimizer if planning_id ? Job.on_planning(job_optimizer, planning_id) : optimizer_running?

    nil
  end

  def last_failed_optimizer_job(planning_id = nil)
    entry = (last_async_jobs || {})['optimizer']
    return unless entry.is_a?(Hash) && entry['status'] == 'failed'
    return if entry['dismissed']
    return if planning_id && entry['planning_id'] && entry['planning_id'].to_i != planning_id.to_i

    entry
  end

  def last_failed_destination_import_job
    entry = (last_async_jobs || {})['destination_import']
    return unless entry.is_a?(Hash) && entry['status'] == 'failed'
    return if entry['dismissed']

    entry
  end

  def self.dismiss_last_async_job!(customer_id, job_id)
    customer = find_by(id: customer_id)
    return unless customer && job_id

    jobs = (customer.last_async_jobs || {}).dup
    changed = false
    jobs.each do |kind, entry|
      next unless entry.is_a?(Hash) && entry['id'].to_i == job_id.to_i
      next if entry['dismissed']

      jobs[kind] = entry.merge('dismissed' => true)
      changed = true
    end
    customer.update_column(:last_async_jobs, jobs) if changed
  end

  def remembered_async_jobs
    (last_async_jobs || {}).values.filter_map do |entry|
      next unless entry.is_a?(Hash)

      LastAsyncJob.new(
        id: (entry['id'] || entry[:id]).to_i,
        type: entry['type'] || entry[:type],
        status: entry['status'] || entry[:status],
        finished_at: entry['finished_at'] || entry[:finished_at]
      )
    end
  end

  def find_async_job(job_id)
    live_async_jobs.find { |job| job.id == job_id } ||
      remembered_async_jobs.find { |job| job.id == job_id }
  end

  def duplicate
    customer_id = self.custom_duplicate
    Customer.find(customer_id)
  end

  def custom_duplicate
    reseller_role_ids = Role.where(reseller_id: reseller_id).pluck(:id)
    fallback_role_id = reseller&.default_role_id
    fallback_role_id = nil if fallback_role_id.blank? || !reseller_role_ids.include?(fallback_role_id)

    self.transaction_without_selects do
      attributes = self.import_attributes.except('id', 'job_destination_geocoding_id', 'job_store_geocoding_id', 'job_optimizer_id', 'job_destination_import_id', 'last_async_jobs')
      attributes['name'] += " (#{I18n.l(Time.zone.now, format: :long)})"
      attributes['test'] = Planner::Application.config.customer_test_default
      attributes['ref'] = attributes['ref'] ? Time.new.to_i.to_s : nil

      customer_id = Customer.import([attributes], validate: false).ids.first

      new_deliverable_unit_attributes = self.deliverable_units.map{ |deliverable_unit| deliverable_unit.import_attributes.except('id').merge('customer_id'=> customer_id) }
      deliverable_unit_ids = DeliverableUnit.import_in_batches(new_deliverable_unit_attributes, validate: false)
      deliverable_unit_ids_map = Hash[self.deliverable_units.map(&:id).zip(deliverable_unit_ids)]
      remap_units = ->(h) { (h || {}).filter_map { |k, v| (id = deliverable_unit_ids_map[k.to_i]) && [id, v] }.to_h }

      new_vehicle_attributes = self.vehicles.map{ |vehicle| vehicle.import_attributes.except('id', 'driver_token').merge('customer_id'=> customer_id, 'skip_duplication_callbacks'=> true) }
      new_vehicles = new_vehicle_attributes.map{ |vehicle_attrs| Vehicle.new(vehicle_attrs) }
      new_vehicles.each { |vehicle|
        vehicle.capacities = remap_units.call(vehicle.capacities)
        vehicle.reset_driver_token
      }
      vehicle_ids = Vehicle.import_in_batches(new_vehicles.map(&:import_attributes), validate: false)
      vehicle_ids_map = Hash[self.vehicles.map(&:id).zip(vehicle_ids)]

      new_store_attributes = self.stores.map{ |store| store.import_attributes.except('id').merge('customer_id'=> customer_id) }
      store_ids = Store.import_in_batches(new_store_attributes, validate: false)
      store_ids_map = Hash[self.stores.map(&:id).zip(store_ids)]

      old_store_reloads = self.stores.flat_map{ |store| store.store_reloads }
      new_store_reload_attributes = old_store_reloads.map{ |store_reload| store_reload.import_attributes.except('id').merge('store_id'=> store_ids_map[store_reload.store_id]) }
      store_reload_ids = StoreReload.import_in_batches(new_store_reload_attributes, validate: false)
      store_reload_ids_map = Hash[old_store_reloads.map(&:id).zip(store_reload_ids)]

      new_destination_attributes = self.destinations.map{ |destination| destination.import_attributes.except('id').merge('customer_id'=> customer_id) }
      destination_ids = Destination.import_in_batches(new_destination_attributes, validate: false)
      destination_ids_map = Hash[self.destinations.map(&:id).zip(destination_ids)]

      old_visits = self.destinations.flat_map{ |destination| destination.visits.to_a }
      new_visit_attributes = old_visits.map{ |visit| visit.import_attributes.except('id') }
      new_visit_attributes.each { |visit|
        visit['destination_id'] = destination_ids_map[visit['destination_id']]
        visit['pickups'] = remap_units.call(visit['pickups'])
        visit['deliveries'] = remap_units.call(visit['deliveries'])
      }
      visit_ids = Visit.import_in_batches(new_visit_attributes, validate: false)
      visit_ids_map = Hash[old_visits.map(&:id).zip(visit_ids)]

      new_custom_attribute_attributes = self.custom_attributes.map{ |custom_attribute| custom_attribute.import_attributes.except('id').merge('customer_id'=> customer_id) }
      CustomAttribute.import_in_batches(new_custom_attribute_attributes, validate: false)

      new_messaging_log_attributes = self.messaging_logs.map{ |messaging_log| messaging_log.import_attributes.except('id').merge('customer_id'=> customer_id) }
      MessagingLog.import_in_batches(new_messaging_log_attributes, validate: false)

      new_vehicle_usage_set_attributes = self.vehicle_usage_sets.map{ |vehicle_usage_set| vehicle_usage_set.import_attributes.except('id') }
      new_vehicle_usage_set_attributes.each { |vehicle_usage_set|
        vehicle_usage_set['customer_id'] = customer_id
        vehicle_usage_set['store_start_id'] = store_ids_map[vehicle_usage_set['store_start_id']]
        vehicle_usage_set['store_stop_id'] = store_ids_map[vehicle_usage_set['store_stop_id']]
        vehicle_usage_set['store_rest_id'] = store_ids_map[vehicle_usage_set['store_rest_id']]
      }
      vehicle_usage_set_ids = VehicleUsageSet.import_in_batches(new_vehicle_usage_set_attributes, validate: false)
      vehicle_usage_set_ids_map = Hash[self.vehicle_usage_sets.map(&:id).zip(vehicle_usage_set_ids)]

      new_planning_attributes = self.plannings.map{ |planning| planning.import_attributes.except('id') }
      new_planning_attributes.each { |planning|
        planning['customer_id'] = customer_id
        planning['vehicle_usage_set_id'] = vehicle_usage_set_ids_map[planning['vehicle_usage_set_id']]
      }
      planning_ids = Planning.import_in_batches(new_planning_attributes, validate: false)
      planning_ids_map = Hash[self.plannings.map(&:id).zip(planning_ids)]

      new_zoning_attributes = self.zonings.map{ |zoning| zoning.import_attributes.except('id').merge('customer_id'=> customer_id) }
      zoning_ids = Zoning.import_in_batches(new_zoning_attributes, validate: false)
      zoning_ids_map = Hash[self.zonings.map(&:id).zip(zoning_ids)]

      new_zone_attributes = self.zonings.flat_map{ |zoning| zoning.zones.map{ |zone| zone.import_attributes.except('id') } }
      new_zone_attributes.each { |zone|
        zone['zoning_id'] = zoning_ids_map[zone['zoning_id']]
        zone['vehicle_id'] = vehicle_ids_map[zone['vehicle_id']]
      }
      Zone.import_in_batches(new_zone_attributes, validate: false)

      new_stop_relation_attributes = self.stops_relations.map{ |stop_relation| stop_relation.import_attributes.except('id').merge('customer_id'=> customer_id, 'current_id'=> visit_ids_map[stop_relation.current_id], 'successor_id'=> visit_ids_map[stop_relation.successor_id]) }
      StopsRelation.import_in_batches(new_stop_relation_attributes, validate: false)

      new_tag_attributes = self.tags.map{ |tag| tag.import_attributes.except('id').merge('customer_id'=> customer_id) }
      tag_ids = Tag.import_in_batches(new_tag_attributes, validate: false)
      tag_ids_map = Hash[self.tags.map(&:id).zip(tag_ids)]

      new_tag_destination_attributes = self.destinations.select{ |destination| destination_ids_map[destination.id] }.flat_map{ |destination|
        destination.tags.map{ |tag|
          { 'tag_id'=> tag_ids_map[tag.id], 'destination_id'=> destination_ids_map[destination.id] }
        }
      }
      TagDestination.import_in_batches(new_tag_destination_attributes, validate: false) if new_tag_destination_attributes.any?

      new_tag_visits_attributes = old_visits.flat_map{ |visit|
        visit.tags.map{ |tag|
          {'tag_id'=> tag_ids_map[tag.id], 'visit_id'=> visit_ids_map[visit.id] }
        }
      }
      TagVisit.import_in_batches(new_tag_visits_attributes, validate: false) if new_tag_visits_attributes.any?

      new_tag_planning_attributes = self.plannings.select{ |planning| planning_ids_map[planning.id] }.flat_map{ |planning|
        planning.tags.map{ |tag|
          { 'tag_id'=> tag_ids_map[tag.id], 'planning_id'=> planning_ids_map[planning.id] }
        }
      }
      TagPlanning.import_in_batches(new_tag_planning_attributes, validate: false) if new_tag_planning_attributes.any?

      new_tag_vehicle_attributes = self.vehicles.select{ |vehicle| vehicle_ids_map[vehicle.id] }.flat_map{ |vehicle|
        vehicle.tags.map{ |tag|
          { 'tag_id'=> tag_ids_map[tag.id], 'vehicle_id'=> vehicle_ids_map[vehicle.id] }
        }
      }
      TagVehicle.import_in_batches(new_tag_vehicle_attributes, validate: false) if new_tag_vehicle_attributes.any?

      unless self.exclude_users
        new_user_attributes = self.users.map{ |user|
          attrs = user.import_attributes.except('encrypted_password', 'id', 'role_id').merge('customer_id' => customer_id)
          role_id = role_id_for_duplicated_user(user, reseller_role_ids, fallback_role_id)
          attrs['role_id'] = role_id if role_id
          attrs
        }
        new_users = new_user_attributes.map do |user|
          new_user = User.new(user)
          new_user.api_key_random
          new_user.email = I18n.l(Time.zone.now, format: '%Y%m%d%H%M%S') + '_' + new_user.email
          new_user.password = Devise.friendly_token

          # --------------------------
          #  Clean devise operations
          # --------------------------
          new_user.confirmed_at = nil
          new_user.confirmation_token = nil
          new_user.confirmation_sent_at = nil
          new_user.reset_password_token = nil
          new_user.reset_password_sent_at = nil
          new_user.sign_in_count = 0
          new_user.current_sign_in_at = nil
          new_user.last_sign_in_at = nil
          new_user.current_sign_in_ip = nil
          new_user.last_sign_in_ip = nil
          new_user.generate_confirmation_token
          new_user
        end
        User.import_in_batches(new_users, validate: false)
      end

      vehicle_usages = []
      new_vehicle_usage_attributes = []
      self.vehicle_usage_sets.each do |vehicle_usage_set|
        usages = vehicle_usage_set.vehicle_usages.sort_by(&:id)
        indices = usages.map{ |vu| vu.read_attribute(:index) }
        reassign_index = indices.any?(&:nil?) || indices.uniq.size != indices.size

        usages.each_with_index do |vehicle_usage, position|
          attrs = vehicle_usage.import_attributes.except('id')
          attrs['vehicle_usage_set_id'] = vehicle_usage_set_ids_map[attrs['vehicle_usage_set_id']]
          attrs['vehicle_id'] = vehicle_ids_map[attrs['vehicle_id']]
          attrs['store_start_id'] = store_ids_map[attrs['store_start_id']]
          attrs['store_stop_id'] = store_ids_map[attrs['store_stop_id']]
          attrs['store_rest_id'] = store_ids_map[attrs['store_rest_id']]
          attrs['index'] = position if reassign_index
          vehicle_usages << vehicle_usage
          new_vehicle_usage_attributes << attrs
        end
      end
      vehicle_usage_ids = VehicleUsage.import_in_batches(new_vehicle_usage_attributes, validate: false)
      vehicle_usage_ids_map = Hash[vehicle_usages.map(&:id).zip(vehicle_usage_ids)]

      new_tag_vehicle_usage_attributes = vehicle_usages.select{ |vehicle_usage| vehicle_usage_ids_map[vehicle_usage.id] }.flat_map{ |vehicle_usage|
        vehicle_usage.tags.map{ |tag|
          { 'tag_id'=> tag_ids_map[tag.id], 'vehicle_usage_id'=> vehicle_usage_ids_map[vehicle_usage.id] }
        }
      }
      TagVehicleUsage.import_in_batches(new_tag_vehicle_usage_attributes, validate: false) if new_tag_vehicle_usage_attributes.any?

      old_route_data = self.plannings.flat_map{ |planning|
        planning.routes.flat_map{ |route|
          route.stops.select{ |stop| stop.is_a?(StopStore) }.map{ |stop| stop.route_data } +
            [route.route_data, route.start_route_data, route.stop_route_data].map{ |route_data| route_data }
        }
      }
      new_route_data_attributes = old_route_data.map{ |route_data| (route_data || RouteData.new).import_attributes.except('id', 'route_id') }
      new_route_data_attributes.each { |route_data|
        route_data['pickups'] = remap_units.call(route_data['pickups'])
        route_data['deliveries'] = remap_units.call(route_data['deliveries'])
      }
      route_data_ids = RouteData.import_in_batches(new_route_data_attributes, validate: false)
      route_data_ids_map = Hash[old_route_data.map(&:id).zip(route_data_ids)]

      old_routes = self.plannings.flat_map{ |planning| planning.routes }
      new_route_attributes = old_routes.map{ |route| route.import_attributes.except('id') }
      new_route_attributes.each { |route|
        route['planning_id'] = planning_ids_map[route['planning_id']]
        route['vehicle_usage_id'] = vehicle_usage_ids_map[route['vehicle_usage_id']]
        route['route_data_id'] = route_data_ids_map[route['route_data_id']]
        route['start_route_data_id'] = route_data_ids_map[route['start_route_data_id']]
        route['stop_route_data_id'] = route_data_ids_map[route['stop_route_data_id']]
      }
      route_ids = Route.import_in_batches(new_route_attributes, validate: false)
      route_ids_map = Hash[old_routes.map(&:id).zip(route_ids)]

      old_stops = old_routes.flat_map{ |route| route.stops }
      new_stop_attributes = old_stops.map{ |stop| stop.import_attributes.except('id') }
      new_stop_attributes.each { |stop|
        stop['route_id'] = route_ids_map[stop['route_id']]
        stop['store_id'] = store_ids_map[stop['store_id']]
        stop['visit_id'] = visit_ids_map[stop['visit_id']]
        stop['store_reload_id'] = store_reload_ids_map[stop['store_reload_id']]
        stop['route_data_id'] = route_data_ids_map[stop['route_data_id']]
        stop['loads'] = remap_units.call(stop['loads'])
      }
      stop_ids = Stop.import_in_batches(new_stop_attributes, validate: false)
      stop_ids_map = Hash[old_stops.map(&:id).zip(stop_ids)]

      new_route_geojson_attributes = old_routes.map{ |route|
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

      new_planning_zonings_attributes = self.plannings.flat_map { |planning|
        planning.zonings.map{ |zoning| {'planning_id'=> planning_ids_map[planning.id], 'zoning_id'=> zoning_ids_map[zoning.id]} }
      }
      PlanningsZoning.import_in_batches(new_planning_zonings_attributes, validate: false) if new_planning_zonings_attributes.any?

      new_store_reload_vehicle_usage_set_attributes = old_store_reloads.flat_map { |store_reload|
        store_reload.vehicle_usage_sets.map{ |vehicle_usage_set| {'store_reload_id'=> store_reload_ids_map[store_reload.id], 'vehicle_usage_set_id'=> vehicle_usage_set_ids_map[vehicle_usage_set.id]} }
      }
      StoreReloadVehicleUsageSet.import_in_batches(new_store_reload_vehicle_usage_set_attributes, validate: false) if new_store_reload_vehicle_usage_set_attributes.any?

      new_store_reload_vehicle_usage_attributes = old_store_reloads.flat_map { |store_reload|
        store_reload.vehicle_usages.map{ |vehicle_usage|
          new_vehicle_usage_id = vehicle_usage_ids_map[vehicle_usage.id]
          new_store_reload_id = store_reload_ids_map[store_reload.id]
          next if new_vehicle_usage_id.blank? || new_store_reload_id.blank?

          {'store_reload_id'=> new_store_reload_id, 'vehicle_usage_id'=> new_vehicle_usage_id}
        }.compact
      }
      StoreReloadVehicleUsage.import_in_batches(new_store_reload_vehicle_usage_attributes, validate: false) if new_store_reload_vehicle_usage_attributes.any?

      old_operations = association(:operations).loaded? ? operations.to_a : []
      new_operation_attributes = old_operations.map { |operation|
        attrs = operation.import_attributes.except('id', 'demo_job_id')
        attrs['customer_id'] = customer_id
        attrs['planning_id'] = planning_ids_map[attrs['planning_id']]
        attrs
      }
      operation_ids = Operation.import_in_batches(new_operation_attributes, validate: false)
      operation_ids_map = Hash[old_operations.map(&:id).zip(operation_ids)]

      old_operation_routes = old_operations.flat_map { |operation| operation.operation_routes.to_a }
      new_operation_route_attributes = old_operation_routes.map { |operation_route|
        attrs = operation_route.import_attributes.except('id')
        attrs['operation_id'] = operation_ids_map[attrs['operation_id']]
        attrs['route_id'] = route_ids_map[attrs['route_id']]
        attrs['vehicle_usage_id'] = vehicle_usage_ids_map[attrs['vehicle_usage_id']]
        attrs['vehicle_id'] = vehicle_ids_map[attrs['vehicle_id']]
        attrs
      }
      operation_route_ids = OperationRoute.import_in_batches(new_operation_route_attributes, validate: false)
      operation_route_ids_map = Hash[old_operation_routes.map(&:id).zip(operation_route_ids)]

      old_operation_stops = old_operation_routes.flat_map { |operation_route| operation_route.operation_stops.to_a }
      new_operation_stop_attributes = old_operation_stops.map { |operation_stop|
        attrs = operation_stop.import_attributes.except('id')
        attrs['operation_route_id'] = operation_route_ids_map[attrs['operation_route_id']]
        attrs['stop_id'] = stop_ids_map[attrs['stop_id']]
        attrs['visit_id'] = visit_ids_map[attrs['visit_id']]
        attrs['destination_id'] = destination_ids_map[attrs['destination_id']]
        attrs['store_id'] = store_ids_map[attrs['store_id']]
        attrs['store_reload_id'] = store_reload_ids_map[attrs['store_reload_id']]
        attrs
      }
      operation_stop_ids = OperationStop.import_in_batches(new_operation_stop_attributes, validate: false)
      operation_stop_ids_map = Hash[old_operation_stops.map(&:id).zip(operation_stop_ids)]

      new_operation_stop_status_event_attributes = old_operation_stops.flat_map { |operation_stop|
        operation_stop.operation_stop_status_events.map { |event|
          attrs = event.import_attributes.except('id')
          attrs['operation_stop_id'] = operation_stop_ids_map[operation_stop.id]
          attrs
        }
      }
      OperationStopStatusEvent.import_in_batches(new_operation_stop_status_event_attributes, validate: false) if new_operation_stop_status_event_attributes.any?

      old_vehicle_positions = old_operation_routes.flat_map { |operation_route| operation_route.vehicle_positions.to_a }
      new_vehicle_position_attributes = old_vehicle_positions.map { |position|
        attrs = position.import_attributes.except('id')
        attrs['customer_id'] = customer_id
        attrs['vehicle_id'] = vehicle_ids_map[attrs['vehicle_id']]
        attrs['operation_id'] = operation_ids_map[attrs['operation_id']]
        attrs['operation_route_id'] = operation_route_ids_map[attrs['operation_route_id']]
        attrs
      }
      VehiclePosition.import_in_batches(new_vehicle_position_attributes, validate: false) if new_vehicle_position_attributes.any?

      new_operation_delivery_tracking_attributes = old_operations.flat_map { |operation|
        operation.operation_delivery_trackings.map { |tracking|
          attrs = tracking.import_attributes.except('id')
          attrs['operation_id'] = operation_ids_map[operation.id]
          attrs['destination_id'] = destination_ids_map[attrs['destination_id']] || attrs['destination_id']
          attrs['token'] = SecureRandom.urlsafe_base64(24)
          attrs
        }
      }
      OperationDeliveryTracking.import_in_batches(new_operation_delivery_tracking_attributes, validate: false) if new_operation_delivery_tracking_attributes.any?

      customer_id
    end
  end

  def assign_device
    @device = Device.new(self)
  end

  def devices
    if self[:devices].respond_to?('deep_symbolize_keys!')
      self[:devices].deep_symbolize_keys!
    else
      self[:devices]
    end
  end

  # Customer override wins; otherwise reseller default driver role.
  def effective_default_driver_role
    return default_driver_role if default_driver_role_id.present? && default_driver_role&.reseller_id == reseller_id

    reseller&.default_driver_role
  end

  def default_position
    store = stores.find{ |s| !s.lat.nil? && !s.lng.nil? }
    # store ? [store.lat, store.lng] : [I18n.t('stores.default.lat'), I18n.t('stores.default.lng')]
    {lat: store ? store.lat : I18n.t('stores.default.lat'), lng: store ? store.lng : I18n.t('stores.default.lng')}
  end

  def delete_destinations(ids)
    visit_ids = Visit.where(destination_id: ids).pluck(:id)
    route_ids = route_ids_for_visits(visit_ids)
    destinations.where(id: ids).delete_all
    self.reload
    reindex_routes(route_ids: route_ids)
    refresh_destination_counters!
  end

  def delete_all_destinations
    # unscope(:order): Stop default_scope order(:index) breaks DISTINCT on PG
    route_ids = Route.for_customer_id(id).joins(:stops).unscope(:order).distinct.pluck('routes.id')
    destinations.delete_all
    self.reload
    reindex_routes(route_ids: route_ids)
    refresh_destination_counters!
  end

  def delete_visits(ids)
    route_ids = route_ids_for_visits(ids)
    Visit.joins(:destination).where(destinations: { customer_id: id }, id: ids).delete_all
    reload
    reindex_routes(route_ids: route_ids)
    refresh_visit_counters!
  end

  def delete_all_visits(destination_ids: nil)
    scope = Visit.joins(:destination).where(destinations: { customer_id: id })
    scope = scope.where(destination_id: destination_ids) if destination_ids.present?
    route_ids = route_ids_for_visits(scope.pluck(:id))
    scope.delete_all
    reload
    reindex_routes(route_ids: route_ids)
    refresh_visit_counters!
  end

  def delete_all_plannings
    planning_ids = plannings.pluck(:id)
    route_ids = Route.where(planning_id: planning_ids).pluck(:id)

    RouteGeojson.where(route_id: route_ids).delete_all if route_ids.any?
    Stop.where(route_id: route_ids).delete_all if route_ids.any?
    Planning.where(customer_id: id).destroy_all
  end

  def is_editable?
    destinations_count <= Planner::Application.config.max_destinations_editable
  end

  def max_vehicles
    @max_vehicles ||= vehicles.size
  end

  def max_vehicles=(max)
    unless max.blank?
      @max_vehicles = Integer(max.to_s, 10)
    end
  rescue ArgumentError
    @invalid_max_vehicle = true
  end

  def default_max_plannings
    [Rails.configuration.max_plannings, max_plannings || Rails.configuration.max_plannings_default].compact.min
  end

  def too_many_plannings?
    default_max_plannings && default_max_plannings <= plannings_count
  end

  # Recompute counter caches (and visits_count, which is maintained by Visit callbacks).
  def refresh_counters!
    Customer.reset_counters(id, :plannings, :destinations, :vehicles)
    update_column(
      :visits_count,
      Visit.joins(:destination).where(destinations: { customer_id: id }).count
    )
    reload
  end

  def default_max_zonings
    [Rails.configuration.max_zonings, max_zonings || Rails.configuration.max_zonings_default].compact.min
  end

  def too_many_zonings?
    default_max_zonings && default_max_zonings <= self.zonings.count
  end

  def default_max_destinations
    [Rails.configuration.max_destinations, max_destinations || Rails.configuration.max_destinations_default].compact.min
  end

  def too_many_destinations?
    default_max_destinations && default_max_destinations <= self.destinations_count
  end

  def default_max_vehicle_usage_sets
    [Rails.configuration.max_vehicle_usage_sets, max_vehicle_usage_sets || Rails.configuration.max_vehicle_usage_sets_default].compact.min
  end

  def too_many_vehicle_usage_sets?
    default_max_vehicle_usage_sets && default_max_vehicle_usage_sets <= self.vehicle_usage_sets.count
  end

  def stores_by_distance(position, n, vehicle_usage = nil, &matrix_progress)
    starts = [[position.lat, position.lng]]
    dests = self.stores.select{ |store| !store.lat.nil? && !store.lng.nil? }.collect{ |store| [store.lat, store.lng] }
    r = (vehicle_usage && vehicle_usage.vehicle.default_router) || router
    d = (vehicle_usage && vehicle_usage.vehicle.default_router_dimension) || router_dimension
    options = (vehicle_usage && vehicle_usage.vehicle.default_router_options || router_options).symbolize_keys
    options[:geometry] = false
    options[:speed_multiplier] = (vehicle_usage && vehicle_usage.vehicle.default_speed_multiplier) || speed_multiplier || 1

    distances = r.matrix(starts, dests, :distance, options, &matrix_progress)[0]
    stores.select{ |store, distance| !distance.nil? }.zip(distances).sort_by{ |store, distance|
      distance
    }[0..[n, stores.size].min - 1].collect{ |store, distance| store }
  end

  def destinations_inside_time_distance(position, distance, time, vehicle_usage = nil, &matrix_progress)
    starts = [[position.lat, position.lng]]
    dest_with_pos = self.destinations.select{ |d| !d.lat.nil? && !d.lng.nil? }
    dests = dest_with_pos.collect{ |d| [d.lat, d.lng] }
    r = (vehicle_usage && vehicle_usage.vehicle.default_router) || router
    d = (vehicle_usage && vehicle_usage.vehicle.default_router_dimension) || router_dimension
    options = (vehicle_usage && vehicle_usage.vehicle.default_router_options || router_options).symbolize_keys
    options[:geometry] = false
    options[:speed_multiplier] = (vehicle_usage && vehicle_usage.vehicle.default_speed_multiplier) || speed_multiplier || 1

    distances = !distance.nil? && r.distance? ? r.matrix(starts, dests, :distance, options, &matrix_progress)[0] : []
    times = !time.nil? && r.time? ? r.matrix(starts, dests, :time, options, &matrix_progress)[0] : []
    dest_with_pos.zip(distances, times).select{ |dest, dist, t|
      (!dist || dist[0] <= distance) && (!t || t[0] <= time)
    }.collect{ |dest, d, t| dest }
  end

  # Truncated company / account name used as SMS From placeholder and default.
  def default_sms_sender_name
    (company_name.presence || name).to_s.strip[0, 11]
  end

  # Custom sms_sender_name if set, otherwise default_sms_sender_name.
  def effective_sms_sender_name
    sms_sender_name.presence || default_sms_sender_name
  end

  private

  def refresh_visit_counters!
    # update_all: destinations_count/visits_count may be counter_cache readonly via update_columns.
    self.class.where(id: id).update_all(
      visits_count: Visit.joins(:destination).where(destinations: { customer_id: id }).count
    )
  end

  def refresh_destination_counters!
    self.class.where(id: id).update_all(
      destinations_count: Destination.where(customer_id: id).count,
      visits_count: Visit.joins(:destination).where(destinations: { customer_id: id }).count
    )
  end

  def route_ids_for_visits(visit_ids)
    return [] if visit_ids.blank?

    Stop.where(visit_id: visit_ids).unscope(:order).distinct.pluck(:route_id)
  end

  # After bulk visit/destination SQL deletes: renumber remaining stop indices on
  # affected routes only (not every planning), mark routes with geojson outdated,
  # and refresh route_data counters. Avoids Planning#save! autosave of the whole graph.
  def reindex_routes(route_ids: nil)
    return if route_ids&.empty?

    scope = Route.for_customer_id(id)
    scope = scope.where(id: route_ids) if route_ids
    ids = scope.unscope(:includes).pluck(:id)
    return if ids.empty?

    Stop.connection.execute(Stop.sanitize_sql_array([<<~SQL.squish, ids]))
      WITH ranked AS (
        SELECT id, ROW_NUMBER() OVER (PARTITION BY route_id ORDER BY index, id) AS new_index
        FROM stops
        WHERE route_id IN (?)
      )
      UPDATE stops
      SET index = ranked.new_index
      FROM ranked
      WHERE stops.id = ranked.id
        AND stops.index IS DISTINCT FROM ranked.new_index
    SQL

    # Bulk counters + outdated (no per-route AR load of stops/geojson).
    Route.connection.execute(Route.sanitize_sql_array([<<~SQL.squish, ids]))
      UPDATE route_data
      SET stops_size = counts.cnt,
          size_active = counts.active_cnt
      FROM (
        SELECT r.route_data_id AS id,
               COUNT(s.id) AS cnt,
               COUNT(s.id) FILTER (WHERE s.active) AS active_cnt
        FROM routes r
        LEFT JOIN stops s ON s.route_id = r.id
        WHERE r.id IN (?)
          AND r.route_data_id IS NOT NULL
        GROUP BY r.route_data_id
      ) counts
      WHERE route_data.id = counts.id
    SQL

    # Skip only when route_geojson exists with both arrays empty (same as
    # geojson_points/tracks.try(&:empty?)); clear optimized_at like Route#outdated=.
    Route.connection.execute(Route.sanitize_sql_array([<<~SQL.squish, ids]))
      UPDATE routes
      SET outdated = TRUE,
          optimized_at = CASE WHEN vehicle_usage_id IS NOT NULL THEN NULL ELSE optimized_at END
      WHERE id IN (?)
        AND NOT EXISTS (
          SELECT 1
          FROM route_geojsons rg
          WHERE rg.route_id = routes.id
            AND (rg.points IS NULL OR rg.points = '[]'::jsonb)
            AND (rg.tracks IS NULL OR rg.tracks = '[]'::jsonb)
        )
    SQL
  end

  def devices_update_vehicles
    # Remove device association on vehicles if devices credentials have changed
    vehicles_with_devices = self.vehicles.select(&:devices)
    Planner::Application.config.devices.to_h.each{ |device_name, device_object|
      next unless device_object.respond_to?('definition')

      device_definition = device_object.definition
      next if !device_definition.dig(:forms, :settings) || !device_definition.dig(:forms, :vehicle)

      if send("#{device_name}_changed?")
        device_definition.dig(:forms, :vehicle).keys.each{ |key|
          vehicles_with_devices.each{ |vehicle|
            vehicle.devices = vehicle.devices.merge(key => nil)
          }
        }
      end
    }
  end

  Planner::Application.config.devices.to_h.each{ |device_name, device_object|
    if device_object.respond_to?('definition')
      device_definition = device_object.definition
      if device_definition.key?(:forms) && device_definition[:forms].key?(:settings)

        define_method("#{device_name}_changed?") do
          before = self.changed.include?('devices') ? self.changes[:devices].first : nil
          after = self.changed.include?('devices') ? self.changes[:devices].second : nil

          if self.changed.include?('devices') && !before.nil? && !after.nil?
            if after.include?(device_name) && before.include?(device_name)
              device_definition[:forms][:settings].keys.each{ |key|
                return true if after[device_name][key] != before[device_name][key] || after[device_name][:enable] != before[device_name][:enable]
              }
            end
          end

          false
        end

      end
    end
  }

  def assign_defaults
    self.default_country ||= I18n.t('customers.default.country')
    self.enable_references ||= Planner::Application.config.enable_references
    reseller&.apply_defaults_to_customer(self)
  end

  def create_default_store
    stores.create(
      name: I18n.t('stores.default.name'),
      city: I18n.t('stores.default.city'),
      lat: Float(I18n.t('stores.default.lat')),
      lng: Float(I18n.t('stores.default.lng'))
    )
  end

  def create_default_vehicle_usage_set
    vehicle_usage_sets.create(
      name: I18n.t('vehicle_usage_sets.default.name'),
      store_start: stores[0],
      store_stop: stores[0]
    )
  end

  def update_outdated
    if optimization_force_start_changed? || visit_duration_changed? || destination_duration_changed? || map_marker_defaults_changed? || store_reload_duration_changed? || router_id_changed? || router_dimension_changed? || router_options_changed? || speed_multiplier_changed? || enable_strict_within_timewindows_changed? || @deliverable_units_updated
      plannings.each { |planning|
        planning.routes.each { |route|
          route.outdated = true
        }
      }
    end
  end

  def update_deliverable_units_track(_deliverable_unit)
    @deliverable_units_updated = true
  end

  def map_marker_defaults_changed?
    MAP_ICON_ATTRIBUTES.any? { |attribute| public_send("#{attribute}_changed?") }
  end

  def update_max_vehicles
    if max_vehicles != vehicles.size
      if vehicles.size < max_vehicles
        # Add new
        (max_vehicles - vehicles.size).times{ |_i|
          vehicles.build(name: I18n.t('vehicles.default_name', n: vehicles.size + 1))
        }
      elsif vehicles.size > max_vehicles
        # Delete
        (vehicles.size - max_vehicles).times{ |_i|
          vehicle = vehicles[vehicles.size - 1]
          vehicles.destroy(vehicle)
        }
      end
      @max_vehicles = vehicles.size
    end
  end

  def sanitize_print_header
    self.print_header = Sanitize.fragment(print_header, Sanitize::Config::RELAXED)
  end

  def nilify_router_options_blanks
    true_options = router.options.select { |_, v| v == true }.keys
    write_attribute :router_options, self.router_options.delete_if { |k, v| v.to_s.empty? || true_options.exclude?(k) }
  end

  def destroy_disable_vehicle_usage_sets_validation
    vehicle_usage_sets.each{ |vehicle_usage_set|
      def vehicle_usage_set.destroy_vehicle_usage_set
        # Avoid validation of at least one vehicle_usage_set by customer
      end
    }
  end

  def check_router_options_format
    self.router_options.each do |k, v|
      if k == 'distance' || k == 'weight' || k == 'weight_per_axle' || k == 'height' || k == 'width' || k == 'length' || k == 'max_walk_distance'
        self.router_options[k] = Customer.to_delocalized_decimal(v) if v.is_a?(String)
      end
    end
  end

  def validate_plannings_count
    if self.default_max_plannings && self.default_max_plannings < self.plannings.count
      errors.add(:max_plannings, I18n.t('activerecord.errors.models.customer.attributes.plannings.over_max_limit'))
      false
    end
  end

  def validate_zonings_count
    if self.default_max_zonings && self.default_max_zonings < self.zonings.count
      errors.add(:max_zonings, I18n.t('activerecord.errors.models.customer.attributes.zonings.over_max_limit'))
      false
    end
  end

  def validate_destinations_count
    if self.default_max_destinations && self.default_max_destinations < self.destinations_count
      errors.add(:max_destinations, I18n.t('activerecord.errors.models.customer.attributes.destinations.over_max_limit'))
      false
    end
  end

  def validate_vehicle_usage_sets_count
    if self.default_max_vehicle_usage_sets && self.default_max_vehicle_usage_sets < self.vehicle_usage_sets.count
      errors.add(:max_vehicle_usage_sets, I18n.t('activerecord.errors.models.customer.attributes.vehicle_usage_sets.over_max_limit'))
      false
    end
  end

  def validate_optimization_dicho_minimum_service_size
    return unless optimization_dicho_minimum_service_size.present? && optimization_max_split_size.present?

    if optimization_dicho_minimum_service_size > optimization_max_split_size
      errors.add(:optimization_dicho_minimum_service_size, I18n.t('activerecord.errors.models.customer.attributes.optimization_dicho_minimum_service_size.must_be_less_than_max_split_size'))
    end
  end

  def validate_optimization_times
    optimization_minimal_time = self.optimization_minimal_time || Planner::Application.config.optimize_minimal_time
    optimization_time = self.optimization_time || Planner::Application.config.optimize_time

    if optimization_minimal_time && optimization_time && optimization_time < optimization_minimal_time
      errors.add(:optimization_time, I18n.t('activerecord.errors.models.optimization_time.must_be_greater_than_minimal_time'))
      false
    end
  end

  def router_belong_to_profile
    return true if profile && profile.routers.exists?(router_id)
    errors.add(:router, I18n.t('activerecord.errors.models.router.unauthorized'))
    false
  end

  def default_driver_role_belongs_to_reseller
    return if default_driver_role_id.blank?
    return if default_driver_role&.reseller_id == reseller_id

    errors.add(:default_driver_role_id, :invalid)
  end

  def role_id_for_duplicated_user(user, reseller_role_ids, fallback_role_id)
    if user.role_id.present? && reseller_role_ids.include?(user.role_id)
      user.role_id
    else
      fallback_role_id
    end
  end
end
