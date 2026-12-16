# frozen_string_literal: true

class OperationStop < ApplicationRecord
  KINDS = %w[visit rest store].freeze
  SYNC_STATES = %w[active orphaned cancelled].freeze
  # Terminal field statuses already used by the planning stop catalog.
  TREATED_STATUSES = %w[delivered finished rejected undelivered exception].freeze
  DELIVERY_NOTE_STATUSES = %w[delivered exception].freeze

  belongs_to :operation_route
  belongs_to :stop, optional: true
  belongs_to :visit, optional: true
  belongs_to :destination, optional: true
  belongs_to :store, optional: true
  belongs_to :store_reload, optional: true
  has_many :operation_stop_status_events, dependent: :delete_all
  has_many_attached :photos
  has_one_attached :signature
  include ProofAttachments
  include TypedAttribute
  typed_attr :custom_attributes

  validates :kind, inclusion: { in: KINDS }
  validates :sync_state, inclusion: { in: SYNC_STATES }
  validates :index, presence: true
  validate :visit_snapshot_present, if: -> { kind == 'visit' }

  scope :active_sync, -> { where(sync_state: 'active') }
  scope :executable, -> { active_sync.where(active: true) }
  scope :delivery_note_exportable, -> {
    where(kind: 'visit').where('LOWER(COALESCE(status, \'\')) IN (?)', DELIVERY_NOTE_STATUSES)
  }
  scope :past_operations, -> {
    joins(operation_route: :operation).where(operations: { status: 'historized' })
  }
  scope :current_operations, -> {
    joins(operation_route: :operation).where(operations: { status: 'in_progress' })
  }
  scope :includes_delivery_tracking_context, -> {
    includes(:operation_stop_status_events, operation_route: [:operation, :vehicle_positions])
  }

  def self.visit_stops_for_destinations(operation, destination_ids)
    ids = Array(destination_ids).compact.map(&:to_i).uniq
    return none if ids.empty?

    # .executable already scopes stop sync_state + active; route sync is implied (orphaned routes orphan their stops).
    operation.operation_stops
             .executable
             .where(kind: 'visit')
             .where(
               'operation_stops.destination_id IN (:ids) OR (operation_stops.destination_snapshot->>\'id\')::int IN (:ids)',
               ids: ids
             )
             .joins(:operation_route)
             .includes_delivery_tracking_context
             .order(Arel.sql('operation_routes.index, operation_stops.index'))
  end

  def destination_identity
    destination_id.presence || destination_snapshot&.[]('id')&.to_i.presence
  end

  def self.for_destination(destination)
    linked_to_operation.where(destination_id: destination.id, visit_id: nil)
                       .order('operations.date DESC', :index)
  end

  def self.for_visit(visit)
    for_visits(visit.id)
  end

  def self.for_visits(visit_ids)
    ids = Array(visit_ids).compact
    return none if ids.empty?

    linked_to_operation.where(visit_id: ids).order('operations.date DESC', :index)
  end

  def self.linked_to_operation
    joins(operation_route: :operation)
      .includes(:operation_stop_status_events, operation_route: :operation)
      .with_attached_photos
      .with_attached_signature
  end

  def historized_operation?
    operation_route.operation.status == 'historized'
  end

  # Snapshot text search for board/API stop lookup. with_store adds store name (in-operation search).
  def self.matching_q(query, with_store: false)
    return all if query.blank?

    escaped = "%#{sanitize_sql_like(query.to_s.strip)}%"
    clauses = [
      "destination_snapshot->>'ref' ILIKE :q",
      "destination_snapshot->>'name' ILIKE :q",
      "destination_snapshot->>'street' ILIKE :q",
      "destination_snapshot->>'city' ILIKE :q",
      "visit_snapshot->>'ref' ILIKE :q"
    ]
    clauses << "store_snapshot->>'name' ILIKE :q" if with_store
    where(clauses.join(' OR '), q: escaped)
  end

  def self.search_by_destination_info(query: nil, from: nil, to: nil, destination_id: nil, customer_id: nil)
    rel = joins(operation_route: :operation)
    rel = rel.where(operations: { customer_id: customer_id }) if customer_id
    rel = rel.where(operations: { date: from..to }) if from && to
    rel = rel.where(destination_id: destination_id) if destination_id.present?
    rel.matching_q(query)
  end

  def visit?
    kind == 'visit'
  end

  def mark_sent!(channel)
    update_columns(last_sent_at: Time.current, last_sent_to: channel, updated_at: Time.current)
  end

  def clock_label(seconds)
    return if seconds.blank?

    total = seconds.to_i
    format('%<h>02d:%<m>02d', h: (total / 3600) % 24, m: (total % 3600) / 60)
  end

  def duration_label(seconds)
    return if seconds.blank?

    Time.at(seconds.to_i).utc.strftime('%H:%M:%S')
  end

  def time_windows_label
    visit = visit_snapshot || {}
    ranges = (1..2).filter_map { |index|
      start_at = clock_label(visit["time_window_start_#{index}"])
      end_at = clock_label(visit["time_window_end_#{index}"])
      next if start_at.blank? && end_at.blank?

      [start_at, end_at].compact.join(' – ')
    }
    ranges.join(' et ').presence
  end

  def destination_duration_label
    seconds = destination_snapshot&.[]('duration')
    if seconds.blank? && destination
      raw = destination.read_attribute_before_type_cast(:duration)
      seconds = raw if raw.is_a?(Numeric) || raw.to_s.match?(/\A\d+\z/)
    end
    duration_label(seconds)
  end

  def planned_at
    Operations::Snapshots.timestamp_on(operation_route.operation.date, stop_snapshot['time'])
  end
  alias planned_arrival_at planned_at

  def passage_time
    Operations::Snapshots.clock_on(operation_route.operation.date, stop_snapshot['time'])
  end
  alias planned_arrival_clock passage_time

  def service_duration_seconds
    raw = visit_snapshot&.[]('duration') ||
          destination_snapshot&.[]('duration') ||
          store_snapshot&.[]('duration')
    return 0 if raw.blank?

    raw.to_i
  end

  def planned_departure_at
    at = planned_arrival_at
    return if at.blank?

    at + service_duration_seconds.seconds
  end

  def planned_departure_clock
    clock_on_operation_day(planned_departure_at)
  end

  def actual_departure_at
    return unless treated?

    status_updated_at
  end

  def actual_arrival_at
    at = actual_departure_at
    return if at.blank?

    at - service_duration_seconds.seconds
  end

  def actual_arrival_clock
    clock_on_operation_day(actual_arrival_at)
  end

  def actual_departure_clock
    clock_on_operation_day(actual_departure_at)
  end

  FAILED_STATUSES = %w[rejected undelivered].freeze
  EXCEPTION_STATUSES = %w[exception].freeze
  DONE_STATUSES = %w[delivered finished].freeze
  CURRENT_STATUSES = %w[intransit atstore inprocessing].freeze
  LATE_AFTER_MINUTES = 5

  def treated?
    TREATED_STATUSES.include?(status.to_s.downcase)
  end

  def phase
    code = status.to_s.downcase
    return 'failed' if FAILED_STATUSES.include?(code)
    return 'exception' if EXCEPTION_STATUSES.include?(code)
    return 'delivered' if DONE_STATUSES.include?(code)
    return 'started' if code == 'started'
    return 'current' if CURRENT_STATUSES.include?(code)
    return 'late' if eta_late?

    'upcoming'
  end

  def status_label
    code = status.to_s.downcase
    return if code.blank?

    scope = case kind
            when 'rest' then 'plannings.edit.stop_rest_status'
            when 'store' then 'plannings.edit.stop_store_status'
            else 'plannings.edit.stop_status'
            end
    I18n.t("#{scope}.#{code}", default: I18n.t("plannings.edit.stop_status.#{code}", default: status))
  end

  # Plan deviation vs planned departure (service end), not arrival.
  # Prefer plan_deviation_minutes in new code; delay_minutes kept for board/JS dataset keys.
  def delay_minutes
    return unless treated?

    planned = planned_departure_at
    actual = actual_departure_at
    return if planned.blank? || actual.blank?

    ((actual - planned) / 60.0).round
  end
  alias plan_deviation_minutes delay_minutes

  # Lateness vs the closest visit time window in real minutes (not optimizer soft_upper_bound scoring).
  # Honours enable_strict_within_timewindows like planning (frozen on planning_snapshot).
  def time_window_delay_minutes
    return unless treated?

    arrival = seconds_from_operation_day(actual_arrival_at)
    return if arrival.blank?

    windows = visit_time_windows
    return if windows.empty?

    close_compare = strict_within_timewindows? ? arrival + service_duration_seconds : arrival
    _open, close = windows.min_by { |open, window_close|
      eval_time_window(open, window_close, arrival, close_compare).abs
    }
    return 0 if close.blank? || close_compare <= close

    ((close_compare - close) / 60.0).round
  end

  def actual_quantity(kind, unit_id)
    bag = actual_quantities.is_a?(Hash) ? actual_quantities[kind.to_s] : nil
    return if bag.blank?

    value = bag[unit_id.to_s]
    value = bag[unit_id.to_i] if value.nil?
    return if value.nil?

    value.to_f
  end

  def quantity_lines
    snap = visit_snapshot || {}
    catalog = operation_route.operation.quantity_catalog
    explicit = %w[deliveries pickups].flat_map { |key| snap[key].is_a?(Hash) ? snap[key].keys.map(&:to_s) : [] }
    (catalog.keys | explicit).flat_map do |unit_id|
      unit = catalog[unit_id] || {}
      %w[deliveries pickups].filter_map do |key|
        default_key = key == 'deliveries' ? 'default_delivery' : 'default_pickup'
        value = operation_route.operation.resolved_quantity(snap[key], unit_id, unit[default_key])
        next if value.nil? || value.zero?

        row = snap.dig(key, unit_id) || {}
        {
          kind: key,
          unit_id: unit_id,
          label: row['label'].presence || unit['label'].presence || row['ref'].presence || key,
          unit_icon: unit['icon'].presence || DeliverableUnit::ICON_DEFAULT,
          value: value
        }
      end
    end
  end

  def fiche_attributes
    customer = operation_route.operation.customer
    classes = case kind
              when 'visit' then %w[visit stop_visit]
              when 'store' then %w[stop_store]
              else []
              end
    return [] if classes.empty?

    stop_values = (stop_snapshot['custom_attributes'] || {}).merge(custom_attributes || {})
    visit_values = visit_snapshot['custom_attributes'].presence
    visit_values = visit.custom_attributes || {} if visit_values.blank? && visit_id.present?
    visit_values ||= {}
    customer.custom_attributes.where(object_class: classes).order(:name).filter_map do |definition|
      bag = definition.object_class == 'visit' ? visit_values : stop_values
      key = CustomAttribute.storage_key_for(definition.name)
      # Array defaults are the option catalog, not a selected value.
      next unless bag.key?(key) || (!definition.array? && definition.default_value.present?)

      value = bag.key?(key) ? bag[key] : definition.typed_default_value
      next if definition.array? && value.blank?

      { definition: definition, value: value }
    end
  end

  def parcel_count
    snap = visit_snapshot || {}
    %w[deliveries pickups].sum { |key| quantity_total(snap[key]) }
  end

  # Treated status cursor is the service end (departure / livraison terminée).
  def actual_clock
    actual_departure_clock
  end

  def clock_on_operation_day(time)
    Operations::Snapshots.clock_on_operation_day(time, operation_route.operation.date)
  end

  def list_fields
    place = place_snapshot
    {
      'name' => place['name'],
      'ref' => place['ref'],
      'visit_ref' => visit_snapshot['ref'],
      'street' => place['street'],
      'postalcode' => place['postalcode'],
      'city' => place['city'],
      'country' => place['country'],
      'lat' => place['lat'],
      'lng' => place['lng'],
      'detail' => place['detail'],
      'comment' => place['comment'],
      'phone_number' => place['phone_number'],
      'eta_formated' => (I18n.l(eta, format: :hour_minute) if eta),
      'status' => status,
      'visits' => visit?
    }
  end

  def delivery_note_available?
    visit? && stop_id.present? && DELIVERY_NOTE_STATUSES.include?(status.to_s.downcase)
  end

  # Snapshot-only: usable in exports even when the live planning stop is gone.
  def delivery_note_exportable?
    visit? && DELIVERY_NOTE_STATUSES.include?(status.to_s.downcase)
  end

  # Ready to email: exportable + customer feature + valid destination email.
  def delivery_note_emailable?
    return false unless delivery_note_exportable?

    customer = operation_route&.operation&.customer
    return false unless customer&.enable_email_destination

    email = destination_email
    email.present? && EmailListFormat.valid_list?(email)
  end

  def destination_email
    destination_snapshot&.[]('email').presence || destination&.email
  end

  def merge_destination_snapshot!(attrs)
    merged = (destination_snapshot || {}).merge(attrs.stringify_keys.transform_values { |value| value.to_s.strip })
    update!(destination_snapshot: merged)
  end

  def update_destination_email!(email)
    merge_destination_snapshot!('email' => email)
  end

  def active_delivery_tracking
    return @preloaded_delivery_tracking if instance_variable_defined?(:@preloaded_delivery_tracking)
    return unless kind == 'visit'

    operation = operation_route&.operation
    return unless operation

    key = destination_identity
    return unless key

    OperationDeliveryTracking.active.find_by(operation_id: operation.id, destination_id: key)
  end

  attr_writer :preloaded_delivery_tracking

  # Batch-set active_delivery_tracking (Planning#preload_* / Tracking.preload_visit_stops! style).
  def self.preload_active_delivery_trackings!(stops)
    stops = Array(stops).compact
    return stops if stops.empty?

    pending = stops.reject { |stop| stop.instance_variable_defined?(:@preloaded_delivery_tracking) }
    return stops if pending.empty?

    ActiveRecord::Associations::Preloader.new.preload(pending, :operation_route)
    pending.group_by { |stop| stop.operation_route&.operation_id }.each do |operation_id, group|
      if operation_id.blank?
        group.each { |stop| stop.preloaded_delivery_tracking = nil }
        next
      end

      by_destination = OperationDeliveryTracking.active.where(operation_id: operation_id).index_by(&:destination_id)
      group.each do |stop|
        key = stop.kind == 'visit' ? stop.destination_identity : nil
        stop.preloaded_delivery_tracking = key ? by_destination[key] : nil
      end
    end
    stops
  end

  def document_items
    items = serialized_photos.map { |photo| { url: photo[:url], filename: photo[:filename], kind: 'photo' } }
    signature_doc = serialized_signature
    items << { url: signature_doc[:url], filename: signature_doc[:filename], kind: 'signature' } if signature_doc
    items
  end

  def proof_customer_id
    operation_route&.operation&.customer_id
  end

  def address_label
    snap = place_snapshot
    label = [snap['name'], snap['street'], snap['postalcode'], snap['city']].compact_blank.join(', ')
    return label if label.present?
    return I18n.t('stops.default.name_rest') if kind == 'rest'

    label
  end

  # Client-side filter text for the operation board search (name, ref, street, city).
  def search_label
    snap = place_snapshot
    [snap['name'], snap['ref'], snap['street'], snap['city']].compact_blank.join(' ').presence || address_label
  end

  def name
    place_snapshot['name'].presence || (kind == 'rest' ? I18n.t('stops.default.name_rest') : address_label)
  end

  def street
    place_snapshot['street']
  end

  def postalcode
    place_snapshot['postalcode']
  end

  def city
    place_snapshot['city']
  end

  def detail
    place_snapshot['detail']
  end

  def comment
    place_snapshot['comment']
  end

  def phone_number
    place_snapshot['phone_number']
  end

  def email
    place_snapshot['email']
  end

  def position?
    lat.present? && lng.present?
  end

  def mobile_icon
    case kind
    when 'store' then 'fa-warehouse'
    when 'rest' then 'fa-mug-saucer'
    else 'fa-map-marker'
    end
  end

  def visit_custom_attributes_bag
    (visit_snapshot || {})['custom_attributes'] || {}
  end

  def lat
    raw = place_snapshot['lat']
    return if raw.blank?

    raw.to_f
  end

  def lng
    raw = place_snapshot['lng']
    return if raw.blank?

    raw.to_f
  end

  private

  def place_snapshot
    destination_snapshot.presence || store_snapshot.presence || rest_place_snapshot
  end

  # Legacy publishes left rest store_snapshot empty; fall back to usage snapshot.
  def rest_place_snapshot
    return {} unless kind == 'rest'

    operation_route&.vehicle_usage_snapshot&.[]('store_rest').presence || {}
  end

  def quantity_total(raw)
    values = raw.is_a?(Hash) ? raw.values : Array(raw)
    values.sum { |row| row.is_a?(Hash) ? row['value'].to_f : row.to_f }
  end

  def eta_late?
    planned = planned_at
    return false if eta.blank? || planned.blank?

    ((eta - planned) / 60.0) > LATE_AFTER_MINUTES
  end

  def visit_time_windows
    visit = visit_snapshot || {}
    (1..2).filter_map { |index|
      open = visit["time_window_start_#{index}"]
      close = visit["time_window_end_#{index}"]
      next if open.blank? && close.blank?

      [open&.to_i, close&.to_i]
    }
  end

  def seconds_from_operation_day(time)
    return if time.blank?

    date = operation_route.operation.date
    return if date.blank?

    (time - Time.zone.local(date.year, date.month, date.day)).to_i
  end

  # Signed distance for window pick: negative before open, positive after close, else 0.
  # Unweighted on purpose — unlike Stop#eval_open_close, this is an ops metric not an optimizer score.
  def eval_time_window(open, close, arrival, close_compare)
    if open && arrival < open
      arrival - open
    elsif close && close_compare > close
      close_compare - close
    else
      0
    end
  end

  # Prefer the value frozen at publish/sync; fall back for legacy ops without the key.
  def strict_within_timewindows?
    snap = operation_route.operation.planning_snapshot
    if snap.is_a?(Hash) && snap.key?('enable_strict_within_timewindows')
      ActiveModel::Type::Boolean.new.cast(snap['enable_strict_within_timewindows'])
    else
      # TODO: backfill planning_snapshot then drop customer fallback.
      operation_route.operation.customer.enable_strict_within_timewindows
    end
  end

  def visit_snapshot_present
    errors.add(:visit_snapshot, :blank) if visit_snapshot.blank?
  end

end
