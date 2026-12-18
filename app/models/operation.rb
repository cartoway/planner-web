# frozen_string_literal: true

class Operation < ApplicationRecord
  STATUSES = %w[in_progress historized].freeze
  OPEN_STATUSES = %w[in_progress].freeze

  belongs_to :customer
  belongs_to :planning, optional: true
  belongs_to :demo_job, class_name: 'Delayed::Backend::ActiveRecord::Job', dependent: :destroy, optional: true
  has_many :operation_routes, dependent: :destroy
  has_many :operation_stops, through: :operation_routes
  has_many :vehicle_positions, dependent: :destroy
  has_many :operation_delivery_trackings, dependent: :destroy

  def demo_running?
    demo_job_id.present?
  end

  include RefSanitizer

  # Migration/backfill may create historized ops on past dates.
  attr_accessor :allow_past_date

  validates :customer, :name, :date, presence: true
  validates :status, inclusion: { in: STATUSES }
  validate :date_locked_when_historized
  validate :date_not_in_past, if: :date_changed?
  validate :routes_available_on_date, if: -> { open? && date_changed? && planning_id.present? }

  # Aligns with DB partial unique index (customer_id, lower(ref), date) WHERE ref IS NOT NULL.
  before_validation { self.ref = ref&.strip.presence }

  scope :open_status, -> { where(status: OPEN_STATUSES) }

  def open?
    OPEN_STATUSES.include?(status)
  end

  def self.attrs_open_for_event_import(attrs)
    return attrs if OPEN_STATUSES.include?(attrs['status'])

    attrs.merge('status' => 'in_progress', 'closed_at' => nil)
  end

  def self.restore_closed_after_event_import(old_operations, ids_map)
    old_operations.reject(&:open?).group_by { |op| [op.status, op.closed_at] }.each do |(status, closed_at), ops|
      ids = ops.map { |op| ids_map[op.id] }
      where(id: ids).update_all(status: status, closed_at: closed_at)
    end
  end

  def date_locked_when_historized
    return unless persisted? && status == 'historized' && date_changed?

    errors.add(:base, I18n.t('operations.show.date_locked'))
  end

  def date_not_in_past
    return if allow_past_date
    return if date.blank? || date >= Date.current

    errors.add(:date, :past)
  end

  def routes_available_on_date
    route_ids = operation_routes.where.not(route_id: nil).pluck(:route_id)
    return if route_ids.empty?

    conflict = planning.taken_route_ids(date: date, except_operation_id: id) & route_ids
    return if conflict.empty?

    errors.add(:base, I18n.t('operations.show.route_date_conflict'))
  end

  def current_structure?(planning_record = planning)
    return false unless planning_record

    structure_fingerprint == Operations::Snapshots.fingerprint(
      planning_record,
      visible_routes_only: custom_attributes['_visible_routes_only'] == true,
      route_ids: custom_attributes['_route_ids']
    )
  end

  # Metrics come from frozen route_snapshot only — never from live Route/route_data.
  def board(routes: nil)
    routes = if routes
               Array(routes).select { |route| route.sync_state == 'active' }
             else
               operation_routes.active_sync.includes(:operation_stops).to_a
             end
    parts = routes.map(&:board)
    keys = %i[delivered failed exception late upcoming current total]
    summed = keys.index_with { |key| parts.sum { |part| part[key].to_i } }
    # Keep nil when every route board had nil (no data); 0 is a real "on time" aggregate.
    delays = parts.filter_map { |part| part[:delay] }
    window_delays = parts.filter_map { |part| part[:window_delay] }
    summed.merge(
      delay: (delays.sum if delays.any?),
      window_delay: (window_delays.sum if window_delays.any?),
      distance: parts.sum { |part| part[:distance].to_f },
      units: merged_units(parts.flat_map { |part| part[:units] }),
      rest: summed[:total] - summed[:delivered] - summed[:failed] - summed[:exception],
      sent: routes.count { |route| route.last_sent_at.present? },
      routes: routes.size,
      plan: plan_totals(routes)
    )
  end

  def board_counts
    statuses = operation_stops.joins(:operation_route).merge(OperationRoute.active_sync).executable.where.not(kind: 'rest').pluck(:status)
    delivered = statuses.count { |status| OperationStop::DONE_STATUSES.include?(status.to_s.downcase) }
    failed = statuses.count { |status| OperationStop::FAILED_STATUSES.include?(status.to_s.downcase) }
    exception = statuses.count { |status| OperationStop::EXCEPTION_STATUSES.include?(status.to_s.downcase) }
    total = statuses.size
    { delivered: delivered, failed: failed, exception: exception, total: total, rest: total - delivered - failed - exception }
  end

  def plan_totals(routes)
    totals = Hash.new(0.0)
    %w[distance drive_time visits_duration wait_time rests_duration work_duration duration emission revenue].each do |key|
      totals[key] = routes.sum { |route| snapshot_number(route, key) }
    end
    totals['cost'] = routes.sum { |route| snapshot_cost(route) }
    totals
  end

  def snapshot_number(route, key)
    route.route_snapshot&.[](key).to_f
  end

  def snapshot_cost(route)
    snap = route.route_snapshot || {}
    [snap['cost_distance'], snap['cost_fixed'], snap['cost_time']].compact.sum(&:to_f)
  end

  def quantity_catalog
    @quantity_catalog ||= begin
      snap = deliverable_units_snapshot || []
      rows = if snap.any? { |unit| unit.key?('default_delivery') || unit.key?('default_pickup') }
        snap
      else
        customer.deliverable_units.map { |unit|
          {
            'id' => unit.id, 'ref' => unit.ref, 'label' => unit.label, 'icon' => unit.icon,
            'default_delivery' => unit.default_delivery, 'default_pickup' => unit.default_pickup
          }
        }
      end
      rows.index_by { |unit| unit['id'].to_s }
    end
  end

  # Visit value wins, including an explicit zero. A missing value uses a non-null unit default.
  def resolved_quantity(raw, unit_id, default)
    row = raw.is_a?(Hash) ? (raw[unit_id] || raw[unit_id.to_i]) : nil
    if row.is_a?(Hash) && !row['value'].nil? && row['value'] != ''
      row['value'].to_f
    elsif default.nil?
      nil
    else
      default.to_f
    end
  end

  def merged_units(units)
    grouped = {}
    units.each do |unit|
      bucket = grouped[unit[:id].to_s] ||= unit.merge(delivery: 0.0, pickup: 0.0, delivered: 0.0, collected: 0.0, capacity: nil)
      bucket[:delivery] += unit[:delivery].to_f
      bucket[:pickup] += unit[:pickup].to_f
      bucket[:delivered] += unit[:delivered].to_f
      bucket[:collected] += unit[:collected].to_f
      bucket[:capacity] = bucket[:capacity].to_f + unit[:capacity].to_f if unit[:capacity].present?
    end
    grouped.values
  end
  private :plan_totals, :snapshot_number, :snapshot_cost, :merged_units

  def progress_counts
    stops = operation_stops.joins(:operation_route)
                           .merge(OperationRoute.planned)
                           .executable
                           .where.not(kind: 'rest')
    total = stops.count
    treated = stops.where(status: OperationStop::TREATED_STATUSES).count
    { treated: treated, total: total }
  end
end
