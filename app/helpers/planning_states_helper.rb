# frozen_string_literal: true

# Copyright © Cartoway, 2026
#
# This file is part of Cartoway Planner.
#
# Cartoway Planner is free software. You can redistribute it and/or
# modify since you respect the terms of the GNU Affero General
# Public License as published by the Free Software Foundation,
# either version 3 of the License, or (at your option) any later version.
#
# Cartoway Planner is distributed in the hope that it will be useful, but WITHOUT
# ANY WARRANTY; without even the implied warranty of MERCHANTABILITY
# or FITNESS FOR A PARTICULAR PURPOSE.  See the Licenses for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with Cartoway Planner. If not, see:
# <http://www.gnu.org/licenses/agpl.html>
#

module PlanningStatesHelper
  PLANNING_STATE_EXCLUDED_BLOCKS = %w[speed quantities].freeze

  PLANNING_STATE_STAT_DIFF_METRICS = {
    'distance' => { stat_key: 'distance_total', format: :distance, icon: 'fa-road' },
    'total_duration' => { stat_key: 'duration_total', format: :duration, icon: 'fa-stopwatch' },
    'work_duration' => { stat_key: 'work_duration_total', format: :duration, icon: 'fa-user-clock' },
    'stops' => { stat_key: 'stops_size_active', format: :integer, higher_is_better: true, icon: 'fa-check-square' },
    'used_reloads' => { stat_key: 'size_store_reloads', format: :integer, icon: 'fa-rotate' },
    'visits_duration' => { stat_key: 'routes_visits_duration', format: :duration, icon: 'fa-business-time' },
    'rests_duration' => { stat_key: 'routes_rests_duration', format: :duration, icon: 'fa-circle-pause' },
    'drive_time' => { stat_key: 'routes_drive_time', format: :duration, icon: 'fa-road' },
    'wait_time' => { stat_key: 'routes_wait_time', format: :duration, icon: 'fa-hourglass-half' },
    'vehicles' => { stat_key: 'vehicles_used', format: :integer, icon: 'fa-truck-field' },
    'emission' => { stat_key: 'routes_emission', format: :emission, icon: 'fa-flask' },
    'total_cost' => { stat_key: 'routes_cost', format: :currency, icon: 'fa-coins' },
    'total_revenue' => { stat_key: 'routes_revenue', format: :currency, higher_is_better: true, icon: 'fa-hand-holding-dollar' },
    'balance' => { stat_key: :balance, format: :currency, higher_is_better: true, icon: 'fa-scale-balanced' }
  }.freeze

  # Compare page: same ratios as planning data_header (active / total), without wait_time
  PLANNING_COMPARE_METRICS = {
    'vehicles' => {
      stat_key: 'vehicles_used',
      denominator_key: 'vehicles',
      format: :ratio,
      icon: 'fa-truck-field'
    },
    'stops' => {
      stat_key: 'stops_size_active',
      denominator_key: 'stops_size',
      format: :ratio,
      higher_is_better: true,
      icon: 'fa-check-square'
    },
    'distance' => { stat_key: 'distance_total', format: :distance, icon: 'fa-road' },
    'emission' => { stat_key: 'routes_emission', format: :emission, icon: 'fa-flask' },
    'total_duration' => { stat_key: 'duration_total', format: :duration, icon: 'fa-stopwatch' },
    'work_duration' => { stat_key: 'work_duration_total', format: :duration, icon: 'fa-user-clock' },
    'drive_time' => { stat_key: 'routes_drive_time', format: :duration, icon: 'fa-road' },
    'visits_duration' => { stat_key: 'routes_visits_duration', format: :duration, icon: 'fa-business-time' },
    'rests_duration' => { stat_key: 'routes_rests_duration', format: :duration, icon: 'fa-circle-pause' },
    'total_cost' => { stat_key: 'routes_cost', format: :currency, icon: 'fa-coins' },
    'total_revenue' => { stat_key: 'routes_revenue', format: :currency, higher_is_better: true, icon: 'fa-hand-holding-dollar' },
    'balance' => { stat_key: :balance, format: :currency, higher_is_better: true, icon: 'fa-scale-balanced' }
  }.freeze

  def planning_state_pin_disabled?(planning_state, pinned_count:, max_pinned:)
    !planning_state.pinned? && pinned_count >= max_pinned
  end

  def planning_state_statistics_locals(statistics, prefered_unit:, reference_statistics: nil)
    stats = (statistics || {}).stringify_keys
    stat_diffs =
      if reference_statistics.present?
        planning_state_stat_diffs(stats, reference_statistics, prefered_unit: prefered_unit)
      else
        {}
      end

    {
      prefered_unit: prefered_unit,
      prefered_currency: current_user.prefered_currency,
      distance: locale_distance(stats['distance_total'].to_f, prefered_unit),
      duration: time_over_day(stats['duration_total'].to_i),
      work_duration: time_over_day(stats['work_duration_total'].to_i),
      size: stats['stops_size'],
      size_active: stats['stops_size_active'],
      used_reloads: stats['size_store_reloads'].to_i,
      averages: planning_state_averages_from_statistics(stats, prefered_unit: prefered_unit),
      stat_diffs: stat_diffs
    }
  end

  def planning_state_statistics_html(statistics, prefered_unit:, reference_statistics: nil)
    locals = planning_state_statistics_locals(
      statistics,
      prefered_unit: prefered_unit,
      reference_statistics: reference_statistics
    )
    return '' if locals[:averages].blank? && locals[:size].blank?

    if respond_to?(:render_to_string)
      render_to_string(
        partial: 'planning_states/statistics_blocks',
        formats: [:html],
        locals: locals
      )
    else
      render(
        partial: 'planning_states/statistics_blocks',
        formats: [:html],
        locals: locals
      )
    end
  end

  def planning_state_header_block_order
    planning_header_block_order.reject { |key| PLANNING_STATE_EXCLUDED_BLOCKS.include?(key) }
  end

  def planning_state_stat_diffs(state_statistics, reference_statistics, prefered_unit:, metrics: PLANNING_STATE_STAT_DIFF_METRICS)
    state_stats = (state_statistics || {}).stringify_keys
    reference_stats = (reference_statistics || {}).stringify_keys

    metrics.each_with_object({}) do |(block_key, config), diffs|
      diff = planning_state_stat_diff(
        state_stats,
        reference_stats,
        config: config,
        prefered_unit: prefered_unit
      )
      diffs[block_key] = diff if diff
    end
  end

  def format_planning_state_stat_absolute(stats, config, prefered_unit:)
    stats = (stats || {}).stringify_keys

    if config[:format] == :ratio
      numerator = planning_state_stat_value(stats, config[:stat_key])
      denominator = planning_state_stat_value(stats, config[:denominator_key])
      return '—' if numerator.nil? && denominator.nil?

      return "#{numerator.to_i} / #{denominator.to_i}"
    end

    value = planning_state_stat_value(stats, config[:stat_key])
    return '—' if value.nil?

    case config[:format]
    when :distance
      locale_distance(value, prefered_unit)
    when :duration
      time_over_day(value.to_i)
    when :currency
      value.round(2).to_s
    when :integer
      value.to_i.to_s
    when :emission
      number_to_human(value, precision: 4)
    else
      value.to_s
    end
  end

  def planning_compare_metric_label(metric_key)
    t("plannings.compare.metrics.#{metric_key}",
      default: t("display_ui.header_blocks.#{metric_key}", default: metric_key.to_s.humanize))
  end

  def planning_compare_quantity_rows(quantities_by_planning_id)
    units = {}
    quantities_by_planning_id.each_value do |quantities|
      Array(quantities).each do |quantity|
        unit = (units[quantity[:id]] ||= {
          id: quantity[:id],
          label: quantity[:label],
          unit_icon: quantity[:unit_icon],
          has_pickup: false,
          has_delivery: false
        })
        unit[:has_pickup] ||= quantity[:has_pickup]
        unit[:has_delivery] ||= quantity[:has_delivery]
      end
    end

    units.values.flat_map do |unit|
      [
        (unit[:has_pickup] ? { unit_id: unit[:id], kind: :pickup, label: unit[:label], unit_icon: unit[:unit_icon] } : nil),
        (unit[:has_delivery] ? { unit_id: unit[:id], kind: :delivery, label: unit[:label], unit_icon: unit[:unit_icon] } : nil)
      ].compact
    end
  end

  def planning_compare_quantity_entry(quantities, unit_id, kind)
    quantity = Array(quantities).find { |entry| entry[:id] == unit_id }
    return unless quantity && quantity[:"has_#{kind}"]

    quantity
  end

  # Same format as plannings/data_blocks/_quantities: "qty / capacity"
  def planning_compare_quantity_value(quantities, unit_id, kind)
    quantity = planning_compare_quantity_entry(quantities, unit_id, kind)
    return '0' unless quantity

    value = quantity[kind].to_s
    quantity[:capacity].present? ? "#{value}/ #{quantity[:capacity]}" : value
  end

  def planning_compare_quantity_raw(quantities, unit_id, kind)
    quantity = planning_compare_quantity_entry(quantities, unit_id, kind)
    return 0.0 unless quantity

    quantity.fetch(:"#{kind}_raw", 0).to_f
  end

  def planning_compare_quantity_diff(quantities, reference_quantities, unit_id, kind)
    diff = planning_compare_quantity_raw(quantities, unit_id, kind) -
           planning_compare_quantity_raw(reference_quantities, unit_id, kind)
    return if diff.zero?

    {
      formatted: format_planning_state_stat_diff(diff, :quantity, prefered_unit: nil),
      css_class: planning_state_stat_diff_css_class(diff, higher_is_better: false)
    }
  end

  def planning_compare_quantity_kind_label(kind)
    t("plannings.edit.#{kind}_help")
  end

  private

  def planning_state_averages_from_statistics(stats, prefered_unit: nil)
    return nil if stats.blank?

    routes_cost = stats['routes_cost']
    routes_revenue = stats['routes_revenue']

    {
      routes_visits_duration: time_over_day(stats['routes_visits_duration'].to_i),
      routes_rests_duration: time_over_day(stats['routes_rests_duration'].to_i),
      routes_drive_time: time_over_day(stats['routes_drive_time'].to_i),
      routes_wait_time: time_over_day(stats['routes_wait_time'].to_i),
      vehicles_used: stats['vehicles_used'],
      vehicles: stats['vehicles'],
      emission: stats['routes_emission'] ? number_to_human(stats['routes_emission'], precision: 4) : '-',
      total_cost: routes_cost&.round(2),
      total_revenue: routes_revenue&.round(2),
      total_balance: ((routes_revenue || 0) - (routes_cost || 0)).round(2)
    }
  end

  def planning_state_stat_diff(state_stats, reference_stats, config:, prefered_unit:)
    state_value = planning_state_stat_value(state_stats, config[:stat_key])
    reference_value = planning_state_stat_value(reference_stats, config[:stat_key])
    return if state_value.nil? || reference_value.nil?

    diff = state_value - reference_value
    return if diff.zero?

    {
      formatted: format_planning_state_stat_diff(diff, config[:format], prefered_unit: prefered_unit),
      css_class: planning_state_stat_diff_css_class(diff, higher_is_better: config[:higher_is_better])
    }
  end

  def planning_state_stat_value(stats, stat_key)
    value =
      if stat_key == :balance
        planning_state_balance_value(stats)
      else
        stats[stat_key.to_s]
      end
    return if value.nil?

    value.to_f
  end

  def planning_state_balance_value(stats)
    stats.fetch('routes_revenue', 0).to_f - stats.fetch('routes_cost', 0).to_f
  end

  def planning_state_stat_diff_css_class(diff, higher_is_better: false)
    if higher_is_better
      diff.positive? ? 'text-success' : 'text-danger'
    else
      diff.negative? ? 'text-success' : 'text-danger'
    end
  end

  def format_planning_state_stat_diff(diff, format, prefered_unit:)
    abs = diff.abs
    formatted_abs =
      case format
      when :distance
        locale_distance(abs, prefered_unit)
      when :duration
        time_over_day(abs.to_i)
      when :currency
        abs.round(2).to_s
      when :integer, :ratio
        abs.to_i.to_s
      when :quantity
        LocalizedValues.localize_numeric_value(abs.round(2))
      when :emission
        number_to_human(abs, precision: 4)
      else
        abs.to_s
      end

    sign = diff.positive? ? '+' : '−'
    "#{sign}#{formatted_abs}"
  end
end
